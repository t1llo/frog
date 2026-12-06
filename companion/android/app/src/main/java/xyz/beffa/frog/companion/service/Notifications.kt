package xyz.beffa.frog.companion.service

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.core.app.NotificationCompat
import xyz.beffa.frog.companion.R

class Notifications(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    fun createChannels() {
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_FILES, "Received files", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Files your Mac sent, saved to Downloads."
            },
        )
    }

    /** Removes the old persistent connection status notification & channel from earlier versions. */
    fun clearLegacyStatusNotification() {
        runCatching {
            manager.cancel(ID_STATUS)
            manager.deleteNotificationChannel(CHANNEL_STATUS)
        }
    }

    fun fileReceived(uri: Uri, name: String, mime: String) {
        if (!canPost()) return
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime.ifBlank { "*/*" })
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        val pi = PendingIntent.getActivity(
            context, uri.hashCode(), Intent.createChooser(view, name).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val n = NotificationCompat.Builder(context, CHANNEL_FILES)
            .setSmallIcon(R.drawable.ic_stat_frog)
            .setContentTitle(name)
            .setContentText("Saved to Downloads")
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build()
        manager.notify(uri.hashCode(), n)
    }

    private fun canPost(): Boolean =
        android.os.Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    companion object {
        const val CHANNEL_STATUS = "frog_companion_status"
        const val CHANNEL_FILES = "frog_companion_files"
        const val ID_STATUS = 1
    }
}
