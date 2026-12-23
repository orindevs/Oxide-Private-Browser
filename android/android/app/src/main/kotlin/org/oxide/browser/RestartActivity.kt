package org.oxide.browser

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper

/**
 * Cold-restart trampoline -- user-tapped recovery only.
 *
 * History: earlier builds also launched this trampoline automatically from
 * MainActivity.onCreate whenever the activity was recreated in a live
 * process, then finish()+killProcess() in the same breath, and this
 * activity delayed its relaunch 400 ms from onResume (cancelled onPause,
 * 4 s background deadline), called killBackgroundProcesses, and forwarded
 * the original intent's extras bundle. The owner's Vivo/Android 17 still
 * stuck on splash/black in earlier builds. Every one of those deviations from
 * the proven ProcessPhoenix pattern is an OEM-fragile step: a pending
 * launch dropped with the dying task, a background-activity-launch drop
 * that throws nothing (so the old code marked itself relaunched and
 * finished onto a dead splash), CLEAR_TASK task churn, or an extras
 * bundle that fails to unparcel in this process.
 *
 * v41 removes the automatic path entirely (MainActivity now creates
 * normally with a fresh FlutterEngine on every launch). The single
 * remaining caller is the startup recovery screen's Restart button:
 * user-tapped from a resumed foreground activity. This trampoline then
 * does exactly what ProcessPhoenix does and nothing else: relaunch
 * MainActivity immediately in onCreate, from the foreground, with
 * NEW_TASK|CLEAR_TASK, then finish. No delay, no pause cancellation, no
 * deadline, no killBackgroundProcesses, no forwarded extras. It runs in
 * its own `:restart` process so it survives the main process being
 * killed by the recovery button after it is started.
 */
class RestartActivity : Activity() {

    private var relaunched = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Branded splash as real content, not just window background:
        // some OEM builds show plain black for a no-content activity
        // whose theme background is a layer-list.
        try {
            window.setBackgroundDrawableResource(R.drawable.launch_background)
            setContentView(android.widget.ImageView(this).apply {
                setImageResource(R.drawable.splash_logo)
                scaleType = android.widget.ImageView.ScaleType.CENTER_INSIDE
                setBackgroundResource(R.drawable.launch_background)
            })
        } catch (_: Throwable) {}
        relaunch()
    }

    private fun relaunch() {
        if (relaunched || isFinishing || isDestroyed) return
        relaunched = true
        try {
            startActivity(
                Intent(this, MainActivity::class.java).apply {
                    action = Intent.ACTION_MAIN
                    addCategory(Intent.CATEGORY_LAUNCHER)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                },
            )
        } catch (_: Throwable) {
            // Foreground startActivity refusing is exceptional; retry once
            // shortly, then finish rather than sit on the splash forever
            // holding a dead task. The retry is still issued while this
            // activity is in the foreground (nothing has covered it).
            Handler(Looper.getMainLooper()).postDelayed({
                try {
                    startActivity(
                        Intent(this, MainActivity::class.java).apply {
                            addFlags(
                                Intent.FLAG_ACTIVITY_NEW_TASK or
                                    Intent.FLAG_ACTIVITY_CLEAR_TASK,
                            )
                        },
                    )
                } catch (_: Throwable) {
                    // Nothing else can be done from here.
                }
                finish()
            }, RETRY_DELAY_MS)
            logRelaunch("trampoline relaunch refused; one foreground retry")
            return
        }
        logRelaunch("trampoline relaunch started")
        finish()
    }

    /** Async log only: file I/O must never delay the foreground relaunch. */
    private fun logRelaunch(message: String) {
        try {
            BootLogger.init(applicationContext)
            BootLogger.log("restart", message)
        } catch (_: Throwable) {
        }
    }

    companion object {
        private const val RETRY_DELAY_MS = 500L
    }
}
