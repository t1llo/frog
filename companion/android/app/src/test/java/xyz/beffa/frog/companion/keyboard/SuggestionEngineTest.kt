package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class SuggestionEngineTest {
    private class MemoryStore : SuggestionEngine.HistoryStore {
        var saved: UserHistory? = null
        var saves = 0
        override fun load() = UserHistory()
        override fun save(history: UserHistory) {
            saved = history
            saves++
        }
    }

    private val direct = Executor { it.run() }
    private val opened = ArrayList<String>()
    private val worker: ExecutorService = Executors.newSingleThreadExecutor()

    private fun engine(store: MemoryStore = MemoryStore()) = SuggestionEngine(
        openLexicon = { lang ->
            synchronized(opened) { opened.add(lang) }
            runCatching { Dictionaries.lexicon(lang) }.getOrNull()
        },
        store = store,
        deliver = direct,
        worker = worker,
    )

    /** Closes [e] and waits for its queued work, such as the last save. */
    private fun finish(e: SuggestionEngine) {
        e.close()
        assertTrue(worker.awaitTermination(5, TimeUnit.SECONDS))
    }

    /** Loads [languages] and waits until the worker has them, as after the keyboard opens. */
    private fun ready(e: SuggestionEngine, languages: List<String> = listOf("en")) {
        e.prepare(languages, KeyLayout.QWERTY)
        worker.submit {}.get(10, TimeUnit.SECONDS)
    }

    private fun query(typed: String, context: TypingContext = TypingContext.NONE, languages: List<String> = listOf("en")) =
        SuggestionEngine.Query(typed, context, languages, KeyLayout.QWERTY, autoCorrect = true)

    @Test fun answersOnTheWorkerAndCachesTheAnswer() {
        val e = engine()
        val done = CountDownLatch(1)
        var answer: SuggestionEngine.Answer? = null
        val q = query("teh")
        e.request(q) {
            answer = it
            done.countDown()
        }
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals("the", answer!!.result.autoCorrection)
        assertTrue(e.latest(q) === answer)
        assertNull(e.latest(query("tehh")))
        finish(e)
    }

    @Test fun awaitComputesWhatTheStripHasNotAskedFor() {
        val e = engine()
        ready(e)
        val a = e.await(query("recieve"), timeoutMs = 5_000)
        assertEquals("receive", a?.result?.autoCorrection)
        val next = e.await(query("", TypingContext("are", "how")), timeoutMs = 5_000)
        assertTrue(next!!.predictions.contains("you"))
        finish(e)
    }

    @Test fun theNewestRequestWins() {
        val e = engine()
        ready(e)
        e.await(query("warm"), timeoutMs = 5_000)
        val delivered = ArrayList<String>()
        val done = CountDownLatch(1)
        val gate = CountDownLatch(1)
        // Hold the worker so the requests pile up behind it.
        worker.execute { gate.await(5, TimeUnit.SECONDS) }
        for (typed in listOf("h", "he", "hel", "hell")) e.request(query(typed)) { synchronized(delivered) { delivered.add(it.query.typed) } }
        e.request(query("hello")) {
            synchronized(delivered) { delivered.add(it.query.typed) }
            done.countDown()
        }
        gate.countDown()
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals(listOf("hello"), delivered)
        finish(e)
    }

    @Test fun learningInvalidatesAnswersAndIsSaved() {
        val store = MemoryStore()
        val e = engine(store)
        ready(e)
        val q = query("tillo")
        val before = e.await(q, timeoutMs = 5_000)
        assertEquals("till", before!!.result.autoCorrection)
        e.learn("Tillo", TypingContext.NONE, UserHistory.EXPLICIT)
        assertNull(e.latest(q))
        val after = e.await(q, timeoutMs = 5_000)
        assertEquals("Tillo", after!!.result.autoCorrection)
        e.block("hello")
        e.await(query("x"), timeoutMs = 5_000) // runs after the block
        assertEquals(1, store.saves)
        finish(e)
        assertTrue(store.saved!!.isBlocked("hello"))
        assertEquals(UserHistory.EXPLICIT, store.saved!!.count("tillo"))
    }

    @Test fun loadsOnlyTheActiveLanguagesOnce() {
        val e = engine()
        ready(e, listOf("de", "en"))
        e.await(query("hallo", languages = listOf("de", "en")), timeoutMs = 5_000)
        e.await(query("hallo!", languages = listOf("de", "en")), timeoutMs = 5_000)
        ready(e)
        e.await(query("the", languages = listOf("en")), timeoutMs = 5_000)
        synchronized(opened) { assertEquals(listOf("de", "en"), opened) }
        // A language without a dictionary is skipped, not fatal.
        ready(e, listOf("xx"))
        val none = e.await(query("abc", languages = listOf("xx")), timeoutMs = 5_000)
        assertFalse(none!!.result.typedIsValid)
        finish(e)
    }

    /** Answers "teh" with "the" after [ms], like a [WordPredictor] on a slow phone. */
    private class SlowPredictor(private val ms: Long) : SuggestionEngine.Predictor {
        override fun suggest(typed: String, context: TypingContext, allowAutoCorrect: Boolean): WordPredictor.Result {
            Thread.sleep(ms)
            return WordPredictor.Result(typed, listOf("the"), if (typed == "teh") "the" else null, false, emptyList())
        }
        override fun predict(context: TypingContext, limit: Int): List<String> = emptyList()
        override fun emojiFor(word: String): List<String> = emptyList()
        override fun noteCommitted(word: String) {}
    }

    private fun slowEngine(predictorMs: Long, loadMs: Long = 0) = SuggestionEngine(
        openLexicon = { lang ->
            Thread.sleep(loadMs)
            Dictionaries.lexicon(lang)
        },
        store = MemoryStore(),
        deliver = direct,
        worker = worker,
        newPredictor = { _, _, _ -> SlowPredictor(predictorMs) },
    )

    private fun millisSince(started: Long) = (System.nanoTime() - started) / 1_000_000

    @Test fun spaceWaitsForTheExactAnswer() {
        val e = slowEngine(predictorMs = 60)
        ready(e)
        e.request(query("teh")) {}
        val started = System.nanoTime()
        // Space right after the key: the answer comes within the budget, so "the" is committed.
        assertEquals("the", e.await(query("teh"))?.result?.autoCorrection)
        assertTrue(millisSince(started) < SuggestionEngine.AWAIT_MS)
        finish(e)
    }

    @Test fun spaceCommitsTheWordAsTypedOnceTheBudgetRunsOut() {
        val e = slowEngine(predictorMs = 300)
        ready(e)
        e.request(query("teh")) {}
        val started = System.nanoTime()
        assertNull(e.await(query("teh")))
        val waited = millisSince(started)
        assertTrue("waited $waited ms", waited >= SuggestionEngine.AWAIT_MS - 10 && waited < 290)
        finish(e)
    }

    @Test fun spaceWaitsForDictionariesLoadingWithinItsBudget() {
        Dictionaries.lexicon("en")
        // Still loading when Space comes, done in time: the exact answer.
        val quick = slowEngine(predictorMs = 0, loadMs = 60)
        quick.prepare(listOf("en"), KeyLayout.QWERTY)
        assertEquals("the", quick.await(query("teh"))?.result?.autoCorrection)
        finish(quick)
    }

    @Test fun spaceStopsWaitingForDictionariesThatLoadTooLong() {
        val gate = CountDownLatch(1)
        val e = SuggestionEngine(
            openLexicon = { lang ->
                gate.await(5, TimeUnit.SECONDS)
                Dictionaries.lexicon(lang)
            },
            store = MemoryStore(),
            deliver = direct,
            worker = worker,
        )
        e.prepare(listOf("en"), KeyLayout.QWERTY)
        val started = System.nanoTime()
        assertNull(e.await(query("teh")))
        val waited = millisSince(started)
        assertTrue("waited $waited ms", waited >= SuggestionEngine.AWAIT_MS - 10 && waited < 1_000)
        gate.countDown()
        worker.submit {}.get(10, TimeUnit.SECONDS)
        assertEquals("the", e.await(query("teh"), timeoutMs = 5_000)?.result?.autoCorrection)
        finish(e)
    }

    @Test fun nextWordAnswersCarryEmojiForTheWordJustCommitted() {
        val e = engine()
        ready(e)
        val hello = e.await(query("", TypingContext("hello", firstOfSentence = 1)), timeoutMs = 5_000)!!
        assertTrue(hello.emoji.isNotEmpty() && hello.emoji.size <= 2)
        assertTrue(hello.predictions.isNotEmpty())
        val the = e.await(query("", TypingContext("the")), timeoutMs = 5_000)!!
        assertTrue(the.emoji.isEmpty())
        // A phrase's emoji where its last word has none: "how are you " -> 👋 ☺️.
        val howAreYou = e.await(query("", TypingContext("you", "are", third = "how", firstOfSentence = 3)), timeoutMs = 5_000)!!
        assertEquals(listOf("👋", "☺️"), howAreYou.emoji)
        finish(e)
    }

    @Test fun awaitTakesThePlaceOfTheStripsWaitingQuestion() {
        val e = engine()
        ready(e)
        val gate = CountDownLatch(1)
        worker.execute { gate.await(5, TimeUnit.SECONDS) }
        var stripAnswered = false
        e.request(query("tge")) { stripAnswered = true }
        // The worker is busy: Space gives up after its timeout instead of freezing the keys.
        assertNull(e.await(query("tge"), timeoutMs = 5))
        gate.countDown()
        assertEquals("the", e.await(query("tge"), timeoutMs = 5_000)?.result?.autoCorrection)
        assertFalse(stripAnswered)
        finish(e)
    }
}
