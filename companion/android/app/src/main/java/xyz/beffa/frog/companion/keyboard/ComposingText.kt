package xyz.beffa.frog.companion.keyboard

import android.text.SpannableString

/**
 * The word being composed as setComposingText gets it: its plain text as a Spannable with no spans, so the
 * app draws no underline under it, as on Gboard 15. Given text that is not Spannable (a String, the
 * keyboard's StringBuilder) the editor's BaseInputConnection adds its default composing underline; a
 * Spannable keeps only the spans it carries, here none. A Spanned crosses to another process as a
 * SpannableString (TextUtils.writeToParcel), and in the keyboard's own process (the debug playground)
 * the editor gets this very object. It is a copy, too, so the next key's change to the StringBuilder never
 * reaches text an editor still holds.
 */
fun composingText(word: CharSequence): SpannableString = SpannableString(word.toString())
