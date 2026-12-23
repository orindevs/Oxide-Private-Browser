package org.oxide.browser

import android.content.Context
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * CNAME alias lookup for CNAME-cloaked tracker blocking (row).
 *
 * The query goes over DNS-over-HTTPS to the provider the user already chose for encrypted DNS
 * ([OxideNativeFlags.dnsProviderUri], the same endpoint Gecko's TRR uses), so third-party hostnames
 * from visited pages never leave in cleartext DNS and no new third party sees them. There is no
 * plain-UDP fallback: when encrypted DNS is off, or Tor is running, no lookup is made at all and the
 * request is allowed (fail open on blocking, fail closed on leaking the hostname).
 *
 * A successful answer (including "no CNAME") is cached for 10 minutes. A failure is cached for only
 * 30 seconds, so a transient error cannot silently disable CNAME blocking for a host. A lookup that
 * was suppressed by the Tor/encrypted-DNS gate is not cached at all. The answer's question section
 * and CNAME owner chain are validated before any name is trusted.
 */
object CnameResolver {
    private const val TTL_MS = 10 * 60 * 1000L
    private const val FAILURE_TTL_MS = 30 * 1000L
    private const val TIMEOUT_MS = 1500
    private const val MAX_RESPONSE_BYTES = 64 * 1024

    private class Entry(val chain: List<String>, val at: Long, val ttlMs: Long)

    private val cache = ConcurrentHashMap<String, Entry>()

    /** The cache holds at most this many hosts. Expired entries go first, then the oldest. */
    private const val MAX_ENTRIES = 512

    /** The lookup was suppressed by the Tor/encrypted-DNS gate; nothing may be cached for it. */
    private class Suppressed : Exception()

    /**
     * The active network may have changed, so cached chains may be stale. Call on start and on resume.
     * (Kept with its original signature for MainActivity; no resolver addresses are read any more,
     * because the query no longer goes to the network's plain-DNS resolver.)
     */
    fun updateServers(@Suppress("UNUSED_PARAMETER") context: Context) {
        cache.clear()
    }

    /** The cached CNAME chain for [host] when it is fresh, else null. Never starts a lookup. */
    fun cachedChain(host: String): List<String>? {
        val entry = cache[normalize(host)] ?: return null
        return if (System.currentTimeMillis() - entry.at < entry.ttlMs) entry.chain else null
    }

    /** CNAME targets for [host], in chain order. Empty when none, when unknown, or on failure. */
    fun chainFor(host: String): List<String> {
        val h = normalize(host)
        val now = System.currentTimeMillis()
        cache[h]?.let { if (now - it.at < it.ttlMs) return it.chain }
        val chain = try {
            resolve(h)
        } catch (_: Suppressed) {
            return emptyList()
        } catch (_: Exception) {
            null
        }
        // Failures get the short TTL; a real answer (even an empty one) gets the full TTL.
        putBounded(h, Entry(chain ?: emptyList(), now, if (chain == null) FAILURE_TTL_MS else TTL_MS))
        return chain ?: emptyList()
    }

    private fun normalize(host: String): String = host.trim().lowercase(Locale.US).trimEnd('.')

    private fun putBounded(host: String, entry: Entry) {
        if (cache.size >= MAX_ENTRIES && !cache.containsKey(host)) {
            val now = System.currentTimeMillis()
            cache.entries.removeIf { now - it.value.at >= it.value.ttlMs }
            while (cache.size >= MAX_ENTRIES) {
                val oldest = cache.entries.minByOrNull { it.value.at } ?: break
                cache.remove(oldest.key)
            }
        }
        cache[host] = entry
    }

    /**
     * One DoH query (RFC 8484 POST) for [host]. Returns the validated CNAME chain, or null on any
     * failure. Throws [Suppressed] when the privacy gate forbids a lookup.
     */
    private fun resolve(host: String): List<String>? {
        // Checked again inside the worker, so a Tor or encrypted-DNS change during a lookup stops it.
        // Encrypted DNS must be ON: its provider is the only endpoint a hostname may be sent to.
        if (TorRouteExtension.isTorActive() || !OxideNativeFlags.encryptedDns) throw Suppressed()
        val provider = OxideNativeFlags.dnsProviderUri.trim()
        if (!provider.startsWith("https://")) return null
        // Transaction id 0, as RFC 8484 recommends for DoH (the TLS channel authenticates the answer).
        val query = buildQuery(0, host) ?: return null
        var conn: HttpURLConnection? = null
        try {
            conn = URL(provider).openConnection() as HttpURLConnection
            conn.instanceFollowRedirects = false
            conn.connectTimeout = TIMEOUT_MS
            conn.readTimeout = TIMEOUT_MS
            conn.requestMethod = "POST"
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/dns-message")
            conn.setRequestProperty("Accept", "application/dns-message")
            conn.outputStream.use { it.write(query) }
            if (conn.responseCode != 200) return null
            val body = conn.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(4096)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    if (out.size() + n > MAX_RESPONSE_BYTES) return null
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            }
            return parseCnames(body, body.size, 0, host)
        } finally {
            conn?.disconnect()
        }
    }

    /** The wire-format A query for [host], or null when the name cannot be encoded exactly. */
    private fun buildQuery(id: Int, host: String): ByteArray? {
        if (host.isEmpty() || host.length > 253) return null
        val out = ByteArrayOutputStream()
        fun u16(v: Int) {
            out.write((v shr 8) and 0xFF)
            out.write(v and 0xFF)
        }
        u16(id)
        u16(0x0100) // recursion desired
        u16(1) // QDCOUNT
        u16(0)
        u16(0)
        u16(0)
        for (label in host.split('.')) {
            // Never mangle the name: an unencodable label fails the lookup instead of querying a
            // different host than the one the page requested.
            if (label.isEmpty() || label.length > 63) return null
            if (!label.all { it.isLetterOrDigit() || it == '-' || it == '_' }) return null
            out.write(label.length)
            out.write(label.toByteArray(Charsets.US_ASCII))
        }
        out.write(0)
        u16(1) // QTYPE A
        u16(1) // QCLASS IN
        return out.toByteArray()
    }

    private fun u16(b: ByteArray, p: Int): Int = ((b[p].toInt() and 0xFF) shl 8) or (b[p + 1].toInt() and 0xFF)

    /**
     * The CNAME chain in a DNS response, or null when the response is not a valid answer to the
     * question that was asked. The question name/type must match [host]/A, and each CNAME's owner
     * must be the previous name in the chain, so an injected or mismatched answer is not trusted.
     */
    private fun parseCnames(buf: ByteArray, len: Int, id: Int, host: String): List<String>? {
        if (len < 12 || u16(buf, 0) != id) return null
        val flags = u16(buf, 2)
        if ((flags and 0x8000) == 0) return null // not a response
        if ((flags and 0xF) != 0) return null // error rcode: a failure, cached only briefly
        val qd = u16(buf, 4)
        val an = u16(buf, 6)
        if (qd != 1) return null
        val qname = readName(buf, 12, len) ?: return null
        if (qname != host) return null
        var pos = skipName(buf, 12, len)
        if (pos + 4 > len || u16(buf, pos) != 1) return null // QTYPE must be A
        pos += 4
        val names = ArrayList<String>()
        var expectedOwner = host
        repeat(an) {
            val owner = readName(buf, pos, len) ?: return null
            pos = skipName(buf, pos, len)
            if (pos + 10 > len) return null
            val type = u16(buf, pos)
            val rdlen = u16(buf, pos + 8)
            pos += 10
            if (pos + rdlen > len) return null
            if (type == 5 && owner == expectedOwner) {
                val target = readName(buf, pos, len) ?: return null
                names.add(target)
                expectedOwner = target
            }
            pos += rdlen
        }
        return names
    }

    private fun skipName(buf: ByteArray, start: Int, len: Int): Int {
        var p = start
        while (p < len) {
            val l = buf[p].toInt() and 0xFF
            if (l == 0) return p + 1
            if ((l and 0xC0) == 0xC0) return p + 2
            p += l + 1
        }
        return len
    }

    private fun readName(buf: ByteArray, start: Int, len: Int): String? {
        val sb = StringBuilder()
        var p = start
        var jumps = 0
        while (p < len) {
            val l = buf[p].toInt() and 0xFF
            if (l == 0) return if (sb.isEmpty()) null else sb.toString().lowercase(Locale.US).trimEnd('.')
            if ((l and 0xC0) == 0xC0) {
                if (p + 1 >= len || ++jumps > 10) return null
                p = ((l and 0x3F) shl 8) or (buf[p + 1].toInt() and 0xFF)
                continue
            }
            if ((l and 0xC0) != 0) return null // reserved label type
            if (p + 1 + l > len) return null
            if (sb.isNotEmpty()) sb.append('.')
            sb.append(String(buf, p + 1, l, Charsets.US_ASCII))
            p += l + 1
        }
        return null
    }
}
