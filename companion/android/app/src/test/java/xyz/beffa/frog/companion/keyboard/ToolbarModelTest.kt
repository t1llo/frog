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
        // Gboard: One-handed, Text editing, (Translate,) Floating, Resize, Emoji; no Undo tile.
        assertEquals(
            listOf(
                ToolbarTool.ONE_HANDED, ToolbarTool.TEXT_EDITING, ToolbarTool.FLOATING, ToolbarTool.RESIZE,
                ToolbarTool.EMOJI,
            ),
            ToolbarTool.entries.filter { it.inMenu }.take(5),
        )
        // One-handed and Text editing are pinned by default, so the grid starts with Floating.
        assertEquals(listOf(ToolbarTool.FLOATING, ToolbarTool.RESIZE, ToolbarTool.EMOJI), default.menuTiles)
    }

    @Test fun undoLeavesTheGridButAPinnedUndoStays() {
        assertFalse(ToolbarTool.UNDO.inMenu)
        assertFalse(ToolbarTool.UNDO in default.menuTiles)
        // Not in the grid, so it cannot be dragged onto the bar.
        assertSame(default, default.drop(ToolbarTool.UNDO, 0))
        // A bar saved with Undo pinned keeps it in its slot, and it still never shows in the grid.
        val saved = ToolbarConfig.decode("undo,emoji,clipboard,settings,theme")
        assertEquals(ToolbarTool.UNDO, saved.pinned[0])
        assertFalse(ToolbarTool.UNDO in saved.menuTiles)
        assertEquals("undo,emoji,clipboard,settings,theme", saved.encode())
        // It can still move along the bar...
        assertEquals(ToolbarTool.UNDO, saved.drop(ToolbarTool.UNDO, 2).pinned[2])
        // ...but a grid tile dropped on it retires it for good.
        val replaced = saved.drop(ToolbarTool.RESIZE, 0)
        assertEquals(ToolbarTool.RESIZE, replaced.pinned[0])
        assertFalse(ToolbarTool.UNDO in replaced.pinned)
        assertFalse(ToolbarTool.UNDO in replaced.menuTiles)
        // Topping up a short bar takes grid tools only.
        assertEquals(
            listOf(ToolbarTool.ONE_HANDED, ToolbarTool.TEXT_EDITING, ToolbarTool.FLOATING, ToolbarTool.RESIZE, ToolbarTool.CLIPBOARD),
            ToolbarConfig.decode("one_handed,text_editing,floating,resize").pinned,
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

    @Test fun languagesIsNoLongerATileAndSavedBarsDropIt() {
        // Gboard's menu has no Languages tile; the globe and the space long-press switch languages.
        assertFalse(ToolbarTool.LANGUAGES.inMenu)
        assertFalse(ToolbarTool.LANGUAGES.pinnable)
        assertFalse(ToolbarTool.LANGUAGES in default.menuTiles)
        assertSame(default, default.drop(ToolbarTool.LANGUAGES, 0))
        // A bar saved with Languages pinned gets the first free default tool in that very slot, so
        // the other tools stay where the user put them.
        val saved = ToolbarConfig.decode("languages,emoji,clipboard,settings,theme")
        assertEquals(
            listOf(ToolbarTool.ONE_HANDED, ToolbarTool.EMOJI, ToolbarTool.CLIPBOARD, ToolbarTool.SETTINGS, ToolbarTool.THEME),
            saved.pinned,
        )
        assertFalse(ToolbarTool.LANGUAGES in saved.menuTiles)
        assertEquals("one_handed,emoji,clipboard,settings,theme", saved.encode())
        // In the middle too; a default tool already pinned is skipped for the next free one.
        assertEquals(
            listOf(ToolbarTool.ONE_HANDED, ToolbarTool.UNDO, ToolbarTool.TEXT_EDITING, ToolbarTool.CLIPBOARD, ToolbarTool.SETTINGS),
            ToolbarConfig.decode("one_handed,undo,languages,clipboard,settings").pinned,
        )
        // A short bar keeps the slot and is topped up after it.
        assertEquals(
            listOf(ToolbarTool.EMOJI, ToolbarTool.ONE_HANDED, ToolbarTool.TEXT_EDITING, ToolbarTool.CLIPBOARD, ToolbarTool.SETTINGS),
            ToolbarConfig.decode("emoji,languages").pinned,
        )
        // A bar made only of retired entries falls back to the default bar.
        assertEquals(default, ToolbarConfig.decode("languages,mac"))
    }

    @Test fun floatingCanBePinnedAndDropped() {
        val next = default.drop(ToolbarTool.FLOATING, 1)
        assertEquals(ToolbarTool.FLOATING, next.pinned[1])
        assertFalse(ToolbarTool.FLOATING in next.menuTiles)
        assertTrue(ToolbarTool.TEXT_EDITING in next.menuTiles)
        assertEquals(next, ToolbarConfig.decode(next.encode()))
    }

    @Test fun floatingTileIsCrossedOutWhileTheKeyboardFloats() {
        // Gboard's Floating tile shows its glyph crossed out while the keyboard floats.
        assertEquals(ToolbarIcons.Kind.FLOATING, ToolbarIcons.forTool(ToolbarTool.FLOATING))
        assertEquals(ToolbarIcons.Kind.FLOATING, ToolbarIcons.forTool(ToolbarTool.FLOATING, floatingOn = false))
        assertEquals(ToolbarIcons.Kind.FLOATING_OFF, ToolbarIcons.forTool(ToolbarTool.FLOATING, floatingOn = true))
        // No other tool changes; One-handed keeps its one glyph in the bar and the menu.
        for (tool in ToolbarTool.entries.filter { it != ToolbarTool.FLOATING }) {
            assertEquals(ToolbarIcons.forTool(tool), ToolbarIcons.forTool(tool, floatingOn = true))
        }
        assertEquals(ToolbarIcons.Kind.ONE_HANDED, ToolbarIcons.forTool(ToolbarTool.ONE_HANDED))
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
        val next = default.drop(ToolbarTool.RESIZE, 0)
        assertEquals(ToolbarTool.RESIZE, next.pinned[0])
        assertTrue(default.pinned[0] in next.menuTiles)
        assertFalse(ToolbarTool.RESIZE in next.menuTiles)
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
        assertSame(default, default.drop(ToolbarTool.RESIZE, -1))
        assertSame(default, default.drop(ToolbarTool.RESIZE, ToolbarConfig.SLOTS))
        assertSame(default, default.drop(default.pinned[2], 2))
    }

    @Test fun encodeDecodeRoundTrips() {
        val custom = default.drop(ToolbarTool.EMOJI, 1).drop(ToolbarTool.RESIZE, 3)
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
