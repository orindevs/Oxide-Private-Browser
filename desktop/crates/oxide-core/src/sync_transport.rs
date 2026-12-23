//! TCP transport for LAN sync (`SyncTransport` over `std::net`).
//!
//! This is the socket half of the design in [`crate::sync`]: two
//! paired devices on the same Wi-Fi/LAN connect directly and
//! exchange sealed bundles. No server, no account, no TLS —
//! confidentiality and authenticity come from the bundle sealing
//! itself (phrase-derived key, encrypt-then-MAC), exactly as
//! `sync.rs` specifies. Discovery (finding the peer's address) is
//! [`crate::mdns`] pure logic plus shell-owned multicast sockets;
//! this module takes a resolved [`SocketAddr`].
//!
//! Wire protocol v1 — every frame is length-prefixed:
//!
//! ```text
//! u32 BE length (counts the type byte + payload) || u8 type || payload
//! ```
//!
//! Handshake (both sides run the same steps, write-then-read at
//! each step so neither side can deadlock the other):
//!
//! 1. `Challenge`: 32 fresh random bytes, in the clear.
//! 2. `Response`: the peer's challenge and our device id, sealed
//!    under the phrase key. Only a device that knows the 24-word
//!    phrase can produce this, and the fresh challenge makes a
//!    captured response useless for replay. A reflected challenge
//!    (peer echoing ours back) is rejected, which closes the
//!    reflection attack where our own response is bounced at us.
//! 3. `Ack`: sealed acknowledgement of the challenge we received,
//!    sent only after the peer's response verified. A peer that
//!    failed verification closes without acking, so both sides
//!    learn the handshake failed instead of one side proceeding.
//!
//! After the handshake, `Bundle` frames carry the opaque sealed
//! bundle from `sync::export_bundle`. A background reader thread
//! buffers inbound bundles, so both sides may `send` before either
//! calls `recv` (the `sync_round` pattern) without a large bundle
//! deadlocking against socket buffers.
//!
//! Limits, honestly: the phrase key is a shared secret, so this
//! authenticates "knows the phrase", not a specific device — any
//! paired device can impersonate another paired device. There is
//! no forward secrecy: a captured bundle plus a later phrase leak
//! decrypts it. Frame and bundle sizes are capped
//! ([`MAX_BUNDLE_BYTES`]) and every operation has a timeout, so a
//! hostile or stuck LAN peer can waste at most one timeout and a
//! capped allocation. Binding/connecting addresses are the shell's
//! choice; tests and first-run pairing should prefer loopback /
//! the LAN interface, never a public address.

use crate::crypto::{constant_time_eq, decrypt_then_mac, from_hex, random_bytes, seal, to_hex};
use crate::error::{DataError, Result};
use crate::persist::{get_str, get_u64};
use crate::sync::{key_from_phrase, SyncTransport};
use serde_json::{json, Value};
use std::io::{self, Read, Write};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

/// Hard cap on one bundle frame. A sync bundle is hex-sealed JSON
/// of bookmarks/history/settings; 32 MiB is far beyond a real
/// profile and bounds what a hostile peer can make us allocate.
pub const MAX_BUNDLE_BYTES: usize = 32 * 1024 * 1024;
/// Handshake frames are tiny; cap them separately and tighter.
const MAX_HANDSHAKE_BYTES: usize = 64 * 1024;
const CHALLENGE_BYTES: usize = 32;
const HELLO_AAD: &[u8] = b"oxide-sync-hello-v1";
const ACK_AAD: &[u8] = b"oxide-sync-ack-v1";

const FRAME_CHALLENGE: u8 = 1;
const FRAME_RESPONSE: u8 = 2;
const FRAME_ACK: u8 = 3;
const FRAME_BUNDLE: u8 = 4;

#[derive(Debug, Clone)]
pub struct TcpSyncConfig {
    /// This device's id, sent (sealed) in the handshake. Must be
    /// unique per paired device; the shell generates it.
    pub device_id: String,
    pub connect_timeout: Duration,
    pub handshake_timeout: Duration,
    /// How long `recv` waits for the peer's bundle before erroring.
    pub read_timeout: Duration,
    pub write_timeout: Duration,
    /// Per-bundle cap, at most [`MAX_BUNDLE_BYTES`].
    pub max_bundle_bytes: usize,
}

impl TcpSyncConfig {
    pub fn new(device_id: impl Into<String>) -> Self {
        TcpSyncConfig {
            device_id: device_id.into(),
            connect_timeout: Duration::from_secs(5),
            handshake_timeout: Duration::from_secs(10),
            read_timeout: Duration::from_secs(30),
            write_timeout: Duration::from_secs(30),
            max_bundle_bytes: MAX_BUNDLE_BYTES,
        }
    }

    fn validate(&self) -> Result<()> {
        let id = self.device_id.trim();
        if id.is_empty() || id.len() > 128 || id.chars().any(char::is_control) {
            return Err(DataError::Invalid(
                "sync device id must be 1..=128 non-control characters".into(),
            ));
        }
        for (name, t) in [
            ("connect", self.connect_timeout),
            ("handshake", self.handshake_timeout),
            ("read", self.read_timeout),
            ("write", self.write_timeout),
        ] {
            if t.is_zero() || t > Duration::from_secs(600) {
                return Err(DataError::Invalid(format!(
                    "sync {name} timeout must be within 1ms..=600s"
                )));
            }
        }
        if self.max_bundle_bytes == 0 || self.max_bundle_bytes > MAX_BUNDLE_BYTES {
            return Err(DataError::Invalid(format!(
                "sync max bundle size must be within 1..={MAX_BUNDLE_BYTES} bytes"
            )));
        }
        Ok(())
    }
}

fn io_err(context: &str, source: io::Error) -> DataError {
    // DataError::Io carries a path; for sockets the "path" is the
    // endpoint description, which keeps the io::ErrorKind intact
    // for callers that match on it.
    DataError::io(PathBuf::from(format!("tcp-sync://{context}")), source)
}

fn invalid(message: impl Into<String>) -> DataError {
    DataError::Invalid(message.into())
}

// ------------------------------------------------------------------ frames

fn write_frame<W: Write>(w: &mut W, kind: u8, payload: &[u8], max: usize) -> Result<()> {
    if payload.len() > max {
        return Err(invalid(format!(
            "sync frame of {} bytes exceeds the {max}-byte cap",
            payload.len()
        )));
    }
    let len = (payload.len() + 1) as u32;
    let mut header = [0u8; 5];
    header[..4].copy_from_slice(&len.to_be_bytes());
    header[4] = kind;
    w.write_all(&header)
        .and_then(|()| w.write_all(payload))
        .and_then(|()| w.flush())
        .map_err(|e| io_err("write", e))
}

/// Read one frame. `Ok(None)` is a clean EOF exactly at a frame
/// boundary; a partial header/payload, a zero length, or a length
/// over the cap is an error, and the cap is checked before any
/// payload allocation.
fn read_frame<R: Read>(r: &mut R, max: usize) -> Result<Option<(u8, Vec<u8>)>> {
    let mut header = [0u8; 5];
    match read_up_to(r, &mut header)? {
        0 => return Ok(None),
        5 => {}
        _ => return Err(invalid("truncated sync frame header")),
    }
    let len = u32::from_be_bytes([header[0], header[1], header[2], header[3]]) as usize;
    if len == 0 {
        return Err(invalid("sync frame with zero length"));
    }
    if len - 1 > max {
        return Err(invalid(format!(
            "sync frame of {} bytes exceeds the {max}-byte cap",
            len - 1
        )));
    }
    let mut payload = vec![0u8; len - 1];
    r.read_exact(&mut payload)
        .map_err(|e| io_err("read", e))?;
    Ok(Some((header[4], payload)))
}

/// Like `read_exact`, but reports how many bytes arrived before
/// EOF instead of erroring, so a clean close can be told apart
/// from a truncated frame.
fn read_up_to<R: Read>(r: &mut R, buf: &mut [u8]) -> Result<usize> {
    let mut filled = 0;
    while filled < buf.len() {
        match r.read(&mut buf[filled..]) {
            Ok(0) => break,
            Ok(n) => filled += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(io_err("read", e)),
        }
    }
    Ok(filled)
}

fn expect_frame<R: Read>(r: &mut R, want: u8, what: &str) -> Result<Vec<u8>> {
    match read_frame(r, MAX_HANDSHAKE_BYTES)? {
        Some((kind, payload)) if kind == want => Ok(payload),
        Some(_) => Err(invalid(format!("sync peer sent the wrong frame during {what}"))),
        None => Err(invalid(format!("sync peer closed during {what}"))),
    }
}

// --------------------------------------------------------------- handshake

/// Run the mutual challenge-response handshake on a connected
/// stream. Returns the peer's (sealed, therefore authenticated)
/// device id.
fn handshake(stream: &mut TcpStream, key: &[u8; 32], config: &TcpSyncConfig) -> Result<String> {
    stream
        .set_read_timeout(Some(config.handshake_timeout))
        .and_then(|()| stream.set_write_timeout(Some(config.handshake_timeout)))
        .and_then(|()| stream.set_nodelay(true))
        .map_err(|e| io_err("handshake setup", e))?;

    let my_challenge = random_bytes(CHALLENGE_BYTES);
    write_frame(stream, FRAME_CHALLENGE, &my_challenge, MAX_HANDSHAKE_BYTES)?;
    let peer_challenge = expect_frame(stream, FRAME_CHALLENGE, "handshake challenge")?;
    if peer_challenge.len() != CHALLENGE_BYTES {
        return Err(invalid("sync peer challenge has the wrong length"));
    }
    if constant_time_eq(&peer_challenge, &my_challenge) {
        return Err(invalid("sync peer reflected our challenge; refusing handshake"));
    }

    let response = json!({
        "v": 1,
        "device_id": config.device_id,
        "challenge": to_hex(&peer_challenge),
    });
    let sealed = seal(key, response.to_string().as_bytes(), HELLO_AAD);
    write_frame(stream, FRAME_RESPONSE, &sealed, MAX_HANDSHAKE_BYTES)?;
    let peer_sealed = expect_frame(stream, FRAME_RESPONSE, "handshake response")?;
    let opened = decrypt_then_mac(key, &peer_sealed, HELLO_AAD)
        .map_err(|_| invalid("sync peer failed phrase authentication"))?;
    let v: Value = serde_json::from_slice(&opened)
        .map_err(|_| invalid("sync peer handshake response is malformed"))?;
    if get_u64(&v, "v") != Some(1) {
        return Err(invalid("unsupported sync handshake version"));
    }
    let echoed = from_hex(get_str(&v, "challenge").unwrap_or(""))
        .map_err(|_| invalid("sync peer handshake response is malformed"))?;
    if !constant_time_eq(&echoed, &my_challenge) {
        return Err(invalid("sync peer answered the wrong challenge"));
    }
    let peer_device_id = get_str(&v, "device_id").unwrap_or("").to_string();
    if peer_device_id.is_empty() || peer_device_id.len() > 128 {
        return Err(invalid("sync peer sent an invalid device id"));
    }

    // Ack only after the peer verified; require the peer's ack so
    // a one-sided verification failure fails both sides.
    let ack = json!({ "v": 1, "ack": to_hex(&peer_challenge) });
    let sealed_ack = seal(key, ack.to_string().as_bytes(), ACK_AAD);
    write_frame(stream, FRAME_ACK, &sealed_ack, MAX_HANDSHAKE_BYTES)?;
    let peer_ack_sealed = expect_frame(stream, FRAME_ACK, "handshake ack")?;
    let ack_opened = decrypt_then_mac(key, &peer_ack_sealed, ACK_AAD)
        .map_err(|_| invalid("sync peer failed phrase authentication"))?;
    let ack_v: Value = serde_json::from_slice(&ack_opened)
        .map_err(|_| invalid("sync peer handshake ack is malformed"))?;
    let acked = from_hex(get_str(&ack_v, "ack").unwrap_or(""))
        .map_err(|_| invalid("sync peer handshake ack is malformed"))?;
    if get_u64(&ack_v, "v") != Some(1) || !constant_time_eq(&acked, &my_challenge) {
        return Err(invalid("sync peer acked the wrong challenge"));
    }
    Ok(peer_device_id)
}

// --------------------------------------------------------------- transport

enum ReaderMsg {
    Bundle(Vec<u8>),
    Closed,
    Failed(String),
}

/// A handshaked TCP connection to a paired peer, implementing
/// [`SyncTransport`]. Inbound bundles are buffered by a reader
/// thread; see the module docs.
pub struct TcpSyncTransport {
    writer: TcpStream,
    inbox: Receiver<ReaderMsg>,
    peer_addr: SocketAddr,
    peer_device_id: String,
    config: TcpSyncConfig,
    closed: bool,
    failed: Option<String>,
}

impl std::fmt::Debug for TcpSyncTransport {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TcpSyncTransport")
            .field("peer_addr", &self.peer_addr)
            .field("peer_device_id", &self.peer_device_id)
            .finish_non_exhaustive()
    }
}

impl TcpSyncTransport {
    /// Connect to a peer (address from mDNS discovery or typed by
    /// the user) and run the phrase handshake.
    pub fn connect(addr: SocketAddr, phrase: &str, config: TcpSyncConfig) -> Result<Self> {
        let key = key_from_phrase(phrase)?;
        Self::connect_with_key(addr, &key, config)
    }

    pub fn connect_with_key(
        addr: SocketAddr,
        key: &[u8; 32],
        config: TcpSyncConfig,
    ) -> Result<Self> {
        config.validate()?;
        let stream = TcpStream::connect_timeout(&addr, config.connect_timeout)
            .map_err(|e| io_err(&addr.to_string(), e))?;
        Self::from_stream(stream, key, config)
    }

    /// Try each candidate address (a peer may advertise several)
    /// until one connects and handshakes. A handshake failure is
    /// final — retrying another address of a peer that failed
    /// phrase authentication would only help an attacker probe.
    pub fn connect_any(
        addrs: impl IntoIterator<Item = SocketAddr>,
        phrase: &str,
        config: TcpSyncConfig,
    ) -> Result<Self> {
        let key = key_from_phrase(phrase)?;
        config.validate()?;
        let mut last_err: Option<DataError> = None;
        for addr in addrs {
            match TcpStream::connect_timeout(&addr, config.connect_timeout) {
                Ok(stream) => return Self::from_stream(stream, &key, config),
                Err(e) => last_err = Some(io_err(&addr.to_string(), e)),
            }
        }
        Err(last_err.unwrap_or_else(|| invalid("no sync peer addresses to try")))
    }

    fn from_stream(mut stream: TcpStream, key: &[u8; 32], config: TcpSyncConfig) -> Result<Self> {
        config.validate()?;
        let peer_addr = stream
            .peer_addr()
            .map_err(|e| io_err("peer address", e))?;
        let peer_device_id = handshake(&mut stream, key, &config)
            .inspect_err(|_| {
                let _ = stream.shutdown(Shutdown::Both);
            })?;
        // The reader thread blocks indefinitely (recv applies its
        // own timeout via the channel); writes keep their timeout.
        // Socket timeouts are per-socket, so clones share them —
        // clearing the read timeout here is what the reader needs,
        // and the writer never reads.
        stream
            .set_read_timeout(None)
            .and_then(|()| stream.set_write_timeout(Some(config.write_timeout)))
            .map_err(|e| io_err("transport setup", e))?;
        let mut reader = stream
            .try_clone()
            .map_err(|e| io_err("transport setup", e))?;
        let max = config.max_bundle_bytes;
        let (tx, inbox) = mpsc::channel::<ReaderMsg>();
        std::thread::Builder::new()
            .name("oxide-sync-reader".into())
            .spawn(move || loop {
                match read_frame(&mut reader, max) {
                    Ok(Some((FRAME_BUNDLE, payload))) => {
                        if tx.send(ReaderMsg::Bundle(payload)).is_err() {
                            break;
                        }
                    }
                    Ok(Some(_)) => {
                        let _ = tx.send(ReaderMsg::Failed(
                            "sync peer sent an unexpected frame".into(),
                        ));
                        break;
                    }
                    Ok(None) => {
                        let _ = tx.send(ReaderMsg::Closed);
                        break;
                    }
                    Err(e) => {
                        let _ = tx.send(ReaderMsg::Failed(e.to_string()));
                        break;
                    }
                }
            })
            .map_err(|e| io_err("reader thread", e))?;
        Ok(TcpSyncTransport {
            writer: stream,
            inbox,
            peer_addr,
            peer_device_id,
            config,
            closed: false,
            failed: None,
        })
    }

    pub fn peer_addr(&self) -> SocketAddr {
        self.peer_addr
    }

    /// Authenticated in the handshake (sealed under the phrase key).
    pub fn peer_device_id(&self) -> &str {
        &self.peer_device_id
    }

    pub fn local_addr(&self) -> Result<SocketAddr> {
        self.writer
            .local_addr()
            .map_err(|e| io_err("local address", e))
    }

    /// Close the connection. The peer's `recv` then returns
    /// `Ok(None)` once it has drained buffered bundles.
    pub fn shutdown(&mut self) {
        let _ = self.writer.shutdown(Shutdown::Both);
        self.closed = true;
    }
}

impl SyncTransport for TcpSyncTransport {
    fn send(&mut self, bundle: &[u8]) -> Result<()> {
        if bundle.is_empty() {
            return Err(invalid("refusing to send an empty sync bundle"));
        }
        write_frame(
            &mut self.writer,
            FRAME_BUNDLE,
            bundle,
            self.config.max_bundle_bytes,
        )
    }

    fn recv(&mut self) -> Result<Option<Vec<u8>>> {
        if let Some(e) = &self.failed {
            return Err(invalid(e.clone()));
        }
        if self.closed {
            // Still drain anything the reader buffered before the
            // close was noticed.
            return match self.inbox.try_recv() {
                Ok(ReaderMsg::Bundle(b)) => Ok(Some(b)),
                Ok(ReaderMsg::Failed(e)) => {
                    self.failed = Some(e.clone());
                    Err(invalid(e))
                }
                _ => Ok(None),
            };
        }
        match self.inbox.recv_timeout(self.config.read_timeout) {
            Ok(ReaderMsg::Bundle(b)) => Ok(Some(b)),
            Ok(ReaderMsg::Closed) => {
                self.closed = true;
                Ok(None)
            }
            Ok(ReaderMsg::Failed(e)) => {
                self.failed = Some(e.clone());
                Err(invalid(e))
            }
            Err(RecvTimeoutError::Timeout) => Err(invalid(format!(
                "timed out after {:?} waiting for the sync peer's bundle",
                self.config.read_timeout
            ))),
            Err(RecvTimeoutError::Disconnected) => {
                self.closed = true;
                Ok(None)
            }
        }
    }
}

impl Drop for TcpSyncTransport {
    fn drop(&mut self) {
        // Unblocks the reader thread so it can exit.
        let _ = self.writer.shutdown(Shutdown::Both);
    }
}

// ---------------------------------------------------------------- listener

/// Listening side: bind (loopback or a LAN interface — the shell
/// chooses; the advertised mDNS port is `local_addr().port()`),
/// then accept paired peers one at a time.
pub struct TcpSyncListener {
    listener: TcpListener,
    key: [u8; 32],
    config: TcpSyncConfig,
}

impl std::fmt::Debug for TcpSyncListener {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TcpSyncListener")
            .field("local_addr", &self.listener.local_addr().ok())
            .finish_non_exhaustive()
    }
}

impl TcpSyncListener {
    pub fn bind(addr: SocketAddr, phrase: &str, config: TcpSyncConfig) -> Result<Self> {
        let key = key_from_phrase(phrase)?;
        Self::bind_with_key(addr, key, config)
    }

    pub fn bind_with_key(addr: SocketAddr, key: [u8; 32], config: TcpSyncConfig) -> Result<Self> {
        config.validate()?;
        let listener = TcpListener::bind(addr).map_err(|e| io_err(&addr.to_string(), e))?;
        Ok(TcpSyncListener { listener, key, config })
    }

    pub fn local_addr(&self) -> Result<SocketAddr> {
        self.listener
            .local_addr()
            .map_err(|e| io_err("local address", e))
    }

    /// Accept the next peer and run the handshake. Blocks until a
    /// peer connects; a peer that fails authentication is an
    /// error, not a transport — call again to keep listening.
    pub fn accept(&self) -> Result<TcpSyncTransport> {
        let (stream, _) = self
            .listener
            .accept()
            .map_err(|e| io_err("accept", e))?;
        TcpSyncTransport::from_stream(stream, &self.key, self.config.clone())
    }

    /// Like [`Self::accept`], but returns `Ok(None)` if no peer
    /// connects within `timeout` (for pairing UIs that poll).
    /// Once a peer connects, the handshake gets its own timeout
    /// from the config, so this can block a little past `timeout`.
    pub fn accept_timeout(&self, timeout: Duration) -> Result<Option<TcpSyncTransport>> {
        let deadline = Instant::now() + timeout;
        self.listener
            .set_nonblocking(true)
            .map_err(|e| io_err("accept", e))?;
        let accepted = loop {
            match self.listener.accept() {
                Ok(pair) => break Ok(Some(pair)),
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                    if Instant::now() >= deadline {
                        break Ok(None);
                    }
                    std::thread::sleep(Duration::from_millis(5));
                }
                Err(e) => break Err(io_err("accept", e)),
            }
        };
        let _ = self.listener.set_nonblocking(false);
        match accepted? {
            Some((stream, _)) => {
                let _ = stream.set_nonblocking(false);
                TcpSyncTransport::from_stream(stream, &self.key, self.config.clone()).map(Some)
            }
            None => Ok(None),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sync::{generate_phrase, sync_round, RecordKind, SyncState};
    use std::io::Cursor;
    use std::net::Ipv4Addr;

    fn loopback() -> SocketAddr {
        SocketAddr::from((Ipv4Addr::LOCALHOST, 0))
    }

    fn fast_config(id: &str) -> TcpSyncConfig {
        let mut c = TcpSyncConfig::new(id);
        c.connect_timeout = Duration::from_secs(2);
        c.handshake_timeout = Duration::from_secs(2);
        c.read_timeout = Duration::from_secs(2);
        c.write_timeout = Duration::from_secs(2);
        c
    }

    /// Handshaked pair over loopback. The accept runs on a thread
    /// because both sides handshake simultaneously.
    fn pair(phrase: &str) -> (TcpSyncTransport, TcpSyncTransport) {
        let listener = TcpSyncListener::bind(loopback(), phrase, fast_config("device-b")).unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || listener.accept());
        let client = TcpSyncTransport::connect(addr, phrase, fast_config("device-a")).unwrap();
        let server = server.join().unwrap().unwrap();
        (client, server)
    }

    #[test]
    fn frame_roundtrip_and_caps() {
        let mut buf = Vec::new();
        write_frame(&mut buf, FRAME_BUNDLE, b"hello", 16).unwrap();
        write_frame(&mut buf, FRAME_BUNDLE, b"", 16).unwrap();
        let mut cur = Cursor::new(buf);
        assert_eq!(read_frame(&mut cur, 16).unwrap(), Some((FRAME_BUNDLE, b"hello".to_vec())));
        assert_eq!(read_frame(&mut cur, 16).unwrap(), Some((FRAME_BUNDLE, Vec::new())));
        assert_eq!(read_frame(&mut cur, 16).unwrap(), None, "clean EOF");
        // Oversize write refused; oversize header refused before alloc.
        assert!(write_frame(&mut Vec::new(), FRAME_BUNDLE, &[0u8; 17], 16).is_err());
        let mut evil = (1_000_000u32).to_be_bytes().to_vec();
        evil.push(FRAME_BUNDLE);
        assert!(read_frame(&mut Cursor::new(evil), 16).is_err());
        // Zero length and truncated payload/header.
        assert!(read_frame(&mut Cursor::new(vec![0, 0, 0, 0, 4]), 16).is_err());
        assert!(read_frame(&mut Cursor::new(vec![0, 0, 0]), 16).is_err());
        let mut trunc = (10u32).to_be_bytes().to_vec();
        trunc.extend_from_slice(&[FRAME_BUNDLE, 1, 2]);
        assert!(read_frame(&mut Cursor::new(trunc), 16).is_err());
    }

    #[test]
    fn loopback_handshake_and_bundles_both_ways() {
        let phrase = generate_phrase();
        let (mut a, mut b) = pair(&phrase);
        assert_eq!(a.peer_device_id(), "device-b");
        assert_eq!(b.peer_device_id(), "device-a");
        assert!(a.peer_addr().ip().is_loopback());
        a.send(b"bundle-from-a").unwrap();
        b.send(b"bundle-from-b").unwrap();
        assert_eq!(b.recv().unwrap().unwrap(), b"bundle-from-a");
        assert_eq!(a.recv().unwrap().unwrap(), b"bundle-from-b");
        // Empty and oversize bundles refused locally.
        assert!(a.send(b"").is_err());
        assert!(a.send(&vec![0u8; MAX_BUNDLE_BYTES + 1]).is_err());
    }

    #[test]
    fn loopback_sync_round_converges() {
        let phrase = generate_phrase();
        let (mut ta, mut tb) = pair(&phrase);
        let mut a = SyncState::new("device-a");
        let mut b = SyncState::new("device-b");
        a.upsert(RecordKind::Bookmark, "https://a.example", "A", 100);
        b.upsert(RecordKind::Bookmark, "https://b.example", "B", 100);
        // Both sync_round at once: send-then-recv on both sides.
        let phrase_b = phrase.clone();
        let b_thread = std::thread::spawn(move || {
            let report = sync_round(&mut b, &phrase_b, &mut tb).unwrap();
            (b, report)
        });
        let report_a = sync_round(&mut a, &phrase, &mut ta).unwrap().unwrap();
        let (b, report_b) = b_thread.join().unwrap();
        assert_eq!(report_a.added, 1);
        assert_eq!(report_b.unwrap().added, 1);
        assert_eq!(a.visible(RecordKind::Bookmark).len(), 2);
        assert_eq!(b.visible(RecordKind::Bookmark).len(), 2);
    }

    #[test]
    fn wrong_phrase_handshake_fails_both_sides() {
        let listener =
            TcpSyncListener::bind(loopback(), &generate_phrase(), fast_config("device-b")).unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || listener.accept());
        let client = TcpSyncTransport::connect(addr, &generate_phrase(), fast_config("device-a"));
        assert!(client.is_err(), "wrong phrase must not connect");
        assert!(server.join().unwrap().is_err(), "wrong phrase must not be accepted");
    }

    #[test]
    fn recv_timeout_then_late_bundle_and_clean_close() {
        let phrase = generate_phrase();
        let listener = TcpSyncListener::bind(loopback(), &phrase, fast_config("device-b")).unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || listener.accept());
        let mut cfg = fast_config("device-a");
        cfg.read_timeout = Duration::from_millis(100);
        let mut a = TcpSyncTransport::connect(addr, &phrase, cfg).unwrap();
        let mut b = server.join().unwrap().unwrap();
        let err = a.recv().unwrap_err().to_string();
        assert!(err.contains("timed out"), "{err}");
        // A late bundle is still delivered after a timeout.
        b.send(b"late").unwrap();
        assert_eq!(a.recv().unwrap().unwrap(), b"late");
        // Clean close: drained, then None (not an error).
        b.send(b"last").unwrap();
        b.shutdown();
        assert_eq!(a.recv().unwrap().unwrap(), b"last");
        assert_eq!(a.recv().unwrap(), None);
        assert_eq!(a.recv().unwrap(), None);
    }

    #[test]
    fn accept_timeout_and_connect_any() {
        let phrase = generate_phrase();
        let listener = TcpSyncListener::bind(loopback(), &phrase, fast_config("device-b")).unwrap();
        let addr = listener.local_addr().unwrap();
        let started = Instant::now();
        assert!(listener.accept_timeout(Duration::from_millis(50)).unwrap().is_none());
        assert!(started.elapsed() < Duration::from_secs(2));
        // connect_any skips a dead address, uses the live one.
        let dead = SocketAddr::from((Ipv4Addr::LOCALHOST, 1));
        let server = std::thread::spawn(move || listener.accept_timeout(Duration::from_secs(5)));
        let mut a = TcpSyncTransport::connect_any([dead, addr], &phrase, fast_config("device-a"))
            .unwrap();
        let mut b = server.join().unwrap().unwrap().unwrap();
        a.send(b"ping").unwrap();
        assert_eq!(b.recv().unwrap().unwrap(), b"ping");
    }

    #[test]
    fn large_bundles_both_ways_do_not_deadlock() {
        let phrase = generate_phrase();
        let (mut a, mut b) = pair(&phrase);
        let payload_a = vec![0xaau8; 1024 * 1024];
        let payload_b = vec![0xbbu8; 1024 * 1024];
        let expect_b = payload_b.clone();
        let b_thread = std::thread::spawn(move || {
            b.send(&payload_b).unwrap();
            b.recv().unwrap().unwrap()
        });
        a.send(&payload_a).unwrap();
        assert_eq!(a.recv().unwrap().unwrap(), expect_b);
        assert_eq!(b_thread.join().unwrap(), payload_a);
    }

    #[test]
    fn config_validation() {
        let phrase = generate_phrase();
        assert!(TcpSyncListener::bind(loopback(), &phrase, fast_config("")).is_err());
        let mut cfg = fast_config("device-a");
        cfg.max_bundle_bytes = MAX_BUNDLE_BYTES + 1;
        assert!(TcpSyncListener::bind(loopback(), &phrase, cfg).is_err());
        let mut cfg = fast_config("device-a");
        cfg.read_timeout = Duration::ZERO;
        assert!(TcpSyncListener::bind(loopback(), &phrase, cfg).is_err());
        assert!(TcpSyncListener::bind(loopback(), "not a phrase", fast_config("d")).is_err());
    }
}
