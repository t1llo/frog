package xyz.beffa.frog.companion.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReconnectPolicyTest {
    @Test fun onlyFirstExplicitAttemptShowsSearching() {
        assertTrue(ReconnectPolicy.showSearching(0))
        assertFalse(ReconnectPolicy.showSearching(1))
        assertFalse(ReconnectPolicy.showSearching(5))
    }

    @Test fun backsOffCalmlyAndStopsBleSpamWhenAway() {
        assertEquals(15_000L, ReconnectPolicy.backoffMs(1, onWifi = true))
        assertEquals(45_000L, ReconnectPolicy.backoffMs(2, onWifi = true))
        assertEquals(120_000L, ReconnectPolicy.backoffMs(3, onWifi = true))
        assertEquals(300_000L, ReconnectPolicy.backoffMs(4, onWifi = true))

        assertEquals(45_000L, ReconnectPolicy.backoffMs(1, onWifi = false))
        assertEquals(180_000L, ReconnectPolicy.backoffMs(2, onWifi = false))
        assertEquals(600_000L, ReconnectPolicy.backoffMs(3, onWifi = false))

        assertTrue(ReconnectPolicy.shouldScanBle(0, onWifi = false))
        assertTrue(ReconnectPolicy.shouldScanBle(1, onWifi = false))
        assertFalse(ReconnectPolicy.shouldScanBle(2, onWifi = false))
        assertFalse(ReconnectPolicy.shouldScanBle(3, onWifi = true))
    }
}
