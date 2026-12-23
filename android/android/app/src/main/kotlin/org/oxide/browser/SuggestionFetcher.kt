package org.oxide.browser

import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL

/**
 * Search suggestions. Fetches the suggestion list for the search box.
 *
 * With Tor on, the request goes through Tor's SOCKS proxy (remote DNS). Dart's own HTTP client
 * does not go through the Tor route, so it cannot be used while Tor is on.
 *
 * Only the fixed suggestion endpoints below are allowed here, so this channel cannot be used to
 * fetch arbitrary pages. A user's SearXNG instance is never allowed (no suggestions under Tor).
 * The body is capped at 64 KB. The list must match SearchSuggestions.fixedEndpoints in Dart
 * (; a test compares the two).
 */
object SuggestionFetcher {
    private const val MAX_CHARS = 64 * 1024

    /** Host to path of each allowed endpoint. */
    private val allowed: Map<String, String> = mapOf(
        "duckduckgo.com" to "/ac/",
        "search.brave.com" to "/api/suggest",
        "suggestqueries.google.com" to "/complete/search",
        "kagi.com" to "/api/autosuggest",
        "api.qwant.com" to "/v3/suggest",
        "en.wikipedia.org" to "/w/api.php",
    )

    /** True only for https requests to one of the [allowed] host and path pairs. */
    fun isAllowed(url: String): Boolean {
        return try {
            val u = URL(url)
            u.protocol == "https" && u.userInfo == null && (u.port == -1 || u.port == 443) &&
                allowed[u.host.lowercase()] == u.path
        } catch (e: Exception) {
            false
        }
    }

    /**
     * Returns the response body, or null on any failure. Never throws.
     * The allowlist is enforced here, not only by the caller, and redirects
     * are never followed (a redirect off the allowlist returns null), so this channel
     * cannot be used to fetch arbitrary pages. A non-positive timeout means the
     * default, never an infinite wait.
     *
     * HTTPS-only (see [isAllowed]: https, no userinfo, default port,
     * exact allowlisted host+path), body capped at [MAX_CHARS] while streaming, and
     * Tor is enforced here as well as by the caller: while Tor is running a direct
     * (proxy-less) fetch is refused, so a caller that forgets the SOCKS proxy can
     * never leak the keystroke query onto the clearnet. A non-null [proxy] is taken
     * to be Tor's SOCKS proxy (the only proxy the caller passes); this object cannot
     * verify that, so callers must not pass any other proxy.
     */
    fun fetch(url: String, proxy: Proxy?, timeoutMs: Int): String? {
        if (!isAllowed(url)) return null
        if (TorRouteExtension.isTorActive() && proxy == null) return null
        val timeout = if (timeoutMs <= 0) 4_000 else timeoutMs.coerceAtMost(15_000)
        return try {
            val raw = if (proxy != null) URL(url).openConnection(proxy) else URL(url).openConnection()
            val conn = raw as HttpURLConnection
            try {
                conn.instanceFollowRedirects = false
                conn.connectTimeout = timeout
                conn.readTimeout = timeout
                conn.useCaches = false
                conn.setRequestProperty("Accept", "application/json")
                conn.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14)")
                if (conn.responseCode != 200) return null
                conn.inputStream.bufferedReader(Charsets.UTF_8).use { reader ->
                    val buf = CharArray(MAX_CHARS)
                    var total = 0
                    while (total < MAX_CHARS) {
                        val n = reader.read(buf, total, MAX_CHARS - total)
                        if (n < 0) break
                        total += n
                    }
                    String(buf, 0, total)
                }
            } finally {
                conn.disconnect()
            }
        } catch (e: Exception) {
            null
        }
    }
}
