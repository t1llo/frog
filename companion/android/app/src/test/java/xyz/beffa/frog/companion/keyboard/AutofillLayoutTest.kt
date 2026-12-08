package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Test

class AutofillLayoutTest {
    @Test fun chipSitsInGboardsSlotOnTheStripRow() {
        // 1080 px at density 3: the strip starts at y 1515 and its content row is centred 65.5 px
        // below; Gboard's password chip (like the clip chip) spans y 1533 to 1628, 96 px tall.
        val top = AutofillLayout.chipTop(KeyboardGeometry.STRIP_ROW_CENTER_DP * 3f, 96)
        assertEquals(1533, 1515 + top)
        assertEquals(1628, 1515 + top + 96 - 1)
    }

    @Test fun chipStaysCentredAtOtherDensities() {
        // 2.625 (a 411 dp phone): row centre 57.3 px, chip 84 px.
        assertEquals(15, AutofillLayout.chipTop(KeyboardGeometry.STRIP_ROW_CENTER_DP * 2.625f, 84))
    }
}
