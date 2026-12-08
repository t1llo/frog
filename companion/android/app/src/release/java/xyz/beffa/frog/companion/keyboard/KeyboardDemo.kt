package xyz.beffa.frog.companion.keyboard

import android.content.Context
import xyz.beffa.frog.companion.service.CompanionStatus

/** Release builds have no pretend Mac: the debug build's demo ([KeyboardDemo] in src/debug) is off. */
@Suppress("UNUSED_PARAMETER", "FunctionOnlyReturningConstant")
object KeyboardDemo {
    fun status(context: Context): CompanionStatus? = null

    fun takeMacClip(context: Context): String? = null
}
