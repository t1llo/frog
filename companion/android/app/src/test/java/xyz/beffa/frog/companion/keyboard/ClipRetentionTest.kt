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

    @Test fun panelListsPhoneClipsForAnHourAndPinnedOnesForGood() {
        val h = LocalClipHistory()
        h.record("just in time", now - hour + 1_000)
        h.record("too old", now - hour - 1_000)
        h.record("pinned long ago", now - 6 * hour)
        h.togglePin(null, "pinned long ago")
        val shown = h.mergedWith(emptyList(), now, gboard)
        assertEquals(listOf("pinned long ago", "just in time"), shown.map { it.text })
        assertTrue(shown.first().pinned)
        // An hour later the fresh one is gone too; the pinned one is still there.
        val later = h.mergedWith(emptyList(), now + hour, gboard)
        assertEquals(listOf("pinned long ago"), later.map { it.text })
        // Expiring the store itself drops the same clips and keeps the pinned one.
        assertEquals(2, h.expireUnpinned(now + hour, hour))
        assertEquals(listOf("pinned long ago"), h.all().map { it.text })
    }

    @Test fun twoCopiesInARowStayTwoClips() {
        // Gboard's capture once showed "Call Anna backMeeting at 5pm in room 4": a real earlier copy
        // of the joined text, never two copies merged by the history.
        val h = LocalClipHistory()
        h.record("Call Anna back", now - 2_000)
        h.record("Meeting at 5pm in room 4", now - 1_000)
        assertEquals(listOf("Meeting at 5pm in room 4", "Call Anna back"), h.all().map { it.text })
        val shown = h.mergedWith(emptyList(), now, gboard)
        assertEquals(listOf("Meeting at 5pm in room 4", "Call Anna back"), shown.map { it.text })
        // Copying the first one again moves it up instead of adding a third tile.
        h.record("Call Anna back", now)
        assertEquals(listOf("Call Anna back", "Meeting at 5pm in room 4"), h.all().map { it.text })
        // The saved history reads back as the same two clips.
        val again = LocalClipHistory.decode(h.encode())
        assertEquals(listOf("Call Anna back", "Meeting at 5pm in room 4"), again.all().map { it.text })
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
        // With clips: pinned first, then recent, and Gboard's tips still below them.
        assertEquals(listOf(Section.PINNED, Section.RECENT, Section.TIPS), ClipPanelModel.sections(enabled = true, pinned = 1, recent = 1))
        assertEquals(listOf(Section.RECENT, Section.TIPS), ClipPanelModel.sections(enabled = true, pinned = 0, recent = 4))
        assertEquals(listOf(Section.PINNED, Section.TIPS), ClipPanelModel.sections(enabled = true, pinned = 4, recent = 0))
    }

    @Test fun everyListOfCardsIsLabelled() {
        // Gboard labels recent clips also when nothing is pinned ("RECENT" over a lone clip).
        assertEquals("PINNED", ClipPanelModel.label(Section.PINNED))
        assertEquals("RECENT", ClipPanelModel.label(Section.RECENT))
        assertEquals("TIPS", ClipPanelModel.label(Section.TIPS))
        assertEquals(null, ClipPanelModel.label(Section.OFF_CARD))
    }

    @Test fun cardMetricsMatchGboardAtThreePxPerDp() {
        fun px(dp: Float) = Math.round(dp * 3f)
        // Clips: 136 px for one line, 200 for two (Gboard's 'Call Anna back' card is y 1727-1862).
        assertEquals(136, px(ClipPanelModel.cardHeightDp(1, ClipPanelModel.CLIP_FIRST_BASELINE_DP)))
        assertEquals(200, px(ClipPanelModel.cardHeightDp(2, ClipPanelModel.CLIP_FIRST_BASELINE_DP)))
        // Tips: 238 px for one line, 302 for two ('Tap on a clip to paste it in the text box.').
        assertEquals(238, px(ClipPanelModel.cardHeightDp(1, ClipPanelModel.TIP_FIRST_BASELINE_DP)))
        assertEquals(302, px(ClipPanelModel.cardHeightDp(2, ClipPanelModel.TIP_FIRST_BASELINE_DP)))
        // Panel top 1671: RECENT's baseline 1700, its first card 1727; TIPS' baseline 65 px under the
        // cards (1863 -> 1928) and its cards from 1955.
        assertEquals(29, px(ClipPanelModel.LABEL_FIRST_BASELINE_DP))
        assertEquals(27, px(ClipPanelModel.LABEL_TO_CARDS_DP))
        assertEquals(65, px(ClipPanelModel.LABEL_NEXT_BASELINE_DP))
        assertEquals(30, px(ClipPanelModel.LABEL_X_DP))
    }

    @Test fun tipsEndWithFrogsMacTip() {
        val paired = ClipPanelModel.tips(paired = true)
        assertEquals(ClipPanelModel.TipIcon.MAC, paired.last().icon)
        assertEquals("Copies from your Mac appear here too.", paired.last().text)
        assertTrue(ClipPanelModel.tips(paired = false).last().text.startsWith("Pair your Mac"))
        assertEquals(1, paired.count { it.icon == ClipPanelModel.TipIcon.MAC })
    }

    @Test fun firstTipsUseGboardsKindsOfIcon() {
        // Gboard: what is kept, under its on/off switch's icon; then pasting, under a clipboard.
        val tips = ClipPanelModel.tips(paired = true)
        assertEquals(ClipPanelModel.TipIcon.TOGGLE, tips[0].icon)
        assertTrue(tips[0].text.contains("copy"))
        assertEquals(ClipPanelModel.TipIcon.CLIP, tips[1].icon)
        assertTrue(tips[1].text.contains("paste"))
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
