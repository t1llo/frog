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

    @Test fun padsCollapseTheStripEvenWithAClipOnOfferButNotForALogin() {
        assertTrue(StripModeRules.collapses(mode(number), pad = true))
        // Gboard's rest_number and rest_phone show nothing while its clip is offered everywhere else.
        assertTrue(StripModeRules.collapses(mode(number, clip), pad = true))
        assertTrue(StripModeRules.collapses(mode(phone, clip), pad = true))
        assertTrue(StripModeRules.collapses(mode(phone, StripModeRules.State(chip = Strip.ChipKind.MAC)), pad = true))
        assertFalse(StripModeRules.collapses(mode(phone, autofill), pad = true))
        assertFalse(StripModeRules.collapses(mode(number, both), pad = true))
        assertFalse(StripModeRules.collapses(StripMode.PANEL_HEADER, pad = true))
        assertFalse(StripModeRules.collapses(mode(text), pad = false))
        assertFalse(StripModeRules.collapses(mode(text, clip), pad = false))
    }

    @Test fun passwordFieldsShowTheMaskedChipOverTheNumberRow() {
        assertEquals(StripMode.CHIP, mode(password, clip))
        assertEquals(StripMode.CHIP, mode(webPassword, StripModeRules.State(chip = Strip.ChipKind.MAC)))
        assertEquals(StripMode.NUMBER_ROW, mode(password))
        // A login from the password manager wins over the clip.
        assertEquals(StripMode.AUTOFILL, mode(password, both))
    }

    @Test fun suggestionsHideTheChipAndItComesBackWhenTheStripIsIdle() {
        // "i think its fine. " in Gboard's dark run: the chip, suggestions while typing, the chip again.
        assertEquals(StripMode.CHIP, mode(message, clip))
        assertEquals(StripMode.SUGGESTIONS, mode(message, clip.copy(words = true)))
        assertEquals(StripMode.CHIP, mode(message, clip.copy(words = false)))
        // An Undo chip shows instead of the clip.
        assertEquals(StripMode.UNDO, mode(text, StripModeRules.State(chip = Strip.ChipKind.UNDO)))
    }

    // Space-bar cursor drag ------------------------------------------------------------------------------------

    @Test fun aCursorDragFreezesThenEmptiesThenResolves() {
        val f = StripFreeze()
        // rec_accent_cursor: "é | everything | enjoy" when the space bar becomes a trackpad.
        val typing = StripModeRules.State(words = true)
        f.dragStart(mode(text, typing))
        assertEquals(StripHold.FROZEN, f.hold)
        assertFalse(f.live)
        // The drag finished the word: live, the strip would be the toolbar, but it keeps the words.
        val moved = StripModeRules.State(hold = f.hold, held = f.held)
        assertEquals(StripMode.SUGGESTIONS, mode(text, moved))
        // A second start while frozen keeps what the strip showed first.
        f.dragStart(StripMode.TOOLBAR)
        assertEquals(StripMode.SUGGESTIONS, f.held)
        assertTrue(f.dragEnd())
        assertEquals(StripMode.EMPTY, mode(text, StripModeRules.State(hold = f.hold, held = f.held)))
        assertFalse(f.dragEnd())
        assertTrue(f.settle())
        assertTrue(f.live)
        assertEquals(StripMode.TOOLBAR, mode(text, StripModeRules.State(hold = f.hold, held = f.held)))
        assertFalse(f.settle())
    }

    @Test fun neverTheToolbarWhileFrozen() {
        val held = listOf(StripMode.SUGGESTIONS, StripMode.CHIP, StripMode.UNDO, StripMode.NUMBER_ROW)
        val inputs = listOf(
            StripModeRules.State(),
            StripModeRules.State(words = true),
            StripModeRules.State(chip = Strip.ChipKind.CLIP),
            StripModeRules.State(chip = Strip.ChipKind.UNDO),
        )
        for (h in held) for (i in inputs) {
            val frozen = i.copy(hold = StripHold.FROZEN, held = h)
            assertEquals("held $h with $i", h, mode(text, frozen))
            assertEquals(StripMode.EMPTY, mode(text, i.copy(hold = StripHold.SETTLING, held = h)))
        }
        // An open panel and a password manager's logins are never held back.
        assertEquals(StripMode.PANEL_HEADER, mode(text, StripModeRules.State(panelOpen = true, hold = StripHold.FROZEN, held = StripMode.SUGGESTIONS)))
        assertEquals(StripMode.AUTOFILL, mode(text, StripModeRules.State(autofill = true, hold = StripHold.SETTLING)))
    }

    @Test fun aSecondDragWhileSettlingKeepsTheWords() {
        val f = StripFreeze()
        f.dragStart(StripMode.SUGGESTIONS)
        f.dragEnd()
        // Within the empty moment the strip shows EMPTY; a quick second drag keeps the first one's words.
        f.dragStart(mode(text, StripModeRules.State(hold = f.hold, held = f.held)))
        assertEquals(StripHold.FROZEN, f.hold)
        assertEquals(StripMode.SUGGESTIONS, mode(text, StripModeRules.State(hold = f.hold, held = f.held)))
        assertTrue(f.dragEnd())
        assertTrue(f.settle())
        // Live again: the next drag holds what the strip shows then.
        f.dragStart(StripMode.CHIP)
        assertEquals(StripMode.CHIP, f.held)
    }

    @Test fun aNewFieldDropsTheHold() {
        val f = StripFreeze()
        assertFalse(f.reset())
        f.dragStart(StripMode.SUGGESTIONS)
        assertTrue(f.reset())
        assertTrue(f.live)
        f.dragStart(StripMode.CHIP)
        f.dragEnd()
        assertTrue(f.reset())
        assertFalse(f.settle())
    }

    @Test fun theEmptyStripTakesNoTaps() {
        val g = StripGeometry(1080f, 156f, 3f, 360f / 411f, 65.5f, 6f)
        assertEquals(StripHit.NONE, g.hit(540f, 64f, StripMode.EMPTY, sides = true))
        assertTrue(StripModeRules.SETTLE_MS in 1L..250L)
    }

    @Test fun deleteUndoNeverInPasswordsOrPads() {
        assertTrue(StripModeRules.deleteUndoAllowed(text))
        assertTrue(StripModeRules.deleteUndoAllowed(message))
        assertFalse(StripModeRules.deleteUndoAllowed(password))
        assertFalse(StripModeRules.deleteUndoAllowed(webPassword))
        assertFalse(StripModeRules.deleteUndoAllowed(numberPassword))
        assertFalse(StripModeRules.deleteUndoAllowed(phone))
        // So the pads, which collapse the strip, never have a delete's Undo to lose.
        assertFalse(StripModeRules.deleteUndoAllowed(number))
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

    @Test fun darkRunScenesWithACopyOnOffer() {
        // Gboard's dark run, after one copy: the chip at rest in every text field and on every page,
        // masked in the password field, nothing on the pads.
        val onOffer = listOf(
            "rest_text" to text, "rest_message" to message, "rest_email" to email, "rest_url" to url,
            "rest_search" to search, "shift" to text, "capslock" to text, "symbols" to text,
            "symbols2" to text, "preview_q" to text, "space_hold" to text,
        )
        for ((scene, type) in onOffer) {
            assertEquals(scene, StripMode.CHIP, mode(type, clip))
            assertFalse(scene, StripModeRules.collapses(mode(type, clip), pad = false))
        }
        assertEquals("sentence", StripMode.CHIP, mode(message, clip.copy(words = StripModeRules.hasWords(listOf("", "", ""), emptyList()))))
        assertEquals("rest_password", StripMode.CHIP, mode(password, clip))
        assertTrue("rest_number", StripModeRules.collapses(mode(number, clip), pad = true))
        assertTrue("rest_phone", StripModeRules.collapses(mode(phone, clip), pad = true))
        assertEquals("nextword", StripMode.SUGGESTIONS, mode(text, clip.copy(words = true)))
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
