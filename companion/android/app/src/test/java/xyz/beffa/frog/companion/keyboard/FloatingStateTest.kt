package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FloatingStateTest {
    // A 1080 x 2244 px window (a 2412 px phone below its status bar) at 3 px per dp.
    private val rootW = 1080
    private val rootH = 2244
    private val navInset = 144
    private val usableBottom = rootH - navInset
    private val dock = 72 // 24 dp
    private val cardH = 900

    private fun state() = FloatingState(enabled = true)

    @Test fun widthDefaultsToGboardsCardAndClamps() {
        val s = state()
        // Gboard's card is 743 of 1080 px wide.
        assertEquals(0.688f, s.widthFraction, 0.0005f)
        assertEquals(743, s.cardWidth(rootW))
        s.widthFraction = 0.3f
        assertEquals(FloatingState.MIN_WIDTH, s.widthFraction, 0f)
        s.widthFraction = 1.4f
        assertEquals(FloatingState.MAX_WIDTH, s.widthFraction, 0f)
        s.widthFraction = Float.NaN
        assertEquals(FloatingState.DEFAULT_WIDTH, s.widthFraction, 0f)
        assertEquals(0.6f, FloatingState(widthFraction = 0.1f).widthFraction, 0f)
    }

    @Test fun anUnplacedCardIsRightFlushAboveTheDockingZone() {
        val s = state()
        val cardW = s.cardWidth(rootW)
        val lift = FloatingState.defaultLift(density = 3f)
        s.place(rootW, usableBottom, cardW, cardH, lift)
        // Gboard's first card: x 337..1080, its bottom 264 px above the screen's (120 over the 144 px band).
        assertEquals(337, s.placedLeft)
        assertEquals(rootW, s.placedLeft + cardW)
        assertEquals(264, rootH - (s.placedTop + cardH))
        assertTrue(lift > dock)
        // Placing never moves the saved position.
        assertTrue(s.x.isNaN() && s.y.isNaN())
        assertFalse(s.shouldDock(usableBottom, dock))
    }

    @Test fun placementKeepsTheCardFullyOnScreen() {
        val s = state()
        val cardW = s.cardWidth(rootW)
        s.x = -500f
        s.y = 99_999f
        s.place(rootW, usableBottom, cardW, cardH, 0)
        assertEquals(0, s.placedLeft)
        assertEquals(usableBottom - cardH, s.placedTop)
        s.x = 5_000f
        s.y = 10f
        s.place(rootW, usableBottom, cardW, cardH, 0)
        assertEquals(rootW - cardW, s.placedLeft)
        assertEquals(0, s.placedTop)
        // A card taller than the usable area keeps its top on screen.
        s.place(rootW, usableBottom, cardW, usableBottom + 300, 0)
        assertEquals(0, s.placedTop)
        // A taller panel pushes the card down only while it is open: the saved bottom stays.
        s.x = 100f
        s.y = 1000f
        s.place(rootW, usableBottom, cardW, 1400, 0)
        assertEquals(0, s.placedTop)
        assertEquals(1000f, s.y, 0f)
        s.place(rootW, usableBottom, cardW, cardH, 0)
        assertEquals(1000 - cardH, s.placedTop)
    }

    @Test fun draggingMovesTheCardAndClampsAtTheEdges() {
        val s = state()
        val cardW = s.cardWidth(rootW)
        s.place(rootW, usableBottom, cardW, cardH, 600)
        val startLeft = s.placedLeft.toFloat()
        val startBottom = (s.placedTop + cardH).toFloat()
        // The first card is flush right: it moves left.
        s.moveTo(startLeft - 40f, startBottom - 300f, rootW, usableBottom, cardW, cardH)
        s.place(rootW, usableBottom, cardW, cardH, 600)
        assertEquals(startLeft.toInt() - 40, s.placedLeft)
        assertEquals(startBottom.toInt() - 300 - cardH, s.placedTop)
        // Past the edges it stops there, and the stored position is the clamped one.
        s.moveTo(-1000f, 50f, rootW, usableBottom, cardW, cardH)
        assertEquals(0f, s.x, 0f)
        assertEquals(cardH.toFloat(), s.y, 0f)
        s.moveTo(9999f, 9999f, rootW, usableBottom, cardW, cardH)
        assertEquals((rootW - cardW).toFloat(), s.x, 0f)
        assertEquals(usableBottom.toFloat(), s.y, 0f)
    }

    @Test fun droppingNearTheBottomDocks() {
        val s = state()
        val cardW = s.cardWidth(rootW)
        s.moveTo(0f, (usableBottom - dock - 1).toFloat(), rootW, usableBottom, cardW, cardH)
        assertFalse(s.shouldDock(usableBottom, dock))
        s.moveTo(0f, (usableBottom - dock).toFloat(), rootW, usableBottom, cardW, cardH)
        assertTrue(s.shouldDock(usableBottom, dock))
        s.moveTo(0f, 99_999f, rootW, usableBottom, cardW, cardH)
        assertTrue(s.shouldDock(usableBottom, dock))
        // Never placed, or not floating: nothing to dock.
        assertFalse(state().shouldDock(usableBottom, dock))
        s.enabled = false
        assertFalse(s.shouldDock(usableBottom, dock))
    }

    @Test fun resizingKeepsTheCentreAndFollowsTheEdgeDrag() {
        val s = state()
        s.x = 100f
        val centre = s.x + s.cardWidth(rootW) / 2f
        s.resize(0.6f, rootW)
        assertEquals(648, s.cardWidth(rootW))
        assertEquals(centre, s.x + s.cardWidth(rootW) / 2f, 1f)
        // Dragging one edge 54 px out widens the card by 108 px: both edges move.
        assertEquals(0.7f, FloatingState.widthForDrag(0.6f, 54f, rootW), 1e-4f)
        assertEquals(FloatingState.MIN_WIDTH, FloatingState.widthForDrag(0.6f, -300f, rootW), 0f)
        assertEquals(FloatingState.MAX_WIDTH, FloatingState.widthForDrag(0.9f, 300f, rootW), 0f)
        assertEquals(0.75f, FloatingState.widthForDrag(0.75f, 40f, 0), 0f)
        // An unplaced card stays flush with the right edge when resized.
        val fresh = state()
        fresh.resize(0.7f, rootW)
        assertTrue(fresh.x.isNaN())
        fresh.place(rootW, usableBottom, fresh.cardWidth(rootW), cardH, FloatingState.defaultLift(3f))
        assertEquals(rootW, fresh.placedLeft + fresh.cardWidth(rootW))
    }

    @Test fun resetPutsAMovedAndWidenedCardBackRightFlush() {
        val s = state()
        val lift = FloatingState.defaultLift(3f)
        s.moveTo(40f, 1200f, rootW, usableBottom, s.cardWidth(rootW), cardH)
        s.resize(0.95f, rootW)
        s.place(rootW, usableBottom, s.cardWidth(rootW), cardH, lift)
        assertTrue(s.placedLeft + s.cardWidth(rootW) < rootW)

        s.resetPlacement()
        assertEquals(FloatingState.DEFAULT_WIDTH, s.widthFraction, 0f)
        assertTrue(s.x.isNaN() && s.y.isNaN())
        s.place(rootW, usableBottom, s.cardWidth(rootW), cardH, lift)
        assertEquals(743, s.cardWidth(rootW))
        assertEquals(rootW, s.placedLeft + s.cardWidth(rootW))
        assertEquals(usableBottom - lift, s.placedTop + cardH)
        // And it is saved that way: a new card again.
        val again = FloatingState(enabled = true).apply { decodePlacement(s.encodePlacement()) }
        assertTrue(again.x.isNaN() && again.y.isNaN())
        assertEquals(FloatingState.DEFAULT_WIDTH, again.widthFraction, 0f)
    }

    @Test fun aCardWiderThanTheWindowIsClampedToIt() {
        val s = state()
        s.widthFraction = FloatingState.MAX_WIDTH
        val cardW = s.cardWidth(rootW)
        assertEquals(rootW, cardW)
        s.place(rootW, usableBottom, cardW, cardH, FloatingState.defaultLift(3f))
        assertEquals(0, s.placedLeft)
        // A narrow window never gives a negative width or position.
        assertEquals(0, s.cardWidth(0))
        s.place(0, usableBottom, 0, cardH, 0)
        assertEquals(0, s.placedLeft)
    }

    @Test fun placementPersistsPerOrientationAndSurvivesBadInput() {
        val s = state()
        s.x = 120.5f
        s.y = 1700f
        s.widthFraction = 0.72f
        val restored = FloatingState().apply { decodePlacement(s.encodePlacement()) }
        assertEquals(120.5f, restored.x, 0f)
        assertEquals(1700f, restored.y, 0f)
        assertEquals(0.72f, restored.widthFraction, 0f)

        val unplaced = FloatingState().apply { decodePlacement(FloatingState().encodePlacement()) }
        assertTrue(unplaced.x.isNaN() && unplaced.y.isNaN())
        assertEquals(FloatingState.DEFAULT_WIDTH, unplaced.widthFraction, 0f)

        for (bad in listOf(null, "", "garbage", "1,2", "NaN,Infinity,0.1", ",,,")) {
            val b = FloatingState().apply { decodePlacement(bad) }
            assertTrue(b.widthFraction in FloatingState.MIN_WIDTH..FloatingState.MAX_WIDTH)
            assertFalse(b.x.isInfinite() || b.y.isInfinite())
        }
        val partial = FloatingState().apply { decodePlacement("1,2") }
        assertEquals(1f, partial.x, 0f)
        assertEquals(2f, partial.y, 0f)
        assertEquals(FloatingState.DEFAULT_WIDTH, partial.widthFraction, 0f)
    }

    @Test fun floatingAndOneHandedExcludeEachOther() {
        val docked = KeyboardMode(floating = false, oneHanded = OneHandedSide.RIGHT)
        val floating = docked.withFloating(true)
        assertTrue(floating.floating)
        assertEquals(OneHandedSide.OFF, floating.oneHanded)

        val oneHanded = floating.withOneHanded(OneHandedSide.LEFT)
        assertFalse(oneHanded.floating)
        assertEquals(OneHandedSide.LEFT, oneHanded.oneHanded)

        // Turning one-handed off keeps floating; turning floating off keeps one-handed.
        assertTrue(floating.withOneHanded(OneHandedSide.OFF).floating)
        assertEquals(OneHandedSide.LEFT, oneHanded.withFloating(false).oneHanded)
        // Never both.
        for (f in listOf(true, false)) {
            for (side in OneHandedSide.entries) {
                val m = KeyboardMode(f, side)
                for (next in listOf(m.withFloating(true), m.withFloating(false)) + OneHandedSide.entries.map(m::withOneHanded)) {
                    assertFalse(next.floating && next.oneHanded != OneHandedSide.OFF)
                }
            }
        }
    }

    @Test fun insetsLeaveTheAppItsWindowAndTouchOnlyTheCard() {
        val plan = FloatingInsets()
        plan.reset(windowBottom = rootH)
        assertEquals(rootH, plan.contentTop)
        assertEquals(rootH, plan.visibleTop)
        assertEquals(0, plan.count)

        plan.addTouchable(108, 900, 972, 1800)
        assertEquals(1, plan.count)
        assertEquals(108, plan.left(0))
        assertEquals(900, plan.top(0))
        assertEquals(972, plan.right(0))
        assertEquals(1800, plan.bottom(0))

        // A popup inside the card adds nothing; one reaching outside it is added; empty boxes are skipped.
        plan.addTouchable(150, 1000, 900, 1700)
        assertEquals(1, plan.count)
        plan.addTouchable(108, 700, 972, 900)
        assertEquals(2, plan.count)
        plan.addTouchable(10, 10, 10, 50)
        plan.addTouchable(10, 50, 40, 20)
        assertEquals(2, plan.count)

        // Reset for the next layout pass.
        plan.reset(windowBottom = 1000)
        assertEquals(0, plan.count)
        assertEquals(1000, plan.contentTop)

        // Never more boxes than it has room for.
        val small = FloatingInsets(maxBoxes = 2)
        small.reset(rootH)
        small.addTouchable(0, 0, 10, 10)
        small.addTouchable(20, 0, 30, 10)
        small.addTouchable(40, 0, 50, 10)
        assertEquals(2, small.count)
    }

    @Test fun floatingLeavesTheAppsNavigationBarShowing() {
        val bg = 0xFFEEEDF4.toInt()
        // Docked, the bar continues the keyboard: its colour, icons for its theme.
        assertEquals(NavBarLook(bg, lightIcons = true), NavBarLook.of(floating = false, keyboardBackground = bg, keyboardDark = false, systemDark = true))
        assertEquals(NavBarLook(bg, lightIcons = false), NavBarLook.of(floating = false, keyboardBackground = bg, keyboardDark = true, systemDark = false))
        // Floating, no keyboard band runs under the card: transparent, icons for the system theme.
        val light = NavBarLook.of(floating = true, keyboardBackground = bg, keyboardDark = true, systemDark = false)
        assertEquals(0, light.color)
        assertTrue(light.lightIcons)
        val dark = NavBarLook.of(floating = true, keyboardBackground = bg, keyboardDark = false, systemDark = true)
        assertEquals(0, dark.color)
        assertFalse(dark.lightIcons)
    }
}
