package org.oxide.browser

import android.content.Context
import android.view.View
import io.flutter.plugin.platform.PlatformView
import org.mozilla.geckoview.AllowOrDeny
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoRuntime
import org.mozilla.geckoview.GeckoRuntimeSettings
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.GeckoSessionSettings
import org.mozilla.geckoview.GeckoView
import org.mozilla.geckoview.GeckoPreferenceController
import java.util.UUID
import android.net.Uri
import org.mozilla.geckoview.WebRequestError
import org.mozilla.geckoview.WebResponse
import org.mozilla.geckoview.MediaSession as GeckoMediaSession

/**
 * GeckoView engine shell (phases and). The only engine since the WebView removal.
 */
object GeckoEngine {
    /** The GeckoView library version. Must match the geckoview line in android/app/build.gradle (a test checks it). */
    const val GECKO_VIEW_VERSION = "162.0.20261218144139"

    private var runtime: GeckoRuntime? = null
    /** Application context, kept for the container context generations. Set when the runtime is created. */
    @Volatile private var appCtx: Context? = null
    /** The TRR mode last applied, for the diagnostic snapshot. */
    @Volatile private var trrLabel = "not set"
    private var extensionsListedAfterFirstPage = false

    fun lastTrrMode(): String = trrLabel

    /** The running runtime, or null before the engine starts. Used by the diagnostic snapshot. */
    internal fun runtimeOrNull(): GeckoRuntime? = runtime

    /** App-wide text size in percent (Settings > text scale). GeckoView applies it to every page. */
    @Volatile
    var textZoomPercent: Int = 100
    /** Automatic Font Size Boost. Applied to the runtime, and again when it is created. */
    var fontInflation: Boolean = false
        private set

    /**
     * Settings > Encrypted DNS. Trusted recursive resolver (DNS over HTTPS) in "first" mode:
     * if the provider fails, Gecko falls back to the phone's normal DNS, so pages still load.
     * Off while Tor is connected. Safe to call before the runtime exists (it does nothing then).
     */
    /** Identity Shield languages on the live runtime, if it exists yet. */
    fun applyIdentityLocales() {
        val rt = runtime ?: return
        OxideNativeFlags.identityLocales?.let { locales ->
            try { rt.settings.setLocales(locales.toTypedArray()) } catch (_: Throwable) { }
        }
        OxideNativeFlags.identityFppOverrides?.let { overrides ->
            try { rt.settings.setFingerprintingProtectionOverrides(overrides) } catch (_: Throwable) { }
        }
    }

    @Synchronized
    fun applyDns() {
        val rt = runtime ?: return
        val mode = when {
            TorRouteExtension.isTorActive() || !OxideNativeFlags.encryptedDns -> GeckoRuntimeSettings.TRR_MODE_OFF
            OxideNativeFlags.strictDns -> GeckoRuntimeSettings.TRR_MODE_ONLY
            else -> GeckoRuntimeSettings.TRR_MODE_FIRST
        }
        rt.settings.setTrustedRecursiveResolverUri(OxideNativeFlags.dnsProviderUri)
        rt.settings.setTrustedRecursiveResolverMode(mode)
        // The resolver mode and URI in use (no page address).
        val label = when (mode) {
            GeckoRuntimeSettings.TRR_MODE_ONLY -> "only"
            GeckoRuntimeSettings.TRR_MODE_FIRST -> "first"
            else -> "off"
        }
        trrLabel = label
        DebugLog.add("dns", "[dns] trrMode=$label code=$mode uri=${OxideNativeFlags.dnsProviderUri}")
    }

    /**
     * Protected media (DRM / Widevine), the legitimate way: GeckoView's EME
     * uses Android's own MediaDrm Widevine CDM — no bundled CDM, no bypass.
     * GeckoView 162 already defaults `media.eme.require-app-approval=true`
     * and `media.mediadrm-widevinecdm.visible=true` (geckoview-prefs.js in
     * the shipped AAR); pin all three explicitly so a future Gecko default
     * change cannot silently enable DRM without the per-site prompt, or
     * silently break it. The prompt itself is PERMISSION_MEDIA_KEY_SYSTEM_ACCESS
     * -> "drm" in the permission delegate, gated by SitePolicy (default
     * "Ask first"). Whether a given service then plays is the site's choice.
     */
    // GeckoPreferenceController is @ExperimentalGeckoViewApi in GeckoView
    // 162; the three prefs are stable and pinned defensively (above).
    private fun applyEmePrefs() {
        try {
            GeckoPreferenceController.setGeckoPrefs(
                listOf(
                    GeckoPreferenceController.SetGeckoPreference.setBoolPref(
                        "media.eme.enabled", true, GeckoPreferenceController.PREF_BRANCH_USER,
                    ),
                    GeckoPreferenceController.SetGeckoPreference.setBoolPref(
                        "media.mediadrm-widevinecdm.visible", true,
                        GeckoPreferenceController.PREF_BRANCH_USER,
                    ),
                    GeckoPreferenceController.SetGeckoPreference.setBoolPref(
                        "media.eme.require-app-approval", true,
                        GeckoPreferenceController.PREF_BRANCH_USER,
                    ),
                ),
            ).accept(
                { DebugLog.add("drm", "[drm] eme prefs pinned") },
                { e -> DebugLog.add("drm", "[drm] eme prefs failed: ${e?.javaClass?.simpleName}") },
            )
        } catch (t: Throwable) {
            DebugLog.add("drm", "[drm] eme prefs failed: ${t.javaClass.simpleName}")
        }
    }

    /**
     * Cache policy (Phase 3). Private and Tor tabs run in Gecko private
     * mode, which keeps the HTTP cache in memory only — but Gecko's media
     * cache writes to disk even in private browsing unless
     * `browser.privatebrowsing.forceMediaMemoryCache` is set, so pin it
     * (with Tor Browser's 64 MB in-memory media cap) or a private/Tor video
     * leaves bytes on disk. Standard tabs keep the normal disk cache
     * unless the user turns it off in Settings
     * ([OxideNativeFlags.standardDiskCache]); the memory cache stays on
     * either way, so private tabs still work with disk cache off.
     * Re-applied at every runtime creation, so a Gecko default change
     * cannot silently re-enable private disk caching.
     */
    fun applyCachePrefs() {
        try {
            GeckoPreferenceController.setGeckoPrefs(
                listOf(
                    GeckoPreferenceController.SetGeckoPreference.setBoolPref(
                        "browser.privatebrowsing.forceMediaMemoryCache", true,
                        GeckoPreferenceController.PREF_BRANCH_USER,
                    ),
                    GeckoPreferenceController.SetGeckoPreference.setIntPref(
                        "media.memory_cache_max_size", 65536,
                        GeckoPreferenceController.PREF_BRANCH_USER,
                    ),
                    GeckoPreferenceController.SetGeckoPreference.setBoolPref(
                        "browser.cache.memory.enable", true,
                        GeckoPreferenceController.PREF_BRANCH_USER,
                    ),
                    GeckoPreferenceController.SetGeckoPreference.setBoolPref(
                        "browser.cache.disk.enable", OxideNativeFlags.standardDiskCache,
                        GeckoPreferenceController.PREF_BRANCH_USER,
                    ),
                ),
            ).accept(
                { DebugLog.add("cache", "[cache] prefs pinned disk=${OxideNativeFlags.standardDiskCache}") },
                { e -> DebugLog.add("cache", "[cache] prefs failed: ${e?.javaClass?.simpleName}") },
            )
        } catch (t: Throwable) {
            DebugLog.add("cache", "[cache] prefs failed: ${t.javaClass.simpleName}")
        }
    }

    /**
     * Settings > Disk Cache for Standard Tabs. Turning it off also clears
     * the disk cache already saved, so "off" means nothing is left on disk,
     * not only that nothing new is written. Private/Tor tabs never use the
     * disk cache either way. Safe before the runtime exists: the flag is
     * read when it is created.
     */
    @Synchronized
    fun setStandardDiskCache(on: Boolean) {
        val was = OxideNativeFlags.standardDiskCache
        OxideNativeFlags.standardDiskCache = on
        // Dart pushes the whole config on any settings change; only a real
        // change re-applies prefs (runtime creation applies them anyway).
        if (was == on) return
        val rt = runtime ?: return
        applyCachePrefs()
        if (was && !on) {
            try {
                rt.storageController.clearData(CACHE_FLAGS).accept(
                    { DebugLog.add("cache", "[cache] disk cache cleared on turn-off") },
                    { e -> DebugLog.add("cache", "[cache] turn-off clear failed: ${errorName(e)}") },
                )
            } catch (t: Throwable) {
                DebugLog.add("cache", "[cache] turn-off clear failed: ${t.javaClass.simpleName}")
            }
        }
    }

    /** Called when Tor starts or stops: DNS over HTTPS and the bundled uBlock follow Tor. */
    @Synchronized
    fun applyTorState() {
        applyDns()
        runtime?.let { UBlockExtension.setTorActive(it, TorRouteExtension.isTorActive()) }
    }

    /** BOOT_DEBUG: true when a runtime exists in this process (read by MainActivity's boot log). */
    fun hasRuntime(): Boolean = runtime != null
    fun appContext(): Context? = appCtx

    /** BOOT_DEBUG: "runtime reused" is logged once per process, not on every call. */
    private var bootReusedLogged = false

    /** Mozilla's rule: one GeckoRuntime per process. Created on first use. */
    @Synchronized
    fun runtime(context: Context): GeckoRuntime {
        appCtx = context.applicationContext
        runtime?.let {
            if (!bootReusedLogged) {
                bootReusedLogged = true
                BootLogger.log("gecko", "runtime reused") // BOOT_DEBUG
            }
            return it
        }
        val settings = GeckoRuntimeSettings.Builder()
            // Logins are kept only in the Oxide vault, never in GeckoView's own login store.
            .loginAutofillEnabled(false)
            .remoteDebuggingEnabled(false)
            .aboutConfigEnabled(false)
            .extensionsWebAPIEnabled(false)
            .globalPrivacyControlEnabled(false)  // GPC follows the Settings switch through the shield extension
            .fontSizeFactor(textZoomPercent / 100f)
            .build()
        AddonManager.loadPrefs(context.applicationContext)
        EngineMigration.runOnce(context.applicationContext)
        return GeckoRuntime.create(context.applicationContext, settings).also {
            runtime = it
            BootLogger.log("gecko", "runtime created") // BOOT_DEBUG
            // A runtime that shuts down cannot be used again in this process. Log it, drop it, and end the
            // process, so the next launch creates a fresh runtime. This replaces the grey page a dead runtime leaves.
            it.delegate = object : GeckoRuntime.Delegate {
                override fun onShutdown() {
                    // (grid crash diagnosis): a runtime shutdown was a silent kill. Write the stack first,
                    // synchronously, so the next launch's Debug Log shows where it came from.
                    val stack = Throwable("GeckoRuntime.onShutdown").stackTrace.take(15).map { "  at $it" }
                    android.util.Log.e("OxideGecko", "GeckoRuntime shutdown, ending process", Throwable("onShutdown"))
                    DebugLog.recordCrash(listOf("[app] GeckoRuntime shutdown: process will end. Stack follows.") + stack)
                    DebugLog.add("app", "[app] GeckoRuntime shutdown", persist = true)
                    BootLogger.log("gecko", "onShutdown fired, killing process") // BOOT_DEBUG: sync write before the kill
                    runtime = null
                    android.os.Process.killProcess(android.os.Process.myPid())
                }
            }
            // Passkeys: GeckoView needs the embedder to launch the Play services FIDO
            // PendingIntent and return its result. Without this delegate the system
            // passkey prompt never appears (Issue 4, Google 2-step). Set before warmUp.
            it.activityDelegate = PasskeyActivityDelegate
            // Starts the Gecko processes early, so the first page does not wait for them.
            it.webNotificationDelegate = WebNotifications
            it.warmUp()
            it.settings.setFontInflationEnabled(fontInflation)
            // Browsing speed (privacy-safe): Fetch Priority lets pages mark
            // critical resources so Gecko schedules them first. No extra
            // network requests, no prefetch/prerender (see shield extension:
            // network prediction stays off so linked hosts are not leaked).
            it.settings.setFetchPriorityEnabled(true)
            // The standard disk-cache choice, persisted by MainActivity so a
            // runtime created before Dart pushes settings still honours it.
            OxideNativeFlags.standardDiskCache = context.applicationContext
                .getSharedPreferences(BurnManager.PREFS, Context.MODE_PRIVATE)
                .getBoolean("standard_disk_cache", true)
            applyEmePrefs()
            applyCachePrefs()
            applyLocalNetworkAccess(it)
            applyDns()
            // Anti-fingerprinting at Gecko's standard level. Not Tor Browser level.
            it.settings.setFingerprintingProtection(true)
            OxideNativeFlags.identityLocales?.let { locales ->
                try { it.settings.setLocales(locales.toTypedArray()) } catch (_: Throwable) { }
            }
            OxideNativeFlags.identityFppOverrides?.let { overrides ->
                try { it.settings.setFingerprintingProtectionOverrides(overrides) } catch (_: Throwable) { }
            }
            TorRouteExtension.install(it)
            ShieldExtension.install(it)
            // Deferred until the first page has stopped, so the install does not run during the first load.
            UBlockExtension.installAfterFirstPage(it)
            AddonManager.attach(it)
            ReaderExtension.install(it)
            // Local media sniffing (standard tabs only; see MediaSnifferExtension).
            MediaSnifferExtension.install(it)
            UserscriptExtension.install(it)
            LoginExtension.install(it)
            PageScripts.rules.install(it)
            PageScripts.tweaks.install(it)
            // Oxide wording + installed state on addons.mozilla.org
            // (see AmoBrandExtension). Installed immediately, not deferred: it is
            // tiny, does no network work until an AMO page asks, and a deferred
            // install left an AMO page opened in the first seconds without the
            // content script until a reload (v41b).
            AmoBrandExtension.install(it)
            // Non-critical extensions deferred past startup/first page (perf): translate/icons.
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                TranslateExtension.install(it)
                IconsExtension.install(it)
            }, 4000)
            logExtensions(it, "startup")
            // The YouTube ad skip is not installed here. It runs in the page rules (oxide_pagerules) with the same
            // Shields levels and per-site off list as the old WebView path. oxide_core is no longer used.
        }
    }

    /**
     * [ext] lines, one per installed extension with its enabled state (built-in ones included).
     * Logged at start-up, and again once after the first page stops, when the deferred installs have finished.
     */
    internal fun logExtensions(rt: GeckoRuntime, phase: String) {
        BootLogger.log("ext", "list $phase start") // BOOT_DEBUG (temporary)
        rt.webExtensionController.list().accept(
            { exts ->
                val list = exts ?: emptyList()
                BootLogger.log("ext", "list $phase end: count=${list.size}") // BOOT_DEBUG
                DebugLog.add("ext", "[ext] $phase installed=${list.size}")
                for (ext in list) {
                    val meta = ext.metaData
                    DebugLog.add(
                        "ext",
                        "[ext] id=${ext.id} enabled=${meta?.enabled ?: false} builtIn=${ext.isBuiltIn} version=${meta?.version ?: "-"}",
                    )
                }
            },
            { error -> DebugLog.add("ext", "[ext] $phase list failed: ${error?.javaClass?.simpleName}") },
        )
    }

    /** The first page has stopped. Lists the extensions once more. */
    @Synchronized
    fun noteFirstPageStopped() {
        if (extensionsListedAfterFirstPage) return
        extensionsListedAfterFirstPage = true
        runtime?.let { logExtensions(it, "after_first_page") }
    }

    /**
     * Clears GeckoView's own cookies, cache and site storage (Burn, Clear Browsing Data, burn-on-exit).
     * If the engine never ran, there is nothing to clear and GeckoView is not started.
     * Returns error tags, like BurnManager.
     */
    /** Maps an Android runtime permission to the site-policy key it is checked under. Null for anything else. */
    internal fun androidKeyFor(permission: String): String? = when (permission) {
        android.Manifest.permission.CAMERA -> "camera"
        android.Manifest.permission.RECORD_AUDIO -> "mic"
        android.Manifest.permission.ACCESS_FINE_LOCATION,
        android.Manifest.permission.ACCESS_COARSE_LOCATION -> "location"
        android.Manifest.permission.POST_NOTIFICATIONS -> "notifications"
        else -> null
    }

    /** The class name of a failure, or "unknown" when GeckoView gave no exception. Never a message (it can hold a URL). */
    private fun errorName(e: Throwable?): String = e?.javaClass?.simpleName ?: "unknown"

    /** Handler for storage callbacks. The GeckoView storage calls run on the main thread. */
    private val storageMain = android.os.Handler(android.os.Looper.getMainLooper())

    /**
     * Clears GeckoView storage and reports the result. [report] gets the error tags, an empty list
     * on success, and it is called exactly once, on the main thread, including when the runtime cannot be started.
     */
    fun clearData(context: Context, cookies: Boolean, cache: Boolean, siteData: Boolean, report: (List<String>) -> Unit) {
        // Each choice clears only itself. SITE_DATA (471) bundles the
        // caches, so using it for "cookies & site data" silently cleared
        // the cache even when the user had unticked Cached Images & Files.
        // Site data without cache is SITE_DATA minus ALL_CACHES (465);
        // with cache ticked the total is the same 471 as before.
        var flags = 0L
        if (siteData) flags = flags or SITE_DATA_NO_CACHE_FLAGS
        else if (cookies) flags = flags or COOKIE_FLAG
        if (cache) flags = flags or CACHE_FLAGS
        if (flags == 0L) {
            report(emptyList())
            return
        }
        val posted = storageMain.post {
            try {
                val rt = runtime ?: runtime(context)
                rt.storageController.clearData(flags).accept(
                    { report(emptyList()) },
                    { e -> report(listOf("gecko_storage:${errorName(e)}")) },
                )
            } catch (t: Throwable) {
                report(listOf("gecko_storage:${t.javaClass.simpleName}"))
            }
        }
        if (!posted) report(listOf("gecko_storage:main_unavailable"))
    }

    /**
     * Auto-Shred Sites. Clears cookies, site storage and caches for one base domain, when its last
     * standard tab closes. Permissions and session history are not cleared. Returns the error text, or null.
     * Container and Tor session contexts are separate storage contexts. Whether this call reaches them is not
     * verified on a device. The runtime always exists here, because the tab that closed ran in it.
     */
    fun clearSiteData(domain: String, report: (String?) -> Unit) {
        if (domain.isBlank() || domain.any { it.isWhitespace() || it == '/' || it == ':' }) {
            report("no_domain")
            return
        }
        storageMain.post {
            val rt = runtime
            if (rt == null) {
                report("no_runtime")
                return@post
            }
            try {
                rt.storageController.clearDataFromBaseDomain(domain, COOKIE_FLAG or DOM_STORAGE_FLAG or CACHE_FLAGS).accept(
                    { report(null) },
                    { e -> report(errorName(e)) },
                )
            } catch (t: Throwable) {
                report(t.message ?: t.javaClass.simpleName)
            }
        }
    }

    /** Block Local Network Access for web pages. Stored until the runtime exists, then applied at once. */
    @Volatile private var blockLocalNetwork = false

    @Synchronized
    fun setBlockLocalNetwork(on: Boolean) {
        blockLocalNetwork = on
        runtime?.let { applyLocalNetworkAccess(it) }
    }

    /** Gecko's Local Network Access: enabled, and blocking (not only reporting) for web pages. */
    private fun applyLocalNetworkAccess(rt: GeckoRuntime) {
        rt.settings.setLnaEnabled(blockLocalNetwork)
        rt.settings.setLnaBlocking(blockLocalNetwork)
    }

    /**
     * Clears the cookies of one host (Shield popover). [report] receives the error
     * text, or null, only after GeckoView's asynchronous clear has actually finished.
     */
    fun clearSiteCookies(context: Context, host: String, report: (String?) -> Unit) {
        val clean = host.trim().lowercase().trimEnd('.')
        if (clean.isEmpty() || clean.any { it.isWhitespace() || it == '/' || it == ':' }) {
            report("no_host")
            return
        }
        storageMain.post {
            try {
                val rt = runtime ?: runtime(context)
                rt.storageController.clearDataFromHost(clean, COOKIE_FLAG).accept(
                    { report(null) },
                    { e -> report(errorName(e)) },
                )
            } catch (t: Throwable) {
                report(t.javaClass.simpleName)
            }
        }
    }

    /**
     * GeckoView context id for a standard tab. The default profile keeps
     * its original contexts (bare session uncontained, `oxide-container-N`
     * in a container) so existing logins are untouched. A non-default
     * profile gets its own contexts (`oxide-profile-<id>`, and
     * `oxide-profile-<id>-container-N` in a container), so cookies and
     * site logins never carry across profiles. Clearing a container
     * retires its id (generation + 1, persisted): the clear is
     * fire-and-forget, so the cleared id is never reused while the
     * asynchronous clear may still be running.
     */
    fun profileContextId(profileId: String?, slot: Int?): String? {
        val profile = profileId?.takeIf { it.isNotEmpty() && it != "default" }
        if (slot == null || slot !in 0 until CONTAINER_SLOTS) {
            return profile?.let { "oxide-profile-$it" }
        }
        val generation = containerGeneration(slot, profile)
        val base = if (profile == null) {
            "oxide-container-$slot"
        } else {
            "oxide-profile-$profile-container-$slot"
        }
        return if (generation == 0) base else "$base-g$generation"
    }

    fun containerContextId(slot: Int, profileId: String? = null): String? =
        profileContextId(profileId, slot)

    private fun generationKey(slot: Int, profile: String?): String =
        if (profile == null) "slot_$slot" else "profile_${profile}_slot_$slot"

    private fun containerGeneration(slot: Int, profile: String? = null): Int =
        appCtx?.getSharedPreferences("oxide_container_contexts", Context.MODE_PRIVATE)
            ?.getInt(generationKey(slot, profile), 0) ?: 0

    /** Retires the slot's current context id and returns it, so the caller can wipe it. */
    private fun rotateContainerContext(slot: Int, profile: String?): String {
        val retired = profileContextId(profile, slot) ?: "oxide-container-$slot"
        appCtx?.getSharedPreferences("oxide_container_contexts", Context.MODE_PRIVATE)
            ?.edit()
            ?.putInt(generationKey(slot, profile), containerGeneration(slot, profile) + 1)
            ?.commit()
        return retired
    }

    const val CONTAINER_SLOTS = 5

    /**
     * Clears one container's cookies, cache and site storage in one
     * profile. Other containers, other profiles and the default tabs
     * are not touched. Returns error tags, like clearData.
     */
    @Synchronized
    fun clearContainer(
        context: Context,
        slot: Int,
        profileId: String? = null,
        report: (List<String>) -> Unit,
    ) {
        if (slot !in 0 until CONTAINER_SLOTS) {
            // An invalid slot cleared nothing; that is an error, never a success.
            report(listOf("invalid_slot"))
            return
        }
        appCtx = context.applicationContext
        val profile = profileId?.takeIf { it.isNotEmpty() && it != "default" }
        // Atomicity: close this container's live sessions first, so no page can write
        // cookies/storage back into the context while (or after) it is cleared. Tab entries are
        // kept; Dart closes them on success and they reload from their address on failure.
        val sessionErrors = TabManager.closeContainerSessions(slot, profile)
        // Retire the id next: new tabs in this container get a fresh context at once, and the
        // asynchronous clear of the retired id cannot delete their data. Surviving tabs are
        // retargeted at the fresh generation, never recreated in the retired context.
        val id = rotateContainerContext(slot, profile)
        TabManager.retargetContainerTabs(slot, profile, profileContextId(profile, slot))
        storageMain.post {
            try {
                val rt = runtime ?: runtime(context)
                // Success here means sessions were closed, the context was retired and the clear was requested.
                rt.storageController.clearDataForSessionContext(id)
                report(sessionErrors)
            } catch (t: Throwable) {
                report(sessionErrors + "gecko_container:${t.javaClass.simpleName}")
            }
        }
    }

    /**
     * Wipes a deleted profile's website data: its uncontained context
     * and every container context, plus the generation records. The
     * default profile is never wiped here. Downloaded files on disk
     * are not touched.
     */
    @Synchronized
    fun clearProfileData(context: Context, profileId: String, report: (List<String>) -> Unit) {
        val profile = profileId.takeIf { it.isNotEmpty() && it != "default" }
        if (profile == null) {
            report(listOf("invalid_profile"))
            return
        }
        appCtx = context.applicationContext
        val ids = mutableListOf("oxide-profile-$profile")
        for (slot in 0 until CONTAINER_SLOTS) {
            // Every generation, not just the current one: a retired id whose
            // earlier fire-and-forget clear failed must not survive the wipe.
            // Ids are deterministic (base, base-g1, …), so enumerate them all.
            val current = containerGeneration(slot, profile)
            for (generation in 0..current) {
                val base = "oxide-profile-$profile-container-$slot"
                ids.add(if (generation == 0) base else "$base-g$generation")
            }
        }
        storageMain.post {
            try {
                val rt = runtime ?: runtime(context)
                // clearDataForSessionContext returns void in GeckoView 162:
                // there is no callback to await, so success means every
                // generation's clear was issued. The generation records are
                // removed only after that, so a failed wipe can be retried
                // and still enumerates the same ids.
                for (id in ids) rt.storageController.clearDataForSessionContext(id)
                val prefs = appCtx?.getSharedPreferences("oxide_container_contexts", Context.MODE_PRIVATE)
                val edit = prefs?.edit()
                for (slot in 0 until CONTAINER_SLOTS) edit?.remove(generationKey(slot, profile))
                edit?.commit()
                report(emptyList())
            } catch (t: Throwable) {
                report(listOf("gecko_profile:${t.javaClass.simpleName}"))
            }
        }
    }

    // StorageController.ClearFlags values, checked against GeckoView 162 with a compile probe.
    private const val COOKIE_FLAG = 1L        // COOKIES
    private const val CACHE_FLAGS = 2L or 4L  // NETWORK_CACHE | IMAGE_CACHE
    private const val SITE_DATA_FLAGS = 471L  // SITE_DATA: cookies, site storage and caches for all sites
    private const val SITE_DATA_NO_CACHE_FLAGS = SITE_DATA_FLAGS and CACHE_FLAGS.inv()  // 465: site data, caches kept
    private const val DOM_STORAGE_FLAG = 16L  // DOM_STORAGES: site storage only, no cookies (bounce tracking)

    /** Bounce tracking on GeckoView: clears one tracker's site storage when a tab leaves it. */
    fun clearSiteStorage(baseDomain: String) {
        val rt = runtime ?: return
        try {
            rt.storageController.clearDataFromBaseDomain(baseDomain, DOM_STORAGE_FLAG).accept(
                { },
                { e -> DebugLog.add("storage", "bounce clear failed ${errorName(e)}", persist = false) },
            )
        } catch (t: Throwable) {
            DebugLog.add("storage", "bounce clear threw ${t.javaClass.simpleName}", persist = false)
        }
    }

    /**
     * Sets the app-wide text size. Applied to the running runtime at once when it exists, and
     * used when it is created otherwise.
     */
    @Synchronized
    fun setTextZoom(percent: Int) {
        textZoomPercent = percent.coerceIn(50, 300)
        runtime?.settings?.setFontSizeFactor(textZoomPercent / 100f)
    }

    /** Automatic Font Size Boost from Settings > Accessibility. */
    fun setFontInflation(on: Boolean) {
        fontInflation = on
        runtime?.settings?.setFontInflationEnabled(on)
    }
}

/** How long a Tor tab waits for the Tor Route extension to register it. */
private const val TOR_REGISTER_TIMEOUT_MS = 10_000L

/** How long an app load exempts its address from a second policy check (single use). */
private const val APP_LOAD_TTL_MS = 30_000L

/** Bounded wait for find/snapshot operations before their Dart future is completed as failed. */
private const val OP_TIMEOUT_MS = 15_000L

/** Bounded wait for save-as-PDF before its Dart future is completed as failed. */
private const val PDF_TIMEOUT_MS = 60_000L

/** Minimum gap between page-initiated window.print() calls from one tab. */
private const val PAGE_PRINT_MIN_INTERVAL_MS = 10_000L

/** Permissions whose stored per-host 'allow' must not inherit across contexts. */
// "drm" is sensitive: Widevine shares a device identifier with the site's
// licence server, so a stored Allow must not silently carry into a
// private/Tor/container tab or a non-https origin — ask again there.
private val SENSITIVE_PERMISSION_KEYS = setOf("camera", "mic", "location", "notifications", "drm")

/**
 * One GeckoView page for one tab. Sends page events to Dart through [onEvent]:
 * `start`, `url`, `stop`, `download`, `fullscreen`, `longpress`, `error`.
 */
class GeckoPageView(
    context: Context,
    /** True for a Tor tab: private mode, its own context id, and routed through Tor. */
    internal val isTor: Boolean = false,
    /** Session context id for a standard tab (profile and/or container). Ignored for Tor tabs. */
    private val containerId: String? = null,
    /** Container slot, or null for an uncontained standard tab. */
    private val slot: Int? = null,
    /** True for a standard tab (not private, not Tor). Only these hand a container link to another container. */
    internal val routable: Boolean = false,
    /** PRIVATE and TOR tabs use private mode in this one context id. TabManager keeps it across page recreations. Null for normal and container tabs. */
    private val ownContextId: String? = null,
    /**
     * True only for a popup session handed back to Gecko from
     * NavigationDelegate.onNewSession: Gecko asserts the returned session
     * is UNOPENED ("Must use an unopened GeckoSession instance") and opens
     * it itself. Opening it here first crashed the whole app on every
     * target=_blank / window.open tap.
     */
    private val deferSessionOpen: Boolean = false,
    private val sink: (Map<String, Any?>) -> Unit,
) {

    private val hostContext: Context = context
    /** Last page-initiated window.print(), for rate limiting (see the print delegate). */
    private var lastPagePrintAtMs = 0L
    /** Set by dispose(). A closed or replaced page sends no events, so it cannot change a newer page's state. */
    @Volatile private var disposed = false
    private val onEvent: (Map<String, Any?>) -> Unit = { event -> if (!disposed) sink(event) }

    /** The compositor has a real frame again after resume; Dart fades the snapshot cover on this. */
    internal fun notePainted() = onEvent(mapOf("type" to "painted"))
    /** Temporary debug log: when the current page load started, and its host (DebugLog.kt). */
    private var loadStartedAt = 0L
    /** True between a reported page start and its stop. Progress is forwarded only then. */
    private var realLoadOpen = false
    /** True after an about:blank / empty-host start that was not reported, until its stop. */
    private var blankLoadOpen = false
    private fun isBlankLoad(url: String): Boolean {
        if (url.isBlank() || url == "about:blank") return true
        return url.startsWith("http") && Uri.parse(url).host.isNullOrEmpty()
    }
    /** The app context, used by the one-time notice check. */
    val appContext: Context get() = hostContext.applicationContext
    /// The one shared view this page is shown in while it is the active tab. Null when hidden.
    internal var surface: GeckoSurface? = null
    /** The tab id, for the navigation trace only. */
    internal var traceTab: String = ""
    /** Pull-to-refresh setting for this page, applied to the shared view when the page is shown. */
    internal var pullToRefreshEnabled = true

    /**
     * Address used only for the pull-to-refresh gate. Kept apart from
     * [currentUrl] because onLocationChange ignores about:blank for the
     * address bar, while a blank/internal page must still disable
     * pull-to-refresh. Empty until the first location is known, so a
     * freshly created tab cannot pull-to-refresh before its page arrives.
     */
    private var ptrPageUrl = ""

    /**
     * Pull-to-refresh is for web pages only. Extension settings
     * (moz-extension:), about, chrome, resource, data: and every other
     * non-web scheme never pull-to-refresh: those pages scroll inside
     * their own containers, the main-frame scroll position stays 0, and
     * the refresh wrapper used to hijack the scroll-back-up gesture
     * (uBlock Origin settings).
     */
    internal fun pullToRefreshActive(): Boolean =
        pullToRefreshEnabled && isPullToRefreshUrl(ptrPageUrl)

    /** Applies [pullToRefreshActive] to the shown surface, if any. */
    internal fun refreshPullToRefresh() {
        surface?.refresher?.let {
            it.isEnabled = pullToRefreshActive()
            if (!it.isEnabled) it.isRefreshing = false
        }
    }

    /** Records the latest location for the gate and re-applies it. */
    private fun notePtrLocation(url: String?) {
        ptrPageUrl = url ?: ""
        refreshPullToRefresh()
    }
    private val shownView: GeckoView? get() = surface?.view
    internal val session = if (ownContextId != null) {
        // Private mode in the tab's own context, so nothing is shared with normal tabs.
        GeckoSession(
            GeckoSessionSettings.Builder()
                .usePrivateMode(true)
                .contextId(ownContextId)
                .build(),
        )
    } else if (containerId != null) {
        // A container tab keeps its cookies and logins apart from other containers and the default tabs.
        GeckoSession(GeckoSessionSettings.Builder().contextId(containerId).build())
    } else {
        GeckoSession()
    }
    init {
        // A background session is at default priority. The shown one is raised in GeckoSurface.show.
        session.setPriorityHint(GeckoSession.PRIORITY_DEFAULT)
        // Background Play: Gecko suspends media when a session goes inactive
        // by default, which killed audio on Home/lock despite the foreground
        // service. Standard tabs (incl. containers) opt out while the setting
        // is on; private/Tor always keep the suspending default.
        session.settings.setSuspendMediaWhenInactive(
            !(ownContextId == null && !isTor && OxideNativeFlags.backgroundPlay)
        )
        // Desktop Site (Default). A new tab that is not Tor starts in desktop mode, set before its first
        // load, so no reload is needed. The per-tab menu switch still changes it later.
        if (!isTor && OxideNativeFlags.desktopDefault) {
            session.settings.setUserAgentMode(GeckoSessionSettings.USER_AGENT_MODE_DESKTOP)
            session.settings.setViewportMode(GeckoSessionSettings.VIEWPORT_MODE_DESKTOP)
        } else if (!isTor) {
            // Identity Shield: chosen phone identity from the first load.
            // Tor tabs keep the uniform Tor identity.
            OxideNativeFlags.identityUserAgent?.let {
                try { session.settings.setUserAgentOverride(it) } catch (_: Throwable) { }
            }
        }
    }
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val main = mainHandler
    private var torRegisterAttempts = 0
    private val torTimeout: Runnable = Runnable {
        if (!torRegistered && !disposed) {
            // Root cause of onion first-load retry: the tor_session content
            // script retries for ~10 s from tab creation, but Tor connect
            // takes longer, so registration never happens and this timeout
            // showed the error card; manual Try again reloaded about:blank,
            // the script asked again, and it worked. Do that automatically:
            // reload the blank document to retrigger registration, show
            // "connecting", and only error after several attempts.
            if (torRegisterAttempts < 6) {
                torRegisterAttempts++
                DebugLog.add(
                    "tor-err",
                    "[tor-err] registration retry $torRegisterAttempts/6",
                    persist = false,
                )
                if (pendingUrl != null) {
                    onEvent(mapOf("type" to "tor_retrying", "url" to pendingUrl))
                }
                if (currentUrl.isEmpty() || currentUrl == "about:blank") {
                    try { session.reload() } catch (_: Throwable) { }
                }
                mainHandler.postDelayed(torTimeout, TOR_REGISTER_TIMEOUT_MS)
            } else {
                onEvent(mapOf("type" to "error", "url" to pendingUrl, "category" to "network"))
            }
        }
    }
    /** Reader Mode: asks the page for its article. Calls back with the article JSON, or null. */
    fun extractReader(onResult: (String?) -> Unit) {
        val channel = reader
        if (channel == null) onResult(null) else channel.request(onResult)
    }

    /** Counts-only article probe for the automatic Reader icon check. Null = no article/unavailable/private. */
    fun probeReader(onResult: (ReaderProbe?) -> Unit) {
        val channel = reader
        if (channel == null) onResult(null) else channel.probe(onResult)
    }

    internal var lastScrollY = 0

    /**
     * GeckoView's own state of this page (history, scroll position, zoom, form data), kept up to date by
     * ProgressDelegate.onSessionStateChange. A released page hands it to TabManager, which restores it on recreation.
     */
    internal var savedState: GeckoSession.SessionState? = null

    /** Restores a saved state into this page's session. False when GeckoView refuses it; the caller then loads the URL. */
    internal fun restore(state: GeckoSession.SessionState): Boolean = try {
        session.restoreState(state)
        true
    } catch (e: RuntimeException) {
        false
    }
    /** Address of the page now shown (for login events). */
    private var currentUrl = ""
    /** Title of the page now shown (tab title and the background-audio notification). */
    private var pageTitle = ""
    /**
     * Origin this page's login channel is bound to: set by the first validated submit
     * or fill result, cleared when the page navigates to another origin. Login messages arrive
     * over the extension background script's shared native port (LoginExtension routes them to
     * this page by request id or origin; the background stamps the browser-supplied sender
     * URL and only the current document's content port may speak for a tab). Residual: there
     * is still no cryptographic document binding, so the binding is per-message origin
     * validation plus this first-use pin.
     */
    private var loginBoundOrigin: String? = null
    /** True once registered with LoginExtension (standard/container tabs only, never private/Tor). */
    private var loginRegistered = false
    /** Origin of the fill most recently sent, so its fillResult can be checked against it. */
    private var pendingFillOrigin: String? = null
    /** Last fill outcome for this tab: {ok, origin, reason}. Read through the bridge status. */
    private var lastFill: Map<String, Any?>? = null

    fun lastFillResult(): Map<String, Any?>? = lastFill

    /**
     * Fills a login from the vault into this page. [expectedOrigin] is the
     * credential's origin as Dart matched it; when present, nothing is sent unless it equals
     * the origin of the page now shown, and it (not a page-derived value) is sent to logins.js,
     * whose own location.origin check then binds the fill to the document. When absent (older
     * Dart), the current page origin is used as before — Dart must pass it to close the race
     * where the page navigated after Dart matched the credential. Returns {ok, reason}:
     * ok means the fill message was sent; the page's fillResult arrives as a loginFillResult event.
     */
    fun fillLogin(user: String, pass: String, expectedOrigin: String? = null): Map<String, Any?> {
        if (!loginRegistered || !LoginExtension.isConnected()) return mapOf("ok" to false, "reason" to "no_login_port")
        val currentOrigin = originOf(currentUrl)?.trimEnd('/')
            ?: return mapOf("ok" to false, "reason" to "not_a_web_page")
        val wanted = expectedOrigin?.trim()?.takeIf { it.isNotEmpty() }
        if (wanted != null && normalizeOrigin(wanted) != normalizeOrigin(currentOrigin)) {
            // The page moved after Dart matched the credential: send nothing.
            lastFill = mapOf("ok" to false, "origin" to currentOrigin, "reason" to "origin_mismatch")
            DebugLog.add("login", "fill refused: origin mismatch", persist = false)
            return mapOf("ok" to false, "reason" to "origin_mismatch")
        }
        val bound = loginBoundOrigin
        if (bound != null && normalizeOrigin(bound) != normalizeOrigin(currentOrigin)) {
            lastFill = mapOf("ok" to false, "origin" to currentOrigin, "reason" to "origin_mismatch")
            return mapOf("ok" to false, "reason" to "origin_mismatch")
        }
        val originToSend = wanted?.trimEnd('/') ?: currentOrigin
        val id = LoginExtension.nextRequestId()
        pendingFillOrigin = currentOrigin
        LoginExtension.awaitReply(id, this)
        val sent = LoginExtension.send(
            org.json.JSONObject()
                .put("type", "fill")
                .put("id", id)
                .put("user", user)
                .put("pass", pass)
                .put("origin", originToSend),
        )
        return if (sent) {
            mapOf("ok" to true, "reason" to null)
        } else {
            LoginExtension.cancelReply(id)
            pendingFillOrigin = null
            lastFill = mapOf("ok" to false, "origin" to currentOrigin, "reason" to "send_failed")
            mapOf("ok" to false, "reason" to "send_failed")
        }
    }

    /** Fills card/address fields by standard autocomplete tokens. Same origin binding as logins. */
    fun fillProfile(fields: Map<String, String>, expectedOrigin: String): Map<String, Any?> {
        if (!loginRegistered || !LoginExtension.isConnected()) return mapOf("ok" to false, "reason" to "no_login_port")
        val currentOrigin = originOf(currentUrl)?.trimEnd('/')
            ?: return mapOf("ok" to false, "reason" to "not_a_web_page")
        if (normalizeOrigin(expectedOrigin) != normalizeOrigin(currentOrigin)) {
            return mapOf("ok" to false, "reason" to "origin_mismatch")
        }
        val allowed = setOf("cc-name","cc-number","cc-exp-month","cc-exp-year","cc-exp","cc-exp-short","cc-csc",
            "name","given-name","family-name","street-address","address-line1","address-level2",
            "address-level1","postal-code","country","country-name","tel","email")
        val clean = org.json.JSONObject()
        for ((k,v) in fields) if (k in allowed && v.isNotEmpty()) clean.put(k, v.take(200))
        if (clean.length() == 0) return mapOf("ok" to false, "reason" to "no_fields")
        val id = LoginExtension.nextRequestId()
        pendingFillOrigin = currentOrigin
        LoginExtension.awaitReply(id, this)
        val sent = LoginExtension.send(
            org.json.JSONObject().put("type", "fillProfile").put("id", id)
                .put("fields", clean).put("origin", expectedOrigin.trimEnd('/')),
        )
        return if (sent) {
            mapOf("ok" to true, "reason" to null)
        } else {
            LoginExtension.cancelReply(id)
            pendingFillOrigin = null
            mapOf("ok" to false, "reason" to "send_failed")
        }
    }
    private var lastSecurity: GeckoSession.ProgressDelegate.SecurityInformation? = null
    /** Host [lastSecurity] belongs to, so stale certificate info is never shown for another site. */
    private var securityHost: String? = null

    @Volatile private var geckoMediaSession: GeckoMediaSession? = null

    // Web Media Session metadata for the background-audio notification and
    // lock screen (title/artist/album/artwork/position), as Gecko reports it.
    @Volatile private var mediaTitle: String = ""
    /** Real address of the playing page, captured while it plays.
     *  Going Home parks the tab and currentUrl becomes the new-tab
     *  address, so thumbnail-tap restore must use this, not that. */
    @Volatile private var mediaPageUrl: String = ""
    fun mediaPageUrl(): String = mediaPageUrl
    private fun noteMediaPageUrl() {
        if ((currentUrl.startsWith("http://") || currentUrl.startsWith("https://")) &&
            !currentUrl.contains("oxide://") && !isOnionAddress(currentUrl)
        ) {
            mediaPageUrl = currentUrl
        }
    }

    /** True for an .onion address, however this tab reached it. */
    internal fun isOnionAddress(url: String): Boolean {
        val host = Uri.parse(url).host?.lowercase()?.trimEnd('.') ?: return false
        return host == "onion" || host.endsWith(".onion")
    }
    @Volatile private var mediaArtist: String = ""
    @Volatile private var mediaAlbum: String = ""
    @Volatile private var mediaArtwork: android.graphics.Bitmap? = null
    @Volatile private var mediaDurationSec: Double = 0.0
    @Volatile private var mediaPositionSec: Double = 0.0
    // When [mediaPositionSec] was reported, and whether playback is
    // running: sites (YouTube) call setPositionState once at 0:00 and
    // then rarely or never again, so reading the raw reported position
    // left Home's progress stuck at 0:00 for the whole track. The live
    // position is extrapolated from the last report while playing,
    // exactly as Android's own media session does, and re-based on
    // every fresh report/seek/pause.
    @Volatile private var mediaPositionAtMs: Long = 0L
    @Volatile private var mediaIsPlaying: Boolean = false
    @Volatile private var mediaRate: Double = 1.0
    @Volatile private var mediaFeatures: Long = 0L
    @Volatile private var mediaArtworkGen: Int = 0

    /** Standard tab (incl. container), live web page: the only kind that may play in the background. */
    fun backgroundAudioEligible(): Boolean =
        !disposed && !isTor && ownContextId == null &&
            // A standard tab redirected to an onion address is not
            // eligible either: its title/host must never reach the
            // media notification, lock screen or Home Now Playing.
            !isOnionAddress(currentUrl) &&
            (currentUrl.startsWith("http://") || currentUrl.startsWith("https://"))

    /**
     * Applies the Background Play setting to this live session: standard tabs
     * stop suspending media while inactive, and the content script arms its
     * page-visibility shim (YouTube pauses itself on document.hidden).
     * Private/Tor always suspend and never get the shim.
     */
    fun applyBackgroundPlay(enabled: Boolean) {
        val on = enabled && ownContextId == null && !isTor
        try { session.settings.setSuspendMediaWhenInactive(!on) } catch (_: Throwable) { }
        if (loginRegistered) {
            LoginExtension.send(
                org.json.JSONObject().put("type", "backgroundPlay").put("on", on)
                    .put("origin", originOf(currentUrl)?.trimEnd('/') ?: ""),
            )
        }
    }

    /** Resumed from the notification while another tab is foreground: re-take the hold. */
    fun activateForBackground() {
        if (!isShownTab() && backgroundAudioEligible()) {
            applyBackgroundPlay(true)
            try { session.setActive(true) } catch (_: Throwable) { }
        }
    }

    /** Paused while another tab is foreground: release the keep-active hold. */
    fun deactivateIfBackground() {
        if (!isShownTab()) {
            try { session.setActive(false) } catch (_: Throwable) { }
        }
    }

    fun mediaArtist(): String = mediaArtist
    fun mediaAlbum(): String = mediaAlbum
    fun mediaArtwork(): android.graphics.Bitmap? = mediaArtwork
    fun mediaDurationMs(): Long =
        if (mediaDurationSec.isFinite() && mediaDurationSec > 0) (mediaDurationSec * 1000).toLong() else -1L

    /** Live position: last reported position plus elapsed playback. */
    private fun liveMediaPositionSec(): Double {
        var pos = mediaPositionSec
        if (!pos.isFinite() || pos < 0) return -1.0
        if (mediaIsPlaying && mediaPositionAtMs > 0L) {
            val elapsedSec =
                (android.os.SystemClock.elapsedRealtime() - mediaPositionAtMs) / 1000.0
            if (elapsedSec > 0) pos += elapsedSec * mediaRate().toDouble()
        }
        val dur = mediaDurationSec
        if (dur.isFinite() && dur > 0 && pos > dur) pos = dur
        return pos
    }

    fun mediaPositionMs(): Long {
        val pos = liveMediaPositionSec()
        return if (pos >= 0) (pos * 1000).toLong() else -1L
    }

    fun mediaRate(): Float =
        if (mediaRate.isFinite() && mediaRate > 0) mediaRate.toFloat() else 1f

    /**
     * Play/pause as Gecko (or a transport action) reports it: pausing
     * freezes the extrapolated position, resuming re-bases the clock so
     * the paused gap is never counted as playback.
     */
    fun noteMediaPlaying(on: Boolean) {
        if (on == mediaIsPlaying) {
            if (on && mediaPositionAtMs == 0L) {
                mediaPositionAtMs = android.os.SystemClock.elapsedRealtime()
            }
            return
        }
        if (!on) {
            val frozen = liveMediaPositionSec()
            if (frozen >= 0) mediaPositionSec = frozen
        }
        mediaIsPlaying = on
        mediaPositionAtMs = android.os.SystemClock.elapsedRealtime()
    }
    fun mediaFeatures(): Long = mediaFeatures

    /** Transport from the notification/lock screen, via Gecko's media session. */
    fun mediaSeekTo(positionMs: Long) {
        val durMs = mediaDurationMs()
        val target = if (durMs > 1000) positionMs.coerceIn(0, durMs - 500) else positionMs.coerceAtLeast(0)
        // Optimistic position: Gecko only reports position on its own
        // schedule, so Home kept showing the stale end (6:12/6:12).
        mediaPositionSec = target / 1000.0
        mediaPositionAtMs = android.os.SystemClock.elapsedRealtime()
        val ms = geckoMediaSession
        if (ms != null) {
            try { ms.seekTo(target / 1000.0, false) } catch (_: Throwable) { }
        }
        // Always also ask the page: at end-of-track Gecko deactivates
        // its media session (geckoMediaSession = null / seek no-ops),
        // and only setting currentTime revives seek-back. Same target,
        // so a double seek is harmless.
        if (loginRegistered && backgroundAudioEligible()) {
            LoginExtension.send(
                org.json.JSONObject().put("type", "video")
                    .put("cmd", "seek").put("positionMs", target)
                    .put("origin", originOf(currentUrl)?.trimEnd('/') ?: ""),
            )
        }
        MediaPlayback.metadataChanged(this)
    }
    fun mediaNext() = mediaTrack(next = true)
    fun mediaPrevious() = mediaTrack(next = false)

    /**
     * Next/previous video from the notification/lock screen. Prefer the
     * site's Web Media Session handler when Gecko reports one; otherwise
     * ask the standard-tab content script to use the player's own
     * next/previous control (YouTube does not reliably report track
     * features through GeckoView, so feature-gating hid the buttons).
     */
    private fun mediaTrack(next: Boolean) {
        if (!backgroundAudioEligible()) return
        val feature = if (next) {
            GeckoMediaSession.Feature.NEXT_TRACK
        } else {
            GeckoMediaSession.Feature.PREVIOUS_TRACK
        }
        val ms = geckoMediaSession
        if (ms != null && mediaFeatures and feature != 0L) {
            try {
                if (next) ms.nextTrack() else ms.previousTrack()
                return
            } catch (_: Throwable) { }
        }
        if (!loginRegistered) return
        LoginExtension.send(
            org.json.JSONObject().put("type", "video")
                .put("cmd", if (next) "next" else "previous")
                .put("origin", originOf(currentUrl)?.trimEnd('/') ?: ""),
        )
    }
    fun mediaStop() { try { geckoMediaSession?.stop() } catch (_: Throwable) { } }

    /** Background audio: play or pause this page's video (from the notification or the media session). */
    fun mediaPlayback(play: Boolean) {
        noteMediaPlaying(play)
        // Prefer Gecko's media session (works without the content-script port).
        val ms = geckoMediaSession
        if (ms != null) {
            try { if (play) ms.play() else ms.pause(); return } catch (_: Throwable) { }
        }
        if (!loginRegistered) return
        LoginExtension.send(
            org.json.JSONObject().put("type", "video")
                .put("cmd", if (play) "play" else "pause")
                .put("origin", originOf(currentUrl)?.trimEnd('/') ?: ""),
        )
    }

    /** Dart tab id this page belongs to (Now Playing/notification tap target). */
    fun tabId(): String = traceTab

    /** Title for the background-audio notification. Blank on an onion page. */
    fun notificationTitle(): String =
        if (isOnionAddress(currentUrl)) ""
        else mediaTitle.ifBlank { pageTitle.ifBlank { notificationHost() } }

    fun notificationHost(): String =
        if (isOnionAddress(currentUrl)) "" else Uri.parse(currentUrl).host ?: ""

    /** Address of the page now shown (tab status and the blocked counter). */
    fun currentAddress(): String = currentUrl

    /** PRIVATE and TOR tabs have their own context, so they are isolated. Normal and container tabs are not. */
    fun isolated(): Boolean = ownContextId != null

    /** Certificate details for the Shield popover. Same map shape as the old WebView path. */
    fun certificate(): Map<String, Any?>? {
        val info = lastSecurity ?: return null
        // Never report a previous page's certificate: the security state must belong to this host.
        val currentHost = Uri.parse(currentUrl).host?.lowercase()?.trimEnd('.')
        if (currentHost.isNullOrEmpty() || currentHost != securityHost) return null
        val cert = info.certificate as? java.security.cert.X509Certificate
        fun commonName(dn: String): String? =
            dn.split(",").map { it.trim() }.firstOrNull { it.startsWith("CN=") }?.substringAfter("=")
        fun fingerprint(algorithm: String): String? = cert?.let {
            try {
                java.security.MessageDigest.getInstance(algorithm).digest(it.encoded)
                    .joinToString(":") { b -> "%02X".format(b) }
            } catch (_: Throwable) { null }
        }
        fun publicKeyInfo(): String? = cert?.publicKey?.let { key ->
            val bits = when (key) {
                is java.security.interfaces.RSAPublicKey -> key.modulus.bitLength()
                is java.security.interfaces.ECPublicKey -> key.params?.curve?.field?.fieldSize
                else -> null
            }
            if (bits != null) "${key.algorithm} $bits bits" else key.algorithm
        }
        return mapOf(
            "issuedTo" to cert?.subjectX500Principal?.name?.let { commonName(it) },
            "issuedBy" to cert?.issuerX500Principal?.name?.let { commonName(it) },
            // Chrome certificate-viewer fields, all read from the real
            // X509 certificate Gecko negotiated. Anything Gecko does
            // not expose stays null and the UI says so honestly.
            "subjectDn" to cert?.subjectX500Principal?.name,
            "issuerDn" to cert?.issuerX500Principal?.name,
            "serialNumber" to cert?.serialNumber?.toString(16)?.uppercase(),
            "version" to cert?.version,
            "signatureAlgorithm" to cert?.sigAlgName,
            "publicKey" to publicKeyInfo(),
            "sha256Fingerprint" to fingerprint("SHA-256"),
            "sha1Fingerprint" to fingerprint("SHA-1"),
            "isCa" to (cert?.basicConstraints?.let { it >= 0 } ),
            "validFrom" to cert?.notBefore?.time,
            "validUntil" to cert?.notAfter?.time,
            // DNS names the certificate covers (subject alternative names, type 2).
            "coveredDomains" to (cert?.subjectAlternativeNames
                ?.mapNotNull { e -> if ((e[0] as? Int) == 2) e[1] as? String else null }
                ?: emptyList<String>()),
            // Mixed content as GeckoView reports it for this page. Active is scripts and frames, passive is images and media.
            "mixedActive" to info.mixedModeActive,
            "mixedPassive" to info.mixedModePassive,
            // An https page with no certificate has a TLS problem; GeckoView does not expose a
            // separate error flag here, so that is the honest signal available.
            "sslError" to (Uri.parse(currentUrl).scheme?.lowercase() == "https" && cert == null),
        )
    }

    /** Thumbnail for the tab switcher: JPEG bytes of the viewport, or null. Same rule as the old WebView path. */
    fun snapshot(rawOnDone: (ByteArray?) -> Unit) {
        // Exactly once, with a timeout, whatever the capture does.
        val finished = java.util.concurrent.atomic.AtomicBoolean(false)
        val onDone: (ByteArray?) -> Unit = { bytes ->
            if (finished.compareAndSet(false, true)) rawOnDone(bytes)
        }
        main.postDelayed({ onDone(null) }, OP_TIMEOUT_MS)
        // (grid crash fix): no capture for a Private or Tor session (isolated), a disposed page, or a view
        // that is hidden or detached. FLAG_SECURE blanks these, and capturing them is what crashed the grid.
        val shown = shownView
        if (isolated() || disposed || shown == null || !shown.isAttachedToWindow) {
            main.post { onDone(null) }
            return
        }
        val pending = try {
            shown.capturePixels()
        } catch (t: Throwable) {
            DebugLog.add("snap", "capturePixels threw ${t.javaClass.simpleName}", persist = false)
            main.post { onDone(null) }
            return
        }
        pending.accept({ bmp ->
            if (bmp == null) {
                main.post { onDone(null) }
            } else {
                // One bounded worker encodes (SnapshotWorker). A full queue rejects the capture at once.
                SnapshotWorker.submit(
                    Runnable {
                        // encodeThumbnail no longer recycles the caller's bitmap;
                        // this caller owns it and recycles it after encoding, whatever happens.
                        val bytes = try {
                            encodeThumbnail(bmp)
                        } finally {
                            if (!bmp.isRecycled) bmp.recycle()
                        }
                        main.post { onDone(bytes) }
                    },
                    onRejected = {
                        // The runnable never ran, so this is the only recycle on this path.
                        if (!bmp.isRecycled) bmp.recycle()
                        main.post { onDone(null) }
                    },
                )
            }
        }, { _ -> main.post { onDone(null) } })
    }

    /**
     * Full-page screenshot: GeckoView only captures the
     * viewport, so the page is scrolled one viewport at a time and the
     * captures are stitched into one JPEG written to [uri]. Caps mirror
     * screenshotPlan in Dart: 30 shots, 30,000 CSS px, and a 16,384 px
     * tall bitmap (scaled down past that). Fixed/sticky elements repeat
     * in each shot — a known limit of scroll-stitching. The original
     * scroll position is restored whatever happens. Standard tabs only:
     * private/Tor sessions are refused like thumbnails. Calls back once
     * on the main thread with {ok, width, height, shots, truncated, reason}.
     */
    fun fullPageScreenshot(uri: android.net.Uri, rawOnDone: (Map<String, Any?>) -> Unit) {
        val finished = java.util.concurrent.atomic.AtomicBoolean(false)
        val onDone: (Map<String, Any?>) -> Unit = { outcome ->
            if (finished.compareAndSet(false, true)) main.post { rawOnDone(outcome) }
        }
        fun fail(reason: String) = onDone(
            mapOf(
                "ok" to false, "reason" to reason,
                "width" to 0, "height" to 0, "shots" to 0, "truncated" to false,
            ),
        )
        val shown = shownView
        if (isolated() || disposed || shown == null || !shown.isAttachedToWindow) {
            fail("not_available")
            return
        }
        main.postDelayed({ fail("timeout") }, 90_000L)

        fun captureBitmap(then: (android.graphics.Bitmap?) -> Unit) {
            val view = shownView
            if (disposed || view == null || !view.isAttachedToWindow) {
                then(null)
                return
            }
            try {
                view.capturePixels().accept(
                    { bmp -> main.post { then(bmp) } },
                    { _ -> main.post { then(null) } },
                )
            } catch (_: Throwable) {
                then(null)
            }
        }

        fun writeJpeg(bitmap: android.graphics.Bitmap, shots: Int, truncated: Boolean) {
            // Same bounded worker as thumbnails: no new Thread per capture.
            SnapshotWorker.submit(
                Runnable {
                    val ok = runCatching {
                        hostContext.contentResolver.openOutputStream(uri, "w")?.use { out ->
                            check(bitmap.compress(android.graphics.Bitmap.CompressFormat.JPEG, 90, out))
                        } ?: error("no output")
                    }.isSuccess
                    val width = bitmap.width
                    val height = bitmap.height
                    if (!bitmap.isRecycled) bitmap.recycle()
                    if (ok) {
                        onDone(
                            mapOf(
                                "ok" to true, "reason" to null,
                                "width" to width, "height" to height,
                                "shots" to shots, "truncated" to truncated,
                            ),
                        )
                    } else {
                        fail("write_failed")
                    }
                },
                onRejected = {
                    if (!bitmap.isRecycled) bitmap.recycle()
                    fail("write_failed")
                },
            )
        }

        runPageAction("pageMetrics") { metricsJson ->
            val metrics = metricsJson?.let {
                runCatching { org.json.JSONObject(it) }.getOrNull()
            }
            val viewportCss = metrics?.optInt("innerHeight", 0) ?: 0
            val pageCss = metrics?.optInt("scrollHeight", 0) ?: 0
            val originalY = metrics?.optInt("scrollY", 0) ?: 0
            if (metrics == null || viewportCss <= 0 || pageCss <= 0) {
                // No page-script port (page still loading, or a document the
                // script cannot run in): save the visible viewport rather
                // than nothing, and say it was truncated.
                captureBitmap { bmp ->
                    if (bmp == null) fail("capture_failed")
                    else writeJpeg(bmp, shots = 1, truncated = true)
                }
                return@runPageAction
            }
            val cappedCss = minOf(pageCss, 30_000)
            val offsets = mutableListOf<Int>()
            var y = 0
            while (y + viewportCss < cappedCss && offsets.size < 29) {
                offsets.add(y)
                y += viewportCss
            }
            offsets.add(maxOf(0, cappedCss - viewportCss))
            val truncated = pageCss > 30_000 || offsets.size >= 30

            var stitched: android.graphics.Bitmap? = null
            var canvas: android.graphics.Canvas? = null
            var scale = 1f // bitmap px per CSS px, from the first capture
            var outScale = 1f // extra downscale to fit the height cap

            fun restoreAndFinish(outcome: () -> Unit) {
                runPageAction("scrollToY", originalY) { outcome() }
            }

            fun step(index: Int) {
                if (disposed) {
                    stitched?.recycle()
                    fail("capture_failed")
                    return
                }
                if (index >= offsets.size) {
                    val bitmap = stitched
                    if (bitmap == null) {
                        restoreAndFinish { fail("capture_failed") }
                    } else {
                        restoreAndFinish { writeJpeg(bitmap, offsets.size, truncated) }
                    }
                    return
                }
                runPageAction("scrollToY", offsets[index]) { actual ->
                    if (actual == null) {
                        stitched?.recycle()
                        restoreAndFinish { fail("capture_failed") }
                        return@runPageAction
                    }
                    // Let the scrolled page paint before capturing it.
                    main.postDelayed({
                        captureBitmap { bmp ->
                            if (bmp == null) {
                                stitched?.recycle()
                                restoreAndFinish { fail("capture_failed") }
                                return@captureBitmap
                            }
                            if (stitched == null) {
                                scale = bmp.height.toFloat() / viewportCss
                                val totalPx = (cappedCss * scale).toInt().coerceAtLeast(bmp.height)
                                outScale = if (totalPx > 16_384) 16_384f / totalPx else 1f
                                val outWidth = (bmp.width * outScale).toInt().coerceAtLeast(1)
                                val outHeight = (totalPx * outScale).toInt().coerceAtLeast(1)
                                stitched = android.graphics.Bitmap.createBitmap(
                                    outWidth, outHeight, android.graphics.Bitmap.Config.ARGB_8888,
                                )
                                canvas = android.graphics.Canvas(stitched!!)
                            }
                            val topPx = offsets[index] * scale * outScale
                            val dest = android.graphics.RectF(
                                0f, topPx,
                                bmp.width * outScale,
                                topPx + bmp.height * outScale,
                            )
                            canvas?.drawBitmap(bmp, null, dest, null)
                            if (!bmp.isRecycled) bmp.recycle()
                            step(index + 1)
                        }
                    }, 350L)
                }
            }
            step(0)
        }
    }

    /** Save Offline on GeckoView (owner decision: as PDF). Writes the page to [uri]. Calls back on the main thread. */
    fun savePdf(uri: android.net.Uri, rawOnDone: (Boolean) -> Unit) {
        val finished = java.util.concurrent.atomic.AtomicBoolean(false)
        val onDone: (Boolean) -> Unit = { ok ->
            if (finished.compareAndSet(false, true)) rawOnDone(ok)
        }
        main.postDelayed({ onDone(false) }, PDF_TIMEOUT_MS)
        try {
            session.saveAsPdf().accept({ pdf ->
            if (pdf == null) {
                main.post { onDone(false) }
            } else {
                Thread {
                    val ok = runCatching {
                        hostContext.contentResolver.openOutputStream(uri, "w")?.use { out ->
                            pdf.use { input -> input.copyTo(out) }
                        } ?: error("no output")
                    }.isSuccess
                    main.post { onDone(ok) }
                }.start()
            }
            }, { _ -> main.post { onDone(false) } })
        } catch (_: Throwable) {
            onDone(false)
        }
    }

    /**
     * Prints this page through Android's print service. Saves a PDF first.
     * [onResult] is called exactly once on the main thread with {ok, reason}:
     * ok=true only when the print dialog was shown; otherwise reason is one of
     * "not_a_web_page", "no_activity", "pdf_empty", "pdf_failed", "no_print_service",
     * "print_failed". A user-selected page subset still prints the whole document
     * ( no PDF page-extraction library in the app; product decision).
     */
    fun printPage(onResult: (Map<String, Any?>) -> Unit = {}) {
        val finished = java.util.concurrent.atomic.AtomicBoolean(false)
        fun finish(ok: Boolean, reason: String?) {
            if (finished.compareAndSet(false, true)) {
                main.post { onResult(mapOf("ok" to ok, "reason" to reason)) }
            }
        }
        if (disposed || originOf(currentUrl) == null) {
            finish(false, "not_a_web_page")
            return
        }
        // The print job needs an Activity. Without one, nothing is written.
        val activity = ActivityHolder.current()
        if (activity == null) {
            DebugLog.add("print", "print skipped: no activity", persist = false)
            finish(false, "no_activity")
            return
        }
        try {
            session.saveAsPdf().accept({ pdf ->
                if (pdf != null) {
                    Thread {
                        try {
                            val file = GeckoPrint.saveToCache(activity, pdf)
                            if (file.length() == 0L) {
                                GeckoPrint.discard(file)
                                DebugLog.add("print", "pdf empty", persist = false)
                                finish(false, "pdf_empty")
                            } else {
                                main.post {
                                    // The activity may have gone while the PDF was written.
                                    val current = ActivityHolder.current()
                                    if (current == null) {
                                        GeckoPrint.discard(file)
                                        finish(false, "no_activity")
                                    } else {
                                        val reason = GeckoPrint.printFile(current, file, "Oxide page")
                                        finish(reason == null, reason)
                                    }
                                }
                            }
                        } catch (t: Throwable) {
                            DebugLog.add("print", "pdf failed ${t.javaClass.simpleName}", persist = false)
                            finish(false, "pdf_failed")
                        }
                    }.start()
                } else {
                    DebugLog.add("print", "pdf empty", persist = false)
                    finish(false, "pdf_empty")
                }
            }, { e ->
                DebugLog.add("print", "pdf error ${e?.javaClass?.simpleName ?: "unknown"}", persist = false)
                finish(false, "pdf_failed")
            })
        } catch (t: Throwable) {
            DebugLog.add("print", "pdf failed ${t.javaClass.simpleName}", persist = false)
            finish(false, "pdf_failed")
        }
    }

    /** True when this GeckoView session is in private mode (PRIVATE or TOR). Unknown counts as private. */
    private fun privateSession(): Boolean = try {
        session.settings.usePrivateMode
    } catch (_: Throwable) {
        true
    }

    /**
     * Scheme and host (with a non-default port) only, as "https://host/".
     * Null when not http(s). IPv6 hosts are bracketed so the value matches
     * location.origin and Dart origin keys: "https://[::1]:8443/". The host is lower-cased;
     * a trailing dot is kept, as location.origin keeps it.
     */
    private fun originOf(url: String): String? = try {
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        val host = uri.host?.lowercase()
        if ((scheme != "http" && scheme != "https") || host.isNullOrEmpty()) null
        else {
            val shownHost = if (':' in host) "[$host]" else host // Uri.host is never bracketed
            val defaultPort = (scheme == "http" && uri.port == 80) || (scheme == "https" && uri.port == 443)
            if (uri.port == -1 || defaultPort) "$scheme://$shownHost/" else "$scheme://$shownHost:${uri.port}/"
        }
    } catch (_: Throwable) {
        null
    }

    /**
     * Canonical form of an origin for comparison only: lower case, no trailing slash, no
     * trailing host dot, no default port, IPv6 bracketed. Null when [raw] is not an http(s)
     * origin (including the opaque origin "null"). Two origins are the same site for login
     * purposes exactly when their canonical forms are equal.
     */
    /** This page's current origin in canonical form, for LoginExtension message routing. */
    internal fun normalizedCurrentOrigin(): String? = normalizeOrigin(currentUrl)

    private fun normalizeOrigin(raw: String): String? {
        val origin = originOf(raw.trim())?.trimEnd('/') ?: return null
        val schemeEnd = origin.indexOf("://")
        if (schemeEnd < 0) return null
        val authority = origin.substring(schemeEnd + 3)
        val hostPart = if (authority.startsWith("[")) {
            val close = authority.indexOf(']')
            if (close < 0) return null
            authority.substring(0, close + 1) + authority.substring(close + 1)
        } else {
            val host = authority.substringBefore(':').trimEnd('.')
            val port = authority.substringAfter(':', "")
            if (port.isEmpty()) host else "$host:$port"
        }
        return origin.substring(0, schemeEnd + 3) + hostPart
    }

    /** Reader channel for this page; set once the reader extension is attached. */
    private var reader: ReaderChannel? = null
    /** Token for a Tor tab; null for other tabs. */
    private var torToken: String? = null
    /** Tor tabs wait for the extension to register them before any real address loads. */
    /** The container this page belongs to, or null for an uncontained tab. */
    private val mySlot: Int? = slot
    private var torRegistered = !isTor
    private var pendingUrl: String? = null
    /** A reload/back/forward waiting for Tor readiness in an attached Tor tab (latest one wins). */
    private var pendingTorAction: String? = null
    /**
     * Residual: address of a Tor load that errored while the route was not ready.
     * Reloaded once when readiness returns; cleared by a successful load, a fresh Dart load,
     * Home or dispose, so it can never reload in a loop.
     */
    private var torErroredUrl: String? = null
    private var torAutoRetryUrl: String? = null
    private var torAutoRetryAttempts = 0
    private var torAutoRetryPending = false
    /** Distinct readiness-waiter key for the reload, so it cannot replace the pending-load waiter. */
    private val torReloadWaiterKey = Any()

    /** True when [url] is queued and not yet sent to the session (duplicate-load guard in TabManager). */
    internal fun hasQueuedLoad(url: String): Boolean = pendingUrl == url

    init {
        session.navigationDelegate = object : GeckoSession.NavigationDelegate {
            override fun onCanGoBack(session: GeckoSession, canGoBack: Boolean) {
                onEvent(mapOf("type" to "nav_state", "canBack" to canGoBack))
            }

            override fun onCanGoForward(session: GeckoSession, canGoForward: Boolean) {
                onEvent(mapOf("type" to "nav_state", "canForward" to canGoForward))
            }

            /**
             * Blocks app links (intent, market, custom app schemes) before they load.
             * Web links: a page's own navigation goes to the Dart RequestPolicy only when that policy
             * would change it (plain http, tracking parameters). See [handOverToPolicy].
             * Limit: a form POST that gets handed over loads as a GET.
             */
            override fun onLoadRequest(
                session: GeckoSession,
                request: GeckoSession.NavigationDelegate.LoadRequest,
            ): GeckoResult<AllowOrDeny>? {
                // Decided here, synchronously; nothing waits for Dart. A check that throws must not leave
                // the navigation undecided: a plain web navigation is allowed, anything else is refused.
                val target = request.uri ?: return GeckoResult.fromValue(AllowOrDeny.ALLOW)
                DebugLog.navStage(traceTab, "4_onLoadRequest", persist = !isolated())
                return try {
                    decideLoad(request, target)
                } catch (e: Exception) {
                    DebugLog.navStage(traceTab, "4_onLoadRequest", persist = !isolated(), detail = "check_failed=${e.javaClass.simpleName}")
                    val web = target.startsWith("http://") || target.startsWith("https://")
                    GeckoResult.fromValue(if (web) AllowOrDeny.ALLOW else AllowOrDeny.DENY)
                }
            }

            /**
             * A popup the user allowed: create a real tab with the opener's isolation and hand its
             * session to Gecko, which loads [uri] in it. Dart is told through the `popupTab` event.
             * Anything but a web address (or about:blank, which OAuth flows navigate afterwards)
             * is refused.
             */
            override fun onNewSession(session: GeckoSession, uri: String): GeckoResult<GeckoSession>? {
                // A popup must never crash the app: any failure here denies
                // the popup (null) and the opener page keeps working.
                return try {
                val scheme = Uri.parse(uri).scheme?.lowercase() ?: ""
                if (scheme != "http" && scheme != "https" && uri != "about:blank") return null
                val page = TabManager.openPopup(traceTab, uri) ?: return null
                // A Tor popup must not load before the Tor route is ready. Gecko loads
                // the address in the returned session itself, so hold it in the readiness queue
                // (fail closed) and let the queued load run once Tor is registered and ready.
                page.holdTorPopupLoad(uri)
                GeckoResult.fromValue(page.session)
                } catch (t: Throwable) {
                    DebugLog.add("tab", "popup failed ${t.javaClass.simpleName}", persist = !isolated())
                    null
                }
            }

            override fun onLocationChange(
                session: GeckoSession,
                url: String?,
                perms: MutableList<GeckoSession.PermissionDelegate.ContentPermission>,
                hasUserGesture: Boolean,
            ) {
                // About:blank is GeckoView's blank page, not an address. Ignored, so the
                // address bar never shows it (it used to join onto the old host as "example.comblank").
                if (url == "about:blank") {
                    // Not an address-bar address, but pull-to-refresh must
                    // turn off on the blank page (see ptrPageUrl).
                    notePtrLocation(url)
                    return
                }
                val previous = currentUrl
                currentUrl = url ?: ""
                // A new document starts at its top until Gecko reports
                // otherwise (scroll restoration reports through the scroll
                // delegate). A hash/pushState change keeps the position.
                // Without this, the previous page's scroll position either
                // blocked pull-to-refresh at the new page's top or, after
                // a reset elsewhere, let it fire mid-page.
                if (previous.substringBefore('#') != currentUrl.substringBefore('#')) {
                    lastScrollY = 0
                }
                notePtrLocation(url)
                // A new origin starts unbound: the previous document's
                // login binding and any fill it was owed do not carry over.
                if (normalizeOrigin(previous) != normalizeOrigin(currentUrl)) {
                    loginBoundOrigin = null
                    pendingFillOrigin = null
                }
                // Background audio: a playing video from the old page is gone. A same-document
                // change (hash, history.pushState) keeps the video, so it does not clear tracking.
                if (previous.substringBefore('#') != currentUrl.substringBefore('#')) {
                    MediaPlayback.pageStarted(this@GeckoPageView)
                    lastSecurity = null
                    securityHost = null
                }
                // Bounce tracking: leaving a listed tracker clears its site storage.
                BounceTracking.trackerLeaving(previous, url?.let { Uri.parse(it).host })?.let { GeckoEngine.clearSiteStorage(it) }
                // Onion-Location: same check as the old WebView path. Standard tabs only; the user
                // is asked before anything opens. The check runs on a worker thread, so post the event.
                // Never for a PRIVATE or TOR session, and never while Tor runs. Only the origin
                // is requested (scheme and host, no path or query), so the page address does not leave the device.
                if (!isTor && !privateSession() && !TorRouteExtension.isTorActive() && url != null && url.startsWith("http")) {
                    val origin = originOf(url)
                    if (origin != null) {
                        val checkedHost = Uri.parse(origin).host?.lowercase()?.trimEnd('.') ?: ""
                        OnionLocation.check(origin, checkedHost) { target ->
                            main.post {
                                // Drop a stale result: the tab must still be on the checked host.
                                val nowHost = Uri.parse(currentUrl).host?.lowercase()?.trimEnd('.')
                                if (!disposed && nowHost == checkedHost) {
                                    onEvent(mapOf("type" to "onion_location", "url" to target, "host" to checkedHost))
                                }
                            }
                        }
                    }
                }
                onEvent(mapOf("type" to "url", "url" to url))
            }

            override fun onLoadError(
                session: GeckoSession,
                uri: String?,
                error: WebRequestError,
            ): GeckoResult<String>? {
                // The exact GeckoView error code, with the elapsed time. No address.
                if (uri?.startsWith("moz-extension:") == true) {
                    // an extension page failed. The extension name and error category only.
                    DebugLog.add(
                        "ext",
                        "page load_error name=${AddonManager.nameForExtensionUrl(uri)} code=${error.code} category=${geckoErrorCategory(error.code)}",
                        persist = !isolated() && !isTor,
                    )
                }
                DebugLog.navStage(
                    traceTab,
                    "load_error",
                    persist = !isolated(),
                    detail = "code=${error.code} category=${geckoErrorCategory(error.code)}",
                )
                // A Tor failure gets its own short line, with the error code and category only. No address
                // and nothing persisted, so Tor leaves no trace on disk.
                if (isTor) {
                    DebugLog.add(
                        "tor-err",
                        "[tor-err] code=${torErrorCodeName(error.code)} category=${geckoErrorCategory(error.code)}",
                        persist = false,
                    )
                }
                // First onion load: Tor can say Connected before the HS
                // descriptor/circuit is usable, so the first attempt fails
                // NETWORK and a manual retry ~30 s later works (reproduced
                // on emulator). Auto-retry transient Tor failures with
                // backoff and tell Dart "retrying" instead of flashing the
                // error card; only the final failure shows the card.
                val category = geckoErrorCategory(error.code)
                // GeckoView may report the error with an empty uri; the
                // page's current address is the failed load then.
                val effectiveUri = uri?.takeIf {
                    it.startsWith("http://") || it.startsWith("https://")
                } ?: currentUrl
                DebugLog.add(
                    "tor-err",
                    "[tor-err] load_error isTor=$isTor category=$category code=${torErrorCodeName(error.code)} uriEmpty=${uri.isNullOrEmpty()} attempts=$torAutoRetryAttempts pending=$torAutoRetryPending",
                    persist = false,
                )
                if (isTor &&
                    (effectiveUri.startsWith("http://") || effectiveUri.startsWith("https://")) &&
                    (category == "network" || category == "host" ||
                        (category == "other" && effectiveUri.contains(".onion")))
                ) {
                    if (torAutoRetryUrl != effectiveUri) {
                        torAutoRetryUrl = effectiveUri
                        torAutoRetryAttempts = 0
                    }
                    // Duplicate error callbacks for one attempt must not
                    // burn the whole retry budget at once.
                    if (torAutoRetryPending) return null
                    val delays = longArrayOf(2000L, 5000L, 10000L, 20000L)
                    if (torAutoRetryAttempts < delays.size) {
                        val delay = delays[torAutoRetryAttempts]
                        torAutoRetryAttempts++
                        torAutoRetryPending = true
                        torErroredUrl = effectiveUri
                        DebugLog.add(
                            "tor-err",
                            "[tor-err] auto-retry ${torAutoRetryAttempts}/${delays.size} in ${delay}ms category=$category",
                            persist = false,
                        )
                        onEvent(mapOf("type" to "tor_retrying", "url" to effectiveUri))
                        if (TorRouteExtension.isReady()) {
                            mainHandler.postDelayed({ reloadTorAfterRouteReady() }, delay)
                        } else {
                            TorRouteExtension.whenReady(torReloadWaiterKey) { reloadTorAfterRouteReady() }
                        }
                        return null
                    }
                }
                onEvent(
                    mapOf(
                        "type" to "error",
                        "url" to uri,
                        "category" to geckoErrorCategory(error.code),
                        // The short code, shown under "Load failed" on Tor tabs. No address.
                        "code" to torErrorCodeName(error.code),
                    ),
                )
                return null
            }
        }
        session.setScrollDelegate(object : GeckoSession.ScrollDelegate {
            override fun onScrollChanged(session: GeckoSession, scrollX: Int, scrollY: Int) {
                val dy = scrollY - lastScrollY
                lastScrollY = scrollY
                onEvent(mapOf("type" to "scroll", "y" to scrollY.toDouble(), "dy" to dy.toDouble(), "pinned" to (shownView?.shouldPinOnScreen() == true)))
            }
        })
        // Background playback: Gecko's own media session is the reliable playing signal.
        // The logins content-script port does not connect on GeckoView, so video reports via
        // logins.js alone are not enough. Standard tabs only (never private/onion).
        session.setMediaSessionDelegate(object : GeckoMediaSession.Delegate {
            private fun standard() = !isTor && ownContextId == null && !disposed
            override fun onActivated(s: GeckoSession, ms: GeckoMediaSession) {
                // Activation only means a media session exists (YouTube creates one while
                // paused). It is NOT a playing signal: treating it as playing would start
                // background audio for paused videos. Only onPlay marks playing.
                geckoMediaSession = ms
            }
            override fun onPlay(s: GeckoSession, ms: GeckoMediaSession) {
                noteMediaPageUrl()
                geckoMediaSession = ms
                noteMediaPlaying(true)
                if (standard()) {
                    // Arm background play before any hide can race us: session
                    // must not suspend, page must not see document.hidden.
                    applyBackgroundPlay(OxideNativeFlags.backgroundPlay)
                    MediaPlayback.setPlaying(this@GeckoPageView, true)
                }
            }
            override fun onPause(s: GeckoSession, ms: GeckoMediaSession) {
                noteMediaPlaying(false)
                if (standard()) MediaPlayback.setPlaying(this@GeckoPageView, false)
            }
            override fun onStop(s: GeckoSession, ms: GeckoMediaSession) {
                noteMediaPlaying(false)
                if (standard()) MediaPlayback.setPlaying(this@GeckoPageView, false)
            }
            override fun onDeactivated(s: GeckoSession, ms: GeckoMediaSession) {
                if (geckoMediaSession === ms) geckoMediaSession = null
                noteMediaPlaying(false)
                if (standard()) MediaPlayback.setPlaying(this@GeckoPageView, false)
            }
            override fun onMetadata(s: GeckoSession, ms: GeckoMediaSession, metadata: GeckoMediaSession.Metadata) {
                noteMediaPageUrl()
                if (!standard()) return
                val newTitle = metadata.title?.trim().orEmpty()
                if (newTitle.isNotBlank() && mediaTitle.isNotBlank() && newTitle != mediaTitle) {
                    // Next track: the old position/duration describe the
                    // previous one until its own position report lands.
                    mediaPositionSec = 0.0
                    mediaDurationSec = 0.0
                    mediaPositionAtMs = android.os.SystemClock.elapsedRealtime()
                }
                mediaTitle = newTitle
                mediaArtist = metadata.artist?.trim().orEmpty()
                mediaAlbum = metadata.album?.trim().orEmpty()
                if (mediaTitle.isNotBlank()) pageTitle = mediaTitle
                val gen = ++mediaArtworkGen
                val artwork = metadata.artwork
                if (artwork == null) {
                    mediaArtwork = null
                } else {
                    try {
                        artwork.getBitmap(512).accept({ bmp ->
                            if (gen == mediaArtworkGen && !disposed) {
                                mediaArtwork = bmp
                                MediaPlayback.metadataChanged(this@GeckoPageView)
                            }
                        }, { })
                    } catch (_: Throwable) { }
                }
                MediaPlayback.metadataChanged(this@GeckoPageView)
            }
            override fun onPositionState(
                s: GeckoSession, ms: GeckoMediaSession,
                state: GeckoMediaSession.PositionState,
            ) {
                noteMediaPageUrl()
                if (!standard()) return
                mediaDurationSec = state.duration
                mediaPositionSec = state.position
                mediaPositionAtMs = android.os.SystemClock.elapsedRealtime()
                // A reported rate of 0 while playing would freeze every
                // progress surface; keep the last sane rate instead.
                if (state.playbackRate.isFinite() && state.playbackRate > 0) {
                    mediaRate = state.playbackRate
                }
                MediaPlayback.metadataChanged(this@GeckoPageView)
            }
            override fun onFeatures(s: GeckoSession, ms: GeckoMediaSession, features: Long) {
                if (!standard()) return
                mediaFeatures = features
                MediaPlayback.metadataChanged(this@GeckoPageView)
            }
        })
        session.historyDelegate = object : GeckoSession.HistoryDelegate {
            // Session history, so the edge swipe knows which page is one step back or forward.
            override fun onHistoryStateChange(session: GeckoSession, historyList: GeckoSession.HistoryDelegate.HistoryList) {
                historyIndex = historyList.currentIndex
                historyUrls = List(historyList.size) { i -> historyList[i].uri ?: "" }
            }
        }
        session.progressDelegate = object : GeckoSession.ProgressDelegate {
            override fun onSecurityChange(session: GeckoSession, info: GeckoSession.ProgressDelegate.SecurityInformation) {
                lastSecurity = info
                securityHost = Uri.parse(currentUrl).host?.lowercase()?.trimEnd('.')
            }

            // The latest state of the page (batched by GeckoView). Kept in memory only, never on disk.
            override fun onSessionStateChange(session: GeckoSession, state: GeckoSession.SessionState) {
                savedState = state
            }

            override fun onPageStart(session: GeckoSession, url: String) {
                // about:blank and empty-host loads are not the user's page. They are not reported,
                // so they cannot reset the loading state of the real page.
                if (isBlankLoad(url)) {
                    // A blank load that starts while the real page is loading does not mark itself open,
                    // so its stop cannot swallow the real page's stop.
                    if (!realLoadOpen) blankLoadOpen = true
                    notePtrLocation(url)
                    return
                }
                blankLoadOpen = false
                realLoadOpen = true
                // New document: at its top, and the pull-to-refresh URL
                // gate follows the loading address (moz-extension:/about:
                // loads disable it before they finish).
                lastScrollY = 0
                notePtrLocation(url)
                // The old page's certificate no longer describes what is loading.
                lastSecurity = null
                securityHost = null
                loadStartedAt = android.os.SystemClock.elapsedRealtime()
                onEvent(mapOf("type" to "start", "url" to url))
            }

            override fun onProgressChange(session: GeckoSession, progress: Int) {
                // Progress of the real page only. 100 is the page's end (Dart also treats it as done).
                if (!realLoadOpen) return
                // repaint on each progress step.
                surface?.repaint("progress")
                onEvent(mapOf("type" to "progress", "value" to progress))
            }

            override fun onPageStop(session: GeckoSession, success: Boolean) {
                // The stop of an about:blank load that was never reported: nothing to report.
                if (blankLoadOpen) {
                    blankLoadOpen = false
                    return
                }
                // Reported whether the load succeeded or failed, so the page is never left "loading".
                realLoadOpen = false
                // The first page to stop starts the uBlock install that was deferred (UBlockExtension).
                UBlockExtension.firstPageStopped()
                GeckoEngine.noteFirstPageStopped()
                surface?.refresher?.isRefreshing = false
                if (success) {
                    torErroredUrl = null
                    torAutoRetryUrl = null
                    torAutoRetryAttempts = 0
                    torAutoRetryPending = false
                }
                keepFinishedPage(success)
                // repaint on stop, so a finished page is never left unpainted.
                surface?.repaint("stop")
                // Temporary debug log (DebugLog.kt): page-load time in milliseconds.
                if (loadStartedAt > 0L) {
                    val ms = android.os.SystemClock.elapsedRealtime() - loadStartedAt
                    // No host or URL in the log (it must not show where a page went).
                    DebugLog.add("page", "load ${ms} ms ok=$success")
                    loadStartedAt = 0L
                }
                // Nav trace for the stop of a real page (tab id and outcome only).
                DebugLog.navStage(traceTab, "7_onPageStop", persist = !isolated(), detail = "ok=$success")
                onEvent(mapOf("type" to "stop", "ok" to success))
            }
        }
        session.contentDelegate = object : GeckoSession.ContentDelegate {
            override fun onCrash(session: GeckoSession) {
                // The content process died. TabManager recreates the page and reloads its address.
                onEvent(mapOf("type" to "crash"))
            }

            override fun onKill(session: GeckoSession) {
                // The OS killed the content process. Same recovery as a crash.
                onEvent(mapOf("type" to "kill"))
            }

            override fun onFirstContentfulPaint(session: GeckoSession) {
                // The page's first paint. Dart settles a load that stays stuck after it (blocked trackers).
                onEvent(mapOf("type" to "fcp"))
                DebugLog.add("surface", "[surface] fcp tab=$traceTab", persist = !isolated())
                // repaint the view and its refresh wrapper on first paint.
                surface?.repaint("fcp")
                surface?.paintState("fcp")
            }

            override fun onTitleChange(session: GeckoSession, title: String?) {
                pageTitle = title ?: ""
                onEvent(mapOf("type" to "title", "title" to pageTitle))
            }

            override fun onExternalResponse(session: GeckoSession, response: WebResponse) {
                onEvent(mapOf("type" to "download", "url" to response.uri))
            }

            override fun onFullScreen(session: GeckoSession, fullScreen: Boolean) {
                onEvent(mapOf("type" to "fullscreen", "on" to fullScreen))
            }

            override fun onContextMenu(
                session: GeckoSession,
                screenX: Int,
                screenY: Int,
                element: GeckoSession.ContentDelegate.ContextElement,
            ) {
                // Link, source, title, alt text and the element kind go to Flutter.
                val link = element.linkUri ?: ""
                val src = element.srcUri ?: ""
                val kind = when (element.type) {
                    GeckoSession.ContentDelegate.ContextElement.TYPE_IMAGE -> "image"
                    GeckoSession.ContentDelegate.ContextElement.TYPE_VIDEO -> "video"
                    GeckoSession.ContentDelegate.ContextElement.TYPE_AUDIO -> "audio"
                    else -> "none"
                }
                if (link.isNotEmpty() || src.isNotEmpty()) {
                    onEvent(
                        mapOf(
                            "type" to "longpress",
                            "url" to link,
                            "src" to src,
                            "title" to (element.title ?: ""),
                            "alt" to (element.altText ?: ""),
                            "kind" to kind,
                        ),
                    )
                }
            }
        }
        session.permissionDelegate = object : GeckoSession.PermissionDelegate {
            override fun onContentPermissionRequest(
                session: GeckoSession,
                perm: GeckoSession.PermissionDelegate.ContentPermission,
            ): GeckoResult<Int>? {
                val key = when (perm.permission) {
                    GeckoSession.PermissionDelegate.PERMISSION_GEOLOCATION -> "location"
                    GeckoSession.PermissionDelegate.PERMISSION_DESKTOP_NOTIFICATION -> "notifications"
                    GeckoSession.PermissionDelegate.PERMISSION_AUTOPLAY_AUDIBLE,
                    GeckoSession.PermissionDelegate.PERMISSION_AUTOPLAY_INAUDIBLE -> "autoplay"
                    GeckoSession.PermissionDelegate.PERMISSION_MEDIA_KEY_SYSTEM_ACCESS -> "drm"
                    // Anything else is refused. Oxide does not grant unknown permissions.
                    else -> return GeckoResult.fromValue(GeckoSession.PermissionDelegate.ContentPermission.VALUE_DENY)
                }
                // Block All and Mock Location refuse geolocation without a prompt. Mock pages never
                // reach this point, because the page script answers them. This is the second layer.
                if (key == "location" && OxideNativeFlags.locationMode != "askEveryTime") {
                    return GeckoResult.fromValue(GeckoSession.PermissionDelegate.ContentPermission.VALUE_DENY)
                }
                val host = Uri.parse(perm.uri ?: "").host?.lowercase()?.trimEnd('.') ?: ""
                val result = GeckoResult<Int>()
                decide(host, listOf(key), perm.uri ?: "") { allow ->
                    result.complete(
                        if (allow) GeckoSession.PermissionDelegate.ContentPermission.VALUE_ALLOW
                        else GeckoSession.PermissionDelegate.ContentPermission.VALUE_DENY,
                    )
                }
                return result
            }

            /**
             * The page needs an Android runtime permission (camera, microphone, location). The site
             * policy is checked first: a blocked site is refused without asking Android. Otherwise the request goes to
             * RuntimePermissions on the current Activity. Every path calls grant() or reject() exactly once.
             */
            override fun onAndroidPermissionsRequest(
                session: GeckoSession,
                permissions: Array<out String>?,
                callback: GeckoSession.PermissionDelegate.Callback,
            ) {
                val wanted = permissions?.filterNotNull()?.toTypedArray() ?: emptyArray()
                if (wanted.isEmpty()) {
                    callback.reject()
                    return
                }
                // Fail closed: an Android permission with no site-policy key is refused, never
                // requested from the system. The host must be known, and the same allow/ask
                // decision as the content/media delegates applies (a just-given approval for this
                // host is reused, so the user is not asked twice for one request).
                val keys = wanted.map { GeckoEngine.androidKeyFor(it) }
                if (keys.any { it == null }) {
                    callback.reject()
                    return
                }
                val needs = keys.filterNotNull().distinct()
                if ("location" in needs && OxideNativeFlags.locationMode != "askEveryTime") {
                    callback.reject()
                    return
                }
                val host = Uri.parse(currentUrl).host?.lowercase()?.trimEnd('.') ?: ""
                decide(host, needs, currentUrl) { allow ->
                    if (!allow) {
                        callback.reject()
                    } else {
                        val activity = ActivityHolder.current()
                        RuntimePermissions.ensure(activity, wanted) { granted ->
                            if (granted) callback.grant() else callback.reject()
                        }
                    }
                }
            }

            override fun onMediaPermissionRequest(
                session: GeckoSession,
                uri: String,
                video: Array<out GeckoSession.PermissionDelegate.MediaSource>?,
                audio: Array<out GeckoSession.PermissionDelegate.MediaSource>?,
                callback: GeckoSession.PermissionDelegate.MediaCallback,
            ) {
                val host = Uri.parse(uri).host?.lowercase()?.trimEnd('.') ?: ""
                if (host.isEmpty()) {
                    callback.reject()
                    return
                }
                val wanted = mutableListOf<String>()
                if (!video.isNullOrEmpty()) wanted.add("camera")
                if (!audio.isNullOrEmpty()) wanted.add("mic")
                if (wanted.isEmpty()) {
                    callback.reject()
                    return
                }
                val values = wanted.map { SitePolicy.value(host, it) }
                if (values.any { it == "block" }) {
                    callback.reject()
                    return
                }
                val videoId = video?.firstOrNull()?.id
                val audioId = audio?.firstOrNull()?.id
                decide(host, wanted, uri) { allow ->
                    if (allow) callback.grant(videoId, audioId) else callback.reject()
                }
            }
        }
        // The page's own dialogs (alert, confirm, file, auth and the rest) are shown natively.
        session.promptDelegate = object : GeckoSession.PromptDelegate {
            override fun onAlertPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.AlertPrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    // A dialog from a tab that is not shown is dismissed, never stacked over the visible tab.
                    if (isShownTab()) PagePrompts.alert(prompt, it) else it.complete(prompt.dismiss())
                }

            override fun onButtonPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.ButtonPrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    // A dialog from a tab that is not shown is dismissed, never stacked over the visible tab.
                    if (isShownTab()) PagePrompts.button(prompt, it) else it.complete(prompt.dismiss())
                }

            override fun onTextPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.TextPrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    // A dialog from a tab that is not shown is dismissed, never stacked over the visible tab.
                    if (isShownTab()) PagePrompts.text(prompt, it) else it.complete(prompt.dismiss())
                }

            override fun onChoicePrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.ChoicePrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    // A dialog from a tab that is not shown is dismissed, never stacked over the visible tab.
                    if (isShownTab()) PagePrompts.choice(prompt, it) else it.complete(prompt.dismiss())
                }

            override fun onAuthPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.AuthPrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    if (!isShownTab()) {
                        it.complete(prompt.dismiss())
                    } else {
                        // A PRIVATE or TOR tab never saves a credential. The answer is for this request only.
                        // No verified challenging origin is available here, and
                        // a cross-origin subresource can trigger this
                        // prompt, so the top page origin must not be presented as
                        // the verified requester: label it as the page it appeared
                        // on and warn that the requester may differ.
                        val origin = originOf(currentUrl)?.trimEnd('/') ?: "Unknown site"
                        val page = when (tabKindLabel()) {
                            "tor" -> "$origin (Tor tab)"
                            "private" -> "$origin (private tab)"
                            "container" -> "$origin (container tab)"
                            else -> origin
                        }
                        val label = "Requested on page: $page\n" +
                            "The site asking may be different from this page. " +
                            "Only enter credentials for a site you trust."
                        PagePrompts.auth(prompt, memoryOnly = privateSession() || isolated(), originLabel = label, done = it)
                    }
                }

            override fun onColorPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.ColorPrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    // A dialog from a tab that is not shown is dismissed, never stacked over the visible tab.
                    if (isShownTab()) PagePrompts.color(prompt, it) else it.complete(prompt.dismiss())
                }

            override fun onDateTimePrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.DateTimePrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    // A dialog from a tab that is not shown is dismissed, never stacked over the visible tab.
                    if (isShownTab()) PagePrompts.dateTime(prompt, it) else it.complete(prompt.dismiss())
                }

            // A page file input opens the system picker on the current Activity.
            override fun onFilePrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.FilePrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                    // A dialog from a tab that is not shown is dismissed, never stacked over the visible tab.
                    if (isShownTab()) PagePrompts.file(prompt, it) else it.complete(prompt.dismiss())
                }

            override fun onBeforeUnloadPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.BeforeUnloadPrompt) =
                GeckoResult<AllowOrDeny>().also {
                    if (isShownTab()) {
                        PagePrompts.allowOrDeny("Leave this page?", "Changes you made may not be saved.", "Leave", it)
                    } else {
                        it.complete(AllowOrDeny.DENY)
                    }
                }.let { r -> GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also { out ->
                    r.accept({ v -> out.complete(prompt.confirm(v ?: AllowOrDeny.DENY)) }, { _ -> out.complete(prompt.dismiss()) })
                } }

            override fun onRepostConfirmPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.RepostConfirmPrompt) =
                GeckoResult<AllowOrDeny>().also {
                    if (isShownTab()) {
                        PagePrompts.allowOrDeny("Send again?", "This page was sent with data. Send it again?", "Send", it)
                    } else {
                        it.complete(AllowOrDeny.DENY)
                    }
                }.let { r -> GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also { out ->
                    r.accept({ v -> out.complete(prompt.confirm(v ?: AllowOrDeny.DENY)) }, { _ -> out.complete(prompt.dismiss()) })
                } }

            // Passkeys for a related origin need the user's consent; the default
            // PromptDelegate behaviour dismisses it and sign-in silently fails.
            override fun onWebAuthnRelatedOriginPrompt(
                session: GeckoSession,
                prompt: GeckoSession.PromptDelegate.WebAuthnRelatedOriginPrompt,
            ) = GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also {
                if (isShownTab()) PasskeyActivityDelegate.relatedOrigin(prompt, it)
                else it.complete(prompt.confirm(AllowOrDeny.DENY))
            }

            override fun onPopupPrompt(session: GeckoSession, prompt: GeckoSession.PromptDelegate.PopupPrompt) =
                GeckoResult<GeckoSession.PromptDelegate.PromptResponse>().also { out ->
                    // Site policy: with popups blocked, the popup is denied and the user is not asked.
                    val blocked = !isShownTab() ||
                        SitePolicy.value(Uri.parse(currentUrl).host ?: "", "popups") == "block"
                    PagePrompts.popup(prompt.targetUri, blocked, GeckoResult<AllowOrDeny>().also { r ->
                        r.accept({ v -> out.complete(prompt.confirm(v ?: AllowOrDeny.DENY)) }, { _ -> out.complete(prompt.dismiss()) })
                    })
                }
        }
        ReaderExtension.attach(session) { channel -> reader = channel }
        // Popup sessions stay unopened: Gecko opens the session returned
        // from onNewSession itself (see deferSessionOpen).
        if (!deferSessionOpen) session.open(GeckoEngine.runtime(context))
        // A page that calls window.print() also prints through the same path.
        session.setPrintDelegate(object : GeckoSession.PrintDelegate {
            override fun onPrint(printSession: GeckoSession) {
                // window.print() from a background tab must not open the print
                // flow over the foreground tab, and a shown page may not spam
                // it: at most one page-initiated print per interval. The user's
                // own Print menu item calls printPage() directly, unaffected.
                if (!isShownTab()) return
                val now = System.currentTimeMillis()
                if (now - lastPagePrintAtMs < PAGE_PRINT_MIN_INTERVAL_MS) return
                lastPagePrintAtMs = now
                printPage()
            }
        })
        if (!isTor && !privateSession()) {
            // Login capture and fill for standard/container tabs only (same rule as the old
            // WebView path). The extension background script owns the native port and routes
            // this page's messages here (LoginExtension); private and Tor tabs never register
            // and never run the content script.
            loginRegistered = true
            LoginExtension.register(this)
        }
        if (isTor) {
            // If the extension is not installed yet, the tab stays blank (fail closed).
            torToken = TorRouteExtension.attachTorSession(session) { onTorRegistered() }
            // A Tor tab that never registers shows an error instead of staying blank forever.
            mainHandler.postDelayed(torTimeout, TOR_REGISTER_TIMEOUT_MS)
        }
    }

    /** One login-channel message routed to this page by LoginExtension (background script). */
    internal fun handleLoginMessage(json: org.json.JSONObject) {
        when (json.optString("type")) {
            // Background audio: the page script reports its video (standard tabs only).
            "video" -> MediaPlayback.setPlaying(this, json.optBoolean("playing"))
            "submit" -> onLoginSubmit(json)
            "fillResult" -> onFillResult(json)
            "actionResult" -> {
                val callback = pendingActions.remove(json.optLong("id", -1))
                callback?.invoke(if (json.optBoolean("ok")) json.optString("value") else null)
            }
        }
    }

    /**
     * A submitted login from logins.js, forwarded by the background script
     * with the browser-stamped sender URL. The payload json carries the submitting
     * document's `origin` and the form's `actionOrigin`. Attribution is the
     * sender document: payload origin, action origin and the browser-stamped
     * sender origin must all agree. The page now shown is deliberately NOT
     * required to still be on that origin — a successful sign-in navigates
     * at once, often cross-origin (accounts.example.com -> example.com), and
     * requiring currentUrl to match dropped exactly those captures. The
     * validated submitting origin (not the mutable currentUrl) is forwarded
     * as the event url/origin for Dart, and the credential can only be
     * filled back on that origin.
     */
    private fun onLoginSubmit(message: org.json.JSONObject) {
        val payloadText = message.optString("json")
        val payload = try {
            org.json.JSONObject(payloadText)
        } catch (_: Throwable) {
            DebugLog.add("login", "submit dropped: unreadable payload", persist = false)
            return
        }
        // logins.js sends origin/actionOrigin inside the json string; tolerate top-level too.
        val payloadOrigin = payload.optString("origin").ifEmpty { message.optString("origin") }
        val actionOrigin = payload.optString("actionOrigin").ifEmpty { message.optString("actionOrigin") }
        val normalizedPayload = normalizeOrigin(payloadOrigin)
        if (normalizedPayload == null) {
            DebugLog.add("login", "submit dropped: origin mismatch", persist = false)
            return
        }
        if (actionOrigin.isNotEmpty() && normalizeOrigin(actionOrigin) != normalizedPayload) {
            DebugLog.add("login", "submit dropped: action origin mismatch", persist = false)
            return
        }
        // The background stamps the browser-supplied document URL; it must be
        // present and agree with the payload origin, so a capture cannot
        // claim another site. (Fail closed: the background always stamps it.)
        val senderOrigin = normalizeOrigin(message.optString("senderUrl"))
        if (senderOrigin == null || senderOrigin != normalizedPayload) {
            DebugLog.add("login", "submit dropped: sender origin mismatch", persist = false)
            return
        }
        val bound = loginBoundOrigin
        if (bound != null && normalizeOrigin(bound) != normalizedPayload) {
            DebugLog.add("login", "submit dropped: channel bound to another origin", persist = false)
            return
        }
        loginBoundOrigin = normalizedPayload
        onEvent(
            mapOf(
                "type" to "loginSubmit",
                "url" to normalizedPayload,
                "origin" to normalizedPayload,
                "actionOrigin" to actionOrigin.ifEmpty { normalizedPayload },
                "json" to payloadText,
            ),
        )
    }

    /**
     * The page's fill outcome from logins.js: {type:"fillResult", ok, origin}.
     * Recorded per tab, logged (outcome only, no origin), and forwarded as a loginFillResult
     * event so Dart can make its "Filled login" feedback truthful. A result naming an origin
     * other than the fill's (or the page now shown) is recorded as a failure, never a success.
     */
    private fun onFillResult(message: org.json.JSONObject) {
        val reportedOrigin = message.optString("origin")
        val expected = pendingFillOrigin ?: originOf(currentUrl)?.trimEnd('/')
        pendingFillOrigin = null
        val senderOrigin = normalizeOrigin(message.optString("senderUrl"))
        val originOk = expected != null && reportedOrigin.isNotEmpty() &&
            normalizeOrigin(reportedOrigin) == normalizeOrigin(expected) &&
            (senderOrigin == null || senderOrigin == normalizeOrigin(expected))
        val ok = message.optBoolean("ok") && originOk
        val origin = expected ?: reportedOrigin
        lastFill = mapOf(
            "ok" to ok,
            "origin" to origin,
            "reason" to if (ok) null else if (originOk) "no_field" else "origin_mismatch",
        )
        if (originOk && expected != null) loginBoundOrigin = expected
        DebugLog.add("login", "fill result ok=$ok", persist = false)
        onEvent(
            mapOf(
                "type" to "loginFillResult",
                "ok" to ok,
                "url" to origin,
                "origin" to origin,
                "reason" to lastFill?.get("reason"),
            ),
        )
    }

    /** True when this page's tab is the one shown. Prompts from any other tab are refused, not shown. */
    internal fun isShownTab(): Boolean = traceTab.isNotEmpty() && TabManager.isShown(traceTab)

    /** The kind label prompts carry, so the user can tell a private/Tor/container request from a standard one. */
    private fun tabKindLabel(): String = when {
        isTor -> "tor"
        isolated() -> "private"
        slot != null -> "container"
        else -> "standard"
    }

    /** Identifying context for a permission prompt event: which tab asked, and whether it is shown. */
    private fun promptContext(): Map<String, Any?> = mapOf(
        "tabId" to traceTab,
        "tabKind" to tabKindLabel(),
        "foreground" to isShownTab(),
    )

    /** Approvals the user just gave this origin in this tab context
     * (origin|tabKind|key -> expiry), so the Android runtime-permission step
     * that follows a media/content approval does not prompt a second time for
     * the same request. Never keyed by host alone: an approval for the https
     * standard tab must not carry to http, another port, or a private/Tor/
     * container tab. */
    private val recentApprovals = HashMap<String, Long>()

    private fun approvalKey(origin: String, key: String) = "$origin|${tabKindLabel()}|$key"

    private fun noteApproval(origin: String, keys: List<String>) {
        val expiry = System.currentTimeMillis() + 120_000L
        for (key in keys) recentApprovals[approvalKey(origin, key)] = expiry
    }

    private fun recentlyApproved(origin: String, keys: List<String>): Boolean {
        val now = System.currentTimeMillis()
        recentApprovals.entries.removeAll { it.value < now }
        return keys.all { (recentApprovals[approvalKey(origin, it)] ?: 0L) >= now }
    }

    /**
     * Applies the shared site rule ([SitePolicy]): allow or block at once, or ask the user first.
     * [keys] are the Site settings the request needs; all must be allowed. A request from a tab that
     * is not shown is denied without a prompt, so a background/private/Tor page cannot put a
     * permission dialog over the visible tab.
     */
    private fun decide(host: String, keys: List<String>, requestUrl: String, onDone: (Boolean) -> Unit) {
        if (host.isEmpty() || !isShownTab()) {
            onDone(false)
            return
        }
        // SitePolicy overrides are keyed by host only, so a stored 'allow' must
        // not silently inherit across scheme, port, profile, container or
        // private/Tor context for sensitive permissions. It auto-allows only
        // for a default-port https origin (or an .onion / localhost secure
        // context) in a standard, uncontained, default-profile tab; anywhere
        // else the user is asked again. 'block' still blocks everywhere, and
        // non-sensitive keys (autoplay) keep the stored value.
        val origin = originOf(requestUrl)?.trimEnd('/') ?: ""
        val requestUri = Uri.parse(requestUrl)
        val scheme = requestUri.scheme?.lowercase()
        val secureOrigin = scheme == "https" && (requestUri.port == -1 || requestUri.port == 443) ||
            host.endsWith(".onion") || host == "localhost"
        val standardContext = !isTor && !privateSession() && !isolated() &&
            slot == null && containerId == null && ownContextId == null
        val sensitive = keys.any { it in SENSITIVE_PERMISSION_KEYS }
        val storedAllowTrusted = !sensitive || (secureOrigin && standardContext)
        // A per-site 'spoof' location is answered by the page script, so the engine refuses it here.
        val values = keys.map { SitePolicy.value(host, it).let { v -> if (v == "spoof") "block" else v } }
        when {
            values.any { it == "block" } -> onDone(false)
            values.all { it == "allow" } && storedAllowTrusted -> onDone(true)
            origin.isNotEmpty() && recentlyApproved(origin, keys) -> onDone(true)
            else -> SitePolicy.prompt(
                host,
                keys,
                // For DRM, tell Dart whether this phone even has Widevine:
                // if not, the prompt becomes a plain explanation (no Allow
                // button that cannot work) instead of the site's own error.
                promptContext() + ("origin" to origin) +
                    if ("drm" in keys) mapOf("drmAvailable" to DrmSupport.isAvailable())
                    else emptyMap(),
            ) { allow ->
                if (allow && origin.isNotEmpty()) noteApproval(origin, keys)
                onDone(allow)
            }
        }
    }

    /**
     * Addresses the app loaded itself (keys from [addressKey]), most recent last. A page navigation to one of
     * them passes without a second policy check. Loop guard for the Dart hand-over.
     */
    /** App loads with their time: the exemption is single-use and expires, so a page cannot reuse it later. */
    private val appLoads = ArrayDeque<Pair<String, Long>>()

    /** Recent hand-overs to Dart, with their time. Caps a loop if Dart's load comes back through here. */
    private val handOvers = ArrayDeque<Pair<String, Long>>()

    private fun noteAppLoad(url: String) {
        appLoads.addLast(addressKey(url) to System.currentTimeMillis())
        while (appLoads.size > 8) appLoads.removeFirst()
    }

    /**
     * Address key for comparing a page navigation with an app load. Scheme and host are
     * case-insensitive; path, query and fragment keep their case, so a different address that
     * differs only in path/query case never matches. An empty path is the root path, and a
     * default port is dropped, matching how Gecko normalizes the address it reports back.
     */
    private fun addressKey(url: String): String {
        val uri = Uri.parse(url.trim())
        val scheme = uri.scheme?.lowercase() ?: return url.trim()
        val host = uri.host?.lowercase()?.trimEnd('.') ?: return url.trim()
        val defaultPort = (scheme == "http" && uri.port == 80) || (scheme == "https" && uri.port == 443)
        val port = if (uri.port == -1 || defaultPort) "" else ":${uri.port}"
        val path = uri.encodedPath?.takeIf { it.isNotEmpty() } ?: "/"
        val query = uri.encodedQuery?.let { "?$it" } ?: ""
        val fragment = uri.encodedFragment?.let { "#$it" } ?: ""
        return "$scheme://$host$port$path$query$fragment"
    }

    /**
     * The load decision. Synchronous: nothing here waits for Dart. Called by onLoadRequest,
     * which catches any exception.
     */
    private fun decideLoad(request: GeckoSession.NavigationDelegate.LoadRequest, target: String): GeckoResult<AllowOrDeny> {
        // Add to Oxide: the store's add-on file is installed by Oxide, not saved as a download.
        // Never trigger clearnet AMO installs from a Tor tab.
        if (AddonManager.isStoreInstallLink(target)) {
            if (isTor) {
                onEvent(mapOf("type" to "blocked_scheme", "scheme" to "addon", "tabId" to traceTab, "tabKind" to tabKindLabel()))
            } else {
                onEvent(mapOf("type" to "addonInstall", "url" to target))
            }
            return GeckoResult.fromValue(AllowOrDeny.DENY)
        }
        val scheme = Uri.parse(target).scheme?.lowercase() ?: ""
        if (scheme == "http" || scheme == "https") {
            // Phishing.Database warning: deny the navigation and let Dart show
            // an interstitial with Proceed. An app load (the user tapped
            // Proceed, Dart loads it) bypasses once via appLoads.
            val phishing = ShieldExtension.engine?.phishingMatch(target)
            if (phishing != null) {
                val key = addressKey(target)
                val now = System.currentTimeMillis()
                appLoads.removeAll { now - it.second > APP_LOAD_TTL_MS }
                val idx = appLoads.indexOfFirst { it.first == key }
                if (idx >= 0) {
                    appLoads.removeAt(idx)
                } else {
                    onEvent(mapOf("type" to "phishing_warning", "url" to target, "tabId" to traceTab))
                    return GeckoResult.fromValue(AllowOrDeny.DENY)
                }
            }
            // A link or redirect that belongs to another container opens there, not in this tab.
            val route = containerRouteFor(target)
            if (route != null) {
                onEvent(mapOf("type" to "containerRoute", "url" to target, "slot" to route))
                return GeckoResult.fromValue(AllowOrDeny.DENY)
            }
            return GeckoResult.fromValue(if (handOverToPolicy(request, target)) AllowOrDeny.DENY else AllowOrDeny.ALLOW)
        }
        // extension pages (the options page and other add-on pages) load inside GeckoView,
        // unchanged. A Tor tab never shows them. The log line carries the extension name and the decision only.
        if (scheme == "moz-extension") {
            // Extension pages never load in a Tor or private tab (add-ons are off in private browsing).
            val allowed = !isTor && !privateSession() && !isolated()
            DebugLog.add(
                "ext",
                "page ${if (allowed) "allow" else "deny_tor"} name=${AddonManager.nameForExtensionUrl(target)}",
                persist = !isolated() && !isTor,
            )
            return GeckoResult.fromValue(if (allowed) AllowOrDeny.ALLOW else AllowOrDeny.DENY)
        }
        if (scheme == "blob") {
            // A blob URL is minted by the page itself, same origin. It stays allowed.
            return GeckoResult.fromValue(AllowOrDeny.ALLOW)
        }
        if (scheme == "about") {
            // Only the blank page. Other about: pages are not web content a page may navigate to.
            val allowed = target == "about:blank" || target.startsWith("about:blank#") ||
                target.startsWith("about:blank?")
            return GeckoResult.fromValue(if (allowed) AllowOrDeny.ALLOW else AllowOrDeny.DENY)
        }
        if (scheme == "data") {
            // A top-level data:text/html page is a classic phishing surface. Other data types
            // (an image or text the user opened) still load. The media type is
            // canonicalised first (trimmed, whitespace/control characters and
            // percent-escapes removed), so "data: text/html" or an SVG document
            // cannot slip past; an empty type is denied too, as Gecko may sniff
            // the body as HTML.
            val rawType = target.substringAfter("data:", "")
                .substringBefore(';').substringBefore(',')
            val mediaType = rawType.lowercase()
                .replace("%2f", "/").replace("%3b", ";").replace("%2c", ",")
                .substringBefore(';').substringBefore(',')
                .filter { it > ' ' && it != '\u007f' }
            val htmlLike = mediaType.isEmpty() || mediaType in setOf(
                "text/html", "application/xhtml+xml", "image/svg+xml",
            )
            return GeckoResult.fromValue(if (htmlLike) AllowOrDeny.DENY else AllowOrDeny.ALLOW)
        }
        if (isTor || privateSession() || TorRouteExtension.isTorActive() || OxideNativeFlags.blockDeepLinks) {
            onEvent(mapOf("type" to "blocked_scheme", "scheme" to scheme, "tabId" to traceTab, "tabKind" to tabKindLabel()))
            return GeckoResult.fromValue(AllowOrDeny.DENY)
        }
        return when (val result = openAppLink(hostContext, target, scheme)) {
            is AppLinkResult.Opened -> GeckoResult.fromValue(AllowOrDeny.DENY)
            is AppLinkResult.Fallback -> {
                onEvent(mapOf("type" to "navigation", "url" to result.url))
                GeckoResult.fromValue(AllowOrDeny.DENY)
            }
            is AppLinkResult.Refused -> {
                onEvent(mapOf("type" to "blocked_scheme", "scheme" to scheme, "tabId" to traceTab, "tabKind" to tabKindLabel()))
                GeckoResult.fromValue(AllowOrDeny.DENY)
            }
        }
    }

    /**
     * Link taps and other page navigations. Returns true when the navigation is denied here and
     * handed to Dart, which runs the RequestPolicy and loads the result through [load]. Never for:
     * navigations with no triggering page (history, reload, app loads), app loads, or addresses the policy
     * does not change. Redirects are not handed over (they go to [refuseHttpRedirect]), so no loop can start
     * here. Subframes use a different callback and are not checked.
     */
    private fun handOverToPolicy(request: GeckoSession.NavigationDelegate.LoadRequest, target: String): Boolean {
        if (request.isRedirect) return refuseHttpRedirect(target)
        if (request.triggerUri.isNullOrEmpty()) return false
        val key = addressKey(target)
        val now = System.currentTimeMillis()
        appLoads.removeAll { now - it.second > APP_LOAD_TTL_MS }
        val appLoadIndex = appLoads.indexOfFirst { it.first == key }
        if (appLoadIndex >= 0) {
            appLoads.removeAt(appLoadIndex)
            return false
        }
        if (!NavigationPolicy.needsPolicy(target, isTor, OxideNativeFlags.httpsMode, OxideNativeFlags.stripTracking)) return false
        handOvers.removeAll { now - it.second > 3000L }
        if (handOvers.count { it.first == key } >= 2) {
            // Loop guard exhausted: deny the unprocessed navigation instead of letting it through
            // without the HTTPS/tracking policy. A page retrying cannot force a bypass.
            onEvent(mapOf("type" to "error", "url" to target, "category" to "policy_loop"))
            return true
        }
        handOvers.addLast(key to now)
        while (handOvers.size > 16) handOvers.removeFirst()
        onEvent(mapOf("type" to "navigation", "url" to target))
        return true
    }

    /**
     * Balanced and Strict (owner decision 3): a server redirect to plain http is refused and nothing loads.
     * Only HTTPS mode "off" lets it through. Tor tabs and local/intranet/.onion hosts are exempt, as in Dart's policy.
     */
    private fun refuseHttpRedirect(target: String): Boolean {
        if (OxideNativeFlags.httpsMode == "off" || isTor) return false
        val uri = Uri.parse(target)
        if (uri.scheme?.lowercase() != "http") return false
        // Local/intranet/onion http is exempt, exactly as in Dart's RequestPolicy.
        if (NavigationPolicy.isLocalHttpHost(uri.host ?: "")) return false
        onEvent(mapOf("type" to "https_only", "url" to target))
        return true
    }

    /** Container slot a web address must open in, or null to stay here. Private and Tor pages never route. */
    private fun containerRouteFor(target: String): Int? {
        if (!routable || isTor) return null
        val host = Uri.parse(target).host ?: return null
        val slot = ContainerRoutes.slotFor(host) ?: return null
        return if (slot == mySlot) null else slot
    }

    /**
     * True once the session is open, set to the view, and active at high priority and focused
     * (GeckoSurface.show). Until then a load is queued in pendingUrl, so no address loads before the session
     * is attached on a cold start. Later loads on an attached session go straight through.
     */
    private var sessionAttached = false

    /** Called by GeckoSurface.show after setSession, setPriorityHint, setActive and setFocused. Loads any queued address. */
    internal fun markAttached() {
        sessionAttached = true
        flushPendingLoad()
    }

    /** Set by resetForHome. The next address replaces the empty history entry instead of adding one. */
    private var replaceNextHistory = false

    /** Bumped by resetForHome. A load still waiting for the page-script gate is dropped if Home came first. */
    private var homeGeneration = 0

    // Latest navigation wins: a reload/load still waiting in the page-script
    // gate is dropped when a newer load supersedes it, so a delayed desktop
    // reload can never bounce the tab back to the previous page.
    private var navGeneration = 0

    private fun loadAddress(url: String) {
        if (replaceNextHistory) {
            replaceNextHistory = false
            session.load(GeckoSession.Loader().uri(url).flags(GeckoSession.LOAD_FLAGS_REPLACE_HISTORY))
        } else {
            session.loadUri(url)
        }
    }

    /** Loads the queued address once Tor is registered (if Tor) and the session is attached. */
    private fun flushPendingLoad() {
        // A disposed or closed page never loads a queued address.
        if (disposed || !torRegistered || !sessionAttached) return
        if (isTor && !TorRouteExtension.isReady()) {
            // A Tor tab does not load until Tor is at 100% and its route is set. It waits here.
            // Keyed by this page, so repeated flushes keep one waiter.
            TorRouteExtension.whenReady(this) { flushPendingLoad() }
            return
        }
        val url = pendingUrl
        if (url == null) {
            // A Tor load that errored during route loss reloads now that Tor is ready.
            if (torErroredUrl != null) {
                reloadTorAfterRouteReady()
                return
            }
            // A queued reload/back/forward runs now that Tor is ready.
            val action = pendingTorAction ?: return
            pendingTorAction = null
            PageScripts.gate {
                if (disposed) return@gate
                when (action) {
                    "reload" -> session.reload()
                    "back" -> session.goBack()
                    "forward" -> session.goForward()
                }
            }
            return
        }
        pendingUrl = null
        pendingTorAction = null
        // This load supersedes any error retry for the same tab.
        torErroredUrl = null
        DebugLog.navStage(traceTab, "2c_attached_send", persist = !isolated())
        val generation = homeGeneration
        val nav = navGeneration
        // Wait for the page-script extensions (race fix): a first page must get the page rules.
        PageScripts.gate { if (!disposed && generation == homeGeneration && nav == navGeneration) loadAddress(url) }
    }

    fun load(url: String, fromAutoRetry: Boolean = false) {
        navGeneration++
        torErroredUrl = null
        torAutoRetryPending = false
        if (!fromAutoRetry) {
            torAutoRetryUrl = null
            torAutoRetryAttempts = 0
        }
        noteAppLoad(url)
        if (isTor && torRegistered && sessionAttached && !TorRouteExtension.isReady()) {
            // An attached Tor tab waits for Tor instead of failing the navigation (fail closed,
            // and the requested address is kept until Tor is ready).
            pendingUrl = url
            TorRouteExtension.whenReady(this) { flushPendingLoad() }
            return
        }
        if (!torRegistered || !sessionAttached) {
            pendingUrl = url
            if (isTor && !torRegistered) {
                // A navigation long after tab creation: registration retries
                // may have expired, so restart the registration cycle now.
                torRegisterAttempts = 0
                mainHandler.removeCallbacks(torTimeout)
                mainHandler.postDelayed(torTimeout, 2000L)
            }
            // (black-screen diagnosis): a load that waits for the session leaves a stage line. Stage only.
            DebugLog.navStage(traceTab, "2b_waiting_attach", persist = !isolated(), detail = "attached=$sessionAttached")
            return
        }
        val generation = homeGeneration
        val nav = navGeneration
        // Wait for the page-script extensions (race fix): a first page must get the page rules.
        PageScripts.gate { if (generation == homeGeneration && nav == navGeneration) loadAddress(url) }
    }

    private fun onTorRegistered() {
        mainHandler.removeCallbacks(torTimeout)
        torRegistered = true
        flushPendingLoad()
    }

    fun reload() {
        if (!torReadyOrQueue("reload")) return
        val nav = navGeneration
        PageScripts.gate { if (nav == navGeneration) session.reload() }
    }

    /** True when the action may run now; a Tor tab that is not ready queues it instead. */
    private fun torReadyOrQueue(action: String): Boolean {
        if (!isTor || TorRouteExtension.isReady()) return true
        pendingTorAction = action
        if (torRegistered && sessionAttached) {
            TorRouteExtension.whenReady(this) { flushPendingLoad() }
        }
        return false
    }

    /**
     * Holds a Tor popup's first load in the readiness queue. Gecko loads the popup
     * address in the returned session itself; when Tor is not registered/ready that load is
     * stopped and the address queued instead, so it runs only through [flushPendingLoad]
     * (registered, attached and route-ready) and never direct. about:blank is left alone:
     * OAuth popups navigate it afterwards, and that navigation is policy-checked as usual.
     */
    internal fun holdTorPopupLoad(uri: String) {
        if (!isTor || uri == "about:blank") return
        if (torRegistered && TorRouteExtension.isReady()) return
        // The popup session may not be opened by Gecko yet; stop() on an
        // unopened session must never crash the app.
        runCatching { session.stop() }
        pendingUrl = uri
        TorRouteExtension.whenReady(this) { flushPendingLoad() }
    }

    /**
     * Residual: reloads, once, a Tor load that errored while the route was not ready.
     * The flag is cleared before reloading; a failure while Tor is ready does not re-arm it,
     * so there is no reload loop. A later route loss arms it again for that episode only.
     */
    private fun reloadTorAfterRouteReady() {
        if (disposed || !isTor) return
        val url = torErroredUrl ?: return
        if (!TorRouteExtension.isReady()) {
            TorRouteExtension.whenReady(torReloadWaiterKey) { reloadTorAfterRouteReady() }
            return
        }
        torErroredUrl = null
        // A queued Dart load or action is newer than the failed load and wins.
        if (pendingUrl != null || pendingTorAction != null) return
        if (!torRegistered || !sessionAttached) {
            // Not shown/registered yet: queue the address; flush runs it when both hold.
            pendingUrl = url
            return
        }
        DebugLog.add("tor-err", "[tor-err] reloading after route ready", persist = false)
        load(url, fromAutoRetry = true)
    }

    /**
     * Home for this page. Stops the load, drops the session history and tells Dart there is nothing to
     * go back or forward to. The next address replaces the empty entry, so Back cannot return to the page before Home.
     * Only this page is touched; no delay and no reload.
     */
    fun resetForHome() {
        // Going Home inside the app leaves the video page, so it is
        // background audio like leaving the tab: a standard tab playing
        // with Background Play on keeps playing parked under Home and the
        // media service/notification starts now. Otherwise (setting off,
        // private/Tor, nothing playing) tracking ends and any tracked
        // playback pauses, so audio never leaks on under Home with no
        // controls. The document itself stays alive either way; only the
        // load/history reset below is unconditional.
        if (MediaPlayback.noteHome(this)) {
            PlaybackService.start(hostContext)
        } else {
            MediaPlayback.pageStarted(this)
            mediaPlayback(false)
        }
        homeGeneration++
        pendingUrl = null
        pendingTorAction = null
        torErroredUrl = null
        torAutoRetryUrl = null
        torAutoRetryAttempts = 0
        torAutoRetryPending = false
        if (isTor) TorRouteExtension.cancelWhenReady(torReloadWaiterKey)
        session.stop()
        session.purgeHistory()
        replaceNextHistory = true
        historyUrls = emptyList()
        historyIndex = -1
        onEvent(mapOf("type" to "nav_state", "canBack" to false, "canForward" to false))
    }

    fun stop() {
        session.stop()
    }

    fun goBack() {
        if (torReadyOrQueue("back")) session.goBack()
    }

    fun goForward() {
        if (torReadyOrQueue("forward")) session.goForward()
    }

    /** Page snapshots by address for the edge-swipe preview. In memory only; the last 12 pages. */
    private val snapshotStore = object : java.util.LinkedHashMap<String, ByteArray>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?): Boolean = size > 12
    }
    /** Session history from GeckoView: addresses and the current position. */
    private var historyUrls: List<String> = emptyList()
    private var historyIndex: Int = -1

    /** Keeps a picture of a page that finished loading, for the edge-swipe preview. Snapshot only; never delays a load. */
    private fun keepFinishedPage(loaded: Boolean) {
        val finishedUrl = currentUrl
        if (!loaded || finishedUrl.isEmpty() || finishedUrl == "about:blank") return
        snapshot { bytes -> if (bytes != null) snapshotStore[finishedUrl] = bytes }
    }

    /** The snapshot of [url] if this tab has shown it recently, else null. */
    fun snapshotFor(url: String): ByteArray? = snapshotStore[url]

    /** Addresses one step back and one step forward in this tab's history. */
    fun historyTargets(): Pair<String?, String?> =
        Pair(historyUrls.getOrNull(historyIndex - 1), historyUrls.getOrNull(historyIndex + 1))


    /**
     * Find in page (1.x): counts the matches and reports them as (count, index).
     * [backwards] searches for the previous match through the GeckoView Finder
     * flag; an empty query clears the highlight.
     */
    fun find(query: String, backwards: Boolean = false, onResult: (count: Int, index: Int) -> Unit) {
        if (query.isEmpty()) {
            session.finder.clear()
            onResult(0, 0)
            return
        }
        // Exactly once, with a timeout: a session that dies mid-find must not hang the Dart future.
        val done = java.util.concurrent.atomic.AtomicBoolean(false)
        fun finish(count: Int, index: Int) {
            if (done.compareAndSet(false, true)) main.post { onResult(count, index) }
        }
        main.postDelayed({ finish(0, 0) }, OP_TIMEOUT_MS)
        try {
            // GeckoSession.FINDER_FIND_BACKWARDS (GeckoView 162 Finder flags).
            val flags = if (backwards) GeckoSession.FINDER_FIND_BACKWARDS else 0
            session.finder.find(query, flags).accept(
                { r -> finish(r?.total ?: 0, r?.current ?: 0) },
                { _ -> finish(0, 0) },
            )
        } catch (_: Throwable) {
            finish(0, 0)
        }
    }

    fun clearFind() {
        session.finder.clear()
    }

    /** Desktop site (.13): desktop user agent. False returns to the phone site. */
    /** Per-site JavaScript. Applies to the next document loaded in this tab. */
    fun setJavaScript(on: Boolean) {
        session.settings.setAllowJavascript(on)
    }

    /** Identity Shield identity for this tab; null restores the real one. */
    fun applyIdentityUserAgent(ua: String?) {
        if (isTor) return
        try { session.settings.setUserAgentOverride(ua) } catch (_: Throwable) { }
    }

    fun setDesktop(on: Boolean, reload: Boolean = true) {
        session.settings.setUserAgentMode(
            if (on) GeckoSessionSettings.USER_AGENT_MODE_DESKTOP else GeckoSessionSettings.USER_AGENT_MODE_MOBILE,
        )
        // Desktop mode uses the desktop identity; leaving it restores
        // the Identity Shield identity when one is chosen.
        applyIdentityUserAgent(if (on) null else OxideNativeFlags.identityUserAgent)
        // Desktop viewport: the page lays out at desktop width (.13). The 1280 px width is checked on device.
        session.settings.setViewportMode(
            if (on) GeckoSessionSettings.VIEWPORT_MODE_DESKTOP else GeckoSessionSettings.VIEWPORT_MODE_MOBILE,
        )
        if (reload) reload()
    }

    private val pendingActions = HashMap<Long, (String?) -> Unit>()

    /**
     * Runs one fixed page action in the page (readText, scrollTop,
     * scrollBottom, and 's pageMetrics, scrollToY, pageArchive,
     * fingerprintProbe). [arg] is the only argument ever sent, a scroll
     * offset for scrollToY. Standard tabs only (the logins port).
     * Calls back on the main thread.
     */
    fun runPageAction(action: String, arg: Int? = null, onResult: (String?) -> Unit) {
        if (!loginRegistered || !LoginExtension.isConnected()) {
            onResult(null)
            return
        }
        val id = LoginExtension.nextRequestId()
        pendingActions[id] = onResult
        LoginExtension.awaitReply(id, this)
        main.postDelayed({
            LoginExtension.cancelReply(id)
            pendingActions.remove(id)?.invoke(null)
        }, 10_000L)
        val message = org.json.JSONObject().put("type", "action").put("id", id).put("name", action)
            .put("origin", originOf(currentUrl)?.trimEnd('/') ?: "")
        if (arg != null) message.put("arg", arg)
        val sent = LoginExtension.send(message)
        if (!sent) {
            LoginExtension.cancelReply(id)
            pendingActions.remove(id)?.invoke(null)
        }
    }

    /** Pull-to-refresh on or off (Settings). The URL gate still applies. */
    fun setPullToRefresh(enabled: Boolean) {
        pullToRefreshEnabled = enabled
        refreshPullToRefresh()
    }

    /** Closes the page: it leaves the shared view first, then its session is closed. */
    fun dispose() {
        disposed = true
        // A queued address and its Tor route waiter are dropped with the page.
        pendingUrl = null
        pendingTorAction = null
        MediaPlayback.pageClosed(this)
        LoginExtension.unregister(this)
        // Outstanding page actions are answered at once, so their Dart futures never hang.
        val actions = pendingActions.values.toList()
        pendingActions.clear()
        for (action in actions) action(null)
        torErroredUrl = null
        if (isTor) {
            TorRouteExtension.cancelWhenReady(this)
            TorRouteExtension.cancelWhenReady(torReloadWaiterKey)
        }
        mainHandler.removeCallbacks(torTimeout)
        torToken?.let { TorRouteExtension.releaseTorSession(it) }
        surface?.hide(this)
        session.close()
    }
}

/**
 * One GeckoView surface (; a second one for split view). It shows whichever tab page its
 * pane holds. A tab switch swaps the session in this view, so no page is loaded again and each tab
 * keeps its scroll position and history. The primary surface holds the active tab; the secondary
 * surface holds the split-view second tab. Each tab owns its session either way.
 */
class GeckoSurface(context: Context) : PlatformView {
    // Restored TextureView backend, set before the view is attached or any
    // session is set. The SurfaceView backend lost its surface after tab and Home transitions, which left a black screen.
    val view: GeckoView = GeckoView(context).apply { setViewBackend(GeckoView.BACKEND_TEXTURE_VIEW) }

    /** Pull-to-refresh wrapper. Pulls only when the shown page is at the top. */
    val refresher: androidx.swiperefreshlayout.widget.SwipeRefreshLayout =
        androidx.swiperefreshlayout.widget.SwipeRefreshLayout(context).apply {
            addView(
                view,
                android.view.ViewGroup.LayoutParams(
                    android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                    android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                ),
            )
            // Pull only from the very top of a web page: a scrolled page
            // (lastScrollY > 0), a non-web page (moz-extension:/about,
            // where pullToRefreshActive is false), or no page at all all
            // report "child can scroll up", so SwipeRefreshLayout never
            // intercepts the scroll-back-up gesture.
            setOnChildScrollUpCallback { _, _ ->
                val page = current
                page == null || !page.pullToRefreshActive() || page.lastScrollY > 0
            }
            // Deliberate pull only: the default 64dp trigger fires on
            // an accidental overscroll when a fast scroll-up reaches
            // the top and the finger keeps moving. 150dp is a clear,
            // intentional pull (Chrome-like) while still one-handed.
            val density = context.resources.displayMetrics.density
            setDistanceToTriggerSync((150 * density).toInt())
            setProgressViewOffset(false, 0, (72 * density).toInt())
            setOnRefreshListener {
                val page = current
                if (page != null && page.pullToRefreshActive() && page.lastScrollY <= 0) {
                    page.reload()
                } else {
                    isRefreshing = false
                }
            }
        }

    /** Last layout size logged, so only real changes are written. */
    private var lastLayoutSize = ""

    /** Focus role of this pane (primary true, split secondary false). */
    private var focused = true

    /** Generation of the staged resume recovery; a newer resume/show/dispose supersedes older retries. */
    private var resumeGeneration = 0
    private val resumeHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var lastResumeAtMs = 0L

    init {
        DebugLog.add("surface", "[surface] created")
        view.addOnLayoutChangeListener { _, left, top, right, bottom, _, _, _, _ ->
            val size = "${right - left} x ${bottom - top}"
            if (size != lastLayoutSize) {
                lastLayoutSize = size
                DebugLog.add("surface", "[surface] layout $size", persist = true)
            }
        }
        // Resume black screen: backgrounding destroys the TextureView's
        // SurfaceTexture. When the view re-attaches with a session still
        // bound, Gecko's compositor has no surface to paint into and
        // invalidate() cannot recreate one, so the page stayed black.
        // Ask GeckoView for a fresh surface and re-activate the session;
        // the page itself is not reloaded, tabs/scroll/history stay.
        view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) {
                if (current != null) resume(focused)
            }
            override fun onViewDetachedFromWindow(v: View) {}
        })
    }

    /**
     * The app came back to the front (or this view re-attached) with the
     * same page still bound. Re-activating the session and requesting a
     * new compositor surface makes Gecko repaint the existing page;
     * without this the destroyed background surface left a black screen
     * even though every tab and session was still alive. No reload.
     */
    fun resume(focused: Boolean, force: Boolean = false) {
        if (isDisposed) return
        this.focused = focused
        val page = current ?: return
        // Returning from Recents/another app: onResume (and even the next
        // posted frame) can fire before Android has recreated the
        // TextureView surface / restored window focus, so a single early
        // requestNewSurface() is dropped and the page stays black for
        // seconds (reproduced in emulator: whole screen black ~5s after
        // Settings -> return). Stage the recovery across the window in
        // which the surface actually comes back; each stage re-activates
        // the session and asks for a fresh compositor surface. No reload:
        // page, scroll and history survive. A newer resume, a page swap
        // or dispose supersedes the pending stages via the generation.
        // onResume + window-focus + Dart re-activate all land within
        // milliseconds; restarting recovery for each would keep tearing
        // down the surface that is trying to paint. One staged run per
        // return is enough.
        val now = android.os.SystemClock.uptimeMillis()
        if (!force && now - lastResumeAtMs < 900L) return
        lastResumeAtMs = now
        val generation = ++resumeGeneration
        // Tighter stages than the first fix (0/400/1200): the surface
        // usually returns within ~150ms of focus, and every extra
        // 100ms is skeleton/snapshot time for the user. The last stage
        // still spans a slow OEM surface return.
        for (delayMs in longArrayOf(0L, 120L, 350L, 800L)) {
            resumeHandler.postDelayed({
                if (isDisposed || generation != resumeGeneration || current !== page) return@postDelayed
                page.session.setPriorityHint(GeckoSession.PRIORITY_HIGH)
                page.session.setActive(true)
                page.session.setFocused(this.focused)
                // Probe first: blindly requesting a new
                // compositor surface on every return from the phone Home
                // screen tore down a surface that was already painting,
                // and the page visibly refreshed. Stage 0 only
                // re-activates and probes; a fresh surface is requested
                // from the next stage only when no frame came back.
                // Private/Tor cannot be probed (never captured), so they
                // keep the immediate request.
                if (view.isAttachedToWindow && view.isShown &&
                    (page.isolated() || delayMs > 0L)
                ) view.requestNewSurface()
                repaint("resume")
                probePainted(page, generation, delayMs)
            }, delayMs)
        }
        DebugLog.add("surface", "[surface] resume tab=${page.traceTab}", persist = !page.isolated())
    }

    /**
     * First-paint probe after a resume stage: capturePixels only
     * succeeds with a compositor frame, and a destroyed surface
     * yields null or an all-black bitmap. A non-blank frame means
     * the page is really back, so tell Dart to fade the cover at
     * once and cancel the remaining recovery stages. Standard tabs
     * only: private/Tor sessions are never captured (grid-crash
     * rule); they rely on fcp / Dart's short fallback. A genuinely
     * black page also falls back. The bitmap is sampled in memory,
     * never stored or logged, and recycled here.
     */
    private fun probePainted(page: GeckoPageView, generation: Int, stageMs: Long) {
        if (page.isolated()) return
        resumeHandler.postDelayed({
            if (isDisposed || generation != resumeGeneration || current !== page) return@postDelayed
            if (!view.isAttachedToWindow || !view.isShown) return@postDelayed
            val pending = try {
                view.capturePixels()
            } catch (t: Throwable) {
                return@postDelayed
            }
            pending.accept({ bmp ->
                if (bmp != null) {
                    val painted = try {
                        var lit = 0
                        val stepX = maxOf(1, bmp.width / 16)
                        val stepY = maxOf(1, bmp.height / 16)
                        var y = stepY / 2
                        while (y < bmp.height && lit < 4) {
                            var x = stepX / 2
                            while (x < bmp.width && lit < 4) {
                                val px = bmp.getPixel(x, y)
                                val lum = (android.graphics.Color.red(px) * 3 +
                                    android.graphics.Color.green(px) * 6 +
                                    android.graphics.Color.blue(px)) / 10
                                if (lum > 24) lit++
                                x += stepX
                            }
                            y += stepY
                        }
                        lit >= 4
                    } catch (t: Throwable) {
                        false
                    } finally {
                        bmp.recycle()
                    }
                    if (painted && !isDisposed && generation == resumeGeneration && current === page) {
                        // Real frame back: stop tearing the surface down.
                        resumeGeneration++
                        DebugLog.add("surface", "[surface] painted stage=${stageMs}ms", persist = true)
                        page.notePainted()
                    }
                }
            }, { /* capture failed: next stage / Dart fallback covers it */ })
        }, 60L)
    }

    /** Repaints the view and its refresh wrapper. The call is logged, throttled. */
    fun repaint(reason: String) {
        view.invalidate()
        refresher.invalidate()
        DebugLog.invalidateEvent(reason, persist = !(current?.isolated() ?: false))
    }

    /**
     * (black-screen diagnosis): what the view looks like at a paint. Size, visibility and attachment only;
     * no address, title or page text.
     */
    fun paintState(reason: String) {
        val v = view
        DebugLog.add(
            "surface",
            "[surface] paint state reason=$reason shown=${v.isShown} attached=${v.isAttachedToWindow} " +
                "size=${v.width}x${v.height} alpha=${v.alpha} visible=${v.visibility == android.view.View.VISIBLE}",
            persist = !(current?.isolated() ?: false),
        )
    }

    /** The page now shown, or null before any tab is activated. */
    var current: GeckoPageView? = null
        private set

    /** True after the platform view is disposed. A disposed surface shows nothing. */
    var isDisposed = false
        private set

    /**
     * Shows [page], or nothing when null. The old page's session is deactivated and released from the view,
     * then the new session is attached and activated. No page is loaded again.
     *
     * Split view: [focused] is true only for the primary pane, so showing the secondary never steals
     * session focus from the active tab. A page still attached to the other pane's surface is detached
     * from it first (a session lives in one GeckoView at a time), which makes a pane swap safe in
     * either order: whichever pane moves first, the session ends up in exactly one view.
     */
    fun show(page: GeckoPageView?, focused: Boolean = true, transferred: Boolean = false) {
        if (isDisposed) return
        if (current !== page) resumeGeneration++
        this.focused = focused
        val old = current
        if (old === page) {
            // Same page, maybe a new focus role (pane swap): apply it
            // without re-attaching. Keep it active too: a resume rebind
            // lands here, and an inactive session never repaints.
            page?.session?.setActive(true)
            page?.session?.setFocused(focused)
            page?.refreshPullToRefresh()
            return
        }
        val other = page?.surface
        if (other != null && other !== this) other.show(null)
        if (old != null) {
            // The tab that leaves the screen drops to default priority, unfocused and inactive.
            // Exception: a standard tab playing media with Background Play
            // on stays ACTIVE when another tab (private included) or Home
            // takes the foreground — deactivating it paused the audio even
            // though leaving the app kept it playing. The media service
            // starts here too, so notification controls/audio focus are
            // held while browsing the other tab. Private/Tor never qualify.
            val keepPlaying = MediaPlayback.noteTabBackgrounded(old)
            old.session.setFocused(false)
            if (!keepPlaying) {
                old.session.setActive(false)
            } else {
                PlaybackService.start(view.context)
            }
            old.session.setPriorityHint(GeckoSession.PRIORITY_DEFAULT)
            DebugLog.add("surface", "[surface] releaseSession tab=${old.traceTab}", persist = !old.isolated())
            view.releaseSession()
            old.surface = null
        }
        current = page
        if (page != null) {
            // Back on the playing tab: it plays in the foreground again,
            // so the background-audio service/notification can stop —
            // unless a full-screen layer (Home over the parked page, tab
            // grid, Settings) still covers it, in which case it is still
            // background audio and the controls stay.
            MediaPlayback.noteTabForegrounded(page)
            if (MediaPlayback.controlled === page && MediaPlayback.isForegroundVisible(page)) {
                PlaybackService.stop(view.context)
            }
            view.setSession(page.session)
            DebugLog.add("surface", "[surface] setSession tab=${page.traceTab}", persist = !page.isolated())
            // keep the view covered (transparent) until the first paint, so the
            // session is attached on the view from the start. A transferred
            // page (platform view recreated around the same live session)
            // is already painted: covering it blanked the page and the
            // repaint looked like a refresh on return.
            if (!transferred) view.coverUntilFirstPaint(android.graphics.Color.TRANSPARENT)
            // A visible tab is high-priority and active, so Gecko keeps it longest.
            // Only the primary pane's session is focused (split view).
            page.session.setPriorityHint(GeckoSession.PRIORITY_HIGH)
            page.session.setActive(true)
            page.session.setFocused(focused)
            page.surface = this
            refresher.isEnabled = page.pullToRefreshActive()
            refresher.isRefreshing = false
            // The session is now attached and active: a queued cold-start address may load.
            DebugLog.navStage(page.traceTab, "3_session_attached", persist = !page.isolated())
            page.markAttached()
        } else {
            refresher.isEnabled = false
            refresher.isRefreshing = false
        }
    }

    /** Takes [page] off this view if it is the one shown. */
    fun hide(page: GeckoPageView) {
        if (current === page) show(null)
    }

    override fun getView(): View = refresher

    /**
     * Platform-view disposal is not tab backgrounding:
     * Flutter/OEM surface teardown while the app is on the phone Home
     * screen disposed this view, and show(null) deactivated the shown
     * session, so Gecko could unload the page and returning looked
     * like a refresh. Detach only: the session stays active in
     * TabManager and rebinds to the next surface untouched. Explicit
     * tab-leaving paths (show(null), clearSecondary, close) still
     * deactivate as before.
     */
    override fun dispose() {
        resumeGeneration++
        detachCurrent()
        isDisposed = true
    }

    /** Activity/bridge teardown: deactivate as before, nothing may keep playing invisibly. */
    fun disposeForActivityDestroy() {
        resumeGeneration++
        show(null)
        isDisposed = true
    }

    private fun detachCurrent() {
        val page = current ?: return
        current = null
        page.session.setFocused(false)
        view.releaseSession()
        if (page.surface === this) page.surface = null
        refresher.isEnabled = false
        refresher.isRefreshing = false
        DebugLog.add("surface", "[surface] detach keep-active tab=${page.traceTab}", persist = !page.isolated())
    }
}

/**
 * Groups GeckoView's error codes into the plain categories the Dart error text uses.
 * Dart turns the category into the same wording the old WebView path shows.
 */
/**
 * A short name for a GeckoView load error code, for the [tor-err] log line and the Tor error caption.
 * Only names the code. It never carries an address.
 */
/**
 * True only for web addresses pull-to-refresh may act on. Everything else
 * (moz-extension, about, chrome, resource, data, file, blob, an
 * empty/unknown address) is excluded, however the Settings toggle is set.
 */
fun isPullToRefreshUrl(url: String): Boolean {
    val scheme = Uri.parse(url.trim()).scheme?.lowercase() ?: return false
    return scheme == "http" || scheme == "https"
}

fun torErrorCodeName(code: Int): String = when (code) {
    WebRequestError.ERROR_PROXY_CONNECTION_REFUSED -> "PROXY_CONNECTION_REFUSED"
    WebRequestError.ERROR_UNKNOWN_PROXY_HOST -> "UNKNOWN_PROXY_HOST"
    WebRequestError.ERROR_NET_TIMEOUT -> "NET_TIMEOUT"
    WebRequestError.ERROR_CONNECTION_REFUSED -> "CONNECTION_REFUSED"
    WebRequestError.ERROR_NET_RESET -> "NET_RESET"
    WebRequestError.ERROR_NET_INTERRUPT -> "NET_INTERRUPT"
    WebRequestError.ERROR_UNKNOWN_HOST -> "UNKNOWN_HOST"
    WebRequestError.ERROR_OFFLINE -> "OFFLINE"
    WebRequestError.ERROR_SECURITY_SSL -> "SECURITY_SSL"
    WebRequestError.ERROR_SECURITY_BAD_CERT -> "SECURITY_BAD_CERT"
    else -> "CODE_$code"
}

fun geckoErrorCategory(code: Int): String = when (code) {
    // Offline is its own category: Dart shows clear "You are offline"
    // wording (and offline shortcuts), not "the site did not respond".
    WebRequestError.ERROR_OFFLINE -> "offline"
    WebRequestError.ERROR_UNKNOWN_HOST -> "host"
    WebRequestError.ERROR_NET_TIMEOUT,
    WebRequestError.ERROR_CONNECTION_REFUSED,
    WebRequestError.ERROR_NET_RESET,
    WebRequestError.ERROR_NET_INTERRUPT,
    WebRequestError.ERROR_PROXY_CONNECTION_REFUSED,
    WebRequestError.ERROR_UNKNOWN_PROXY_HOST -> "network"
    WebRequestError.ERROR_SECURITY_SSL,
    WebRequestError.ERROR_SECURITY_BAD_CERT,
    WebRequestError.ERROR_BAD_HSTS_CERT -> "certificate"
    WebRequestError.ERROR_UNKNOWN_PROTOCOL,
    WebRequestError.ERROR_MALFORMED_URI -> "scheme"
    WebRequestError.ERROR_HTTPS_ONLY -> "https_only"
    else -> "other"
}
