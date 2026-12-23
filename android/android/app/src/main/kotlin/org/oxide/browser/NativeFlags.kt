package org.oxide.browser

/**
 * Process-wide switches pushed from Dart (setNativeConfig). Read at navigation time, so a change
 * applies to every open tab without reloading it. Used by the GeckoView page, the shield and
 * bounce tracking.
 */
object OxideNativeFlags {
    /** Settings > Encrypted DNS. On by default, as in Dart. Sent as "encryptedDns". */
    @Volatile
    var encryptedDns: Boolean = true

    /** Strict DoH mode (TRR_MODE_ONLY): fails closed when [encryptedDns] is true and Tor is off. Sent as "strictDns". */
    @Volatile
    var strictDns: Boolean = false

    /** DNS over HTTPS address for the chosen provider. Sent from Dart as "dnsProviderUri". */
    @Volatile
    var dnsProviderUri: String = "https://mozilla.cloudflare-dns.com/dns-query"

    /** True while Tor is connected. DNS over HTTPS is then off, so lookups do not bypass Tor. */
    @Volatile
    var torRunning: Boolean = false

    /** Settings > Block App Deep-Link Hijacking. Default ON: intent, market: and app schemes are blocked. */
    @Volatile
    var blockDeepLinks: Boolean = true

    /** Settings > Block CNAME-cloaked trackers. */
    @Volatile
    var cnameCloaking: Boolean = false // OFF by default, the user turns it on in Settings

    /** Settings > HTTPS mode as Dart names it: "strict", "balanced" or "off" (link taps). */
    @Volatile
    var httpsMode: String = "balanced"

    /** Settings > Strip Tracking URL Parameters. On by default, as in Dart (link taps). */
    @Volatile
    var stripTracking: Boolean = true

    /** Settings > Block Bounce Tracking (approximation; see BounceTracking). */
    @Volatile
    var bounceTracking: Boolean = true

    /**
     * Settings > Location Permission Mode, as Dart names it: "blockAll", "askEveryTime" or "mock".
     * blockAll and mock refuse PERMISSION_GEOLOCATION without a prompt. Sent as "locationMode".
     */
    @Volatile
    var locationMode: String = "blockAll"

    /** Settings > Desktop Site (Default). A new tab that is not Tor starts in desktop mode. Sent as "desktopDefault". */
    @Volatile
    var desktopDefault: Boolean = false

    /**
     * Settings > Identity Shield browser identity, or null to keep the
     * real one. Applied to standard and private tabs, never Tor tabs
     * (Tor identity stays uniform) and never desktop-mode tabs.
     */
    @Volatile
    var identityUserAgent: String? = null

    /** Settings > Identity Shield languages, or null for the phone's own. */
    @Volatile
    var identityLocales: List<String>? = null

    /**
     * Settings > Identity Shield Maximum native fingerprinting targets,
     * or null for the engine default. Empty string clears overrides.
     */
    @Volatile
    var identityFppOverrides: String? = null

    /**
     * Settings > Background Play. A standard tab's playing video keeps its
     * audio (media notification + lock-screen controls) when the app is left
     * or the screen locks. On by default, as in Dart. Sent as "backgroundPlay".
     * Private/Tor tabs never qualify, whatever this says.
     */
    @Volatile
    var backgroundPlay: Boolean = true

    /**
     * Settings > Oxide Shields > "Let uBlock Origin handle blocking".
     * Default ON: while uBlock Origin is installed+enabled, Shield network
     * blocking/cosmetics stand down (no double-blocking, no double count);
     * phishing warnings stay. Sent as "shieldStandDownWithUblock".
     */
    @Volatile
    var shieldStandDownWithUblock: Boolean = true
}
