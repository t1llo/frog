package xyz.beffa.frog.companion.keyboard

import xyz.beffa.frog.companion.keyboard.glide.GlideLexicon
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Runs the [WordPredictor] on one background thread so a keystroke never waits for it: the keyboard
 * asks with [request], the newest question wins, and the answer comes back on [deliver] (the main
 * thread). Space asks with [await], which returns the answer the strip already shows when it fits, and
 * otherwise waits at most a frame for it, never while the dictionaries are still loading.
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

    /** The languages and layout the worker has loaded, read by [await] on the main thread. */
    @Volatile private var loaded: Pair<List<String>, KeyLayout>? = null

    @Volatile private var last: Answer? = null
    /**
     * History changes asked for (main thread) and applied (worker): an answer counts as current only when
     * it was computed after every change asked for so far.
     */
    @Volatile private var requested = 0
    @Volatile private var applied = 0
    private val pending = AtomicReference<Pending?>(null)

    /** A question waiting for the worker; [direct] answers on the worker instead of on [deliver]. */
    private class Pending(val query: Query, val direct: Boolean, val onAnswer: (Answer) -> Unit)

    /** Loads [languages] ahead of the first keystroke. */
    fun prepare(languages: List<String>, keyLayout: KeyLayout) = enqueue { predictorFor(languages, keyLayout) }

    /** The newest answer, when it answers [query]. */
    fun latest(query: Query): Answer? = last?.takeIf { it.query == query && it.generation == requested }

    /** Computes [query] in the background; [onAnswer] runs on [deliver] unless a newer request replaced it. */
    fun request(query: Query, onAnswer: (Answer) -> Unit) = submit(Pending(query, direct = false, onAnswer))

    /**
     * The answer to [query]: the one the strip already has, or one computed now, waiting at most
     * [timeoutMs]. It takes the place of a strip question still waiting (Space makes it moot), so it runs
     * right after the word the worker is busy with. Null at once while the query's dictionaries load:
     * the word is then committed as typed rather than freezing the keys.
     */
    fun await(query: Query, timeoutMs: Long = AWAIT_MS): Answer? {
        latest(query)?.let { return it }
        if (loaded != query.languages to query.keyLayout) return null
        val done = CountDownLatch(1)
        var answer: Answer? = null
        if (!submit(Pending(query, direct = true) { answer = it; done.countDown() })) return null
        return if (runCatching { done.await(timeoutMs, TimeUnit.MILLISECONDS) }.getOrDefault(false)) answer else null
    }

    private fun submit(request: Pending): Boolean =
        if (pending.getAndSet(request) == null) execute(::drain) else true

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

    /**
     * Glide typing's words: loads [languages] like [prepare], then hands [onReady] (on [deliver]) each
     * loaded language's dictionary as a [GlideLexicon] (immutable, safe to read on any thread) and the
     * person's words typed at least [minLearned] times, as written, with their counts.
     */
    fun glideWords(
        languages: List<String>,
        keyLayout: KeyLayout,
        minLearned: Int,
        onReady: (lexicons: Map<String, GlideLexicon>, learned: List<Pair<String, Int>>) -> Unit,
    ) = enqueue {
        predictorFor(languages, keyLayout)
        val glide = HashMap<String, GlideLexicon>()
        for (lang in languages) lexicons[lang]?.let { glide[lang] = it.glideLexicon() }
        val learned = ArrayList<Pair<String, Int>>()
        history().forEachWord { _, w -> if (w.count >= minLearned && !history().isBlocked(w.display)) learned.add(w.display to w.count) }
        deliver.execute { onReady(glide, learned) }
    }

    /** Writes the history if anything changed. */
    fun flush() = enqueue { if (unsaved > 0) save() }

    fun close() {
        flush()
        worker.shutdown()
    }

    private fun drain() {
        val request = pending.getAndSet(null) ?: return
        val answer = compute(request.query)
        if (request.direct) request.onAnswer(answer) else deliver.execute { request.onAnswer(answer) }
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
        val opened = languages.mapNotNull { lang -> lexicons[lang] ?: openLexicon(lang)?.also { lexicons[lang] = it } }
        predictorLanguages = languages
        predictorLayout = keyLayout
        predictor = if (opened.isEmpty()) null else WordPredictor(opened, history(), keyLayout)
        loaded = languages to keyLayout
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
        /**
         * Longest Space waits for a correction the strip does not show yet: one frame. A word takes the
         * predictor 0.2-0.3 ms on a desktop JVM, a few ms on a mid-range phone.
         */
        const val AWAIT_MS = 16L
        const val SAVE_EVERY = 20
    }
}
