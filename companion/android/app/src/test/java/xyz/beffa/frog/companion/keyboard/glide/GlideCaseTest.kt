package xyz.beffa.frog.companion.keyboard.glide

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GlideCaseTest {
    private val case = GlideCase.DEFAULT

    @Test fun everydayWordsCostNothingExtra() {
        assertEquals(0f, case.demotion("hello", 9f, "en")!!, 0f)
        assertEquals(0f, case.demotion("don't", 4f, "en")!!, 0f)
    }

    @Test fun aRareWordWithACapitalInsideNeverGlides() {
        // Their nats in en.dict: tRNA 8.25, mRNA 7.75, eBook 9.33.
        assertNull(case.demotion("tRNA", 8.25f, "en"))
        assertNull(case.demotion("mRNA", 7.75f, "en"))
        assertNull(case.demotion("eBook", 9.33f, "en"))
    }

    @Test fun aCommonWordWithACapitalInsideGlidesAsAName() {
        // McDonald's 7.25 and iTunes 7.0 nats in en.dict: they cost what a name that rare costs.
        assertEquals(2f, case.demotion("McDonald's", 7.25f, "en")!!, 0.3f)
        assertEquals(case.demotion("Lottie", 7f, "en")!!, case.demotion("McCarthy", 7f, "en")!!, 1e-6f)
        // A brand spelled so is free (eBay is 7.67 nats).
        assertEquals(0f, case.demotion("eBay", 7.67f, "en")!!, 0f)
    }

    @Test fun unitsAndCodesWithACapitalInsideNeverGlide() {
        // Common enough (kW 6.83, pH 7.08, PhD 6.67 nats) but codes, not words.
        assertNull(case.demotion("kW", 6.83f, "en"))
        assertNull(case.demotion("pH", 7.08f, "en"))
        assertNull(case.demotion("kHz", 7.08f, "en"))
        assertNull(case.demotion("PhD", 6.67f, "en"))
    }

    @Test fun brandsPeopleTypeAreFreeHoweverRareOrSpelled() {
        assertEquals(0f, case.demotion("iPhone", 7f, "en")!!, 0f)
        assertEquals(0f, case.demotion("LinkedIn", 10f, "en")!!, 0f)
        assertEquals(0f, case.demotion("Spotify", 12f, "en")!!, 0f)
        // Only as the maker spells it, and only in its language's list.
        assertNull(case.demotion("iPhone", 7.33f, "fr"))
    }

    @Test fun commonNamesAndAcronymsAreFreeRareOnesCostUpToTheirPenalty() {
        assertEquals(0f, case.demotion("Monday", 5f, "en")!!, 0f)
        assertEquals(0f, case.demotion("TV", 5f, "en")!!, 0f)
        assertEquals(2f, case.demotion("Lottie", 10f, "en")!!, 1e-6f)
        assertEquals(3f, case.demotion("WWII", 10f, "en")!!, 1e-6f)
        // In between, the cost ramps up with rarity.
        val mid = case.demotion("Quinn", 6.5f, "en")!!
        assertTrue(mid > 0f && mid < 2f)
        // "I'm" is one capital, not an acronym.
        assertEquals(0f, case.demotion("I'm", 4f, "en")!!, 0f)
    }

    @Test fun germanNounsAreNotNames() {
        assertEquals(0f, case.demotion("Haus", 9f, "de")!!, 0f)
        assertEquals(3f, case.demotion("ABCD", 10f, "de")!!, 1e-6f)
    }
}
