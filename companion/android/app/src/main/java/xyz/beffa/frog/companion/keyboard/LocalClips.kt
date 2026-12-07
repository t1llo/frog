package xyz.beffa.frog.companion.keyboard

import android.content.Context
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import xyz.beffa.frog.companion.data.DeliveryState
import xyz.beffa.frog.companion.data.Direction
import xyz.beffa.frog.companion.data.HistoryItem
import xyz.beffa.frog.companion.protocol.ClipKind
import java.io.File
import java.util.UUID

/**
 * One entry in the keyboard's clipboard panel: either a local phone clip (with optional pin) or a
 * synced clip from the paired Mac (text or image).
 */
data class ClipEntry(
    val id: String,
    val text: String?,
    val timeMillis: Long,
    val pinned: Boolean = false,
    val fromMac: Boolean = false,
    val macDelivered: Boolean = false,
    val imageUri: String? = null,
    val imageMime: String? = null,
    val imageName: String? = null,
    val localId: String? = null,
) {
    val isImage: Boolean get() = imageUri != null
}

/**
 * Pure on-device clipboard history with Gboard-style pinning, deduplication, and deletion.
 * Kept on the phone only; never sent anywhere on its own.
 */
class LocalClipHistory(private val maxUnpinned: Int = 30) {
    data class Record(
        val id: String,
        val text: String,
        val timeMillis: Long,
        val pinned: Boolean = false,
    )

    private val records = ArrayList<Record>()

    fun all(): List<Record> = records.toList()

    /** Adds or bumps [text] to the top, preserving its pinned flag if it already exists. */
    fun record(text: String, timeMillis: Long = System.currentTimeMillis()): Record? {
        val clean = text.takeIf { it.isNotBlank() && it.length <= MAX_TEXT } ?: return null
        val existingIdx = records.indexOfFirst { it.text == clean }
        val pinned = if (existingIdx >= 0) records.removeAt(existingIdx).pinned else false
        val entry = Record(UUID.randomUUID().toString(), clean, timeMillis, pinned)
        records.add(0, entry)
        trim()
        return entry
    }

    /** Pins or unpins an entry by [id], or creates a pinned record for [fallbackText] (e.g. a Mac clip). */
    fun togglePin(id: String?, fallbackText: String? = null, now: Long = System.currentTimeMillis()): Boolean {
        val idx = when {
            id != null -> records.indexOfFirst { it.id == id }
            fallbackText != null -> records.indexOfFirst { it.text == fallbackText }
            else -> -1
        }
        if (idx >= 0) {
            val cur = records[idx]
            records[idx] = cur.copy(pinned = !cur.pinned)
            trim()
            return !cur.pinned
        }
        if (!fallbackText.isNullOrBlank() && fallbackText.length <= MAX_TEXT) {
            records.add(0, Record(UUID.randomUUID().toString(), fallbackText, now, pinned = true))
            trim()
            return true
        }
        return false
    }

    fun delete(id: String?, text: String? = null): Boolean {
        val before = records.size
        records.removeAll { (id != null && it.id == id) || (text != null && it.text == text) }
        return records.size != before
    }

    /** Removes all unpinned clips while keeping pinned clips intact. */
    fun clearUnpinned(): Int {
        val before = records.size
        records.removeAll { !it.pinned }
        return before - records.size
    }

    /** Gboard's retention: unpinned phone clips older than [maxAgeMs] go; pinned ones stay. */
    fun expireUnpinned(now: Long, maxAgeMs: Long): Int {
        val before = records.size
        records.removeAll { !it.pinned && now - it.timeMillis > maxAgeMs }
        return before - records.size
    }

    private fun trim() {
        var unpinned = 0
        val it = records.iterator()
        while (it.hasNext()) {
            val r = it.next()
            if (!r.pinned) {
                unpinned++
                if (unpinned > maxUnpinned) it.remove()
            }
        }
    }

    /**
     * Merges local phone clips with synced Mac [history], deduplicating matching texts while
     * preserving pinned state and Mac origin metadata. Pinned clips come first, then newest first.
     *
     * [retention] hides what the keyboard should no longer list: phone copies (local records and
     * clips this phone sent) older than its max age, as Gboard's one-hour clipboard does, and every
     * unpinned clip from before the last "Clear". Clips received from the Mac keep Frog's own
     * history rules and never age out here.
     */
    fun mergedWith(
        history: List<HistoryItem>,
        now: Long = System.currentTimeMillis(),
        retention: ClipRetention = ClipRetention.KEEP_ALL,
    ): List<ClipEntry> {
        val byText = LinkedHashMap<String, ClipEntry>()
        val images = ArrayList<ClipEntry>()
        val pinnedTexts = records.filter { it.pinned }.mapTo(HashSet()) { it.text }
        fun hidden(time: Long, phoneCopy: Boolean, text: String?): Boolean {
            if (text != null && text in pinnedTexts) return false
            if (time <= retention.clearedBefore) return true
            val maxAge = retention.phoneMaxAgeMs ?: return false
            return phoneCopy && now - time > maxAge
        }

        for (r in records) {
            if (hidden(r.timeMillis, phoneCopy = true, text = r.text)) continue
            byText[r.text] = ClipEntry(
                id = r.id,
                text = r.text,
                timeMillis = r.timeMillis,
                pinned = r.pinned,
                localId = r.id,
            )
        }
        for (item in history) {
            val text = if (item.kind == ClipKind.TEXT) item.text else null
            if (hidden(item.timeMillis, phoneCopy = item.direction == Direction.SENT, text = text)) continue
            if (item.kind == ClipKind.IMAGE && item.uri != null) {
                images.add(
                    ClipEntry(
                        id = item.id,
                        text = null,
                        timeMillis = item.timeMillis,
                        fromMac = item.direction == Direction.RECEIVED,
                        macDelivered = item.state == DeliveryState.DELIVERED,
                        imageUri = item.uri,
                        imageMime = item.mime,
                        imageName = item.name ?: "Image",
                    ),
                )
            } else if (item.kind == ClipKind.TEXT && !item.text.isNullOrBlank()) {
                val t = item.text
                val existing = byText[t]
                if (existing != null) {
                    byText[t] = existing.copy(
                        timeMillis = maxOf(existing.timeMillis, item.timeMillis),
                        fromMac = existing.fromMac || item.direction == Direction.RECEIVED,
                        macDelivered = existing.macDelivered || item.state == DeliveryState.DELIVERED,
                    )
                } else {
                    byText[t] = ClipEntry(
                        id = item.id,
                        text = t,
                        timeMillis = item.timeMillis,
                        fromMac = item.direction == Direction.RECEIVED,
                        macDelivered = item.state == DeliveryState.DELIVERED,
                    )
                }
            }
        }
        val combined = byText.values.toList() + images
        val pinned = combined.filter { it.pinned }.sortedByDescending { it.timeMillis }
        val recent = combined.filter { !it.pinned }.sortedByDescending { it.timeMillis }
        return pinned + recent
    }

    fun encode(): String = buildJsonArray {
        for (r in records) {
            add(
                buildJsonObject {
                    put("id", r.id)
                    put("text", r.text)
                    put("time", r.timeMillis)
                    put("pinned", r.pinned)
                },
            )
        }
    }.toString()

    companion object {
        const val MAX_TEXT = 20_000

        fun decode(raw: String?, maxUnpinned: Int = 30): LocalClipHistory = LocalClipHistory(maxUnpinned).apply {
            if (raw.isNullOrBlank()) return@apply
            runCatching {
                val arr = Json.parseToJsonElement(raw) as? JsonArray ?: return@apply
                for (el in arr) {
                    val o = el as? JsonObject ?: continue
                    val id = (o["id"] as? JsonPrimitive)?.contentOrNull ?: continue
                    val text = (o["text"] as? JsonPrimitive)?.contentOrNull ?: continue
                    val time = (o["time"] as? JsonPrimitive)?.longOrNull ?: 0L
                    val pinned = (o["pinned"] as? JsonPrimitive)?.booleanOrNull ?: false
                    records.add(Record(id, text, time, pinned))
                }
                trim()
            }
        }
    }
}

/**
 * What the clipboard panel still lists. [phoneMaxAgeMs] ages out unpinned phone copies (null keeps
 * them); [clearedBefore] hides every unpinned clip at or before that time (the last "Clear").
 */
data class ClipRetention(val phoneMaxAgeMs: Long?, val clearedBefore: Long) {
    companion object {
        /** Gboard deletes unpinned clipboard items after one hour. */
        const val GBOARD_MAX_AGE_MS = 60 * 60_000L
        val KEEP_ALL = ClipRetention(phoneMaxAgeMs = null, clearedBefore = Long.MIN_VALUE)
    }
}

/** Persists [LocalClipHistory] to `local_clips.json` in the app's private files directory. */
class LocalClipStore(context: Context) {
    private val file = File(context.applicationContext.filesDir, "local_clips.json")
    val history: LocalClipHistory = LocalClipHistory.decode(runCatching { if (file.exists()) file.readText() else null }.getOrNull())

    fun record(text: String) {
        if (history.record(text) != null) save()
    }

    fun togglePin(entry: ClipEntry) {
        history.togglePin(entry.localId, entry.text)
        save()
    }

    fun delete(entry: ClipEntry) {
        if (history.delete(entry.localId, entry.text)) save()
    }

    fun clearUnpinned() {
        if (history.clearUnpinned() > 0) save()
    }

    fun expire(now: Long, maxAgeMs: Long) {
        if (history.expireUnpinned(now, maxAgeMs) > 0) save()
    }

    /** Pins or unpins every entry in [entries] the same way: all pinned unless all already are. */
    fun setPinned(entries: List<ClipEntry>, pinned: Boolean) {
        var changed = false
        for (e in entries) {
            if (e.isImage || e.pinned == pinned) continue
            history.togglePin(e.localId, e.text)
            changed = true
        }
        if (changed) save()
    }

    private fun save() {
        runCatching {
            val tmp = File(file.parentFile, "local_clips.json.tmp")
            tmp.writeText(history.encode())
            tmp.renameTo(file)
        }
    }
}
