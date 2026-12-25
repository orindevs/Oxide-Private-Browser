package org.oxide.browser

import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicLong
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import java.net.URI

/**
 * UC-style local media sniffing. The built-in "Oxide Media Sniffer" extension
 * only observes requests a standard tab already made (webRequest, never
 * blocking) and reports direct media files (mp4/webm/mp3/m4a/ogg) plus
 * HLS/DASH manifests (flagged as streams, never downloaded here) over its
 * native port. This object keeps the finds in memory only — nothing is
 * written to disk, and a tab's finds are pruned when it navigates.
 *
 * Exclusions, enforced in the extension and re-checked here (fail closed):
 * private and Tor tabs (manifest `incognito: "not_allowed"` plus
 * [AddonManager.restrictBuiltInFromPrivate], which disables the built-in if
 * the restriction cannot be applied), onion hosts, YouTube/googlevideo (no
 * download bypass), and DRM licence endpoints. Manifests are reported so the
 * UI can say a stream was found; Oxide does not fetch HLS/DASH segments or
 * touch DRM. Downloading a direct file goes through the normal download
 * path (DownloadStarter in Dart), with all its usual settings.
 */
object MediaSnifferExtension {
    private const val SESSION_APP = "oxide_media_sniffer"
    private const val INSTALL_URI = "resource://android/assets/oxide_media_sniffer/"
    private const val MAX_ITEMS = 200
    private const val MAX_PER_TAB = 50
    private const val MAX_TABS = 128
    private const val SCAN_TIMEOUT_MS = 900L
    private const val MAX_URL = 4096

    private val excludedHostSuffixes = listOf(
        ".onion", "youtube.com", "youtube-nocookie.com", "youtu.be",
        "googlevideo.com", "ytimg.com",
    )
    private val kinds = setOf("video", "audio", "stream")
    private val formats = setOf(
        "mp4", "webm", "mov", "m4v", "ogv", "mkv", "3gp", "3gpp", "mpg", "mpeg",
        "mp3", "m4a", "m4b", "ogg", "oga", "opus", "wav", "flac", "aac",
        "hls", "dash", "segment", "mse",
    )

    // Guarded by `this`. Insertion-ordered; key is "<extensionTabId>|<url>"
    // (segment/mse sightings collapse per tab+host so a long stream cannot
    // flood the list with chunk URLs).
    private val items = LinkedHashMap<String, Map<String, Any?>>()

    // Guarded by `this`. Extension tab id -> current top-level page URL,
    // from navigate reports. Lets [sniffed] return an embedded player's
    // media (whose own page host is the player's) for the page the user
    // is actually looking at.
    private val tabPageUrls = LinkedHashMap<Int, String>()

    private val scanIds = AtomicLong(0)
    // Guarded by `this`. Scan id -> completion, fired on scanDone/timeout.
    private val pendingScans = HashMap<Long, () -> Unit>()

    @Volatile private var backgroundPort: WebExtension.Port? = null

    fun install(runtime: GeckoRuntime) {
        try {
            runtime.webExtensionController.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                    if (extension == null) {
                        DebugLog.add("ext", "oxide_media_sniffer install failed: no extension")
                    } else {
                        // Standard tabs only, fail closed (see class doc).
                        AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_media_sniffer")
                        extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                            override fun onConnect(connected: WebExtension.Port) {
                                backgroundPort = connected
                                connected.setDelegate(object : WebExtension.PortDelegate {
                                    override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                                        val json = message as? JSONObject ?: return
                                        when (json.optString("type")) {
                                            "hello" -> Unit
                                            "media" -> record(json)
                                            "navigate" -> onNavigate(
                                                json.optInt("tabId", -1),
                                                json.optString("pageUrl").take(MAX_URL),
                                            )
                                            "scanDone" -> finishScan(json.optLong("id", -1))
                                        }
                                    }

                                    override fun onDisconnect(disconnected: WebExtension.Port) {
                                        if (backgroundPort === disconnected) backgroundPort = null
                                    }
                                })
                            }
                        }, SESSION_APP)
                    }
                },
                { error ->
                    DebugLog.add("ext", "oxide_media_sniffer install failed: ${error?.javaClass?.simpleName ?: "error"}")
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "oxide_media_sniffer install failed: ${t.javaClass.simpleName}")
        }
    }

    /** Host of an http(s) URL in lower case, or null for anything else. */
    internal fun hostOf(url: String): String? = try {
        val uri = URI(url.trim())
        if (uri.scheme?.lowercase() !in setOf("http", "https")) null
        else uri.host?.lowercase()?.trimEnd('.')?.takeIf { it.isNotEmpty() }
    } catch (_: Throwable) {
        null
    }

    private fun hostExcluded(host: String?): Boolean {
        if (host == null) return true
        return excludedHostSuffixes.any { host == it.removePrefix(".") || host.endsWith(if (it.startsWith(".")) it else ".$it") }
    }

    /** Records one find, merging the before-request and headers reports of the same URL. */
    private fun record(json: JSONObject) {
        val url = json.optString("url").take(MAX_URL)
        val pageUrl = json.optString("pageUrl").take(MAX_URL)
        val kind = json.optString("kind")
        val format = json.optString("format")
        if (kind !in kinds || format !in formats) return
        if (hostExcluded(hostOf(url))) return
        if (pageUrl.isNotEmpty() && hostExcluded(hostOf(pageUrl))) return
        val tabId = json.optInt("tabId", -1)
        val key = when (format) {
            // One sighting per tab+CDN host is enough to say "it streams".
            "segment" -> "$tabId|segment|${hostOf(url)}"
            "mse" -> "$tabId|mse|$pageUrl"
            else -> "$tabId|$url"
        }
        synchronized(this) {
            val previous = items[key]
            val length = json.optLong("contentLength", -1)
            items[key] = mapOf(
                "url" to url,
                "pageUrl" to pageUrl.ifEmpty { previous?.get("pageUrl") as? String ?: "" },
                "tabId" to tabId,
                "kind" to kind,
                "format" to format,
                "contentType" to json.optString("contentType").take(128)
                    .ifEmpty { previous?.get("contentType") as? String ?: "" },
                "contentLength" to if (length > 0) length else (previous?.get("contentLength") as? Long ?: -1L),
                "label" to json.optString("label").take(120)
                    .ifEmpty { previous?.get("label") as? String ?: "" },
                "seenAtMs" to System.currentTimeMillis(),
            )
            // Per-tab cap: one tab cannot flood out every other tab's finds.
            val tabKeys = items.keys.filter { it.startsWith("$tabId|") }
            if (tabKeys.size > MAX_PER_TAB) {
                tabKeys.take(tabKeys.size - MAX_PER_TAB).forEach { items.remove(it) }
            }
            while (items.size > MAX_ITEMS) items.remove(items.keys.first())
        }
    }

    private fun onNavigate(tabId: Int, pageUrl: String) {
        if (tabId < 0) return
        synchronized(this) {
            items.keys.removeAll { it.startsWith("$tabId|") }
            if (pageUrl.isNotEmpty() && !hostExcluded(hostOf(pageUrl))) {
                tabPageUrls.remove(tabId) // refresh LRU order
                tabPageUrls[tabId] = pageUrl
                while (tabPageUrls.size > MAX_TABS) tabPageUrls.remove(tabPageUrls.keys.first())
            } else {
                tabPageUrls.remove(tabId)
            }
        }
    }

    /**
     * Asks the extension to scan the DOM (all frames) of the tab showing
     * [pageUrl] for media sources, then runs [onDone] on the main thread
     * when it reports back or after a short timeout — whichever is first.
     * Network finds stand either way; a missing port completes at once.
     */
    fun scan(pageUrl: String?, onDone: () -> Unit) {
        val port = backgroundPort
        if (port == null || pageUrl.isNullOrBlank() || hostExcluded(hostOf(pageUrl))) {
            onDone()
            return
        }
        val id = scanIds.incrementAndGet()
        synchronized(this) { pendingScans[id] = onDone }
        Handler(Looper.getMainLooper()).postDelayed({ finishScan(id) }, SCAN_TIMEOUT_MS)
        try {
            port.postMessage(
                JSONObject().put("type", "scan").put("id", id).put("pageUrl", pageUrl),
            )
        } catch (_: Throwable) {
            finishScan(id)
        }
    }

    private fun finishScan(id: Long) {
        val done = synchronized(this) { pendingScans.remove(id) } ?: return
        if (Looper.myLooper() == Looper.getMainLooper()) done()
        else Handler(Looper.getMainLooper()).post(done)
    }

    /** Drops every find (for Burn / clear-data integration; memory only either way). */
    fun clear() {
        synchronized(this) {
            items.clear()
            tabPageUrls.clear()
        }
    }

    /**
     * Finds for the Dart `mediaSniffed` call, newest first. [tabId] is the
     * WebExtension tab id when the caller knows it; [pageUrl] matches finds
     * whose page host is the same host (the practical filter from Dart, which
     * knows the current page address, not Gecko's tab ids). Both null:
     * empty — tokenised URLs from other tabs are never returned unfiltered.
     * Every item carries sourcePageUrl/sourceHost so the sheet can show
     * which tab a find came from.
     */
    fun sniffed(tabId: Int?, pageUrl: String?): List<Map<String, Any?>> {
        if (tabId == null && pageUrl == null) return emptyList()
        val pageHost = pageUrl?.let { hostOf(it) }
        if (pageUrl != null && (pageHost == null || hostExcluded(pageHost))) return emptyList()
        val (snapshot, matchedTabs) = synchronized(this) {
            items.values.toList() to tabPageUrls
                .filterValues { hostOf(it) == pageHost }
                .keys.toSet()
        }
        return snapshot
            .filter { item ->
                (tabId == null || item["tabId"] == tabId) &&
                    (pageHost == null ||
                        hostOf(item["pageUrl"] as? String ?: "") == pageHost ||
                        item["tabId"] in matchedTabs)
            }
            .map { item ->
                val sourcePage = (item["pageUrl"] as? String).orEmpty()
                val withProvenance = item + mapOf(
                    "sourcePageUrl" to sourcePage,
                    "sourceHost" to (hostOf(sourcePage) ?: ""),
                )
                // Tells Dart this find belongs to the tab showing the
                // requested page even when an embedded player's host
                // differs from the page host.
                if (pageHost != null && item["tabId"] in matchedTabs) {
                    withProvenance + ("matchedTab" to true)
                } else {
                    withProvenance
                }
            }
            .sortedByDescending { it["seenAtMs"] as? Long ?: 0L }
    }
}
