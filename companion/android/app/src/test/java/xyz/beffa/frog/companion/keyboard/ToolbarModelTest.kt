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
        assertEquals(ToolbarTool.entries.count { it.inMenu }, tiles.size + default.pinned.size)
        assertEquals(ToolbarTool.entries.filter { it in tiles }, tiles)
    }

    @Test fun gridFollowsGboardsOrder() {
        // Gboard: One-handed, Text editing, (Share, Translate,) Floating, Resize, (Scan text,) Emoji, Undo...
        assertEquals(
            listOf(
                ToolbarTool.ONE_HANDED, ToolbarTool.TEXT_EDITING, ToolbarTool.FLOATING, ToolbarTool.RESIZE,
                ToolbarTool.EMOJI, ToolbarTool.UNDO, ToolbarTool.LANGUAGES,
            ),
            ToolbarTool.entries.filter { it.inMenu }.take(7),
        )
        // One-handed and Text editing are pinned by default, so the grid starts with Floating.
        assertEquals(
            listOf(ToolbarTool.FLOATING, ToolbarTool.RESIZE, ToolbarTool.EMOJI, ToolbarTool.UNDO, ToolbarTool.LANGUAGES),
            default.menuTiles,
        )
    }

    @Test fun theMacIsNeverATileNorPinnable() {
        // The Mac button at the right end of the bar and of the menu's top row is the only Mac entry.
        assertFalse(ToolbarTool.MAC.inMenu)
        assertFalse(ToolbarTool.MAC.pinnable)
        val everyBar = ToolbarTool.entries.filter { it.pinnable }.windowed(ToolbarConfig.SLOTS).map {
            ToolbarConfig.decode(it.joinToString(",") { t -> t.id })
        }
        assertTrue(everyBar.isNotEmpty())
        everyBar.forEach { assertFalse(ToolbarTool.MAC in it.menuTiles) }
        assertSame(default, default.drop(ToolbarTool.MAC, ToolbarConfig.SLOTS - 1))
    }

    @Test fun floatingCanBePinnedAndDropped() {
        val next = default.drop(ToolbarTool.FLOATING, 1)
        assertEquals(ToolbarTool.FLOATING, next.pinned[1])
        assertFalse(ToolbarTool.FLOATING in next.menuTiles)
        assertTrue(ToolbarTool.TEXT_EDITING in next.menuTiles)
        assertEquals(next, ToolbarConfig.decode(next.encode()))
    }

    @Test fun savedBarsFromBeforeFloatingMigrate() {
        // The default bar as Frog saved it before Floating existed: unchanged, Floating joins the grid.
        val old = ToolbarConfig.decode("one_handed,text_editing,clipboard,settings,theme")
        assertEquals(default, old)
        assertEquals(ToolbarTool.FLOATING, old.menuTiles.first())
        // A bar saved with an old Mac entry drops it and is topped up from the default bar.
        val withMac = ToolbarConfig.decode("mac,undo,emoji,clipboard,settings")
        assertEquals(
            listOf(ToolbarTool.UNDO, ToolbarTool.EMOJI, ToolbarTool.CLIPBOARD, ToolbarTool.SETTINGS, ToolbarTool.ONE_HANDED),
            withMac.pinned,
        )
        assertFalse(ToolbarTool.MAC in withMac.menuTiles)
        // A bar with Floating in it round-trips.
        val floating = ToolbarConfig.decode("floating,text_editing,clipboard,settings,theme")
        assertEquals(ToolbarTool.FLOATING, floating.pinned[0])
        assertEquals(ToolbarTool.ONE_HANDED, floating.menuTiles.first())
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
