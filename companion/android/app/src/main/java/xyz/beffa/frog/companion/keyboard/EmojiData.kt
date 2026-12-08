package xyz.beffa.frog.companion.keyboard

import android.content.Context
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.util.concurrent.Executors

/**
 * Loads the emoji catalog and search index from assets/emoji (see tools/gen_emoji.py) on a background
 * thread, keeping only the emoji this phone's font can draw so no empty boxes ever show.
 *
 * Checking every emoji with Paint.hasGlyph takes a few hundred milliseconds, so the list of emoji the
 * font lacks is cached on disk. On later starts only those few are checked again (a font update can
 * add them); emoji a font can draw never stop being drawable.
 */
object EmojiData {
    private const val TAG = "FrogEmoji"
    private const val DIR = "emoji"

    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "frog-emoji").apply { isDaemon = true; priority = Thread.NORM_PRIORITY - 1 }
    }
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var catalog: EmojiCatalog? = null
    @Volatile private var search: EmojiSearch? = null
    @Volatile private var searchKey: String = ""

    // Main thread only: what is queued on [worker], and when a load last failed for a key.
    private val pending = HashMap<String, MutableList<() -> Unit>>()
    private val failedAt = HashMap<String, Long>()
    private const val RETRY_AFTER_MS = 30_000L

    /** The catalog when it has finished loading, else null (call [prepare]). */
    fun catalogOrNull(): EmojiCatalog? = catalog

    @Volatile private var stripFaces: StripEmoji.Faces? = null

    /** The strip's smiley faces ([StripEmoji.Faces]), loaded with (and set before) the catalog. */
    fun stripFacesOrNull(): StripEmoji.Faces? = stripFaces

    /** The search index for [languages] when it is ready, else null (call [prepare]). */
    fun searchOrNull(languages: List<SuggestionLanguage>): EmojiSearch? =
        search.takeIf { searchKey == langKey(languages) }

    /**
     * Loads the catalog, and the search index for [searchLanguages] when given, in the background if
     * they are not loaded yet. [onReady] runs on the main thread once they are available (right away
     * if they already are). The index is only built when search is first used, to keep memory low.
     *
     * Call it on the main thread. A request already queued is not queued again (its [onReady] joins
     * the queued one). When loading fails, [onReady] is not run and the same request is not retried
     * for [RETRY_AFTER_MS], so a caller that asks again from [onReady] or per keystroke cannot spin.
     */
    fun prepare(context: Context, searchLanguages: List<SuggestionLanguage>? = null, onReady: (() -> Unit)? = null) {
        val app = context.applicationContext
        val key = searchLanguages?.let(::langKey)
        if (catalog != null && (key == null || (searchKey == key && search != null))) {
            onReady?.invoke()
            return
        }
        val job = key ?: ""
        val queued = pending[job]
        if (queued != null) {
            if (onReady != null) queued.add(onReady)
            return
        }
        val failed = failedAt[job]
        if (failed != null && SystemClock.elapsedRealtime() - failed < RETRY_AFTER_MS) return
        val callbacks = ArrayList<() -> Unit>(1)
        if (onReady != null) callbacks.add(onReady)
        pending[job] = callbacks
        worker.execute {
            val ok = try {
                val cat = catalog ?: loadCatalog(app).also {
                    // The strip's smiley faces load with the catalog, so they are there whenever it is.
                    stripFaces = StripEmoji.Faces.parse(readAsset(app, "kw_en.txt").orEmpty())
                    catalog = it
                }
                if (key != null && (searchKey != key || search == null)) {
                    search = buildSearch(app, cat, searchLanguages)
                    searchKey = key
                }
                true
            } catch (t: Throwable) {
                // Includes OutOfMemoryError on a low-memory phone: give up quietly and retry later.
                Log.w(TAG, "emoji data failed to load", t)
                false
            }
            main.post {
                val done = pending.remove(job).orEmpty()
                if (ok) {
                    failedAt.remove(job)
                    done.forEach { it() }
                } else {
                    failedAt[job] = SystemClock.elapsedRealtime()
                }
            }
        }
    }

    private fun langKey(languages: List<SuggestionLanguage>): String =
        (listOf("en") + languages.map { it.locale.language }).distinct().joinToString(",")

    private fun readAsset(context: Context, name: String): String? =
        runCatching { context.assets.open("$DIR/$name").bufferedReader(Charsets.UTF_8).use { it.readText() } }.getOrNull()

    private fun loadCatalog(context: Context): EmojiCatalog {
        val text = readAsset(context, "emoji.txt") ?: return EmojiCatalog(emptyList())
        val full = EmojiCatalog.parse(text)
        val unsupported = unsupportedEmoji(context, full, text.hashCode())
        return if (unsupported.isEmpty()) full else full.filter { it !in unsupported }
    }

    private fun unsupportedEmoji(context: Context, catalog: EmojiCatalog, dataHash: Int): Set<String> {
        val paint = Paint()
        fun drawable(e: String) = runCatching { paint.hasGlyph(e) }.getOrDefault(true)
        val cache = File(context.noBackupFilesDir, "emoji_unsupported_${Integer.toHexString(dataHash)}.txt")
        val cached = runCatching { if (cache.exists()) cache.readText().split('\n').filter { it.isNotEmpty() } else null }.getOrNull()
        val result: Set<String> = if (cached != null) {
            cached.filterNot(::drawable).toSet()
        } else {
            catalog.allEmoji().filterNot(::drawable).toSet()
        }
        if (cached == null || cached.size != result.size) {
            runCatching {
                context.noBackupFilesDir.listFiles { f -> f.name.startsWith("emoji_unsupported_") && f != cache }
                    ?.forEach { it.delete() }
                cache.writeText(result.joinToString("\n"))
            }
        }
        return result
    }

    private fun buildSearch(context: Context, catalog: EmojiCatalog, languages: List<SuggestionLanguage>): EmojiSearch {
        // Order and membership come from the (font-filtered) catalog: variants and cells alike.
        val order = HashMap<String, Int>(4096)
        var i = 0
        for (cat in catalog.categories) for (cell in cat.cells) {
            order.putIfAbsent(cell.emoji, i++)
            for (v in cell.variants) order.putIfAbsent(v, i++)
        }
        val builder = EmojiSearch.Builder { order[it] }
        for (lang in (languages.map { it.locale.language } + "en").distinct()) {
            readAsset(context, "kw_$lang.txt")?.let(builder::addKeywords)
        }
        readAsset(context, "aliases.txt")?.let(builder::addAliases)
        readAsset(context, "related.txt")?.let(builder::addRelated)
        return builder.build()
    }
}
