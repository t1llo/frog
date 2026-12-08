package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Next-word prediction against the real `assets/dict/en.dict`, scored like the on-device quality eval
 * (tools/keyboard_quality.py): type the context, take the word the strip puts in the centre slot.
 *
 * [EVAL] is that eval's context list. [HOLD_OUT] is a separate set of everyday contexts written before
 * any tuning and never tuned against: it guards the model from fitting the eval's 20 phrases only.
 * The messages written for Frog in tools/build_dictionaries.py stay out of both sets' contexts
 * ([curatedChatStaysOutOfTheEvalContexts]); the everyday messages of tools/phrases_en.tsv stay out of the
 * hold-out's ([phraseListStaysOutOfTheHoldOutContexts]), so the hold-out measures the corpora, not a list that
 * knows the answers.
 */
class NextWordEvalTest {
    private fun english(history: UserHistory = UserHistory()) =
        WordPredictor(listOf(Dictionaries.lexicon("en")), history, KeyLayout.QWERTY)

    private fun predictions(p: WordPredictor, typed: String): List<String> = p.predict(TextRules.typingContext(typed))

    /** The word the strip shows in its centre slot after [typed], as the eval taps it. */
    private fun centre(p: WordPredictor, typed: String): String =
        TextRules.arrangePredictions(predictions(p, typed)).words.getOrElse(1) { "" }

    private fun hits(p: WordPredictor, cases: List<Pair<String, String>>): List<String> =
        cases.map { (typed, want) ->
            val got = centre(p, typed)
            (if (UserHistory.keyOf(got) == want) "+ " else "- ") + "'$typed' -> $got (want $want)"
        }

    private fun score(lines: List<String>) = lines.count { it.startsWith("+") }

    @Test fun freshKeyboardPassesTheEval() {
        val fresh = hits(english(), EVAL)
        println("eval fresh: ${score(fresh)}/${EVAL.size}\n" + fresh.joinToString("\n"))
        assertTrue("eval fresh ${score(fresh)}/${EVAL.size}", score(fresh) >= EVAL_TARGET)
    }

    @Test fun holdOutFindsTheExpectedWordInTheTopThree() {
        val p = english()
        val top3 = HOLD_OUT.map { (typed, want) ->
            val got = predictions(p, typed).take(3).map(UserHistory::keyOf)
            (if (got.any { it in want }) "+ " else "- ") + "'$typed' -> $got (want ${want.joinToString("|")})"
        }
        println("hold-out top-3: ${score(top3)}/${HOLD_OUT.size}\n" + top3.joinToString("\n"))
        assertTrue("hold-out ${score(top3)}/${HOLD_OUT.size}", score(top3) * 100 >= HOLD_OUT.size * HOLD_OUT_PERCENT)
    }

    /**
     * The eval run twice on one keyboard, as tools/keyboard_quality.py does on a phone: pass 1 types each
     * context (every word committed with Space, autocorrected as Space would) and taps the centre word, which
     * the keyboard learns as a pick, right or wrong. Pass 2 must still pass: what was learned may not crowd
     * out the dictionaries' continuations: every fresh hit stays a hit, and the picks after "... you " leave
     * "talk to you " as it was.
     */
    @Test fun learningFromTheFirstPassKeepsTheSecondPassing() {
        val history = UserHistory()
        val p = english(history)
        val fresh = hits(p, EVAL)
        val talkToYou = centre(p, "talk to you ")
        for ((typed, _) in EVAL) {
            var context = TypingContext.START
            for (word in typed.trim().split(' ')) {
                val committed = p.suggest(word, context).autoCorrection ?: word
                history.learn(committed, context.previous, 1, context.sentenceStart, context.secondWord)
                context = context.then(committed)
            }
            history.learn(centre(p, typed), context.previous, 1, false, context.secondWord, picked = true)
        }
        val second = hits(p, EVAL)
        println("eval pass 2: ${score(second)}/${EVAL.size}\n" + second.joinToString("\n"))
        assertTrue("eval pass 2 ${score(second)}/${EVAL.size}", score(second) >= EVAL_TARGET)
        val lost = EVAL.indices.filter { fresh[it].startsWith("+") && !second[it].startsWith("+") }.map { EVAL[it].first }
        assertTrue("fresh hits lost in pass 2: $lost", lost.isEmpty())
        assertEquals(talkToYou, centre(p, "talk to you "))
    }

    /**
     * No message written for Frog (CURATED_CHAT in tools/build_dictionaries.py) contains an [EVAL] or
     * [HOLD_OUT] context followed by a word, nor a context's last word followed by an expected word
     * ("you later"): the list may neither teach the two sets their answers nor push other words into them.
     */
    @Test fun curatedChatStaysOutOfTheEvalContexts() {
        val script = File("../tools/build_dictionaries.py").readText()
        val block = Regex("CURATED_CHAT = \\{\\s*'en': \"\"\"(.*?)\"\"\"", RegexOption.DOT_MATCHES_ALL).find(script)
            ?.groupValues?.get(1) ?: error("CURATED_CHAT['en'] not found in build_dictionaries.py")
        val messages = block.split('|', '\n').map { it.trim() }.filter { it.isNotEmpty() }
        assertTrue("CURATED_CHAT parsed ${messages.size} messages", messages.size > 20)
        val cases = EVAL.map { (typed, want) -> typed to setOf(want) } + HOLD_OUT
        val leaks = messages.flatMap { message ->
            val words = message.split(' ').filter { it.isNotEmpty() }
            cases.mapNotNull { (typed, want) ->
                val context = typed.trim().split(' ')
                val followed = (0 until words.size - context.size).any { words.subList(it, it + context.size) == context }
                val answered = want.any { w -> (0 until words.size - 1).any { words[it] == context.last() && words[it + 1] == w } }
                if (followed || answered) "'$message' touches '$typed'" else null
            }
        }
        assertTrue(leaks.joinToString("\n"), leaks.isEmpty())
    }

    /**
     * The everyday messages of tools/phrases_en.tsv cover chat in general, the eval's contexts among it
     * ("talk to you later"), but never a [HOLD_OUT] context followed by a word: the hold-out keeps measuring
     * how the model does on contexts nobody wrote an answer for.
     */
    @Test fun phraseListStaysOutOfTheHoldOutContexts() {
        val lines = File("../tools/phrases_en.tsv").readLines().filter { it.isNotBlank() && !it.startsWith("#") }
        assertTrue("phrases_en.tsv has ${lines.size} messages", lines.size > 100)
        val leaks = lines.flatMap { line ->
            val words = line.substringBefore('\t').trim().split(' ').filter { it.isNotEmpty() }
            HOLD_OUT.mapNotNull { (typed, _) ->
                val context = typed.trim().split(' ')
                val followed = (0 until words.size - context.size).any { words.subList(it, it + context.size) == context }
                if (followed) "'$line' continues '$typed'" else null
            }
        }
        assertTrue(leaks.joinToString("\n"), leaks.isEmpty())
    }

    companion object {
        /**
         * Gboard scored 14/20 on [EVAL]. The corpora alone give 13: the misses are continuations the task
         * dialogs and Tatoeba prefer ("i am looking", "can you tell"). With the everyday messages of
         * tools/phrases_en.tsv the fresh keyboard gives 16.
         */
        const val EVAL_TARGET = 15
        const val HOLD_OUT_PERCENT = 60

        /** tools/keyboard_quality.py PREDICT: context typed, expected centre word. */
        val EVAL = listOf(
            "how are " to "you", "thank " to "you", "see you " to "tomorrow", "i am " to "going",
            "what are you " to "doing", "good " to "morning", "let me " to "know", "i will " to "be",
            "on my " to "way", "happy " to "birthday", "are you " to "free", "i love " to "you",
            "talk to you " to "later", "have a " to "good", "do you " to "want", "i do not " to "know",
            "call me " to "when", "where are " to "you", "can you " to "send", "sounds " to "good",
        )

        /**
         * Everyday contexts that are not in [EVAL] (nor share its last two words), each with the words a
         * phone keyboard is expected to offer among its three predictions. Written before tuning; keep it fixed.
         */
        val HOLD_OUT: List<Pair<String, Set<String>>> = listOf(
            "nice to " to setOf("meet", "see"),
            "what time " to setOf("is", "do"),
            "i miss " to setOf("you"),
            "be right " to setOf("back"),
            "as soon as " to setOf("possible"),
            "in the " to setOf("morning", "world", "same", "end", "middle"),
            "thanks for " to setOf("the", "your"),
            "how was " to setOf("your"),
            "i don't " to setOf("know"),
            "i'm not " to setOf("sure"),
            "no " to setOf("problem"),
            "of " to setOf("course"),
            "looking forward to " to setOf("it", "seeing"),
            "take " to setOf("care"),
            "have a nice " to setOf("day"),
            "happy new " to setOf("year"),
            "merry " to setOf("christmas"),
            "on the " to setOf("way", "other", "phone"),
            "i can't " to setOf("wait", "believe"),
            "i hope " to setOf("you"),
            "sorry for " to setOf("the"),
            "oh my " to setOf("god"),
            "how about " to setOf("you", "we", "the", "tomorrow"),
            "what's " to setOf("up", "the", "your"),
            "thank you so " to setOf("much"),
            "that sounds " to setOf("good", "great"),
            "in a " to setOf("few", "bit", "minute"),
            "how's it " to setOf("going"),
            "a lot " to setOf("of"),
            "by the " to setOf("way"),
            "right " to setOf("now"),
            "for a " to setOf("while", "few", "bit", "long"),
            "don't " to setOf("worry", "know"),
            "feel " to setOf("free", "better", "like"),
            "i'm so " to setOf("sorry", "happy", "excited", "proud"),
            "kind " to setOf("of"),
            "make " to setOf("sure"),
            "pick you " to setOf("up"),
            "what is " to setOf("the", "your", "it"),
            "give me " to setOf("a"),
            "tell me " to setOf("about", "what", "when"),
            "can't " to setOf("wait"),
            "would you " to setOf("like"),
            "i just " to setOf("wanted", "got"),
            "at the " to setOf("moment", "same", "end"),
            "i'll be " to setOf("there", "home", "back"),
            "it was " to setOf("a", "great", "nice", "so"),
            "just a " to setOf("minute", "second", "bit", "little", "few"),
            "all the " to setOf("best", "time"),
            "i need " to setOf("to", "a"),
            "want to " to setOf("go", "be", "get", "see"),
            "let's " to setOf("go", "do", "get", "see"),
        )
    }
}
