package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The on-device typing-quality eval (tools/keyboard_quality.py, run by the lead on an emulator) replayed on
 * the JVM in its exact order, against the real `assets/dict/en.dict` and one [UserHistory] that keeps what
 * each step taught, as the phone's keyboard does between `reset_learning` and the end of the run:
 *
 * 1. AUTOCORRECT: each word typed in a fresh field and committed with Space, so the keyboard learns the
 *    word Space committed ("abuot" -> "about") at a sentence start.
 * 2. GLIDE and GLIDE_HARD: each word glided into a fresh field, learned as committed.
 * 3. PREDICT: each context typed into a fresh field word by word (Space autocorrects, "i" -> "I"), then the
 *    centre slot of the strip is tapped and learned as a picked prediction, right or wrong, in list order.
 *
 * The lists are copies of the script's; keep them in step with it.
 */
class DeviceEvalReplayTest {
    private class Run(val autocorrectWrong: List<String>, val predict: List<String>) {
        val hits: Int get() = predict.count { it.startsWith("+") }
        fun hit(context: String): Boolean = predict.any { it.startsWith("+ '$context'") }
    }

    private fun english(history: UserHistory) = WordPredictor(listOf(Dictionaries.lexicon("en")), history, KeyLayout.QWERTY)

    /** Steps 1 and 2: the words the run commits before its predictions. Returns the corrections Space got wrong. */
    private fun commitWords(p: WordPredictor, history: UserHistory): List<String> {
        val wrong = ArrayList<String>()
        for ((typed, want) in AUTOCORRECT) {
            val committed = p.suggest(typed, TypingContext.START).autoCorrection ?: typed
            if (committed != want) wrong.add("$typed -> $committed (want $want)")
            history.learn(committed, null, 1, sentenceStart = true)
        }
        for (word in GLIDE + GLIDE_HARD) history.learn(word, null, 1, sentenceStart = true)
        return wrong
    }

    /** Types [typed] word by word into a fresh field (learning each word when [history] is given); the context after it. */
    private fun type(p: WordPredictor, typed: String, history: UserHistory?): TypingContext {
        var context = TypingContext.START
        for (word in typed.trim().split(' ')) {
            val committed = p.suggest(word, context).autoCorrection ?: word
            history?.learn(committed, context.previous, 1, context.sentenceStart, context.secondWord)
            context = context.then(committed)
        }
        return context
    }

    private fun centre(p: WordPredictor, context: TypingContext): String =
        TextRules.arrangePredictions(p.predict(context, 3)).words.getOrElse(1) { "" }

    private fun replay(history: UserHistory = UserHistory()): Run {
        val p = english(history)
        val wrong = commitWords(p, history)
        val lines = PREDICT.map { (typed, want) ->
            val context = type(p, typed, history)
            val centre = centre(p, context)
            history.learn(centre, context.previous, 1, false, context.secondWord, picked = true)
            (if (UserHistory.keyOf(centre) == want) "+ " else "- ") + "'$typed' -> $centre (want $want)"
        }
        return Run(wrong, lines)
    }

    @Test fun replayOfTheDeviceEvalBeatsGboard() {
        val run = replay()
        println("device replay: autocorrect ${AUTOCORRECT.size - run.autocorrectWrong.size}/${AUTOCORRECT.size} " +
            "${run.autocorrectWrong}, predict ${run.hits}/${PREDICT.size}\n" + run.predict.joinToString("\n"))
        assertTrue("autocorrect: ${run.autocorrectWrong}", run.autocorrectWrong.isEmpty())
        assertTrue("predict ${run.hits}/${PREDICT.size}", run.hits >= PREDICT_TARGET)
        assertTrue("'talk to you ' -> later", run.hit("talk to you "))
        assertTrue("'call me ' -> when", run.hit("call me "))
    }

    /**
     * Words learned without a context (the run's corrected and glided words, and "about" typed many times
     * more) never lift a prediction over what the context's n-grams give: every centre word stays.
     */
    @Test fun wordsLearnedWithoutTheContextNeverBeatIt() {
        val fresh = english(UserHistory())
        val history = UserHistory()
        val learned = english(history)
        commitWords(learned, history)
        repeat(20) { history.learn("about", null, 1, sentenceStart = true) }
        for ((typed, _) in PREDICT) {
            assertEquals(typed, centre(fresh, type(fresh, typed, null)), centre(learned, type(learned, typed, null)))
        }
    }

    /**
     * The run's picks after "... you" ("what are you " -> doing, "are you " -> doing) are continuations of
     * "you" alone for "can you ", whose own n-grams the dictionaries know: they may re-rank its best words,
     * never bring in one of their own.
     */
    @Test fun picksAfterOtherContextsNeverTakeOverAKnownOne() {
        val history = UserHistory()
        replay(history)
        val p = english(history)
        val fresh = english(UserHistory())
        for (typed in listOf("can you ", "thank you ", "talk to you ", "see you ")) {
            val before = fresh.predict(type(fresh, typed, null), 8)
            val after = p.predict(type(p, typed, null), 3)
            assertTrue("'$typed' -> $after (fresh top 8: $before)", after.all { it in before })
        }
        assertTrue(p.predict(type(p, "can you ", null), 3).none { it == "doing" })
    }

    /**
     * The capture's typing scene: "hello how are you helo", then four Delete taps take "helo" back. Gboard
     * then predicts the word after "you" again (I, doing, in); the keyboard asks the same next-word question,
     * whether its mirror holds the text or only the word's own context does. After "Hi. " the strip shows
     * its toolbar instead.
     */
    @Test fun deletingTheTypedWordBackPredictsTheNextWordAgain() {
        val p = english(UserHistory())
        for (keepsReads in listOf(true, false)) {
            val rig = TypingRig(mirrorKeepsReads = keepsReads)
            rig.type("hello how are you helo")
            rig.deliverAll()
            repeat(4) { rig.delete() }
            rig.deliverAll()
            assertEquals("hello how are you ", rig.editor.text.toString())
            val context = rig.nextWordContext
            assertEquals("next-word question (mirror text known: $keepsReads)", "you", context?.previous)
            assertEquals("are", context?.beforePrevious)
            val predicted = p.predict(context!!, 3)
            println("'hello how are you ' after deleting 'helo' -> $predicted")
            assertTrue(predicted.isNotEmpty())

            val hi = TypingRig(mirrorKeepsReads = keepsReads)
            hi.type("Hi. x")
            hi.delete()
            assertTrue(hi.lastCommittedWord!!.sentenceStart)
            assertNull("a sentence start shows the toolbar", hi.nextWordContext)

            // Mid-token there is no next word to predict: "me@x" back to "me@".
            val glued = TypingRig(mirrorKeepsReads = keepsReads)
            glued.type("me@x")
            glued.delete()
            assertNull(glued.lastCommittedWord)
        }
    }

    companion object {
        /** Gboard scored 14/20 on the phone; this replay must stay ahead of it. */
        const val PREDICT_TARGET = 16

        /** tools/keyboard_quality.py AUTOCORRECT: typed (tapped exactly), expected; the last five must stay. */
        val AUTOCORRECT = listOf(
            "teh" to "the", "helo" to "hello", "recieve" to "receive", "becuase" to "because", "definately" to "definitely",
            "wierd" to "weird", "tommorow" to "tomorrow", "occured" to "occurred", "seperate" to "separate", "untill" to "until",
            "thier" to "their", "freind" to "friend", "beleive" to "believe", "jsut" to "just", "taht" to "that",
            "waht" to "what", "knwo" to "know", "yuo" to "you", "hte" to "the", "adn" to "and",
            "dont" to "don't", "im" to "I'm", "i" to "I", "cant" to "can't", "wont" to "won't",
            "thnaks" to "thanks", "tgis" to "this", "wprld" to "world", "peopel" to "people", "realy" to "really",
            "goign" to "going", "abuot" to "about", "meetign" to "meeting", "tomorow" to "tomorrow", "woudl" to "would",
            "the" to "the", "cat" to "cat", "quaint" to "quaint", "zephyr" to "zephyr", "its" to "its",
        )

        /** tools/keyboard_quality.py GLIDE and GLIDE_HARD (each glided right on the phone). */
        val GLIDE = listOf(
            "hello", "world", "the", "keyboard", "quick", "brown", "typing", "gesture", "android", "phone", "message",
            "tomorrow", "meeting", "thanks", "great", "sounds", "good", "love", "you", "because", "people", "really",
            "think", "about", "little", "before", "should", "coffee", "weekend", "dinner",
        )
        val GLIDE_HARD = listOf(
            "hello", "world", "thanks", "tomorrow", "meeting", "because", "people", "really", "little", "coffee",
            "weekend", "dinner", "awesome", "probably", "actually", "something", "everything", "beautiful", "question",
            "important", "yesterday", "together", "remember", "different", "birthday", "morning", "tonight", "later",
            "pretty", "sorry",
        )

        /** tools/keyboard_quality.py PREDICT, in its order: context typed, expected centre word. */
        val PREDICT = NextWordEvalTest.EVAL
    }
}
