package xyz.beffa.frog.companion.keyboard

import android.util.Log
import xyz.beffa.frog.companion.keyboard.glide.GlideStrokeLog

/**
 * Debug builds: finished glides go to logcat as [GlideStrokeLog] lines, for replaying a device's
 * decode on the JVM, once the tag is enabled (`adb shell setprop log.tag.FrogGlideStroke DEBUG`).
 * Release builds have a no-op twin (src/release): the lines hold what the person glided.
 */
object GlideStrokeTap {
    fun enabled(): Boolean = Log.isLoggable(GlideStrokeLog.TAG, Log.DEBUG)

    fun log(line: String) {
        for (piece in GlideStrokeLog.chunks(line)) Log.d(GlideStrokeLog.TAG, piece)
    }
}
