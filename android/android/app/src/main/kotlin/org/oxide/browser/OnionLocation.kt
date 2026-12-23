package org.oxide.browser

import android.os.Handler
import android.os.Looper
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Onion-Location check. Sites can advertise an onion address in an `Onion-Location`
 * response header. The old WebView engine did not expose main-frame response headers, so this sends one
 * HEAD request to the same site from Kotlin.
 *
 * Privacy: the caller runs this only while Tor is off. The request cannot go through Tor
 * (ProxyController does not cover HttpURLConnection), so it must never run during a Tor session.
 * The Tor test is TorRouteExtension.isTorActive() (starting/connected/recovering),
 * not only the Dart-pushed flag. Cleartext is only ever the scheme of the page the user
 * already opened in a standard tab (an http origin is checked over http, https over https);
 * redirects are not followed and no body is read.
 * No cookies are sent. Each host is checked once per app session.
 *
 * A host is only marked checked after a check actually completes. A check
 * suppressed because Tor is starting/running, aborted because Tor started during
 * the request, or failed with a network error does not consume the host, so the
 * prompt can still appear on a later visit with Tor off.
 */
object OnionLocation {
    private const val MAX_HOSTS = 300
    private val checkedHosts = LinkedHashSet<String>()
    private val inFlightHosts = HashSet<String>()
    private val pool = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** Calls [onFound] with the onion URL when [pageUrl]'s response advertises one. */
    fun check(pageUrl: String, host: String, onFound: (String) -> Unit) {
        // Never even queue while Tor is on; the worker and watchdog re-check.
        if (TorRouteExtension.isTorActive()) return
        val normalizedHost = host.lowercase()
        if (normalizedHost.isEmpty() || normalizedHost.endsWith(".onion")) return
        // Only ever request the origin the caller named: http(s), same host, no userinfo.
        val uri = try { URI(pageUrl) } catch (_: Throwable) { return }
        if ((uri.scheme != "http" && uri.scheme != "https") || uri.userInfo != null ||
            (uri.host ?: "").lowercase() != normalizedHost
        ) return
        synchronized(checkedHosts) {
            if (normalizedHost in checkedHosts || !inFlightHosts.add(normalizedHost)) return
        }
        pool.execute {
            var completed = false
            try {
                // Tor started (or is starting) since this was queued: do not consume the host.
                if (TorRouteExtension.isTorActive()) return@execute
                val conn = URL(pageUrl).openConnection() as HttpURLConnection
                conn.requestMethod = "HEAD"
                conn.connectTimeout = 5_000
                conn.readTimeout = 5_000
                conn.instanceFollowRedirects = false
                conn.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14)")
                // Watchdog: if Tor starts while the HEAD is in flight, disconnect it
                // instead of letting a direct request finish during a Tor session.
                val done = AtomicBoolean(false)
                val connRef = AtomicReference<HttpURLConnection?>(conn)
                val watchdog = object : Runnable {
                    override fun run() {
                        if (done.get()) return
                        if (TorRouteExtension.isTorActive()) {
                            connRef.get()?.disconnect()
                            return
                        }
                        main.postDelayed(this, 200)
                    }
                }
                main.postDelayed(watchdog, 200)
                try {
                    if (TorRouteExtension.isTorActive()) return@execute
                    conn.connect()
                    val value = conn.getHeaderField("Onion-Location")
                    // A response was received, so the host counts as checked even with
                    // no header. If Tor flipped on meanwhile, do not consume or report.
                    if (!TorRouteExtension.isTorActive()) {
                        completed = true
                        if (value != null && isOnionUrl(value.trim())) onFound(value.trim())
                    }
                } finally {
                    done.set(true)
                    main.removeCallbacks(watchdog)
                    conn.disconnect()
                }
            } catch (_: Throwable) {
                // Network errors are ignored and do not consume the host. The page loads as usual.
            } finally {
                synchronized(checkedHosts) {
                    inFlightHosts.remove(normalizedHost)
                    if (completed) {
                        checkedHosts.add(normalizedHost)
                        if (checkedHosts.size > MAX_HOSTS) checkedHosts.remove(checkedHosts.first())
                    }
                }
            }
        }
    }

    /** True for http(s) URLs whose host ends in .onion. */
    fun isOnionUrl(raw: String): Boolean = try {
        val uri = URI(raw)
        (uri.scheme == "http" || uri.scheme == "https") && (uri.host ?: "").endsWith(".onion")
    } catch (_: Throwable) {
        false
    }
}
