package org.oxide.browser

import android.os.Handler
import android.os.Looper
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Page translation via the bundled extension in assets/oxide_translate
 * (see NOTICE.md there). Default engine is Mozilla Bergamot WASM, fully
 * offline: the extension extracts DOM text, asks native for the model
 * packs it needs, and native streams the user-downloaded pack files from
 * app cache over the port in base64 chunks after verifying each file's
 * SHA-256 against pack.json (written by Dart from Mozilla Remote Settings
 * records). Page text never leaves the phone on that path.
 *
 * The optional "google" engine is opt-in only: it runs solely when Dart
 * explicitly passes engine="google" (the user chose it), and the extension
 * then sends the extracted page text to translate.googleapis.com. Native
 * itself still makes no network request; any engine value other than
 * "google" is treated as "bergamot".
 *
 * Like Reader, this is a manual user action and is allowed in private
 * browsing; Dart hides the menu entry where translation makes no sense.
 * One request is outstanding at a time; a new one supersedes the old.
 */
object TranslateExtension {
    private const val SESSION_APP = "oxide_translate"
    private const val INSTALL_URI = "resource://android/assets/oxide_translate/"
    private const val CHUNK_BYTES = 384 * 1024
    private const val TIMEOUT_MS = 240_000L
    private val PAIR_RE = Regex("^[A-Za-z]{2,3}(-[A-Za-z]{4})?-[A-Za-z]{2,3}(-[A-Za-z]{4})?$")
    private val LANG_RE = Regex("^[A-Za-z]{2,3}(-[A-Za-z]{4})?$")

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor { r ->
        Thread(r, "oxide-translate-io").apply { isDaemon = true }
    }

    @Volatile private var port: WebExtension.Port? = null
    @Volatile private var installed = false

    // Latest Google-engine progress (unique texts done / total), stored for
    // a future Dart progress UI; not forwarded yet. Reset on each request.
    @Volatile var progressDone = 0
        private set
    @Volatile var progressTotal = 0
        private set

    private class Pending(
        val id: Long,
        val packsRoot: String,
        val onResult: (Map<String, Any?>) -> Unit,
    )

    // Guarded by `this`.
    private var pending: Pending? = null
    private var requestSeq = 0L
    private var timeout: Runnable? = null

    fun install(runtime: GeckoRuntime) {
        try {
            runtime.webExtensionController.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                    if (extension == null) {
                        DebugLog.add("ext", "oxide_translate install failed: no extension")
                    } else {
                        try {
                            runtime.webExtensionController.setAllowedInPrivateBrowsing(extension, true)
                        } catch (_: Throwable) {
                        }
                        extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                            override fun onConnect(connected: WebExtension.Port) {
                                port = connected
                                connected.setDelegate(object : WebExtension.PortDelegate {
                                    override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                                        val json = message as? JSONObject ?: return
                                        onMessage(json)
                                    }

                                    override fun onDisconnect(disconnected: WebExtension.Port) {
                                        if (port === disconnected) port = null
                                        finish(mapOf("ok" to false, "error" to "engine_disconnected"))
                                    }
                                })
                            }
                        }, SESSION_APP)
                        installed = true
                    }
                },
                { error ->
                    DebugLog.add("ext", "oxide_translate install failed: ${error?.javaClass?.simpleName}")
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "oxide_translate install failed: ${t.javaClass.simpleName}")
        }
    }

    /**
     * Translate the active tab. [from] may be "auto" (page lang). [engine]
     * is "bergamot" (offline, default) or "google" (opt-in; sends page text
     * to Google — Dart must only pass it when the user chose Google, and
     * [packsRoot] is unused on that path). Any other value means Bergamot.
     * Result map: ok/count/from/to or ok=false/error (Google failures are
     * "google_http_<status>" / "google_network").
     */
    fun translate(
        from: String,
        to: String,
        packsRoot: String,
        engine: String = "bergamot",
        tabId: String? = null,
        onResult: (Map<String, Any?>) -> Unit,
    ) {
        val safeEngine = if (engine == "google") "google" else "bergamot"
        // Bind to the requesting tab: the background extracts the ACTIVE
        // tab, so refuse unless the requester is that tab, and refuse
        // the Google engine for private/Tor/container tabs natively.
        val info = tabId?.let { TabManager.tabInfo(it) }
        if (info == null || !info.isActive) {
            onResult(mapOf("ok" to false, "error" to "tab_not_active"))
            return
        }
        if (safeEngine == "google" && info.kindLabel != "standard" && info.kindLabel != "container") {
            onResult(mapOf("ok" to false, "error" to "private_tab"))
            return
        }
        start(packsRoot, onResult) { id ->
            JSONObject().put("type", "translate").put("id", id)
                .put("engine", safeEngine)
                .put("from", from).put("to", to)
                .put("expectedUrl", info.url.substringBefore('#'))
                .put("expectedTabKind", info.kindLabel)
        }
    }

    /**
     * Local page-language detection for the Chrome/Brave-style offer bar.
     * The extension samples visible text and returns only lang/confidence;
     * no page text reaches native/Dart and nothing is sent to Google.
     */
    fun detect(tabId: String? = null, onResult: (Map<String, Any?>) -> Unit) {
        val info = tabId?.let { TabManager.tabInfo(it) }
        if (info == null || !info.isActive || (info.kindLabel != "standard" && info.kindLabel != "container")) {
            onResult(mapOf("ok" to false, "error" to "tab_not_active"))
            return
        }
        start("", onResult) { id ->
            JSONObject().put("type", "detect").put("id", id)
                .put("expectedUrl", info.url.substringBefore('#'))
                .put("expectedTabKind", info.kindLabel)
        }
    }

    /** "Show original": restore the active tab's original text nodes. */
    fun restore(tabId: String? = null, onResult: (Map<String, Any?>) -> Unit) {
        val info = tabId?.let { TabManager.tabInfo(it) }
        if (info == null || !info.isActive) {
            onResult(mapOf("ok" to false, "error" to "tab_not_active"))
            return
        }
        start("", onResult) { id ->
            JSONObject().put("type", "restore").put("id", id)
                .put("expectedUrl", info.url.substringBefore('#'))
                .put("expectedTabKind", info.kindLabel)
        }
    }

    private fun start(packsRoot: String, onResult: (Map<String, Any?>) -> Unit, message: (Long) -> JSONObject) {
        val current = port
        if (current == null) {
            onResult(mapOf("ok" to false, "error" to if (installed) "engine_not_connected" else "engine_unavailable"))
            return
        }
        val id: Long
        synchronized(this) {
            // Supersede any outstanding request.
            pending?.let { old ->
                main.post { old.onResult(mapOf("ok" to false, "error" to "superseded")) }
            }
            id = ++requestSeq + 2_000_000
            pending = Pending(id, packsRoot, onResult)
            progressDone = 0
            progressTotal = 0
            timeout?.let { main.removeCallbacks(it) }
            val limit = Runnable { finish(mapOf("ok" to false, "error" to "timeout")) }
            timeout = limit
            main.postDelayed(limit, TIMEOUT_MS)
        }
        try {
            current.postMessage(message(id))
        } catch (_: Throwable) {
            finish(mapOf("ok" to false, "error" to "engine_disconnected"))
        }
    }

    /** Completes only if [current] is still the pending request (superseded streams no-op). */
    private fun finishIfCurrent(current: Pending, result: Map<String, Any?>) {
        val isCurrent = synchronized(this) { pending?.id == current.id }
        if (isCurrent) finish(result)
    }

    private fun isCurrent(current: Pending): Boolean =
        synchronized(this) { pending?.id == current.id }

    private fun finish(result: Map<String, Any?>) {
        val done: Pending?
        synchronized(this) {
            done = pending
            pending = null
            timeout?.let { main.removeCallbacks(it) }
            timeout = null
        }
        if (done != null) main.post { done.onResult(result) }
    }

    private fun onMessage(json: JSONObject) {
        when (json.optString("type")) {
            "hello" -> Unit
            "progress" -> {
                // Google engine only. Store (clamped) for a future progress
                // UI; never let it finish or fail the pending request.
                val current = synchronized(this) { pending } ?: return
                if (json.optLong("id", -1) != current.id) return
                val total = json.optInt("total", 0).coerceAtLeast(0)
                progressTotal = total
                progressDone = json.optInt("done", 0).coerceIn(0, total)
            }
            "need-packs" -> {
                val current = synchronized(this) { pending } ?: return
                if (json.optLong("id", -1) != current.id) return
                io.execute { streamPacks(current, json) }
            }
            "detected" -> {
                val current = synchronized(this) { pending } ?: return
                if (json.optLong("id", -1) != current.id) return
                finish(
                    mapOf(
                        "ok" to json.optBoolean("ok", false),
                        "lang" to json.optString("lang"),
                        "confidence" to json.optDouble("confidence", 0.0),
                    )
                )
            }
            "translated", "restored" -> {
                val current = synchronized(this) { pending } ?: return
                if (json.optLong("id", -1) != current.id) return
                finish(
                    mapOf(
                        "ok" to json.optBoolean("ok", true),
                        "count" to json.optInt("count", 0),
                        "from" to json.optString("from"),
                        "to" to json.optString("to"),
                    )
                )
            }
            "error" -> {
                val current = synchronized(this) { pending } ?: return
                if (json.optLong("id", -1) != current.id) return
                finish(mapOf("ok" to false, "error" to json.optString("error", "error").take(200)))
            }
        }
    }

    /**
     * Streams each needed pack the extension does not already hold (matched
     * by the pack key: joined per-file SHA-256 hashes). Runs on the IO
     * thread; port posts are thread-safe in GeckoView.
     */
    private fun streamPacks(current: Pending, json: JSONObject) {
        if (!isCurrent(current)) return
        val currentPort = port ?: return finishIfCurrent(current, mapOf("ok" to false, "error" to "engine_disconnected"))
        try {
            val pairs = json.optJSONArray("pairs") ?: JSONArray()
            val loaded = json.optJSONObject("loaded") ?: JSONObject()
            val from = json.optString("from")
            val to = json.optString("to")
            for (i in 0 until pairs.length()) {
                if (!isCurrent(current)) return
                val pair = pairs.optString(i)
                if (!PAIR_RE.matches(pair)) {
                    return abort(current, "bad_pair:$pair")
                }
                // Direction of this leg: direct, or pivot legs via English.
                val legFrom: String
                val legTo: String
                when {
                    pairs.length() == 1 -> { legFrom = from; legTo = to }
                    i == 0 -> { legFrom = from; legTo = "en" }
                    else -> { legFrom = "en"; legTo = to }
                }
                if (!LANG_RE.matches(legFrom) || !LANG_RE.matches(legTo)) {
                    return abort(current, "bad_language")
                }
                val dir = File(current.packsRoot, pair)
                val packJson = File(dir, "pack.json")
                if (!packJson.isFile) return abort(current, "missing_pack:$pair")
                val meta = JSONObject(packJson.readText())
                val files = meta.optJSONArray("files") ?: return abort(current, "bad_pack:$pair")
                val key = buildString {
                    for (j in 0 until files.length()) {
                        append(files.getJSONObject(j).optString("hash")).append(';')
                    }
                }
                if (loaded.optString(pair) == key && key.isNotEmpty()) continue
                // Verify + collect before sending anything for this pack.
                if (files.length() == 0 || files.length() > 16) {
                    return abort(current, "bad_pack:$pair")
                }
                val verified = mutableListOf<Triple<String, String, File>>()
                var packBytes = 0L
                for (j in 0 until files.length()) {
                    val entry = files.getJSONObject(j)
                    val type = entry.optString("type")
                    val name = entry.optString("name")
                    // Pack file names come from Mozilla records; never let
                    // one escape the pack directory.
                    if (name.isEmpty() || name.contains('/') || name.contains('\\') || name.contains("..")) {
                        return abort(current, "bad_pack:$pair")
                    }
                    val file = File(dir, name)
                    // Canonical containment: a symlink may not escape the pack dir.
                    val canonicalDir = dir.canonicalFile
                    val canonicalFile = file.canonicalFile
                    if (canonicalFile.parentFile != canonicalDir || !canonicalFile.isFile) {
                        return abort(current, "missing_pack:$pair")
                    }
                    // Fail closed: every entry must carry size and SHA-256.
                    val expectedSize = entry.optLong("size", -1)
                    if (expectedSize <= 0 || canonicalFile.length() != expectedSize) {
                        return abort(current, "pack_corrupt:$pair")
                    }
                    packBytes += expectedSize
                    if (packBytes > 256L * 1024 * 1024) return abort(current, "pack_corrupt:$pair")
                    val expectedHash = entry.optString("hash").lowercase()
                    if (!Regex("^[0-9a-f]{64}$").matches(expectedHash) ||
                        sha256(canonicalFile) != expectedHash
                    ) {
                        return abort(current, "pack_corrupt:$pair")
                    }
                    verified.add(Triple(type, name, canonicalFile))
                }
                val beginFiles = JSONArray()
                for ((type, name, file) in verified) {
                    beginFiles.put(
                        JSONObject().put("type", type).put("name", name)
                            .put("size", file.length())
                            .put("chunks", ((file.length() + CHUNK_BYTES - 1) / CHUNK_BYTES).toInt())
                    )
                }
                currentPort.postMessage(
                    JSONObject().put("type", "pack-begin").put("id", current.id)
                        .put("pair", pair).put("key", key)
                        .put("from", legFrom).put("to", legTo)
                        .put("files", beginFiles)
                )
                for ((type, _, file) in verified) {
                    if (!isCurrent(current)) return
                    file.inputStream().buffered().use { input ->
                        val buffer = ByteArray(CHUNK_BYTES)
                        var index = 0
                        while (true) {
                            var read = 0
                            while (read < CHUNK_BYTES) {
                                val n = input.read(buffer, read, CHUNK_BYTES - read)
                                if (n < 0) break
                                read += n
                            }
                            if (read == 0) break
                            currentPort.postMessage(
                                JSONObject().put("type", "pack-chunk").put("id", current.id)
                                    .put("pair", pair).put("fileType", type).put("index", index++)
                                    .put("data", Base64.encodeToString(buffer, 0, read, Base64.NO_WRAP))
                            )
                            if (read < CHUNK_BYTES) break
                        }
                    }
                }
                currentPort.postMessage(
                    JSONObject().put("type", "pack-end").put("id", current.id).put("pair", pair)
                )
            }
            if (!isCurrent(current)) return
            currentPort.postMessage(JSONObject().put("type", "packs-ready").put("id", current.id))
        } catch (t: Throwable) {
            DebugLog.add("translate", "pack stream failed: ${t.javaClass.simpleName}", persist = false)
            abort(current, "pack_stream_failed")
        }
    }

    private fun abort(current: Pending, error: String) {
        if (!isCurrent(current)) return
        try {
            port?.postMessage(JSONObject().put("type", "abort").put("id", current.id))
        } catch (_: Throwable) {
        }
        finishIfCurrent(current, mapOf("ok" to false, "error" to error))
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}
