package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OneHandedTest {
    @Test fun offUsesTheFullWidth() {
        val s = OneHandedGeometry.compute(1080, OneHandedSide.OFF, minRailPx = 150)
        assertEquals(OneHandedGeometry.Spans(0, 1080, 1080, 0), s)
    }

    @Test fun rightSideKeepsTheKeysOnTheRight() {
        val s = OneHandedGeometry.compute(1080, OneHandedSide.RIGHT, minRailPx = 120)
        assertEquals(0, s.railLeft)
        assertEquals(s.railRight, s.keysLeft)
        assertEquals(1080, s.keysRight)
        assertEquals(886, s.keysWidth)
    }

    @Test fun leftSideMirrorsRight() {
        val r = OneHandedGeometry.compute(1080, OneHandedSide.RIGHT, minRailPx = 120)
        val l = OneHandedGeometry.compute(1080, OneHandedSide.LEFT, minRailPx = 120)
        assertEquals(0, l.keysLeft)
        assertEquals(r.keysWidth, l.keysWidth)
        assertEquals(l.keysRight, l.railLeft)
        assertEquals(1080, l.railRight)
    }

    @Test fun railNeverGetsTooNarrowNorTooWide() {
        val narrow = OneHandedGeometry.compute(500, OneHandedSide.LEFT, minRailPx = 144)
        assertEquals(144, narrow.railWidth)
        assertEquals(356, narrow.keysWidth)
        val tiny = OneHandedGeometry.compute(200, OneHandedSide.LEFT, minRailPx = 144)
        assertTrue(tiny.keysWidth >= tiny.railWidth)
        assertEquals(200, tiny.keysWidth + tiny.railWidth)
    }

    @Test fun sidesSwitchAndPersistIds() {
        assertEquals(OneHandedSide.RIGHT, OneHandedSide.LEFT.other)
        assertEquals(OneHandedSide.LEFT, OneHandedSide.RIGHT.other)
        for (s in OneHandedSide.entries) assertEquals(s, OneHandedSide.byId(s.id))
        assertEquals(OneHandedSide.OFF, OneHandedSide.byId("garbage"))
    }

    @Test fun resizeFollowsTheHandleWithinLimits() {
        assertEquals(1.2f, KeyboardResize.scaleForDrag(1f, 600, 120f), 0.0001f)
        assertEquals(0.9f, KeyboardResize.scaleForDrag(1f, 600, -60f), 0.0001f)
        assertEquals(KeyboardResize.MAX_SCALE, KeyboardResize.scaleForDrag(1.2f, 600, 1000f), 0.0001f)
        assertEquals(KeyboardResize.MIN_SCALE, KeyboardResize.scaleForDrag(0.9f, 600, -1000f), 0.0001f)
    }

    @Test fun resizeSnapsBackToNormalNearTheDefault() {
        assertEquals(1f, KeyboardResize.scaleForDrag(1.1f, 660, -58f), 0.0001f)
        assertEquals(1f, KeyboardResize.clamp(Float.NaN), 0.0001f)
        assertEquals(720, KeyboardResize.heightFor(600, 1.2f))
        assertEquals(480, KeyboardResize.heightFor(600, 0.1f))
    }
}
