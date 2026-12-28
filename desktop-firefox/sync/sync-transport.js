// Oxide Sync transport — the pairing protocol over an already-open
// data channel (WebRTC in the browser, a fake channel in Node tests).
//
// Order of operations is the security story:
//   1. hello: device name + ephemeral ECDH public key. No user data.
//   2. Both users compare the 6-digit SAS and confirm on their own
//      device. Payload/request frames are refused (sent AND accepted)
//      until BOTH sides have confirmed. A "doesn't match" aborts.
//   3. Payloads move as AES-GCM ciphertext under the ECDH session key
//      (bound to both DTLS fingerprints), chunked with per-chunk acks,
//      a bounded in-flight window, retransmit of unacked chunks, and
//      resume: the receiver can ask for exactly the chunks it missed.
//      Either side can abort; partial transfers are discarded.
// Passwords, private/Tor tabs: stripped by Core.sanitizePayload on
// collect and again on apply — they are never put on the wire.
"use strict";
const OxideSyncTransport = (() => {
  const CHUNK = 12000;          // chars of base64 ciphertext per frame
  const WINDOW = 8;             // unacked chunks in flight
  const MAX_CHUNKS = 1024;      // ~12 MB of base64, above payload cap
  const MAX_FRAME = 32768;
  const ACK_TIMEOUT_MS = 4000;
  const MAX_RETRIES = 5;

  let counter = 0;
  const newId = () => "t" + (++counter).toString(36) + "-" +
    [...crypto.getRandomValues(new Uint8Array(9))]
      .map((b) => b.toString(36).padStart(2, "0")).join("");
  const validId = (id) => typeof id === "string" &&
    /^[A-Za-z0-9-]{3,64}$/.test(id);

  // channel: { send(string), close(), readyState, onmessage, onclose }
  // collect(): -> payload object; apply(payload): -> report object.
  function createSession(opts) {
    const Core = opts.core;
    const channel = opts.channel;
    const onEvent = opts.onEvent || (() => {});
    const session = {
      state: "handshake", // handshake|awaiting-sas|ready|syncing|aborted|closed
      peerName: null, sas: null,
      localConfirmed: false, remoteConfirmed: false,
      lastReport: null, lastError: null, progress: null,
    };
    let keypair = null, sessionKey = null, keypairPromise = null;
    // Hello can arrive before our own start() finished generating the
    // keypair (both sides start on channel-open): wait for it.
    const ensureKeypair = () => {
      if (!keypairPromise)
        keypairPromise = Core.newPairingKeypair()
          .then((kp) => { keypair = kp; return kp; });
      return keypairPromise;
    };
    const incoming = new Map(); // id -> {total, parts, got, kind}
    const completed = new Set(); // replay guard for sealed transfers
    let helloSeen = false;
    const outgoing = new Map(); // id -> {frames, acked:Set, resolve, reject, timer, retries}
    let closed = false;

    const emit = () => onEvent({ ...session });
    const send = (obj) => {
      if (closed) throw new Error("Pairing is closed.");
      channel.send(JSON.stringify(obj));
    };
    const ready = () => session.localConfirmed && session.remoteConfirmed &&
      !!sessionKey && !closed;

    function fail(message) {
      session.lastError = message;
      emit();
    }
    function abort(reason, notifyPeer = true) {
      if (closed) return;
      session.state = "aborted";
      session.lastError = reason;
      incoming.clear();
      for (const [, out] of outgoing) {
        clearTimeout(out.timer);
        out.reject(new Error(reason));
      }
      outgoing.clear();
      if (notifyPeer) { try { send({ t: "abort", reason }); } catch { /* */ } }
      closed = true;
      try { channel.close(); } catch { /* */ }
      emit();
    }

    async function start() {
      keypair = await ensureKeypair();
      session.sas = await Core.sasCode(opts.localSdp, opts.remoteSdp);
      session.state = "awaiting-sas";
      send({ t: "hello", v: 2, deviceName: opts.deviceName,
        pub: keypair.publicKeyB64 });
      emit();
      return session;
    }

    // The user compared the 6-digit code. matches=false aborts before
    // any payload frame exists — that is the whole point of the SAS.
    function confirmSas(matches) {
      if (closed) throw new Error("Pairing is closed.");
      if (!matches) {
        abort("The 6-digit codes did not match, so pairing was stopped. " +
          "Nothing was synced. Pair again and check the code on both devices.");
        return session;
      }
      session.localConfirmed = true;
      send({ t: "sas-ok" });
      if (session.remoteConfirmed) session.state = "ready";
      emit();
      return session;
    }

    async function sendSealed(kind, obj) {
      if (!ready())
        throw new Error("Confirm the 6-digit code matches on both devices " +
          "before syncing.");
      const id = newId();
      const sealed = await Core.sealWithSessionKey(sessionKey,
        { kind, body: obj }, id);
      const blob = JSON.stringify(sealed);
      const total = Math.ceil(blob.length / CHUNK);
      if (total > MAX_CHUNKS)
        throw new Error("That sync payload is too large to move safely.");
      const frames = [];
      for (let i = 0; i < total; i++)
        frames.push({ t: "chunk", id, i, total,
          data: blob.slice(i * CHUNK, (i + 1) * CHUNK) });
      session.state = "syncing";
      session.progress = { id, sent: 0, total };
      emit();
      return new Promise((resolve, reject) => {
        const out = { frames, acked: new Set(), resolve, reject,
          retries: 0, timer: null };
        outgoing.set(id, out);
        pump(id);
        armTimer(id);
      });
    }
    function pump(id) {
      const out = outgoing.get(id);
      if (!out || closed) return;
      let inFlight = 0;
      for (let i = 0; i < out.frames.length; i++) {
        if (out.acked.has(i)) continue;
        if (inFlight >= WINDOW) break;
        // Only send chunks not yet sent, or all unacked on a retry pump.
        if (out.sent && out.sent.has(i) && !out.resend) { inFlight++; continue; }
        send(out.frames[i]);
        (out.sent = out.sent || new Set()).add(i);
        inFlight++;
      }
      out.resend = false;
    }
    function armTimer(id) {
      const out = outgoing.get(id);
      if (!out) return;
      clearTimeout(out.timer);
      out.timer = setTimeout(() => {
        const cur = outgoing.get(id);
        if (!cur || closed) return;
        if (++cur.retries > MAX_RETRIES) {
          outgoing.delete(id);
          cur.reject(new Error("The other device stopped answering " +
            "during sync. Nothing was half-applied — pair and try again."));
          fail("Sync timed out waiting for the other device.");
          return;
        }
        // Resume: ask the receiver which chunks it actually has, then
        // resend only the missing ones (handled in onResume / pump).
        try { send({ t: "resume-query", id }); } catch { /* */ }
        cur.resend = true;
        pump(id);
        armTimer(id);
      }, opts.ackTimeoutMs || ACK_TIMEOUT_MS);
    }
    function onAck(id, i) {
      const out = outgoing.get(id);
      if (!out) return;
      if (i >= 0) out.acked.add(i);
      session.progress = { id, sent: out.acked.size, total: out.frames.length };
      emit();
      if (out.acked.size >= out.frames.length) {
        clearTimeout(out.timer);
        outgoing.delete(id);
        if (session.state === "syncing") session.state = "ready";
        session.progress = null;
        emit();
        out.resolve({ chunks: out.frames.length });
      } else {
        pump(id);
      }
    }

    async function onComplete(id, blob) {
      let sealed;
      try { sealed = JSON.parse(blob); }
      catch { fail("Sync data from the other device was damaged. Nothing was applied."); return; }
      let msg;
      try { msg = await Core.openWithSessionKey(sessionKey, sealed, id); }
      catch (e) {
        fail(e.message);
        try { send({ t: "error", id, error: "unverifiable" }); } catch { /* */ }
        return;
      }
      if (msg.kind === "payload") {
        const clean = Core.sanitizePayload(msg.body);
        const report = await opts.apply(clean);
        session.lastReport = { ...(session.lastReport || {}), received: report, at: Date.now() };
        emit();
        await sendSealed("applied", report).catch((e) => fail(e.message));
        if (opts.onApplied) opts.onApplied(report, session.peerName);
      } else if (msg.kind === "request") {
        const payload = Core.sanitizePayload(await opts.collect());
        await sendSealed("payload", payload).catch((e) => fail(e.message));
      } else if (msg.kind === "applied") {
        session.lastReport = { ...(session.lastReport || {}), sent: msg.body, at: Date.now() };
        emit();
        if (opts.onApplied) opts.onApplied(msg.body, session.peerName);
      }
    }

    async function onMessage(raw) {
      if (closed) return;
      if (typeof raw !== "string" || raw.length > MAX_FRAME) return;
      let msg; try { msg = JSON.parse(raw); } catch { return; }
      try {
        switch (msg.t) {
          case "hello": {
            if (helloSeen)
              return abort("The other device tried to restart pairing " +
                "mid-session, so pairing was stopped. Pair again.");
            if (msg.v !== 2 || typeof msg.pub !== "string" ||
                msg.pub.length > 512)
              return abort("The other device is running an incompatible " +
                "Oxide sync version. Update Oxide on both devices.");
            helloSeen = true;
            session.peerName = String(msg.deviceName || "Other device").slice(0, 40);
            const kp = await ensureKeypair();
            sessionKey = await Core.deriveSessionKey(kp.privateKey,
              msg.pub, opts.localSdp, opts.remoteSdp);
            if (session.localConfirmed && session.remoteConfirmed)
              session.state = "ready";
            emit();
            break;
          }
          case "sas-ok":
            session.remoteConfirmed = true;
            if (session.localConfirmed && sessionKey) session.state = "ready";
            emit();
            break;
          case "abort":
            abort("Pairing was stopped on the other device. Nothing was synced.",
              false);
            break;
          case "error":
            fail("The other device could not verify the sync data. " +
              "Nothing was applied there.");
            break;
          case "ack":
            if (validId(msg.id) && Number.isInteger(msg.i))
              onAck(msg.id, msg.i);
            break;
          case "resume-query": {
            if (!validId(msg.id)) return;
            const inc = incoming.get(msg.id);
            const have = inc
              ? inc.parts.map((p, i) => (p === undefined ? -1 : i))
                  .filter((i) => i >= 0)
              : [];
            send({ t: "resume", id: msg.id, have });
            break;
          }
          case "resume": {
            if (!validId(msg.id)) return;
            const out = outgoing.get(msg.id);
            if (out && Array.isArray(msg.have)) {
              for (const i of msg.have)
                if (Number.isInteger(i) && i < out.frames.length)
                  out.acked.add(i);
              out.sent = new Set(out.acked); // resend only the missing
              out.resend = true;
              pump(msg.id);
              if (out.acked.size >= out.frames.length) onAck(msg.id, -1);
            }
            break;
          }
          case "chunk": {
            if (!ready()) {
              // Payload before SAS confirmation: refuse, drop, tell peer.
              fail("Sync data arrived before the 6-digit code was " +
                "confirmed, so it was refused.");
              try { send({ t: "error", id: msg.id, error: "sas-not-confirmed" }); }
              catch { /* */ }
              return;
            }
            if (!validId(msg.id) || completed.has(msg.id) ||
                !Number.isInteger(msg.total) || msg.total < 1 ||
                msg.total > MAX_CHUNKS || !Number.isInteger(msg.i) ||
                msg.i < 0 || msg.i >= msg.total ||
                typeof msg.data !== "string" || msg.data.length > CHUNK) {
              fail("The other device sent an oversized or damaged sync " +
                "transfer. Nothing was applied.");
              return;
            }
            let inc = incoming.get(msg.id);
            if (!inc && incoming.size >= 4) {
              fail("Too many sync transfers at once. Nothing was applied.");
              return;
            }
            if (!inc) {
              inc = { total: msg.total, parts: new Array(msg.total), got: 0 };
              incoming.set(msg.id, inc);
            }
            if (inc.total !== msg.total) return;
            if (inc.parts[msg.i] === undefined) {
              inc.parts[msg.i] = msg.data;
              inc.got++;
            }
            send({ t: "ack", id: msg.id, i: msg.i });
            session.progress = { id: msg.id, sent: inc.got, total: inc.total };
            emit();
            if (inc.got >= inc.total) {
              incoming.delete(msg.id);
              completed.add(msg.id);
              if (completed.size > 64)
                completed.delete(completed.values().next().value);
              session.progress = null;
              await onComplete(msg.id, inc.parts.join(""));
            }
            break;
          }
          default: break; // unknown frame: ignore, never crash pairing
        }
      } catch (e) {
        fail(String(e && e.message || e));
      }
    }

    channel.onmessage = (e) => { onMessage(e && e.data !== undefined ? e.data : e); };
    const prevOnClose = channel.onclose;
    channel.onclose = () => {
      if (!closed) {
        closed = true;
        if (session.state !== "aborted") session.state = "closed";
        incoming.clear();
        for (const [, out] of outgoing) {
          clearTimeout(out.timer);
          out.reject(new Error("The connection to the other device closed " +
            "during sync. Partial data was discarded."));
        }
        outgoing.clear();
        emit();
      }
      if (prevOnClose) prevOnClose();
    };

    return {
      session,
      start, confirmSas, abort,
      isReady: ready,
      async sendPayload() {
        const payload = Core.sanitizePayload(await opts.collect());
        return sendSealed("payload", payload);
      },
      async requestPayload() { return sendSealed("request", {}); },
      async syncBothWays() {
        if (!ready())
          throw new Error("Confirm the 6-digit code matches on both " +
            "devices before syncing.");
        await this.sendPayload();
        await this.requestPayload();
        return session;
      },
      // Test/debug introspection: counts only, never key material.
      _pending: () => ({ incoming: incoming.size, outgoing: outgoing.size }),
    };
  }
  return { createSession, CHUNK, WINDOW, MAX_CHUNKS };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideSyncTransport;
