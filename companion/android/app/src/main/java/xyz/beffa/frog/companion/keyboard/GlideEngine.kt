package xyz.beffa.frog.companion.keyboard

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import xyz.beffa.frog.companion.keyboard.glide.GestureDecoder
import xyz.beffa.frog.companion.keyboard.glide.GlideIndex
import xyz.beffa.frog.companion.keyboard.glide.GlideLexicon
import xyz.beffa.frog.companion.keyboard.glide.LearnedLexicon
import xyz.beffa.frog.companion.keyboard.glide.RankedWordList

/**
 * The keyboard service's side of glide typing: loads the word lists and builds the [GlideIndex] on a
 * background thread, decodes a finished glide on the main thread (a few milliseconds, so the word is
 * there the moment the finger lifts and always before the next key), and decodes glides in progress on
 * the background thread for the live strip, dropping results a newer request has overtaken.
 */
class GlideEngine(private val context: Context) {
    private class Indexes(val baseKey: String, val base: GlideIndex, val learned: GlideIndex?) {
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
     * plus the person's own [learned] words. Work happens in the background; [onReady] runs on the
     * main thread when the new index is in place.
     */
    fun prepare(keyChars: String, languages: List<String>, learned: List<Pair<String, Int>>, onReady: () -> Unit) {
        val baseKey = keyChars + "|" + languages.joinToString(",")
        worker.post {
            // Tasks run in order, so a repeated request finds the index the previous one built.
            val current = indexes
            val base = if (current != null && current.baseKey == baseKey) {
                current.base
            } else {
                val sources = languages.mapNotNull { lang -> loadLanguage(context, lang) }
                if (sources.isEmpty()) return@post
                GlideIndex.build(keyChars, sources)
            }
            val learnedIndex = if (learned.isEmpty()) null else GlideIndex.build(keyChars, listOf(LearnedLexicon(learned, minCount = LEARNED_MIN_COUNT)))
            indexes = Indexes(baseKey, base, learnedIndex?.takeIf { it.wordCount > 0 })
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
        return decoder.decode(stroke.keyboard, stroke.xs, stroke.ys, stroke.size, context)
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
            val result = decoder.decode(stroke.keyboard, stroke.xs, stroke.ys, stroke.size, context, max = 3)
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

    companion object {
        private val LIVE = Any()
        /** Typed this often before a word the dictionary lacks glides too. */
        private const val LEARNED_MIN_COUNT = 3

        /**
         * Where glide typing gets a language's words: today the ranked lists [WordPredictor] reads
         * (`assets/dict/<lang>.txt`, most common first). When the dictionary format changes, this is the
         * one function to swap for an adapter of the new loader.
         */
        fun loadLanguage(context: Context, lang: String): GlideLexicon? {
            val words = runCatching {
                context.assets.open("dict/$lang.txt").bufferedReader().useLines { lines ->
                    lines.map { it.trim() }.filter { it.isNotEmpty() }.toList()
                }
            }.getOrNull()
            return if (words.isNullOrEmpty()) null else RankedWordList(words)
        }
    }
}
