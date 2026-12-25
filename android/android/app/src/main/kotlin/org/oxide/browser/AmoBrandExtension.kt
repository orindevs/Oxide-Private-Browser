package org.oxide.browser

import android.os.Handler
import android.os.Looper
import android.util.Log
import org.json.JSONObject
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension

/**
 * "Add to Oxide" wording and installed state on addons.mozilla.org.
 *
 * A built-in that ships in the app (oxide_amo_brand). It holds the privileged
 * mozillaAddons, geckoViewAddons and nativeMessaging permissions and host
 * access to addons.mozilla.org only. geckoViewAddons is load-bearing: Gecko
 * only routes a background script's connectNative to this delegate when it
 * is present; without it the port falls into the desktop native-manifest
 * path and dies on Android (installed add-ons kept showing "Add to
 * Oxide", no error reached this object). The
 * content script brands the install button and sends the page slug to
 * the background script, which resolves the add-on ID from AMO's own API
 * (extension fetch, outside page CSP) and asks this object — the
 * background is the only part that can hold a native port on GeckoView —
 * whether that one ID is installed. Firefox shows "Remove from
 * Firefox" here through navigator.mozAddonManager; GeckoView does not
 * supply that API to Oxide, so without this bridge an installed add-on kept
 * showing "Add to Oxide" with no way to remove it from the store page.
 *
 * Privacy/security shape:
 * - Only the single ID the AMO page is about is ever answered for; the
 * installed inventory never enters the page or the content script.
 * - The reply carries the installed add-on's real name (from engine
 * metadata) so the remove confirmation names what will actually go.
 * - Removal goes through [AddonManager.uninstall], which refuses genuine
 * built-ins and bundled uBlock; those report installed-but-not-removable
 * and the button reads "Installed in Oxide" instead of offering a remove
 * that would fail.
 * - Off in private browsing, like the other built-ins that handle page
 * content (the restriction is applied with retries and fails closed).
 * Installed at runtime start from GeckoEngine (not deferred: a page
 * opened in the first seconds must already carry the content script),
 * so no page load waits.
 *
 * Diagnostics: every stage also goes to logcat as Log.i("OxideAmo"..)
 * because DebugLog never reaches logcat (v41b: "no [amo] lines" proved
 * nothing either way). Stage names and booleans only — never a slug,
 * add-on ID, name or inventory. Expected sequence on an AMO add-on page:
 * install-called -> installed -> background-port-connected ->
 * background-hello -> stage=content-start -> stage=slug-ok ->
 * stage=guid-ok -> state ok=true installed=.. -> stage=state-ok-*.
 * The first missing line names the broken stage.
 */
object AmoBrandExtension {
    private const val APP = "oxide_amo_brand"
    private const val INSTALL_URI = "resource://android/assets/oxide_amo_brand/"
    private const val TAG = "OxideAmo"
    private const val MAX_INSTALL_ATTEMPTS = 3
    private const val INSTALL_RETRY_MS = 5_000L

    /** One diagnostics line to logcat (Log.i) and the in-app DebugLog. */
    private fun logAmo(message: String) {
        Log.i(TAG, "[amo] $message")
        DebugLog.add("amo", "[amo] $message", persist = false)
    }

    @Volatile
    private var runtime: GeckoRuntime? = null

    @Volatile
    private var backgroundPort: WebExtension.Port? = null

    /** Last amoState result logged, so the 10s poll logs changes only. */
    @Volatile
    private var lastLoggedState: String? = null

    /** Diagnostics stages the scripts may report. Names only. */
    private val DIAG_STAGES = setOf(
        "content-start", "slug-ok", "slug-none",
        "guid-ok", "guid-fail", "state-ok-installed",
        "state-ok-not-installed", "state-fail", "port-disconnect",
        "mozapi-present", "mozapi-absent", "mozapi-hit", "mozapi-miss",
        "content-connect", "sender-reject",
    )

    @Volatile
    private var installInFlightOrDone = false

    fun install(runtime: GeckoRuntime) {
        installAttempt(runtime, attempt = 0)
    }

    @Synchronized
    private fun installAttempt(runtime: GeckoRuntime, attempt: Int) {
        if (installInFlightOrDone && this.runtime === runtime) {
            logAmo("install-called already-installed-or-in-flight")
            return
        }
        installInFlightOrDone = true
        this.runtime = runtime
        logAmo("install-called attempt=$attempt")
        val controller = runtime.webExtensionController
        fun retryOrGiveUp(reason: String) {
            logAmo("install-failed attempt=$attempt reason=$reason")
            synchronized(this) { installInFlightOrDone = false }
            if (attempt + 1 < MAX_INSTALL_ATTEMPTS) {
                Handler(Looper.getMainLooper()).postDelayed(
                    { installAttempt(runtime, attempt + 1) },
                    INSTALL_RETRY_MS,
                )
            }
        }
        try {
            controller.installBuiltIn(INSTALL_URI).accept(
                { extension ->
                    if (extension == null) {
                        DebugLog.add("ext", "oxide_amo_brand install returned no extension")
                        retryOrGiveUp("no-extension")
                    } else {
                        logAmo(
                            "installed version=${extension.metaData?.version ?: "-"} " +
                                "enabled=${extension.metaData?.enabled ?: false} " +
                                "builtIn=${extension.isBuiltIn}",
                        )
                        // Runtime-level delegate: the background script's port.
                        // A per-session delegate would shadow it (Reader lesson).
                        // Registered under APP, which must match the
                        // background's connectNative("oxide_amo_brand").
                        extension.setMessageDelegate(object : WebExtension.MessageDelegate {
                            override fun onConnect(connected: WebExtension.Port) {
                                backgroundPort = connected
                                logAmo("background-port-connected")
                                connected.setDelegate(object : WebExtension.PortDelegate {
                                    override fun onPortMessage(message: Any, sender: WebExtension.Port) {
                                        if (backgroundPort !== sender) {
                                            logAmo("message-from-stale-port-dropped")
                                            return
                                        }
                                        val json = message as? JSONObject ?: run {
                                            logAmo("message-not-json-dropped")
                                            return
                                        }
                                        handle(json, sender)
                                    }

                                    override fun onDisconnect(disconnected: WebExtension.Port) {
                                        if (backgroundPort === disconnected) backgroundPort = null
                                        logAmo("background-port-disconnected")
                                    }
                                })
                            }
                        }, APP)
                        AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_amo_brand")
                    }
                },
                { error ->
                    DebugLog.add("ext", "oxide_amo_brand install failed: ${error?.javaClass?.simpleName}")
                    retryOrGiveUp(error?.javaClass?.simpleName ?: "unknown")
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "oxide_amo_brand install threw: ${t.javaClass.simpleName}")
            retryOrGiveUp(t.javaClass.simpleName ?: "unknown")
        }
    }

    /** Extension IDs are short, printable and whitespace-free; anything else is refused. */
    internal fun validAddonId(id: String): Boolean =
        id.isNotEmpty() && id.length <= 255 && id.none { it.isWhitespace() || it.isISOControl() }

    private fun handle(json: JSONObject, sender: WebExtension.Port) {
        val requestId = json.optLong("requestId", -1L)
        when (json.optString("type")) {
            "hello" -> {
                // Background diagnostics: API presence + reconnect history.
                // Counts and a bounded error string only; the error is
                // stripped of anything URL/ID-shaped before logging.
                val diag = json.optJSONObject("diag")
                val disconnects = diag?.optInt("disconnects", 0) ?: 0
                val lastError = diag?.optString("lastError")
                    ?.takeIf { it.isNotBlank() && it != "null" }
                    ?.replace(Regex("[^A-Za-z0-9 .:_/-]"), "?")
                    ?.take(120)
                val version = diag?.optString("version")
                    ?.takeIf { it.isNotBlank() && it != "null" }
                    ?.replace(Regex("[^A-Za-z0-9._-]"), "?")?.take(24)
                logAmo(
                    "background-hello connectNative=" +
                        "${diag?.optBoolean("connectNative", false) ?: false} " +
                        "version=${version ?: "-"} disconnects=$disconnects" +
                        (lastError?.let { " lastError=$it" } ?: ""),
                )
            }
            "amoDiag" -> {
                // Content-script stage report (once per page per stage).
                // Whitelisted names only; no slug/ID/inventory is logged.
                val stage = json.optString("stage")
                if (stage in DIAG_STAGES) {
                    logAmo("stage=$stage")
                } else {
                    logAmo("stage=unknown-dropped")
                }
            }
            "amoState" -> {
                val id = json.optString("id")
                if (!validAddonId(id)) {
                    logAmo("state-request-invalid-id")
                    reply(sender, stateReply(requestId, id, ok = false))
                    return
                }
                installedState(id) { state ->
                    // Booleans only, on change: never the ID being asked
                    // about (that is the page the user is viewing).
                    val label = if (state == null) {
                        "ok=false"
                    } else {
                        "ok=true installed=${state.installed} removable=${state.removable}"
                    }
                    if (label != lastLoggedState) {
                        lastLoggedState = label
                        logAmo("state $label")
                    }
                    reply(sender, stateReply(requestId, id, ok = state != null, state = state))
                }
            }
            "amoRemove" -> {
                val id = json.optString("id")
                val rt = runtime
                if (!validAddonId(id) || rt == null) {
                    reply(sender, removedReply(requestId, id, ok = false))
                    return
                }
                // Native confirmation, bound to this ID and naming the
                // add-on: the content-script confirm alone is not trusted.
                installedState(id) { state ->
                    if (state == null || !state.installed || !state.removable) {
                        reply(sender, removedReply(requestId, id, ok = state != null && !state.installed, state = state))
                        return@installedState
                    }
                    val activity = ActivityHolder.current()
                    if (activity == null) {
                        reply(sender, removedReply(requestId, id, ok = false, state = state))
                        return@installedState
                    }
                    activity.runOnUiThread {
                        val name = state.name.ifBlank { id }.take(120)
                        android.app.AlertDialog.Builder(activity)
                            .setTitle("Remove add-on?")
                            .setMessage("Remove \u201c$name\u201d from Oxide?")
                            .setPositiveButton("Remove") { _, _ ->
                                removeAddon(sender, requestId, id, rt)
                            }
                            .setNegativeButton("Cancel") { _, _ ->
                                reply(sender, removedReply(requestId, id, ok = false, state = state))
                            }
                            .setOnCancelListener {
                                reply(sender, removedReply(requestId, id, ok = false, state = state))
                            }
                            .show()
                    }
                }
            }
            // Anything else from the background is not part of the protocol.
        }
    }

    private fun removeAddon(sender: WebExtension.Port, requestId: Long, id: String, rt: GeckoRuntime) {
                // AddonManager.uninstall refuses built-ins and bundled uBlock,
                // so a remove request can never take out an Oxide module.
                AddonManager.uninstall(rt, id) { removed ->
                    if (!removed) {
                        // Already gone (removed from Extensions meanwhile) is
                        // success from the button's point of view, not an
                        // error to alert about; still installed is a failure.
                        installedState(id) { state ->
                            val gone = state != null && !state.installed
                            reply(sender, removedReply(requestId, id, ok = gone, state = state))
                        }
                    } else {
                        // Answer with the fresh state so the button flips back
                        // to "Add to Oxide" only once the engine agrees it is gone.
                        installedState(id) { state ->
                            reply(
                                sender,
                                removedReply(requestId, id, ok = true, state = state),
                            )
                        }
                    }
                }
    }

    /** Installed state for one ID, or null when the engine could not list add-ons. */
    private fun installedState(id: String, onDone: (State?) -> Unit) {
        val rt = runtime
        if (rt == null) {
            onDone(null)
            return
        }
        try {
            rt.webExtensionController.list().accept(
                { extensions ->
                    val ext = extensions?.firstOrNull { it.id == id }
                    onDone(
                        State(
                            installed = ext != null,
                            removable = ext != null && !ext.isBuiltIn && !AddonManager.isBundled(id),
                            enabled = ext?.metaData?.enabled ?: false,
                            name = ext?.metaData?.name?.takeIf { it.isNotBlank() } ?: "",
                            version = ext?.metaData?.version ?: "",
                        ),
                    )
                },
                { error ->
                    logAmo("state-list-failed reason=${error?.javaClass?.simpleName}")
                    DebugLog.add("ext", "amo state list failed: ${error?.javaClass?.simpleName}")
                    onDone(null)
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "amo state list threw: ${t.javaClass.simpleName}")
            onDone(null)
        }
    }

    private data class State(
        val installed: Boolean,
        val removable: Boolean,
        val enabled: Boolean,
        val name: String,
        val version: String,
    )

    private fun stateReply(requestId: Long, id: String, ok: Boolean, state: State? = null): JSONObject =
        JSONObject()
            .put("type", "amoState")
            .put("requestId", requestId)
            .put("id", id)
            .put("ok", ok)
            .put("installed", state?.installed ?: false)
            .put("removable", state?.removable ?: false)
            .put("enabled", state?.enabled ?: false)
            .put("name", state?.name ?: "")
            .put("version", state?.version ?: "")

    private fun removedReply(requestId: Long, id: String, ok: Boolean, state: State? = null): JSONObject =
        stateReply(requestId, id, ok, state).put("type", "amoRemoved")

    private fun reply(sender: WebExtension.Port, message: JSONObject) {
        try {
            sender.postMessage(message)
        } catch (_: Throwable) {
            if (backgroundPort === sender) backgroundPort = null
        }
    }
}
