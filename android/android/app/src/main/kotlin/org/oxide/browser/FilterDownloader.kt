package org.oxide.browser

import android.content.Context
import java.io.File
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.URL
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Locale

/**
 * Filter list download (rows).
 *
 * Runs when the user taps "Force update", once on first launch, and daily in
 * the background (FilterUpdateWorker, opt-out in Settings > Oxide Shields;
 * deferred while Tor is active). Downloads are conditional: the ETag /
 * Last-Modified of the last successful fetch is stored per list and sent as
 * If-None-Match / If-Modified-Since, so an unchanged list costs a 304.
 * HTTPS only, capped at 16 MB per list (Phishing.Database ACTIVE is ~11 MB), written to filesDir/filters. The shield engine loads a file
 * only when its name is in the enabled set that Dart sends (the Filter Lists toggles).
 */
object FilterDownloader {
    const val MAX_BYTES = 16L * 1024 * 1024
    /** Caps for one run / stored set (default catalog is ~23 lists). */
    const val MAX_ITEMS = 64
    const val MAX_TOTAL_BYTES = 128L * 1024 * 1024
    private const val TIMEOUT_MS = 20_000
    /** Redirects followed per list. Each hop is checked the same way as the first URL. */
    private const val MAX_REDIRECTS = 3
    private const val PREFS = "oxide_filters"
    private const val KEY_ENABLED = "enabled_files"
    private const val KEY_CUSTOM_RULES = "custom_rules"
    private const val KEY_DOWNLOAD_ITEMS = "download_items"
    private const val KEY_AUTO_UPDATE = "auto_update"
    private const val KEY_LAST_UPDATE_MS = "last_update_ms"
    private const val KEY_LAST_RULES = "last_update_rules"
    /** Upper bound for the custom rules text (256 KB), so a pasted file cannot exhaust memory. */
    const val MAX_CUSTOM_RULES_CHARS = 262144
    private val NAME_RE = Regex("^[a-z0-9_]{1,80}\\.txt$|^adblock_resources\\.json$")
    // Brave adblock-resources, downloaded at runtime with the lists (never
    // bundled), refreshed daily. NOTE: this file holds only Brave's own
    // extras (brave-youtube-*, de-amp..), NOT the generic scriptlets
    // (json-prune, set-constant, noop.js..) the uBlock Origin lists
    // call — Brave assembles those from uBO sources into its browser
    // component and publishes no combined file. Oxide's own scriptlets
    // (ShieldScriptletResources) are merged over this file at load.
    const val RESOURCES_URL = "https://raw.githubusercontent.com/brave/adblock-resources/master/dist/resources.json"
    const val RESOURCES_FILE = "adblock_resources.json"

    /**
     * Whether the resources file was fetched (or was already current) in
     * the most recent [download] run. The resources result is stripped
     * from the returned list so UI counts stay list-only, but a failed
     * resources fetch must not be mistaken for a complete first-launch
     * download: callers check this before recording the one-time run.
     */
    @Volatile
    var lastResourcesOk: Boolean = false
        private set

    /** Dir that holds downloaded lists. */
    fun dir(context: Context): File = File(context.filesDir, "filters")

    /** Saves the enabled file names from Dart. Returns true when the set changed. */
    fun setEnabled(context: Context, names: List<String>): Boolean {
        val clean = names.filter { NAME_RE.matches(it) }.toSortedSet()
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val old = prefs.getStringSet(KEY_ENABLED, emptySet())?.toSortedSet() ?: sortedSetOf()
        prefs.edit().putStringSet(KEY_ENABLED, clean).apply()
        // An enabled custom list downloaded under its pre-hash name is copied to
        // the new name now, so it loads before the next Force Update.
        migrateLegacyCustomFiles(context, clean)
        return old != clean
    }

    /**
     * File-name migration. Dart's customFileName is now
     * `custom_<48-char readable prefix>_<16 hex hash of the exact URL>.txt`; older versions
     * wrote `custom_<60-char readable prefix>.txt`, which collided for URLs differing only
     * in punctuation, case, or past the prefix. The hash derivation lives Dart-side
     * (lib/services/filter_lists.dart); the two helpers below mirror it exactly so the
     * native side can find the old file for a URL. Migration copies, never renames and
     * never overwrites: two URLs that shared one old file each get a copy, then update
     * independently, and a file already under the new name is always kept.
     */
    internal fun customFileName(url: String): String {
        val safe = url.lowercase(Locale.US).replace(Regex("[^a-z0-9]"), "_")
        val trimmed = if (safe.length > 48) safe.substring(0, 48) else safe
        return "custom_${trimmed}_${urlHash(url)}.txt"
    }

    /** The pre- name for [url]: 60-char readable prefix, no hash. */
    internal fun legacyCustomFileName(url: String): String {
        val safe = url.lowercase(Locale.US).replace(Regex("[^a-z0-9]"), "_")
        val trimmed = if (safe.length > 60) safe.substring(0, 60) else safe
        return "custom_$trimmed.txt"
    }

    /** FNV-1a and djb2 over the exact URL text (UTF-16 units, as Dart codeUnits), 16 hex digits. */
    private fun urlHash(url: String): String {
        var fnv = 0x811c9dc5L
        var djb = 5381L
        for (unit in url) {
            fnv = ((fnv xor unit.code.toLong()) * 0x01000193L) and 0xffffffffL
            djb = ((djb * 33) xor unit.code.toLong()) and 0xffffffffL
        }
        return fnv.toString(16).padStart(8, '0') + djb.toString(16).padStart(8, '0')
    }

    /** True for a new-style custom name (`custom_<prefix>_<16 hex>.txt`). */
    private fun isHashedCustomName(name: String): Boolean =
        name.startsWith("custom_") && name.endsWith(".txt") &&
            name.removeSuffix(".txt").takeLast(17).let {
                it.length == 17 && it[0] == '_' && it.substring(1).all { c -> c in '0'..'9' || c in 'a'..'f' }
            }

    /** Copies [legacy] to [dest] in [dir] when dest is missing. Never overwrites. True when copied. */
    private fun copyLegacy(dir: File, legacyName: String, destName: String): Boolean {
        if (legacyName == destName || !NAME_RE.matches(legacyName) || !NAME_RE.matches(destName)) return false
        val dest = File(dir, destName)
        if (dest.exists()) return false
        val legacy = File(dir, legacyName)
        if (!legacy.isFile) return false
        return try {
            dir.mkdirs()
            // No REPLACE_EXISTING: if the new file appeared meanwhile, it wins.
            Files.copy(legacy.toPath(), dest.toPath())
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Exact migration for one download item: the URL gives both names, so the old file is
     * found even when its 60-char prefix is longer than the new 48-char prefix. Called
     * before downloading, so the list is present even if the download then fails.
     */
    fun migrateLegacyCustomFile(context: Context, url: String, fileName: String) {
        if (!isHashedCustomName(fileName)) return
        if (customFileName(url) != fileName) return // not the Dart-derived name for this URL
        if (copyLegacy(dir(context), legacyCustomFileName(url), fileName)) {
            DebugLog.add("shield", "migrated 1 legacy custom filter file to its hashed name")
        }
    }

    /**
     * Name-only migration for the enabled set (filter load / setEnabled), where no URLs are
     * available. For a missing hashed name, the legacy file must start with the same
     * readable prefix; it is copied only when exactly one such legacy candidate exists and
     * it is not itself enabled, so an ambiguous prefix (several old lists) is left for the
     * exact URL-based migration on the next download instead of guessing.
     */
    fun migrateLegacyCustomFiles(context: Context, enabled: Set<String>) {
        val dir = dir(context)
        val existing = dir.list()?.toList().orEmpty()
        if (existing.isEmpty()) return
        var migrated = 0
        for (name in enabled) {
            if (!isHashedCustomName(name) || name in existing) continue
            val prefix = name.removeSuffix(".txt").dropLast(17) // "custom_<prefix>"
            val candidates = existing.filter { candidate ->
                candidate.startsWith(prefix) && candidate.endsWith(".txt") &&
                    !isHashedCustomName(candidate) && candidate !in enabled &&
                    candidate.length <= "custom_".length + 60 + ".txt".length
            }
            if (candidates.size == 1 && copyLegacy(dir, candidates.single(), name)) migrated++
        }
        if (migrated > 0) {
            DebugLog.add("shield", "migrated $migrated legacy custom filter file(s) to hashed names")
        }
    }

    /** The custom rules text the user wrote (Adblock-style network rules, one per line). Empty when none. */
    fun customRules(context: Context): String =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_CUSTOM_RULES, "") ?: ""

    /** Saves the custom rules text. Returns true when the saved text changed. */
    fun setCustomRules(context: Context, text: String): Boolean {
        val clean = text.take(MAX_CUSTOM_RULES_CHARS)
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val old = prefs.getString(KEY_CUSTOM_RULES, "") ?: ""
        if (old == clean) return false
        prefs.edit().putString(KEY_CUSTOM_RULES, clean).apply()
        return true
    }

    /** Null means no list has been configured yet, so every downloaded list loads. */
    fun enabledNames(context: Context): Set<String>? =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getStringSet(KEY_ENABLED, null)

    /**
     * Native mirror of the Dart catalog defaults (lib/services/filter_lists.dart):
     * every default-on built-in/core list. Used by the daily worker when Dart
     * has not pushed the user's actual download set yet (fresh install, or a
     * process started by WorkManager before the UI). Keep in step with Dart.
     * Licences: EasyList/EasyPrivacy/Fanboy dual GPL-3.0/CC BY-SA 3.0,
     * uBlock Origin lists GPL-3.0, Brave lists MPL-2.0. Lists are downloaded
     * at runtime, never bundled.
     */
    val defaultCatalogItems: List<Pair<String, String>> = listOf(
        "https://easylist.to/easylist/easylist.txt" to "easylist.txt",
        "https://easylist.to/easylist/easyprivacy.txt" to "easyprivacy.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt" to "ubo_filters.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-general.txt" to "ubo_filters_general.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2020.txt" to "ubo_filters_2020.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2021.txt" to "ubo_filters_2021.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2022.txt" to "ubo_filters_2022.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2023.txt" to "ubo_filters_2023.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2024.txt" to "ubo_filters_2024.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2025.txt" to "ubo_filters_2025.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2026.txt" to "ubo_filters_2026.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/privacy.txt" to "ubo_privacy.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/resource-abuse.txt" to "ubo_resource_abuse.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt" to "ubo_quick_fixes.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/unbreak.txt" to "ubo_unbreak.txt",
        "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt" to "ubo_badware.txt",
        "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-unbreak.txt" to "brave_unbreak.txt",
        "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-specific.txt" to "brave_specific.txt",
        "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-social.txt" to "brave_social.txt",
        "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-android-specific.txt" to "brave_android_specific.txt",
        "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-firstparty.txt" to "brave_firstparty.txt",
        "https://easylist.to/easylist/fanboy-annoyance.txt" to "fanboy_annoyance.txt",
        "https://raw.githubusercontent.com/Phishing-Database/Phishing.Database/master/phishing-domains-ACTIVE.txt" to "phishing_domains.txt",
    )

    /**
     * Saves the download set Dart computed from the user's toggles (built-ins,
     * core, regional, custom), so the daily worker fetches exactly what Force
     * Update would, even in a process Dart has not run in yet.
     */
    fun setDownloadItems(context: Context, items: List<Pair<String, String>>) {
        val clean = items.filter { (url, file) -> NAME_RE.matches(file) && validateUrl(url) == null }
            .distinctBy { it.second }.take(MAX_ITEMS)
        val array = org.json.JSONArray()
        for ((url, file) in clean) {
            array.put(org.json.JSONObject().put("url", url).put("file", file))
        }
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_DOWNLOAD_ITEMS, array.toString()).apply()
    }

    /** The stored Dart download set, or the default catalog (enabled-filtered). */
    fun downloadItems(context: Context): List<Pair<String, String>> {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_DOWNLOAD_ITEMS, null)
        if (!raw.isNullOrEmpty()) {
            try {
                val array = org.json.JSONArray(raw)
                val items = ArrayList<Pair<String, String>>()
                for (i in 0 until array.length()) {
                    val obj = array.optJSONObject(i) ?: continue
                    val url = obj.optString("url")
                    val file = obj.optString("file")
                    if (NAME_RE.matches(file) && validateUrl(url) == null) items.add(url to file)
                }
                if (items.isNotEmpty()) return items.distinctBy { it.second }.take(MAX_ITEMS)
            } catch (_: Throwable) {
                // Corrupt stored set: fall through to the default catalog.
            }
        }
        val enabled = enabledNames(context)
        return defaultCatalogItems.filter { (_, file) -> enabled == null || file in enabled }
    }

    /** Daily auto-update opt-out (Settings > Oxide Shields). Default on. */
    fun autoUpdateEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_AUTO_UPDATE, true)

    fun setAutoUpdate(context: Context, on: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putBoolean(KEY_AUTO_UPDATE, on).apply()
    }

    /** Records a completed update run (manual or daily) for the settings UI. */
    fun recordUpdate(context: Context, rulesLoaded: Int) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putLong(KEY_LAST_UPDATE_MS, System.currentTimeMillis())
            .putInt(KEY_LAST_RULES, rulesLoaded)
            .apply()
    }

    /** Epoch ms of the last completed update run, 0 when never. */
    fun lastUpdateMs(context: Context): Long =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getLong(KEY_LAST_UPDATE_MS, 0L)

    /**
     * True for hosts a list download must never reach: localhost, loopback, private, link-local,
     * carrier-grade NAT, unspecified, multicast/reserved, and the IPv6 equivalents (including
     * IPv4-mapped and NAT64-embedded forms, in any spelling). Brackets around an IPv6 literal and a
     * trailing dot are removed first. IP literals are judged on their parsed bytes, never on string
     * prefixes. Non-canonical numeric forms (`0x7f000001`, `2130706433`, `127.1`) are refused
     * outright, because resolvers disagree on what they mean.
     *
     * This checks the literal/name only; [download] additionally resolves the name and refuses it
     * when any resolved address is private (see [resolvesToPrivateHost]).
     */
    fun isPrivateHost(rawHost: String): Boolean {
        val host = rawHost.trim().lowercase(Locale.US).removePrefix("[").removeSuffix("]").trimEnd('.')
        if (host.isEmpty()) return true
        if (host == "localhost" || host.endsWith(".localhost")) return true
        if (host.endsWith(".local") || host.endsWith(".home.arpa") || host.endsWith(".internal")) return true
        if (host.contains(':')) {
            // IPv6 literal: parse the bytes (InetAddress parses a literal without a DNS lookup).
            val bytes = try {
                InetAddress.getByName(host).address
            } catch (_: Exception) {
                return true
            }
            return isPrivateAddressBytes(bytes)
        }
        if (host.all { it.isDigit() || it == '.' }) {
            // A dotted quad is judged on its bytes; any shorter numeric form is refused.
            val parts = host.split('.')
            if (parts.size != 4 || parts.any { it.isEmpty() || (it.length > 1 && it.startsWith("0")) }) return true
            val bytes = try {
                InetAddress.getByName(host).address
            } catch (_: Exception) {
                return true
            }
            return isPrivateAddressBytes(bytes)
        }
        // Hex/octal-style numeric hosts and single-label names are not public list hosts.
        if (host.startsWith("0x") || !host.contains('.')) return true
        return false
    }

    /** True when [bytes] (4 or 16) is not a public unicast address a list download may reach. */
    private fun isPrivateAddressBytes(bytes: ByteArray): Boolean {
        fun b(i: Int) = bytes[i].toInt() and 0xFF
        if (bytes.size == 4) {
            return b(0) == 0 || b(0) == 10 || b(0) == 127 ||
                (b(0) == 169 && b(1) == 254) || // link-local
                (b(0) == 172 && b(1) in 16..31) || // private
                (b(0) == 192 && b(1) == 168) || // private
                (b(0) == 192 && b(1) == 0) || // 192.0.0.0/24 special-purpose
                (b(0) == 198 && b(1) in 18..19) || // benchmarking
                (b(0) == 100 && b(1) in 64..127) || // carrier-grade NAT
                b(0) >= 224 // multicast and reserved
        }
        if (bytes.size != 16) return true
        val allZero = bytes.all { it.toInt() == 0 }
        if (allZero) return true // unspecified
        val loopback = bytes.dropLast(1).all { it.toInt() == 0 } && b(15) == 1
        if (loopback) return true // 1, in any spelling
        // IPv4-mapped:ffff:a.b.c.d and NAT64 64:ff9b:a.b.c.d embed an IPv4 address: judge that.
        val mapped = bytes.take(10).all { it.toInt() == 0 } && b(10) == 0xFF && b(11) == 0xFF
        val nat64 = b(0) == 0x00 && b(1) == 0x64 && b(2) == 0xFF && b(3) == 0x9B &&
            bytes.slice(4..11).all { it.toInt() == 0 }
        if (mapped || nat64) return isPrivateAddressBytes(bytes.copyOfRange(12, 16))
        if (b(0) == 0xFF) return true // multicast ff00:/8
        if ((b(0) and 0xFE) == 0xFC) return true // unique-local fc00:/7
        if (b(0) == 0xFE && (b(1) and 0xC0) == 0x80) return true // link-local fe80:/10
        if (b(0) == 0xFE && (b(1) and 0xC0) == 0xC0) return true // deprecated site-local fec0:/10
        if (b(0) == 0x20 && b(1) == 0x01 && b(2) == 0x0D && b(3) == 0xB8) return true // documentation 2001:db8:/32
        return false
    }

    /**
     * True when [host] resolves to any non-public address, so a public name pointing at the LAN
     * (DNS rebinding) is refused before connecting. Checked for the first URL and every redirect
     * hop. Not used through the Tor proxy: the proxy resolves the name remotely, and a local lookup
     * would leak it and judge the wrong network. A name that does not resolve is refused too.
     *
     * Residual risk: HttpURLConnection resolves again when it connects, so a TTL-0 answer that
     * changes between this check and the connect (classic rebinding TOCTOU) is not fully excluded;
     * pinning the connection to the validated address needs a custom TLS socket factory and is a
     * device-verification item. Static private answers and ordinary rebinding are refused here.
     */
    private fun resolvesToPrivateHost(host: String): Boolean {
        val addresses = try {
            InetAddress.getAllByName(host)
        } catch (_: Exception) {
            return true
        }
        if (addresses.isEmpty()) return true
        return addresses.any { isPrivateAddressBytes(it.address) }
    }

    fun validateUrl(url: String): String? {
        val u = url.trim()
        if (!u.startsWith("https://")) return "Only https:// lists are allowed."
        if (u.length > 2048) return "The URL is too long."
        val uri = try { java.net.URI(u) } catch (_: Throwable) { return "Invalid URL." }
        val host = uri.host ?: return "Invalid URL."
        if (uri.userInfo != null) return "URLs with a user name are not allowed."
        // A list download has no business on a custom port; that is how it would probe LAN services.
        if (uri.port != -1 && uri.port != 443) return "Only the standard https port is allowed."
        if (isPrivateHost(host)) return "Local or private network URLs are not allowed."
        return null
    }

    /** Serializes downloads, so two updates can never write or rename the same list at once. */
    private val downloadLock = Any()

    /** Set by [cancelDownload]; checked between lists and inside the read loop. */
    @Volatile private var cancelRequested = false

    /** Stops the in-flight download. A partial list is discarded; its previous copy stays. */
    fun cancelDownload() { cancelRequested = true }

    /** Progress sink: (index, total, bytes, totalBytes); totalBytes -1 = server sent no length. */
    @Volatile var onProgress: ((Int, Int, Long, Long) -> Unit)? = null

    /**
     * Downloads each (url, fileName) pair. Runs on the calling thread, so call it from a background thread.
     * Uses [proxy] (Tor SOCKS) when provided. Redirects are followed only when each target is an https
     * URL that passes [validateUrl], up to [MAX_REDIRECTS] hops. Any other redirect fails.
     * Conditional requests: a stored ETag/Last-Modified for the same URL is sent
     * and a 304 keeps the existing file (ok=true, notModified=true).
     * [reportProgress] is false for the daily worker, so a background run never
     * drives the Force Update progress UI; the download lock still serializes
     * the two, and cancelDownload stops whichever run is in flight.
     * Returns one map per item: url, file, ok, rules, error[, notModified].
     */
    fun download(
        context: Context,
        items: List<Pair<String, String>>,
        proxy: java.net.Proxy? = null,
        reportProgress: Boolean = true,
    ): List<Map<String, Any?>> {
        cancelRequested = false
        // Tor is enforced here as well as by the caller. While Tor is running a
        // proxy-less download is refused per item, never sent direct; the caller passes
        // Tor's SOCKS proxy (the only proxy it may pass) or the download does not happen.
        if (TorRouteExtension.isTorActive() && proxy == null) {
            return items.map { (url, fileName) ->
                mapOf<String, Any?>(
                    "url" to url.trim(), "file" to fileName, "ok" to false, "rules" to 0,
                    "error" to "Tor is on but its proxy is not ready; the list was not downloaded directly.",
                )
            }
        }
        // Scriptlet/redirect resources ride along with every list download
        // (first launch, Force Update, daily worker) but are not a filter
        // list: strip its result so callers/UI counts stay list-only.
        val capped = items.distinctBy { it.second }.take(MAX_ITEMS)
        val withResources = if (capped.any { it.second == RESOURCES_FILE }) capped
            else capped + (RESOURCES_URL to RESOURCES_FILE)
        val results = synchronized(downloadLock) {
            downloadLocked(context, withResources, proxy, reportProgress)
        }
        lastResourcesOk = results.lastOrNull { it["file"] == RESOURCES_FILE }
            ?.get("ok") == true
        if (!lastResourcesOk) {
            DebugLog.add("shield", "adblock resources download failed; built-in scriptlets only")
        }
        return if (withResources.size == capped.size) results else results.dropLast(1)
    }

    private fun downloadLocked(
        context: Context,
        items: List<Pair<String, String>>,
        proxy: java.net.Proxy?,
        reportProgress: Boolean,
    ): List<Map<String, Any?>> {
        val out = dir(context).apply { mkdirs() }
        val runBytes = java.util.concurrent.atomic.AtomicLong(0)
        return items.mapIndexed { index, (rawUrl, fileName) ->
            // Tor starting mid-run stops further clearnet fetches.
            if (proxy == null && TorRouteExtension.isTorActive()) {
                return@mapIndexed mapOf<String, Any?>(
                    "url" to rawUrl.trim(), "file" to fileName, "ok" to false, "rules" to 0,
                    "error" to "Tor is on; the list was not downloaded directly.",
                    "deferredTor" to true,
                )
            }
            if (runBytes.get() >= MAX_TOTAL_BYTES) {
                return@mapIndexed mapOf<String, Any?>(
                    "url" to rawUrl.trim(), "file" to fileName, "ok" to false, "rules" to 0,
                    "error" to "Filter update size limit reached for this run.",
                )
            }
            if (cancelRequested) {
                return@mapIndexed mapOf<String, Any?>(
                    "url" to rawUrl.trim(), "file" to fileName, "ok" to false, "rules" to 0,
                    "error" to "Cancelled.", "cancelled" to true,
                )
            }
            if (reportProgress) onProgress?.invoke(index, items.size, 0L, -1L)
            val url = rawUrl.trim()
            val fail = { msg: String -> mapOf<String, Any?>("url" to url, "file" to fileName, "ok" to false, "rules" to 0, "error" to msg) }
            if (!NAME_RE.matches(fileName)) return@mapIndexed fail("Invalid file name.")
            // Keep the previously downloaded copy available under the new name
            // even if this download fails (offline, Tor not ready, list gone).
            migrateLegacyCustomFile(context, url, fileName)
            validateUrl(url)?.let { return@mapIndexed fail(it) }
            val destFile = File(out, fileName)
            // Conditional-request validators from the last successful fetch of
            // this exact URL. Only sent while the previous copy is on disk: a
            // 304 for a file we no longer have would leave the list missing.
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            var etag = if (destFile.isFile && prefs.getString("vurl_$fileName", null) == url) {
                prefs.getString("etag_$fileName", null)
            } else {
                null
            }
            var lastModified = if (etag == null && destFile.isFile &&
                prefs.getString("vurl_$fileName", null) == url
            ) {
                prefs.getString("lastmod_$fileName", null)
            } else {
                null
            }
            var conn: HttpURLConnection? = null
            var tmp: File? = null
            try {
                var current = url
                var hops = 0
                while (true) {
                    // Refuse a name that resolves to a private address before connecting to it.
                    // Through Tor the proxy resolves remotely, so no local lookup is made.
                    if (proxy == null) {
                        val hopHost = try { java.net.URI(current).host } catch (_: Throwable) { null }
                        if (hopHost == null || resolvesToPrivateHost(hopHost)) {
                            return@mapIndexed fail("Local or private network URLs are not allowed.")
                        }
                    }
                    conn?.disconnect()
                    conn = (if (proxy != null) URL(current).openConnection(proxy) else URL(current).openConnection()) as HttpURLConnection
                    conn.instanceFollowRedirects = false
                    conn.connectTimeout = TIMEOUT_MS
                    conn.readTimeout = TIMEOUT_MS
                    conn.setRequestProperty("User-Agent", "Oxide-Browser")
                    // Validators belong to the first URL only; a redirect
                    // target is a different resource and gets a plain GET.
                    if (hops == 0) {
                        etag?.let { conn.setRequestProperty("If-None-Match", it) }
                        lastModified?.let { conn.setRequestProperty("If-Modified-Since", it) }
                    }
                    conn.connect()
                    val code = conn.responseCode
                    if (code == 304) {
                        if (destFile.isFile) {
                            val rules = destFile.useLines { lines ->
                                lines.count { l ->
                                    val t = l.trim()
                                    t.isNotEmpty() && !t.startsWith("!") && !t.startsWith("[")
                                }
                            }
                            return@mapIndexed mapOf<String, Any?>(
                                "url" to url, "file" to fileName, "ok" to true,
                                "rules" to rules, "error" to null, "notModified" to true,
                            )
                        }
                        // 304 but no local copy (deleted meanwhile): retry once
                        // without validators instead of reporting a missing list.
                        etag = null
                        lastModified = null
                        current = url
                        hops = 0
                        continue
                    }
                    if (code in 300..399) {
                        val location = conn.getHeaderField("Location")
                        if (hops >= MAX_REDIRECTS || location.isNullOrEmpty()) return@mapIndexed fail("Too many redirects for a filter list.")
                        val next = try { URL(URL(current), location).toString() } catch (_: Exception) { return@mapIndexed fail("Invalid redirect.") }
                        validateUrl(next)?.let { return@mapIndexed fail("Redirect refused: $it") }
                        current = next
                        hops++
                        continue
                    }
                    break
                }
                val finalConn = conn!!
                if (finalConn.responseCode !in 200..299) return@mapIndexed fail("HTTP ${finalConn.responseCode}")
                if (finalConn.contentLengthLong > MAX_BYTES) return@mapIndexed fail("The list is larger than 16 MB.")
                // A unique temp file per download: concurrent updates cannot interleave bytes, and
                // the previous list stays in place until the new one is complete.
                val part = File.createTempFile("$fileName.", ".part", out)
                tmp = part
                var total = 0L
                val totalBytes = finalConn.contentLengthLong
                var lastReport = 0L
                finalConn.inputStream.use { input ->
                    part.outputStream().use { o ->
                        val buf = ByteArray(16 * 1024)
                        while (true) {
                            if (cancelRequested) throw IllegalStateException("Cancelled.")
                            if (proxy == null && TorRouteExtension.isTorActive()) {
                                throw IllegalStateException("Tor is on; download stopped.")
                            }
                            val n = input.read(buf)
                            if (n < 0) break
                            total += n
                            if (runBytes.addAndGet(n.toLong()) > MAX_TOTAL_BYTES) {
                                throw IllegalStateException("Filter update size limit reached for this run.")
                            }
                            if (total - lastReport >= 64 * 1024) {
                                lastReport = total
                                if (reportProgress) onProgress?.invoke(index, items.size, total, totalBytes)
                            }
                            if (total > MAX_BYTES) throw IllegalStateException("The list is larger than 16 MB.")
                            o.write(buf, 0, n)
                        }
                    }
                }
                if (total == 0L) return@mapIndexed fail("The downloaded list was empty; the previous list was kept.")
                if (fileName == RESOURCES_FILE) {
                    // Scriptlet resources are executable JS merged for page
                    // injection: only a bounded JSON array of bounded
                    // entries may replace the previous copy. (Integrity
                    // pinning to a commit/hash is a maintainer decision;
                    // alias/field allowlisting happens at merge time.)
                    val valid = runCatching {
                        val array = org.json.JSONArray(part.readText())
                        array.length() in 1..512 && (0 until array.length()).all { i ->
                            val obj = array.optJSONObject(i)
                            obj != null && obj.optString("name").isNotEmpty() &&
                                obj.optString("content").length in 1..2_000_000
                        }
                    }.getOrDefault(false)
                    if (!valid) return@mapIndexed fail("Downloaded resources were invalid; the previous copy was kept.")
                }
                val rules = part.useLines { lines ->
                    lines.count { l ->
                        val t = l.trim()
                        t.isNotEmpty() && !t.startsWith("!") && !t.startsWith("[")
                    }
                }
                if (rules == 0) return@mapIndexed fail("The downloaded list had no rules; the previous list was kept.")
                // Replace the previous list in one atomic rename, without deleting it first: a
                // failed save leaves the working list untouched.
                val dest = File(out, fileName)
                try {
                    Files.move(
                        part.toPath(), dest.toPath(),
                        StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING,
                    )
                } catch (_: Exception) {
                    Files.move(part.toPath(), dest.toPath(), StandardCopyOption.REPLACE_EXISTING)
                }
                tmp = null
                // Remember validators for the next conditional request. A
                // response without them clears the stored pair, so a stale
                // ETag is never sent for content it no longer describes.
                prefs.edit()
                    .putString("vurl_$fileName", url)
                    .putString("etag_$fileName", finalConn.getHeaderField("ETag"))
                    .putString("lastmod_$fileName", finalConn.getHeaderField("Last-Modified"))
                    .apply()
                mapOf("url" to url, "file" to fileName, "ok" to true, "rules" to rules, "error" to null)
            } catch (e: Exception) {
                if (cancelRequested && e.message == "Cancelled.") {
                    mapOf<String, Any?>(
                        "url" to url, "file" to fileName, "ok" to false, "rules" to 0,
                        "error" to "Cancelled.", "cancelled" to true,
                    )
                } else {
                    fail(e.message ?: e::class.java.simpleName)
                }
            } finally {
                conn?.disconnect()
                // No partial .part file is left behind on failure; the previous list is preserved.
                tmp?.delete()
            }
        }
    }
}
