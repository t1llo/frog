package xyz.beffa.frog.companion.keyboard

import android.text.Spannable
import android.text.Spanned
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Gboard 15 shows no underline under the word being typed. BaseInputConnection adds its default composing
 * underline only to text that is not Spannable, so the keyboard hands setComposingText a Spannable copy
 * of the word with no spans ([composingText]). The JVM's android.jar has no working SpannableString, so
 * these check the helper's type and that every composing edit goes through it.
 */
class ComposingTextTest {
    @Test fun theHelperGivesSpannableText() {
        val built = Class.forName("xyz.beffa.frog.companion.keyboard.ComposingTextKt")
            .getMethod("composingText", CharSequence::class.java).returnType
        assertTrue("$built is Spannable: the editor adds no underline of its own", Spannable::class.java.isAssignableFrom(built))
        assertTrue("$built is Spanned: it crosses to the app as a SpannableString", Spanned::class.java.isAssignableFrom(built))
    }

    /** No setComposingText in the keyboard hands over the StringBuilder (or any other text) as it is. */
    @Test fun everyComposingEditGoesThroughTheHelper() {
        val calls = File("src/main/java/xyz/beffa/frog/companion/keyboard").walk()
            .filter { it.isFile && it.extension == "kt" }
            .flatMap { file -> CALL.findAll(file.readText()).map { "${file.name}: ${it.value}" } }
            .toList()
        assertTrue("the keyboard composes words", calls.isNotEmpty())
        assertEquals(emptyList<String>(), calls.filterNot { it.contains(".setComposingText(composingText(") })
    }

    private companion object {
        val CALL = Regex("""\.setComposingText\([^\n]*""")
    }
}
