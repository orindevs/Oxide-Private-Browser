package org.oxide.browser

import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/**
 * A main-thread heartbeat. It posts a tick every [PERIOD_MS]. A tick that arrives more than
 * [STALL_MS] after the previous one means the main thread was busy, and the gap is logged as `stall <ms>`, with the
 * last three navigation stages (tab id and stage name only) and the number of pending extension waits.
 *
 * Runs only while the app is in the foreground (started in onResume, stopped in onPause), so a backgrounded app does not
 * log stalls. Never logs an address, a title or page text.
 */
object MainHeartbeat {
    const val PERIOD_MS = 500L
    const val STALL_MS = 1500L

    private val main = Handler(Looper.getMainLooper())
    private var lastTick = 0L
    private var running = false

    /** The last three navigation stages, as "tab=<id> <stage>". Stage names carry no address. */
    private val recentStages = ArrayDeque<String>()

    private val tick = object : Runnable {
        override fun run() {
            if (!running) return
            val now = SystemClock.uptimeMillis()
            val gap = now - lastTick
            if (lastTick != 0L && gap > STALL_MS) {
                val stages = synchronized(recentStages) { recentStages.joinToString(" | ") }
                DebugLog.add(
                    "stall",
                    "stall $gap ms last=[$stages] pendingExt=${TorRouteExtension.pendingCount()}",
                    persist = false,
                )
            }
            lastTick = now
            main.postDelayed(this, PERIOD_MS)
        }
    }

    /** Called for every navigation stage. Keeps the last three. */
    fun noteStage(tabId: String, stage: String) {
        val key = stage.substringBefore(' ')
        synchronized(recentStages) {
            recentStages.addLast("tab=$tabId $key")
            while (recentStages.size > 3) recentStages.removeFirst()
        }
    }

    fun start() {
        if (running) return
        running = true
        lastTick = SystemClock.uptimeMillis()
        main.postDelayed(tick, PERIOD_MS)
    }

    fun stop() {
        running = false
        main.removeCallbacks(tick)
    }
}
