package io.infernode

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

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
        goForeground()
    }

    private fun goForeground() {
        val n = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
            startForeground(NOTIF_ID, n, types())
        else
            startForeground(NOTIF_ID, n)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // On first launch the service starts before the permission prompts
        // are answered: without location or the camera among its types, and
        // with its notification hidden if notifications were not yet
        // allowed. Once they are answered the Activity asks it to go
        // foreground again, with the types now granted and the notification
        // shown.
        if (intent?.action == ACTION_REFRESH) goForeground()
        return START_NOT_STICKY    // nothing to do without the Activity's emulator
    }

    override fun onBind(intent: Intent?): IBinder? = null

    // Swiped away from the recent apps: the user has ended InferNode.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    /*
     * Location and the camera are a background app's only with a
     * foreground service of their type: without them a locked phone's
     * #o gave no fixes (a board's position and clock, demo 4) and #Λ no
     * frames. Each is declared only if its permission is granted, as
     * Android refuses the service otherwise (SecurityException).
     */
    private fun types(): Int {
        var t = ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        if (granted(Manifest.permission.ACCESS_FINE_LOCATION) || granted(Manifest.permission.ACCESS_COARSE_LOCATION))
            t = t or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
        if (granted(Manifest.permission.CAMERA))
            t = t or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
        return t
    }

    private fun granted(p: String) =
        ContextCompat.checkSelfPermission(this, p) == PackageManager.PERMISSION_GRANTED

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
        private const val ACTION_REFRESH = "io.infernode.action.REFRESH_FOREGROUND"

        /** After the permission prompts: go foreground again with what was granted. */
        fun refresh(ctx: Context) {
            val i = Intent(ctx, InfernodeService::class.java).setAction(ACTION_REFRESH)
            try {
                ctx.startService(i)     // the service is already foreground
            } catch (t: Throwable) {
                android.util.Log.w("InfernodeService", "refresh: ${t.javaClass.simpleName} ${t.message}")
            }
        }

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
