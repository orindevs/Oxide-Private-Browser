// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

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
 * BurnForegroundService: a quiet, persistent notice while a Private or Onion tab is open.
 * It shows how many tabs are open and has a one-tap Burn action. It runs while a Private or Onion tab exists.
 * Importance is DEFAULT, so it shows in the status bar and shade, with no sound and no vibration.
 */
class BurnForegroundService : Service() {

    companion object {
        // v2: a new channel id, because Android does not let an app raise an existing channel's importance.
        const val CHANNEL_ID = "oxide_private_tabs_v2"
        const val OLD_CHANNEL_ID = "oxide_burn_session"
        const val NOTIF_ID = 1001
        const val ACTION_BURN = "org.oxide.browser.action.BURN"
        const val ACTION_STOP = "org.oxide.browser.action.STOP"
        const val EXTRA_MODE = "mode" // "private" | "onion"
        const val EXTRA_COUNT = "count" // open private or onion tabs

        /** Last shown mode/count, so a Burn/Stop start does not reset the notice to "1 private tab". */
        @Volatile var lastMode: String = "private"
        @Volatile var lastCount: Int = 1

        /**
         * Starting a foreground service from the background throws on Android 12+
         * (ForegroundServiceStartNotAllowedException). That must never crash the app — the burn
         * notice is best-effort and the tabs themselves are unaffected. Returns false when the
         * start was refused, so the caller can surface it instead of reporting success.
         */
        fun start(context: Context, mode: String = "private", count: Int = 1): Boolean {
            lastMode = mode
            lastCount = count
            val intent = Intent(context, BurnForegroundService::class.java)
                .putExtra(EXTRA_MODE, mode)
                .putExtra(EXTRA_COUNT, count)
            return runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            }.onFailure {
                DebugLog.add("burn", "burn notice start refused: ${it.javaClass.simpleName}", persist = false)
            }.isSuccess
        }

        fun stop(context: Context) {
            runCatching { context.stopService(Intent(context, BurnForegroundService::class.java)) }
        }
    }

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Every start path goes foreground first. A service started with
        // startForegroundService (including the Burn action's getForegroundService PendingIntent,
        // which may be delivered to a fresh process where the service is not yet foreground) must
        // call startForeground promptly or Android kills it with
        // ForegroundServiceDidNotStartInTimeException. Burn/Stop therefore show the notice first
        // and remove it when they finish, instead of returning without ever going foreground.
        val mode = intent?.getStringExtra(EXTRA_MODE) ?: lastMode
        val count = intent?.getIntExtra(EXTRA_COUNT, lastCount) ?: lastCount
        if (intent?.action == null) {
            lastMode = mode
            lastCount = count
        }
        if (!goForeground(mode, count)) {
            stopSelf()
            return START_NOT_STICKY
        }
        // The system restarts a START_STICKY service with a null intent. Nothing is shown or
        // burned for that, so the service stops itself (after going foreground above, in case this
        // start owed Android a startForeground call).
        if (intent == null) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        when (intent.action) {
            ACTION_BURN -> {
                // Session only (decided): closes the PRIVATE and TOR tabs, wipes their contexts, stops the real Tor
                // manager (TorProxyManager.live), and only then stops the service. Standard web data is not cleared.
                // The app is told through BurnManager.onFinished.
                BurnManager.burnSession(applicationContext, TorProxyManager.live) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
                return START_NOT_STICKY
            }
            ACTION_STOP -> {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
        }
        return START_STICKY
    }

    /**
     * Shows the notice as the foreground notification. The manifest declares
     * foregroundServiceType="specialUse"; on Android 14+ the type is also passed here, as that
     * release requires the runtime type to match a declared one. Returns false (and logs) instead
     * of crashing when Android refuses.
     */
    private fun goForeground(mode: String, count: Int): Boolean = runCatching {
        val notification = buildNotification(mode, count)
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }.onFailure {
        DebugLog.add("burn", "burn notice foreground refused: ${it.javaClass.simpleName}", persist = false)
    }.isSuccess

    override fun onBind(intent: Intent?): IBinder? = null

    private fun buildNotification(mode: String, count: Int): Notification {
        val onion = mode == "onion"
        val title = if (onion) "Onion tabs open" else "Private tabs open"
        val n = maxOf(count, 1)
        val noun = if (onion) (if (n == 1) "onion tab" else "onion tabs") else (if (n == 1) "private tab" else "private tabs")
        val text = "$n $noun open. Tap to return. Burn Now clears them."

        val burnIntent = Intent(this, BurnForegroundService::class.java).setAction(ACTION_BURN)
        val burnFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val burnPending = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            PendingIntent.getForegroundService(this, 1, burnIntent, burnFlags)
        } else {
            PendingIntent.getService(this, 1, burnIntent, burnFlags)
        }
        // Explicit task flags: a bare intent from a service PendingIntent
        // can fail to bring the (singleTask, empty-affinity) MainActivity
        // task forward — or recreate it unreliably — when the task was
        // swiped away while this notice kept the process alive, which is
        // part of the Burn Now -> stuck splash report. NEW_TASK creates
        // the task if gone; CLEAR_TOP|SINGLE_TOP reuses the live instance.
        val openPending = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            ),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_oxide)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(openPending)
            .setOngoing(true)
            // Lock screen: generic public version only; title/count/Burn
            // action stay behind the device lock.
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(
                NotificationCompat.Builder(this, CHANNEL_ID)
                    .setSmallIcon(R.drawable.ic_stat_oxide)
                    .setContentTitle("Oxide is running")
                    .build()
            )
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .addAction(0, "Burn Now", burnPending)
            .build()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            // The old quiet channel is removed so there is one notice channel, not two.
            mgr.deleteNotificationChannel(OLD_CHANNEL_ID)
            val channel = NotificationChannel(CHANNEL_ID, "Private tabs open", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Shows while a private or onion tab is open, with a Burn Now button"
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                setShowBadge(false)
                setSound(null, null)
                enableVibration(false)
            }
            mgr.createNotificationChannel(channel)
        }
    }
}
