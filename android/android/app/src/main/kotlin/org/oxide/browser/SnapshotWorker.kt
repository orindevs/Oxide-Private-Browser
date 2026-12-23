package org.oxide.browser

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionHandler
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * One background worker for thumbnail encoding. It replaces a new Thread for every capture.
 *
 * The queue is bounded. A capture that cannot be queued is rejected at once, its bitmap is recycled and its caller
 * gets a null result. So a burst of captures cannot pile up bitmaps in memory, and no caller waits forever.
 */
internal object SnapshotWorker {
    private const val QUEUE_LIMIT = 4

    private class Job(val task: Runnable, val onRejected: () -> Unit) : Runnable {
        override fun run() = task.run()
    }

    private val executor = ThreadPoolExecutor(
        1,
        1,
        30L,
        TimeUnit.SECONDS,
        ArrayBlockingQueue<Runnable>(QUEUE_LIMIT),
        { r -> Thread(r, "oxide-snapshot").apply { isDaemon = true } },
        // A throwing onRejected must not propagate into the caller's callback.
        RejectedExecutionHandler { r, _ -> runCatching { (r as? Job)?.onRejected?.invoke() } },
    ).apply {
        // Without this the single core thread never times out and lives for the process
        // lifetime; with it the 30s keep-alive actually retires the idle worker.
        allowCoreThreadTimeOut(true)
    }

    /** Runs [task] on the worker. If the queue is full, [onRejected] runs on the calling thread instead. */
    fun submit(task: Runnable, onRejected: () -> Unit) {
        executor.execute(Job(task, onRejected))
    }
}

/**
 * Half-size JPEG of a viewport (quality 80). Returns null when encoding fails.
 *
 * Ownership: the caller keeps ownership of [bmp] — this function never recycles it, so a
 * caller may reuse or recycle it after the call. Only the scaled copy made here is recycled.
 * Callers that have no further use for [bmp] should recycle it themselves once this returns.
 */
internal fun encodeThumbnail(bmp: android.graphics.Bitmap): ByteArray? {
    val small = try {
        // Half size: enough for the switcher and the swipe preview, and less memory.
        android.graphics.Bitmap.createScaledBitmap(bmp, maxOf(1, bmp.width / 2), maxOf(1, bmp.height / 2), true)
    } catch (_: Throwable) {
        null
    }
    return try {
        small?.let { s ->
            val out = java.io.ByteArrayOutputStream()
            // A failed compress must not hand back a truncated JPEG as if it were a thumbnail.
            if (s.compress(android.graphics.Bitmap.CompressFormat.JPEG, 80, out)) out.toByteArray() else null
        }
    } catch (_: Throwable) {
        null
    } finally {
        if (small != null && small !== bmp) small.recycle()
    }
}
