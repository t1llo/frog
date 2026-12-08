package xyz.beffa.frog.companion.keyboard

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import xyz.beffa.frog.companion.ui.ThemeCardSpec
import xyz.beffa.frog.companion.ui.ThemeCatalog
import kotlin.math.abs
import kotlin.math.roundToInt

class ThemeCatalogTest {

    // Order and ids -------------------------------------------------------------------------------

    @Test
    fun defaultSectionFollowsGboardsOrder() {
        val ids = ThemeCatalog.cards(ThemeCatalog.Section.DEFAULT, dynamicAvailable = true).map { it.id }
        assertEquals(listOf("dynamic", "system", "light", "dark"), ids)
        val labels = ThemeCatalog.cards(ThemeCatalog.Section.DEFAULT, dynamicAvailable = true).map { it.label }
        assertEquals(listOf("Dynamic Color", "System Auto", "Default", "Default Dark"), labels)
    }

    @Test
    fun dynamicColorOnlyWithMaterialYou() {
        val ids = ThemeCatalog.cards(ThemeCatalog.Section.DEFAULT, dynamicAvailable = false).map { it.id }
        assertEquals(listOf("system", "light", "dark"), ids)
    }

    @Test
    fun colorsSectionHasFrogStylesFirstThenSolidColoursWithoutLabels() {
        val colors = ThemeCatalog.cards(ThemeCatalog.Section.COLORS, dynamicAvailable = true)
        assertEquals(
            listOf("frog", "clean", "amoled", "sage", "mist", "graphite", "paper", "charcoal", "crimson", "forest", "ocean", "violet"),
            colors.map { it.id },
        )
        assertTrue(colors.all { it.label == null })
        // Whole rows of three, like Gboard's grid.
        assertEquals(0, colors.size % ThemeCardSpec.COLUMNS)
    }

    @Test
    fun everyStyleHasExactlyOneCardAndPageOrderIsDefaultThenColors() {
        val cards = ThemeCatalog.cards(dynamicAvailable = true)
        assertEquals(KeyboardThemeStyle.entries.map { it.id }.sorted(), cards.map { it.id }.sorted())
        val firstColor = cards.indexOfFirst { it.section == ThemeCatalog.Section.COLORS }
        assertTrue(cards.take(firstColor).all { it.section == ThemeCatalog.Section.DEFAULT })
        assertTrue(cards.drop(firstColor).all { it.section == ThemeCatalog.Section.COLORS })
    }

    @Test
    fun idsAreStableAndRoundTripThroughTheStoredStyle() {
        for (card in ThemeCatalog.cards(dynamicAvailable = true)) {
            assertEquals(card.style, ThemeCatalog.styleFor(card.id))
            assertEquals(card.style, KeyboardThemeStyle.byId(card.id))
        }
        // Unknown or missing values fall back to Dynamic Color, the default.
        assertEquals(KeyboardThemeStyle.DYNAMIC, KeyboardThemeStyle.byId(null))
        assertEquals(KeyboardThemeStyle.DYNAMIC, KeyboardThemeStyle.byId("nope"))
    }

    @Test
    fun selectedCardFollowsStoredStyle() {
        assertEquals("dark", ThemeCatalog.selectedId(KeyboardThemeStyle.DARK, dynamicAvailable = true))
        assertEquals("dynamic", ThemeCatalog.selectedId(KeyboardThemeStyle.DYNAMIC, dynamicAvailable = true))
        // Without Material You, Dynamic Color draws Clean's colours, so Clean carries the check.
        assertEquals("clean", ThemeCatalog.selectedId(KeyboardThemeStyle.DYNAMIC, dynamicAvailable = false))
    }

    // Colours -------------------------------------------------------------------------------------

    private fun swatch(bg: Long, key: Long, enter: Long) = ThemeCatalog.Swatch(bg.toInt(), key.toInt(), enter.toInt())

    @Test
    fun defaultCardsUseGboardsSampledColours() {
        val cards = ThemeCatalog.cards(dynamicAvailable = true).associateBy { it.id }
        val light = swatch(0xFFF0F4F9, 0xFFFFFFFF, 0xFF0B57D0)
        val dark = swatch(0xFF1E1F20, 0xFF444746, 0xFFA8C7FA)
        assertEquals(light, cards.getValue("light").swatch(darkPage = false))
        assertEquals(light, cards.getValue("light").swatch(darkPage = true))
        assertEquals(dark, cards.getValue("dark").swatch(darkPage = false))
        assertEquals(dark, cards.getValue("dark").swatch(darkPage = true))
        val auto = cards.getValue("system")
        assertTrue(auto.split)
        assertEquals(light, auto.light)
        assertEquals(dark, auto.dark)
        assertFalse(cards.getValue("light").split)
    }

    @Test
    fun dynamicCardFallsBackToMaterialBaseline() {
        val card = ThemeCatalog.cards(dynamicAvailable = true).first { it.id == "dynamic" }
        assertEquals(swatch(0xFFEEEDF4, 0xFFFFFFFF, 0xFFDCE2F9), card.swatch(darkPage = false))
        assertEquals(swatch(0xFF1E1F25, 0xFF33343A, 0xFF404659), card.swatch(darkPage = true))
    }

    @Test
    fun colourCardsMatchTheirKeyboardPalettes() {
        val expected = mapOf(
            "frog" to (swatch(0xFFEBF0EC, 0xFFFFFFFF, 0xFF4E895B) to swatch(0xFF1B1E1C, 0xFF2F3430, 0xFF4E895B)),
            "clean" to (swatch(0xFFEEEDF4, 0xFFFFFFFF, 0xFFDCE2F9) to swatch(0xFF1E1F25, 0xFF33343A, 0xFF404659)),
            "amoled" to (swatch(0xFFF4F5F7, 0xFFFFFFFF, 0xFFE3E6EC) to swatch(0xFF000000, 0xFF1D1E22, 0xFF2D313B)),
            "sage" to (swatch(0xFFE8F0EA, 0xFFFCFEFC, 0xFFD1E4D6) to swatch(0xFF171D19, 0xFF2A332D, 0xFF34473A)),
            "mist" to (swatch(0xFFE3E9EC, 0xFFF7F9FA, 0xFF1F7A70) to null),
            "graphite" to (swatch(0xFF202629, 0xFF343C40, 0xFF7FCBBF) to null),
            "paper" to (swatch(0xFFECECE6, 0xFFFFFFFF, 0xFF2F62D0) to null),
            "charcoal" to (swatch(0xFF2B2D30, 0xFF414448, 0xFF8AB4F8) to null),
            "crimson" to (swatch(0xFF9F2A26, 0xFFB8443F, 0xFFFFC9C2) to null),
            "forest" to (swatch(0xFF2E6B43, 0xFF3F8257, 0xFFCDEFD5) to null),
            "ocean" to (swatch(0xFF1C4F8A, 0xFF2F66A6, 0xFFCFE3FF) to null),
            "violet" to (swatch(0xFF4E3A86, 0xFF64509E, 0xFFE4D9FF) to null),
        )
        for (card in ThemeCatalog.cards(ThemeCatalog.Section.COLORS, dynamicAvailable = true)) {
            val (light, dark) = expected.getValue(card.id)
            assertEquals(card.id, light, card.swatch(darkPage = false))
            // Solid colours keep one look on a dark page; Frog's styles follow it.
            assertEquals(card.id, dark ?: light, card.swatch(darkPage = true))
        }
    }

    @Test
    fun cardSwatchesAreTheKeyboardsOwnColours() {
        for (style in KeyboardThemeStyle.entries) {
            for (dark in listOf(false, true)) {
                val p = KeyboardPalettes.fixedPalette(style, dark)
                assertEquals(ThemeCatalog.Swatch(p.background, p.key, p.enterKey), ThemeCatalog.swatchOf(style, dark))
            }
        }
    }

    @Test
    fun solidPresetsKeepReadableInkOnTheEnterKey() {
        for (style in KeyboardThemeStyle.entries.filter { it.ordinal >= KeyboardThemeStyle.MIST.ordinal }) {
            val p = KeyboardPalettes.fixedPalette(style, dark = false)
            val contrast = abs(KeyboardPalettes.luminance(p.enterKey) - KeyboardPalettes.luminance(p.onEnterKey))
            assertTrue("${style.id} enter contrast $contrast", contrast > 0.35f)
            assertNotEquals(style.id, p.background, p.key)
        }
    }

    // Geometry, against Gboard's page on a 1080 px phone at density 2.625 -----------------------------

    private val density = 2.625f
    private val screenDp = 1080f / density

    private fun px(dp: Float) = (dp * density).roundToInt()

    private fun assertPx(what: String, expected: Int, actualPx: Int) =
        assertTrue("$what: expected $expected px ±4, got $actualPx", abs(expected - actualPx) <= 4)

    @Test
    fun cardGridMatchesGboard() {
        val w = ThemeCardSpec.cardWidthDp(screenDp)
        val h = ThemeCardSpec.cardHeightDp(screenDp)
        assertPx("card width", 296, px(w))
        assertPx("card height", 222, px(h))
        assertPx("first card x", 72, px(ThemeCardSpec.cardLeftDp(screenDp, 0)))
        assertPx("second card x", 392, px(ThemeCardSpec.cardLeftDp(screenDp, 1)))
        assertPx("third card x", 712, px(ThemeCardSpec.cardLeftDp(screenDp, 2)))
        assertPx("third card right", 1008, px(ThemeCardSpec.cardLeftDp(screenDp, 2) + w))
        assertPx("gutter", 24, px(ThemeCardSpec.GUTTER_DP))
        assertPx("ring", 9, px(ThemeCardSpec.RING_DP))
        assertPx("corner", 55, px(ThemeCardSpec.CORNER_DP))
    }

    @Test
    fun thumbnailMarksMatchGboard() {
        val w = ThemeCardSpec.cardWidthDp(screenDp) * density
        val h = ThemeCardSpec.cardHeightDp(screenDp) * density
        assertPx("pill left", 90, (w * ThemeCardSpec.PILL_LEFT).roundToInt())
        assertPx("pill right", 206, (w * ThemeCardSpec.PILL_RIGHT).roundToInt())
        assertPx("pill top", 162, (h * ThemeCardSpec.PILL_TOP).roundToInt())
        assertPx("pill bottom", 186, (h * ThemeCardSpec.PILL_BOTTOM).roundToInt())
        assertPx("enter left", 234, (w * ThemeCardSpec.ENTER_LEFT).roundToInt())
        assertPx("enter right", 271, (w * ThemeCardSpec.ENTER_RIGHT).roundToInt())
        assertPx("enter top", 159, (h * ThemeCardSpec.ENTER_TOP).roundToInt())
        assertPx("enter bottom", 189, (h * ThemeCardSpec.ENTER_BOTTOM).roundToInt())
        assertPx("badge diameter", 96, (w * ThemeCardSpec.BADGE_DIAMETER).roundToInt())
        assertPx("badge centre x", 148, (w / 2).roundToInt())
        assertPx("badge centre y", 111, (h / 2).roundToInt())
    }

    @Test
    fun verticalRhythmMatchesGboard() {
        // Gboard: card 1206-1428, label baseline 1464, next card 1502; Colors baseline 1921 after the
        // last label at 1760; cards start 69 px under a section's baseline.
        assertPx("section baseline to cards", 69, px(ThemeCardSpec.SECTION_TO_CARDS_DP))
        assertPx("card bottom to label baseline", 36, px(ThemeCardSpec.LABEL_BASELINE_DP))
        assertPx("label baseline to next row", 38, px(ThemeCardSpec.LABEL_TO_NEXT_ROW_DP))
        assertPx("label to next section", 161, px(ThemeCardSpec.NEXT_SECTION_BASELINE_DP))
        assertPx("collapse button", 72, px(ThemeCardSpec.CHEVRON_BUTTON_DP))
        assertPx("collapse button right edge", 971, 1080 - px(ThemeCardSpec.CHEVRON_END_DP))
    }

    // Preferences -----------------------------------------------------------------------------------

    @Test
    fun prefsDefaultsKeepOwnerDecisions() {
        val prefs = KeyboardPrefs(FakePrefs())
        assertFalse("auto-capitalisation is off by default", prefs.autoCapitalize)
        assertFalse("key vibration is off by default", prefs.vibrate)
        assertFalse(prefs.numberRow)
        assertEquals(KeyboardThemeStyle.DYNAMIC, prefs.themeStyle)
        assertEquals(KeyboardHeight.NORMAL, prefs.heightPreset)
        assertEquals(KeyboardLift.NORMAL, prefs.bottomLift)
    }

    @Test
    fun themeAndLayoutPrefsUseTheirStoredKeys() {
        val store = FakePrefs()
        val prefs = KeyboardPrefs(store)
        prefs.themeStyle = KeyboardThemeStyle.CRIMSON
        prefs.heightPreset = KeyboardHeight.TALL
        prefs.bottomLift = KeyboardLift.RAISED
        prefs.numberRow = true
        assertEquals("crimson", store.values[KeyboardPrefs.KEY_THEME_STYLE])
        assertEquals("theme_style", KeyboardPrefs.KEY_THEME_STYLE)
        assertEquals("tall", store.values["height_preset"])
        assertEquals("raised", store.values["bottom_lift"])
        assertEquals(true, store.values["number_row"])
        // A fresh reader sees what Settings or the Theme page stored.
        val again = KeyboardPrefs(store)
        assertEquals(KeyboardThemeStyle.CRIMSON, again.themeStyle)
        assertEquals(KeyboardHeight.TALL, again.heightPreset)
        assertEquals(KeyboardLift.RAISED, again.bottomLift)
        assertTrue(again.numberRow)
    }

    @Test
    fun valuesStoredBeforeTheGalleryStillLoad() {
        val store = FakePrefs()
        store.values["theme_style"] = "sage"
        store.values["height_preset"] = "compact"
        store.values["bottom_lift"] = "low"
        val prefs = KeyboardPrefs(store)
        assertEquals(KeyboardThemeStyle.SAGE, prefs.themeStyle)
        assertEquals(KeyboardHeight.COMPACT, prefs.heightPreset)
        assertEquals(KeyboardLift.LOW, prefs.bottomLift)
        assertNull(KeyboardThemeStyle.SAGE.fixedDark)
    }

    /** In-memory SharedPreferences, enough for KeyboardPrefs. */
    private class FakePrefs : SharedPreferences {
        val values = mutableMapOf<String, Any?>()

        override fun getAll(): MutableMap<String, *> = values
        override fun getString(key: String, defValue: String?): String? = values[key] as? String ?: defValue
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? =
            values[key] as? MutableSet<String> ?: defValues
        override fun getInt(key: String, defValue: Int): Int = values[key] as? Int ?: defValue
        override fun getLong(key: String, defValue: Long): Long = values[key] as? Long ?: defValue
        override fun getFloat(key: String, defValue: Float): Float = values[key] as? Float ?: defValue
        override fun getBoolean(key: String, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue
        override fun contains(key: String): Boolean = key in values
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = mutableMapOf<String, Any?>()
            private var clear = false
            override fun putString(key: String, value: String?) = apply { pending[key] = value }
            override fun putStringSet(key: String, values: MutableSet<String>?) = apply { pending[key] = values }
            override fun putInt(key: String, value: Int) = apply { pending[key] = value }
            override fun putLong(key: String, value: Long) = apply { pending[key] = value }
            override fun putFloat(key: String, value: Float) = apply { pending[key] = value }
            override fun putBoolean(key: String, value: Boolean) = apply { pending[key] = value }
            override fun remove(key: String) = apply { pending[key] = null }
            override fun clear() = apply { clear = true }
            override fun commit(): Boolean {
                apply()
                return true
            }
            override fun apply() {
                if (clear) values.clear()
                for ((k, v) in pending) if (v == null) values.remove(k) else values[k] = v
            }
        }
    }
}
