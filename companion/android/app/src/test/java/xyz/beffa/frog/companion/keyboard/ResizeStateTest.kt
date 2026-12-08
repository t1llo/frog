package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ResizeStateTest {
    private val density = 3f
    private val rows = 600

    private class FakeStore(
        override var heightScale: Float = 1f,
        override var resizeLiftDp: Float = 0f,
        override var floatingHeightScale: Float = 1f,
    ) : ResizeState.Store

    private class CountingStore : ResizeState.Store {
        var writes = 0
        override var heightScale: Float = 1f
            set(v) { field = v; writes++ }
        override var resizeLiftDp: Float = 0f
            set(v) { field = v; writes++ }
        override var floatingHeightScale: Float = 1f
            set(v) { field = v; writes++ }
    }

    private fun docked(scale: Float = 1f, lift: Float = 0f) = ResizeState(false, scale, lift, density)

    @Test fun openingClampsWhatWasStored() {
        val s = ResizeState(false, 2f, 500f, density)
        assertEquals(KeyboardResize.MAX_SCALE, s.scale, 0f)
        assertEquals(ResizeState.MAX_LIFT_DP, s.liftDp, 0f)
        val f = ResizeState(true, 0.5f, 40f, density, Float.NaN)
        assertEquals(KeyboardResize.MIN_SCALE, f.scale, 0f)
        assertEquals(0f, f.liftDp, 0f)
        assertEquals(FloatingState.DEFAULT_WIDTH, f.widthFraction, 0f)
        assertTrue(docked().widthFraction.isNaN())
        assertFalse(s.changed)
        assertEquals(0f, ResizeState.clampLift(Float.NaN), 0f)
        assertEquals(0f, ResizeState.clampLift(-3f), 0f)
    }

    @Test fun theTopTabScalesTheRowsAndSnapsToNormal() {
        val s = docked()
        s.begin(ResizeState.Handle.TOP, rows)
        assertEquals(ResizeState.Handle.TOP, s.handle)
        assertTrue(s.drag(0f, 60f))
        assertEquals(1.1f, s.scale, 1e-4f)
        assertEquals(0f, s.liftDp, 0f)
        assertTrue(s.changed)
        // Near the normal height it snaps there.
        assertTrue(s.drag(0f, 10f))
        assertEquals(KeyboardResize.DEFAULT_SCALE, s.scale, 0f)
        assertFalse(s.changed)
        assertFalse(s.drag(0f, 12f))
        // Within Gboard's range.
        s.drag(0f, 1000f)
        assertEquals(KeyboardResize.MAX_SCALE, s.scale, 0f)
        s.drag(0f, -1000f)
        assertEquals(KeyboardResize.MIN_SCALE, s.scale, 0f)
        s.end()
        assertEquals(ResizeState.Handle.NONE, s.handle)
        assertEquals(KeyboardResize.MIN_SCALE, s.scale, 0f)
    }

    @Test fun theBottomTabRaisesTheBottomAndKeepsTheTop() {
        val s = docked()
        s.begin(ResizeState.Handle.BOTTOM, rows)
        // 60 px up: the rows lose 60 px, the lift gains them (20 dp).
        assertTrue(s.drag(0f, 60f))
        assertEquals(0.9f, s.scale, 1e-4f)
        assertEquals(20f, s.liftDp, 1e-3f)
        // Far up: the rows stop at their minimum, and so does the bottom.
        s.drag(0f, 300f)
        assertEquals(KeyboardResize.MIN_SCALE, s.scale, 0f)
        assertEquals(40f, s.liftDp, 1e-3f)
        // Down from no lift: the bottom never goes under the navigation band, so nothing grows.
        s.drag(0f, -60f)
        assertEquals(KeyboardResize.DEFAULT_SCALE, s.scale, 1e-4f)
        assertEquals(0f, s.liftDp, 0f)
    }

    @Test fun theBottomTabGivesBackTheLiftAndStopsAtItsLimit() {
        val low = docked(lift = 30f)
        low.begin(ResizeState.Handle.BOTTOM, rows)
        low.drag(0f, -60f)
        assertEquals(1.1f, low.scale, 1e-4f)
        assertEquals(10f, low.liftDp, 1e-3f)
        // Lowered past the band: the rows gain only the lift there was.
        low.drag(0f, -150f)
        assertEquals(0f, low.liftDp, 0f)
        assertEquals(1.15f, low.scale, 1e-4f)

        val high = docked(lift = 110f)
        high.begin(ResizeState.Handle.BOTTOM, rows)
        high.drag(0f, 90f)
        assertEquals(ResizeState.MAX_LIFT_DP, high.liftDp, 0f)
        // The lift took 10 dp (30 px): the rows gave up only those.
        assertEquals(0.95f, high.scale, 1e-4f)
    }

    @Test fun moveLiftsTheWholeKeyboard() {
        val s = docked(scale = 1.1f)
        s.begin(ResizeState.Handle.MOVE, rows)
        assertTrue(s.drag(15f, 90f))
        assertEquals(30f, s.liftDp, 1e-3f)
        assertEquals(1.1f, s.scale, 1e-4f)
        s.drag(0f, -300f)
        assertEquals(0f, s.liftDp, 0f)
        s.drag(0f, 10_000f)
        assertEquals(ResizeState.MAX_LIFT_DP, s.liftDp, 0f)
    }

    @Test fun floatingHasSideTabsAndNoBottomTabOrLift() {
        val s = ResizeState(true, 1f, 0f, density, FloatingState.DEFAULT_WIDTH)
        s.begin(ResizeState.Handle.BOTTOM, rows)
        assertEquals(ResizeState.Handle.NONE, s.handle)
        assertFalse(s.drag(0f, 60f))
        s.begin(ResizeState.Handle.MOVE, rows)
        assertFalse(s.drag(0f, 90f))
        assertEquals(0f, s.liftDp, 0f)

        s.begin(ResizeState.Handle.RIGHT, rows)
        // Width changes are read from widthFraction: the height and lift did not change.
        assertFalse(s.drag(54f, 0f, 1080))
        assertEquals(FloatingState.DEFAULT_WIDTH + 0.1f, s.widthFraction, 1e-4f)
        s.begin(ResizeState.Handle.LEFT, rows)
        s.drag(54f, 0f, 1080)
        assertEquals(FloatingState.DEFAULT_WIDTH, s.widthFraction, 1e-4f)
        s.drag(-10_000f, 0f, 1080)
        assertEquals(FloatingState.MAX_WIDTH, s.widthFraction, 0f)

        // The top tab still scales the rows.
        s.begin(ResizeState.Handle.TOP, rows)
        assertTrue(s.drag(0f, -60f))
        assertEquals(0.9f, s.scale, 1e-4f)

        val d = docked()
        d.begin(ResizeState.Handle.LEFT, rows)
        assertEquals(ResizeState.Handle.NONE, d.handle)
    }

    @Test fun resetGoesBackToNormal() {
        val s = docked(scale = 1.2f, lift = 30f)
        assertTrue(s.reset())
        assertEquals(KeyboardResize.DEFAULT_SCALE, s.scale, 0f)
        assertEquals(0f, s.liftDp, 0f)
        assertTrue(s.changed)
        assertFalse(s.reset())

        val f = ResizeState(true, 1f, 0f, density, 0.9f)
        assertTrue(f.reset())
        assertEquals(FloatingState.DEFAULT_WIDTH, f.widthFraction, 0f)
        assertFalse(f.changed)
    }

    @Test fun saveKeepsWhatChanged() {
        val store = FakeStore(heightScale = 1f, resizeLiftDp = 0f)
        val s = ResizeState(false, store.heightScale, store.resizeLiftDp, density)
        s.begin(ResizeState.Handle.MOVE, rows)
        s.drag(0f, 60f)
        s.end()
        assertTrue(s.save(store))
        assertEquals(1f, store.heightScale, 0f)
        assertEquals(20f, store.resizeLiftDp, 1e-3f)

        // Unchanged: nothing written.
        val counting = CountingStore()
        val same = ResizeState(false, counting.heightScale, counting.resizeLiftDp, density)
        assertFalse(same.save(counting))
        assertEquals(0, counting.writes)

        // Floating keeps the height only, and its own: the docked height stays as it was.
        val fs = FakeStore(heightScale = 0.9f, resizeLiftDp = 25f, floatingHeightScale = 1f)
        val f = ResizeState(true, fs.scale(floating = true), fs.resizeLiftDp, density, FloatingState.DEFAULT_WIDTH)
        f.begin(ResizeState.Handle.TOP, rows)
        f.drag(0f, 120f)
        assertTrue(f.save(fs))
        assertEquals(1.2f, fs.floatingHeightScale, 1e-4f)
        assertEquals(1.2f, fs.scale(floating = true), 1e-4f)
        assertEquals(0.9f, fs.heightScale, 0f)
        assertEquals(0.9f, fs.scale(floating = false), 0f)
        assertEquals(25f, fs.resizeLiftDp, 0f)

        // And docked Resize leaves the floating height alone.
        val d = ResizeState(false, fs.scale(floating = false), fs.resizeLiftDp, density)
        d.begin(ResizeState.Handle.TOP, rows)
        d.drag(0f, -60f)
        assertTrue(d.save(fs))
        assertEquals(0.81f, fs.heightScale, 1e-4f)
        assertEquals(1.2f, fs.floatingHeightScale, 1e-4f)
    }

    @Test fun theOverlayIsLaidOutAsGboards() {
        // Gboard docked: the frame over the keyboard, x 0..1080, y 1515..2266.
        val l = ResizeLayout(1080f, 751f, 1f, floating = false)
        assertEquals(6f, l.stroke, 0f)
        assertEquals(45f, l.outerCorner, 0f)
        assertEquals(96f, l.doubleLeft, 0f)
        assertEquals(984f, l.doubleRight, 0f)
        assertEquals(36f, l.tabRadius, 0f)
        assertEquals(318f, l.resetX, 0f)
        assertEquals(540f, l.centerX, 0f)
        assertEquals(762f, l.doneX, 0f)
        assertEquals(156f, l.square, 0f)
        assertEquals(72f, l.moveRadius, 0f)

        assertEquals(ResizeLayout.Target.RESET, l.hit(318f, l.centerY))
        assertEquals(ResizeLayout.Target.RESET, l.hit(318f + 78f + 7f, l.centerY + 78f))
        assertEquals(ResizeLayout.Target.DONE, l.hit(762f, l.centerY - 50f))
        assertEquals(ResizeLayout.Target.MOVE, l.hit(540f, l.centerY))
        assertEquals(ResizeLayout.Target.MOVE, l.hit(540f, l.centerY + 79f))
        assertEquals(ResizeLayout.Target.NONE, l.hit(540f, l.centerY + 120f))
        assertEquals(ResizeLayout.Target.TOP, l.hit(540f, 10f))
        assertEquals(ResizeLayout.Target.TOP, l.hit(20f, 0f))
        assertEquals(ResizeLayout.Target.BOTTOM, l.hit(540f, 745f))
        // No side tabs docked.
        assertEquals(ResizeLayout.Target.NONE, l.hit(5f, l.centerY))
    }

    @Test fun onANarrowCardTheButtonsClearTheSideTabs() {
        val card = ResizeLayout(743f, 702f, 1f, floating = true, cornerPx = 60f)
        assertEquals(60f, card.outerCorner, 0f)
        assertEquals(222f, card.doneX - card.centerX, 1e-4f)
        assertEquals(ResizeLayout.Target.LEFT, card.hit(10f, card.centerY + 120f))
        assertEquals(ResizeLayout.Target.RIGHT, card.hit(735f, card.centerY + 120f))
        assertEquals(ResizeLayout.Target.TOP, card.hit(371f, 5f))
        assertEquals(ResizeLayout.Target.NONE, card.hit(371f, 698f))

        val narrow = ResizeLayout(648f, 702f, 1f, floating = true)
        val edge = ResizeLayout.EDGE_REF
        assertTrue(narrow.resetX - narrow.square / 2f >= edge)
        assertTrue(narrow.doneX + narrow.square / 2f <= narrow.width - edge)
        // The buttons never overlap one another.
        assertTrue(narrow.doneX - narrow.centerX >= narrow.square / 2f + narrow.moveRadius)
    }

    @Test fun colorsFallBackToGboardsBaseline() {
        val light = ResizeColors.fallback(dark = false)
        assertEquals(0xFFFAF8FF.toInt(), light.scrim)
        assertEquals(0xFF475D92.toInt(), light.primary)
        assertEquals(0xFFD9E2FF.toInt(), light.container)
        assertEquals(0xFF2F4578.toInt(), light.onContainer)
        assertEquals(0xFFE2E2E9.toInt(), light.moveFill)
        assertEquals(0xFF1A1B20.toInt(), light.moveGlyph)
        val dark = ResizeColors.fallback(dark = true)
        assertEquals(0xFF38393F.toInt(), dark.scrim)
        assertEquals(0xFFB0C6FF.toInt(), dark.primary)
        assertEquals(0xFF2F4578.toInt(), dark.container)
        assertEquals(0xFFD9E2FF.toInt(), dark.onContainer)
        assertEquals(0xFF1E1F25.toInt(), dark.moveFill)
        assertEquals(0xFFE2E2E9.toInt(), dark.moveGlyph)
        // About 80% scrim and frame.
        assertEquals(0.80f, ResizeColors.scrimAlpha(dark = false) / 255f, 0.01f)
        assertEquals(0.81f, ResizeColors.scrimAlpha(dark = true) / 255f, 0.01f)
        assertEquals(0.80f, ResizeColors.STROKE_ALPHA / 255f, 0.01f)
    }
}
