package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Frog's Mac page, laid out in the clipboard panel's language ([MacPageModel], drawn by [ClipPanel]). */
class MacPageModelTest {
    private fun mac(id: String, time: Long, text: String = "clip $id") = ClipEntry(id = id, text = text, timeMillis = time, fromMac = true)
    private fun phone(id: String, time: Long) = ClipEntry(id = id, text = "phone $id", timeMillis = time)

    private fun page(
        paired: Boolean = true,
        clips: List<ClipEntry> = emptyList(),
        clip: String? = "Call Anna back",
        sendCopies: Boolean = true,
        connected: Boolean = true,
        name: String? = "My Mac",
    ) = MacPageModel.Page(paired, name, connected, sendCopies, clip, clips)

    @Test fun pairedPageHasTheClipboardsSections() {
        val p = page(clips = listOf(mac("a", 2), mac("b", 1)))
        assertEquals(
            listOf(MacPageModel.Section.STATUS, MacPageModel.Section.SEND, MacPageModel.Section.FROM_MAC, MacPageModel.Section.TIPS),
            MacPageModel.sections(p),
        )
        // Every section is labelled like the clipboard's "RECENT" and "TIPS".
        assertEquals("MY MAC · CONNECTED", MacPageModel.label(MacPageModel.Section.STATUS, p))
        assertEquals("SEND TO MAC", MacPageModel.label(MacPageModel.Section.SEND, p))
        assertEquals("FROM YOUR MAC", MacPageModel.label(MacPageModel.Section.FROM_MAC, p))
        assertEquals("TIPS", MacPageModel.label(MacPageModel.Section.TIPS, p))
        assertEquals("My Mac", MacPageModel.title(p))
    }

    @Test fun withoutMacClipsTheTipsFollowTheSendTile() {
        val p = page(connected = false, name = null)
        assertEquals(listOf(MacPageModel.Section.STATUS, MacPageModel.Section.SEND, MacPageModel.Section.TIPS), MacPageModel.sections(p))
        assertEquals("YOUR MAC · NOT CONNECTED", MacPageModel.label(MacPageModel.Section.STATUS, p))
        assertEquals("Mac", MacPageModel.title(p))
        // The tips say where Mac clips come from and what the header switch does, in its state.
        val tips = MacPageModel.tips(p)
        assertEquals(listOf(ClipPanelModel.TipIcon.TOGGLE, ClipPanelModel.TipIcon.MAC), tips.map { it.icon })
        assertTrue(tips[0].text.startsWith("What you copy is sent"))
        assertTrue(MacPageModel.tips(page(sendCopies = false))[0].text.startsWith("Turn on the switch"))
        assertTrue(tips[1].text.startsWith("Copy something on your Mac"))
    }

    @Test fun unpairedPageIsThePillAndOneTip() {
        val p = page(paired = false, clips = listOf(mac("a", 1)), name = "Old Mac")
        assertEquals(listOf(MacPageModel.Section.PAIR, MacPageModel.Section.TIPS), MacPageModel.sections(p))
        assertNull(MacPageModel.label(MacPageModel.Section.PAIR, p))
        val tips = MacPageModel.tips(p)
        assertEquals(1, tips.size)
        assertEquals(ClipPanelModel.TipIcon.PAIR, tips[0].icon)
        assertEquals("Mac", MacPageModel.title(p))
        // Laid out: the pill first (no label over it), then the TIPS label and its one tip card.
        assertEquals(
            listOf(
                MacPageModel.Block.PairPill,
                MacPageModel.Block.Label("TIPS", ClipPanelModel.LABEL_NEXT_BASELINE_DP),
                MacPageModel.Block.Grid(listOf(MacPageModel.Tile.TipCard(tips[0]))),
            ),
            MacPageModel.layout(p),
        )
    }

    @Test fun pairedLayoutIsLabelsAndClipboardGrids() {
        val clips = listOf(mac("a", 3), mac("b", 2), mac("c", 1))
        val p = page(clips = clips)
        val blocks = MacPageModel.layout(p)
        val first = ClipPanelModel.LABEL_FIRST_BASELINE_DP
        val next = ClipPanelModel.LABEL_NEXT_BASELINE_DP
        assertEquals(
            listOf(
                MacPageModel.Block.Label("MY MAC · CONNECTED", first),
                MacPageModel.Block.Label("SEND TO MAC", next),
                MacPageModel.Block.Grid(listOf(MacPageModel.Tile.Send("Call Anna back", MacPageModel.Tap.Send))),
                MacPageModel.Block.Label("FROM YOUR MAC", next),
                MacPageModel.Block.Grid(clips.map { MacPageModel.Tile.Clip(it) }),
                MacPageModel.Block.Label("TIPS", next),
                MacPageModel.Block.Grid(MacPageModel.tips(p).map { MacPageModel.Tile.TipCard(it) }),
            ),
            blocks,
        )
        // No pill on a paired page; every tile sits in a grid, the clipboard's two columns.
        assertTrue(blocks.none { it == MacPageModel.Block.PairPill })
        val fromMac = blocks[4] as MacPageModel.Block.Grid
        val h = ClipPanelModel.cardHeightDp(1, ClipPanelModel.CLIP_FIRST_BASELINE_DP).toInt()
        val n = fromMac.tiles.size
        val columns = IntArray(n)
        val tops = IntArray(n)
        ClipPanelModel.place(IntArray(n) { h }, n, 8, columns, tops)
        assertEquals(listOf(0, 1, 0), columns.toList())
        // Nothing to send: the send tile says so and has no tap.
        val empty = MacPageModel.layout(page(clip = null))
        assertEquals(MacPageModel.Block.Grid(listOf(MacPageModel.Tile.Send(MacPageModel.NO_CLIP_TEXT, null))), empty[2])
        // Without Mac clips there is no FROM YOUR MAC label or grid.
        assertTrue(empty.none { it is MacPageModel.Block.Label && it.text == "FROM YOUR MAC" })
    }

    @Test fun theLaidOutMacTileTapPastesAndTheSendTileSends() {
        val clip = mac("a", 1, text = "from the Mac")
        val blocks = MacPageModel.layout(page(clips = listOf(clip)))
        val tiles = blocks.filterIsInstance<MacPageModel.Block.Grid>().flatMap { it.tiles }
        val listener = RecordingListener()
        MacPageModel.dispatch(tiles.filterIsInstance<MacPageModel.Tile.Clip>().single().tap, listener)
        assertSame(clip, listener.pasted)
        assertEquals(0, listener.sends)
        MacPageModel.dispatch(tiles.filterIsInstance<MacPageModel.Tile.Send>().single().tap!!, listener)
        assertEquals(1, listener.sends)
    }

    @Test fun theSendPreviewIsReadAgainOnlyWhenTheClipboardChanges() {
        val cache = MacPageModel.PreviewCache()
        var reads = 0
        fun read(text: String?): () -> String? = { reads++; text }
        // Copy A, open the page: read once; refreshes with the same clip do not read it again.
        assertEquals("A", cache.get(100L, read("A")))
        assertEquals("A", cache.get(100L, read("ignored")))
        assertEquals(1, reads)
        // Copy B while the page is open: the next refresh shows (and so sends) B.
        assertEquals("B", cache.get(200L, read("B")))
        assertEquals(2, reads)
        // The clipboard cleared: nothing to send, then a new copy is read.
        assertNull(cache.get(null, read("never")))
        assertEquals(2, reads)
        assertEquals("C", cache.get(200L, read("C")))
        // A clip without a timestamp is read every time.
        assertEquals("D", cache.get(0L, read("D")))
        assertEquals("E", cache.get(0L, read("E")))
        assertEquals(5, reads)
    }

    @Test fun fromYourMacListsOnlyTheMacsClipsNewestFirstAtTheClipboardsCap() {
        val entries = listOf(phone("p1", 50), mac("old", 10), mac("new", 30), phone("p2", 40), mac("mid", 20))
        assertEquals(listOf("new", "mid", "old"), MacPageModel.macClips(entries).map { it.id })
        val many = (1..60).map { mac("m$it", it.toLong()) }
        val shown = MacPageModel.macClips(many)
        assertEquals(ClipPanelModel.MAX_CLIPS, shown.size)
        assertEquals("m60", shown.first().id)
    }

    @Test fun tilesFillTheClipboardsTwoColumns() {
        // The page's tiles use the clipboard's staggered grid: each goes to the shorter column.
        val h = ClipPanelModel.cardHeightDp(1, ClipPanelModel.CLIP_FIRST_BASELINE_DP).toInt()
        val heights = intArrayOf(h, h, h, h, h)
        val columns = IntArray(5)
        val tops = IntArray(5)
        val gap = 8
        val total = ClipPanelModel.place(heights, 5, gap, columns, tops)
        assertEquals(listOf(0, 1, 0, 1, 0), columns.toList())
        assertEquals(listOf(0, 0, h + gap, h + gap, 2 * (h + gap)), tops.toList())
        assertEquals(3 * h + 2 * gap, total)
    }

    @Test fun aFromYourMacTileTapPastes() {
        val clip = mac("a", 1, text = "from the Mac")
        val listener = RecordingListener()
        MacPageModel.dispatch(MacPageModel.clipTap(clip), listener)
        assertSame(clip, listener.pasted)
        assertEquals(0, listener.sends)
        assertEquals(0, listener.opens)
    }

    @Test fun theSendTileSendsAndIsOffWithNothingToSend() {
        val listener = RecordingListener()
        val tap = MacPageModel.sendTap(page(clip = "Call Anna back"))
        assertEquals(MacPageModel.Tap.Send, tap)
        MacPageModel.dispatch(tap!!, listener)
        assertEquals(1, listener.sends)
        assertNull(listener.pasted)
        // Nothing on the clipboard: the tile is drawn disabled and does nothing.
        assertNull(MacPageModel.sendTap(page(clip = null)))
        // The pill opens Frog, where pairing happens.
        MacPageModel.dispatch(MacPageModel.Tap.Pair, listener)
        assertEquals(1, listener.opens)
    }

    private class RecordingListener : QuickPanel.Listener {
        var pasted: ClipEntry? = null
        var sends = 0
        var opens = 0
        override fun onPickKeyLayout(layout: KeyLayout) = Unit
        override fun onToggleSuggestionLanguage(language: SuggestionLanguage) = Unit
        override fun onSwitchSystemKeyboard() = Unit
        override fun onCloseQuickPanel() = Unit
        override fun onSendClipboardToMac() { sends++ }
        override fun onOpenFrog() { opens++ }
        override fun onPickClip(entry: ClipEntry) { pasted = entry }
    }
}
