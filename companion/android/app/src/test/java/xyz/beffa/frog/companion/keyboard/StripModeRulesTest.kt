package xyz.beffa.frog.companion.keyboard

import android.text.InputType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StripModeRulesTest {
    private val text = InputType.TYPE_CLASS_TEXT
    private val message = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_SHORT_MESSAGE or InputType.TYPE_TEXT_FLAG_MULTI_LINE
    private val search = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_AUTO_COMPLETE
    private val email = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
    private val url = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
    private val password = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
    private val visiblePassword = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
    private val webPassword = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
    private val number = InputType.TYPE_CLASS_NUMBER
    private val numberPassword = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
    private val phone = InputType.TYPE_CLASS_PHONE

    private fun mode(inputType: Int, state: StripModeRules.State = StripModeRules.State()) =
        StripModeRules.resolve(StripModeRules.FieldInfo(inputType), state)

    private val clip = StripModeRules.State(chip = Strip.ChipKind.CLIP)
    private val autofill = StripModeRules.State(autofill = true)
    private val both = StripModeRules.State(autofill = true, chip = Strip.ChipKind.CLIP)

    // Field x clip x autofill -----------------------------------------------------------------------------

    @Test fun everyFieldWithAndWithoutClipAndAutofill() {
        val atRest = mapOf(
            "text" to (text to StripMode.TOOLBAR),
            "email" to (email to StripMode.TOOLBAR),
            "url" to (url to StripMode.TOOLBAR),
            "password" to (password to StripMode.NUMBER_ROW),
            "visible-password" to (visiblePassword to StripMode.NUMBER_ROW),
            "web-password" to (webPassword to StripMode.NUMBER_ROW),
            "number" to (number to StripMode.TOOLBAR),
            "phone" to (phone to StripMode.TOOLBAR),
        )
        for ((name, pair) in atRest) {
            val (type, rest) = pair
            assertEquals("$name at rest", rest, mode(type))
            assertEquals("$name with a clip", StripMode.CHIP, mode(type, clip))
            assertEquals("$name with autofill", StripMode.AUTOFILL, mode(type, autofill))
            assertEquals("$name with a clip and autofill", StripMode.AUTOFILL, mode(type, both))
        }
    }

    @Test fun passwordVariationsAreTextPasswordsOnly() {
        assertTrue(StripModeRules.isPassword(password))
        assertTrue(StripModeRules.isPassword(visiblePassword))
        assertTrue(StripModeRules.isPassword(webPassword))
        assertFalse(StripModeRules.isPassword(text))
        assertFalse(StripModeRules.isPassword(email))
        // A PIN gets the stand-alone pad, not a number row.
        assertFalse(StripModeRules.isPassword(numberPassword))
        assertTrue(StripModeRules.isPad(numberPassword))
        assertTrue(StripModeRules.isPad(phone))
        assertTrue(StripModeRules.isPad(InputType.TYPE_CLASS_DATETIME))
        assertFalse(StripModeRules.isPad(text))
    }

    @Test fun precedencePanelAutofillWordsUndoChipNumberRowToolbar() {
        fun r(panel: Boolean = false, auto: Boolean = false, words: Boolean = false, chip: Strip.ChipKind? = null, pw: Boolean = true) =
            StripModeRules.resolve(pw, panel, auto, words, chip)
        assertEquals(StripMode.PANEL_HEADER, r(panel = true, auto = true, words = true, chip = Strip.ChipKind.UNDO))
        assertEquals(StripMode.AUTOFILL, r(auto = true, words = true, chip = Strip.ChipKind.UNDO))
        assertEquals(StripMode.SUGGESTIONS, r(words = true, chip = Strip.ChipKind.UNDO))
        assertEquals(StripMode.UNDO, r(chip = Strip.ChipKind.UNDO))
        assertEquals(StripMode.CHIP, r(chip = Strip.ChipKind.MAC))
        assertEquals(StripMode.NUMBER_ROW, r())
        assertEquals(StripMode.TOOLBAR, r(pw = false))
        // Autofill wins over the number row and the toolbar.
        assertEquals(StripMode.AUTOFILL, r(auto = true))
        assertEquals(StripMode.AUTOFILL, r(auto = true, pw = false))
    }

    @Test fun passwordFieldsHideTheSideButtonsButPanelsKeepTheirBack() {
        assertFalse(StripModeRules.showsSideButtons(StripMode.NUMBER_ROW, password = true))
        assertFalse(StripModeRules.showsSideButtons(StripMode.CHIP, password = true))
        assertFalse(StripModeRules.showsSideButtons(StripMode.AUTOFILL, password = true))
        assertTrue(StripModeRules.showsSideButtons(StripMode.PANEL_HEADER, password = true))
        assertTrue(StripModeRules.showsSideButtons(StripMode.TOOLBAR, password = false))
        assertTrue(StripModeRules.showsSideButtons(StripMode.CHIP, password = false))
    }

    @Test fun padsCollapseTheStripUnlessAClipOrLoginWaits() {
        assertTrue(StripModeRules.collapses(mode(number), pad = true))
        assertFalse(StripModeRules.collapses(mode(number, clip), pad = true))
        assertFalse(StripModeRules.collapses(mode(phone, autofill), pad = true))
        assertFalse(StripModeRules.collapses(mode(text), pad = false))
    }

    @Test fun deleteUndoNeverInPasswordsOrPads() {
        assertTrue(StripModeRules.deleteUndoAllowed(text))
        assertTrue(StripModeRules.deleteUndoAllowed(message))
        assertFalse(StripModeRules.deleteUndoAllowed(password))
        assertFalse(StripModeRules.deleteUndoAllowed(webPassword))
        assertFalse(StripModeRules.deleteUndoAllowed(numberPassword))
        assertFalse(StripModeRules.deleteUndoAllowed(phone))
    }

    @Test fun wordsMeansAnyFilledSlotOrEmoji() {
        assertFalse(StripModeRules.hasWords(emptyList(), emptyList()))
        assertFalse(StripModeRules.hasWords(listOf("", "", ""), emptyList()))
        assertTrue(StripModeRules.hasWords(listOf("", "the", ""), emptyList()))
        assertTrue(StripModeRules.hasWords(listOf("", "", ""), listOf("🍕")))
    }

    // Captured scenes ---------------------------------------------------------------------------------------

    private fun words(vararg w: String, emoji: List<String> = emptyList()) =
        StripModeRules.State(words = StripModeRules.hasWords(w.toList(), emoji))

    @Test fun restScenesShowTheToolbar() {
        assertEquals("rest_text", StripMode.TOOLBAR, mode(text))
        assertEquals("rest_message", StripMode.TOOLBAR, mode(message))
        assertEquals("rest_search", StripMode.TOOLBAR, mode(search))
        assertEquals("rest_email", StripMode.TOOLBAR, mode(email))
        assertEquals("rest_url", StripMode.TOOLBAR, mode(url))
    }

    @Test fun typingScenesShowSuggestions() {
        assertEquals("typing_partial", StripMode.SUGGESTIONS, mode(text, words("hel", "hello", "help")))
        assertEquals("typo_helo", StripMode.SUGGESTIONS, mode(text, words("helo", "hello", "help")))
        assertEquals("nextword", StripMode.SUGGESTIONS, mode(text, words("I", "the", "a")))
        assertEquals("emoji_suggest", StripMode.SUGGESTIONS, mode(text, words("pizza", "pizza", "", emoji = listOf("🍕"))))
        assertEquals("glide", StripMode.SUGGESTIONS, mode(text, words("hello", "hellos", "")))
    }

    @Test fun otherScenes() {
        // After a sentence's period nothing is predicted: the toolbar, not three empty slots.
        assertEquals("sentence", StripMode.TOOLBAR, mode(text, words("", "", "")))
        assertEquals("clip_strip", StripMode.CHIP, mode(text, clip))
        assertEquals("rest_password", StripMode.NUMBER_ROW, mode(password))
        assertEquals("word delete", StripMode.UNDO, mode(text, StripModeRules.State(chip = Strip.ChipKind.UNDO)))
    }

    // Frame coalescing -----------------------------------------------------------------------------------------

    private class Frames {
        var scheduled = 0
        var unscheduled = 0
        var runs = 0
        val coalescer = FrameCoalescer({ scheduled++ }, { unscheduled++ }, { runs++ })
    }

    @Test fun manyRequestsBeforeAFrameGiveOneRefresh() {
        val f = Frames()
        repeat(12) { f.coalescer.request() }
        // Nothing runs inside the key handler: the refresh waits for the frame.
        assertEquals(0, f.runs)
        assertEquals(1, f.scheduled)
        assertTrue(f.coalescer.pending)
        f.coalescer.frame()
        assertEquals(1, f.runs)
        assertFalse(f.coalescer.pending)
        f.coalescer.frame()
        assertEquals(1, f.runs)
        f.coalescer.request()
        f.coalescer.frame()
        assertEquals(2, f.runs)
        assertEquals(2, f.scheduled)
    }

    @Test fun runNowDropsTheQueuedFrame() {
        val f = Frames()
        f.coalescer.request()
        f.coalescer.runNow()
        assertEquals(1, f.runs)
        assertEquals(1, f.unscheduled)
        f.coalescer.frame()
        assertEquals(1, f.runs)
        // Without a queued frame there is nothing to remove.
        f.coalescer.runNow()
        assertEquals(2, f.runs)
        assertEquals(1, f.unscheduled)
    }

    @Test fun cancelDropsTheQueuedFrameWithoutRunning() {
        val f = Frames()
        f.coalescer.request()
        f.coalescer.cancel()
        assertEquals(1, f.unscheduled)
        assertFalse(f.coalescer.pending)
        // A frame callback that still comes (or a late one) does nothing after the service went away.
        f.coalescer.frame()
        assertEquals(0, f.runs)
        f.coalescer.cancel()
        assertEquals(1, f.unscheduled)
    }
}
