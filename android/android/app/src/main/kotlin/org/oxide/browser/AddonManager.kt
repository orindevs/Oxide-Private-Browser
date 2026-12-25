package org.oxide.browser

import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.WebExtension
import org.mozilla.geckoview.WebExtensionController
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.URI
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.ZipFile

/**
 * Add-ons on the GeckoView engine (rebuilt as the Extensions & Add-ons manager).
 *
 * - Store links: only addons.mozilla.org over https (unchanged). A store install is
 * refused with error "tor_active" while Tor is starting/running/recovering, because
 * webExtensionController.install(url) fetches through Gecko with no proxy parameter and
 * no Tor-routed install path exists; installing a local .xpi file (no network) still works.
 * - Local files: a .xpi picked from storage is allowed. It is copied into the app cache and must carry a
 * Mozilla signature in release builds. Gecko enforces the signature as well.
 * - Manual installs show the install sheet (the prompt is answered by the user). No open prompt means refused.
 * A prompt nobody answers is refused after [PROMPT_TIMEOUT_MS], and when the Dart listener goes away.
 * - Onboarding installs are answered at once, with no sheet, but only through a single-use token bound to the
 * expected extension ID (see [beginAutoApprove]): a prompt for any other ID always goes to the sheet, so a
 * concurrent install can never ride on an onboarding/uBlock window. uBlock gets private access, the others do not.
 * - Private access for one extension = master switch "Extensions in private tabs" AND that extension's own choice.
 * uBlock defaults to on. Every other extension defaults to off. Onion (Tor) tabs run in Gecko private mode.
 * Switch changes are saved durably (commit) and reported only after Gecko has applied them (one retry).
 * - Icons: cached as cacheDir/ext_icons/<id>_<version>.png, from metaData.icon at 96 px.
 * There is no store fallback: asking AMO would disclose the installed-extension inventory (and could race Tor),
 * so an extension with no engine icon gets the letter monogram.
 * - uBlock Origin is ON by default (owner choice, superseding the earlier suggestion-only rule):
 * a fresh install and an existing user who never chose get it installed+enabled in the background
 * (UBlockExtension). An explicit user OFF is persisted here ([ublockChoice]) and always wins;
 * a pre-default copy found installed-but-disabled is read as that opt-out (see UBlockExtension).
 * - Built-in modules (oxide-*@oxide.browser, isBuiltIn) are never listed and never removed. A user-installed
 * extension that merely claims an oxide-* ID is not internal: its install prompt is refused, and if one is
 * already installed it is listed, follows the private switches, and can be removed.
 */
object AddonManager {
    const val STORE_HOST = "addons.mozilla.org"

    private const val PREFS = "oxide_addons"
    private const val KEY_PRIVATE = "private_allowed"
    private const val KEY_EXT_PRIVATE_PREFIX = "ext_private_"
    /** Explicit uBlock choice: "on"/"off"; absent = the user never chose (default-on applies). */
    private const val KEY_UBLOCK_CHOICE = "ublock_user_choice"
    /** True once uBlock has been observed/installed under the default-on regime. */
    private const val KEY_UBLOCK_SEEN = "ublock_seen_installed"
    /** "store" only when uBlock arrived via the AMO ublock-origin slug /
     *  Oxide's own store install; "untrusted" for a local/other-slug .xpi
     *  merely claiming uBlock's ID. Absent + seen = legacy trusted install. */
    private const val KEY_UBLOCK_PROVENANCE = "ublock_provenance"
    private const val MAX_LOCAL_BYTES = 50L * 1024 * 1024
    private const val ICON_PX = 96
    /** The icon read gives up after this long, so the prompt is never held up by an icon. */
    private const val ICON_WAIT_MS = 3000L
    private const val ICON_DIR = "ext_icons"
    /** A cached icon larger than this is treated as torn/corrupt and read again. */
    private const val MAX_CACHED_ICON_BYTES = 2L * 1024 * 1024
    /** An unanswered install prompt is refused after this long, so the install cannot hang forever. */
    private const val PROMPT_TIMEOUT_MS = 5 * 60 * 1000L
    /** An auto-approve token dies after this long even if its install never completes. */
    private const val AUTO_APPROVE_TTL_MS = 5 * 60 * 1000L
    /** Delay before the one retry of a failed private-access apply. */
    private const val PRIVATE_RETRY_MS = 1000L

    /**
     * The Step 4 onboarding add-ons other than uBlock (lib/screens/onboarding_screen.dart `_kOnboardingAddons`),
     * by extension ID. An onboarding install without an explicit expected ID may auto-approve only these;
     * anything else goes to the sheet. Keep in step with the Dart list.
     */
    private val CURATED_ONBOARDING_IDS = setOf(
        "gdpr@cavi.au.dk", // Consent-O-Matic
        "addon@darkreader.org", // Dark Reader
        "sponsorBlocker@ajay.app", // SponsorBlock
        "jid1-BoFifL9Vbdl2zQ@jetpack", // Decentraleyes
    )

    private val main = Handler(Looper.getMainLooper())

    /** Saved preferences. Set by [loadPrefs] before any add-on is touched. */
    @Volatile
    private var prefs: SharedPreferences? = null

    @Volatile
    private var appContext: Context? = null

    /** The master switch "Extensions in private tabs". On by default. */
    @Volatile
    var privateAllowed: Boolean = true
        private set

    /**
     * One single-use auto-approval, bound to the extension IDs it may approve. Created just before the
     * expected install starts, consumed by the first matching prompt, and removed when the install
     * finishes, throws, or [AUTO_APPROVE_TTL_MS] passes — whichever comes first. It can never approve
     * an ID it was not created for, and never more than one prompt.
     */
    class AutoApproveToken internal constructor(
        val expectedIds: Set<String>,
        val privateAccess: Boolean,
        val expiresAtMs: Long,
    )

    /** Outstanding auto-approve tokens. Guarded by `this`. */
    private val autoApproveTokens = mutableListOf<AutoApproveToken>()

    fun beginAutoApprove(expectedIds: Set<String>, privateAccess: Boolean): AutoApproveToken {
        val token = AutoApproveToken(expectedIds, privateAccess, System.currentTimeMillis() + AUTO_APPROVE_TTL_MS)
        synchronized(this) {
            purgeExpiredTokensLocked()
            autoApproveTokens.add(token)
        }
        // Even a GeckoResult that never completes cannot leave approval switched on.
        main.postDelayed({ endAutoApprove(token) }, AUTO_APPROVE_TTL_MS)
        return token
    }

    fun endAutoApprove(token: AutoApproveToken?) {
        if (token == null) return
        synchronized(this) { autoApproveTokens.remove(token) }
    }

    private fun purgeExpiredTokensLocked() {
        val now = System.currentTimeMillis()
        autoApproveTokens.removeAll { it.expiresAtMs <= now }
    }

    /** Consumes and returns the token that may approve [id], or null when no live token covers it. */
    private fun consumeAutoApprove(id: String): AutoApproveToken? = synchronized(this) {
        purgeExpiredTokensLocked()
        val token = autoApproveTokens.firstOrNull { id in it.expectedIds }
        if (token != null) autoApproveTokens.remove(token)
        token
    }

    /** Reads the saved switches. Called before any extension is installed, so the first launch already follows them. */
    fun loadPrefs(context: Context) {
        appContext = context.applicationContext
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        privateAllowed = p.getBoolean(KEY_PRIVATE, true)
    }

    private fun prefs(context: Context): SharedPreferences =
        prefs ?: context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).also { prefs = it }

    /** True only for a uBlock copy with store provenance (or a legacy
     *  pre-provenance install already seen under the default-on regime). */
    fun ublockProvenanceTrusted(): Boolean = when (prefs?.getString(KEY_UBLOCK_PROVENANCE, null)) {
        "store" -> true
        "untrusted" -> false
        else -> ublockSeenInstalled()
    }

    fun markUblockProvenance(trusted: Boolean) {
        try {
            prefs?.edit()?.putString(
                KEY_UBLOCK_PROVENANCE, if (trusted) "store" else "untrusted",
            )?.commit()
        } catch (_: Throwable) {
        }
    }

    /** Default private access: provenanced uBlock on, every other extension off. */
    private fun defaultPrivateChoice(id: String): Boolean =
        id == UBlockExtension.ID && ublockProvenanceTrusted()

    /** The row's own "Allow in Private & Tor Tabs" choice, with its default. */
    fun privateChoice(id: String): Boolean =
        prefs?.getBoolean(KEY_EXT_PRIVATE_PREFIX + id, defaultPrivateChoice(id)) ?: defaultPrivateChoice(id)

    /** Effective private access for one extension: the master switch AND its own choice. */
    fun effectivePrivate(id: String): Boolean = privateAllowed && privateChoice(id)

    /** The user's explicit uBlock choice; NEVER_CHOSEN means default-on applies. */
    enum class UBlockChoice { NEVER_CHOSEN, ON, OFF }

    fun ublockChoice(): UBlockChoice = when (prefs?.getString(KEY_UBLOCK_CHOICE, null)) {
        "on" -> UBlockChoice.ON
        "off" -> UBlockChoice.OFF
        else -> UBlockChoice.NEVER_CHOSEN
    }

    /** Records an explicit uBlock on/off durably. Returns false when it could not be saved. */
    fun recordUblockChoice(on: Boolean): Boolean = try {
        prefs?.edit()?.putString(KEY_UBLOCK_CHOICE, if (on) "on" else "off")?.commit() ?: false
    } catch (_: Throwable) {
        false
    }

    /**
     * True once uBlock has been seen installed (or installed by Oxide) under the
     * default-on regime. Distinguishes "our default install landed disabled"
     * (re-enable it) from a pre-default installed-but-disabled copy, which is
     * the only record of an old opt-out and must stay off.
     */
    fun ublockSeenInstalled(): Boolean = prefs?.getBoolean(KEY_UBLOCK_SEEN, false) ?: false

    fun markUblockSeenInstalled() {
        try {
            prefs?.edit()?.putBoolean(KEY_UBLOCK_SEEN, true)?.apply()
        } catch (_: Throwable) {
            // Best effort: worst case a disabled default install is read as an
            // opt-out next launch and the user turns it on in Extensions.
        }
    }

    /**
     * Saves the master switch durably, then applies it to every extension the user installed, uBlock included.
     * [onDone] reports true only once the save is on disk and Gecko has applied the change to all of them.
     */
    fun setPrivateAllowed(context: Context, runtime: GeckoRuntime, on: Boolean, onDone: (Boolean) -> Unit) {
        val previous = privateAllowed
        privateAllowed = on
        val saved = try {
            prefs(context).edit().putBoolean(KEY_PRIVATE, on).commit()
        } catch (_: Throwable) {
            false
        }
        if (!saved) {
            privateAllowed = previous
            DebugLog.add("ext", "private master switch could not be saved")
            onDone(false)
            return
        }
        applyPrivateToAll(runtime) { ok -> onDone(ok) }
    }

    /**
     * Applies the effective private access to each extension the user can see. Genuine built-ins are skipped;
     * a user-installed extension claiming an oxide-* ID is not. [onDone] (when given) is true only when the
     * list read and every apply succeeded.
     */
    fun applyPrivateToAll(runtime: GeckoRuntime, onDone: ((Boolean) -> Unit)? = null) {
        try {
            runtime.webExtensionController.list().accept(
                { exts ->
                    val visible = (exts ?: emptyList()).filter { !it.isBuiltIn }
                    if (visible.isEmpty()) {
                        onDone?.invoke(true)
                        return@accept
                    }
                    val left = AtomicInteger(visible.size)
                    val allOk = AtomicBoolean(true)
                    for (ext in visible) {
                        applyPrivate(runtime, ext) { ok ->
                            if (!ok) allOk.set(false)
                            if (left.decrementAndGet() == 0) onDone?.invoke(allOk.get())
                        }
                    }
                },
                { error ->
                    DebugLog.add("ext", "extension list failed: ${error?.message}")
                    onDone?.invoke(false)
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "extension list threw: ${t.javaClass.simpleName}")
            onDone?.invoke(false)
        }
    }

    /**
     * Pushes the effective private access (master AND per-extension) to one extension, retrying once.
     * [onDone] (when given) reports whether Gecko actually applied it.
     */
    fun applyPrivate(runtime: GeckoRuntime, ext: WebExtension, onDone: ((Boolean) -> Unit)? = null) {
        applyPrivateAttempt(runtime, ext, attempt = 0, onDone = onDone)
    }

    private fun applyPrivateAttempt(runtime: GeckoRuntime, ext: WebExtension, attempt: Int, onDone: ((Boolean) -> Unit)?) {
        BootLogger.log("ext", "private access step start") // BOOT_DEBUG
        // Read the switches again on each attempt, so a retry never re-applies a stale value.
        val wanted = effectivePrivate(ext.id)
        val onFailure = { error: Throwable? ->
            if (attempt < 1) {
                DebugLog.add("ext", "private access failed for ${ext.id}, retrying: ${error?.message}")
                main.postDelayed({ applyPrivateAttempt(runtime, ext, attempt + 1, onDone) }, PRIVATE_RETRY_MS)
            } else {
                BootLogger.log("ext", "private access step error: ${error?.javaClass?.simpleName}") // BOOT_DEBUG
                DebugLog.add("ext", "private access failed for ${ext.id}: ${error?.message}")
                onDone?.invoke(false)
            }
        }
        try {
            runtime.webExtensionController.setAllowedInPrivateBrowsing(ext, wanted).accept(
                {
                    BootLogger.log("ext", "private access step ok") // BOOT_DEBUG
                    onDone?.invoke(true)
                },
                { error -> onFailure(error) },
            )
        } catch (t: Throwable) {
            onFailure(t)
        }
    }

    /**
     * Keeps a built-in module out of private browsing, with retries. If the restriction still cannot be
     * applied the built-in is disabled rather than left running in private/Tor tabs in an unknown state
     * (fail closed). Manifests carrying `incognito: "not_allowed"` would be the belt to this brace.
     */
    fun restrictBuiltInFromPrivate(runtime: GeckoRuntime, ext: WebExtension, label: String) {
        restrictBuiltInAttempt(runtime, ext, label, attempt = 0)
    }

    private fun restrictBuiltInAttempt(runtime: GeckoRuntime, ext: WebExtension, label: String, attempt: Int) {
        val controller = runtime.webExtensionController
        val onFailure = { error: Throwable? ->
            if (attempt < 2) {
                DebugLog.add("ext", "$label private restriction failed, retrying: ${error?.javaClass?.simpleName}")
                main.postDelayed({ restrictBuiltInAttempt(runtime, ext, label, attempt + 1) }, PRIVATE_RETRY_MS)
            } else {
                DebugLog.add("ext", "$label private restriction failed; disabling it (fail closed)")
                try {
                    // Source 2 = EnableSource.APP (GeckoView 162), as in UBlockExtension.
                    controller.disable(ext, 2).accept(
                        { _ -> DebugLog.add("ext", "$label disabled after private restriction failure") },
                        { e -> DebugLog.add("ext", "$label disable failed: ${e?.javaClass?.simpleName}") },
                    )
                } catch (t: Throwable) {
                    DebugLog.add("ext", "$label disable threw: ${t.javaClass.simpleName}")
                }
            }
        }
        try {
            controller.setAllowedInPrivateBrowsing(ext, false).accept(
                { _ -> },
                { error -> onFailure(error) },
            )
        } catch (t: Throwable) {
            onFailure(t)
        }
    }

    /**
     * The per-extension switch "Allow in Private & Tor Tabs". Saved durably, then applied (master still
     * applies on top); [onDone] is true only once both have happened.
     */
    fun setExtPrivate(context: Context, runtime: GeckoRuntime, id: String, on: Boolean, onDone: (Boolean) -> Unit) {
        try {
            runtime.webExtensionController.list().accept(
                { exts ->
                    val ext = exts?.firstOrNull { it.id == id && !it.isBuiltIn }
                    if (ext == null) {
                        onDone(false)
                        return@accept
                    }
                    val saved = try {
                        prefs(context).edit().putBoolean(KEY_EXT_PRIVATE_PREFIX + id, on).commit()
                    } catch (_: Throwable) {
                        false
                    }
                    if (!saved) {
                        DebugLog.add("ext", "private choice for $id could not be saved")
                        onDone(false)
                        return@accept
                    }
                    applyPrivate(runtime, ext) { ok -> onDone(ok) }
                },
                { _ -> onDone(false) },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "extension list threw: ${t.javaClass.simpleName}")
            onDone(false)
        }
    }

    /** Set by the bridge. Receives prompt requests for the Dart side. */
    @Volatile
    var onPrompt: ((Map<String, Any?>) -> Unit)? = null

    private class PendingPrompt(
        val result: GeckoResult<WebExtension.PermissionPromptResponse>,
        val timeout: Runnable,
    )

    /** Prompts waiting for the sheet. Guarded by `this`. */
    private val pending = HashMap<Int, PendingPrompt>()
    private var nextPromptId = 1

    private fun refused(): WebExtension.PermissionPromptResponse =
        WebExtension.PermissionPromptResponse(false, false, false)

    /**
     * Sets the install prompt. Call once after the runtime is created. Also reconciles Gecko's stored
     * private-access state with the saved switches, so a change that failed (or was killed) last run
     * does not silently persist.
     */
    fun attach(runtime: GeckoRuntime) {
        runtime.webExtensionController.setPromptDelegate(object : WebExtensionController.PromptDelegate {
            override fun onInstallPromptRequest(
                extension: WebExtension,
                permissions: Array<String>,
                origins: Array<String>,
                dataCollectionPermissions: Array<String>,
            ): GeckoResult<WebExtension.PermissionPromptResponse>? {
                // The oxide-* namespace is reserved for built-ins. A user-installed extension claiming
                // one is refused outright, never sheeted and never auto-approved.
                if (!extension.isBuiltIn && isOxideInternal(extension.id)) {
                    DebugLog.add("ext", "refused install claiming a reserved Oxide id")
                    return GeckoResult.fromValue(refused())
                }
                // Auto-approval only through a live single-use token bound to this exact ID (onboarding
                // and the uBlock onboarding install). Every other prompt goes to the sheet.
                consumeAutoApprove(extension.id)?.let { token ->
                    return GeckoResult.fromValue(
                        WebExtension.PermissionPromptResponse(true, token.privateAccess, true),
                    )
                }
                val result = GeckoResult<WebExtension.PermissionPromptResponse>()
                val listener = onPrompt
                if (listener == null) {
                    // Nobody can answer: refuse.
                    result.complete(refused())
                    return result
                }
                val id = synchronized(this@AddonManager) {
                    val next = nextPromptId++
                    val timeout = Runnable {
                        DebugLog.add("ext", "install prompt timed out; refused")
                        answerPrompt(next, false)
                    }
                    pending[next] = PendingPrompt(result, timeout)
                    main.postDelayed(timeout, PROMPT_TIMEOUT_MS)
                    next
                }
                val meta = extension.metaData
                iconFor(extension) { iconPath ->
                    // The prompt may already have timed out or been refused (listener gone) while the
                    // icon was read; never show a sheet for a dead prompt.
                    val stillPending = synchronized(this@AddonManager) { pending.containsKey(id) }
                    if (!stillPending) return@iconFor
                    try {
                        listener(
                            mapOf(
                                "promptId" to id,
                                "id" to extension.id,
                                "uuid" to uuidFor(extension),
                                "permissions" to permissions.toList(),
                                "origins" to origins.toList(),
                                "dataCollectionPermissions" to dataCollectionPermissions.toList(),
                                "name" to (meta?.name?.takeIf { it.isNotBlank() } ?: extension.id),
                                "creator" to (meta?.creatorName ?: ""),
                                "version" to (meta?.version ?: ""),
                                "description" to (meta?.description ?: ""),
                                "iconPath" to iconPath,
                            ),
                        )
                    } catch (t: Throwable) {
                        DebugLog.add("ext", "install prompt delivery failed: ${t.javaClass.simpleName}; refused")
                        answerPrompt(id, false)
                    }
                }
                return result
            }
        })
        applyPrivateToAll(runtime)
    }

    /** Called from Dart when the user answers the prompt. Unknown ids are ignored. */
    fun answerPrompt(promptId: Int, allow: Boolean) {
        val prompt = synchronized(this) { pending.remove(promptId) } ?: return
        main.removeCallbacks(prompt.timeout)
        runCatching {
            prompt.result.complete(WebExtension.PermissionPromptResponse(allow, false, false))
        }
    }

    /** Refuses every outstanding prompt. Called when the Dart prompt listener goes away. */
    fun refuseAllPrompts() {
        val all = synchronized(this) {
            val values = pending.values.toList()
            pending.clear()
            values
        }
        for (prompt in all) {
            main.removeCallbacks(prompt.timeout)
            runCatching { prompt.result.complete(refused()) }
        }
        if (all.isNotEmpty()) DebugLog.add("ext", "refused ${all.size} install prompt(s): listener gone")
    }

    /** True for the add-on file link on the store ("Add to Firefox" target). Same rule as Dart. */
    fun isStoreInstallLink(url: String): Boolean {
        if (refusalFor(url) != null) return false
        val path = try { URI(url).path.orEmpty().lowercase() } catch (_: Throwable) { return false }
        return path.endsWith(".xpi") || path.contains("/downloads/file/")
    }

    /** Returns null when the url is allowed, or the reason it is refused. Store links only. */
    fun refusalFor(url: String): String? {
        val uri = try { URI(url) } catch (_: Throwable) { return "bad_url" }
        if (uri.scheme != "https") return "not_https"
        if (uri.host != STORE_HOST) return "not_store"
        return null
    }

    /** Bundled by Oxide itself (uBlock). The Extensions screen lists it but does not offer Remove. */
    fun isBundled(id: String): Boolean = id == UBlockExtension.ID && ublockProvenanceTrusted()

    /** Oxide's own built-in module IDs (oxide-*@oxide.browser). Internal only together with isBuiltIn. */
    fun isOxideInternal(id: String): Boolean = id.startsWith("oxide-") && id.endsWith("@oxide.browser")

    /**
     * Removes an extension that installed under an unexpected/reserved ID and reports whether the removal
     * itself succeeded, so a corrective uninstall that fails is never silently swallowed.
     */
    private fun removeUnexpected(runtime: GeckoRuntime, ext: WebExtension, reason: String, done: (Boolean) -> Unit) {
        DebugLog.add("ext", "removing extension installed with $reason")
        try {
            runtime.webExtensionController.uninstall(ext).accept(
                { _ -> done(true) },
                { error ->
                    DebugLog.add("ext", "corrective uninstall failed: ${error?.javaClass?.simpleName}: ${error?.message}")
                    done(false)
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "corrective uninstall threw: ${t.javaClass.simpleName}")
            done(false)
        }
    }

    /**
     * Installs from a store link. [onboarding] = true marks an onboarding install (auto-approved, no sheet),
     * bound by token to [expectedId] when Dart supplies it, otherwise to the curated onboarding IDs only.
     * Otherwise the install goes through the manager method and the sheet asks the user.
     * The reply carries `privateApplied`: false when the extension installed but its private-access
     * setting could not be applied (the saved switches are reconciled again at next startup).
     */
    fun install(
        runtime: GeckoRuntime,
        url: String,
        onboarding: Boolean = false,
        expectedId: String? = null,
        onDone: (Map<String, Any?>) -> Unit,
    ) {
        refusalFor(url)?.let { return onDone(mapOf("ok" to false, "error" to it)) }
        // Defence in depth (Dart already refuses): Gecko fetches the .xpi itself
        // and there is no way to route that fetch through Tor, so refuse while Tor is on
        // rather than reveal the real IP to addons.mozilla.org. Onboarding installs are
        // refused too; they run before Tor in the normal flow.
        if (TorRouteExtension.isTorActive()) {
            return onDone(mapOf("ok" to false, "error" to "tor_active"))
        }
        val expectedIds: Set<String>? = if (!onboarding) {
            null
        } else if (expectedId == null) {
            CURATED_ONBOARDING_IDS
        } else if (expectedId in CURATED_ONBOARDING_IDS || expectedId == UBlockExtension.ID) {
            setOf(expectedId)
        } else {
            // Onboarding may only auto-approve the curated set; anything else is refused before it starts.
            return onDone(mapOf("ok" to false, "error" to "unexpected_id"))
        }
        val method = if (onboarding) WebExtensionController.INSTALLATION_METHOD_ONBOARDING
        else WebExtensionController.INSTALLATION_METHOD_MANAGER
        val token = expectedIds?.let { beginAutoApprove(it, privateAccess = expectedId == UBlockExtension.ID) }
        // uBlock compiles its lists the moment Gecko installs it: stand Shield
        // down (freeing its engine) BEFORE the install starts, never after, so
        // the two engines are never resident together (OOM). A failed
        // install restores the previous stand-down state.
        // Only the AMO ublock-origin slug proves provenance; an expected
        // ID or another slug claiming uBlock's ID does not stand Shield down.
        val isUblockInstall = url.contains("/ublock-origin/")
        // A non-manual (onboarding/default) uBlock install never overrides an
        // explicit opt-out; a manual store install is itself the explicit ON.
        if (isUblockInstall && onboarding && ublockChoice() == UBlockChoice.OFF) {
            return onDone(mapOf("ok" to false, "error" to "opted_out"))
        }
        val ublockWasEnabled = UBlockExtension.installedAndEnabled
        if (isUblockInstall) UBlockExtension.noteEnabledState(true)
        val settled = AtomicBoolean(false)
        val finish = { result: Map<String, Any?> ->
            if (settled.compareAndSet(false, true)) {
                endAutoApprove(token)
                if (isUblockInstall && result["ok"] != true) {
                    UBlockExtension.noteEnabledState(ublockWasEnabled)
                }
                onDone(result)
            }
        }
        try {
            runtime.webExtensionController.install(url, method).accept(
                { extension ->
                    when {
                        extension == null ->
                            finish(mapOf("ok" to false, "error" to "install_failed"))
                        !extension.isBuiltIn && isOxideInternal(extension.id) ->
                            removeUnexpected(runtime, extension, "a reserved Oxide id") { removed ->
                                finish(
                                    mapOf(
                                        "ok" to false,
                                        "error" to if (removed) "reserved_id" else "reserved_id_uninstall_failed",
                                    ),
                                )
                            }
                        expectedIds != null && extension.id !in expectedIds ->
                            removeUnexpected(runtime, extension, "an unexpected id") { removed ->
                                finish(
                                    mapOf(
                                        "ok" to false,
                                        "error" to if (removed) "unexpected_id" else "unexpected_id_uninstall_failed",
                                    ),
                                )
                            }
                        else -> {
                            if (extension.id == UBlockExtension.ID) {
                                markUblockProvenance(isUblockInstall)
                                if (isUblockInstall) {
                                    markUblockSeenInstalled()
                                    UBlockExtension.noteEnabledState(extension.metaData?.enabled == true)
                                    // A manual store install is an explicit ON; an
                                    // onboarding/default install is not a user choice.
                                    if (!onboarding) recordUblockChoice(true)
                                } else {
                                    UBlockExtension.noteEnabledState(false)
                                }
                            }
                            applyPrivate(runtime, extension) { applied ->
                                finish(mapOf("ok" to true, "id" to extension.id, "uuid" to uuidFor(extension), "privateApplied" to applied))
                            }
                        }
                    }
                },
                { error ->
                    finish(mapOf("ok" to false, "error" to (error?.message ?: "install_failed")))
                },
            )
        } catch (t: Throwable) {
            // A synchronous throw must never leave auto-approval switched on.
            DebugLog.add("ext", "install threw: ${t.javaClass.simpleName}")
            finish(mapOf("ok" to false, "error" to "install_failed"))
        }
    }

    /**
     * Installs an .xpi the user picked from storage (decided: local signed files are allowed).
     * The file is copied into the app cache first. Release builds refuse a file without a Mozilla signature.
     */
    fun installLocal(context: Context, runtime: GeckoRuntime, uriString: String, onDone: (Map<String, Any?>) -> Unit) {
        Thread {
            val dir = File(context.cacheDir, "addons").apply { mkdirs() }
            // A unique temp name: concurrent picks can never copy over (or delete) each other's file.
            val dest = try {
                File.createTempFile("pick-", ".xpi", dir)
            } catch (_: Throwable) {
                return@Thread finish(onDone, mapOf("ok" to false, "error" to "read_failed"))
            }
            val copyError: String? = try {
                val input = context.contentResolver.openInputStream(Uri.parse(uriString))
                if (input == null) {
                    "read_failed"
                } else {
                    input.use { src -> dest.outputStream().use { out -> copyCapped(src, out) } }
                    null
                }
            } catch (_: TooLargeFile) {
                "too_large"
            } catch (_: Throwable) {
                "read_failed"
            }
            if (copyError != null) {
                dest.delete()
                return@Thread finish(onDone, mapOf("ok" to false, "error" to copyError))
            }
            if (isRelease(context) && !carriesMozillaSignature(dest)) {
                dest.delete()
                return@Thread finish(onDone, mapOf("ok" to false, "error" to "unsigned"))
            }
            // A picked uBlock .xpi compiles its lists on install like the store
            // copy: peek at the manifest id so Shield can stand down first.
            val pickedUblock = xpiDeclaresId(dest, UBlockExtension.ID)
            main.post {
                // A local .xpi claiming uBlock's ID is an ordinary
                // extension: no Shield stand-down, no private default,
                // removable. Only store provenance earns uBlock treatment.
                val ublockWasEnabled = UBlockExtension.installedAndEnabled
                val settled = AtomicBoolean(false)
                val done = { result: Map<String, Any?> ->
                    if (settled.compareAndSet(false, true)) {
                        dest.delete()
                        if (pickedUblock && result["ok"] != true) {
                            UBlockExtension.noteEnabledState(ublockWasEnabled)
                        }
                        onDone(result)
                    }
                }
                try {
                    runtime.webExtensionController.install(
                        "file://" + dest.absolutePath,
                        WebExtensionController.INSTALLATION_METHOD_FROM_FILE,
                    ).accept(
                        { extension ->
                            when {
                                extension == null ->
                                    done(mapOf("ok" to false, "error" to "install_failed"))
                                !extension.isBuiltIn && isOxideInternal(extension.id) ->
                                    removeUnexpected(runtime, extension, "a reserved Oxide id") { removed ->
                                        done(
                                            mapOf(
                                                "ok" to false,
                                                "error" to if (removed) "reserved_id" else "reserved_id_uninstall_failed",
                                            ),
                                        )
                                    }
                                else -> {
                                    if (extension.id == UBlockExtension.ID) {
                                        markUblockProvenance(false)
                                        UBlockExtension.noteEnabledState(false)
                                    }
                                    applyPrivate(runtime, extension) { applied ->
                                        done(mapOf("ok" to true, "id" to extension.id, "uuid" to uuidFor(extension), "privateApplied" to applied))
                                    }
                                }
                            }
                        },
                        { error ->
                            done(mapOf("ok" to false, "error" to (error?.message ?: "install_failed")))
                        },
                    )
                } catch (t: Throwable) {
                    DebugLog.add("ext", "local install threw: ${t.javaClass.simpleName}")
                    done(mapOf("ok" to false, "error" to "install_failed"))
                }
            }
        }.start()
    }

    /**
     * Lists the user's extensions. Genuine built-in modules (including Oxide's own) and system routing
     * extensions are left out; a user-installed extension claiming an oxide-* ID is listed like any other.
     * Icons are cached first, so the reply carries iconPath (or null). An engine failure reports null,
     * never an empty list, so Dart can keep the previous list instead of claiming nothing is installed.
     */
    fun list(runtime: GeckoRuntime, onDone: (List<Map<String, Any?>>?) -> Unit) {
        BootLogger.log("ext", "AddonManager.list start") // BOOT_DEBUG
        try {
            runtime.webExtensionController.list().accept(
                { extensions ->
                    val visible = (extensions ?: emptyList()).filter { !it.isBuiltIn }
                    BootLogger.log("ext", "AddonManager.list end: visible=${visible.size}") // BOOT_DEBUG
                    if (visible.isEmpty()) {
                        onDone(emptyList())
                        return@accept
                    }
                    val rows = arrayOfNulls<Map<String, Any?>>(visible.size)
                    val left = AtomicInteger(visible.size)
                    visible.forEachIndexed { index, ext ->
                        iconFor(ext) { iconPath ->
                            rows[index] = rowFor(ext, iconPath)
                            if (left.decrementAndGet() == 0) onDone(rows.filterNotNull())
                        }
                    }
                },
                { error ->
                    DebugLog.add("ext", "extension list failed: ${error?.javaClass?.simpleName}: ${error?.message}")
                    onDone(null)
                },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "extension list threw: ${t.javaClass.simpleName}")
            onDone(null)
        }
    }

    /** uuid to name, for DebugLog lines only. Filled by [rowFor]. No address is kept. */
    @Volatile private var nameByUuid: Map<String, String> = emptyMap()

    /** The extension's name for a moz-extension:// URL, or "unknown". Used in DebugLog lines only. */
    fun nameForExtensionUrl(url: String?): String {
        val uuid = url?.removePrefix("moz-extension://")?.substringBefore('/')?.substringBefore('?') ?: return "unknown"
        return nameByUuid[uuid] ?: "unknown"
    }

    /**
     * The moz-extension:// host (extension UUID), or null when it cannot be known.
     * The only source among the GeckoView APIs this codebase already uses is
     * metaData.optionsPageUrl, so an extension with no options page reports null here;
     * no UUID field is invented. Dart fills AddonInfo.uuid / OxideExtensionEntry.uuid
     * from the additive "uuid" key when present.
     */
    private fun uuidFor(ext: WebExtension): String? {
        val opts = ext.metaData?.optionsPageUrl ?: return null
        if (!opts.startsWith("moz-extension://")) return null
        return opts.removePrefix("moz-extension://").substringBefore('/')
            .substringBefore('?').substringBefore('#').takeIf { it.isNotEmpty() }
    }

    private fun rememberName(ext: WebExtension) {
        val uuid = uuidFor(ext) ?: return
        val name = ext.metaData?.name ?: return
        nameByUuid = nameByUuid + (uuid to name)
    }

    private fun rowFor(ext: WebExtension, iconPath: String?): Map<String, Any?> {
        rememberName(ext)
        val meta = ext.metaData
        // Keep the Shield stand-down flag honest whenever the real list is
        // seen (covers changes made outside Oxide's own toggle paths).
        if (ext.id == UBlockExtension.ID) {
            UBlockExtension.noteEnabledState(meta?.enabled == true && ublockProvenanceTrusted())
        }
        return mapOf(
            "id" to ext.id,
            "name" to (meta?.name ?: ext.id),
            "version" to (meta?.version ?: ""),
            "description" to (meta?.description ?: ""),
            "creatorName" to (meta?.creatorName ?: ""),
            "enabled" to (meta?.enabled ?: false),
            "allowedInPrivate" to (meta?.allowedInPrivateBrowsing ?: false),
            "allowedInPrivateBrowsing" to (meta?.allowedInPrivateBrowsing ?: false),
            "privateChoice" to privateChoice(ext.id),
            "optionsUrl" to meta?.optionsPageUrl,
            // Additive: moz-extension host when derivable, else null.
            "uuid" to uuidFor(ext),
            // Granted permissions/origins for the permissions review screen:
            // required plus granted-optional, de-duplicated. Ungranted
            // optional permissions are not claimed as held.
            "permissions" to ((meta?.requiredPermissions?.toList() ?: emptyList()) +
                (meta?.grantedOptionalPermissions?.toList() ?: emptyList())).distinct(),
            "origins" to ((meta?.requiredOrigins?.toList() ?: emptyList()) +
                (meta?.grantedOptionalOrigins?.toList() ?: emptyList())).distinct(),
            "bundled" to isBundled(ext.id),
            "iconPath" to iconPath,
        )
    }

    /**
     * The icon as a PNG file in cacheDir/ext_icons/<sanitizedId>_<version>.png, read with getBitmap(96).
     * Calls [onDone] with the path, or null when the engine has no icon, the read fails, or it takes too long.
     * A cached file is reused only while it still decodes; a torn or stale file is read again.
     * No store fallback (see the class doc): nothing here touches the network.
     */
    fun iconFor(ext: WebExtension, onDone: (String?) -> Unit) {
        val ctx = appContext
        val dir = ctx?.let { File(it.cacheDir, ICON_DIR) }
        val version = ext.metaData?.version ?: ""
        val file = dir?.let { File(it, iconFileName(ext.id, version)) }
        if (file == null) {
            onDone(null)
            return
        }
        if (isValidCachedIcon(file)) {
            onDone(file.absolutePath)
            return
        }
        // A torn/stale cache file must not be served forever (least of all in the install sheet).
        if (file.exists()) file.delete()
        val image = ext.metaData?.icon
        if (image == null) {
            onDone(null)
            return
        }
        val settled = AtomicBoolean(false)
        val settleIcon: (String?) -> Unit = { path ->
            if (settled.compareAndSet(false, true)) onDone(path)
        }
        main.postDelayed({ settleIcon(null) }, ICON_WAIT_MS)
        BootLogger.log("ext", "icon step: engine bitmap requested") // BOOT_DEBUG
        try {
            image.getBitmap(ICON_PX).accept(
                { bitmap ->
                    val saved = if (bitmap == null) null else writePng(file, bitmap)
                    BootLogger.log("ext", "icon step: bitmap=${bitmap != null} saved=${saved != null}") // BOOT_DEBUG
                    settleIcon(saved)
                },
                { _ -> settleIcon(null) },
            )
        } catch (_: Throwable) {
            settleIcon(null)
        }
    }

    /** True when [file] is a plausibly-sized image that still decodes (header check only). */
    private fun isValidCachedIcon(file: File): Boolean {
        val length = try { file.length() } catch (_: Throwable) { return false }
        if (length <= 0 || length > MAX_CACHED_ICON_BYTES) return false
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        return try {
            BitmapFactory.decodeFile(file.absolutePath, options)
            options.outWidth > 0 && options.outHeight > 0
        } catch (_: Throwable) {
            false
        }
    }

    /** File name for one icon: the id and version, with every unsafe character replaced. */
    fun iconFileName(id: String, version: String): String {
        val safeId = id.replace(Regex("[^A-Za-z0-9._-]"), "_")
        val safeVersion = version.replace(Regex("[^A-Za-z0-9._-]"), "_").ifEmpty { "0" }
        return "${safeId}_$safeVersion.png"
    }

    /** Serializes icon-cache writes, so concurrent readers/writers never observe a torn PNG. */
    private val iconWriteLock = Any()

    /**
     * Writes [bitmap] to [file] atomically: a temp file in the same directory, renamed over the target
     * only once compression has fully succeeded. Returns the path, or null on any failure.
     */
    private fun writePng(file: File, bitmap: Bitmap): String? = synchronized(iconWriteLock) {
        // A concurrent writer may have landed a valid icon while this one was being read.
        if (isValidCachedIcon(file)) return@synchronized file.absolutePath
        var temp: File? = null
        try {
            val dir = file.parentFile ?: return@synchronized null
            dir.mkdirs()
            val tmp = File.createTempFile("icon-", ".tmp", dir)
            temp = tmp
            val compressed = FileOutputStream(tmp).use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            }
            if (!compressed || tmp.length() <= 0L) {
                tmp.delete()
                return@synchronized null
            }
            if (!tmp.renameTo(file)) {
                tmp.delete()
                return@synchronized if (isValidCachedIcon(file)) file.absolutePath else null
            }
            file.absolutePath
        } catch (_: Throwable) {
            temp?.delete()
            null
        }
    }

    /** Drops every cached icon version for [id] (on uninstall, so a reinstall never shows a stale icon). */
    private fun deleteCachedIcons(id: String) {
        val dir = appContext?.let { File(it.cacheDir, ICON_DIR) } ?: return
        val prefix = id.replace(Regex("[^A-Za-z0-9._-]"), "_") + "_"
        try {
            dir.listFiles()?.filter { it.name.startsWith(prefix) }?.forEach { it.delete() }
        } catch (_: Throwable) {
            // Cache cleanup is best-effort; a leftover icon is revalidated before use.
        }
    }

    fun setEnabled(runtime: GeckoRuntime, id: String, on: Boolean, onDone: (Boolean) -> Unit) {
        // uBlock is default-on, so a toggle is the explicit choice that
        // overrides the default. Record it first (durably), before Gecko
        // acts: an OFF recorded now also stops a background default install
        // or retry that is still in flight, and a failed enable/disable is
        // reconciled to the recorded choice at next startup.
        if (id == UBlockExtension.ID && ublockProvenanceTrusted()) {
            recordUblockChoice(on)
            if (!on) UBlockExtension.cancelDefaultInstall()
        }
        try {
            runtime.webExtensionController.list().accept(
                { extensions ->
                    val ext = extensions?.firstOrNull { it.id == id }
                    when {
                        ext == null ->
                            // uBlock is missing and the user turns it on: its AMO file is installed.
                            // Missing and turned off is the opt-out while the default
                            // install is still pending/offline: the recorded OFF is
                            // the whole action, and it succeeds.
                            if (on && id == UBlockExtension.ID) UBlockExtension.installFromToggle(runtime, onDone)
                            else if (!on && id == UBlockExtension.ID) {
                                UBlockExtension.noteEnabledState(false)
                                onDone(true)
                            } else onDone(false)
                        ext.isBuiltIn -> onDone(false)
                        else -> {
                            // Source 1 = EnableSource.USER (GeckoView 162). 0 is not valid and crashed the app.
                            // uBlock turning on: stand Shield down (freeing its
                            // engine) BEFORE Gecko starts uBlock's background
                            // page, so the two list compiles never peak
                            // together. A failed enable restores Shield.
                            if (on && id == UBlockExtension.ID && ublockProvenanceTrusted()) {
                                UBlockExtension.noteEnabledState(true)
                            }
                            val controller = runtime.webExtensionController
                            try {
                                val result = if (on) controller.enable(ext, 1) else controller.disable(ext, 1)
                                result.accept(
                                    { _ ->
                                        if (id == UBlockExtension.ID && ublockProvenanceTrusted()) {
                                            markUblockSeenInstalled()
                                            UBlockExtension.noteEnabledState(on)
                                        }
                                        onDone(true)
                                    },
                                    { error ->
                                        if (on && id == UBlockExtension.ID) UBlockExtension.noteEnabledState(false)
                                        DebugLog.add("ext", "add-on enable/disable failed: ${error?.javaClass?.simpleName}: ${error?.message}")
                                        onDone(false)
                                    },
                                )
                            } catch (t: Throwable) {
                                if (on && id == UBlockExtension.ID) UBlockExtension.noteEnabledState(false)
                                DebugLog.add("ext", "add-on enable/disable threw: ${t.javaClass.simpleName}")
                                onDone(false)
                            }
                        }
                    }
                },
                { _ -> onDone(false) },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "extension list threw: ${t.javaClass.simpleName}")
            onDone(false)
        }
    }

    /**
     * Removes a user-installed extension. Genuine built-ins and the bundled uBlock are refused; a
     * user-installed extension claiming an oxide-* ID can be removed like any other. On success its
     * saved private-access choice and cached icons are cleared durably, so a later reinstall starts
     * from the defaults the install sheet describes instead of silently regaining private access.
     */
    fun uninstall(runtime: GeckoRuntime, id: String, onDone: (Boolean) -> Unit) {
        try {
            runtime.webExtensionController.list().accept(
                { extensions ->
                    val ext = extensions?.firstOrNull { it.id == id }
                    if (ext == null || ext.isBuiltIn || isBundled(id)) {
                        onDone(false)
                        return@accept
                    }
                    try {
                        runtime.webExtensionController.uninstall(ext).accept(
                            { _ ->
                                if (id == UBlockExtension.ID) UBlockExtension.noteEnabledState(false)
                                val cleared = try {
                                    val p = prefs ?: appContext?.let { prefs(it) }
                                    p?.edit()?.remove(KEY_EXT_PRIVATE_PREFIX + id)
                                        ?.apply { if (id == UBlockExtension.ID) remove(KEY_UBLOCK_PROVENANCE) }
                                        ?.commit() ?: false
                                } catch (_: Throwable) {
                                    false
                                }
                                if (!cleared) {
                                    DebugLog.add("ext", "private choice for $id could not be cleared on uninstall")
                                }
                                deleteCachedIcons(id)
                                onDone(true)
                            },
                            { error ->
                                DebugLog.add("ext", "uninstall failed: ${error?.javaClass?.simpleName}: ${error?.message}")
                                onDone(false)
                            },
                        )
                    } catch (t: Throwable) {
                        DebugLog.add("ext", "uninstall threw: ${t.javaClass.simpleName}")
                        onDone(false)
                    }
                },
                { _ -> onDone(false) },
            )
        } catch (t: Throwable) {
            DebugLog.add("ext", "extension list threw: ${t.javaClass.simpleName}")
            onDone(false)
        }
    }

    private class TooLargeFile : IOException()

    private fun copyCapped(src: InputStream, out: OutputStream) {
        val buf = ByteArray(16 * 1024)
        var total = 0L
        while (true) {
            val n = src.read(buf)
            if (n < 0) break
            total += n
            if (total > MAX_LOCAL_BYTES) throw TooLargeFile()
            out.write(buf, 0, n)
        }
    }

    private fun isRelease(context: Context): Boolean =
        (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0

    /** True when the .xpi manifest declares [id] (substring check; Gecko still verifies the signature). */
    private fun xpiDeclaresId(file: File, id: String): Boolean = try {
        ZipFile(file).use { z ->
            val entry = z.getEntry("manifest.json") ?: return@use false
            z.getInputStream(entry).use { input ->
                val buf = ByteArray(256 * 1024)
                var total = 0
                while (total < buf.size) {
                    val n = input.read(buf, total, buf.size - total)
                    if (n < 0) break
                    total += n
                }
                String(buf, 0, total, Charsets.UTF_8).contains(id)
            }
        }
    } catch (_: Throwable) {
        false
    }

    /** Mozilla-signed add-ons carry META-INF/mozilla.rsa (and cose.sig in newer builds). Gecko checks the signature itself. */
    private fun carriesMozillaSignature(file: File): Boolean = try {
        ZipFile(file).use { z -> z.getEntry("META-INF/mozilla.rsa") != null || z.getEntry("META-INF/cose.sig") != null }
    } catch (_: Throwable) {
        false
    }

    private fun finish(onDone: (Map<String, Any?>) -> Unit, result: Map<String, Any?>) {
        main.post { onDone(result) }
    }
}
