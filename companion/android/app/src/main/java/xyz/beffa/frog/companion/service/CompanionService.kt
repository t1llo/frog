package xyz.beffa.frog.companion.service

import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.IBinder
import xyz.beffa.frog.companion.CompanionApp

/**
 * Legacy service shell kept only so upgrades from earlier builds stop cleanly without leaving an
 * ongoing "Connected / Not connected" notification in the notification shade. The Mac link now runs
 * silently in-process (kept alive by Frog Keyboard when active, or whenever the app/tile is used).
 */
class CompanionService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Notifications(this).clearLegacyStatusNotification()
        val controller = CompanionApp.controller(this)
        when (intent?.action) {
            ACTION_PAUSE -> controller.setPaused(true)
            ACTION_RESUME, ACTION_RECONNECT -> controller.reconnectNow()
            else -> if (controller.store.pairedMac() != null) controller.start()
        }
        stopSelf()
        return START_NOT_STICKY
    }

    companion object {
        const val ACTION_PAUSE = "xyz.beffa.frog.companion.action.PAUSE"
        const val ACTION_RESUME = "xyz.beffa.frog.companion.action.RESUME"
        const val ACTION_RECONNECT = "xyz.beffa.frog.companion.action.RECONNECT"

        fun start(context: Context) {
            Notifications(context).clearLegacyStatusNotification()
            runCatching { context.stopService(Intent(context, CompanionService::class.java)) }
            val controller = CompanionApp.controller(context)
            if (controller.store.pairedMac() != null) controller.start()
        }

        fun stop(context: Context) {
            Notifications(context).clearLegacyStatusNotification()
            runCatching { context.stopService(Intent(context, CompanionService::class.java)) }
        }
    }
}

/** Wakes the quiet Mac link after boot or an app update when a Mac is paired. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> CompanionService.start(context)
        }
    }
}
