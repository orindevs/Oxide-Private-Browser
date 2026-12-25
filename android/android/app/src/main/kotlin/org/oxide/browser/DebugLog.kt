package org.oxide.browser

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import android.util.Log
import java.io.File
import java.io.RandomAccessFile
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * In-app diagnostic console (owner's request; expanded). The owner has no PC for adb, so the
 * logs are read on the phone in the Debug logs screen, copied, or shared as a .txt file.
 *
 * Two memory buffers:
 * - the session log ([MAX_ENTRIES] lines, oldest dropped first). Lines that are not private are also written to
 * `filesDir/debug_log.txt`, so they survive a crash. Private and Tor events (persist = false) stay in memory only.
 * - the Gecko log ([GECKO_MAX] lines, tag "gecko"). It tails this process's own logcat, filtered to warnings and errors
 * from Gecko and rendering tags. It is memory only: logcat cannot say which tab a line belongs to, so it is never
 * written to the file.
 *
 * Zero-PII rules: every line passes [redact], which replaces any URL with "<url>" and any bare host name with
 * "<host>". The screen never shows an address. Call [init] once at startup.
 * On startup it also records how the previous run ended (Android 11+ exit reason, with the native trace when there
 * is one) and any uncaught Java exception. The "Clear" button empties all buffers.
 */
object DebugLog {
    // The session log keeps 100 lines (spec). It holds only tab ids and kinds, never URLs.
    private const val MAX_ENTRIES = 100
    /** The Gecko logcat ring. Memory only. */
    private const val GECKO_MAX = 200
    /** Gecko lines accepted per second. Beyond this, lines are counted and dropped (overhead cap). */
    private const val GECKO_PER_SECOND = 200
    private const val GECKO_LINE_MAX = 300
    /** Minimum gap between two [surface] invalidate lines (throttle). */
    private const val INVALIDATE_GAP_MS = 250L
    private const val LOGCAT_RESTARTS_MAX = 20
    private const val FILE_NAME = "debug_log.txt"
    private const val PREFS = "oxide_debug_log"
    private const val KEY_LAST_EXIT_TS = "last_exit_ts"
    private const val TAG = "OxideDebugLog"
    /** File writes waiting for the writer thread. Beyond this, the newest file lines are dropped (memory keeps them). */
    private const val WRITE_QUEUE = 256
    /** One stored line is capped, so the file bound below is a byte bound, not just a line bound. */
    private const val MAX_LINE_CHARS = 1200
    /** Startup reads at most this tail of the file, however large a leftover file is. */
    private const val MAX_FILE_READ_BYTES = 256 * 1024
    /** Appends between full rewrites (the rewrite keeps only the last [MAX_ENTRIES] lines). */
    private const val REWRITE_EVERY_WRITES = 50

    /** Tags and levels read from logcat (warnings and errors only, all other tags silenced). */
    private val LOGCAT_FILTER = listOf(
        "Gecko:W", "GeckoView:W", "GeckoSession:W", "GeckoConsole:W", "WebRender:W",
        "Surface:W", "EGL:W", "PlatformViews:W", "flutter:W", "*:S",
    )

    private val lock = Any()
    /**
     * Serializes actual file I/O between the queued writer and the synchronous crash append.
     * Lock order is always fileLock -> lock; no path takes lock and then fileLock.
     */
    private val fileLock = Any()
    /** One persisted line with its sequence number ( rewrites cover a known prefix of appends). */
    private class PersistedLine(val seq: Long, val text: String)
    /** Every session line shown on screen, private and Tor lines included. Memory only. */
    private val entries = java.util.ArrayDeque<String>()
    /** Only the session lines that may be written to the file (persist = true). Rewrites use this list, never [entries]. */
    private val persisted = java.util.ArrayDeque<PersistedLine>()
    /** Bumped by [clear]; queued writes from an older generation are dropped, never resurrected. */
    private var generation = 0L
    private var nextSeq = 0L
    /** Highest seq a completed rewrite already put in the file; queued appends at or below it are skipped. */
    private var fileCoveredSeq = 0L
    /** Logcat lines timestamped before the last clear are suppressed if the reader delivers them late. */
    @Volatile private var lastClearMs = 0L
    /** The last raw logcat line accepted, to drop the one line `-T 1` replays on reader restart. */
    @Volatile private var lastGeckoRaw: String? = null
    /** Gecko logcat lines, newest last. Memory only. */
    private val geckoRing = java.util.ArrayDeque<String>()
    private var file: File? = null
    private var writesSinceRewrite = 0
    private var geckoWindowStart = 0L
    private var geckoWindowCount = 0
    private var geckoDropped = 0
    private var lastInvalidateMs = 0L
    private var invalidateSkipped = 0

    /** Navigation start time per tab id (monotonic ms), set at 1_dart_submit. A tab id is not an address. */
    private val navStarts = java.util.concurrent.ConcurrentHashMap<String, Long>()

    /**
     * One background thread for every file write, in order. The queue is bounded: when the disk falls behind, the
     * newest lines are dropped from the file (they stay in memory). The main thread never blocks on I/O.
     */
    // AbortPolicy, not DiscardPolicy: a dropped clear/rewrite must be visible to the caller
    // so critical writes can run inline instead of silently leaving cleared lines in the file.
    private val writer = ThreadPoolExecutor(
        1, 1, 0L, TimeUnit.MILLISECONDS,
        ArrayBlockingQueue(WRITE_QUEUE),
        ThreadPoolExecutor.AbortPolicy(),
    )

    /**
     * Queues one file write. A non-critical append that cannot queue is dropped (the line stays in
     * memory, as before). A critical write (clear/rewrite) runs inline on the calling thread instead
     * of being lost; it is bounded to [MAX_ENTRIES] capped lines.
     */
    private fun executeFileWrite(critical: Boolean, task: () -> Unit) {
        try {
            writer.execute { task() }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            if (critical) runCatching { task() }
        }
    }

    /** Starts the log: schedules the file load and the previous-exit check (off the main thread). */
    fun init(context: Context) {
        val app = context.applicationContext
        synchronized(lock) {
            if (file != null) return
            file = File(app.filesDir, FILE_NAME)
        }
        val genAtInit = synchronized(lock) { generation }
        executeFileWrite(critical = true) {
            val f = file ?: return@executeFileWrite
            // Read only a bounded tail, then rewrite the file trimmed to the kept lines, so a
            // file that grew over many short sessions shrinks at startup instead of growing forever.
            // fileLock keeps a synchronous crash append from interleaving with this read, and a
            // clear since init (generation moved) means the saved lines must not come back.
            synchronized(fileLock) {
                val saved = readTailLines(f)
                val stale = synchronized(lock) {
                    if (generation != genAtInit) {
                        true
                    } else {
                        // Saved lines go before anything logged since start-up. Seq 0: they are already
                        // in the file and have no queued append.
                        saved.takeLast(MAX_ENTRIES).reversed().forEach {
                            entries.addFirst(it)
                            persisted.addFirst(PersistedLine(0L, it))
                        }
                        while (entries.size > MAX_ENTRIES) entries.removeFirst()
                        while (persisted.size > MAX_ENTRIES) persisted.removeFirst()
                        false
                    }
                }
                if (!stale) rewriteFileLocked(f, genAtInit)
            }
            recordPreviousExit(app)
        }
        add("app", "app started (Android ${Build.VERSION.SDK_INT})")
        installCrashHook()
        startLogcatReader()
    }

    /**
     * Web addresses never reach the log or its file. Any URL becomes "<url>" and any bare host name
     * becomes "<host>", whatever the caller passed (for example, a proxy error text that quotes the request).
     */
    internal fun redact(message: String): String {
        // Mirror of Dart redactForLog (diagnostic_console.dart), same categories
        // and placeholders, so a native line is already clean before Dart re-redacts the shared
        // report. Scheme URLs and scheme URIs, emails, IP literals, bare host+port/path/query,
        // localhost and single-label intranet addresses, standalone absolute paths, and leftover
        // query strings all go. Order matters: URLs/emails/IPs first, so their host parts cannot
        // be left behind. Code stays readable: stack-frame file names, code namespaces, and
        // member names are kept (see redactHostMatch), as are clock times and counts.
        var s = message.take(MAX_LINE_CHARS * 4)
        s = URL_PATTERN.replace(s, "<url>")
        s = SCHEME_URI_PATTERN.replace(s, "<url>")
        s = EMAIL_PATTERN.replace(s, "<email>")
        s = IPV6_BRACKET_PATTERN.replace(s, "<ip>")
        s = IPV6_PATTERN.replace(s, "<ip>")
        s = IPV4_PATTERN.replace(s, "<ip>")
        s = HOST_PATTERN.replace(s) { redactHostMatch(it.value) }
        s = LOCALHOST_PATTERN.replace(s, "<host>")
        s = LABEL_PORT_PATTERN.replace(s, "<host>")
        s = QUERY_PATH_PATTERN.replace(s, "<host>")
        s = PATH_PATTERN.replace(s, "<path>")
        s = QUERY_PATTERN.replace(s, "<query>")
        return s
    }

    /**
     * A dotted token is a host unless it is plainly code: a bare file name (`main.dart`,
     * `browser_shell.dart:70`), a code namespace (`java.lang.…`, `org.oxide.…`), or a member
     * name with an underscore/capital whose last label is not a known suffix. Anything with a
     * path/query/fragment after it is an address whatever it looks like. Mirrors Dart
     * `_redactHostMatch`.
     */
    private fun redactHostMatch(text: String): String {
        val host = text.split(':', '/', '?', '#').first()
        val lastLabel = host.substringAfterLast('.').lowercase(Locale.US)
        val bare = text.none { it == '/' || it == '?' || it == '#' }
        if (bare && lastLabel in FILE_EXTENSIONS) return text
        if (bare && CODE_PREFIXES.any { host.lowercase(Locale.US).startsWith(it) }) return text
        // No capital/underscore exception: a case-preserved visited host
        // with an unlisted suffix (Secret.ExampleXyz) is still a host.
        // Member names (foo.bar_baz) are redacted too; readability loses
        // to not leaking where the user has been.
        return "<host>"
    }

    private val URL_PATTERN = Regex("[A-Za-z][A-Za-z0-9+.\\-]*://\\S+")
    // Scheme URIs without "//": about, file, data, moz-extension, mailto: (address inside), …
    private val SCHEME_URI_PATTERN = Regex(
        "\\b(?:about|file|content|data|blob|moz-extension|chrome|view-source|intent|javascript|mailto|tel|sms|oxide):\\S+",
        RegexOption.IGNORE_CASE,
    )
    // Local part may carry a password-like "user:pass@" prefix; the whole token is replaced.
    private val EMAIL_PATTERN = Regex("(?<![\\w@.-])[A-Za-z0-9._%+\\-:]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}(?:[:/?#]\\S*)?")
    private val IPV6_BRACKET_PATTERN = Regex("\\[[0-9A-Fa-f:]+(?:%[A-Za-z0-9._~-]+)?\\](?::\\d+)?(?:[/?#]\\S*)?")
    // Bare IPv6: either a ":" form, or colon groups containing at least one hex letter (so plain
    // times like 12:34:56 and ratios are not redacted). An IPv4 tail (mapped addresses) is included.
    private val IPV6_PATTERN = Regex(
        "(?<![\\w:])(?:[0-9A-Fa-f]{1,4}:){1,7}:(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?(?:%[A-Za-z0-9._~-]+)?(?![\\w:.])" +
        "|(?<![\\w:])::[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*(?::(?:\\d{1,3}\\.){3}\\d{1,3})?(?:%[A-Za-z0-9._~-]+)?(?![\\w:.])" +
        "|(?<![\\w:])(?=[0-9A-Fa-f:]*[A-Fa-f])(?:[0-9A-Fa-f]{1,4}:){2,7}[0-9A-Fa-f]{1,4}(?![\\w:])" +
        "|(?<![\\w:])(?:\\d{1,4}:){7}\\d{1,4}(?![\\w:])"
    )
    private val IPV4_PATTERN = Regex("(?<![\\w.])(?:\\d{1,3}\\.){3}\\d{1,3}(?::\\d+)?(?:[/?#]\\S*)?")
    // Schemeless "host/path?token=.." or "word?token=.." with no dotted host (e.g. localhost/reset?x=1).
    private val QUERY_PATH_PATTERN = Regex("(?<![\\w@./-])[A-Za-z0-9._~-]+(?:/[^\\s?#]*)?\\?\\S+")
    // Bare host, plus any port and path/query/fragment that follows it ( the path can carry tokens).
    private val HOST_PATTERN = Regex("(?<![\\w@.-])(?:[A-Za-z0-9_-]+\\.)+[A-Za-z]{2,}(?::\\d+)?(?:[/?#]\\S*)?")
    private val LOCALHOST_PATTERN = Regex("\\blocalhost(?::\\d+)?(?:[/?#]\\S*)?", RegexOption.IGNORE_CASE)
    // Single-label intranet host, only when a port or a query makes it unmistakably an address.
    private val LABEL_PORT_PATTERN = Regex("\\b[A-Za-z][A-Za-z0-9\\-]*:\\d+(?:/\\S*|\\?\\S*)")
    // Standalone absolute path. The lookbehind keeps "and/or" and dates, where the slash follows a word.
    private val PATH_PATTERN = Regex("(?<![\\w/])/[\\w.~%+\\-]+(?:/[\\w.~%+\\-]*)*(?:\\?[^\\s]*)?")
    // A leftover query string on its own.
    private val QUERY_PATTERN = Regex("\\?[A-Za-z0-9_\\-%.]+=[^\\s]*")

    /** File extensions that look like a host's last label; bare file names stay readable. */
    private val FILE_EXTENSIONS = setOf(
        "dart", "kt", "kts", "java", "js", "ts", "json", "html", "css", "xml",
        "yaml", "yml", "toml", "md", "txt", "log", "png", "jpg", "jpeg", "gif",
        "svg", "webp", "ico", "gradle", "properties", "so", "dex", "apk", "zip",
    )

    /** Code namespaces in stack traces and exception names are not addresses. */
    private val CODE_PREFIXES = listOf("java.", "javax.", "kotlin.", "android.", "androidx.", "org.oxide.")


    private fun nowMs(): Long = System.nanoTime() / 1_000_000L

    private fun timeStamp(): String = SimpleDateFormat("HH:mm:ss.SSS", Locale.US).format(Date())

    /**
     * Records one line. [persist] false (private and Tor events) keeps the line in memory only.
     * Never call this with a URL or a host: [redact] removes them, but the caller should not pass them.
     */
    /** One physical line: control characters (incl. CR/LF) can never forge extra log entries. */
    private fun oneLine(s: String): String =
        s.map { if (it.code < 0x20 || it.code == 0x7f) ' ' else it }.joinToString("")

    fun add(category: String, message: String, persist: Boolean = true) {
        val line = "${timeStamp()} [${oneLine(category).take(32)}] ${redact(oneLine(message))}".take(MAX_LINE_CHARS)
        val write: (() -> Unit)?
        synchronized(lock) {
            entries.addLast(line)
            while (entries.size > MAX_ENTRIES) entries.removeFirst()
            write = if (persist) queueFileLine(line) else null
        }
        // Run outside [lock]: a critical write that cannot queue runs inline and takes fileLock,
        // and the lock order is fileLock -> lock (taking fileLock under lock could deadlock).
        write?.invoke()
    }

    /**
     * One navigation trace line. Adds "+Nms" since the same tab's 1_dart_submit, so each stage shows its
     * elapsed time. The stage name is fixed in code; [detail] carries only ids and outcomes, never an address.
     */
    fun navStage(tabId: String, stage: String, persist: Boolean, detail: String = "") {
        MainHeartbeat.noteStage(tabId, stage) // The last stages, for a stall report
        val delta = navDeltaMs(tabId, stage)
        val elapsed = delta?.let { "+${it}ms" } ?: "+n/a"
        val extra = if (detail.isEmpty()) "" else " $detail"
        add("nav", "[nav-trace] $stage tab=$tabId$extra $elapsed", persist = persist)
    }

    /** Milliseconds since the tab's submit (0 at submit). Null when no submit was seen for this tab. */
    internal fun navDeltaMs(tabId: String, stage: String, now: Long = nowMs()): Long? {
        val key = stage.substringBefore(' ')
        if (key == "1_dart_submit") {
            if (navStarts.size > 64) navStarts.clear()
            navStarts[tabId] = now
            return 0L
        }
        val t0 = navStarts[tabId] ?: return null
        if (key == "7_onPageStop") navStarts.remove(tabId)
        return now - t0
    }

    /**
     * [surface] invalidate lines, at most one per [INVALIDATE_GAP_MS]. Calls in between are counted and
     * reported on the next line, so the progress repaints do not flood the 100-line session log.
     */
    fun invalidateEvent(reason: String, persist: Boolean) {
        val now = nowMs()
        val skipped: Int
        synchronized(lock) {
            if (now - lastInvalidateMs < INVALIDATE_GAP_MS) {
                invalidateSkipped++
                return
            }
            skipped = invalidateSkipped
            invalidateSkipped = 0
            lastInvalidateMs = now
        }
        val suffix = if (skipped > 0) " skipped=$skipped" else ""
        add("surface", "[surface] invalidate reason=$reason$suffix", persist = persist)
    }

    /** Records a line and writes it to the file on this thread. Only for the crash hook, where the process is ending. */
    /**
     * Writes crash lines to the persistent log synchronously (appendText), so they survive a process kill
     * that follows at once. Used for uncaught exceptions, runtime shutdown, and the previous-exit trace.
     */
    fun recordCrash(lines: List<String>) {
        lines.forEach { addNow("crash", it) }
    }

    private fun addNow(category: String, message: String) {
        val line = "${timeStamp()} [${oneLine(category).take(32)}] ${redact(oneLine(message))}".take(MAX_LINE_CHARS)
        val seq: Long
        val f: File?
        synchronized(lock) {
            entries.addLast(line)
            while (entries.size > MAX_ENTRIES) entries.removeFirst()
            seq = ++nextSeq
            persisted.addLast(PersistedLine(seq, line))
            while (persisted.size > MAX_ENTRIES) persisted.removeFirst()
            f = file
        }
        if (f == null) return
        // Append synchronously (the process may die next), but under fileLock so a queued
        // rewrite cannot interleave or overwrite this line. If a rewrite that already included this
        // line ran first, fileCoveredSeq says so and the duplicate append is skipped. A rewrite that
        // runs later snapshots persisted (which includes this line), so the line survives either way.
        synchronized(fileLock) {
            if (seq > fileCoveredSeq) runCatching { f.appendText(line + "\n") }
        }
    }

    /**
     * Every line oldest first: session lines (including private and Tor lines, memory only) merged with the Gecko
     * ring by their time stamp. Both start with "HH:mm:ss.SSS".
     */
    fun snapshot(): List<String> = synchronized(lock) { (entries + geckoRing).sortedBy { it.take(12) } }

    /** The newest [limit] lines of [snapshot]. */
    fun tail(limit: Int): List<String> {
        val all = snapshot()
        return if (limit >= all.size || limit < 0) all else all.subList(all.size - limit, all.size)
    }

    fun clear() {
        val gen: Long
        val f: File?
        synchronized(lock) {
            entries.clear()
            persisted.clear()
            geckoRing.clear()
            navStarts.clear()
            writesSinceRewrite = 0
            // Every write queued before this clear is now stale and will be dropped.
            gen = ++generation
            f = file
        }
        lastClearMs = System.currentTimeMillis()
        if (f == null) return
        // Rewrite from the post-clear persisted list at execution time (not a bare delete):
        // lines logged after the clear — including a synchronous crash append that lands before this
        // task runs — are in that list and survive; everything from before the clear is gone.
        executeFileWrite(critical = true) {
            synchronized(fileLock) { rewriteFileLocked(f, gen) }
        }
    }

    /**
     * Must be called with [lock] held. Records one line for the file and returns the write to run
     * after [lock] is released (see add), or null when there is no file yet.
     */
    private fun queueFileLine(line: String): (() -> Unit)? {
        val f = file ?: return null
        val seq = ++nextSeq
        val gen = generation
        persisted.addLast(PersistedLine(seq, line))
        while (persisted.size > MAX_ENTRIES) persisted.removeFirst()
        writesSinceRewrite++
        val write: () -> Unit = if (writesSinceRewrite >= REWRITE_EVERY_WRITES) {
            // Trim the file now and then, so it does not grow without limit.
            writesSinceRewrite = 0
            { executeFileWrite(critical = true) { synchronized(fileLock) { rewriteFileLocked(f, gen) } } }
        } else {
            {
                executeFileWrite(critical = false) {
                    synchronized(fileLock) {
                        // Drop appends from before a clear, and appends a rewrite already covered.
                        val stale = synchronized(lock) { gen != generation || seq <= fileCoveredSeq }
                        if (!stale) runCatching { f.appendText(line + "\n") }
                    }
                }
            }
        }
        return write
    }

    /**
     * Rewrites the file with the current persisted lines (snapshot taken now, under [fileLock], so a
     * crash line appended synchronously a moment ago is included). A stale [gen] (a clear happened
     * after this write was queued) makes it a no-op: the clear's own rewrite owns the file.
     * Must be called with [fileLock] held.
     */
    private fun rewriteFileLocked(f: File, gen: Long) {
        val snapshot: List<PersistedLine>
        synchronized(lock) {
            if (gen != generation) return
            snapshot = persisted.toList()
        }
        runCatching {
            if (snapshot.isEmpty()) {
                f.delete()
            } else {
                f.writeText(snapshot.joinToString("\n", postfix = "\n") { it.text })
            }
        }.onSuccess {
            synchronized(lock) {
                val covered = snapshot.maxOfOrNull { it.seq } ?: 0L
                if (covered > fileCoveredSeq) fileCoveredSeq = covered
            }
        }
    }

    /** The last lines of [f], reading at most [MAX_FILE_READ_BYTES] from its tail. */
    private fun readTailLines(f: File): List<String> = runCatching {
        if (!f.exists()) return emptyList()
        RandomAccessFile(f, "r").use { raf ->
            val len = raf.length()
            val from = maxOf(0L, len - MAX_FILE_READ_BYTES)
            raf.seek(from)
            val buf = ByteArray((len - from).toInt())
            raf.readFully(buf)
            var text = String(buf, Charsets.UTF_8)
            // A tail cut can start mid-line (or mid-character): drop that partial first line.
            if (from > 0) text = text.substringAfter('\n', "")
            text.lineSequence().filter { it.isNotEmpty() }.map { it.take(MAX_LINE_CHARS) }.toList()
        }
    }.getOrDefault(emptyList())

    /**
     * Tails this process's own logcat (`--pid`), warnings and errors from Gecko and rendering tags only.
     * Each line is redacted and capped, and goes to the Gecko ring. The reader restarts if logcat exits, up to
     * [LOGCAT_RESTARTS_MAX] times, with a short pause between tries.
     */
    private fun startLogcatReader() {
        val pid = android.os.Process.myPid()
        val thread = Thread({
            var restarts = 0
            while (restarts < LOGCAT_RESTARTS_MAX) {
                try {
                    // T 1 tails only the newest buffered line instead of replaying the whole
                    // buffer on every reader restart (which resurrected cleared lines). That one line
                    // is de-duplicated in addGeckoLine when it is the line already shown.
                    val command = listOf("logcat", "-v", "time", "-T", "1", "--pid=$pid") + LOGCAT_FILTER
                    val process = ProcessBuilder(command).redirectErrorStream(true).start()
                    var first = true
                    process.inputStream.bufferedReader().useLines { lines ->
                        lines.forEach { line ->
                            // A diagnostic reader must never kill the browser:
                            // an OutOfMemoryError here (heap saturated by the
                            // shield build) was FATAL on this thread
                            // and took the whole process down ~30 s after a
                            // cold launch. Drop the line and keep reading.
                            try {
                                addGeckoLine(line, replayedFirstLine = first)
                            } catch (_: Throwable) {
                            }
                            first = false
                        }
                    }
                } catch (e: Throwable) {
                    try {
                        add("gecko", "logcat reader stopped: ${e.javaClass.simpleName}")
                    } catch (_: Throwable) {
                    }
                }
                restarts++
                try {
                    Thread.sleep(2000)
                } catch (_: InterruptedException) {
                    return@Thread
                }
            }
        }, "oxide-logcat")
        thread.isDaemon = true
        thread.start()
    }

    /** One logcat line into the Gecko ring. Lines past [GECKO_PER_SECOND] are counted and dropped. */
    internal fun addGeckoLine(raw: String, replayedFirstLine: Boolean = false) {
        if (raw.startsWith("--------- beginning of")) return
        // Known non-actionable flood: a built-in extension whose native
        // delegate is not (yet) registered retries connectNative and Gecko
        // logs this stack every attempt (905 in one emulator session).
        // Redacting/storing it only burns heap during startup.
        if (raw.contains("Native manifests are not supported") ||
            raw.contains("NativeManifests.sys.mjs") ||
            raw.contains("NativeMessaging.sys.mjs") ||
            raw.contains("ExtensionParent.sys.mjs") ||
            raw.contains("ConduitsChild.sys.mjs") ||
            raw.contains("ConduitsParent.sys.mjs")
        ) return
        // Drop the single line -T 1 replays after a restart if it is already the newest
        // accepted line (it may be one the user just cleared), and drop any line timestamped before
        // the last clear that the reader delivers late.
        if (replayedFirstLine && raw == lastGeckoRaw) return
        val clearedAt = lastClearMs
        if (clearedAt > 0L) {
            val lineMs = logcatLineMs(raw)
            if (lineMs != null && lineMs < clearedAt) return
        }
        lastGeckoRaw = raw
        val now = nowMs()
        synchronized(lock) {
            if (now - geckoWindowStart >= 1000L) {
                if (geckoDropped > 0) {
                    geckoRing.addLast("${timeStamp()} [gecko] dropped=$geckoDropped lines over the cap")
                    while (geckoRing.size > GECKO_MAX) geckoRing.removeFirst()
                }
                geckoWindowStart = now
                geckoWindowCount = 0
                geckoDropped = 0
            }
            if (geckoWindowCount >= GECKO_PER_SECOND) {
                geckoDropped++
                return
            }
            geckoWindowCount++
            geckoRing.addLast("${timeStamp()} [gecko] ${redact(oneLine(raw).take(GECKO_LINE_MAX))}")
            while (geckoRing.size > GECKO_MAX) geckoRing.removeFirst()
        }
    }

    private val LOGCAT_TIME = Regex("^(\\d{2})-(\\d{2}) (\\d{2}):(\\d{2}):(\\d{2})\\.(\\d{3})")

    /** Epoch ms of a `-v time` logcat line (device-local, current year), or null when unparseable. */
    private fun logcatLineMs(raw: String): Long? {
        val m = LOGCAT_TIME.find(raw) ?: return null
        val g = m.groupValues
        val month = g[1]; val day = g[2]; val hour = g[3]
        val minute = g[4]; val second = g[5]; val ms = g[6]
        return runCatching {
            val cal = Calendar.getInstance()
            val nowYear = cal.get(Calendar.YEAR)
            cal.set(nowYear, month.toInt() - 1, day.toInt(), hour.toInt(), minute.toInt(), second.toInt())
            cal.set(Calendar.MILLISECOND, ms.toInt())
            var t = cal.timeInMillis
            // A line from late December read in early January belongs to the previous year.
            if (t > System.currentTimeMillis() + 24L * 60 * 60 * 1000) {
                cal.set(Calendar.YEAR, nowYear - 1)
                t = cal.timeInMillis
            }
            t
        }.getOrNull()
    }

    /** Android 11+ keeps a record of why the last process ended (crash, native crash, killed..). */
    private fun recordPreviousExit(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            add("exit", "previous exit: not available before Android 11")
            return
        }
        runCatching {
            val am = context.getSystemService(ActivityManager::class.java) ?: return
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val seenTs = prefs.getLong(KEY_LAST_EXIT_TS, 0L)
            var newest = seenTs
            val reasons = am.getHistoricalProcessExitReasons(context.packageName, 0, 5)
            for (info in reasons.reversed()) {
                if (info.timestamp <= seenTs) continue
                newest = maxOf(newest, info.timestamp)
                val whenText = SimpleDateFormat("dd MMM HH:mm:ss", Locale.US).format(Date(info.timestamp))
                add(
                    "exit",
                    "previous run ended at $whenText: reason=${reasonName(info.reason)} " +
"status=${info.status}" // description omitted: it can quote page/private content,
                )
                // The trace (tombstone or Java stack) is read only for crash, native crash, ANR and
                // self-exit. The first 25 non-empty lines are persisted. Other reasons close the stream unread.
                val traced = info.reason == ApplicationExitInfo.REASON_CRASH ||
                    info.reason == ApplicationExitInfo.REASON_CRASH_NATIVE ||
                    info.reason == ApplicationExitInfo.REASON_ANR ||
                    info.reason == ApplicationExitInfo.REASON_EXIT_SELF
                if (traced) {
                    runCatching {
                        info.traceInputStream?.bufferedReader()?.useLines { lines ->
                            // Frame lines only, never free text from the trace.
                            lines.map { it.trim() }
                                .filter { it.startsWith("at ") || it.startsWith("#") }
                                .take(25)
                                .forEach { add("trace", it, persist = true) }
                        }
                    }.onFailure { add("exit", "trace unreadable: ${it.javaClass.simpleName}", persist = true) }
                } else {
                    runCatching { info.traceInputStream?.close() }
                }
            }
            if (newest > seenTs) prefs.edit().putLong(KEY_LAST_EXIT_TS, newest).apply()
        }.onFailure { add("exit", "could not read previous exit: ${it.javaClass.simpleName}") }
    }

    private fun reasonName(reason: Int): String = when (reason) {
        ApplicationExitInfo.REASON_CRASH -> "CRASH (Java)"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "CRASH_NATIVE"
        ApplicationExitInfo.REASON_ANR -> "ANR"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "LOW_MEMORY"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "EXCESSIVE_RESOURCE_USAGE"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "USER_REQUESTED"
        ApplicationExitInfo.REASON_USER_STOPPED -> "USER_STOPPED"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "DEPENDENCY_DIED"
        ApplicationExitInfo.REASON_OTHER -> "OTHER"
        ApplicationExitInfo.REASON_SIGNALED -> "SIGNALED"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "PERMISSION_CHANGE"
        ApplicationExitInfo.REASON_EXIT_SELF -> "EXIT_SELF"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "INITIALIZATION_FAILURE"
        ApplicationExitInfo.REASON_FREEZER -> "FREEZER"
        else -> "code $reason"
    }

    /** Records an uncaught Java exception before the app dies, then passes it on as usual. */
    private fun installCrashHook() {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            runCatching {
                addNow("crash", "uncaught ${error.javaClass.name} on ${thread.name}") // message text omitted: it can quote page/private content
                error.stackTrace.take(25).forEach { addNow("crash", "  at $it") }
            }
            Log.e(TAG, "uncaught exception", error)
            previous?.uncaughtException(thread, error)
        }
    }
}
