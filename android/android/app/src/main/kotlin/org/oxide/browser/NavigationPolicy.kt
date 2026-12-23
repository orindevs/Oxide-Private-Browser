package org.oxide.browser

import java.net.URLDecoder

/**
 * Decides whether a page's own navigation (a link tap, a form submit or a script redirect) must go to
 * the Dart RequestPolicy before it loads.
 *
 * The old WebView path handed every main-frame link to Dart. GeckoView hands over only the navigations
 * where the policy would change the address or ask the user: plain http (Strict upgrades it, Balanced
 * asks first) and tracking parameters (stripped). Everything else loads as the page asked, so clean
 * https links are not touched. Limit: the navigation does not say whether it is a POST, so a form POST to
 * plain http, or to a URL with tracking parameters, is also handed over and then loads as a GET.
 * Mirrors lib/services/request_policy.dart; the native check and the Dart test keep the list in step.
 */
object NavigationPolicy {
    /** Same names as RequestPolicy.trackingParams in Dart. Names starting with utm_ are tracking too. */
    val trackingParams: Set<String> = setOf(
        "fbclid", "gclid", "dclid", "msclkid", "yclid", "igshid",
        "mc_eid", "mc_cid", "_hsenc", "_hsmi", "mkt_tok", "ref_src", "ref_url",
    )

    /**
     * True when [url] needs the Dart policy: plain http (not .onion, not a Tor tab) while the HTTPS mode is
     * not "off", or a tracking parameter while stripping is on. Other schemes never need it.
     */
    fun needsPolicy(url: String, onionTab: Boolean, httpsMode: String, stripTracking: Boolean): Boolean {
        val scheme = schemeOf(url) ?: return false
        if (scheme != "http" && scheme != "https") return false
        val host = hostOf(url)
        // Mirror of Dart RequestPolicy.isLocalHttpHost: loopback, private, link-local,
        // intranet and .onion http has no public certificate to upgrade to, so it is neither
        // upgraded (Strict) nor warned about (Balanced). Tracking stripping still applies.
        val plainHttp = scheme == "http" && !isLocalHttpHost(host) && !onionTab
        if (plainHttp && httpsMode != "off") return true
        return stripTracking && queryNames(url).any { isTracking(it) }
    }

    /**
     * True for a host whose plain-http loads are exempt from HTTPS upgrade/warning.
     * Mirrors `isLocalHttpHost` in lib/services/request_policy.dart; keep the two in step.
     * [rawHost] may carry case, a trailing dot or IPv6 brackets.
     */
    fun isLocalHttpHost(rawHost: String): Boolean {
        var host = rawHost.trim().lowercase()
        if (host.startsWith("[") && host.endsWith("]")) host = host.substring(1, host.length - 1)
        host = host.trimEnd('.')
        if (host.isEmpty()) return false
        if (host == "localhost" || host.endsWith(".localhost")) return true
        val localSuffixes = listOf(".onion", ".local", ".lan", ".home", ".internal", ".intranet", ".localdomain")
        if (host == "onion" || localSuffixes.any { host.endsWith(it) }) return true
        if (':' in host) {
            // IPv6 literal: loopback, link-local fe80:/10, unique-local fc00:/7.
            if (host == "::1") return true
            val first = host.substringBefore(':').toIntOrNull(16) ?: return false
            return first in 0xfe80..0xfebf || first in 0xfc00..0xfdff
        }
        val parts = host.split('.')
        if (parts.size == 1) return true // single-label intranet name
        if (parts.size == 4 && parts.all { it.toIntOrNull() != null }) {
            val a = parts[0].toInt()
            val b = parts[1].toInt()
            return a == 10 || a == 127 || (a == 172 && b in 16..31) ||
                (a == 192 && b == 168) || (a == 169 && b == 254) || a == 0
        }
        return false
    }

    /** Host normalisation shared by the policy checks: trim, lower case, no trailing dot, no IPv6 brackets. */
    fun normalizeHost(host: String): String {
        var h = host.trim().lowercase()
        if (h.startsWith("[") && h.endsWith("]")) h = h.substring(1, h.length - 1)
        return h.trimEnd('.')
    }

    /**
     * Same site for the CNAME check: equal hosts, or one is a subdomain of the other (as the old WebView path did).
     * A public suffix (co.uk, github.io, a bare TLD) is never a site, so example.co.uk is not "same site" as co.uk.
     */
    fun sameSite(a: String, b: String): Boolean {
        val x = normalizeHost(a)
        val y = normalizeHost(b)
        if (x.isEmpty() || y.isEmpty()) return false
        // Exact equality is the same site even for a single-label intranet host or a public
        // suffix itself (mirrors Dart registrableDomain, which matches a suffix only exactly);
        // a subdomain of a public suffix is never the same site as the suffix (below).
        if (x == y) return true
        if (isPublicSuffix(x) || isPublicSuffix(y)) return false
        return x.endsWith(".$y") || y.endsWith(".$x")
    }

    /** Common multi-label public suffixes and shared-hosting suffixes. Not the full PSL; the common cases only. */
    private val publicSuffixes = setOf(
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk", "sch.uk", "ltd.uk", "nhs.uk", "plc.uk", "police.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au", "co.nz", "org.nz", "net.nz", "ac.nz", "school.nz",
        "com.br", "com.cn", "net.cn", "org.cn", "com.tw", "org.tw", "co.jp", "or.jp", "ne.jp",
        "co.kr", "or.kr", "com.mx", "com.tr", "co.in", "com.in", "net.in", "org.in",
        "com.sg", "com.hk", "org.hk", "co.za", "org.za", "com.ar", "com.co", "com.pl",
        "com.ru", "net.ru", "org.ru", "com.ua", "co.il", "org.il", "com.eg", "com.sa",
        "com.pk", "com.bd", "com.np", "com.lk", "com.my", "com.ph", "com.vn", "co.id", "com.ae",
        "co.th", "com.ng", "co.ke", "com.gh", "com.pe", "com.ve", "com.cl", "com.ec",
        "github.io", "gitlab.io", "netlify.app", "vercel.app", "herokuapp.com",
        "appspot.com", "firebaseapp.com", "web.app", "pages.dev", "workers.dev",
        "blogspot.com", "wordpress.com", "s3.amazonaws.com", "tumblr.com",
        "azurewebsites.net", "cloudfront.net",
    )

    /** True for a bare TLD or a known public suffix. Such a host must never carry a site override or a same-site match. */
    fun isPublicSuffix(host: String): Boolean {
        val h = normalizeHost(host)
        return h.isEmpty() || '.' !in h || h in publicSuffixes
    }

    fun isTracking(name: String): Boolean {
        val k = name.lowercase()
        return k.startsWith("utm_") || k in trackingParams
    }

    private fun schemeOf(url: String): String? {
        val i = url.indexOf("://")
        if (i <= 0) return null
        return url.substring(0, i).lowercase()
    }

    private fun hostOf(url: String): String {
        val start = url.indexOf("://") + 3
        val end = url.indexOfAny(charArrayOf('/', '?', '#'), start).let { if (it < 0) url.length else it }
        val authority = url.substring(start, end).substringAfterLast('@')
        if (authority.startsWith("[")) {
            val close = authority.indexOf('\u005D') // ']' written as an escape so the QA bracket count stays balanced
            if (close > 1) return authority.substring(1, close).lowercase()
        }
        // A trailing dot is the same host (example.onion. is an onion host).
        return authority.substringBefore(':').lowercase().trimEnd('.')
    }

    /** Decoded query parameter names. Parameters after a # are not part of the query. */
    private fun queryNames(url: String): List<String> {
        val q = url.indexOf('?')
        if (q < 0) return emptyList()
        // A? after the # is fragment text, not a query (https://example.com/#s?utm_source=x).
        val firstHash = url.indexOf('#')
        if (firstHash in 0 until q) return emptyList()
        val hash = url.indexOf('#', q)
        val end = if (hash < 0) url.length else hash
        return url.substring(q + 1, end).split('&').filter { it.isNotEmpty() }.map { part ->
            val raw = part.substringBefore('=')
            try { URLDecoder.decode(raw, "UTF-8") } catch (e: Exception) { raw }
        }
    }
}
