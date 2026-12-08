package xyz.beffa.frog.companion.keyboard

import xyz.beffa.frog.companion.keyboard.glide.GlideLexicon
import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference

/**
 * Runs the [WordPredictor] on one background thread so a keystroke never waits for it: the keyboard
 * asks with [request], the newest question wins, and the answer comes back on [deliver] (the main
 * thread). Space asks with [await], which returns the answer the strip already shows when it fits, and
 * otherwise waits for it up to [AWAIT_MS], as LatinIME waits for its suggestions (also while the
 * dictionaries are still loading), before the word is committed as typed.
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
    private val newPredictor: (lexicons: List<Lexicon>, history: UserHistory, keyLayout: KeyLayout) -> Predictor = ::WordPredictor,
) {
    /** Where the person's history lives between sessions. Called on the worker thread. */
    interface HistoryStore {
        fun load(): UserHistory
        fun save(history: UserHistory)
    }

    /** What the worker asks for words: [WordPredictor], or a stand-in in tests. */
    interface Predictor {
        fun suggest(typed: String, context: TypingContext, allowAutoCorrect: Boolean = true): WordPredictor.Result
        fun predict(context: TypingContext, limit: Int = 3): List<String>
        fun emojiFor(word: String): List<String>
        /** Emoji to offer with the predictions after [context]: by default the last word's. */
        fun emojiAfter(context: TypingContext): List<String> = context.previous?.let(::emojiFor).orEmpty()
        fun noteCommitted(word: String)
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
        /** For next-word predictions: emoji for the word just committed ("hello " -> 👋 🤗), best first. */
        val emoji: List<String> = emptyList(),
    )

    // Worker-confined state.
    private val lexicons = HashMap<String, Lexicon>()
    private var history: UserHistory? = null
    private var predictor: Predictor? = null
    private var predictorLanguages: List<String> = emptyList()
    private var predictorLayout: KeyLayout? = null
    private var unsaved = 0

    @Volatile private var last: Answer? = null
    /** Notified whenever [last] changes, for [await]. */
    private val answered = Object()
    /**
     * History changes asked for (main thread) and applied (worker): an answer counts as current only when
     * it was computed after every change asked for so far.
     */
    @Volatile private var requested = 0
    @Volatile private var applied = 0
    private val pending = AtomicReference<Pending?>(null)
    /** The question the worker is computing, with the history generation it computes it at. */
    @Volatile private var computing: Pending? = null
    @Volatile private var computingGeneration = 0

    /** A question waiting for the worker; [direct] answers on the worker instead of on [deliver]. */
    private class Pending(val query: Query, val direct: Boolean, val onAnswer: (Answer) -> Unit)

    /** Loads [languages] ahead of the first keystroke. */
    fun prepare(languages: List<String>, keyLayout: KeyLayout) = enqueue { predictorFor(languages, keyLayout) }

    /** The newest answer, when it answers [query]. */
    fun latest(query: Query): Answer? = last?.takeIf { it.query == query && it.generation == requested }

    /** Computes [query] in the background; [onAnswer] runs on [deliver] unless a newer request replaced it. */
    fun request(query: Query, onAnswer: (Answer) -> Unit) = submit(Pending(query, direct = false, onAnswer))

    /**
     * The answer to [query]: the one the strip already has, the one the worker is computing for it, or one
     * computed now, waiting at most [timeoutMs] (also for dictionaries still loading). It takes the place
     * of a strip question still waiting (Space makes it moot), so it runs right after the word the worker
     * is busy with. Null when the time runs out: the word is then committed as typed.
     */
    fun await(query: Query, timeoutMs: Long = AWAIT_MS): Answer? {
        latest(query)?.let { return it }
        val inFlight = computing?.query == query && computingGeneration == requested
        if (!inFlight && !submit(Pending(query, direct = true) {})) return null
        val deadline = System.nanoTime() + timeoutMs * NANOS_PER_MS
        synchronized(answered) {
            while (true) {
                latest(query)?.let { return it }
                val left = (deadline - System.nanoTime()) / NANOS_PER_MS
                if (left <= 0) return null
                try {
                    answered.wait(left)
                } catch (e: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return null
                }
            }
        }
    }

    private fun submit(request: Pending): Boolean =
        if (pending.getAndSet(request) == null) execute(::drain) else true

    /**
     * Counts a committed [word] (weight > 1 for explicit choices; [picked] for a next-word prediction
     * chosen from the strip) and the continuation it forms with the context.
     */
    fun learn(word: String, context: TypingContext, weight: Int = 1, picked: Boolean = false) = change {
        history().learn(word, context.previous, weight, context.sentenceStart, context.secondWord, picked)
        predictor?.noteCommitted(word)
        changed()
    }

    /** Takes back a [learn], for an autocorrection the person undid. */
    fun unlearn(word: String, context: TypingContext) = change {
        history().unlearn(word, context.previous, context.secondWord)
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
        computingGeneration = applied
        computing = request
        val answer = try {
            compute(request.query)
        } finally {
            computing = null
        }
        if (request.direct) request.onAnswer(answer) else deliver.execute { request.onAnswer(answer) }
    }

    private fun compute(query: Query): Answer {
        val gen = applied
        val p = predictorFor(query.languages, query.keyLayout)
        val answer = when {
            p == null -> Answer(query, WordPredictor.Result.EMPTY, emptyList(), gen)
            query.typed.isEmpty() -> Answer(
                query, WordPredictor.Result.EMPTY, p.predict(query.context, PREDICTIONS), gen,
                emoji = p.emojiAfter(query.context).take(MAX_EMOJI),
            )
            else -> Answer(query, p.suggest(query.typed, query.context, query.autoCorrect), emptyList(), gen)
        }
        last = answer
        synchronized(answered) { answered.notifyAll() }
        return answer
    }

    private fun predictorFor(languages: List<String>, keyLayout: KeyLayout): Predictor? {
        if (predictor != null && languages == predictorLanguages && keyLayout == predictorLayout) return predictor
        lexicons.keys.retainAll(languages.toSet())
        val opened = languages.mapNotNull { lang -> lexicons[lang] ?: openLexicon(lang)?.also { lexicons[lang] = it } }
        predictorLanguages = languages
        predictorLayout = keyLayout
        predictor = if (opened.isEmpty()) null else newPredictor(opened, history(), keyLayout)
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

    companion object {
        /**
         * Longest Space waits for the correction of the word it commits, as LatinIME's
         * GET_SUGGESTED_WORDS_TIMEOUT. A word takes the predictor 0.2-0.3 ms on a desktop JVM and a few
         * ms on a mid-range phone, so the wait is only long while the worker is busy or still loading.
         */
        const val AWAIT_MS = 200L
        private const val NANOS_PER_MS = 1_000_000L
        private const val SAVE_EVERY = 20
        private const val PREDICTIONS = 3
        private const val MAX_EMOJI = 2
    }
}
