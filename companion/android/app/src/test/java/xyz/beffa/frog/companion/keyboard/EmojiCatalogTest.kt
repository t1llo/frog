package xyz.beffa.frog.companion.keyboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class EmojiCatalogTest {
    private val catalog by lazy { EmojiCatalog.parse(File("src/main/assets/emoji/emoji.txt").readText()) }

    private fun group(g: EmojiCatalog.Group) = catalog.categories.first { it.group == g }

    @Test fun parsesAllGroupsInGboardOrder() {
        assertEquals(EmojiCatalog.Group.entries.toList(), catalog.categories.map { it.group })
        assertTrue(catalog.size > 1700)
        assertEquals("😀", group(EmojiCatalog.Group.SMILEYS).cells.first().emoji)
        assertTrue(group(EmojiCatalog.Group.FLAGS).cells.size > 250)
        // Travel comes before activities, as in Unicode and Gboard.
        val travel = catalog.categories.indexOfFirst { c -> c.cells.any { it.emoji == "🚗" } }
        val activities = catalog.categories.indexOfFirst { c -> c.cells.any { it.emoji == "⚽" } }
        assertTrue(travel < activities)
    }

    @Test fun smileysFollowGooglesPickerOrder() {
        // The first two grid rows of Gboard's Smileys & Emotions (9 columns), from its captures.
        val first = group(EmojiCatalog.Group.SMILEYS).cells.take(18).joinToString("") { it.emoji }
        assertEquals("😀😃😄😁😆😅😂🤣😭" + "😉😗😙😚😘🥰😍🤩🥳", first)
        assertEquals(
            listOf("smileys", "people", "animals", "food", "travel", "activities", "objects", "symbols", "flags"),
            catalog.categories.map { it.group.id },
        )
    }

    @Test fun coversNewAndZwjEmoji() {
        for (e in listOf("🫩", "🙂‍↕️", "🐦‍🔥", "🍋‍🟩", "⛓️‍💥", "🇨🇭", "🏴󠁧󠁢󠁳󠁣󠁴󠁿", "❤️‍🔥", "🧑‍🧑‍🧒")) {
            assertNotNull(e, catalog.cellOf(e))
        }
        // Gender forms live behind the person's cell; families without a picker cell still appear.
        assertEquals("🙋", catalog.cellOf("🙋‍♀️")?.emoji)
        assertNotNull(catalog.cellOf("👪"))
    }

    @Test fun everyEmojiIsFullyQualifiedOnce() {
        val all = catalog.allEmoji()
        assertEquals(all.size, all.toSet().size)
        assertTrue("❤️" in all)
        assertFalse("❤" in all) // without its presentation selector
        // Lookups still work for text that lost its selector.
        assertEquals("❤️", catalog.cellOf("❤")?.emoji)
    }

    @Test fun variantsCoverTonesAndGenders() {
        val thumbs = catalog.cellOf("👍")!!
        assertEquals(listOf("👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"), thumbs.variants)
        val raising = catalog.cellOf("🙋")!!
        assertEquals(18, raising.variants.size)
        assertEquals(listOf(6, 6, 6), VariantLayout.rows(raising.variants).map { it.size })
        val handshake = catalog.cellOf("🤝")!!
        assertEquals(26, handshake.variants.size)
        assertEquals(listOf(1, 5, 5, 5, 5, 5), VariantLayout.rows(handshake.variants).map { it.size })
        assertFalse(catalog.cellOf("😀")!!.hasVariants)
    }

    @Test fun skinTonesAreOnlyEverLongPressVariants() {
        for (cat in catalog.categories) for (cell in cat.cells) {
            assertTrue("toned grid cell ${cell.emoji}", SkinTone.tonesOf(cell.emoji).isEmpty())
        }
    }

    @Test fun newTwoPersonEmojiKeepTheirMixedToneGrid() {
        // emoji2 lists the Emoji 17 wrestlers and bunny ears without tones; each form still gets the
        // plain emoji over a 5 x 5 grid (row = first person's tone, column = second), and the gender
        // forms stay behind the one cell, in the picker's order.
        for ((cell, forms) in listOf(
            "🤼" to listOf("🤼" to "🧑🏻‍🫯‍🧑🏼", "🤼‍♀️" to "👩🏻‍🫯‍👩🏼", "🤼‍♂️" to "👨🏻‍🫯‍👨🏼"),
            "👯" to listOf("👯" to "🧑🏻‍🐰‍🧑🏼", "👯‍♂️" to "👨🏻‍🐰‍👨🏼", "👯‍♀️" to "👩🏻‍🐰‍👩🏼"),
        )) {
            val c = catalog.cellOf(cell)!!
            assertEquals(cell, c.emoji)
            assertEquals(cell, 78, c.variants.size)
            forms.forEachIndexed { i, (form, mixed) ->
                assertEquals(form, c.variants[26 * i])
                assertEquals(form, mixed, c.variants[26 * i + 2])
                assertEquals(c, catalog.cellOf(form))
                assertEquals(c, catalog.cellOf(mixed))
            }
            // The popup: the three forms on top, over the 5 x 5 grid of the form picked there.
            assertEquals(3, VariantLayout.formCount(c.variants))
            forms.forEachIndexed { i, (form, mixed) ->
                val rows = VariantLayout.rows(c.variants, i)
                assertEquals(listOf(3, 5, 5, 5, 5, 5), rows.map { it.size })
                assertEquals(forms.map { it.first }, rows[0])
                assertEquals(form, mixed, rows[1][1])
                assertEquals(c.variants.subList(26 * i + 1, 26 * i + 26), rows.drop(1).flatten())
            }
            val shape = VariantLayout.shape(c.variants)
            assertEquals(6, shape.rows)
            assertEquals(5, shape.cols)
        }
        val wrestling = catalog.cellOf("🤼")!!.variants
        assertEquals("🤼🏻", wrestling[1])
        assertEquals("🤼🏿", wrestling[25])
        assertEquals("🧑🏿‍🫯‍🧑🏾", wrestling[24])
        // A tone pick in the grid's default tone gives both people that tone, in the form asked for.
        assertEquals("🤼🏽", SkinTone.variantFor(catalog.cellOf("🤼")!!, 3))
        assertEquals("🤼🏽‍♀️", SkinTone.variantFor(catalog.cellOf("🤼")!!, 3, "🤼‍♀️"))
    }

    @Test fun peopleRowsAroundTheWrestlersMatchGboard() {
        // Gboard's People rows 3 to 6 (9 columns) on a phone without the Emoji 17 newcomers
        // (ballet dancer, hairy creature): the wrestlers and the bunny-ear dancers are one cell each.
        val newer = setOf("🧑‍🩰", "🫈")
        val people = catalog.filter { it !in newer }.categories.first { it.group == EmojiCatalog.Group.PEOPLE }
        val all = people.cells.map { it.emoji }
        val rows = all.chunked(9).map { it.joinToString("") }
        assertEquals("🧎🧑‍🦼🧑‍🦽🧑‍🦯🚶🏃⛹️🤾🚴", rows[2])
        assertEquals("🚵🧗🏋️🤼🤹🏌️🏇🤺⛷️", rows[3])
        assertEquals("🏂🪂🏄🚣🏊🤽🧜🧚🧞", rows[4])
        assertEquals("🧝🧙🧛🧟🧌🦸🦹🥷🧑‍🎄", rows[5])
        for (e in listOf("🤼‍♂️", "🤼‍♀️", "👯‍♂️", "👯‍♀️")) assertFalse(e, e in all)
        assertEquals(all.indexOf("🕺") + 1, all.indexOf("👯"))
    }

    @Test fun onlyMultiFormTwoPersonCellsSwitchForms() {
        assertEquals(0, VariantLayout.formCount(catalog.cellOf("🙋")!!.variants))
        assertEquals(0, VariantLayout.formCount(catalog.cellOf("🤝")!!.variants))
        assertEquals(0, VariantLayout.formCount(catalog.cellOf("👍")!!.variants))
        assertEquals(0, VariantLayout.formCount(listOf("🤼", "🤼‍♀️", "🤼‍♂️")))
        val raising = VariantLayout.shape(catalog.cellOf("🙋")!!.variants)
        assertEquals(3, raising.rows)
        assertEquals(6, raising.cols)
    }

    @Test fun variantRowsFollowEachFormAndSurviveTheFontFilter() {
        // Only the toneless forms drawable: they share one row instead of a row each.
        assertEquals(listOf(3), VariantLayout.rows(listOf("🤼", "🤼‍♀️", "🤼‍♂️")).map { it.size })
        // A form missing a tone keeps its own row.
        val raising = catalog.cellOf("🙋")!!.variants.filter { it != "🙋🏿" }
        assertEquals(listOf(5, 6, 6), VariantLayout.rows(raising).map { it.size })
        val wrestling = catalog.filter { SkinTone.tonesOf(it).isEmpty() }.cellOf("🤼")!!
        assertEquals(listOf("🤼", "🤼‍♀️", "🤼‍♂️"), wrestling.variants)
    }

    @Test fun keycapNumberSignIsNotMistakenForAComment() {
        assertEquals("#️⃣", catalog.cellOf("#️⃣")?.emoji)
        val parsed = EmojiCatalog.parse("# header\n@symbols\n#️⃣\n*️⃣\n")
        assertEquals(listOf("#️⃣", "*️⃣"), parsed.categories.single().cells.map { it.emoji })
    }

    @Test fun skinToneLookup() {
        val thumbs = catalog.cellOf("👍")!!
        assertEquals("👍🏽", SkinTone.variantFor(thumbs, 3))
        assertEquals("👍", SkinTone.variantFor(thumbs, SkinTone.NONE))
        val raising = catalog.cellOf("🙋")!!
        assertEquals("🙋🏿", SkinTone.variantFor(raising, 5))
        assertEquals("🙋🏿‍♀️", SkinTone.variantFor(raising, 5, "🙋‍♀️"))
        // Two people: both in the same tone.
        assertEquals("🤝🏻", SkinTone.variantFor(catalog.cellOf("🤝")!!, 1))
        assertEquals("🧑🏾‍🤝‍🧑🏾", SkinTone.variantFor(catalog.cellOf("🧑‍🤝‍🧑")!!, 4))
        assertNull(SkinTone.variantFor(catalog.cellOf("😀")!!, 2))
        assertEquals(listOf(1, 2), SkinTone.tonesOf("🧑🏻‍🤝‍🧑🏼"))
        assertEquals("🧑‍🤝‍🧑", SkinTone.strip("🧑🏻‍🤝‍🧑🏼"))
    }

    @Test fun stickyChoiceBeatsDefaultToneAndRoundTrips() {
        val thumbs = catalog.cellOf("👍")!!
        val wave = catalog.cellOf("👋")!!
        val choices = EmojiVariantChoices()
        assertEquals("👍", choices.display(thumbs, SkinTone.NONE))
        assertEquals("👍🏾", choices.display(thumbs, 4))
        choices.choose(thumbs, "👍🏻")
        assertEquals("👍🏻", choices.display(thumbs, 4))
        assertEquals("👋🏾", choices.display(wave, 4))
        // Explicitly picking the yellow default sticks too.
        choices.choose(wave, "👋")
        assertEquals("👋", choices.display(wave, 4))
        // Picking something that is not a variant is ignored.
        choices.choose(thumbs, "😀")
        assertEquals("👍🏻", choices.display(thumbs, 0))

        val back = EmojiVariantChoices.decode(choices.encode())
        assertEquals("👍🏻", back.display(thumbs, 4))
        assertEquals("👋", back.display(wave, 4))

        // Search results follow the sticky tone for other forms of the same person.
        val raising = catalog.cellOf("🙋")!!
        back.choose(raising, "🙋🏽")
        assertEquals("🙋🏽‍♀️", back.displayForm(raising, "🙋‍♀️", SkinTone.NONE))
    }

    @Test fun choicesForFormerGenderCellsMoveToTheMergedCell() {
        val wrestlers = catalog.cellOf("🤼")!!
        val dancers = catalog.cellOf("👯")!!
        val thumbs = catalog.cellOf("👍")!!
        // Saved when 🤼‍♂️, 👯‍♀️ and 👯‍♂️ were cells of their own; 👯 had its own choice too.
        val choices = EmojiVariantChoices.decode(
            "🤼‍♂️\t🤼🏽‍♂️\n👯‍♀️\t👯🏻‍♀️\n👯\t👯🏿\n👍\t👍🏻\n🫠🫠\t🫠🫠",
        )
        assertTrue(choices.migrate(catalog))
        assertEquals("🤼🏽‍♂️", choices.display(wrestlers, SkinTone.NONE))
        assertEquals("👯🏿", choices.display(dancers, SkinTone.NONE))
        assertEquals("👍🏻", choices.display(thumbs, SkinTone.NONE))
        val saved = choices.encode().lines().map { it.substringBefore('\t') }.toSet()
        assertEquals(setOf("🤼", "👯", "👍", "🫠🫠"), saved)
        // Nothing left to move.
        assertFalse(choices.migrate(catalog))
    }

    @Test fun plainTapsDoNotPinAndTheDefaultToneStillApplies() {
        val thumbs = catalog.cellOf("👍")!!
        val wave = catalog.cellOf("👋")!!
        val choices = EmojiVariantChoices()
        // Tapping what the grid shows (yellow, no default tone yet) does not become a choice...
        assertFalse(choices.recordCommit(thumbs, choices.display(thumbs, SkinTone.NONE), fromPopup = false))
        assertFalse(choices.recordCommit(wave, "👋", fromPopup = false))
        // ...so a default tone set afterwards still reaches those emoji.
        assertEquals("👍🏽", choices.display(thumbs, 3))
        assertEquals("👋🏽", choices.display(wave, 3))
        assertEquals("", EmojiVariantChoices.decode(choices.encode()).encode())
        // A pick from the popup sticks over the default tone, yellow included.
        assertTrue(choices.recordCommit(wave, "👋", fromPopup = true))
        assertEquals("👋", choices.display(wave, 3))
        assertTrue(choices.recordCommit(thumbs, "👍🏿", fromPopup = true))
        assertEquals("👍🏿", choices.display(thumbs, 1))
        // A popup pick that is not one of the cell's variants is ignored.
        assertFalse(choices.recordCommit(thumbs, "😀", fromPopup = true))
    }

    @Test fun filterDropsUndrawableEmoji() {
        val filtered = catalog.filter { it != "🫩" && it != "👍🏿" }
        assertNull(filtered.cellOf("🫩"))
        assertEquals(5, filtered.cellOf("👍")!!.variants.size)
        assertEquals(catalog.size - 1, filtered.size)
    }

    @Test fun usageIsMostRecentFirstAndRoundTrips() {
        val u = EmojiUsage()
        assertTrue(u.recent(27).isEmpty()) // no made-up starters
        repeat(5) { u.record("🐸") }
        u.record("🔥")
        u.record("❤️")
        u.record("🔥")
        assertEquals(listOf("🔥", "❤️", "🐸"), u.recent(27))
        assertEquals(5, u.count("🐸"))
        u.record("👍🏽")
        u.record("👍")
        assertEquals(2, u.countsByBase()["👍"])

        val back = EmojiUsage.decode(u.encode())
        assertEquals(u.recent(27), back.recent(27))
        assertEquals(listOf("👍", "👍🏽"), back.recent(2))

        // Old app versions stored a plain newest-first list.
        assertEquals(listOf("😀", "🐸"), EmojiUsage.decode(null, listOf("😀", "🐸")).recent(5))
    }

    @Test fun usageForgetsTheOldestBeyondItsLimit() {
        val u = EmojiUsage(keep = 3)
        listOf("a", "b", "c", "d").forEach(u::record)
        assertEquals(listOf("d", "c", "b"), u.recent(10))
    }

    @Test fun emoticonsAreUniqueAndShort() {
        val all = EmoticonData.sections.flatMap { it.items }
        assertEquals(all.size, all.toSet().size)
        assertTrue(all.all { it.isNotBlank() && it.length <= 20 })
    }
}
