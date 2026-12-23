// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.content.ContextCompat
import org.torproject.jni.GeoipUtils
import org.torproject.jni.TorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * TorProxyManager — Onion routing (bundled Tor).
 *
 * Runs the Tor daemon in-process through the official tor-android library
 * (info.guardianproject:tor-android). Start/stop goes through [TorService]; status comes
 * from its ACTION_STATUS / ACTION_ERROR broadcasts. Bootstrap progress is read from the
 * control connection.
 *
 * Fail-closed: the SOCKS5 route is set only after Tor reports ON (circuit established) and a
 * SOCKS port is available. Any error leaves the route unset and reports the reason. GeckoView
 * tabs use the route through TorRouteExtension; only onion tabs are sent through it.
 */
class TorProxyManager(private val context: Context) {

    data class TorStatus(val running: Boolean = false, val bootstrapPercent: Int = 0, val error: String? = null)

    @Volatile
    var status: TorStatus = TorStatus()
        private set

    /** Status maps: {state: off|starting|connected|error, bootstrap: Int, error: String?}. Delivered on main thread. */
    var onStatus: ((Map<String, Any?>) -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    // Bootstrap waiting and control-connection work use separate threads, so
    // newCircuit/circuit queries do not queue behind a bootstrap wait of up to ~150 s.
    // All control-connection calls are serialized on controlWorker.
    private val bootstrapWorker = Executors.newSingleThreadExecutor()
    private val controlWorker = Executors.newSingleThreadExecutor()

    @Volatile private var service: TorService? = null
    @Volatile private var bound = false
    @Volatile private var receiverRegistered = false
    @Volatile private var circuitReady = false
    @Volatile private var session = 0
    @Volatile private var proxyApplied = false
    /** Custom bridge lines from Settings. Empty means direct connection. */
    @Volatile private var bridgeLines: List<String> = emptyList()
    /** Every caller waiting for the start result. All are completed once. Guarded by this. */
    private val pendingResults = ArrayList<(Map<String, Any?>) -> Unit>()
    /** True from the first start call until the start succeeds or fails. Guarded by this. */
    private var starting = false
    /** Route was acknowledged, then lost; Tor stays up while the extension re-acknowledges. */
    @Volatile private var routeRecovering = false
    /** Circuit-dirtiness value not yet accepted by Tor's control connection. */
    @Volatile private var configDirty = false
    /** Bridges changed while Tor was running/starting; they only take effect on restart. */
    @Volatile private var bridgeRestartRequired = false
    @Volatile private var bridgeVersion = 0
    /** Suppress the STATUS_OFF/STOPPING broadcast caused by our own teardown until this time. */
    @Volatile private var suppressStopUntilMs = 0L

    init {
        // Keep status/proxy state consistent with the acknowledged route.
        TorRouteExtension.onReadyChanged = { acked -> onRouteReadyChanged(acked) }
        TorRouteExtension.onAckTimeout = {
            if (routeRecovering) {
                routeRecovering = false
                fail("route_not_acknowledged")
            }
        }
    }

    private fun onRouteReadyChanged(acked: Boolean) {
        if (acked) {
            if (!routeRecovering || !circuitReady || service == null) return
            routeRecovering = false
            proxyApplied = true
            proxyActive = true
            emit("connected", 100)
            resolve(true, null)
        } else if (proxyApplied) {
            // Fail closed: tabs wait for re-acknowledgement instead of loading.
            routeRecovering = true
            proxyApplied = false
            proxyActive = false
            emit("starting", 100)
        }
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            service = (binder as? TorService.LocalBinder)?.getService()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            service = null
            // The binding is still registered after a disconnect; leaving
            // bound=true lets teardown unbind it instead of leaking the binding.
            circuitReady = false
            handleUnexpectedStop("tor_disconnected")
        }
    }

    private val statusReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            when (intent?.action) {
                TorService.ACTION_STATUS -> onTorStatus(intent.getStringExtra(TorService.EXTRA_STATUS) ?: "")
                TorService.ACTION_ERROR -> fail(intent.getStringExtra(android.content.Intent.EXTRA_TEXT) ?: "tor_error")
            }
        }
    }

    private fun onTorStatus(state: String) {
        // Stale broadcasts from a torn-down session must not resurrect Tor state.
        if (!isStarting() && !proxyApplied && !routeRecovering &&
            System.currentTimeMillis() < suppressStopUntilMs
        ) return
        when (state) {
            TorService.STATUS_STARTING -> if (!proxyApplied) emit("starting", status.bootstrapPercent)
            TorService.STATUS_ON -> circuitReady = true
            TorService.STATUS_OFF, TorService.STATUS_STOPPING -> handleUnexpectedStop("tor_stopped")
        }
    }

    private fun handleUnexpectedStop(reason: String) {
        // Ignore the stop broadcast our own teardown caused (intentional
        // stop, failed start, error teardown), unless a new session has already
        // connected, in which case this stop is real. Also ignore stale stops
        // when Tor is already fully off.
        if (!proxyApplied && System.currentTimeMillis() < suppressStopUntilMs) return
        if (!isStarting() && !proxyApplied && !routeRecovering && !status.running && service == null) return
        if (isStarting()) {
            failStart(reason)
            return
        }
        teardown(emitOff = true, offReason = reason)
    }

    @Synchronized
    private fun emit(state: String, bootstrap: Int, error: String? = null, summary: String? = null) {
        status = TorStatus(running = state == "connected", bootstrapPercent = bootstrap, error = error)
        // Summary is Tor's own stage text (e.g. "Loading relay descriptors"), or null.
        // configPending/restartRequired let the caller see settings that
        // have not taken effect yet instead of assuming they applied. Dart ignores
        // unknown keys until it is wired to surface them (cross-batch).
        val payload = mapOf<String, Any?>(
            "state" to state, "bootstrap" to bootstrap, "error" to error, "summary" to summary,
            "configPending" to configDirty, "restartRequired" to bridgeRestartRequired,
        )
        main.post { onStatus?.invoke(payload) }
    }

    /** SOCKS5 proxy for native requests that must go through Tor (suggestions). Null unless Tor's proxy is applied. */
    fun socksProxy(): java.net.Proxy? {
        if (!proxyActive || !circuitReady) return null
        val port = service?.socksPort ?: 0
        if (port <= 0) return null
        return java.net.Proxy(java.net.Proxy.Type.SOCKS, java.net.InetSocketAddress.createUnresolved("127.0.0.1", port))
    }

    /** Starts the bundled Tor service and, once it is ON, gives the Tor route its SOCKS port (TorRouteExtension). */
    fun start(onResult: (Map<String, Any?>) -> Unit) {
        // Offline precheck: fail fast with a plain reason instead of
        // bootstrapping up to 120s and hinting at bridges.
        // Unknown (null) proceeds; only a definite offline blocks.
        if (!status.running && Connectivity.online(context) == false) {
            emit("error", 0, "offline")
            main.post { onResult(mapOf("ok" to false, "reason" to "offline")) }
            return
        }
        if (status.running && proxyApplied) {
            main.post { onResult(mapOf("ok" to true)) }
            return
        }
        // A start already in progress takes this caller too. Its result comes with the first.
        // The same applies while a lost route is being re-acknowledged; the
        // result comes when the route is acked again (or the ack timeout fails it).
        synchronized(this) {
            pendingResults.add(onResult)
            if (starting) return
            starting = true
            if (routeRecovering) return
        }
        // This start writes torrc from the current bridge lines, so any pending
        // bridge-restart requirement is satisfied by it.
        bridgeRestartRequired = false
        // uBlock goes off before Tor connects. The start result sets it again.
        UBlockExtension.beginTor()
        val current = ++session
        circuitReady = false
        emit("starting", 0)
        // Bridges go into torrc before Tor starts, so Tor never connects without them.
        writeTorrc()?.let { reason ->
            failStart(reason)
            return
        }
        registerReceiver()
        try {
            val intent = Intent(context, TorService::class.java)
            context.startService(intent)
            if (!bound) bound = context.bindService(intent, connection, Context.BIND_AUTO_CREATE)
        } catch (t: Throwable) {
            failStart("tor_start_blocked:${t.javaClass.simpleName}")
            return
        }
        bootstrapWorker.execute { awaitBootstrapAndApply(current) }
    }

    private fun awaitBootstrapAndApply(mysession: Int) {
        // Circuit reuse limit goes over the control connection once it is up.
        // Bridges are not sent here: they were written to torrc before start.
        waitForControl(mysession)
        // Keep retrying the circuit config while bootstrapping; the control
        // connection may appear after the wait above, and a change made during the
        // start must not be silently dropped.
        if (mysession == session) applyTorConfigSync()
        val deadline = System.currentTimeMillis() + BOOTSTRAP_TIMEOUT_MS
        while (!circuitReady) {
            if (mysession != session) return
            if (System.currentTimeMillis() > deadline) return failStart("bootstrap_timeout")
            if (configDirty) applyTorConfigSync()
            bootstrapInfo()?.let { (pct, text) ->
                emit("starting", pct, summary = text)
                // Stop/start race (New Identity): TorService may already be ON
                // and never re-broadcast STATUS_ON, leaving this loop at
                // Connecting 100% until timeout. Bootstrap 100% + a SOCKS
                // port is readiness enough; applyProxy still gates on the
                // route acknowledgement.
                if (pct >= 100 && (service?.socksPort ?: 0) > 0) circuitReady = true
            }
            Thread.sleep(1500)
        }
        if (mysession != session) return
        if (configDirty) applyTorConfigSync()
        val port = service?.socksPort ?: 0
        if (port <= 0) return failStart("socks_port_unavailable")
        applyProxy(port) { ok, reason ->
            if (mysession != session) return@applyProxy
            if (ok) {
                proxyApplied = true
                emit("connected", 100)
                resolve(true, null)
                // A still-pending circuit config keeps retrying after connect and
                // stays visible as configPending until Tor accepts it.
                if (configDirty) scheduleConfigRetry(1, null)
            } else {
                failStart(reason ?: "proxy_failed")
            }
        }
    }

    /** Stops the Tor service and removes the SOCKS route. Callers still waiting for a start get a failure. */
    fun stop() {
        resolve(false, "stopped")
        teardown(emitOff = true)
    }

    /** Stops the Tor service, removes the SOCKS route and unbinds. Used by stop and by a failed start. */
    private fun teardown(emitOff: Boolean, offReason: String? = null) {
        session++
        circuitReady = false
        proxyApplied = false
        routeRecovering = false
        bridgeRestartRequired = false
        // The STATUS_OFF/STOPPING broadcast this stop causes is expected, not an
        // unexpected stop. Unregistering also stops stale broadcasts
        // arriving after a later start has re-registered.
        suppressStopUntilMs = System.currentTimeMillis() + STOP_SUPPRESS_MS
        clearProxy { }
        if (receiverRegistered) {
            try { context.unregisterReceiver(statusReceiver) } catch (_: Throwable) { }
            receiverRegistered = false
        }
        if (bound) {
            try { context.unbindService(connection) } catch (_: Throwable) { }
            bound = false
        }
        try { context.stopService(Intent(context, TorService::class.java)) } catch (_: Throwable) { }
        service = null
        if (emitOff) emit("off", 0, offReason)
    }

    private fun isStarting(): Boolean = synchronized(this) { starting }

    /**
     * Circuit reuse limit from Settings. applied at once when the
     * control connection is up, retried with backoff while Tor is starting/running,
     * and [onResult] (main thread) reports whether Tor accepted it. Until then the
     * status payload carries configPending=true. When Tor is off the value is
     * stored and applied during the next start; [onResult] then reports true for
     * "stored" only if no Tor session is active.
     */
    fun setCircuitDirtiness(seconds: Int, onResult: ((Boolean) -> Unit)? = null) {
        val clamped = seconds.coerceIn(0, 31_536_000)
        if (clamped == circuitDirtinessSeconds && !configDirty) {
            if (onResult != null) main.post { onResult(true) }
            return
        }
        circuitDirtinessSeconds = clamped
        configDirty = true
        if (circuitReady || isStarting() || service != null) {
            scheduleConfigRetry(0, onResult)
        } else if (onResult != null) {
            main.post { onResult(true) }
        }
    }

    /**
     * Custom bridge lines from Settings. Bridge lines only take effect from
     * torrc at Tor launch, so: a change while Tor is starting/running sets
     * restartRequired in the status payload, reports it through
     * [onRestartRequired] (main thread), and, if no restart begins within
     * [BRIDGE_RESTART_GRACE_MS], stops Tor fail-closed instead of silently
     * continuing without the bridges the user just configured. Dart already
     * restarts Tor on a bridge change; its stop clears the requirement.
     */
    fun setBridges(lines: List<String>, onRestartRequired: ((Boolean) -> Unit)? = null) {
        val changed = lines != bridgeLines
        bridgeLines = lines
        if (!changed) {
            if (onRestartRequired != null) main.post { onRestartRequired(bridgeRestartRequired) }
            return
        }
        val active = isStarting() || circuitReady || proxyApplied || status.running
        bridgeRestartRequired = active
        val version = ++bridgeVersion
        if (onRestartRequired != null) main.post { onRestartRequired(active) }
        if (!active) return
        emit(if (proxyApplied) "connected" else "starting", if (proxyApplied) 100 else status.bootstrapPercent)
        main.postDelayed({
            if (bridgeRestartRequired && version == bridgeVersion &&
                (isStarting() || circuitReady || proxyApplied || status.running)
            ) {
                DebugLog.add("tor", "bridge change not restarted; stopping Tor fail-closed", persist = false)
                resolve(false, "bridge_restart_required")
                teardown(emitOff = false)
                emit("error", 0, "bridge_restart_required")
            }
        }, BRIDGE_RESTART_GRACE_MS)
    }

    /** Runs [block] on the serialized control thread and waits briefly for it. Null on timeout/failure. */
    private fun <T> controlCall(block: () -> T): T? = try {
        controlWorker.submit(java.util.concurrent.Callable<T> { block() }).get(CONTROL_CALL_TIMEOUT_MS, TimeUnit.MILLISECONDS)
    } catch (_: Throwable) {
        null
    }

    /**
     * Sends the circuit reuse limit over the control connection. Must run on
     * controlWorker. Clears configDirty only when Tor accepts the value.
     */
    private fun applyTorConfigNow(): Boolean {
        val conn = service?.torControlConnection ?: return false
        return try {
            // jtorctl splits each entry at the first space and quotes the value itself.
            conn.setConf(listOf("MaxCircuitDirtiness $circuitDirtinessSeconds"))
            configDirty = false
            true
        } catch (_: Throwable) {
            false
        }
    }

    /** Synchronous apply for the bootstrap thread, serialized with other control work. */
    private fun applyTorConfigSync(): Boolean = controlCall { applyTorConfigNow() } ?: false

    /** Retries a pending circuit config with backoff while Tor is active; reports the outcome. */
    private fun scheduleConfigRetry(attempt: Int, onResult: ((Boolean) -> Unit)?) {
        controlWorker.execute {
            if (!configDirty) {
                if (onResult != null) main.post { onResult(true) }
                return@execute
            }
            if (applyTorConfigNow()) {
                if (onResult != null) main.post { onResult(true) }
                return@execute
            }
            val active = isStarting() || circuitReady || service != null
            if (active && attempt < CONFIG_RETRY_ATTEMPTS) {
                main.postDelayed({ scheduleConfigRetry(attempt + 1, onResult) }, 1_000L * (attempt + 1))
            } else {
                // Stay configDirty: the next start/bootstrap retry applies it, and
                // configPending keeps signalling that it has not taken effect.
                DebugLog.add("tor", "circuit config not applied (pending)", persist = false)
                if (onResult != null) main.post { onResult(false) }
            }
        }
    }

    /**
     * Writes torrc, which Tor reads at launch (`-f torrc`, TorService.getTorrc). Bridge lines are
     * checked again here. Returns a reason code when the file cannot be written or a line is not a
     * plain IP:port bridge, so Tor does not start.
     */
    private fun writeTorrc(): String? {
        // Relay countries need the GeoIP files. tor-android ships them in its AAR and installs them
        // into filesDir. A failed install is logged and Tor starts without them (relays show "??"), so it never
        // blocks the start.
        val geoip = installGeoIpFiles()
        val text = TorrcBuilder.build(bridgeLines, geoip?.first, geoip?.second) ?: return "bridge_config_failed"
        return try {
            TorService.getTorrc(context).writeText(text)
            null
        } catch (_: Throwable) {
            "torrc_write_failed"
        }
    }

    /**
     * Installs tor-android's geoip and geoip6 files into filesDir when they are missing, and returns
     * their canonical paths. Returns null when they cannot be installed, so the caller leaves the lines out.
     */
    private fun installGeoIpFiles(): Pair<String, String>? {
        return try {
            val v4 = GeoipUtils.getGeoIPFile(context)
            val v6 = GeoipUtils.getGeoIP6File(context)
            if (!v4.isFile || v4.length() == 0L || !v6.isFile || v6.length() == 0L) {
                GeoipUtils.overwriteGeoIPFiles(context)
            }
            if (v4.isFile && v6.isFile) Pair(v4.canonicalPath, v6.canonicalPath) else null
        } catch (t: Throwable) {
            DebugLog.add("tor", "geoip_install_failed ${t.javaClass.simpleName}", persist = false)
            null
        }
    }

    /** Waits until the control connection exists, or this start was superseded, or the wait times out. */
    private fun waitForControl(mysession: Int) {
        val deadline = System.currentTimeMillis() + CONTROL_TIMEOUT_MS
        while (service?.torControlConnection == null) {
            if (mysession != session || System.currentTimeMillis() > deadline) return
            Thread.sleep(300)
        }
    }

    /**
     * New circuit (fix): SIGNAL NEWNYM alone only marks existing
     * circuits dirty — streams keep using them, no new circuit is built until
     * the next request, and the exit shown right after is the old one, so the
     * button looked dead. Now: NEWNYM, explicitly build a fresh general
     * circuit (EXTENDCIRCUIT 0), wait until it is BUILT, then close the old
     * general circuits so new connections and the exit readout use the new
     * one. Runs on controlWorker; the wait is bounded.
     */
    fun newCircuit(onResult: (Boolean, String?) -> Unit) {
        controlWorker.execute {
            val conn = service?.torControlConnection
            var ok = false
            if (conn != null) {
                try {
                    val oldIds = builtGeneralCircuitIds(conn.getInfo("circuit-status") ?: "")
                    conn.signal("NEWNYM")
                    // Build the replacement now instead of waiting for a request.
                    val newId = try {
                        conn.extendCircuit("0", "")?.trim()?.takeIf { it.isNotEmpty() }
                    } catch (_: Throwable) {
                        null
                    }
                    if (newId != null) {
                        val deadline = System.currentTimeMillis() + NEW_CIRCUIT_TIMEOUT_MS
                        var built = false
                        while (!built && System.currentTimeMillis() < deadline) {
                            val status = try {
                                conn.getInfo("circuit-status") ?: ""
                            } catch (_: Throwable) {
                                ""
                            }
                            built = status.lines().any { line ->
                                val parts = line.trim().split(" ")
                                parts.size >= 2 && parts[0] == newId && parts[1] == "BUILT"
                            }
                            if (!built) Thread.sleep(500)
                        }
                        if (built) {
                            // Retire the old circuits so nothing keeps the old exit.
                            for (id in oldIds) {
                                if (id == newId) continue
                                try { conn.closeCircuit(id, false) } catch (_: Throwable) { }
                            }
                            ok = true
                        }
                    }
                    if (!ok) {
                        // NEWNYM alone left the old exit in the readout and
                        // the button looked dead. One more explicit build
                        // attempt; only report success when a fresh circuit
                        // is BUILT (or there was no old circuit to retire).
                        Thread.sleep(2000)
                        val retryId = try {
                            conn.extendCircuit("0", "")?.trim()?.takeIf { it.isNotEmpty() }
                        } catch (_: Throwable) { null }
                        if (retryId != null) {
                            val deadline = System.currentTimeMillis() + NEW_CIRCUIT_TIMEOUT_MS
                            var built = false
                            while (!built && System.currentTimeMillis() < deadline) {
                                val status = try { conn.getInfo("circuit-status") ?: "" } catch (_: Throwable) { "" }
                                built = status.lines().any { line ->
                                    val parts = line.trim().split(" ")
                                    parts.size >= 2 && parts[0] == retryId && parts[1] == "BUILT"
                                }
                                if (!built) Thread.sleep(500)
                            }
                            if (built) {
                                for (id in oldIds) {
                                    if (id == retryId) continue
                                    try { conn.closeCircuit(id, false) } catch (_: Throwable) { }
                                }
                                ok = true
                            }
                        }
                    }
                    DebugLog.add("tor", "[tor] new circuit ok=$ok old=${oldIds.size}", persist = false)
                } catch (_: Throwable) {
                    ok = false
                }
            }
            main.post { onResult(ok, if (ok) null else "newnym_failed") }
        }
    }

    /** IDs of BUILT general-purpose circuits in a circuit-status reply. */
    private fun builtGeneralCircuitIds(status: String): List<String> =
        status.lines().mapNotNull { line ->
            val parts = line.trim().split(" ")
            if (parts.size >= 3 && parts[1] == "BUILT" && line.contains("PURPOSE=GENERAL")) {
                parts[0]
            } else {
                null
            }
        }

    /**
     * Picks the circuit actually carrying streams, not just the newest BUILT
     * one. Tor control "stream-status" lines are "<streamId> <status> <circuitId>
     * <target>"; the last SUCCEEDED stream whose circuit is BUILT with [purpose]
     * wins. Falls back to the newest BUILT circuit, flagged approximate, when no
     * stream is attached (e.g. Tor idle). Runs on controlWorker.
     * Returns the circuit-status line to its approximate flag, or null.
     */
    private fun pickCircuitLine(getInfo: (String) -> String?, purpose: String): Pair<String, Boolean>? {
        val status = getInfo("circuit-status") ?: ""
        val built = LinkedHashMap<String, String>()
        for (line in status.lines()) {
            val parts = line.trim().split(" ")
            if (parts.size >= 3 && parts[1] == "BUILT" && line.contains(purpose)) built[parts[0]] = line
        }
        if (built.isEmpty()) return null
        val streams = try { getInfo("stream-status") ?: "" } catch (_: Throwable) { "" }
        var streamed: String? = null
        for (line in streams.lines()) {
            val parts = line.trim().split(" ")
            if (parts.size >= 3 && parts[1] == "SUCCEEDED") built[parts[2]]?.let { streamed = it }
        }
        return if (streamed != null) streamed!! to false else built.values.last() to true
    }

    /** Relay maps for a circuit path, in order. Runs on controlWorker. */
    private fun relayMaps(getInfo: (String) -> String?, line: String): List<Map<String, Any?>> {
        val fingerprints = (line.trim().split(" ").getOrNull(2)?.split(",") ?: emptyList())
            .map { hop -> hop.removePrefix("$").substringBefore("~").substringBefore("=") }
            .filter { Regex("^[0-9A-Fa-f]{40}$").matches(it) }
        return fingerprints.mapIndexed { index, fp ->
            val desc = try { getInfo("ns/id/$fp") ?: "" } catch (_: Throwable) { "" }
            // The IP is token 6 of the "r" line. See TorRelayIp.
            val nick = TorRelayIp.nicknameFromRouterStatus(desc)
            val ip = TorRelayIp.fromRouterStatus(desc)
            val country = if (ip.isNotEmpty()) {
                try { getInfo("ip-to-country/$ip")?.trim()?.takeIf { it.length == 2 } ?: "??" } catch (_: Throwable) { "??" }
            } else "??"
            mapOf(
                "position" to index + 1,
                "nick" to nick,
                "ip" to ip,
                "country" to country.lowercase(),
            )
        }
    }

    /**
     * 15.3 onion circuit view. Reads the onion-service circuit carrying streams
     * (client rendezvous, three relays;) from the Tor control connection and
     * looks up each relay's IP and country. Onion circuits have no exit relay, so
     * none is reported. `approximate` is true when no stream was attached and the
     * newest built circuit is shown instead. Delivered on the main thread.
     */
    fun onionCircuit(onResult: (Map<String, Any?>) -> Unit) {
        controlWorker.execute {
            val payload: Map<String, Any?> = try {
                val conn = service?.torControlConnection
                if (conn == null) {
                    mapOf("ok" to false, "reason" to "tor_not_ready", "relays" to emptyList<Map<String, Any?>>())
                } else {
                    val picked = pickCircuitLine({ conn.getInfo(it) }, "PURPOSE=HS_CLIENT_REND")
                    if (picked == null) {
                        mapOf("ok" to true, "reason" to "no_onion_circuit", "relays" to emptyList<Map<String, Any?>>())
                    } else {
                        mapOf(
                            "ok" to true, "reason" to null,
                            "relays" to relayMaps({ conn.getInfo(it) }, picked.first),
                            "approximate" to picked.second,
                        )
                    }
                }
            } catch (_: Throwable) {
                mapOf("ok" to false, "reason" to "control_failed", "relays" to emptyList<Map<String, Any?>>())
            }
            main.post { onResult(payload) }
        }
    }

    /**
     * Relays of the standard (general purpose) circuit carrying streams, in
     * path order: guard, middle, exit. The exit is the last relay, so the top-level
     * nick, ip and country stay the exit's. `approximate` is true when no
     * stream was attached and the newest built circuit is shown instead. Each
     * relay's IP and country come from the local Tor control connection only, so no
     * request leaves the phone. Delivered on the main thread. `hops`
     * added for the Tor Home route card.
     */
    fun exitCircuit(onResult: (Map<String, Any?>) -> Unit) {
        controlWorker.execute {
            val payload: Map<String, Any?> = try {
                val conn = service?.torControlConnection
                if (conn == null) {
                    mapOf("ok" to false, "reason" to "tor_not_ready", "hops" to emptyList<Map<String, Any?>>())
                } else {
                    val picked = pickCircuitLine({ conn.getInfo(it) }, "PURPOSE=GENERAL")
                    val hops = if (picked == null) emptyList() else relayMaps({ conn.getInfo(it) }, picked.first)
                    if (picked == null || hops.isEmpty()) {
                        mapOf("ok" to false, "reason" to "no_circuit", "hops" to emptyList<Map<String, Any?>>())
                    } else {
                        val exit = hops.last()
                        mapOf(
                            "ok" to true,
                            "reason" to null,
                            "nick" to exit["nick"],
                            "ip" to exit["ip"],
                            "country" to exit["country"],
                            "hops" to hops,
                            "approximate" to picked.second,
                        )
                    }
                }
            } catch (_: Throwable) {
                mapOf("ok" to false, "reason" to "control_failed", "hops" to emptyList<Map<String, Any?>>())
            }
            main.post { onResult(payload) }
        }
    }

    /** Tor's bootstrap progress and summary from the control connection. Null if unavailable. */
    private fun bootstrapInfo(): Pair<Int, String?>? {
        return try {
            val info = controlCall { service?.torControlConnection?.getInfo("status/bootstrap-phase") }
            if (info == null) {
                null
            } else {
                val pct = Regex("PROGRESS=(\\d+)").find(info)?.groupValues?.get(1)?.toInt()
                if (pct == null) {
                    null
                } else {
                    val text = Regex("SUMMARY=\"([^\"]*)\"").find(info)?.groupValues?.get(1)
                    pct to text
                }
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun applyProxy(port: Int, onDone: (Boolean, String?) -> Unit) {
        // GeckoView sends each Tor tab through this SOCKS port (TorRouteExtension). Tor tabs fail closed
        // until it is set, so nothing leaves without Tor. The WebView ProxyController was removed.
        // proxyActive and success are only asserted once the extension
        // acknowledges the port; on ack timeout this fails and the caller tears
        // Tor down, so tabs never load into an unacknowledged route.
        proxyActive = false
        TorRouteExtension.setSocksPort(port) { acked ->
            if (acked) proxyActive = true
            onDone(acked, if (acked) null else "route_not_acknowledged")
        }
    }

    private fun clearProxy(onDone: () -> Unit) {
        proxyApplied = false
        proxyActive = false
        TorRouteExtension.setSocksPort(0)
        onDone()
    }

    private fun registerReceiver() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(TorService.ACTION_STATUS)
            addAction(TorService.ACTION_ERROR)
        }
        ContextCompat.registerReceiver(context, statusReceiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        receiverRegistered = true
    }

    /** Completes every waiting start callback, once each, on the main thread, and ends the start. */
    private fun resolve(ok: Boolean, reason: String?) {
        val callbacks = synchronized(this) {
            starting = false
            pendingResults.toList().also { pendingResults.clear() }
        }
        for (cb in callbacks) {
            main.post { cb(if (ok) mapOf("ok" to true) else mapOf("ok" to false, "reason" to reason)) }
        }
    }

    /**
     * A status error. During a start it ends the start. after connect it
     * tears Tor down (proxy cleared, service stopped and unbound) before reporting
     * the error, so status, routing and native SOCKS use cannot disagree. A stale
     * error while Tor is fully off (e.g. caused by an intentional stop) is ignored.
     */
    private fun fail(reason: String) {
        if (isStarting()) {
            failStart(reason)
            return
        }
        val wasActive = proxyApplied || routeRecovering || circuitReady || status.running || service != null
        if (!wasActive) return
        if (reason == "route_not_acknowledged" && service != null) {
            // Same keep-alive as failStart: never destroy/restart the native
            // tor daemon over a route ack loss; Retry re-acknowledges.
            proxyApplied = false
            proxyActive = false
            TorRouteExtension.setSocksPort(0)
            emit("error", status.bootstrapPercent, reason)
            return
        }
        teardown(emitOff = false)
        emit("error", 0, reason)
    }

    /**
     * A start that failed. Every waiter gets the reason, then the Tor service is stopped and unbound
     * so it does not keep running with no caller.
     */
    private fun failStart(reason: String) {
        val bootstrap = status.bootstrapPercent
        if (reason == "route_not_acknowledged" && service != null) {
            // (Revyl release): Tor itself connected; only the
            // extension route ack timed out (cold Gecko runtime). Stopping
            // TorService here frees the native config while tor threads are
            // still running, and the Retry restart then aborts in
            // tor_cond_wait (destroyed mutex). Keep the daemon + binding
            // alive, route stays cleared (fail-closed), and Retry reuses
            // this session: start() re-applies the proxy once acked.
            proxyApplied = false
            proxyActive = false
            TorRouteExtension.setSocksPort(0)
            emit("error", bootstrap, reason)
            resolve(false, reason)
            return
        }
        teardown(emitOff = false)
        emit("error", bootstrap, reason)
        resolve(false, reason)
    }

    companion object {
        private const val BOOTSTRAP_TIMEOUT_MS = 120_000L
        private const val CONTROL_TIMEOUT_MS = 30_000L
        private const val CONTROL_CALL_TIMEOUT_MS = 5_000L
        private const val STOP_SUPPRESS_MS = 10_000L
        private const val BRIDGE_RESTART_GRACE_MS = 5_000L
        private const val CONFIG_RETRY_ATTEMPTS = 5
        private const val NEW_CIRCUIT_TIMEOUT_MS = 20_000L

        /** True only while Tor's SOCKS port is routed to the tabs. Onion tabs check this. */
        @Volatile
        @JvmStatic
        var proxyActive: Boolean = false

        /** The manager MainActivity uses, so the Burn service can stop the same Tor. */
        @Volatile
        @JvmStatic
        var live: TorProxyManager? = null

        /** Tor MaxCircuitDirtiness in seconds. Default 60. */
        @Volatile
        @JvmStatic
        var circuitDirtinessSeconds: Int = 60
    }
}
