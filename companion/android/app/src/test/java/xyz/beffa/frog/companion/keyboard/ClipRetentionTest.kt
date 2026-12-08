package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.data.DeliveryState
import xyz.beffa.frog.companion.data.Direction
import xyz.beffa.frog.companion.data.HistoryItem
import xyz.beffa.frog.companion.keyboard.ClipPanelModel.Section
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

    // The clipboard panel ---------------------------------------------------------------------------------

    @Test fun panelSectionsFollowGboardsThreeStates() {
        // Off: the card offering to turn it on, then the tips (clips or not).
        assertEquals(listOf(Section.OFF_CARD, Section.TIPS), ClipPanelModel.sections(enabled = false, pinned = 0, recent = 0))
        assertEquals(listOf(Section.OFF_CARD, Section.TIPS), ClipPanelModel.sections(enabled = false, pinned = 2, recent = 3))
        // On and empty: only the tips.
        assertEquals(listOf(Section.TIPS), ClipPanelModel.sections(enabled = true, pinned = 0, recent = 0))
        // With clips: pinned first, then recent; no tips.
        assertEquals(listOf(Section.PINNED, Section.RECENT), ClipPanelModel.sections(enabled = true, pinned = 1, recent = 1))
        assertEquals(listOf(Section.RECENT), ClipPanelModel.sections(enabled = true, pinned = 0, recent = 4))
        assertEquals(listOf(Section.PINNED), ClipPanelModel.sections(enabled = true, pinned = 4, recent = 0))
    }

    @Test fun recentIsLabelledOnlyUnderPinned() {
        val both = listOf(Section.PINNED, Section.RECENT)
        assertEquals("PINNED", ClipPanelModel.label(Section.PINNED, both))
        assertEquals("RECENT", ClipPanelModel.label(Section.RECENT, both))
        assertEquals(null, ClipPanelModel.label(Section.RECENT, listOf(Section.RECENT)))
        assertEquals("TIPS", ClipPanelModel.label(Section.TIPS, listOf(Section.TIPS)))
        assertEquals(null, ClipPanelModel.label(Section.OFF_CARD, listOf(Section.OFF_CARD, Section.TIPS)))
    }

    @Test fun tipsEndWithFrogsMacTip() {
        val paired = ClipPanelModel.tips(paired = true)
        assertEquals(ClipPanelModel.TipIcon.MAC, paired.last().icon)
        assertEquals("Copies from your Mac appear here too.", paired.last().text)
        assertTrue(ClipPanelModel.tips(paired = false).last().text.startsWith("Pair your Mac"))
        assertEquals(1, paired.count { it.icon == ClipPanelModel.TipIcon.MAC })
    }

    @Test fun staggeredGridPutsEachCardInTheShorterColumn() {
        // Gboard's tips at 3x: a card is 238 px plus 64 px per extra line, 24 px apart. Its capture has
        // the 4-line tip left, then right, right, left.
        fun card(lines: Int) = 238 + (lines - 1) * 64
        val heights = intArrayOf(card(4), card(2), card(1), card(3))
        val columns = IntArray(4)
        val tops = IntArray(4)
        val height = ClipPanelModel.place(heights, 4, 24, columns, tops)
        assertEquals(listOf(0, 1, 1, 0), columns.toList())
        assertEquals(listOf(0, 0, 326, 454), tops.toList())
        assertEquals(820, height)
        // Ties go left; nothing to place is no height.
        val c = IntArray(2)
        val t = IntArray(2)
        ClipPanelModel.place(intArrayOf(100, 100), 2, 8, c, t)
        assertEquals(listOf(0, 1), c.toList())
        assertEquals(0, ClipPanelModel.place(IntArray(0), 0, 8, IntArray(0), IntArray(0)))
    }
}
