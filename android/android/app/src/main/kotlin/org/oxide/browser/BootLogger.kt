package org.oxide.browser

// BOOT_DEBUG (temporary): on-device boot logger for the second-launch black screen. The owner has no adb or
// USB debugging, so the log is written to filesDir/oxide_boot.txt and read in BootLogActivity. Remove or gate this file,
// its call sites (every line marked BOOT_DEBUG) and the manifest entries before release.
// Privacy guard (strict): this file logs ONLY lifecycle event names, elapsed milliseconds, booleans, and for crashes the
// exception class and the top stack frames. It never logs visited URLs, hostnames, tab titles or user data. Every message
// also passes [scrub], which removes URLs, emails, IP addresses and host-like tokens (with any path/query after them), so
// a stray value cannot leak an address. Crash reports log the exception CLASS and frames only, never the exception
// message (a message can hold user data).
// Thread safety: normal writes are queued to one background writer thread, so the caller's thread (often the
// main thread during boot) never waits on file I/O or fsync. Only crash writes are synchronous, after the queued lines
// have been flushed, so a crash line survives the kill that follows. The file is capped: when it passes
// [TRIM_AT_BYTES] it is cut to its last [KEEP_BYTES], and on start the same rule applies. Writes come from the main
// process, plus one async line from the:restart trampoline on a user-tapped recovery restart; BootLogActivity (its
// own process) only reads and clears. An advisory file lock on a side lock file
// serializes appends/trims against that cross-process read/clear, and the size is re-stat'ed on every append so a
// clear from the viewer process cannot leave a stale byte counter behind.
import android.content.Context
import android.os.Process
import android.os.SystemClock
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

object BootLogger {
    /**
     * The boot log is a debug build tool. In a release build it is off: nothing is written, the
     * file is not created, and the viewer shows nothing. Decided by BuildConfig.DEBUG, so no release build carries
     * the logging path in use.
     */
    val enabled: Boolean = BuildConfig.DEBUG

    private const val FILE_NAME = "oxide_boot.txt"
    private const val TMP_NAME = "oxide_boot.tmp"
    private const val LOCK_NAME = "oxide_boot.lock"
    /** Above this size the file is trimmed. */
    private const val TRIM_AT_BYTES = 120L * 1024
    /** The trim keeps this many trailing bytes (whole lines only). */
    private const val KEEP_BYTES = 60 * 1024
    /** Stack frames logged for one exception. */
    private const val TOP_FRAMES = 6
    private const val MESSAGE_MAX = 300
    /** Lines held in memory before the file exists. Dropped oldest first. */
    private const val PENDING_MAX = 50
    /** Queued writes waiting for the writer. Beyond this, new lines are dropped (debug tool, bounded). */
    private const val WRITE_QUEUE = 512
    /** Longest a crash/read/clear waits for queued writes to drain before proceeding anyway. */
    private const val FLUSH_WAIT_MS = 2_000L

    private val lock = Any()
    private var file: File? = null
    private val pending = ArrayList<String>()
    private var crashHandlerInstalled = false
    @Volatile private var writerThread: Thread? = null

    /** One background writer; the caller thread never does file I/O for a normal log line. */
    private val writer = ThreadPoolExecutor(
        1, 1, 30L, TimeUnit.SECONDS,
        ArrayBlockingQueue(WRITE_QUEUE),
        { r -> Thread(r, "oxide-bootlog").apply { isDaemon = true; writerThread = this } },
        ThreadPoolExecutor.AbortPolicy(),
    ).apply { allowCoreThreadTimeOut(true) }

    /** Call once from the first activity. Trims an oversized file and remembers it. Idempotent. */
    fun init(context: Context) {
        if (!enabled) return
        val queued: List<String>
        val f: File
        synchronized(lock) {
            if (file != null) return
            f = File(context.applicationContext.filesDir, FILE_NAME)
            file = f
            queued = pending.toList()
            pending.clear()
        }
        // Trim + pre-init lines run on the writer, ahead of any line logged after init.
        enqueue {
            withFileLock(f) {
                if (f.length() > TRIM_AT_BYTES) trimLocked(f)
                // Lines logged before the file existed are written now, in order.
                for (line in queued) appendLocked(f, line)
            }
        }
    }

    /** Logs one event. [tag] is a short name such as "main" or "gecko". [message] is scrubbed before it is written. */
    fun log(tag: String, message: String) {
        if (!enabled) return
        val line = format(tag, "t+${elapsedMs()}ms ${scrub(message, MESSAGE_MAX)}")
        val f = synchronized(lock) {
            val current = file
            if (current == null) {
                if (pending.size >= PENDING_MAX) pending.removeAt(0)
                pending.add(line)
            }
            current
        } ?: return
        enqueue { withFileLock(f) { appendLocked(f, line) } }
    }

    /**
     * Synchronous log for lines that must survive an immediate killProcess
     * (second-launch trampoline / watchdog): the queued writer in [log]
     * loses exactly those lines, which made the trampoline path invisible
     * in the boot log. Debug builds only, like [log].
     */
    fun logSync(tag: String, message: String) {
        if (!enabled) return
        val line = format(tag, "t+${elapsedMs()}ms ${scrub(message, MESSAGE_MAX)}")
        // before init() (e.g. a process whose first log is a sync
        // line) queue into pending like log() instead of silently
        // dropping exactly the line that was meant to survive a kill;
        // init() flushes pending lines ahead of later writes.
        val f = synchronized(lock) {
            val current = file
            if (current == null) {
                if (pending.size >= PENDING_MAX) pending.removeAt(0)
                pending.add(line)
            }
            current
        } ?: return
        try {
            flushQueue()
            withFileLock(f) { appendLocked(f, line) }
        } catch (_: Throwable) {
        }
    }

    /**
     * Logs an uncaught crash. Writes the exception class, the cause class, and the top frames. Synchronous: queued
     * lines are flushed first, then the crash lines are written and fsynced before this returns, so it is safe to
     * call from an uncaught-exception handler that then kills the process.
     */
    fun crash(threadName: String, error: Throwable) {
        if (!enabled) return
        val frames = error.stackTrace.take(TOP_FRAMES).joinToString(" | ") { frame(it) }
        val lines = mutableListOf(
            format("crash", "t+${elapsedMs()}ms uncaught ${error.javaClass.name} on thread ${scrub(threadName, 64)}"),
            format("crash", "t+${elapsedMs()}ms frames: ${scrub(frames, MESSAGE_MAX)}"),
        )
        error.cause?.let { lines += format("crash", "t+${elapsedMs()}ms cause ${it.javaClass.name}") }
        val f = synchronized(lock) { file }
        if (f == null) {
            // No file yet: keep the lines for init, like any other early line.
            synchronized(lock) {
                for (line in lines) {
                    if (pending.size >= PENDING_MAX) pending.removeAt(0)
                    pending.add(line)
                }
            }
            return
        }
        flushQueue()
        withFileLock(f) { for (line in lines) appendLocked(f, line) }
    }

    /**
     * Installs a default uncaught-exception handler that writes the crash, then forwards to the previous handler
     * (the platform's or Flutter's), so normal crash behaviour is unchanged. Install once, in the main process.
     * Not installed at all in a release build, where the log is off.
     */
    fun installCrashHandler() {
        if (!enabled) return
        // Once per process: onCreate runs again on recreation, and a second install would chain the handler twice.
        synchronized(lock) {
            if (crashHandlerInstalled) return
            crashHandlerInstalled = true
        }
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                crash(thread.name, error)
            } catch (_: Throwable) {
                // Logging must never hide the original crash.
            }
            previous?.uncaughtException(thread, error)
        }
    }

    /**
     * The whole file as text, or the last [maxBytes] of it. Empty when there is no file.
     * Gated on [enabled] — a leftover debug log file is not readable in a release build.
     */
    fun read(context: Context, maxBytes: Int = KEEP_BYTES): String {
        if (!enabled) return ""
        val cap = maxBytes.coerceIn(0, TRIM_AT_BYTES.toInt())
        if (cap == 0) return ""
        // In the writing process, let queued lines land first so the read is not stale.
        if (synchronized(lock) { file } != null) flushQueue()
        val f = fileFor(context)
        return withFileLock(f) {
            if (!f.exists()) return@withFileLock ""
            val raw = readTail(f, cap)
            val text = String(raw, Charsets.UTF_8)
            // A cut can start mid-line. Drop that partial line.
            if (f.length() > cap && text.contains('\n')) text.substringAfter('\n') else text
        }
    }

    /**
     * Empties the file. Used by the Clear button in BootLogActivity. Deliberately allowed even when
     * [enabled] is false: destroying a leftover debug log is the safe direction, unlike reading it.
     */
    fun clear(context: Context) {
        val f = fileFor(context)
        val initialized = synchronized(lock) { file } != null
        if (initialized && Thread.currentThread() !== writerThread) {
            // Queue the truncate behind earlier writes, then wait for it, so queued lines cannot
            // resurrect after the clear and the caller can immediately re-read an empty file.
            val done = CountDownLatch(1)
            val queued = enqueue {
                try {
                    withFileLock(f) { truncateLocked(f) }
                } finally {
                    done.countDown()
                }
            }
            if (queued) {
                runCatching { done.await(FLUSH_WAIT_MS, TimeUnit.MILLISECONDS) }
                return
            }
        }
        withFileLock(f) { truncateLocked(f) }
    }

    /**
     * Makes a message safe to write: removes URLs, scheme URIs, emails, IPs, bare
     * host+path/query, localhost/intranet addresses, absolute paths and query strings
     * collapses whitespace, caps length. Delegates to [DebugLog.redact] — the
     * single native copy of Dart's redactForLog categories — so the two logs cannot drift
     * apart again. Stack-frame file names and code namespaces stay readable.
     */
    fun scrub(text: String, max: Int = MESSAGE_MAX): String {
        val s = DebugLog.redact(text).replace(Regex("\\s+"), " ").trim()
        return if (s.length > max) s.substring(0, max) + "..." else s
    }

    // ---- Internals ----

    private fun fileFor(context: Context): File = File(context.applicationContext.filesDir, FILE_NAME)

    private fun elapsedMs(): Long = SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime()

    private fun format(tag: String, body: String): String {
        val safeTag = tag.filter { it.isLetterOrDigit() || it == '_' || it == '-' }.take(16).ifEmpty { "x" }
        return "[${System.currentTimeMillis()}] [$safeTag] $body\n"
    }

    /** Queues [task] on the writer. Returns false when the bounded queue is full (line dropped). */
    private fun enqueue(task: () -> Unit): Boolean = try {
        writer.execute { runCatching { task() } }
        true
    } catch (_: java.util.concurrent.RejectedExecutionException) {
        false
    }

    /** Waits (bounded) for every write queued so far to finish. No-op on the writer thread itself. */
    private fun flushQueue() {
        if (Thread.currentThread() === writerThread) return
        val done = CountDownLatch(1)
        if (enqueue { done.countDown() }) {
            runCatching { done.await(FLUSH_WAIT_MS, TimeUnit.MILLISECONDS) }
        }
    }

    /**
     * Advisory cross-process lock (main process writes; ":bootlog" viewer reads/clears) on a
     * side file that is never renamed or deleted, so trim-by-rename cannot break the lock. If the lock
     * cannot be taken, [block] still runs unlocked rather than losing a crash line or hanging boot.
     */
    private fun <T> withFileLock(f: File, block: () -> T): T {
        val lockFile = File(f.parentFile, LOCK_NAME)
        val channel = runCatching {
            RandomAccessFile(lockFile, "rw").channel
        }.getOrNull() ?: return block()
        return channel.use { ch ->
            val held = runCatching { ch.lock() }.getOrNull()
            try {
                block()
            } finally {
                runCatching { held?.release() }
            }
        }
    }

    /** Appends one line and fsyncs it. Trims when the file grows past the cap. Caller holds the file lock. */
    private fun appendLocked(f: File, line: String) {
        val data = line.toByteArray(Charsets.UTF_8)
        FileOutputStream(f, true).use { out ->
            out.write(data)
            out.flush()
            out.fd.sync()
        }
        // Re-stat instead of trusting a counter: the viewer process may have cleared the file.
        if (f.length() > TRIM_AT_BYTES) trimLocked(f)
    }

    private fun truncateLocked(f: File) {
        runCatching { FileOutputStream(f, false).use { it.fd.sync() } }
    }

    /** The last [maxBytes] bytes of [f], read with a seek (never a partial skip). */
    private fun readTail(f: File, maxBytes: Int): ByteArray = RandomAccessFile(f, "r").use { raf ->
        val len = raf.length()
        val from = maxOf(0L, len - maxBytes)
        raf.seek(from)
        val buf = ByteArray((len - from).toInt())
        raf.readFully(buf)
        buf
    }

    /** Keeps the last [KEEP_BYTES] bytes, starting at a line boundary. Written to a temp file, then renamed. */
    private fun trimLocked(f: File) {
        if (f.length() <= KEEP_BYTES) return
        // Bounded tail read: a leftover oversized file is never loaded whole.
        val tail = readTail(f, KEEP_BYTES)
        var start = 0
        while (start < tail.size && tail[start] != '\n'.code.toByte()) start++
        if (start < tail.size) start++
        val tmp = File(f.parentFile, TMP_NAME)
        FileOutputStream(tmp, false).use { out ->
            out.write(tail, start, tail.size - start)
            out.flush()
            out.fd.sync()
        }
        if (!tmp.renameTo(f)) {
            // Rename failed: keep the file as it was. The next trim retries.
            tmp.delete()
        }
    }

    /** Crash frame: class, method, and file line only. No values, no message. */
    private fun frame(e: StackTraceElement): String = "${e.className}.${e.methodName}(${e.fileName}:${e.lineNumber})"
}
