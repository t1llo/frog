package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.service.Link

/** The debug build's pretend Mac ([KeyboardDemo]): what the playground's extras turn into. */
class KeyboardDemoTest {
    private val rules = KeyboardDemo.Rules

    @Test fun connectedIsAPairedMacOnWifi() {
        val s = rules.status("connected")!!
        assertTrue(s.paired)
        assertEquals(Link.WIFI, s.link)
        assertEquals(KeyboardDemo.Rules.MAC_NAME, s.macName)
        // Extras typed by hand: case and spaces do not matter.
        assertEquals(Link.WIFI, rules.status(" Connected ")?.link)
    }

    @Test fun everyLinkStateCanBeShown() {
        assertEquals(Link.BLUETOOTH, rules.status("bluetooth")?.link)
        assertEquals(Link.SEARCHING, rules.status("searching")?.link)
        assertEquals(Link.OFFLINE, rules.status("offline")?.link)
        val unpaired = rules.status("unpaired")!!
        assertFalse(unpaired.paired)
        assertNull(unpaired.macName)
    }

    @Test fun offOrAnythingElseEndsTheDemo() {
        assertNull(rules.status("off"))
        assertNull(rules.status(null))
        assertNull(rules.status(""))
        assertNull(rules.status("yes please"))
    }

    @Test fun eachClipIsOfferedOnce() {
        assertEquals("Dinner at 8?", rules.clipToOffer("Dinner at 8?", token = 42L, taken = 0L))
        // Taken with this token: not again until the playground stores a new one.
        assertNull(rules.clipToOffer("Dinner at 8?", token = 42L, taken = 42L))
        assertEquals("Dinner at 8?", rules.clipToOffer("Dinner at 8?", token = 43L, taken = 42L))
        assertNull(rules.clipToOffer("", token = 43L, taken = 0L))
        assertNull(rules.clipToOffer(null, token = 43L, taken = 0L))
        assertNull(rules.clipToOffer("hi", token = 0L, taken = 0L))
    }

    @Test fun theDemoRunsOutAfterAnHour() {
        val set = 1_700_000_000_000L
        assertTrue(rules.live(set, set))
        assertTrue(rules.live(set, set + KeyboardDemo.Rules.DEMO_MS - 1))
        // Left on after a capture session: a debug build used with a real Mac shows the real link again.
        assertFalse(rules.live(set, set + KeyboardDemo.Rules.DEMO_MS))
        // Never set, or a clock that went back.
        assertFalse(rules.live(0L, set))
        assertFalse(rules.live(set, set - 1))
    }
}
