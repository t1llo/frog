package xyz.beffa.frog.companion.keyboard

import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import xyz.beffa.frog.companion.keyboard.glide.CoreWords
import xyz.beffa.frog.companion.keyboard.glide.GestureDecoder
import xyz.beffa.frog.companion.keyboard.glide.GlideIndex
import xyz.beffa.frog.companion.keyboard.glide.GlideLexicon
import xyz.beffa.frog.companion.keyboard.glide.GlideRules
import xyz.beffa.frog.companion.keyboard.glide.GlideStrokeLog
import xyz.beffa.frog.companion.keyboard.glide.LearnedLexicon

/**
 * The keyboard service's side of glide typing: builds the [GlideIndex] from the dictionary's words on a
 * background thread, decodes a finished glide on the main thread (well under a millisecond, so the word
 * is there the moment the finger lifts and always before the next key), and decodes glides in progress
 * on the background thread for the live strip, dropping results a newer request has overtaken.
 */
class GlideEngine {
    private class Indexes(
        val baseKey: String,
        val base: GlideIndex,
        val learned: GlideIndex?,
        val sources: List<GlideLexicon>,
        /** For the debug stroke log only: the languages and the learned words this index was built from. */
        val languages: List<String>,
        val learnedWords: List<Pair<String, Int>>,
    ) {
        val all: List<GlideIndex> = listOfNotNull(base, learned)
    }

    private val thread = HandlerThread("frog-glide").apply { start() }
    private val worker = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var indexes: Indexes? = null
    private var mainDecoder: GestureDecoder? = null
    private var mainDecoderFor: Indexes? = null

    // Worker-thread only.
    private var workerDecoder: GestureDecoder? = null
    private var workerDecoderFor: Indexes? = null

    // Main-thread only.
    private var liveSeq = 0

    /** True once words are indexed and a glide can be decoded. */
    val ready: Boolean get() = indexes != null

    /**
     * Readies decoding for a layout whose letter keys type [keyChars], in [languages] (primary first),
     * whose words [lexiconFor] gives (it is called on the background thread, so it must only read
     * loaded, immutable data), plus the person's own [learned] words. [onReady] runs on the main
     * thread once the new index is in place, or once glide has been found to have no words for these
     * languages (then [ready] is false).
     */
    fun prepare(
        keyChars: String,
        languages: List<String>,
        lexiconFor: (String) -> GlideLexicon?,
        learned: List<Pair<String, Int>>,
        onReady: () -> Unit,
    ) {
        val baseKey = keyChars + "|" + languages.joinToString(",")
        worker.post {
            // Tasks run in order, so a repeated request finds the index the previous one built.
            val reused = indexes?.takeIf { it.baseKey == baseKey }
            val sources = reused?.sources ?: languages.mapNotNull { lang -> CoreWords.withCoreWords(lang, lexiconFor(lang)) }
            val base = reused?.base ?: sources.takeIf { it.isNotEmpty() }?.let { GlideIndex.build(keyChars, it) }
            if (base == null || base.wordCount == 0) {
                // A dictionary this layout can't spell (or a format the adapter no longer reads): glide
                // stays off rather than swallowing strokes it can never turn into words.
                Log.w(TAG, "no glide words for $languages on keys '$keyChars'; glide typing is off")
                indexes = null
            } else {
                // The person's own words are common to them: the strip shows them while a glide is drawn.
                val learnedIndex = if (learned.isEmpty()) null else GlideIndex.build(keyChars, listOf(LearnedLexicon(learned, minCount = LEARNED_MIN_COUNT)), commonFrom = Float.NEGATIVE_INFINITY)
                val learnedWords = learned.filter { it.second >= LEARNED_MIN_COUNT }
                indexes = Indexes(baseKey, base, learnedIndex?.takeIf { it.wordCount > 0 }, sources, languages, learnedWords)
            }
            main.post { onReady() }
        }
    }

    /** Words for a finished glide, best first. Main thread. */
    fun decode(stroke: GlideStroke, context: GestureDecoder.Context?): List<GestureDecoder.Candidate> {
        val current = indexes ?: return emptyList()
        val decoder = mainDecoder?.takeIf { mainDecoderFor === current }
            ?: GestureDecoder(current.all).also {
                mainDecoder = it
                mainDecoderFor = current
            }
        // The word and, for the strip, at least two alternatives (a second, wider look when the first
        // finds fewer; about a millisecond at most, once per glide).
        val result = decoder.decodeWithAlternatives(stroke.keyboard, stroke.xs, stroke.ys, stroke.size, context)
        // Debug builds only, and off unless enabled (adb shell setprop log.tag.FrogGlideStroke DEBUG): the
        // glide and all the decode used, as a JVM fixture line.
        if (GlideStrokeTap.enabled()) {
            val predictions = (context as? GlideRules.PredictionContext)?.predictions.orEmpty()
            GlideStrokeTap.log(
                GlideStrokeLog.format(
                    stroke.keyboard, stroke.xs, stroke.ys, stroke.size, result.map { it.word },
                    current.languages, predictions, current.learnedWords,
                ),
            )
        }
        return result
    }

    /**
     * The dictionary's emoji for a glided [word], from the first language that has some: the ones typing
     * the word offers, of which [StripEmoji] picks the strip's one, as after typing it ("hello" -> 🤗,
     * "world" -> 🌍, as Gboard after a glide). Main thread.
     */
    fun emojiFor(word: String): List<String> {
        val current = indexes ?: return emptyList()
        for (source in current.sources) {
            val emoji = source.emojiFor(word)
            if (emoji.isNotEmpty()) return emoji
        }
        return emptyList()
    }

    /** Decodes a glide still in progress in the background; [onResult] runs on the main thread unless overtaken. */
    fun decodeLive(stroke: GlideStroke, context: GestureDecoder.Context?, onResult: (List<GestureDecoder.Candidate>) -> Unit) {
        val seq = ++liveSeq
        worker.removeCallbacksAndMessages(LIVE)
        worker.postAtTime({
            val current = indexes ?: return@postAtTime
            val decoder = workerDecoder?.takeIf { workerDecoderFor === current }
                ?: GestureDecoder(current.all).also {
                    workerDecoder = it
                    workerDecoderFor = current
                }
            // Enough candidates, looking far enough below the best, for GlideRules.liveGuess to pass over
            // rare words half the path happens to fit.
            val result = decoder.decode(stroke.keyboard, stroke.xs, stroke.ys, stroke.size, context, max = LIVE_CANDIDATES, margin = GlideRules.LIVE_DECODE_MARGIN)
            main.post { if (seq == liveSeq) onResult(result) }
        }, LIVE, SystemClock.uptimeMillis())
    }

    /** Drops pending live results (the glide ended or was cancelled). */
    fun cancelLive() {
        liveSeq++
        worker.removeCallbacksAndMessages(LIVE)
    }

    fun close() {
        cancelLive()
        thread.quitSafely()
    }

    private companion object {
        const val TAG = "FrogGlide"
        val LIVE = Any()
        const val LIVE_CANDIDATES = 12
        /** Typed this often before a word the dictionary lacks glides too. */
        const val LEARNED_MIN_COUNT = 3
    }
}
