// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.StatFs
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.content.Intent
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import androidx.exifinterface.media.ExifInterface
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Native downloader (downloads).
 * - Multi-segment HTTP Range downloads when the server advertises Accept-Ranges (up to 4 segments).
 * Every 206 is checked against the requested Content-Range, and the probe ETag/Last-Modified is
 * sent back as If-Range, so a changed object fails (and restarts once) instead of splicing versions.
 * A segment is only complete when all its bytes arrived; premature EOF is retried, never "done".
 * - Pause and resume (ranged downloads only), cancel, progress polling.
 * - Wi-Fi only for downloads over 50 MB, and for downloads whose size is unknown (they could be
 * large and cannot be resumed): the job waits until a Wi-Fi transport is active, and waits again
 * if Wi-Fi is lost mid-transfer. The size probe itself (HEAD, or a 1-byte ranged GET) still runs
 * on any transport, because the size is what decides whether the guard applies.
 * - EXIF/GPS stripping for JPEG, PNG, WebP by re-encoding the pixels. Fails closed: if stripping
 * fails, the file is not saved. Animated PNG/WebP fails closed instead of being flattened.
 * - Staging happens in app-private storage. Finished files go to a SAF folder or document the
 * user picked, or to Downloads/Oxide through MediaStore (API 29+). A failed or cancelled export
 * removes the partial target it created; overwriting a single picked document first backs the
 * existing contents up privately and restores them if the copy fails.
 * No cookies, referrer, or credentials are sent.
 * Tor tabs (viaTor): every request goes through the Tor SOCKS proxy with DNS resolved by Tor. The proxy is
 * fixed when the job starts. If it is missing, the job fails with tor_not_connected and never goes direct.
 * A direct (no-proxy) job is refused at enqueue/resume/start while Tor is
 * starting/running/recovering (failed job, error "tor_active_direct_blocked"), so no Dart
 * path can bypass Tor; a job already transferring when Tor starts is not aborted (product
 * decision, documented in the integration report). Only http/https URLs are fetched;
 * cleartext http is the explicit user-requested download (including http onion addresses, which
 * is refused without the Tor proxy so its name never reaches a direct DNS resolver).
 * Finished saved URIs are persisted in a bounded registry (id + savedUri) so
 * provenance survives restart and ack-eviction, including per-file checks under SAF trees.
 * VirusTotal quarantine (opt-in, user's own key, hash only, never Tor): when Dart passes
 * a key, the completed file is held in app-private staging and hash-checked before any
 * export. Clean exports at once; malicious (>=3 engines) is deleted and never saved;
 * unknown/suspicious/a failed check stays held ("quarantined") until the user consents
 * to save it (releaseQuarantine) or deletes it (discardQuarantine). The check runs here,
 * not in Dart, so it applies even when no Dart screen is open. A held file does not
 * survive an app restart: startup staging sweep deletes it (fail closed, never saved)
 * and the Dart live entry offers a retry as Interrupted.
 */
object DownloadEngine {
    const val LARGE_BYTES = 50L * 1024 * 1024
    private const val MAX_BYTES_FOR_STRIP = 40L * 1024 * 1024

    // Decoded-pixel ceiling for EXIF stripping (~16 MP, ~64 MB as ARGB_8888, plus a rotated copy).
    // Larger images are decoded downsampled to fit instead of risking OOM at full size.
    private const val MAX_STRIP_PIXELS = 16_000_000L

    // Terminal jobs are kept only until Dart has seen them in a snapshot (it copies finished jobs
    // into its library then), plus a grace period, and never more than this many. This bounds how
    // long download URLs (including Tor URLs) stay in memory.
    private const val MAX_TERMINAL_JOBS = 50
    private const val DONE_RETENTION_MS = 60_000L
    private const val FAILED_RETENTION_MS = 10 * 60_000L

    private val jobs = ConcurrentHashMap<Long, Job>()
    private val nextId = AtomicLong(System.currentTimeMillis())

    // Bounded concurrency: at most this many transfers run at once (each with up to
    // 4 segment threads); further jobs queue in arrival order instead of spawning
    // unbounded threads/sockets. The queue itself is capped too, so repeated
    // download triggers cannot grow the job map without limit.
    private const val MAX_ACTIVE_JOBS = 3
    private const val MAX_LIVE_JOBS = 50
    private val queueLock = Any()
    private val activeJobIds = HashSet<Long>()
    private val queuedJobIds = ArrayDeque<Long>()

    // A download must never fill the device: staging plus the export copy need
    // roughly twice the file size, and this reserve stays free on top of that.
    private const val STORAGE_RESERVE_BYTES = 128L * 1024 * 1024
    private const val MAX_REDIRECTS = 10

    // Persisted saved-URI registry: "id<TAB>savedUri" lines in private prefs,
    // oldest first, capped. Loaded lazily on first use with a Context (this object has
    // no init Context), consulted by isAllowedSavedUri, written on finish, pruned on delete.
    private const val REGISTRY_PREFS = "oxide_download_registry"
    private const val REGISTRY_KEY = "saved_uris"
    private const val MAX_REGISTRY_ENTRIES = 500
    private val registryLock = Any()
    /** savedUri string -> job id, insertion-ordered. Guarded by [registryLock]. */
    private var savedUriRegistry: LinkedHashMap<String, String>? = null

    class Seg(val start: Long, val end: Long) {
        @Volatile var pos: Long = start
        @Volatile var eof: Boolean = false

        // A known range is complete only when every byte of it arrived. EOF alone is not
        // completion: a connection dropped early must not read as a finished segment.
        fun done(): Boolean = if (end >= 0) pos > end else eof
    }

    class Job(
        val id: Long,
        val url: String,
        @Volatile var fileName: String,
        val wifiOnly: Boolean,
        val stripExif: Boolean,
        val parallel: Boolean,
        val destUri: Uri?,
        val destIsTree: Boolean,
        @Volatile var proxy: Proxy?,
        val viaTor: Boolean = proxy != null,
        /** VirusTotal key for quarantine; memory only, cleared after the check. */
        @Volatile var vtApiKey: String? = null,
        /** Owning profile; null is the default profile (legacy jobs). */
        val profileId: String? = null
    ) {
        @Volatile var status = "pending"
        @Volatile var error: String? = null
        @Volatile var total: Long = -1L
        @Volatile var resumable = false
        @Volatile var savedTo: String? = null
        /** Where the finished file is, for the checksum check. */
        @Volatile var savedUri: Uri? = null
        val downloaded = AtomicLong(0)
        val cancelled = AtomicBoolean(false)
        val paused = AtomicBoolean(false)
        val running = AtomicBoolean(false)
        @Volatile var staging: File? = null
        @Volatile var segments: List<Seg> = emptyList()
        /** Validators captured by the probe, sent as If-Range on every ranged request. */
        @Volatile var etag: String? = null
        @Volatile var lastModified: String? = null
        @Volatile var validatorRestarted = false
        @Volatile var terminalAtMs = 0L
        @Volatile var snapshotSeen = false
        /** Completed file held in staging by VirusTotal quarantine. */
        @Volatile var quarantineFile: File? = null
        /** checking | clean | suspicious | malicious | unknown | error. */
        @Volatile var vtVerdict: String? = null
        @Volatile var vtMalicious = 0
        @Volatile var vtSuspicious = 0
    }

    private class Probe(
        val total: Long,
        val ranges: Boolean,
        val etag: String?,
        val lastModified: String?
    )

    fun enqueue(
        ctx: Context,
        url: String,
        fileName: String,
        wifiOnly: Boolean,
        stripExif: Boolean,
        parallel: Boolean,
        destUri: Uri?,
        destIsTree: Boolean,
        proxy: Proxy? = null,
        vtApiKey: String? = null,
        profileId: String? = null
    ): Long {
        val id = nextId.incrementAndGet()
        // Quarantine never applies to Tor jobs, whatever Dart passed.
        val job = Job(
            id, url, safeName(fileName), wifiOnly, stripExif, parallel, destUri, destIsTree, proxy,
            vtApiKey = if (proxy == null) vtApiKey?.trim()?.takeIf { it.isNotEmpty() } else null,
            profileId = profileId?.takeIf { it.isNotEmpty() && it != "default" }
        )
        jobs[id] = job
        evictTerminalJobs()
        if (jobs.values.count { it.status != "done" && it.status != "failed" } > MAX_LIVE_JOBS) {
            markFailed(job, "too_many_downloads")
            return id
        }
        // Engine-level guards (defence in depth behind Dart and the
        // MainActivity channel guard). A refused start is a failed job carrying the
        // reason, never a direct fetch and never a throw across the channel: enqueue's
        // Long-id contract is unchanged, and snapshot() surfaces the error to Dart.
        // viaTor is exactly "a proxy was supplied" (MainActivity supplies the Tor SOCKS
        // proxy only for viaTor jobs, and refuses viaTor without one), so Tor-routed
        // downloads are unaffected.
        val refusal = startRefusal(job)
        if (refusal != null) {
            markFailed(job, refusal)
            return id
        }
        start(ctx.applicationContext, job)
        return id
    }

    /**
     * Why [job] must not start (or resume) a transfer now, or null when it may.
     * Direct jobs are refused while Tor is on.onion hosts are refused without the
     * Tor proxy in every state, so an onion name never reaches a direct DNS resolver.
     */
    private fun startRefusal(job: Job): String? {
        val uri = try {
            java.net.URI(job.url.trim())
        } catch (_: Throwable) {
            return "unsupported_scheme"
        }
        val scheme = uri.scheme?.lowercase()
        val host = uri.host?.lowercase()?.trimEnd('.')
        if ((scheme != "http" && scheme != "https") || host.isNullOrEmpty()) {
            return "unsupported_scheme"
        }
        if (job.proxy == null && host.endsWith(".onion")) {
            return "onion_requires_tor"
        }
        if (job.proxy == null && TorRouteExtension.isTorActive()) {
            return "tor_active_direct_blocked"
        }
        return null
    }

    fun pause(id: Long): Boolean {
        val job = jobs[id] ?: return false
        if (!job.resumable || job.status != "running") return false
        job.paused.set(true)
        return true
    }

    fun resume(ctx: Context, id: Long): Boolean {
        val job = jobs[id] ?: return false
        if (job.status != "paused") return false
        if (job.viaTor) {
            val freshProxy = TorProxyManager.live?.socksProxy()
            if (freshProxy == null) {
                markFailed(job, "tor_not_connected")
                return false
            }
            job.proxy = freshProxy
        }
        // Resuming is a start. A direct job paused before Tor started stays
        // paused (resumable once Tor is off) instead of going direct during Tor.
        if (startRefusal(job) != null) return false
        // An error from the paused run must not poison the resumed run.
        job.error = null
        job.paused.set(false)
        start(ctx.applicationContext, job)
        return true
    }

    fun cancel(id: Long): Boolean {
        val job = jobs[id] ?: return false
        synchronized(job) {
            // Cancelling a finished job only drops it from memory (Dart does this after deleting
            // the saved file); it must not delete the exported file itself.
            if (job.status == "done") {
                jobs.remove(id)
                return true
            }
            job.cancelled.set(true)
            job.paused.set(false)
            job.status = "cancelled"
            jobs.remove(id)
            job.vtApiKey = null
            // If a worker is running it owns the staging file and deletes it on the way out;
            // deleting it here would race its writes. With no worker (paused, or held in
            // quarantine awaiting consent), delete now.
            // "running" with no worker flag is a quarantine release exporting
            // on its own thread; finishTo owns the file and the cancel check.
            if (!job.running.get() && job.status != "running") {
                job.staging?.delete()
                job.quarantineFile?.delete()
                job.quarantineFile = null
            }
        }
        return true
    }

    /**
     * Dart has copied a finished job into its library (or dismissed a failed
     * one), so evict it at once instead of waiting for the retention heuristics.
     * Only terminal jobs are evicted; acknowledging a live or unknown id is a no-op.
     * The saved file and its registry entry stay, so delete/thumbnail/hash/open by
     * saved URI keep working after the job (and its URL) leave memory.
     * Returns true when a job was evicted.
     */
    fun ack(id: String): Boolean {
        val jobId = id.trim().toLongOrNull() ?: return false
        val job = jobs[jobId] ?: return false
        if (job.status != "done" && job.status != "failed") return false
        return jobs.remove(jobId, job)
    }

    /** SHA-256 of a finished download, read in chunks. Null when the job or file is not there. */
    fun sha256(ctx: Context, id: Long): String? {
        val uri = jobs[id]?.savedUri ?: return null
        return sha256Uri(ctx, uri)
    }

    /**
     * SHA-256 of a saved file by its URI. Works after a restart, when the job is no longer in memory.
     * Thread-safety: called off the main thread, possibly concurrently. All state
     * here is call-local (digest, buffer, stream); jobs is a ConcurrentHashMap and
     * Job.savedUri is @Volatile; the registry is lock-guarded; ContentResolver and
     * File streams are per-call and closed by use{}. Safe for concurrent calls.
     */
    fun sha256Uri(ctx: Context, uri: Uri): String? {
        if (!isAllowedSavedUri(ctx, uri, write = false)) return null
        return try {
            val digest = java.security.MessageDigest.getInstance("SHA-256")
            openForRead(ctx, uri)?.use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    // A 0-byte read must not silently truncate the hash.
                    if (n == 0) continue
                    digest.update(buf, 0, n)
                }
            } ?: return null
            digest.digest().joinToString("") { "%02x".format(it) }
        } catch (e: Exception) {
            null
        }
    }

    fun snapshot(activeProfileId: String? = null): List<Map<String, Any?>> {
        val active = activeProfileId?.takeIf { it.isNotEmpty() && it != "default" }
        evictTerminalJobs()
        val current = jobs.values.sortedByDescending { it.id }
        val result = current.map { j ->
            mapOf(
                "id" to j.id,
                "fileName" to j.fileName,
                "url" to j.url,
                "status" to j.status,
                "error" to j.error,
                "downloaded" to j.downloaded.get(),
                "total" to j.total,
                "resumable" to j.resumable,
                "savedTo" to j.savedTo,
                "savedUri" to j.savedUri?.toString(),
                "viaTor" to j.viaTor,
                "profileId" to j.profileId,
                "vtVerdict" to j.vtVerdict,
                "vtMalicious" to j.vtMalicious,
                "vtSuspicious" to j.vtSuspicious
            )
        }
        // Dart has now seen these terminal jobs (it copies finished ones into its library), so
        // their retention clock can start. Eviction happens on a later snapshot/enqueue.
        val now = System.currentTimeMillis()
        for (j in current) {
            // Only the owning profile's snapshot counts as seen: a job
            // that finishes while another profile is active must still
            // be there when its profile comes back.
            if (j.profileId != active) continue
            if (j.status == "done" || j.status == "failed") {
                if (j.terminalAtMs == 0L) j.terminalAtMs = now
                j.snapshotSeen = true
            }
        }
        return result
    }

    /**
     * Drops terminal jobs Dart has already seen, after a grace period, and caps how many terminal
     * jobs (and their URLs) are retained at all. Unseen finished jobs are evicted last, because
     * Dart still has to copy them into its library; the cap is the backstop if it never polls.
     */
    private fun evictTerminalJobs() {
        val now = System.currentTimeMillis()
        val terminal = jobs.values.filter { it.status == "done" || it.status == "failed" }
        for (j in terminal) {
            if (!j.snapshotSeen || j.terminalAtMs == 0L) continue
            val retention = if (j.status == "done") DONE_RETENTION_MS else FAILED_RETENTION_MS
            if (now - j.terminalAtMs > retention) jobs.remove(j.id)
        }
        val remaining = jobs.values.filter { it.status == "done" || it.status == "failed" }
        if (remaining.size > MAX_TERMINAL_JOBS) {
            val evictable = remaining.sortedWith(
                compareBy<Job>({ if (it.status == "done" && !it.snapshotSeen) 1 else 0 }, { it.id })
            )
            evictable.take(remaining.size - MAX_TERMINAL_JOBS).forEach { jobs.remove(it.id) }
        }
    }

    private fun markFailed(job: Job, error: String) {
        job.error = error
        job.status = "failed"
        job.terminalAtMs = System.currentTimeMillis()
    }

    /** Free and total bytes of the storage that holds Downloads/Oxide. */
    fun storage(ctx: Context): Map<String, Any?> {
        val path = Environment.getExternalStorageDirectory()?.takeIf { it.exists() } ?: ctx.filesDir
        return try {
            val stat = StatFs(path.absolutePath)
            mapOf("ok" to true, "free" to stat.availableBytes, "total" to stat.totalBytes)
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "stat_failed")
        }
    }

    /**
     * Deletes a saved file. The URI must be one this engine could have produced (see
     * [isAllowedSavedUri]); an arbitrary file:// or content:// URI from a crafted library entry
     * is refused instead of deleting whatever it points at.
     */
    fun delete(ctx: Context, uri: Uri): Boolean {
        if (!isAllowedSavedUri(ctx, uri, write = true)) return false
        val deleted = try {
            when (uri.scheme) {
                "content" -> ctx.contentResolver.delete(uri, null, null) > 0
                "file" -> uri.path?.let { File(it).delete() } ?: false
                else -> false
            }
        } catch (e: Exception) {
            false
        }
        if (deleted) unregisterSavedUri(ctx, uri)
        return deleted
    }

    /** Loads the persisted registry once. Caller holds [registryLock]. */
    private fun registryLocked(ctx: Context): LinkedHashMap<String, String> {
        savedUriRegistry?.let { return it }
        val loaded = LinkedHashMap<String, String>()
        runCatching {
            val raw = ctx.applicationContext
                .getSharedPreferences(REGISTRY_PREFS, Context.MODE_PRIVATE)
                .getString(REGISTRY_KEY, null)
            raw?.lineSequence()?.forEach { line ->
                val tab = line.indexOf('\t')
                if (tab > 0 && tab < line.length - 1) {
                    loaded[line.substring(tab + 1)] = line.substring(0, tab)
                }
            }
            while (loaded.size > MAX_REGISTRY_ENTRIES) loaded.remove(loaded.keys.first())
        }
        savedUriRegistry = loaded
        return loaded
    }

    /** Persists the registry. Caller holds [registryLock]; runs on download/delete threads. */
    private fun persistRegistryLocked(ctx: Context, registry: LinkedHashMap<String, String>) {
        runCatching {
            val raw = registry.entries.joinToString("\n") { (uri, id) -> "$id\t$uri" }
            ctx.applicationContext
                .getSharedPreferences(REGISTRY_PREFS, Context.MODE_PRIVATE)
                .edit().putString(REGISTRY_KEY, raw).commit()
        }
    }

    /** Records a finished download's saved URI for per-file provenance. */
    private fun registerSavedUri(ctx: Context, job: Job) {
        val uri = job.savedUri?.toString() ?: return
        synchronized(registryLock) {
            val registry = registryLocked(ctx)
            registry.remove(uri) // re-registering moves it to newest
            registry[uri] = job.id.toString()
            while (registry.size > MAX_REGISTRY_ENTRIES) registry.remove(registry.keys.first())
            persistRegistryLocked(ctx, registry)
        }
    }

    /** True when [uri] is a saved file this engine recorded finishing. */
    private fun isRegisteredSavedUri(ctx: Context, uri: Uri): Boolean =
        synchronized(registryLock) { registryLocked(ctx).containsKey(uri.toString()) }

    /** Drops [uri] from the registry after a successful delete. */
    private fun unregisterSavedUri(ctx: Context, uri: Uri) {
        synchronized(registryLock) {
            val registry = registryLocked(ctx)
            if (registry.remove(uri.toString()) != null) persistRegistryLocked(ctx, registry)
        }
    }

    /**
     * Provenance check for saved-file URIs handed back by Dart. Allowed:
     * - the savedUri of a job still in memory;
     * - a savedUri in the persisted registry (a download this engine finished),
     * which is per-file provenance even under a folder-wide SAF tree grant. The grant
     * itself is still what lets Android open/delete the document; the registry only
     * proves we saved that exact URI. Pre-registry library entries keep the checks below;
     * - a file:// URI directly inside the app-scoped Download/Oxide folder (API 26-28 exports);
     * - a MediaStore Downloads row owned by this app under Download/Oxide (API 29+ exports);
     * - a content:// URI covered by a persisted SAF grant (a document the user picked, or a
     * document under a folder the user picked). The tree root itself is never allowed.
     * Anything else is refused, so a poisoned library entry cannot delete or read app-private
     * files (vault, settings) or other apps' content.
     */
    private fun isAllowedSavedUri(ctx: Context, uri: Uri, write: Boolean): Boolean {
        if (jobs.values.any { it.savedUri == uri }) return true
        if (isRegisteredSavedUri(ctx, uri)) return true
        return when (uri.scheme) {
            "file" -> {
                val path = uri.path ?: return false
                val dir = ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: return false
                val oxideDir = File(dir, "Oxide")
                runCatching {
                    File(path).canonicalFile.parentFile == oxideDir.canonicalFile
                }.getOrDefault(false)
            }
            "content" -> {
                val segments = uri.pathSegments
                // A SAF tree root (…/tree/<id> with no /document/…) is a folder, not a saved file.
                if ("tree" in segments && "document" !in segments) return false
                if (isOwnMediaStoreDownload(ctx, uri)) return true
                runCatching {
                    ctx.contentResolver.persistedUriPermissions.any { grant ->
                        (if (write) grant.isWritePermission else grant.isReadPermission) &&
                            (uri == grant.uri || uri.toString().startsWith(grant.uri.toString() + "/"))
                    }
                }.getOrDefault(false)
            }
            else -> false
        }
    }

    /** True for a MediaStore Downloads row this app created under Download/Oxide. */
    private fun isOwnMediaStoreDownload(ctx: Context, uri: Uri): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        if (uri.authority != "media" && uri.authority != "com.android.providers.media.module") return false
        if ("downloads" !in uri.pathSegments) return false
        // Single row only: a collection URI (…/downloads with no numeric id) would
        // make delete/update act on every row the app may modify, not one file.
        val rowId = uri.lastPathSegment?.toLongOrNull() ?: return false
        if (rowId <= 0) return false
        return runCatching {
            ctx.contentResolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.RELATIVE_PATH, MediaStore.MediaColumns.OWNER_PACKAGE_NAME),
                null, null, null
            )?.use { cursor ->
                if (cursor.count != 1 || !cursor.moveToFirst()) return@use false
                val relativePath = cursor.getString(0) ?: return@use false
                val owner = cursor.getString(1) ?: return@use false
                owner == ctx.packageName &&
                    relativePath.trimEnd('/') == "${Environment.DIRECTORY_DOWNLOADS}/Oxide"
            } ?: false
        }.getOrDefault(false)
    }


    /**
     * Renames a saved file in place. Returns the (possibly new) URI and
     * the actual display name, or null with a reason in [reasonOut]:
     * not_found / exists / rename_failed. MediaStore rows rename via
     * DISPLAY_NAME (the provider may uniquify on collision, so the real
     * name is read back); SAF documents via DocumentsContract (URI can
     * change); legacy file:// via File.renameTo with a collision check.
     * Same provenance gate as delete.
     */
    fun rename(ctx: Context, uri: Uri, newNameRaw: String): Map<String, Any?> {
        if (!isAllowedSavedUri(ctx, uri, write = true)) {
            return mapOf("ok" to false, "reason" to "not_found")
        }
        val newName = safeName(newNameRaw)
        return try {
            when (uri.scheme) {
                "file" -> {
                    val src = File(uri.path ?: return mapOf("ok" to false, "reason" to "not_found"))
                    if (!src.exists()) return mapOf("ok" to false, "reason" to "not_found")
                    val dest = File(src.parentFile, newName)
                    if (dest.exists() && dest.canonicalPath != src.canonicalPath) {
                        return mapOf("ok" to false, "reason" to "exists")
                    }
                    if (!src.renameTo(dest)) return mapOf("ok" to false, "reason" to "rename_failed")
                    val newUri = Uri.fromFile(dest)
                    moveRegistryEntry(ctx, uri, newUri)
                    jobs.values.firstOrNull { it.savedUri == uri }?.let {
                        it.savedUri = newUri; it.fileName = newName
                    }
                    mapOf("ok" to true, "uri" to newUri.toString(), "fileName" to newName)
                }
                "content" -> {
                    if (isOwnMediaStoreDownload(ctx, uri) && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val values = ContentValues().apply {
                            put(MediaStore.Downloads.DISPLAY_NAME, newName)
                        }
                        val updated = ctx.contentResolver.update(uri, values, null, null)
                        if (updated <= 0) return mapOf("ok" to false, "reason" to "rename_failed")
                        val actual = displayName(ctx, uri) ?: newName
                        jobs.values.firstOrNull { it.savedUri == uri }?.fileName = actual
                        mapOf("ok" to true, "uri" to uri.toString(), "fileName" to actual)
                    } else {
                        val newUri = DocumentsContract.renameDocument(ctx.contentResolver, uri, newName)
                            ?: return mapOf("ok" to false, "reason" to "rename_failed")
                        val actual = displayName(ctx, newUri) ?: newName
                        moveRegistryEntry(ctx, uri, newUri)
                        jobs.values.firstOrNull { it.savedUri == uri }?.let {
                            it.savedUri = newUri; it.fileName = actual
                        }
                        mapOf("ok" to true, "uri" to newUri.toString(), "fileName" to actual)
                    }
                }
                else -> mapOf("ok" to false, "reason" to "not_found")
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "reason" to "rename_failed")
        }
    }

    private fun displayName(ctx: Context, uri: Uri): String? = runCatching {
        ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
    }.getOrNull()

    /** Keeps registry provenance when a rename changes the URI. */
    private fun moveRegistryEntry(ctx: Context, from: Uri, to: Uri) {
        if (from == to) return
        synchronized(registryLock) {
            val registry = registryLocked(ctx)
            val id = registry.remove(from.toString()) ?: return
            registry[to.toString()] = id
            persistRegistryLocked(ctx, registry)
        }
    }

    /** A small JPEG preview of a saved image, or null when it cannot be decoded. Capped at 160 px. */
    fun thumbnail(ctx: Context, uri: Uri): ByteArray? {
        if (!isAllowedSavedUri(ctx, uri, write = false)) return null
        var bmp: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            openForRead(ctx, uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                // Not an image: try a video frame (downloaded clips get a
                // real thumbnail instead of a generic film icon).
                val frame = videoFrame(ctx, uri) ?: return null
                val out = java.io.ByteArrayOutputStream()
                return if (frame.compress(Bitmap.CompressFormat.JPEG, 80, out)) {
                    frame.recycle(); out.toByteArray()
                } else { frame.recycle(); null }
            }
            // Sample on the larger dimension: requiring both dimensions to stay >= 160 left
            // extreme-aspect images (e.g. 100000x160) decoded at full size.
            var sample = 1
            val maxDim = maxOf(bounds.outWidth, bounds.outHeight)
            while (maxDim / (sample * 2) >= 160) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            bmp = openForRead(ctx, uri)?.use { BitmapFactory.decodeStream(it, null, opts) } ?: return null
            val decoded = bmp ?: return null
            val result = if (maxOf(decoded.width, decoded.height) > 160) {
                val scale = 160f / maxOf(decoded.width, decoded.height)
                val w = maxOf(1, (decoded.width * scale).toInt())
                val h = maxOf(1, (decoded.height * scale).toInt())
                Bitmap.createScaledBitmap(decoded, w, h, true).also { scaled = it }
            } else decoded
            val out = java.io.ByteArrayOutputStream()
            if (!result.compress(Bitmap.CompressFormat.JPEG, 80, out)) return null
            out.toByteArray()
        } catch (e: Throwable) {
            null
        } finally {
            if (scaled != null && scaled !== bmp) scaled?.recycle()
            bmp?.recycle()
        }
    }


    private fun videoFrame(ctx: Context, uri: Uri): Bitmap? {
        val retriever = android.media.MediaMetadataRetriever()
        return try {
            when (uri.scheme) {
                "content" -> retriever.setDataSource(ctx, uri)
                "file" -> retriever.setDataSource(uri.path)
                else -> return null
            }
            val frame = retriever.getFrameAtTime(1_000_000, android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.frameAtTime ?: return null
            if (maxOf(frame.width, frame.height) > 160) {
                val scale = 160f / maxOf(frame.width, frame.height)
                Bitmap.createScaledBitmap(
                    frame,
                    maxOf(1, (frame.width * scale).toInt()),
                    maxOf(1, (frame.height * scale).toInt()),
                    true,
                ).also { if (it !== frame) frame.recycle() }
            } else frame
        } catch (e: Throwable) {
            null
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun openForRead(ctx: Context, uri: Uri): InputStream? = when (uri.scheme) {
        "content" -> ctx.contentResolver.openInputStream(uri)
        "file" -> uri.path?.let { File(it).inputStream() }
        else -> null
    }

    private fun start(ctx: Context, job: Job) {
        synchronized(queueLock) {
            if (job.id in activeJobIds || job.id in queuedJobIds) return
            if (activeJobIds.size >= MAX_ACTIVE_JOBS) {
                // Queued, not started: promoted in arrival order as slots free up.
                queuedJobIds.addLast(job.id)
                return
            }
            activeJobIds.add(job.id)
        }
        if (!job.running.compareAndSet(false, true)) {
            synchronized(queueLock) { activeJobIds.remove(job.id) }
            promoteQueued(ctx)
            return
        }
        Thread({
            try {
                run(ctx, job)
            } catch (t: Throwable) {
                if (!job.cancelled.get() && job.status != "done") {
                    markFailed(job, t.message ?: t.javaClass.simpleName)
                }
            } finally {
                // A cancel that raced a running worker leaves no staging file behind.
                if (job.cancelled.get()) job.staging?.delete()
                if (job.cancelled.get()) job.staging?.let { File(it.absolutePath + ".clean").delete() }
                job.running.set(false)
                synchronized(queueLock) { activeJobIds.remove(job.id) }
                // A resume that raced with the end of this run must not leave the job stuck in "paused".
                if (job.status == "paused" && !job.paused.get() && !job.cancelled.get()) start(ctx, job)
                promoteQueued(ctx)
            }
        }, "oxide-dl-${job.id}").start()
    }

    /** Starts queued jobs while a concurrency slot is free, skipping cancelled/evicted ones. */
    private fun promoteQueued(ctx: Context) {
        while (true) {
            val next = synchronized(queueLock) {
                if (activeJobIds.size >= MAX_ACTIVE_JOBS) return
                var candidate: Job? = null
                while (queuedJobIds.isNotEmpty()) {
                    val queued = jobs[queuedJobIds.removeFirst()]
                    if (queued != null && !queued.cancelled.get() &&
                        queued.status != "done" && queued.status != "failed"
                    ) {
                        candidate = queued
                        break
                    }
                }
                candidate
            } ?: return
            start(ctx, next)
        }
    }

    /**
     * Removes every file left in the staging folder. Called at startup, before any download runs,
     * so a partial file from an earlier run (a crash or a kill) does not stay on disk.
     */
    fun sweepStaging(ctx: Context) {
        // A quarantined file lives in staging: sweeping (startup, burn)
        // destroys it, so fail those jobs closed instead of leaving a
        // held card whose file is gone.
        for (job in jobs.values) {
            if (job.status == "quarantined") {
                synchronized(job) {
                    if (job.status == "quarantined") {
                        job.quarantineFile = null
                        job.vtApiKey = null
                        markFailed(job, "quarantine_declined")
                    }
                }
            }
        }
        runCatching { File(ctx.filesDir, "downloads_staging").deleteRecursively() }
    }

    /**
     * Throws "not_enough_storage" when a known [total] cannot fit: staging and
     * the export copy coexist, so roughly 2x the size plus the reserve must be
     * free. Unknown totals are bounded during the write instead (writeLoop).
     */
    private fun checkStorageFor(ctx: Context, total: Long) {
        if (total <= 0) return
        val free = runCatching { StatFs(ctx.filesDir.absolutePath).availableBytes }.getOrNull() ?: return
        if (total > (free - STORAGE_RESERVE_BYTES) / 2) throw IOException("not_enough_storage")
    }

    private fun needsWifi(job: Job): Boolean =
        job.wifiOnly && (job.total > LARGE_BYTES || job.total < 0)

    /**
     * Parks while definitely offline (validated check), keeping staging and
     * segment positions so partial bytes resume. Unknown state proceeds.
     * False when cancelled/paused while waiting.
     */
    private fun waitForConnectionIfNeeded(ctx: Context, job: Job): Boolean {
        if (Connectivity.online(ctx) != false) return !job.cancelled.get()
        job.status = "waiting_connection"
        job.error = null
        while (Connectivity.online(ctx) == false) {
            if (job.cancelled.get()) return false
            if (job.paused.get()) { job.status = "paused"; return false }
            Thread.sleep(3000)
        }
        if (job.cancelled.get()) return false
        if (job.paused.get()) { job.status = "paused"; return false }
        job.status = "running"
        return true
    }

    /** Waits for Wi-Fi when the guard applies. False when cancelled while waiting. */
    private fun waitForWifiIfNeeded(ctx: Context, job: Job): Boolean {
        if (!needsWifi(job) || isWifi(ctx)) return !job.cancelled.get()
        job.status = "waiting_wifi"
        while (!isWifi(ctx)) {
            if (job.cancelled.get()) return false
            Thread.sleep(3000)
        }
        if (job.cancelled.get()) return false
        job.status = "running"
        return true
    }

    private fun run(ctx: Context, job: Job) {
        // A cancelled job creates no staging file and no folder, so a cancel cannot race a new file.
        if (job.cancelled.get()) return
        if (job.proxy == null && job.viaTor) {
            markFailed(job, "tor_not_connected")
            return
        }
        // Re-check at transfer start, so a job enqueued just before Tor
        // started (or a validator restart) cannot probe/fetch direct during Tor.
        // A paused job never reaches here while refused: resume() keeps it paused.
        startRefusal(job)?.let { refusal ->
            markFailed(job, refusal)
            return
        }
        val staging = File(File(ctx.filesDir, "downloads_staging").apply { mkdirs() }, "${job.id}-${job.fileName}")
        job.staging = staging
        if (job.cancelled.get()) return

        if (!waitForConnectionIfNeeded(ctx, job)) return
        if (job.segments.isEmpty()) {
            var probe: Probe
            while (true) {
                try { probe = probe(job); break } catch (e: Throwable) {
                    if (job.cancelled.get()) return
                    // Went offline during probe: park, don't fail terminally.
                    if (Connectivity.online(ctx) == false) {
                        if (!waitForConnectionIfNeeded(ctx, job)) return
                        continue
                    }
                    throw e
                }
            }
            // Refuse before pre-sizing staging when the file (plus its export
            // copy and the reserve) cannot fit in the free space.
            checkStorageFor(ctx, probe.total)
            job.total = probe.total
            job.resumable = probe.ranges && probe.total > 0
            job.etag = probe.etag
            job.lastModified = probe.lastModified
            job.segments = plan(probe, job.parallel)
            if (job.cancelled.get()) return // checked again just before the file is created or extended
            RandomAccessFile(staging, "rw").use { raf ->
                raf.setLength(if (probe.total > 0) probe.total else 0)
            }
            if (job.cancelled.get()) {
                staging.delete()
                return
            }
        }

        // Also on resume: a large (or unknown-size) Wi-Fi-only job must not resume on mobile data.
        if (!waitForWifiIfNeeded(ctx, job)) return

        job.status = "running"
        var failures = 0
        var retryRounds = 0
        while (true) {
            if (job.cancelled.get()) return
            if (job.paused.get()) {
                job.error = null
                job.status = "paused"
                return
            }
            // Each round starts clean: an error from an earlier round (or from before a pause)
            // must not fail a run whose segments all complete.
            job.error = null
            val downloadedBefore = job.downloaded.get()
            val workers = job.segments.filter { !it.done() }.map { seg ->
                Thread({
                    try { copySegment(ctx, job, seg, staging) } catch (e: Throwable) {
                        synchronized(job) {
                            if (job.error == null) {
                                job.error = e.message?.takeIf { it.isNotBlank() } ?: e.javaClass.simpleName
                            }
                        }
                    }
                }, "oxide-seg-${job.id}").apply { start() }
            }
            workers.forEach { it.join() }

            if (job.cancelled.get()) return
            if (job.paused.get()) {
                job.error = null
                job.status = "paused"
                return
            }
            val error = job.error
            if (error == null) {
                if (job.segments.all { it.done() }) break
                // Workers returned without finishing and without an error. Retry a bounded
                // number of times rather than exporting a partial file or spinning forever.
                failures++
                if (failures > 3) {
                    markFailed(job, "incomplete_download")
                    staging.delete()
                    return
                }
                resetNonResumable(job, staging)
                if (!sleepBeforeRetry(job, failures)) return
                if (!waitForWifiIfNeeded(ctx, job)) return
                continue
            }
            if (error == "tor_active_direct_blocked") {
                // Direct transfer aborted because Tor started: keep staging, pause resumable.
                job.error = null
                job.status = "paused"
                return
            }
            if (error == "wifi_lost") {
                // Wi-Fi dropped mid-transfer. Wait for it, then continue: ranged segments resume
                // from their position, a non-ranged download restarts from byte zero.
                if (!waitForWifiIfNeeded(ctx, job)) return
                job.status = "running"
                resetNonResumable(job, staging)
                continue
            }
            if (isRetryable(error) && Connectivity.online(ctx) == false) {
                // Long offline: park with partial bytes kept, no failure
                // counting and no staging deletion. Ranged segments resume
                // in place; non-ranged rewound only after reconnect.
                if (!waitForConnectionIfNeeded(ctx, job)) return
                job.status = "running"
                job.error = null
                resetNonResumable(job, staging)
                if (!waitForWifiIfNeeded(ctx, job)) return
                continue
            }
            if (error == "validator_changed" && !job.validatorRestarted) {
                // The object changed since the probe. Discard the partial bytes and start over
                // once against the new object instead of splicing two versions together.
                job.validatorRestarted = true
                job.segments = emptyList()
                job.downloaded.set(0)
                job.total = -1
                job.resumable = false
                job.etag = null
                job.lastModified = null
                job.error = null
                staging.delete()
                return run(ctx, job)
            }
            if (!isRetryable(error)) {
                markFailed(job, error)
                staging.delete()
                return
            }
            // A ranged download that made progress can keep resuming from where it stopped;
            // anything else gets a bounded number of retries. Total rounds are capped too, so
            // a server drip-feeding a byte per connection cannot loop forever.
            retryRounds++
            if (retryRounds > 100) {
                markFailed(job, error)
                staging.delete()
                return
            }
            val madeProgress = job.downloaded.get() > downloadedBefore
            if (!(madeProgress && job.resumable)) {
                failures++
                if (failures > 3) {
                    markFailed(job, error)
                    staging.delete()
                    return
                }
            }
            resetNonResumable(job, staging)
            if (!sleepBeforeRetry(job, failures)) return
            if (!waitForWifiIfNeeded(ctx, job)) return
        }

        // Final integrity check before anything is saved: every segment complete, and for a
        // known size the staging file is exactly that size with no zero-filled holes.
        val segmentBytes = job.segments.sumOf { it.pos - it.start }
        val complete = job.segments.all { it.done() } &&
            (job.total <= 0 || (segmentBytes == job.total && staging.length() == job.total))
        if (!complete) {
            markFailed(job, "incomplete_download")
            staging.delete()
            return
        }
        if (job.cancelled.get()) {
            staging.delete()
            return
        }

        if (job.stripExif && isImage(job.fileName)) {
            val stripped = try {
                stripMetadata(staging, job.fileName)
            } catch (e: Throwable) {
                if (job.cancelled.get()) {
                    staging.delete()
                    return
                }
                markFailed(job, "exif_strip_failed")
                staging.delete()
                return
            }
            staging.delete()
            if (job.cancelled.get()) {
                stripped.delete()
                return
            }
            if (!stripped.exists()) {
                markFailed(job, "exif_strip_failed")
                return
            }
            return finishOrQuarantine(ctx, job, stripped)
        }
        finishOrQuarantine(ctx, job, staging)
    }

    /**
     * A non-ranged download cannot resume mid-body: rewinding is the only way to retry it
     * without writing a fresh body at a stale offset. Ranged segments keep their position.
     */
    private fun resetNonResumable(job: Job, staging: File) {
        if (job.resumable) return
        for (seg in job.segments) {
            seg.pos = seg.start
            seg.eof = false
        }
        job.downloaded.set(0)
        runCatching {
            RandomAccessFile(staging, "rw").use { raf ->
                raf.setLength(if (job.total > 0) job.total else 0)
            }
        }
    }

    /** Interruptible retry backoff. False when cancelled while sleeping. */
    private fun sleepBeforeRetry(job: Job, failures: Int): Boolean {
        var remainingMs = 1000L * maxOf(1, failures)
        while (remainingMs > 0) {
            if (job.cancelled.get()) return false
            if (job.paused.get()) return true
            val step = minOf(250L, remainingMs)
            Thread.sleep(step)
            remainingMs -= step
        }
        return !job.cancelled.get()
    }

    private fun isRetryable(error: String): Boolean = when {
        error == "truncated_download" || error == "incomplete_download" -> true
        error == "content_length_mismatch" -> true
        error.startsWith("http_") -> {
            val code = error.removePrefix("http_").toIntOrNull() ?: return true
            code == 408 || code == 429 || code >= 500
        }
        // Deterministic protocol/validator failures will not fix themselves on a retry.
        error in setOf(
            "range_unsupported", "content_range_mismatch", "validator_changed",
            "unexpected_extra_bytes", "https_downgrade", "not_enough_storage",
            "onion_requires_tor", "private_redirect_blocked", "too_many_redirects",
            "unsupported_scheme", "too_many_downloads"
        ) -> false
        else -> true // network/IO failures: UnknownHost, timeouts, resets, …
    }

    /**
     * VirusTotal quarantine gate between a completed staging file and
     * [finishTo]'s export. Without a key (check off / no key / Tor) this
     * is exactly the old path. With one, the file stays in app-private
     * staging — nothing reaches the save folder, a SAF tree, or a picked
     * document (which export would truncate) — until the verdict:
     * clean exports, malicious is deleted and failed, and
     * unknown/suspicious/error is held for explicit user consent.
     */
    private fun finishOrQuarantine(ctx: Context, job: Job, file: File) {
        val apiKey = job.vtApiKey
        if (apiKey.isNullOrBlank() || job.viaTor || job.proxy != null) {
            job.vtApiKey = null
            finishTo(ctx, job, file)
            return
        }
        if (job.cancelled.get()) {
            job.vtApiKey = null
            file.delete()
            job.status = "cancelled"
            return
        }
        job.quarantineFile = file
        job.vtVerdict = "checking"
        job.status = "quarantined"
        val verdict = try {
            val hash = sha256File(file)
            if (hash == null) VtCheck("error", 0, 0) else vtLookupHash(hash, apiKey)
        } catch (_: Throwable) {
            VtCheck("error", 0, 0)
        } finally {
            // The key's job is done; do not retain it on a held/terminal job.
            job.vtApiKey = null
        }
        job.vtMalicious = verdict.malicious
        job.vtSuspicious = verdict.suspicious
        var releaseNow = false
        synchronized(job) {
            if (job.cancelled.get()) {
                file.delete()
                job.quarantineFile = null
                job.status = "cancelled"
                return
            }
            if (job.status == "failed") {
                // Staging was swept (burn) during the check: stay failed.
                file.delete()
                job.quarantineFile = null
                return
            }
            job.vtVerdict = verdict.name
            when (verdict.name) {
                "clean" -> {
                    job.quarantineFile = null
                    job.status = "running"
                    releaseNow = true
                }
                "malicious" -> {
                    file.delete()
                    job.quarantineFile = null
                    markFailed(job, "virustotal_malicious")
                    runCatching { DownloadNotifier.attention(ctx, job.id, job.fileName, blocked = true) }
                }
                else -> {
                    // unknown / suspicious / error: held for consent. Not
                    // terminal, so it is never evicted or acked away.
                    job.status = "quarantined"
                    runCatching { DownloadNotifier.attention(ctx, job.id, job.fileName, blocked = false) }
                }
            }
        }
        // Outside the lock, on this worker thread: finishTo re-checks
        // cancellation (a cancel during export deletes the export) and
        // owns deleting [file].
        if (releaseNow) finishTo(ctx, job, file)
    }

    private class VtCheck(val name: String, val malicious: Int, val suspicious: Int)

    private fun sha256File(file: File): String? = try {
        val digest = java.security.MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                if (n == 0) continue
                digest.update(buf, 0, n)
            }
        }
        digest.digest().joinToString("") { "%02x".format(it) }
    } catch (_: Throwable) {
        null
    }

    /**
     * Hash-only VirusTotal lookup: GET /api/v3/files/{sha256}. The file
     * itself is never uploaded. Direct connection only (quarantine never
     * applies to Tor jobs), redirects refused so the API key cannot be
     * carried to another host, and refused outright while Tor is active
     * so the check cannot correlate a Tor session with the real IP —
     * that surfaces as "error" and the file is held for consent instead.
     * Thresholds mirror Dart's vtVerdictFromStats.
     */
    private fun vtLookupHash(sha256: String, apiKey: String): VtCheck {
        if (TorRouteExtension.isTorActive()) return VtCheck("error", 0, 0)
        var conn: HttpURLConnection? = null
        return try {
            conn = URL("https://www.virustotal.com/api/v3/files/$sha256")
                .openConnection(Proxy.NO_PROXY) as HttpURLConnection
            conn.connectTimeout = 15_000
            conn.readTimeout = 20_000
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("x-apikey", apiKey)
            conn.setRequestProperty("accept", "application/json")
            when (conn.responseCode) {
                404 -> VtCheck("unknown", 0, 0)
                200 -> {
                    val body = conn.inputStream.use { input ->
                        val out = java.io.ByteArrayOutputStream()
                        val buf = ByteArray(16 * 1024)
                        while (out.size() <= 1024 * 1024) {
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                        }
                        out.toString("UTF-8")
                    }
                    val stats = org.json.JSONObject(body)
                        .optJSONObject("data")
                        ?.optJSONObject("attributes")
                        ?.optJSONObject("last_analysis_stats")
                        ?: return VtCheck("error", 0, 0)
                    val malicious = stats.optInt("malicious", 0)
                    val suspicious = stats.optInt("suspicious", 0)
                    when {
                        malicious >= 3 -> VtCheck("malicious", malicious, suspicious)
                        malicious > 0 || suspicious > 0 ->
                            VtCheck("suspicious", malicious, suspicious)
                        else -> VtCheck("clean", malicious, suspicious)
                    }
                }
                else -> VtCheck("error", 0, 0)
            }
        } catch (_: Throwable) {
            VtCheck("error", 0, 0)
        } finally {
            conn?.disconnect()
        }
    }

    /**
     * User consented to save a held download. Only an unknown /
     * suspicious / unverified verdict can be released — a malicious file
     * is already deleted, and a still-checking job cannot be waved
     * through. Export runs on a worker thread; the job then finishes
     * exactly like a normal download (done + savedUri + notification).
     */
    fun releaseQuarantine(ctx: Context, id: Long): Boolean {
        val job = jobs[id] ?: return false
        val file: File
        synchronized(job) {
            if (job.status != "quarantined") return false
            if (job.vtVerdict !in setOf("unknown", "suspicious", "error")) return false
            file = job.quarantineFile ?: return false
            if (!file.exists()) {
                job.quarantineFile = null
                markFailed(job, "save_failed")
                return false
            }
            job.quarantineFile = null
            job.status = "running"
        }
        val appCtx = ctx.applicationContext
        Thread({
            job.running.set(true)
            try {
                finishTo(appCtx, job, file)
            } finally {
                job.running.set(false)
            }
        }, "oxide-dl-release-${job.id}").start()
        return true
    }

    /** User refused a held download: delete the staged file, save nothing. */
    fun discardQuarantine(id: Long): Boolean {
        val job = jobs[id] ?: return false
        synchronized(job) {
            if (job.status != "quarantined") return false
            if (job.vtVerdict !in setOf("unknown", "suspicious", "error")) return false
            job.quarantineFile?.delete()
            job.quarantineFile = null
            job.vtApiKey = null
            markFailed(job, "quarantine_declined")
        }
        return true
    }

    private fun finishTo(ctx: Context, job: Job, file: File) {
        if (job.cancelled.get()) {
            file.delete()
            job.status = "cancelled"
            return
        }
        val saved = try {
            export(ctx, job, file)
        } catch (e: Throwable) {
            // export() has already removed any partial target it created (or restored the
            // picked document it was overwriting).
            job.savedUri = null
            if (job.cancelled.get()) job.status = "cancelled" else markFailed(job, "save_failed")
            return
        } finally {
            file.delete()
        }
        synchronized(job) {
            if (job.cancelled.get()) {
                // Cancel landed during export: the file must not stay saved, and no
                // "done" notification may fire for it.
                deleteExported(ctx, job.savedUri)
                job.savedUri = null
                job.savedTo = null
                job.status = "cancelled"
                return
            }
            job.savedTo = saved
            job.status = "done"
            job.terminalAtMs = System.currentTimeMillis()
            // Persist per-file provenance before Dart can ack-evict the job.
            registerSavedUri(ctx, job)
            // A notification failure must never turn a finished download into a failed one.
            runCatching { DownloadNotifier.done(ctx, job.id, job.fileName, job.savedUri) }
        }
    }

    /** Deletes a target this engine just created, without the saved-URI provenance check. */
    private fun deleteExported(ctx: Context, uri: Uri?) {
        if (uri == null) return
        runCatching {
            when (uri.scheme) {
                "content" -> ctx.contentResolver.delete(uri, null, null)
                "file" -> uri.path?.let { File(it).delete() }
            }
        }
    }

    private fun plan(probe: Probe, parallel: Boolean): List<Seg> =
        SegmentPlanner.plan(probe.total, probe.ranges, parallel).map { Seg(it.first, it.second) }

    /**
     * Validates one download URL (the initial URL or a redirect hop) with the
     * same rules as [startRefusal], plus, for redirect hops of a direct job,
     * private/loopback blocking: a public server must not bounce the device
     * into its LAN. A hop back to the exact host:port the user started from
     * is allowed, so a LAN download the user asked for still works. Through
     * the Tor proxy nothing is resolved locally and .onion hops are fine.
     */
    private fun validateHop(job: Job, url: String, isRedirect: Boolean) {
        val uri = try {
            java.net.URI(url.trim())
        } catch (_: Throwable) {
            throw IOException("unsupported_scheme")
        }
        val scheme = uri.scheme?.lowercase()
        val host = uri.host?.lowercase()?.trimEnd('.')
        if ((scheme != "http" && scheme != "https") || host.isNullOrEmpty()) {
            throw IOException("unsupported_scheme")
        }
        if (job.url.startsWith("https://", ignoreCase = true) && scheme == "http") {
            throw IOException("https_downgrade")
        }
        if (job.proxy == null && host.endsWith(".onion")) throw IOException("onion_requires_tor")
        if (job.proxy == null && TorRouteExtension.isTorActive()) {
            throw IOException("tor_active_direct_blocked")
        }
        if (isRedirect && job.proxy == null) {
            val origin = runCatching { java.net.URI(job.url.trim()) }.getOrNull()
            val originHost = origin?.host?.lowercase()?.trimEnd('.')
            fun effectivePort(u: java.net.URI): Int =
                if (u.port != -1) u.port else if (u.scheme?.lowercase() == "https") 443 else 80
            val sameOrigin = origin != null && host == originHost &&
                effectivePort(uri) == effectivePort(origin)
            if (!sameOrigin && isPrivateDownloadHost(host)) {
                throw IOException("private_redirect_blocked")
            }
        }
    }

    /** True for a literal private/loopback host, or a name resolving to one (direct jobs only). */
    private fun isPrivateDownloadHost(host: String): Boolean {
        if (FilterDownloader.isPrivateHost(host)) return true
        val addresses = try {
            java.net.InetAddress.getAllByName(host)
        } catch (_: Throwable) {
            return true // unresolvable here would fail the connect anyway; fail closed
        }
        if (addresses.isEmpty()) return true
        return addresses.any { FilterDownloader.isPrivateHost(it.hostAddress ?: "") }
    }

    /**
     * Opens [job]'s URL following redirects manually (bounded hops), validating
     * every hop with [validateHop] before connecting to it. Automatic redirect
     * following would re-check nothing: an .onion, LAN or Tor-active target
     * would be fetched (and DNS-resolved) direct. [configure] sets method and
     * headers on each hop's connection. The returned connection is connected;
     * the caller owns disconnecting it.
     */
    private fun openFollowingRedirects(
        job: Job,
        configure: (HttpURLConnection) -> Unit,
    ): HttpURLConnection {
        var current = job.url
        var hops = 0
        while (true) {
            validateHop(job, current, isRedirect = hops > 0)
            val conn = (URL(current).openConnection(job.proxy ?: Proxy.NO_PROXY) as HttpURLConnection).apply {
                connectTimeout = 15000
                readTimeout = 30000
                instanceFollowRedirects = false
                configure(this)
            }
            try {
                conn.connect()
                val code = conn.responseCode
                if (code !in setOf(301, 302, 303, 307, 308)) return conn
                val location = conn.getHeaderField("Location")
                conn.disconnect()
                if (location.isNullOrBlank() || hops >= MAX_REDIRECTS) {
                    throw IOException("too_many_redirects")
                }
                current = try {
                    URL(URL(current), location).toString()
                } catch (_: Throwable) {
                    throw IOException("unsupported_scheme")
                }
                hops++
            } catch (e: Throwable) {
                conn.disconnect()
                throw e
            }
        }
    }

    /** Rejects a redirect chain that ended on plain http for an https download, or off http(s). */
    private fun checkNoDowngrade(originalUrl: String, conn: HttpURLConnection) {
        val finalProtocol = conn.url.protocol.lowercase()
        if (finalProtocol != "http" && finalProtocol != "https") {
            throw IOException("unsupported_scheme")
        }
        if (originalUrl.startsWith("https://", ignoreCase = true) && finalProtocol == "http") {
            throw IOException("https_downgrade")
        }
    }

    private fun copySegment(ctx: Context, job: Job, seg: Seg, file: File) {
        if (seg.done() || job.paused.get() || job.cancelled.get()) return
        if (needsWifi(job) && !isWifi(ctx)) throw IOException("wifi_lost")
        val startPos = seg.pos
        var sentValidator = false
        val conn = openFollowingRedirects(job) { c ->
            c.requestMethod = "GET"
            if (job.resumable) {
                c.setRequestProperty("Range", "bytes=${seg.pos}-${seg.end}")
                // If-Range: if the object changed since the probe, the server must send the
                // whole new body (200) instead of a range of it, which is rejected below.
                // Weak ETags must not be used as an If-Range validator.
                val validator = job.etag?.takeUnless { it.startsWith("W/") } ?: job.lastModified
                if (validator != null) {
                    c.setRequestProperty("If-Range", validator)
                    sentValidator = true
                }
            }
        }
        try {
            checkNoDowngrade(job.url, conn)
            val code = conn.responseCode
            if (job.resumable) {
                // 200 to a ranged request: with If-Range it means the object changed; without
                // a validator it means the server stopped honoring ranges. Either way the
                // full body must not be written at a segment offset.
                if (code == 200) {
                    throw IOException(if (sentValidator) "validator_changed" else "range_unsupported")
                }
                if (code != 206) throw IOException("http_$code")
                validateContentRange(conn.getHeaderField("Content-Range"), seg, job.total)
            } else {
                // Only a plain 200 is the file. 204/3xx/other 2xx bodies are redirect stubs or
                // error pages, not the download.
                if (code != 200) throw IOException("http_$code")
            }
            val responseEtag = conn.getHeaderField("ETag")
            if (job.etag != null && responseEtag != null && responseEtag != job.etag) {
                throw IOException("validator_changed")
            }
            val contentLength = conn.contentLengthLong
            val expected = if (seg.end >= 0) seg.end - startPos + 1 else contentLength
            if (seg.end >= 0 && contentLength >= 0 && contentLength != expected) {
                throw IOException("content_length_mismatch")
            }
            if (seg.end < 0 && contentLength >= 0 && job.total < 0) {
                checkStorageFor(ctx, startPos + contentLength)
                job.total = startPos + contentLength
            }
            conn.inputStream.use { input -> writeLoop(ctx, job, seg, file, input, expected) }
        } finally {
            conn.disconnect()
        }
    }

    /** The 206 must be exactly the range that was asked for, of the object that was probed. */
    private fun validateContentRange(header: String?, seg: Seg, total: Long) {
        val match = header?.trim()?.let { CONTENT_RANGE.matchEntire(it) }
            ?: throw IOException("content_range_mismatch")
        val start = match.groupValues[1].toLongOrNull() ?: throw IOException("content_range_mismatch")
        val end = match.groupValues[2].toLongOrNull() ?: throw IOException("content_range_mismatch")
        val rangeTotal = match.groupValues[3].toLongOrNull() // null when the server sends "*"
        if (start != seg.pos || end != seg.end) throw IOException("content_range_mismatch")
        if (rangeTotal != null && total > 0 && rangeTotal != total) {
            throw IOException("validator_changed")
        }
    }

    private val CONTENT_RANGE = Regex("""bytes (\d+)-(\d+)/(\d+|\*)""")

    private fun writeLoop(
        ctx: Context,
        job: Job,
        seg: Seg,
        file: File,
        input: InputStream,
        expectedBytes: Long
    ) {
        val buf = ByteArray(64 * 1024)
        var received = 0L
        var lastWifiCheckMs = System.currentTimeMillis()
        var lastStorageCheckBytes = 0L
        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(seg.pos)
            while (true) {
                if (job.paused.get() || job.cancelled.get()) return
                val now = System.currentTimeMillis()
                if (now - lastWifiCheckMs >= 2000 || received - lastStorageCheckBytes >= 16L * 1024 * 1024) {
                    lastWifiCheckMs = now
                    lastStorageCheckBytes = received
                    // Integration: Tor starting mid-transfer aborts a direct download
                    // into paused (resumable after Tor off) instead of leaking direct traffic.
                    if (job.proxy == null && TorRouteExtension.isTorActive()) {
                        throw IOException("tor_active_direct_blocked")
                    }
                    if (needsWifi(job) && !isWifi(ctx)) throw IOException("wifi_lost")
                    // Storage bound, checked as bytes land (the only bound an
                    // unknown-size body has): free space must still cover the
                    // export copy of everything downloaded so far, plus the
                    // reserve. Aborting keeps the device usable instead of
                    // writing until the disk is full.
                    val free = runCatching {
                        StatFs(file.parentFile?.absolutePath ?: ctx.filesDir.absolutePath).availableBytes
                    }.getOrNull()
                    val exportCopy = if (job.total > 0) job.total else job.downloaded.get()
                    if (free != null && free < STORAGE_RESERVE_BYTES + exportCopy) {
                        throw IOException("not_enough_storage")
                    }
                }
                val limit = if (seg.end >= 0) minOf(buf.size.toLong(), seg.end - seg.pos + 1).toInt() else buf.size
                if (limit <= 0) {
                    // Segment full. One more byte means the body is longer than the probed
                    // object: the file changed under us, so do not silently truncate it.
                    if (input.read() >= 0) throw IOException("unexpected_extra_bytes")
                    return
                }
                val n = input.read(buf, 0, limit)
                if (n < 0) {
                    // Premature EOF is a truncated download, not a finished segment. Only an
                    // unknown-size body with no promised length ends legitimately at EOF.
                    if (seg.end >= 0 && seg.pos <= seg.end) throw IOException("truncated_download")
                    if (expectedBytes >= 0 && received < expectedBytes) {
                        throw IOException("truncated_download")
                    }
                    seg.eof = true
                    return
                }
                if (n == 0) continue
                raf.write(buf, 0, n)
                seg.pos += n
                received += n
                job.downloaded.addAndGet(n.toLong())
            }
        }
    }

    private fun probe(job: Job): Probe {
        val url = job.url
        val head = openFollowingRedirects(job) { it.requestMethod = "HEAD"; it.readTimeout = 15000 }
        try {
            checkNoDowngrade(url, head)
            val code = head.responseCode
            if (code == 200) {
                val total = head.contentLengthLong
                val ranges = head.getHeaderField("Accept-Ranges")?.contains("bytes", ignoreCase = true) == true
                return Probe(
                    total,
                    ranges && total > 0,
                    head.getHeaderField("ETag"),
                    head.getHeaderField("Last-Modified")
                )
            }
            // A redirect HttpURLConnection would not follow (e.g. https to http) is not a file.
            if (code in 300..399) throw IOException("http_$code")
        } finally {
            head.disconnect()
        }
        // Some servers reject HEAD. Fall back to a 1-byte ranged GET and read the total from Content-Range.
        val get = openFollowingRedirects(job) { c ->
            c.requestMethod = "GET"
            c.readTimeout = 15000
            c.setRequestProperty("Range", "bytes=0-0")
        }
        try {
            checkNoDowngrade(url, get)
            val code = get.responseCode
            if (code == 206) {
                val header = get.getHeaderField("Content-Range")?.trim()
                val match = header?.let { CONTENT_RANGE.matchEntire(it) }
                    ?: throw IOException("content_range_mismatch")
                if (match.groupValues[1] != "0" || match.groupValues[2] != "0") {
                    throw IOException("content_range_mismatch")
                }
                val total = match.groupValues[3].toLongOrNull() ?: -1L
                return Probe(
                    total,
                    total > 0,
                    get.getHeaderField("ETag"),
                    get.getHeaderField("Last-Modified")
                )
            }
            if (code != 200) throw IOException("http_$code")
            return Probe(
                get.contentLengthLong,
                false,
                get.getHeaderField("ETag"),
                get.getHeaderField("Last-Modified")
            )
        } finally {
            get.disconnect()
        }
    }

    fun isWifi(ctx: Context): Boolean {
        val cm = ctx.getSystemService(ConnectivityManager::class.java) ?: return false
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }

    private fun isImage(name: String): Boolean {
        val ext = name.substringAfterLast('.', "").lowercase()
        return ext == "jpg" || ext == "jpeg" || ext == "png" || ext == "webp"
    }

    /** Re-encodes the image without metadata, applying EXIF orientation first so the pixels stay upright. */
    private fun stripMetadata(src: File, name: String): File {
        require(src.length() <= MAX_BYTES_FOR_STRIP) { "too_large_to_strip" }
        // Re-encoding keeps one frame; for an animated image that silently destroys the
        // animation, so fail closed instead.
        require(!isAnimated(src, name)) { "animated_image" }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(src.absolutePath, bounds)
        val w = bounds.outWidth
        val h = bounds.outHeight
        require(w > 0 && h > 0) { "decode_failed" }
        // Bound decoded RGBA allocation to prevent OOM on decompression bombs: images over the
        // pixel ceiling are decoded downsampled (power-of-two) to fit it.
        var sample = 1
        while (w.toLong() * h.toLong() / (sample.toLong() * sample.toLong()) > MAX_STRIP_PIXELS) {
            sample *= 2
        }
        val orientation = runCatching {
            ExifInterface(src.absolutePath).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)
        var decoded: Bitmap? = BitmapFactory.decodeFile(
            src.absolutePath,
            BitmapFactory.Options().apply { inSampleSize = sample }
        ) ?: throw IOException("decode_failed")
        var upright: Bitmap? = null
        val out = File(src.parentFile, src.name + ".clean")
        try {
            val matrix = Matrix()
            when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
                ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
                ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.preScale(-1f, 1f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.preScale(1f, -1f)
                // Transpose/transverse (flip + quarter turn), previously left wrongly oriented.
                ExifInterface.ORIENTATION_TRANSPOSE -> {
                    matrix.postRotate(90f)
                    matrix.postScale(-1f, 1f)
                }
                ExifInterface.ORIENTATION_TRANSVERSE -> {
                    matrix.postRotate(90f)
                    matrix.postScale(1f, -1f)
                }
            }
            val source = decoded ?: throw IOException("decode_failed")
            val resultBmp = if (matrix.isIdentity) source
                else Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
            upright = resultBmp
            if (resultBmp !== source) {
                // Free the unrotated copy before encoding to halve peak memory.
                source.recycle()
                decoded = null
            }
            val lower = name.lowercase()
            @Suppress("DEPRECATION")
            val format = when {
                lower.endsWith(".png") -> Bitmap.CompressFormat.PNG
                lower.endsWith(".webp") -> Bitmap.CompressFormat.WEBP
                else -> Bitmap.CompressFormat.JPEG
            }
            out.outputStream().use { os ->
                if (!resultBmp.compress(format, 95, os)) throw IOException("encode_failed")
            }
            return out
        } catch (e: Throwable) {
            out.delete()
            throw e
        } finally {
            if (upright != null && upright !== decoded) upright?.recycle()
            decoded?.recycle()
        }
    }

    /** True for animated PNG (acTL chunk before IDAT) or animated WebP (ANIM/ANMF chunk). */
    private fun isAnimated(src: File, name: String): Boolean {
        val ext = name.substringAfterLast('.', "").lowercase()
        return runCatching {
            RandomAccessFile(src, "r").use { raf ->
                when (ext) {
                    "png" -> {
                        val signature = ByteArray(8)
                        if (raf.read(signature) < 8) return@use false
                        if (!signature.contentEquals(
                                byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10)
                            )
                        ) return@use false
                        while (raf.filePointer + 8 <= raf.length()) {
                            val length = raf.readInt().toLong() and 0xFFFFFFFFL
                            val type = ByteArray(4)
                            raf.readFully(type)
                            val chunk = String(type, Charsets.US_ASCII)
                            if (chunk == "acTL") return@use true
                            if (chunk == "IDAT" || chunk == "IEND") return@use false
                            // Skip chunk data plus its CRC.
                            if (length > raf.length()) return@use false
                            raf.seek(raf.filePointer + length + 4)
                        }
                        false
                    }
                    "webp" -> {
                        val header = ByteArray(12)
                        if (raf.read(header) < 12) return@use false
                        if (String(header, 0, 4, Charsets.US_ASCII) != "RIFF" ||
                            String(header, 8, 4, Charsets.US_ASCII) != "WEBP"
                        ) return@use false
                        while (raf.filePointer + 8 <= raf.length()) {
                            val type = ByteArray(4)
                            raf.readFully(type)
                            val chunk = String(type, Charsets.US_ASCII)
                            if (chunk == "ANIM" || chunk == "ANMF") return@use true
                            val sizeBytes = ByteArray(4)
                            raf.readFully(sizeBytes)
                            val size = (sizeBytes[0].toLong() and 0xFF) or
                                ((sizeBytes[1].toLong() and 0xFF) shl 8) or
                                ((sizeBytes[2].toLong() and 0xFF) shl 16) or
                                ((sizeBytes[3].toLong() and 0xFF) shl 24)
                            if (size > raf.length()) return@use false
                            raf.seek(raf.filePointer + size + (size % 2))
                        }
                        false
                    }
                    else -> false
                }
            }
        }.getOrDefault(false)
    }

    /** Copies [file] to [os], aborting on cancel and verifying every byte arrived. */
    private fun copyChecked(job: Job, file: File, os: OutputStream) {
        var copied = 0L
        file.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                if (job.cancelled.get()) throw IOException("cancelled")
                val n = input.read(buf)
                if (n < 0) break
                os.write(buf, 0, n)
                copied += n
            }
        }
        os.flush()
        if (copied != file.length()) throw IOException("save_failed")
    }

    private fun export(ctx: Context, job: Job, file: File): String {
        val uri = job.destUri
        val mime = mimeFor(job.fileName)
        if (uri != null && job.destIsTree) {
            val dir = DocumentFile.fromTreeUri(ctx, uri) ?: throw IOException("tree_unavailable")
            val doc = dir.createFile(mime, job.fileName) ?: throw IOException("create_failed")
            try {
                val os = ctx.contentResolver.openOutputStream(doc.uri)
                    ?: throw IOException("open_failed")
                os.use { copyChecked(job, file, it) }
            } catch (e: Throwable) {
                // Do not leave a partial file behind in the user's folder.
                runCatching { doc.delete() }
                throw e
            }
            job.savedUri = doc.uri
            return doc.name ?: job.fileName
        }
        if (uri != null) {
            exportToDocument(ctx, job, file, uri)
            job.savedUri = uri
            return job.fileName
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, job.fileName)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Oxide")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val target = ctx.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IOException("insert_failed")
            try {
                val os = ctx.contentResolver.openOutputStream(target)
                    ?: throw IOException("open_failed")
                os.use { copyChecked(job, file, it) }
                val updated = ctx.contentResolver.update(
                    target,
                    ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) },
                    null, null
                )
                if (updated <= 0) throw IOException("save_failed")
            } catch (e: Throwable) {
                // Do not leave an invisible IS_PENDING orphan consuming space.
                runCatching { ctx.contentResolver.delete(target, null, null) }
                throw e
            }
            job.savedUri = target
            return "Downloads/Oxide/${job.fileName}"
        }
        // API 26-28: app-scoped external folder, no storage permission needed. Claim a free name
        // atomically (createNewFile) so an existing file is never overwritten or deleted by us.
        val dir = File(ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "Oxide").apply { mkdirs() }
        val dot = job.fileName.lastIndexOf('.')
        val base = if (dot > 0) job.fileName.substring(0, dot) else job.fileName
        val ext = if (dot > 0) job.fileName.substring(dot) else ""
        var dest: File? = null
        for (n in 0 until 1000) {
            val candidate = if (n == 0) File(dir, job.fileName) else File(dir, "$base ($n)$ext")
            if (candidate.createNewFile()) {
                dest = candidate
                break
            }
        }
        val target = dest ?: throw IOException("create_failed")
        try {
            target.outputStream().use { copyChecked(job, file, it) }
        } catch (e: Throwable) {
            target.delete()
            throw e
        }
        job.savedUri = Uri.fromFile(target)
        return target.absolutePath
    }

    /**
     * Writes to a single document the user picked. Opening it with "wt" truncates whatever is
     * there, so a non-empty existing document is first backed up to private staging; if the copy
     * then fails or is cancelled, the original contents are restored instead of leaving a
     * partial file where the user's file used to be. If the existing contents cannot be read
     * for backup, the export aborts before truncating anything.
     */
    private fun exportToDocument(ctx: Context, job: Job, file: File, uri: Uri) {
        val existingSize = runCatching {
            ctx.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst() && !cursor.isNull(0)) cursor.getLong(0) else null
            }
        }.getOrNull()
        val backup = File(file.parentFile, file.name + ".dest-backup")
        var backedUp = false
        try {
            if (existingSize == null || existingSize > 0) {
                val input = ctx.contentResolver.openInputStream(uri)
                    ?: throw IOException("destination_unreadable")
                input.use { stream ->
                    backup.outputStream().use { stream.copyTo(it) }
                }
                backedUp = true
            }
            val os = ctx.contentResolver.openOutputStream(uri, "wt")
                ?: throw IOException("open_failed")
            os.use { copyChecked(job, file, it) }
        } catch (e: Throwable) {
            runCatching {
                if (backedUp) {
                    ctx.contentResolver.openOutputStream(uri, "wt")?.use { os ->
                        backup.inputStream().use { it.copyTo(os) }
                    }
                } else if (existingSize == 0L) {
                    // It was empty before; leave it empty rather than partially written.
                    ctx.contentResolver.openOutputStream(uri, "wt")?.use { }
                }
            }
            throw e
        } finally {
            backup.delete()
        }
    }

    fun mimeFor(name: String): String {
        return when (name.substringAfterLast('.', "").lowercase()) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            "mp4", "m4v" -> "video/mp4"
            "webm" -> "video/webm"
            "mkv" -> "video/x-matroska"
            "mov" -> "video/quicktime"
            "avi" -> "video/x-msvideo"
            "3gp" -> "video/3gpp"
            "mp3" -> "audio/mpeg"
            "m4a" -> "audio/mp4"
            "aac" -> "audio/aac"
            "ogg", "oga" -> "audio/ogg"
            "opus" -> "audio/opus"
            "wav" -> "audio/wav"
            "flac" -> "audio/flac"
            "pdf" -> "application/pdf"
            "txt" -> "text/plain"
            "zip" -> "application/zip"
            "apk" -> "application/vnd.android.package-archive"
            else -> "application/octet-stream"
        }
    }

    /**
     * Intent to open or share a saved file. file:// URIs (API 26-28) go through the app's FileProvider,
     * which only covers Download/Oxide. Other schemes are passed as they are with read permission.
     * The URI must pass the same provenance check as delete/thumbnail/hash.
     */
    fun openIntent(ctx: Context, uri: Uri, fileName: String, share: Boolean, play: Boolean = false): Intent {
        if (!isAllowedSavedUri(ctx, uri, write = false)) throw IOException("bad_uri")
        val shared = if (uri.scheme == "file") {
            FileProvider.getUriForFile(ctx, "${ctx.packageName}.downloads", File(uri.path ?: throw IOException("bad_path")))
        } else uri
        val mime = mimeFor(fileName)
        return if (play) {
            // Play in whatever media player the user has: a chooser over
            // ACTION_VIEW with the real media MIME, so VLC/mpv/system
            // player all appear instead of silently using a default.
            Intent.createChooser(
                Intent(Intent.ACTION_VIEW).setDataAndType(shared, mime)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                "Play in media player"
            )
        } else if (share) {
            Intent.createChooser(
                Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, shared)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                null
            )
        } else {
            Intent(Intent.ACTION_VIEW).setDataAndType(shared, mime).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }

    fun safeName(raw: String): String {
        // Keep Unicode letters/digits so non-Latin file names survive instead of collapsing to
        // underscores (and colliding with each other); path separators and other punctuation go.
        val cleaned = raw.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[^\\p{L}\\p{N}._-]"), "_")
            .trim('.')
        if (cleaned.isEmpty()) return "download"
        if (cleaned.length <= 120) return cleaned
        // Truncate the base name, never the extension: "report.pdf" must not become "report.p".
        val dot = cleaned.lastIndexOf('.')
        val ext = if (dot > 0) cleaned.substring(dot + 1) else ""
        val truncated = if (ext.isNotEmpty() && ext.length <= 16) {
            cleaned.substring(0, dot).take(120 - ext.length - 1).trimEnd('.') + "." + ext
        } else {
            cleaned.take(120).trimEnd('.')
        }
        return truncated.ifEmpty { "download" }
    }
}
