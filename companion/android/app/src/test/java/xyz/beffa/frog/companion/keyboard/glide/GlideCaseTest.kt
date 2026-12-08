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

    @Test fun aCapitalInsideAWordNeverGlides() {
        assertNull(case.demotion("tRNA", 9f, "en"))
        assertNull(case.demotion("McDonald", 8f, "en"))
        assertNull(case.demotion("eBook", 7f, "en"))
    }

    @Test fun brandsPeopleTypeAreFreeHoweverRareOrSpelled() {
        assertEquals(0f, case.demotion("iPhone", 7f, "en")!!, 0f)
        assertEquals(0f, case.demotion("LinkedIn", 10f, "en")!!, 0f)
        assertEquals(0f, case.demotion("Spotify", 12f, "en")!!, 0f)
        // Only as the maker spells it, and only in its language's list.
        assertNull(case.demotion("iPhone", 7f, "fr"))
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
