package org.oxide.browser

import android.app.Activity
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean

/**
 * A weak reference to the foreground Activity. Dialogs, the file picker and print need an
 * Activity, not the application Context. It is set by MainActivity and never keeps the Activity alive.
 */
object ActivityHolder {
    @Volatile
    private var ref: WeakReference<Activity>? = null

    fun set(activity: Activity) {
        ref = WeakReference(activity)
    }

    fun clear(activity: Activity) {
        if (ref?.get() === activity) ref = null
    }

    /** The Activity when it can still show UI, else null. */
    fun current(): Activity? = ref?.get()?.takeUnless { it.isFinishing || it.isDestroyed }
}

/**
 * Counts the external screens the app opened itself (file picker, share, Custom Tab, print).
 * While one is open, burn-on-exit does not wipe. The flag is cleared when MainActivity resumes, because the user
 * is back in the app by then.
 */
object ExternalLaunch {
    @Volatile
    private var depth = 0

    val active: Boolean get() = depth > 0

    @Synchronized
    fun begin() {
        depth++
    }

    /** Decrements depth when an external launch failed before opening another screen. */
    @Synchronized
    fun cancelOne() {
        if (depth > 0) depth--
    }

    /** Clears every open external launch. Called from MainActivity.onResume. */
    @Synchronized
    fun endAll() {
        depth = 0
    }
}

/**
 * Runs several asynchronous clears and reports once, when every one has finished, with the
 * list of error tags (empty means every clear succeeded). Each task receives its own `report`, and the collector
 * reports only after all tasks have called it. A task that throws counts as failed. Nothing is reported early.
 *
 * Usage: create, call [add] for each task, then call [start] once. The guard in [start] keeps a task that
 * finishes at once from reporting before the others are added.
 */
class WipeCollector(private val done: (List<String>) -> Unit) {
    private val errors = ArrayList<String>()
    private var pending = 1
    private var finished = false
    private var started = false

    fun add(task: ((List<String>) -> Unit) -> Unit) {
        synchronized(this) { pending++ }
        val once = AtomicBoolean(false)
        val report: (List<String>) -> Unit = { found ->
            if (once.compareAndSet(false, true)) {
                synchronized(this) { errors.addAll(found) }
                release()
            }
        }
        try {
            task(report)
        } catch (t: Throwable) {
            report(listOf("task:${t.javaClass.simpleName}"))
        }
    }

    /** Idempotent: a second call must not release the guard early and report before tasks finish. */
    fun start() {
        synchronized(this) {
            if (started) return
            started = true
        }
        release()
    }

    private fun release() {
        val fire = synchronized(this) {
            pending--
            if (pending == 0 && !finished) {
                finished = true
                true
            } else {
                false
            }
        }
        if (fire) {
            val snapshot = synchronized(this) { errors.toList() }
            done(snapshot)
        }
    }
}
