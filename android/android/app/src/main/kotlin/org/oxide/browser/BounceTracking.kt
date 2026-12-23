package org.oxide.browser

import android.net.Uri

/**
 * Bounce-tracking approximation (user-approved).
 *
 * Redirect chains are not visible to the app, so a real bounce cannot be observed. This clears
 * DOM storage (localStorage, IndexedDB) for a listed redirect-tracker site when a tab leaves it.
 * Cookies are not cleared by this rule (the GeckoView rule is DOM storage only).
 * The list is a short built-in seed list, not a full bounce-tracker database.
 */
object BounceTracking {
    private val TRACKERS = setOf(
        "doubleclick.net",
        "googleadservices.com",
        "bat.bing.com",
        "awin1.com",
        "linksynergy.com",
        "criteo.com",
        "adsrvr.org",
        "zenaps.com",
        "dartsearch.net",
    )

    fun isTracker(host: String): Boolean {
        val h = normalize(host) ?: return false
        return TRACKERS.any { h == it || h.endsWith(".$it") }
    }

    /** Lowercase, no trailing dot: `DoubleClick.net.` is the same tracker as `doubleclick.net`. */
    private fun normalize(host: String?): String? =
        host?.trim()?.lowercase()?.trimEnd('.')?.ifEmpty { null }

    /**
     * Returns the tracker's base domain when a tab leaves it, so the caller can clear that site's
     * storage, or null.
     */
    fun trackerLeaving(fromUrl: String?, toHost: String?): String? {
        if (!OxideNativeFlags.bounceTracking) return null
        val from = fromUrl ?: return null
        val uri = Uri.parse(from)
        val fromHost = uri.host ?: return null
        val scheme = uri.scheme ?: return null
        if (!scheme.equals("http", ignoreCase = true) && !scheme.equals("https", ignoreCase = true)) return null
        val h = normalize(fromHost) ?: return null
        if (h == normalize(toHost)) return null
        return TRACKERS.firstOrNull { h == it || h.endsWith(".$it") }
    }
}
