package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.data.DeliveryState
import xyz.beffa.frog.companion.data.Direction
import xyz.beffa.frog.companion.data.HistoryItem
import xyz.beffa.frog.companion.protocol.ClipKind

class ClipRetentionTest {
    private val hour = ClipRetention.GBOARD_MAX_AGE_MS
    private val now = 10 * hour

    private fun item(id: String, text: String, at: Long, direction: Direction) = HistoryItem(
        id = id,
        direction = direction,
        kind = ClipKind.TEXT,
        mime = "text/plain",
        name = null,
        size = text.length.toLong(),
        preview = text,
        text = text,
        uri = null,
        timeMillis = at,
        state = DeliveryState.DELIVERED,
    )

    private val gboard = ClipRetention(phoneMaxAgeMs = hour, clearedBefore = Long.MIN_VALUE)

    @Test fun unpinnedPhoneClipsExpireAfterAnHourPinnedStay() {
        val h = LocalClipHistory()
        h.record("old", now - hour - 1)
        h.record("fresh", now - 1_000)
        h.record("kept", now - 5 * hour)
        h.togglePin(null, "kept")
        assertEquals(1, h.expireUnpinned(now, hour))
        assertEquals(listOf("kept", "fresh"), h.all().map { it.text }.sortedDescending())
    }

    @Test fun mergeHidesOldPhoneCopiesButKeepsMacClips() {
        val h = LocalClipHistory()
        h.record("phone old", now - 2 * hour)
        h.record("phone new", now - 60_000)
        val history = listOf(
            item("m1", "from mac", now - 5 * hour, Direction.RECEIVED),
            item("s1", "sent old", now - 3 * hour, Direction.SENT),
            item("s2", "sent new", now - 1_000, Direction.SENT),
        )
        val texts = h.mergedWith(history, now, gboard).map { it.text }
        assertTrue("from mac" in texts)
        assertTrue("phone new" in texts)
        assertTrue("sent new" in texts)
        assertTrue("phone old" !in texts)
        assertTrue("sent old" !in texts)
    }

    @Test fun clearHidesMacClipsFromBeforeTheClearButNotPinnedOnes() {
        val h = LocalClipHistory()
        h.record("pinned", now - 4 * hour)
        h.togglePin(null, "pinned")
        val clearedAt = now - hour
        val history = listOf(
            item("m1", "mac before", now - 2 * hour, Direction.RECEIVED),
            item("m2", "pinned", now - 2 * hour, Direction.RECEIVED),
            item("m3", "mac after", now - 10, Direction.RECEIVED),
        )
        val merged = h.mergedWith(history, now, ClipRetention(phoneMaxAgeMs = null, clearedBefore = clearedAt))
        assertEquals(listOf("pinned", "mac after"), merged.map { it.text })
        assertTrue(merged.first().pinned)
        assertTrue(merged.first().fromMac)
    }

    @Test fun keepAllShowsEverything() {
        val h = LocalClipHistory()
        h.record("ancient", 0)
        assertEquals(listOf("ancient"), h.mergedWith(emptyList(), now).map { it.text })
    }
}
