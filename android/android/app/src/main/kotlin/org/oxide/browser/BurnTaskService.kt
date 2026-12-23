package org.oxide.browser

import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Burn on task removal. MainActivity starts this service in onResume while burn-on-exit is on,
 * so the service is running when the user swipes the app away. Android then calls [onTaskRemoved]. The service
 * starts the web-data wipe (which returns at once and reports through its callbacks) and stops itself when the wipe
 * reports back, or after [WIPE_LIMIT_MS] at the latest.
 *
 * It never wipes while an external screen (picker, share, Custom Tab, print) is open, the same rule as the delayed
 * wipe. The service is not foreground, so Android may stop it while the app is in the background. Then the
 * task-removal wipe does not run, and the delayed wipe in MainActivity still runs while the process is alive.
 */
class BurnTaskService : Service() {

    companion object {
        /** The longest the service waits for the wipe before it stops itself (matches BurnManager.WIPE_TIMEOUT_MS). */
        const val WIPE_LIMIT_MS = 15_000L

        fun start(context: Context) {
            // A start from the background is refused by Android. That is not an error here: the delayed wipe still runs.
            runCatching { context.startService(Intent(context, BurnTaskService::class.java)) }
        }

        fun stop(context: Context) {
            runCatching { context.stopService(Intent(context, BurnTaskService::class.java)) }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_NOT_STICKY

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (!BurnManager.burnOnExitEnabled(this) || ExternalLaunch.active) {
            stopSelf()
            return
        }
        val finished = AtomicBoolean(false)
        val finish = {
            if (finished.compareAndSet(false, true)) stopSelf()
        }
        // The service keeps the process alive until the wipe reports, so the clears can finish after the task is gone.
        android.os.Handler(mainLooper).postDelayed({ finish() }, WIPE_LIMIT_MS)
        BurnManager.wipeWebData(applicationContext) { _ -> finish() }
    }
}
