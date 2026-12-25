package org.oxide.browser

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec
import org.json.JSONObject

/**
 * Same-Wi-Fi sync transport. No server and no account.
 * - Both devices derive the same AES key and the same service tag from the chain's 24-word phrase.
 * - A device advertises "oxide-<tag>" over mDNS (NsdManager) and listens on a random TCP port.
 * - Devices that see the same tag connect and prove possession of the phrase key to each
 * other (mutual challenge-response) BEFORE either sends its payload; then they swap one
 * AES-256-GCM payload each way, bound to that connection's challenges, and close.
 * - A device without the phrase cannot read or forge traffic (the GCM tag fails), cannot
 * harvest a payload frame by merely connecting, and cannot replay a captured frame into
 * a later round or to another device: the challenges are fresh per connection.
 * - Wire format v3: peers running the old single-frame protocol cannot sync with this
 * build (their first frame is not a v3 hello, and ours is not a payload). Both devices
 * must be updated; there is deliberately no downgrade path, as one would restore the
 * capture-and-replay hole.
 * - Runs only when the user taps Sync now. Nothing runs in the background.
 * Results are returned to Dart as {ok, peers, payloads}. Dart does the merge.
 */
class SyncTransport(private val ctx: Context, private val phrase: String) {
    companion object {
        private const val SERVICE_TYPE = "_oxidesync._tcp."
        private const val ITERATIONS = 100_000
        private const val MAX_FRAME = 4 * 1024 * 1024
        private const val SOCKET_TIMEOUT_MS = 15_000
        private const val CONNECT_TIMEOUT_MS = 5_000
        private const val REPLAY_WINDOW_MS = 300_000L
        private val SYNC_AAD = "oxide-sync-v3".toByteArray(Charsets.UTF_8)
        // Bounds for one round: legitimate chains are a handful of devices, each
        // payload at most MAX_FRAME. Anything past these caps is dropped, not buffered.
        private const val MAX_RECEIVED = 8
        private const val MAX_RECEIVED_CHARS = 16 * 1024 * 1024
        private const val MAX_EXCHANGES = 32
        /** Unauthenticated connections are budgeted separately, per source,
         *  so they cannot starve a legitimate peer of the exchange budget. */
        private const val MAX_CONNECTIONS = 256
        private const val MAX_PER_SOURCE = 8
        private const val TAG_EPOCH_MS = 6L * 60 * 60 * 1000
        private const val MAX_HELLO_FRAME = 1024
        private const val MAX_AUTH_FRAME = 4096
        private const val MAX_SEEN_NONCES = 1024

        /**
         * Frame id (run id + IV) to frame time, shared by every round in this process
         * ( it used to be per-instance, so it reset each round). Defence in depth
         * behind the per-connection challenge binding, which is what stops replay after
         * a process restart or to a device that never saw the original frame.
         */
        private val seenNonces = java.util.concurrent.ConcurrentHashMap<String, Long>()
    }

    /** Mutable state shared by the exchanges of one round. */
    private class RoundState {
        val received = ArrayList<String>()
        var receivedChars = 0 // guarded by synchronized(received)
        val exchanged = AtomicInteger(0)
        val attempts = AtomicInteger(0)
        val authenticated = AtomicInteger(0)
        val perSource = java.util.concurrent.ConcurrentHashMap<String, AtomicInteger>()
        fun admitSource(address: String?): Boolean {
            if (attempts.incrementAndGet() > MAX_CONNECTIONS) return false
            val count = perSource.getOrPut(address ?: "?") { AtomicInteger(0) }
            return count.incrementAndGet() <= MAX_PER_SOURCE
        }
        val openSockets: MutableSet<Socket> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    }

    private val main = Handler(Looper.getMainLooper())

    /** Peers that connected but did not authenticate (wrong phrase, or a bad frame). Count only. */
    private val rejected = AtomicInteger(0)

    /** A random id for this run. Our own advertisement carries it, so we can skip ourselves. */
    private val runId: String = ByteArray(8).also { SecureRandom().nextBytes(it) }.joinToString("") { "%02x".format(it) }

    /** Runs one sync round for [seconds] and calls [onDone] on the main thread. */
    fun run(seconds: Int, payload: String, onDone: (Map<String, Any?>) -> Unit) {
        Thread {
            val result = try {
                execute(seconds, payload)
            } catch (e: Exception) {
                mapOf("ok" to false, "reason" to "transport_failed")
            }
            main.post { onDone(result) }
        }.start()
    }

    private fun execute(seconds: Int, payload: String): Map<String, Any?> {
        val key = deriveKey()
        val pool = ThreadPoolExecutor(4, 8, 30L, TimeUnit.SECONDS, LinkedBlockingQueue(16))
        val server = ServerSocket(0)
        val nsd = ctx.getSystemService(Context.NSD_SERVICE) as NsdManager
        val state = RoundState()
        try {
            // Rotating tag: derived with a coarse 6h epoch so the mDNS
            // name is not a permanent chain identifier across networks.
            // Discovery accepts the adjacent epochs for clock skew.
            val epoch = System.currentTimeMillis() / TAG_EPOCH_MS
            val svcName = "oxide-" + tagOf(key, epoch)
            val acceptedNames = listOf(epoch - 1, epoch, epoch + 1)
                .map { "oxide-" + tagOf(key, it) }
            val stop = AtomicBoolean(false)
            val port = server.localPort
            val ownHosts = localHosts()

            val acceptor = Thread {
                while (!stop.get()) {
                    try {
                        val s = server.accept()
                        // Per-source + total connection caps; unauthenticated
                        // attempts do not consume the authenticated budget.
                        if (!isLocalAddress(s.inetAddress) ||
                            !state.admitSource(s.inetAddress?.hostAddress)
                        ) {
                            runCatching { s.close() }
                            continue
                        }
                        // Each exchange owns a copy of the key and zeroes it when done, so
                        // the master key can be wiped without corrupting running workers.
                        val keyCopy = key.copyOf()
                        try {
                            pool.execute { exchange(s, payload, keyCopy, state) }
                        } catch (e: java.util.concurrent.RejectedExecutionException) {
                            // The pool refused the connection. Close the accepted socket, do not leak it.
                            keyCopy.fill(0)
                            runCatching { s.close() }
                        }
                    } catch (e: Exception) {
                        break
                    }
                }
            }
            acceptor.start()

            val nsdOk = AtomicBoolean(true)
            val registration = object : NsdManager.RegistrationListener {
                override fun onServiceRegistered(info: NsdServiceInfo) {}
                override fun onRegistrationFailed(info: NsdServiceInfo, code: Int) {}
                override fun onServiceUnregistered(info: NsdServiceInfo) {}
                override fun onUnregistrationFailed(info: NsdServiceInfo, code: Int) {}
            }
            val seen = HashSet<String>()
            val discovery = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(serviceType: String) {}
                override fun onDiscoveryStopped(serviceType: String) {}
                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { nsdOk.set(false) }
                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
                override fun onServiceLost(service: NsdServiceInfo) {}
                override fun onServiceFound(service: NsdServiceInfo) {
                    if (acceptedNames.none { service.serviceName.startsWith(it) }) return
                    // Resolve on the main thread: NsdManager delivers its callbacks there.
                    main.post {
                        // A platform error on resolve is ignored for this one peer, never thrown.
                        try { nsd.resolveService(service, object : NsdManager.ResolveListener {
                            override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                            override fun onServiceResolved(info: NsdServiceInfo) {
                                // Skip our own advertisement by its run id, then by address and port.
                                val id = info.attributes["id"]?.toString(Charsets.UTF_8)
                                if (id == runId) return
                                val host = info.host ?: return
                                // Same-Wi-Fi only: never connect to a
                                // public/multicast address an advertisement
                                // claims.
                                if (!isLocalAddress(host)) return
                                val address = host.hostAddress ?: return
                                if (info.port == port && (host.isLoopbackAddress || ownHosts.contains(address))) return
                                val target = "$address:${info.port}"
                                val fresh = synchronized(seen) { seen.add(target) }
                                if (!fresh) return
                                if (!state.admitSource(address)) return
                                val portNumber = info.port
                                val keyCopy = key.copyOf()
                                try {
                                    pool.execute { connect(address, portNumber, payload, keyCopy, state) }
                                } catch (e: java.util.concurrent.RejectedExecutionException) {
                                    // The round is ending. Nothing to connect to now.
                                    keyCopy.fill(0)
                                }
                            }
                        }) } catch (e: Exception) {
                            // NSD refused the resolve. This peer is skipped.
                        }
                    }
                }
            }

            main.post {
                // Each NSD call is guarded. A platform error ends the discovery, it does not crash the app.
                try {
                    val info = NsdServiceInfo().apply {
                        serviceName = svcName
                        serviceType = SERVICE_TYPE
                        setPort(port)
                        setAttribute("id", runId)
                    }
                    nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, registration)
                    nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discovery)
                } catch (e: Exception) {
                    nsdOk.set(false)
                }
            }

            Thread.sleep(seconds.coerceIn(3, 60) * 1000L)
            stop.set(true)
            main.post {
                runCatching { nsd.stopServiceDiscovery(discovery) }
                runCatching { nsd.unregisterService(registration) }
            }
            // The reply says how many peers authenticated and how many did not.
            runCatching { server.close() }
            pool.shutdown()
            if (!pool.awaitTermination(SOCKET_TIMEOUT_MS.toLong(), TimeUnit.MILLISECONDS)) {
                // Workers are stuck (e.g. a peer that stopped reading). Closing
                // their sockets unblocks reads and writes; only then give up on them.
                state.openSockets.forEach { runCatching { it.close() } }
                pool.awaitTermination(5, TimeUnit.SECONDS)
            }

            val copies = synchronized(state.received) { state.received.toList() }
            return mapOf(
                "ok" to true,
                "peers" to state.exchanged.get(),
                "peersRejected" to rejected.get(),
                "discovery" to (if (nsdOk.get()) "ok" else "failed"),
                "payloads" to copies,
            )
        } finally {
            runCatching { server.close() }
            if (!pool.isTerminated) {
                // Unblock any worker still in socket I/O, then interrupt. Workers hold
                // their own key copies, so wiping the master key here cannot corrupt an
                // exchange that is still finishing.
                state.openSockets.forEach { runCatching { it.close() } }
                pool.shutdownNow()
            }
            key.fill(0)
        }
    }

    private fun localHosts(): Set<String> = try {
        java.net.NetworkInterface.getNetworkInterfaces().toList()
            .flatMap { it.inetAddresses.toList() }
            .mapNotNull { it.hostAddress }
            .toSet()
    } catch (e: Exception) {
        emptySet()
    }

    /** [keyCopy] is owned by this exchange and zeroed when it ends. */
    private fun connect(host: String, port: Int, payload: String, keyCopy: ByteArray, state: RoundState) {
        var handedOff = false
        try {
            val s = Socket()
            s.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS)
            handedOff = true
            exchange(s, payload, keyCopy, state)
        } catch (e: Exception) {
            // Peer went away or is not ours. Nothing to do.
            if (!handedOff) keyCopy.fill(0)
        }
    }

    /**
     * One authenticated exchange. Three phases, each written and read at the same
     * time so neither side can deadlock the other:
     * 1. hello: each side sends a fresh random challenge (plaintext; it is not a secret).
     * 2. auth: each side returns an encrypted proof bound to the peer's challenge. A peer
     * without the phrase fails here and never receives a payload.
     * 3. payload: the sync data, encrypted and bound to both challenges, so a captured
     * frame cannot be replayed in another connection, round, or to another device.
     */
    private fun exchange(s: Socket, payload: String, keyCopy: ByteArray, state: RoundState) {
        state.openSockets.add(s)
        try {
            s.use { sock ->
                try {
                    sock.soTimeout = SOCKET_TIMEOUT_MS
                    val inp = DataInputStream(sock.getInputStream())
                    val out = DataOutputStream(sock.getOutputStream())
                    val ownChal = ByteArray(16).also { SecureRandom().nextBytes(it) }
                        .joinToString("") { "%02x".format(it) }
                    val hello = JSONObject().put("v", 3).put("chal", ownChal)
                        .toString().toByteArray(Charsets.UTF_8)
                    val peerHello = phase(sock, inp, out, hello, MAX_HELLO_FRAME) ?: return
                    val peerChal = try {
                        val json = JSONObject(String(peerHello, Charsets.UTF_8))
                        if (json.optInt("v") != 3) return
                        json.optString("chal")
                    } catch (e: Exception) {
                        return
                    }
                    if (peerChal.length != 32 || peerChal == ownChal ||
                        !peerChal.all { it in '0'..'9' || it in 'a'..'f' }
                    ) return
                    val auth = encrypt("", keyCopy, "auth", peerChal, ownChal)
                    val peerAuth = phase(sock, inp, out, auth, MAX_AUTH_FRAME) ?: return
                    if (decrypt(peerAuth, keyCopy, "auth", ownChal, peerChal) == null) {
                        rejected.incrementAndGet() // a peer that cannot prove the phrase
                        return
                    }
                    if (state.authenticated.incrementAndGet() > MAX_EXCHANGES) return
                    val outgoing = encrypt(payload, keyCopy, "data", peerChal, ownChal)
                    val frame = phase(sock, inp, out, outgoing, MAX_FRAME) ?: return
                    val text = decrypt(frame, keyCopy, "data", ownChal, peerChal)
                    if (text == null) {
                        rejected.incrementAndGet() // A peer that cannot be authenticated
                        return
                    }
                    // Cap the round's total received payloads. Excess authenticated
                    // payloads are dropped rather than buffered without bound.
                    val added = synchronized(state.received) {
                        if (state.received.size >= MAX_RECEIVED ||
                            state.receivedChars + text.length > MAX_RECEIVED_CHARS
                        ) {
                            false
                        } else {
                            state.received.add(text)
                            state.receivedChars += text.length
                            true
                        }
                    }
                    if (added) state.exchanged.incrementAndGet()
                } catch (e: Exception) {
                    // Bad or interrupted exchange: skip this peer. Only a decrypt failure counts as a rejected peer.
                }
            }
        } finally {
            state.openSockets.remove(s)
            keyCopy.fill(0)
        }
    }

    /**
     * Writes one length-prefixed frame while reading the peer's frame for the same phase.
     * The whole phase has one deadline: a slow-drip or non-reading peer cannot
     * pin the thread past it. On timeout the socket is closed, which unblocks the writer;
     * the writer is a daemon so it can never hold the process open. Returns null on any
     * failure, after which the exchange is over.
     */
    private fun phase(
        sock: Socket,
        inp: DataInputStream,
        out: DataOutputStream,
        outgoing: ByteArray,
        maxFrame: Int
    ): ByteArray? {
        val deadline = System.currentTimeMillis() + SOCKET_TIMEOUT_MS
        val writer = Thread {
            try {
                out.writeInt(outgoing.size)
                out.write(outgoing)
                out.flush()
            } catch (e: Exception) {
                // Reader below will fail too, or the socket was closed to unblock us.
            }
        }
        writer.isDaemon = true
        writer.start()
        var frame: ByteArray? = null
        try {
            val len = readIntBefore(inp, sock, deadline)
            if (len in 1..maxFrame) {
                val buf = ByteArrayOutputStream(minOf(len, 65536))
                val chunk = ByteArray(16 * 1024)
                var remaining = len
                while (remaining > 0) {
                    sock.soTimeout = remainingMs(deadline)
                    val n = inp.read(chunk, 0, minOf(chunk.size, remaining))
                    if (n < 0) throw java.io.EOFException()
                    buf.write(chunk, 0, n)
                    remaining -= n
                }
                frame = buf.toByteArray()
            }
        } catch (e: Exception) {
            frame = null
        }
        if (frame == null) {
            // Unblock a writer stuck on a peer that is not reading.
            runCatching { sock.close() }
            writer.join(1_000)
            return null
        }
        writer.join((deadline - System.currentTimeMillis()).coerceIn(1, SOCKET_TIMEOUT_MS.toLong()))
        if (writer.isAlive) {
            // We have the peer's frame but ours was not fully written in time; closing
            // ends the exchange rather than hanging on join() forever.
            runCatching { sock.close() }
            writer.join(1_000)
            return null
        }
        return frame
    }

    private fun remainingMs(deadline: Long): Int {
        val left = deadline - System.currentTimeMillis()
        if (left <= 0) throw java.net.SocketTimeoutException("sync phase deadline")
        return left.coerceAtMost(SOCKET_TIMEOUT_MS.toLong()).toInt()
    }

    private fun readIntBefore(inp: DataInputStream, sock: Socket, deadline: Long): Int {
        val bytes = ByteArray(4)
        var got = 0
        while (got < 4) {
            sock.soTimeout = remainingMs(deadline)
            val n = inp.read(bytes, got, 4 - got)
            if (n < 0) throw java.io.EOFException()
            got += n
        }
        return java.nio.ByteBuffer.wrap(bytes).int
    }

    private fun deriveKey(): ByteArray {
        val normal = phrase.trim().split(Regex("\\s+")).joinToString(" ").lowercase()
        val chars = normal.toCharArray()
        val spec = PBEKeySpec(chars, "oxide-sync-v1".toByteArray(Charsets.UTF_8), ITERATIONS, 256)
        return try {
            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
            chars.fill('\u0000')
        }
    }

    private fun tagOf(key: ByteArray, epoch: Long): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(key + "tag:$epoch".toByteArray(Charsets.UTF_8))
        return digest.take(8).joinToString("") { "%02x".format(it) }
    }

    /** Private, link-local, or loopback only (same-Wi-Fi sync). */
    private fun isLocalAddress(address: java.net.InetAddress?): Boolean =
        address != null && (address.isSiteLocalAddress || address.isLinkLocalAddress ||
            address.isLoopbackAddress) && !address.isMulticastAddress

    private fun encrypt(text: String, key: ByteArray, kind: String, peerChal: String, ownChal: String): ByteArray {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        cipher.updateAAD(SYNC_AAD)
        val envelope = JSONObject()
            .put("rid", runId)
            .put("ts", System.currentTimeMillis())
            .put("kind", kind)
            .put("chal", peerChal)
            .put("peer", ownChal)
            .put("data", text)
            .toString()
            .toByteArray(Charsets.UTF_8)
        return try {
            iv + cipher.doFinal(envelope)
        } finally {
            envelope.fill(0)
        }
    }

    /**
     * Decrypts and authenticates one frame for this connection: right kind, bound to our
     * challenge and to the peer challenge from its hello, fresh timestamp, and not a frame
     * seen before in this process.
     */
    private fun decrypt(frame: ByteArray, key: ByteArray, kind: String, ownChal: String, peerChal: String): String? {
        if (frame.size < 13) return null
        return try {
            val iv = frame.copyOfRange(0, 12)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
            cipher.updateAAD(SYNC_AAD)
            val plain = cipher.doFinal(frame.copyOfRange(12, frame.size))
            val json = try {
                JSONObject(String(plain, Charsets.UTF_8))
            } finally {
                plain.fill(0)
            }
            val rid = json.optString("rid")
            val ts = json.optLong("ts", 0L)
            if (rid.isEmpty() || rid == runId) return null
            if (json.optString("kind") != kind) return null
            if (json.optString("chal") != ownChal || json.optString("peer") != peerChal) return null
            if (kotlin.math.abs(System.currentTimeMillis() - ts) > REPLAY_WINDOW_MS) return null
            val ivTag = rid + ":" + iv.joinToString("") { "%02x".format(it) }
            synchronized(seenNonces) {
                val now = System.currentTimeMillis()
                seenNonces.entries.removeIf { now - it.value > REPLAY_WINDOW_MS }
                if (seenNonces.containsKey(ivTag)) return null
                if (seenNonces.size >= MAX_SEEN_NONCES) {
                    // Only authenticated frames reach here; evict the oldest rather than
                    // rejecting a legitimate peer. Challenge binding still blocks replay.
                    seenNonces.entries.minByOrNull { it.value }?.let { seenNonces.remove(it.key) }
                }
                seenNonces[ivTag] = ts
            }
            if (json.has("data")) json.getString("data") else null
        } catch (e: Exception) {
            null
        }
    }
}
