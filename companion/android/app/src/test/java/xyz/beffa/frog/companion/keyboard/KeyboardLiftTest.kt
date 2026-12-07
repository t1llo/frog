package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Test

class KeyboardLiftTest {
    private val floor = 144 // 48 dp at 3x

    @Test fun everyLiftKeepsTheOemFloor() {
        // OnePlus/ColorOS: a 16 dp inset under a ~48 dp IME bar.
        assertEquals(144, KeyboardLift.bottomPaddingPx(48, floor, 0))
        assertEquals(132, KeyboardLift.bottomPaddingPx(48, floor, -12))
        assertEquals(192, KeyboardLift.bottomPaddingPx(48, floor, 48))
    }

    @Test fun lowSitsBelowNormal() {
        val normal = KeyboardLift.bottomPaddingPx(144, floor, 0)
        val low = KeyboardLift.bottomPaddingPx(144, floor, -12)
        assertEquals(12, normal - low)
    }

    @Test fun tallerInsetsWinAndNoInsetMeansNoFloor() {
        assertEquals(168, KeyboardLift.bottomPaddingPx(168, floor, 0))
        assertEquals(0, KeyboardLift.bottomPaddingPx(0, floor, 0))
        assertEquals(0, KeyboardLift.bottomPaddingPx(0, floor, -12))
        assertEquals(48, KeyboardLift.bottomPaddingPx(0, floor, 48))
    }

    @Test fun liftValuesDiffer() {
        assertEquals(-4f, KeyboardLift.LOW.extraBottomDp, 0f)
        assertEquals(0f, KeyboardLift.NORMAL.extraBottomDp, 0f)
    }
}
