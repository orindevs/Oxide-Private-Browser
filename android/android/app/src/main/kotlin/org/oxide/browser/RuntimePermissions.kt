package org.oxide.browser

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.lang.ref.WeakReference

/**
 * Asks Android for runtime permissions (camera, microphone, location) when a site's page request
 * is allowed. Results come back through MainActivity.onRequestPermissionsResult.
 * Call from the main thread only.
 *
 * Requests are serialized: Android shows one system dialog at a time, and a second request while
 * one is open can cancel the first. Every callback runs exactly once — on the system result, on a
 * timeout, or when the activity finishes (cancelAll from MainActivity.onDestroy) — so a Gecko
 * permission callback is never left unanswered.
 */
object RuntimePermissions {
    private const val TIMEOUT_MS = 300_000L
    private const val QUEUED_EXPIRY_MS = 60_000L
    private const val MAX_QUEUED = 4

    private val main = Handler(Looper.getMainLooper())
    private var nextCode = 7100

    private class Request(
        val activity: WeakReference<Activity>,
        val permissions: Array<String>,
        firstDone: (Boolean) -> Unit,
    ) {
        val callbacks = mutableListOf(firstDone)
        var code: Int = -1
        var timeout: Runnable? = null
        var expiry: Runnable? = null
        fun done(granted: Boolean) {
            val copy = callbacks.toList(); callbacks.clear()
            copy.forEach { it(granted) }
        }
    }

    private var active: Request? = null
    private val queue = ArrayDeque<Request>()

    /** [done] receives true when every permission is granted (now or by the user). */
    fun ensure(activity: Activity?, permissions: Array<String>, done: (Boolean) -> Unit) {
        if (permissions.isEmpty()) {
            done(true)
            return
        }
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            done(false)
            return
        }
        val missing = permissions.filter {
            ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            done(true)
            return
        }
        // Coalesce identical permission sets (active or queued) into one
        // system dialog; cap distinct queued sets; expire queued requests
        // so stale page requests cannot prompt long after the fact.
        val key = missing.sorted()
        val existing = (listOfNotNull(active) + queue)
            .firstOrNull { it.permissions.sorted() == key }
        if (existing != null) {
            existing.callbacks.add(done)
            return
        }
        if (queue.size >= MAX_QUEUED) {
            done(false)
            return
        }
        val request = Request(WeakReference(activity), missing.toTypedArray(), done)
        val expiry = Runnable {
            if (queue.remove(request)) request.done(false)
        }
        request.expiry = expiry
        main.postDelayed(expiry, QUEUED_EXPIRY_MS)
        queue.addLast(request)
        startNext()
    }

    private fun startNext() {
        if (active != null) return
        val request = queue.removeFirstOrNull() ?: return
        request.expiry?.let { main.removeCallbacks(it) }
        request.expiry = null
        val activity = request.activity.get()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            request.done(false)
            startNext()
            return
        }
        // The grant may have arrived while this request waited in the queue.
        val missing = request.permissions.filter {
            ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            request.done(true)
            startNext()
            return
        }
        request.code = nextCode++
        active = request
        val timeout = Runnable { finish(request, false) }
        request.timeout = timeout
        main.postDelayed(timeout, TIMEOUT_MS)
        try {
            ActivityCompat.requestPermissions(activity, missing.toTypedArray(), request.code)
        } catch (_: Throwable) {
            finish(request, false)
        }
    }

    /** Completes [request] exactly once and starts the next queued request. Main thread only. */
    private fun finish(request: Request, granted: Boolean) {
        if (active !== request) return
        active = null
        request.timeout?.let { main.removeCallbacks(it) }
        request.timeout = null
        request.done(granted)
        startNext()
    }

    /** Returns true when the result belonged to a page request. */
    fun onResult(requestCode: Int, grantResults: IntArray): Boolean {
        val request = active ?: return false
        if (request.code != requestCode) return false
        finish(request, grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED })
        return true
    }

    /** The activity is finishing: every pending and queued request is denied, so Gecko is answered. */
    fun cancelAll() {
        val pending = ArrayList<Request>()
        active?.let { pending.add(it) }
        active = null
        pending.addAll(queue)
        queue.clear()
        for (request in pending) {
            request.timeout?.let { main.removeCallbacks(it) }
            request.timeout = null
            request.expiry?.let { main.removeCallbacks(it) }
            request.expiry = null
            request.done(false)
        }
    }
}
