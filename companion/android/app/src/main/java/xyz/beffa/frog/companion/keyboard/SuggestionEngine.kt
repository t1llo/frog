package xyz.beffa.frog.companion.keyboard

import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Runs the [WordPredictor] on one background thread so a keystroke never waits for it: the keyboard
 * asks with [request], the newest question wins, and the answer comes back on [deliver] (the main
 * thread). Space asks with [await], which returns the answer the strip already shows when it fits.
 *
 * The worker owns the dictionaries (loaded on first use per language), the predictor and the
 * person's [UserHistory]; learning calls are queued to it as well.
 */
class SuggestionEngine(
    private val openLexicon: (language: String) -> Lexicon?,
    private val store: HistoryStore,
    private val deliver: Executor,
    private val worker: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "frog-suggestions").apply { isDaemon = true }
    },
) {
    /** Where the person's history lives between sessions. Called on the worker thread. */
    interface HistoryStore {
        fun load(): UserHistory
        fun save(history: UserHistory)
    }

    data class Query(
        /** The word being typed; empty asks for next-word predictions. */
        val typed: String,
        val context: TypingContext,
        val languages: List<String>,
        val keyLayout: KeyLayout,
        val autoCorrect: Boolean,
    )

    class Answer(
        val query: Query,
        val result: WordPredictor.Result,
        val predictions: List<String>,
        internal val generation: Int,
    )

    // Worker-confined state.
    private val lexicons = HashMap<String, Lexicon>()
    private var history: UserHistory? = null
    private var predictor: WordPredictor? = null
    private var predictorLanguages: List<String> = emptyList()
    private var predictorLayout: KeyLayout? = null
    private var unsaved = 0

    @Volatile private var last: Answer? = null
    /**
     * History changes asked for (main thread) and applied (worker): an answer counts as current only when
     * it was computed after every change asked for so far.
     */
    @Volatile private var requested = 0
    @Volatile private var applied = 0
    private val pending = AtomicReference<Pair<Query, (Answer) -> Unit>?>(null)

    /** Loads [languages] ahead of the first keystroke. */
    fun prepare(languages: List<String>, keyLayout: KeyLayout) = enqueue { predictorFor(languages, keyLayout) }

    /** The newest answer, when it answers [query]. */
    fun latest(query: Query): Answer? = last?.takeIf { it.query == query && it.generation == requested }

    /** Computes [query] in the background; [onAnswer] runs on [deliver] unless a newer request replaced it. */
    fun request(query: Query, onAnswer: (Answer) -> Unit) {
        if (pending.getAndSet(query to onAnswer) == null) execute(::drain)
    }

    /** The answer to [query], computing it now if needed but waiting at most [timeoutMs]. */
    fun await(query: Query, timeoutMs: Long = AWAIT_MS): Answer? {
        latest(query)?.let { return it }
        val task = FutureTask { compute(query) }
        if (!execute(task)) return null
        return runCatching { task.get(timeoutMs, TimeUnit.MILLISECONDS) }.getOrNull()
    }

    /** Counts a committed [word] (weight > 1 for explicit choices) and the pair it forms with the context. */
    fun learn(word: String, context: TypingContext, weight: Int = 1) = change {
        history().learn(word, context.previous, weight, context.sentenceStart)
        predictor?.noteCommitted(word)
        changed()
    }

    /** Takes back a [learn], for an autocorrection the person undid. */
    fun unlearn(word: String, context: TypingContext) = change {
        history().unlearn(word, context.previous)
        changed()
    }

    /** Forgets [word] for good (long-press "Remove suggestion"). */
    fun block(word: String) = change {
        history().block(word)
        changed(saveNow = true)
    }

    /** Writes the history if anything changed. */
    fun flush() = enqueue { if (unsaved > 0) save() }

    fun close() {
        flush()
        worker.shutdown()
    }

    private fun drain() {
        val (query, onAnswer) = pending.getAndSet(null) ?: return
        val answer = compute(query)
        deliver.execute { onAnswer(answer) }
    }

    private fun compute(query: Query): Answer {
        val gen = applied
        val p = predictorFor(query.languages, query.keyLayout)
        val answer = when {
            p == null -> Answer(query, WordPredictor.Result.EMPTY, emptyList(), gen)
            query.typed.isEmpty() -> Answer(query, WordPredictor.Result.EMPTY, p.predict(query.context), gen)
            else -> Answer(query, p.suggest(query.typed, query.context, query.autoCorrect), emptyList(), gen)
        }
        last = answer
        return answer
    }

    private fun predictorFor(languages: List<String>, keyLayout: KeyLayout): WordPredictor? {
        if (predictor != null && languages == predictorLanguages && keyLayout == predictorLayout) return predictor
        lexicons.keys.retainAll(languages.toSet())
        val loaded = languages.mapNotNull { lang -> lexicons[lang] ?: openLexicon(lang)?.also { lexicons[lang] = it } }
        predictorLanguages = languages
        predictorLayout = keyLayout
        predictor = if (loaded.isEmpty()) null else WordPredictor(loaded, history(), keyLayout)
        return predictor
    }

    private fun history(): UserHistory = history ?: store.load().also { history = it }

    private fun changed(saveNow: Boolean = false) {
        if (saveNow || ++unsaved >= SAVE_EVERY) save()
    }

    /** Queues a history change; answers computed before it stop counting as current right away. */
    private fun change(block: () -> Unit) {
        val g = ++requested
        execute {
            block()
            applied = g
        }
    }

    private fun save() {
        history?.let(store::save)
        unsaved = 0
    }

    private fun enqueue(block: () -> Unit) {
        execute(block)
    }

    private fun execute(block: () -> Unit): Boolean = execute(Runnable(block))

    private fun execute(task: Runnable): Boolean = runCatching { worker.execute(task) }.isSuccess

    private companion object {
        /** Longest Space waits for a correction the strip does not show yet. */
        const val AWAIT_MS = 50L
        const val SAVE_EVERY = 20
    }
}
