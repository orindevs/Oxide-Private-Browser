package org.oxide.browser

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

/**
 * Kotlin wrapper around Brave's adblock-rust engine (MPL), built as the
 * `oxide_adblock` cdylib (android/rust, shipped in jniLibs). JNI contract
 * (org.oxide.browser.AdblockRust):
 * nativeCreate(rules): Long 0 = failure
 * nativeCreateFromSerialized(bytes): Long 0 = failure / stale cache
 * nativeSerialize(handle): ByteArray?
 * nativeFree(handle)
 * nativeCheck(handle, url, source, type): String JSON verdict, see [Verdict]
 * nativeCosmetic(handle, url): String JSON {hide,style,injectedScript,generichide,exceptions}
 * nativeHiddenSelectors(handle, classesJson, idsJson, exceptionsJson): String JSON array
 * nativeUseResources(handle, json): Boolean
 * nativeVersion(): String
 *
 * The .so may be absent (a build without the Rust step, an ABI we do not ship):
 * loading then fails soft, [isAvailable] stays false, and ShieldFilterEngine
 * keeps using the legacy Kotlin matcher. Nothing here throws across the JNI
 * boundary into request handling: every entry point fails open (null/false).
 *
 * Threading: the engine handle is swapped build-then-swap. Readers
 * (check/cosmetic/hiddenSelectors/serialize) hold the read lock for the whole
 * native call; installing a new engine takes the write lock only to publish
 * the new handle and free the old one, so a handle is never freed while a
 * request is inside it. Building the new engine happens outside the lock.
 */
object AdblockRust {

    /** One network verdict from adblock-rust. */
    data class Verdict(
        val matched: Boolean,
        val important: Boolean = false,
        /** Redirect resource (data: URL once resources are loaded), or null. */
        val redirect: String? = null,
        /** CSP directives to inject for a document load, or null. */
        val csp: String? = null,
        /** An exception rule won; the request must be allowed. */
        val exception: Boolean = false,
        /** Query parameter names a $removeparam rule strips. */
        val removeParams: List<String> = emptyList(),
        /** Full rewritten URL, when the bridge returns one instead of param names. */
        val rewrittenUrl: String? = null,
    )

    private val lock = ReentrantReadWriteLock()

    /** Current native engine handle; 0 = none installed. Guarded by [lock]. */
    private var handle: Long = 0L

    /** Fingerprint of the rules the current handle was built from, if known. */
    @Volatile
    private var currentFingerprint: String? = null

    @Volatile
    private var loadAttempted = false

    @Volatile
    private var libraryLoaded = false

    /** True when liboxide_adblock.so loaded and answered a version call. */
    val isAvailable: Boolean
        get() {
            ensureLoaded()
            return libraryLoaded
        }

    /** True when an engine built from rules is installed and answering. */
    val hasEngine: Boolean
        get() = lock.read { handle != 0L }

    private fun ensureLoaded() {
        if (loadAttempted) return
        synchronized(this) {
            if (loadAttempted) return
            loadAttempted = true
            libraryLoaded = try {
                System.loadLibrary("oxide_adblock")
                // Prove the JNI symbols resolve, not just that the file exists:
                // a stale .so with a different surface must read as unavailable
                // (legacy matcher) rather than crash on the first request.
                nativeVersion().isNotEmpty()
            } catch (_: UnsatisfiedLinkError) {
                false
            } catch (_: SecurityException) {
                false
            } catch (_: Throwable) {
                false
            }
            if (!libraryLoaded) {
                DebugLog.add("shield", "adblock-rust library unavailable; legacy matcher in use")
            }
        }
    }

    /** Engine crate version, or null when the library is unavailable. */
    fun version(): String? {
        if (!isAvailable) return null
        return try {
            nativeVersion().takeIf { it.isNotEmpty() }
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Builds a new engine from [rules] (full ABP/uBO syntax, cosmetic rules
     * included) and swaps it in. The old engine keeps answering until the new
     * one is ready. Returns false when the library is unavailable or the build
     * failed; the previous engine (if any) stays in force either way.
     */
    fun installRules(rules: String, fingerprint: String? = null): Boolean {
        if (!isAvailable) return false
        val next = try {
            nativeCreate(rules)
        } catch (_: Throwable) {
            0L
        }
        if (next == 0L) return false
        swapIn(next, fingerprint)
        return true
    }

    /** Builds from a serialized cache blob (see [serializeCurrent]) and swaps in. */
    fun installFromSerialized(bytes: ByteArray, fingerprint: String? = null): Boolean {
        if (!isAvailable || bytes.isEmpty()) return false
        val next = try {
            nativeCreateFromSerialized(bytes)
        } catch (_: Throwable) {
            0L
        }
        if (next == 0L) return false
        swapIn(next, fingerprint)
        return true
    }

    private fun swapIn(next: Long, fingerprint: String?) {
        lock.write {
            val old = handle
            handle = next
            currentFingerprint = fingerprint
            if (old != 0L && old != next) {
                try {
                    nativeFree(old)
                } catch (_: Throwable) {
                    // A failed free leaks one engine until process death; the
                    // new engine is already published, which is what matters.
                }
            }
        }
    }

    /** Drops the current engine (explicit clear only; reloads swap instead). */
    fun clear() {
        if (!isAvailable) return
        lock.write {
            val old = handle
            handle = 0L
            currentFingerprint = null
            if (old != 0L) {
                try {
                    nativeFree(old)
                } catch (_: Throwable) {
                }
            }
        }
    }

    /** Serialized form of the current engine for the on-disk cache, or null. */
    fun serializeCurrent(): ByteArray? {
        if (!isAvailable) return null
        return lock.read {
            if (handle == 0L) null
            else try {
                nativeSerialize(handle)?.takeIf { it.isNotEmpty() }
            } catch (_: Throwable) {
                null
            }
        }
    }

    /**
     * Installs an engine for [fingerprint], preferring the serialized cache in
     * filesDir/adblock_cache so startup skips re-parsing every list. The cache
     * file name carries the engine version and the rules fingerprint, so a
     * crate upgrade or a list change can never resurrect a stale engine: the
     * name simply misses, [rulesProvider] supplies the text, and the rebuilt
     * engine is serialized back atomically (temp file + rename) for next time.
     * A cache blob the engine rejects is deleted and rebuilt the same way.
     * Call off the main thread. Returns true when an engine is installed.
     */
    fun loadOrBuild(context: Context, fingerprint: String, rulesProvider: () -> String): Boolean {
        if (!isAvailable) return false
        if (hasEngine && currentFingerprint == fingerprint) return true
        val cacheFile = cacheFile(context, fingerprint)
        if (cacheFile != null && cacheFile.isFile && cacheFile.length() in 1..MAX_CACHE_BYTES) {
            val bytes = try {
                cacheFile.readBytes()
            } catch (_: Throwable) {
                null
            }
            if (bytes != null && installFromSerialized(bytes, fingerprint)) {
                pruneCache(context, keep = cacheFile)
                return true
            }
            // Rejected or unreadable cache: never try it again.
            try {
                cacheFile.delete()
            } catch (_: Throwable) {
            }
        }
        val rules = try {
            rulesProvider()
        } catch (_: Throwable) {
            return false
        }
        if (rules.isBlank() || !installRules(rules, fingerprint)) return false
        // Persist for the next cold start. Failure here only costs a re-parse.
        val blob = serializeCurrent()
        if (blob != null && cacheFile != null) {
            writeCacheAtomically(cacheFile, blob)
            pruneCache(context, keep = cacheFile)
        }
        return true
    }

    private fun cacheFile(context: Context, fingerprint: String): File? {
        val version = version()?.replace(Regex("[^A-Za-z0-9._-]"), "_") ?: return null
        val safeFingerprint = fingerprint.replace(Regex("[^A-Za-z0-9._-]"), "_")
        if (safeFingerprint.isEmpty()) return null
        val dir = File(context.filesDir, CACHE_DIR)
        return File(dir, "engine_${version}_$safeFingerprint.bin")
    }

    private fun writeCacheAtomically(dest: File, blob: ByteArray) {
        var tmp: File? = null
        try {
            dest.parentFile?.mkdirs()
            val part = File.createTempFile(dest.name + ".", ".part", dest.parentFile)
            tmp = part
            part.writeBytes(blob)
            try {
                Files.move(
                    part.toPath(), dest.toPath(),
                    StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING,
                )
            } catch (_: Exception) {
                Files.move(part.toPath(), dest.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
            tmp = null
        } catch (_: Throwable) {
            // Cache write is best-effort.
        } finally {
            tmp?.delete()
        }
    }

    /** Removes cache files for other versions/fingerprints so they cannot pile up. */
    private fun pruneCache(context: Context, keep: File) {
        try {
            File(context.filesDir, CACHE_DIR).listFiles()?.forEach { file ->
                if (file != keep && file.name.startsWith("engine_")) file.delete()
            }
        } catch (_: Throwable) {
        }
    }

    /**
     * Network check for [url] loaded from [sourceUrl] as resource [type]
     * (webRequest type names: script, image, stylesheet, xmlhttprequest,
     * sub_frame, main_frame/document..). Null when the library or engine is
     * unavailable or the verdict cannot be parsed — the caller then falls back
     * to the legacy matcher. A non-null verdict is authoritative, including
     * "not matched": exceptions the legacy matcher cannot model must win.
     */
    fun check(url: String, sourceUrl: String, type: String): Verdict? {
        if (!isAvailable) return null
        val json = lock.read {
            if (handle == 0L) null
            else try {
                nativeCheck(handle, url, sourceUrl, type)
            } catch (_: Throwable) {
                null
            }
        } ?: return null
        return parseVerdict(json)
    }

    internal fun parseVerdict(json: String): Verdict? {
        val obj = try {
            JSONObject(json)
        } catch (_: Throwable) {
            return null
        }
        // removeparam arrives as a param-name array, a single param name, a
        // rewritten URL, or a bare flag depending on the bridge build; accept
        // all of them rather than dropping the directive.
        val removeParams = ArrayList<String>()
        var rewrittenUrl: String? = null
        when (val rp = obj.opt("removeparam")) {
            is JSONArray -> for (i in 0 until rp.length()) {
                rp.optString(i).takeIf { it.isNotEmpty() }?.let { removeParams.add(it) }
            }
            is String -> if (rp.contains("://")) rewrittenUrl = rp
            else if (rp.isNotEmpty()) removeParams.add(rp)
            else -> Unit
        }
        obj.optString("rewrittenUrl").takeIf { it.contains("://") }?.let { rewrittenUrl = it }
        return Verdict(
            matched = obj.optBoolean("matched"),
            important = obj.optBoolean("important"),
            redirect = obj.optString("redirect").takeIf { it.isNotEmpty() },
            csp = obj.optString("csp").takeIf { it.isNotEmpty() },
            exception = obj.optBoolean("exception"),
            removeParams = removeParams,
            rewrittenUrl = rewrittenUrl,
        )
    }

    /**
     * Cosmetic resources JSON for [url]:
     * {hide:[selector..], style, injectedScript, generichide, exceptions:[..]}.
     * Null when unavailable; the caller fails open with no hiding.
     */
    fun cosmeticJson(url: String): String? {
        if (!isAvailable) return null
        return lock.read {
            if (handle == 0L) null
            else try {
                nativeCosmetic(handle, url)?.takeIf { it.isNotEmpty() }
            } catch (_: Throwable) {
                null
            }
        }
    }

    /**
     * Generic hide selectors for the classes/ids present on a page.
     * [classesJson]/[idsJson]/[exceptionsJson] are JSON arrays of strings.
     * Returns the bridge's JSON array text, or null when unavailable.
     */
    fun hiddenSelectorsJson(classesJson: String, idsJson: String, exceptionsJson: String): String? {
        if (!isAvailable) return null
        return lock.read {
            if (handle == 0L) null
            else try {
                nativeHiddenSelectors(handle, classesJson, idsJson, exceptionsJson)
                    ?.takeIf { it.isNotEmpty() }
            } catch (_: Throwable) {
                null
            }
        }
    }

    /** Loads scriptlet/redirect resources (uBO/Brave resources JSON). */
    fun useResources(json: String): Boolean {
        if (!isAvailable || json.isEmpty()) return false
        return lock.read {
            if (handle == 0L) false
            else try {
                nativeUseResources(handle, json)
            } catch (_: Throwable) {
                false
            }
        }
    }

    private const val CACHE_DIR = "adblock_cache"
    private const val MAX_CACHE_BYTES = 256L * 1024 * 1024

    // JNI surface (oxide_adblock cdylib). Names are part of the contract with
    // the Rust crate and are pinned in proguard-rules.pro.
    private external fun nativeCreate(rules: String): Long
    private external fun nativeCreateFromSerialized(bytes: ByteArray): Long
    private external fun nativeSerialize(handle: Long): ByteArray?
    private external fun nativeFree(handle: Long)
    private external fun nativeCheck(handle: Long, url: String, source: String, type: String): String?
    private external fun nativeCosmetic(handle: Long, url: String): String?
    private external fun nativeHiddenSelectors(
        handle: Long,
        classesJson: String,
        idsJson: String,
        exceptionsJson: String,
    ): String?
    private external fun nativeUseResources(handle: Long, json: String): Boolean
    private external fun nativeVersion(): String
}
