package io.infernode

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * InferNode keeps serving while the phone is locked.
 *
 * The emulator runs in the Activity's process. When the phone is locked
 * the Activity goes to the background, and Android takes a background
 * app's network away: its sockets are destroyed, and every connection
 * InferNode had -- what it served to other machines (its camera, its
 * position and clock, its cellular uplink) and what it had mounted --
 * ended at the far end 6.6 s after the lock (a Galaxy A55, Android 16).
 *
 * A foreground service keeps the process in the foreground state for as
 * long as the emulator runs, so it keeps its network and goes on
 * serving, as a background service would. It runs no emulator of its
 * own; the Activity starts it as the emulator starts and stops it as
 * the Activity goes. Android requires the notification while it runs.
 *
 * Its type is specialUse: none of Android's other types (dataSync's six
 * hours a day, connectedDevice's peripherals) says "a node of a
 * distributed system serving its devices to others"; the Play Console
 * asks for that in words, in the manifest's property below.
 */
class InfernodeService : Service() {

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        val n = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
            startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else
            startForeground(NOTIF_ID, n)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int =
        START_NOT_STICKY    // nothing to do without the Activity's emulator

    override fun onBind(intent: Intent?): IBinder? = null

    // Swiped away from the recent apps: the user has ended InferNode.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val chan = NotificationChannel(
                CHAN_ID, "InferNode running", NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "InferNode goes on serving other machines while the phone is locked"
                setShowBadge(false)
            }
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .createNotificationChannel(chan)
        }
    }

    private fun buildNotification(): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, InfernodeSDLActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return NotificationCompat.Builder(this, CHAN_ID)
            .setContentTitle("InferNode")
            .setContentText("Running; serving while the phone is locked")
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentIntent(open)
            .setOngoing(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    companion object {
        private const val CHAN_ID = "infernode.running"
        private const val NOTIF_ID = 0x9F00

        fun start(ctx: Context) {
            val i = Intent(ctx, InfernodeService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                ctx.startForegroundService(i)
            else
                ctx.startService(i)
        }

        fun stop(ctx: Context) {
            ctx.stopService(Intent(ctx, InfernodeService::class.java))
        }
    }
}
