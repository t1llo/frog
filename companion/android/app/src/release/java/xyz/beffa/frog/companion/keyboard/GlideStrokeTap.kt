package xyz.beffa.frog.companion.keyboard

/** Release builds never log glides (the debug build's [GlideStrokeTap] in src/debug does, on demand). */
@Suppress("UNUSED_PARAMETER", "FunctionOnlyReturningConstant")
object GlideStrokeTap {
    fun enabled(): Boolean = false

    fun log(line: String) = Unit
}
