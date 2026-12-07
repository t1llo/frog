package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class ToolbarModelTest {
    private val default = ToolbarConfig.DEFAULT

    @Test fun defaultKeepsGboardsClipboardSettingsThemeOrder() {
        assertEquals(ToolbarConfig.SLOTS, default.pinned.size)
        assertEquals(
            listOf(ToolbarTool.CLIPBOARD, ToolbarTool.SETTINGS, ToolbarTool.THEME),
            default.pinned.takeLast(3),
        )
    }

    @Test fun menuTilesAreEverythingNotPinnedInMenuOrder() {
        val tiles = default.menuTiles
        assertTrue(tiles.none { it in default.pinned })
        assertEquals(ToolbarTool.entries.size, tiles.size + default.pinned.size)
        assertEquals(ToolbarTool.entries.filter { it in tiles }, tiles)
        assertTrue(ToolbarTool.MAC in tiles)
    }

    @Test fun droppingAGridTileReplacesTheSlot() {
        val next = default.drop(ToolbarTool.UNDO, 0)
        assertEquals(ToolbarTool.UNDO, next.pinned[0])
        assertTrue(default.pinned[0] in next.menuTiles)
        assertFalse(ToolbarTool.UNDO in next.menuTiles)
        assertEquals(ToolbarConfig.SLOTS, next.pinned.size)
    }

    @Test fun droppingABarToolOnAnotherSlotSwaps() {
        val next = default.drop(ToolbarTool.THEME, 0)
        assertEquals(ToolbarTool.THEME, next.pinned[0])
        assertEquals(default.pinned[0], next.pinned[4])
        assertEquals(default.pinned.toSet(), next.pinned.toSet())
    }

    @Test fun invalidDropsChangeNothing() {
        assertSame(default, default.drop(ToolbarTool.MAC, 1))
        assertSame(default, default.drop(ToolbarTool.UNDO, -1))
        assertSame(default, default.drop(ToolbarTool.UNDO, ToolbarConfig.SLOTS))
        assertSame(default, default.drop(default.pinned[2], 2))
    }

    @Test fun encodeDecodeRoundTrips() {
        val custom = default.drop(ToolbarTool.EMOJI, 1).drop(ToolbarTool.LANGUAGES, 3)
        assertEquals(custom, ToolbarConfig.decode(custom.encode()))
    }

    @Test fun decodeCleansUpBadInput() {
        assertEquals(default, ToolbarConfig.decode(null))
        assertEquals(default, ToolbarConfig.decode(""))
        assertEquals(default, ToolbarConfig.decode("nope,mac"))
        val partial = ToolbarConfig.decode("undo,undo,mac,emoji,bogus")
        assertEquals(listOf(ToolbarTool.UNDO, ToolbarTool.EMOJI), partial.pinned.take(2))
        assertEquals(ToolbarConfig.SLOTS, partial.pinned.size)
        assertEquals(partial.pinned.size, partial.pinned.distinct().size)
        assertFalse(ToolbarTool.MAC in partial.pinned)
    }

    @Test fun barLeavesOutToolsThatCannotWorkInTheField() {
        val withEmoji = default.drop(ToolbarTool.EMOJI, 0)
        assertTrue(ToolbarTool.EMOJI in withEmoji.visibleIn(FieldKind.TEXT))
        assertFalse(ToolbarTool.EMOJI in withEmoji.visibleIn(FieldKind.NUMBER))
        assertFalse(ToolbarTool.EMOJI in withEmoji.visibleIn(FieldKind.PASSWORD))
        assertEquals(default.pinned, default.visibleIn(FieldKind.PHONE))
    }
}
