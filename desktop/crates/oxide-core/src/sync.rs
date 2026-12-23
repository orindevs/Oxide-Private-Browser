//! LAN sync design: pairing, records, merge and sealed bundles.
//! The socket transport lives in [`crate::sync_transport`] and
//! mDNS discovery packet logic in [`crate::mdns`]; the shell owns
//! the multicast socket, address/interface choice and UI wiring.
//!
//! Oxide sync rules: no accounts, no server — devices on the same
//! Wi-Fi/LAN pair with a 24-word phrase and exchange encrypted
//! bundles directly:
//!
//! 1. Pairing: one device shows `generate_phrase()` (24 words,
//!    184 bits of entropy + 8-bit checksum word). The user types it
//!    on the other device. The phrase itself is NEVER transmitted;
//!    both sides derive the same bundle key from it locally.
//! 2. Discovery/transport: mDNS/Bonjour browse for
//!    `_oxide-sync._tcp` ([`crate::mdns`]), then a direct TCP
//!    connection ([`crate::sync_transport`]). The bundle is
//!    already sealed with the phrase key, so transport confidentiality
//!    does not depend on TLS — and the transport additionally pins
//!    the peer with a sealed challenge-response hello (decryptable
//!    only with the phrase) before accepting bundles, to avoid
//!    syncing with a stranger's device that merely shares the LAN.
//! 3. Merge: last-writer-wins per record with tombstones, so deletes
//!    propagate and concurrent edits converge deterministically
//!    (ties broken by device id). Bookmarks, history and settings
//!    share one record shape; private/Tor data must never be turned
//!    into records (the shell only exports standard-profile data).
//!
//! Limits: LWW can lose a concurrent edit (accepted trade-off, same
//! as most browser sync); tombstones are kept until `prune_tombstones`
//! is called with a horizon every peer has passed; the wordlist is
//! Oxide's own 256 words (not BIP39) — phrases are not portable to
//! other software. `InMemoryTransport` exists for tests and as the
//! reference implementation of the `SyncTransport` trait.

use crate::crypto::{decrypt_then_mac, from_hex, random_bytes, seal, sha256, to_hex};
use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_bool, get_i64, get_str};
use serde_json::{json, Value};
use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

// ------------------------------------------------------------ word phrase

/// 256 words = 1 byte each. Order is part of the format: never reorder.
pub const WORDLIST: [&str; 256] = [
    "apple", "arrow", "atlas", "autumn", "bacon", "badge", "bamboo", "banjo",
    "basket", "beacon", "bear", "berry", "bicycle", "birch", "bishop", "blanket",
    "breeze", "bridge", "brook", "broom", "bubble", "bucket", "butter", "button",
    "cabin", "cactus", "candle", "canyon", "carpet", "castle", "cedar", "chalk",
    "cherry", "chess", "chicken", "chimney", "circle", "citrus", "cliff", "clock",
    "cloud", "clover", "cobalt", "cocoa", "coffee", "coin", "comet", "compass",
    "copper", "coral", "cosmos", "cotton", "couch", "coyote", "cradle", "crane",
    "creek", "cricket", "crown", "crystal", "cupboard", "curtain", "cushion", "cypress",
    "daisy", "dandelion", "dawn", "delta", "desert", "diamond", "diary", "dice",
    "dolphin", "domino", "doorbell", "dove", "dragon", "drift", "dune", "dusk",
    "eagle", "earth", "easel", "echo", "eclipse", "elder", "elm", "ember",
    "emerald", "engine", "envelope", "epoch", "equinox", "falcon", "feather", "fern",
    "festival", "fiddle", "fig", "fjord", "flame", "flannel", "flint", "flora",
    "flute", "fog", "forest", "fossil", "fountain", "foxglove", "frost", "garnet",
    "garden", "garlic", "gate", "glacier", "glade", "glass", "globe", "glove",
    "golden", "goose", "granite", "grape", "grass", "gravel", "grove", "guitar",
    "harbor", "harvest", "hazel", "hearth", "heather", "hedge", "heron", "hill",
    "hollow", "honey", "horizon", "horn", "horse", "hotel", "hound", "house",
    "iceberg", "icicle", "indigo", "inlet", "iris", "island", "ivory", "jacket",
    "jade", "jasper", "jazz", "jewel", "juniper", "kayak", "kettle", "keystone",
    "kite", "kiwi", "koala", "ladder", "lagoon", "lake", "lamp", "lantern",
    "lark", "laurel", "lava", "lavender", "leaf", "lemon", "lentil", "leopard",
    "lettuce", "lighthouse", "lilac", "lily", "linen", "lion", "lizard", "lobster",
    "locket", "lodge", "lotus", "lumber", "lunar", "lynx", "magnet", "magnolia",
    "maize", "mango", "maple", "marble", "marina", "market", "marmalade", "marsh",
    "meadow", "melody", "melon", "mercury", "mesa", "meteor", "mint", "mirror",
    "mist", "mitten", "mocha", "mosaic", "moss", "moth", "mountain", "mouse",
    "mulberry", "mushroom", "music", "mustard", "myrtle", "nectar", "needle", "nest",
    "nettle", "nickel", "nightingale", "noble", "noodle", "north", "nutmeg", "oak",
    "oasis", "oat", "ocean", "octopus", "olive", "olympic", "onion", "onyx",
    "opal", "opera", "orchard", "orchid", "osprey", "otter", "oven", "owl",
    "oyster", "paddle", "palace", "palm", "panda", "paper", "parade", "parcel",
];

pub const PHRASE_WORDS: usize = 24;
/// 23 entropy bytes + 1 checksum byte = 24 words.
pub const PHRASE_ENTROPY_BYTES: usize = 23;

fn checksum_byte(entropy: &[u8]) -> u8 {
    sha256(&[b"oxide-sync-checksum-v1".as_slice(), entropy].concat())[0]
}

/// Entropy -> 24-word phrase (last word is the checksum).
pub fn phrase_from_entropy(entropy: &[u8; PHRASE_ENTROPY_BYTES]) -> String {
    let mut words: Vec<&str> = entropy.iter().map(|b| WORDLIST[*b as usize]).collect();
    words.push(WORDLIST[checksum_byte(entropy) as usize]);
    words.join(" ")
}

/// New random pairing phrase. Show once, let the user write it down;
/// it is the only credential sync has.
pub fn generate_phrase() -> String {
    let bytes = random_bytes(PHRASE_ENTROPY_BYTES);
    let mut entropy = [0u8; PHRASE_ENTROPY_BYTES];
    entropy.copy_from_slice(&bytes);
    phrase_from_entropy(&entropy)
}

/// Parse + validate a phrase (case/whitespace tolerant). The checksum
/// catches most single-word typos/substitutions.
pub fn entropy_from_phrase(phrase: &str) -> Result<[u8; PHRASE_ENTROPY_BYTES]> {
    let words: Vec<String> = phrase
        .split_whitespace()
        .map(|w| w.to_ascii_lowercase())
        .collect();
    if words.len() != PHRASE_WORDS {
        return Err(DataError::Invalid(format!(
            "sync phrase must be {PHRASE_WORDS} words (got {})",
            words.len()
        )));
    }
    let mut bytes = [0u8; PHRASE_WORDS];
    for (i, word) in words.iter().enumerate() {
        bytes[i] = WORDLIST
            .iter()
            .position(|w| w == word)
            .ok_or_else(|| DataError::Invalid(format!("word {} is not in the sync wordlist", i + 1)))?
            as u8;
    }
    let mut entropy = [0u8; PHRASE_ENTROPY_BYTES];
    entropy.copy_from_slice(&bytes[..PHRASE_ENTROPY_BYTES]);
    if bytes[PHRASE_ENTROPY_BYTES] != checksum_byte(&entropy) {
        return Err(DataError::Invalid(
            "sync phrase checksum mismatch — check for a mistyped word".into(),
        ));
    }
    Ok(entropy)
}

/// Bundle key from a phrase. The entropy is already 184 bits, so a
/// domain-separated hash suffices (no password stretching needed).
pub fn key_from_phrase(phrase: &str) -> Result<[u8; 32]> {
    let entropy = entropy_from_phrase(phrase)?;
    Ok(sha256(&[b"oxide-sync-key-v1".as_slice(), &entropy].concat()))
}

// ---------------------------------------------------------------- records

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecordKind {
    Bookmark,
    History,
    Setting,
}

impl RecordKind {
    pub fn label(self) -> &'static str {
        match self {
            RecordKind::Bookmark => "bookmark",
            RecordKind::History => "history",
            RecordKind::Setting => "setting",
        }
    }
    fn from_label(s: &str) -> Option<Self> {
        match s {
            "bookmark" => Some(RecordKind::Bookmark),
            "history" => Some(RecordKind::History),
            "setting" => Some(RecordKind::Setting),
            _ => None,
        }
    }
}

/// One syncable fact. `key` is the identity within its kind (bookmark
/// URL, history URL, setting name); `value` is title/JSON payload.
/// `deleted` records are tombstones that must keep syncing until
/// pruned, or deletes would resurrect from stale peers.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncRecord {
    pub kind: RecordKind,
    pub key: String,
    pub value: String,
    pub updated_ms: i64,
    pub deleted: bool,
    pub device_id: String,
}

impl SyncRecord {
    fn identity(&self) -> (RecordKind, &str) {
        (self.kind, &self.key)
    }
    /// LWW order: newer wins; ties broken deterministically so every
    /// peer converges to the same winner (device id, then tombstone,
    /// then value).
    fn wins_over(&self, other: &SyncRecord) -> bool {
        (self.updated_ms, &self.device_id, self.deleted, &self.value)
            > (other.updated_ms, &other.device_id, other.deleted, &other.value)
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct MergeReport {
    pub added: usize,
    pub updated: usize,
    pub deleted: usize,
    pub unchanged: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncState {
    pub device_id: String,
    records: Vec<SyncRecord>,
}

impl SyncState {
    pub fn new(device_id: &str) -> Self {
        SyncState { device_id: device_id.to_string(), records: Vec::new() }
    }
    pub fn records(&self) -> &[SyncRecord] {
        &self.records
    }
    /// Live (non-tombstone) records of one kind.
    pub fn visible(&self, kind: RecordKind) -> Vec<&SyncRecord> {
        self.records
            .iter()
            .filter(|r| r.kind == kind && !r.deleted)
            .collect()
    }
    pub fn get(&self, kind: RecordKind, key: &str) -> Option<&SyncRecord> {
        self.records
            .iter()
            .find(|r| r.identity() == (kind, key))
            .filter(|r| !r.deleted)
    }

    /// Insert or LWW-update one record. Returns true if it won.
    pub fn upsert(&mut self, kind: RecordKind, key: &str, value: &str, updated_ms: i64) -> bool {
        self.apply(SyncRecord {
            kind,
            key: key.to_string(),
            value: value.to_string(),
            updated_ms,
            deleted: false,
            device_id: self.device_id.clone(),
        })
    }

    /// Delete = write a tombstone (even for unknown keys, so the
    /// delete still beats a stale peer's older copy).
    pub fn delete(&mut self, kind: RecordKind, key: &str, updated_ms: i64) -> bool {
        self.apply(SyncRecord {
            kind,
            key: key.to_string(),
            value: String::new(),
            updated_ms,
            deleted: true,
            device_id: self.device_id.clone(),
        })
    }

    fn apply(&mut self, record: SyncRecord) -> bool {
        if let Some(existing) = self
            .records
            .iter_mut()
            .find(|r| r.identity() == record.identity())
        {
            if record.wins_over(existing) {
                *existing = record;
                true
            } else {
                false
            }
        } else {
            self.records.push(record);
            true
        }
    }

    /// Merge a peer's state into this one (LWW + tombstones).
    pub fn merge(&mut self, other: &SyncState) -> MergeReport {
        let mut report = MergeReport::default();
        for record in &other.records {
            let existed = self
                .records
                .iter()
                .find(|r| r.identity() == record.identity())
                .map(|r| (r.deleted, r.clone()));
            if self.apply(record.clone()) {
                match existed {
                    None if record.deleted => report.deleted += 1,
                    None => report.added += 1,
                    Some((was_deleted, _)) if record.deleted && !was_deleted => {
                        report.deleted += 1
                    }
                    Some(_) => report.updated += 1,
                }
            } else {
                report.unchanged += 1;
            }
        }
        report
    }

    /// Drop tombstones older than `before_ms`. Only safe once every
    /// paired device has synced past that horizon.
    pub fn prune_tombstones(&mut self, before_ms: i64) -> usize {
        let before = self.records.len();
        self.records
            .retain(|r| !(r.deleted && r.updated_ms < before_ms));
        before - self.records.len()
    }

    pub fn to_json(&self) -> Value {
        json!({
            "device_id": self.device_id,
            "records": self.records.iter().map(|r| json!({
                "kind": r.kind.label(), "key": r.key, "value": r.value,
                "updated_ms": r.updated_ms, "deleted": r.deleted,
                "device_id": r.device_id,
            })).collect::<Vec<_>>(),
        })
    }

    pub fn from_json(v: &Value) -> Self {
        let mut out = SyncState::new(get_str(v, "device_id").unwrap_or("unknown"));
        for r in get_arr(v, "records") {
            let (Some(kind), Some(key)) = (
                get_str(r, "kind").and_then(RecordKind::from_label),
                get_str(r, "key"),
            ) else {
                continue;
            };
            out.apply(SyncRecord {
                kind,
                key: key.to_string(),
                value: get_str(r, "value").unwrap_or("").to_string(),
                updated_ms: get_i64(r, "updated_ms").unwrap_or(0),
                deleted: get_bool(r, "deleted").unwrap_or(false),
                device_id: get_str(r, "device_id").unwrap_or("unknown").to_string(),
            });
        }
        out
    }
}

// ----------------------------------------------------------------- bundle

pub const BUNDLE_MAGIC: &str = "OXSYNC1";
const BUNDLE_AAD: &[u8] = b"oxide-sync-bundle-v1";

/// Seal the whole state into an opaque bundle for transport. The
/// envelope carries only a magic + version; everything else
/// (including device id) is inside the sealed payload.
pub fn export_bundle(state: &SyncState, phrase: &str) -> Result<Vec<u8>> {
    let key = key_from_phrase(phrase)?;
    let sealed = seal(&key, state.to_json().to_string().as_bytes(), BUNDLE_AAD);
    let envelope = json!({
        "magic": BUNDLE_MAGIC,
        "version": 1,
        "sealed": to_hex(&sealed),
    });
    Ok(envelope.to_string().into_bytes())
}

/// Open a bundle. Wrong phrase and tampering are indistinguishable.
pub fn import_bundle(bundle: &[u8], phrase: &str) -> Result<SyncState> {
    let v: Value = serde_json::from_slice(bundle)
        .map_err(|_| DataError::Invalid("not a sync bundle".into()))?;
    if get_str(&v, "magic") != Some(BUNDLE_MAGIC) {
        return Err(DataError::Invalid("not a sync bundle".into()));
    }
    let sealed = from_hex(get_str(&v, "sealed").unwrap_or(""))?;
    let key = key_from_phrase(phrase)?;
    let plaintext = decrypt_then_mac(&key, &sealed, BUNDLE_AAD)
        .map_err(|_| DataError::Invalid("wrong sync phrase or corrupted bundle".into()))?;
    let state_json: Value = serde_json::from_slice(&plaintext)
        .map_err(|_| DataError::Invalid("corrupted sync bundle contents".into()))?;
    Ok(SyncState::from_json(&state_json))
}

/// Export, send, receive, merge — one full sync round over any
/// transport. Returns the merge report, or `None` if the peer sent
/// nothing (first contact: our bundle is waiting for them).
pub fn sync_round<T: SyncTransport>(
    state: &mut SyncState,
    phrase: &str,
    transport: &mut T,
) -> Result<Option<MergeReport>> {
    transport.send(&export_bundle(state, phrase)?)?;
    match transport.recv()? {
        Some(bundle) => {
            let peer = import_bundle(&bundle, phrase)?;
            Ok(Some(state.merge(&peer)))
        }
        None => Ok(None),
    }
}

// --------------------------------------------------------------- transport

/// Bundle transport. The LAN implementation is
/// [`crate::sync_transport::TcpSyncTransport`]; bundles are opaque
/// sealed bytes and transports must not inspect them.
pub trait SyncTransport {
    fn send(&mut self, bundle: &[u8]) -> Result<()>;
    /// Next bundle from the peer, if one has arrived.
    fn recv(&mut self) -> Result<Option<Vec<u8>>>;
}

/// In-memory transport pair for tests (and the trait's reference).
/// `pair()` returns two ends; what A sends, B receives.
#[derive(Debug, Clone, Default)]
pub struct InMemoryTransport {
    inbox: Rc<RefCell<VecDeque<Vec<u8>>>>,
    peer_inbox: Rc<RefCell<VecDeque<Vec<u8>>>>,
}

impl InMemoryTransport {
    pub fn pair() -> (Self, Self) {
        let a_inbox = Rc::new(RefCell::new(VecDeque::new()));
        let b_inbox = Rc::new(RefCell::new(VecDeque::new()));
        (
            InMemoryTransport { inbox: a_inbox.clone(), peer_inbox: b_inbox.clone() },
            InMemoryTransport { inbox: b_inbox, peer_inbox: a_inbox },
        )
    }
}

impl SyncTransport for InMemoryTransport {
    fn send(&mut self, bundle: &[u8]) -> Result<()> {
        self.peer_inbox.borrow_mut().push_back(bundle.to_vec());
        Ok(())
    }
    fn recv(&mut self) -> Result<Option<Vec<u8>>> {
        Ok(self.inbox.borrow_mut().pop_front())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn wordlist_is_256_unique() {
        assert_eq!(WORDLIST.len(), 256);
        assert_eq!(WORDLIST.iter().collect::<HashSet<_>>().len(), 256);
    }

    #[test]
    fn phrase_roundtrip_and_checksum() {
        let phrase = generate_phrase();
        assert_eq!(phrase.split_whitespace().count(), 24);
        let entropy = entropy_from_phrase(&phrase).unwrap();
        assert_eq!(phrase_from_entropy(&entropy), phrase);
        // Case/whitespace tolerant.
        assert_eq!(entropy_from_phrase(&phrase.to_uppercase()).unwrap(), entropy);
        // Deterministic from fixed entropy.
        let fixed = [7u8; PHRASE_ENTROPY_BYTES];
        assert_eq!(entropy_from_phrase(&phrase_from_entropy(&fixed)).unwrap(), fixed);
        // Tampered word / wrong count / unknown word all rejected.
        let mut words: Vec<&str> = phrase.split_whitespace().collect();
        words[0] = if words[0] == "apple" { "arrow" } else { "apple" };
        assert!(entropy_from_phrase(&words.join(" ")).is_err());
        assert!(entropy_from_phrase("apple arrow").is_err());
        assert!(entropy_from_phrase(&vec!["notaword"; 24].join(" ")).is_err());
        assert_ne!(generate_phrase(), generate_phrase());
    }

    #[test]
    fn lww_merge_with_tombstones() {
        let mut a = SyncState::new("device-a");
        let mut b = SyncState::new("device-b");
        a.upsert(RecordKind::Bookmark, "https://example.com", "Example", 100);
        a.upsert(RecordKind::Setting, "theme", "ember", 100);
        b.upsert(RecordKind::Bookmark, "https://example.com", "Example Renamed", 200);
        b.upsert(RecordKind::History, "https://news.example", "News", 150);
        let report = a.merge(&b);
        assert_eq!(report.added, 1);
        assert_eq!(report.updated, 1);
        assert_eq!(a.get(RecordKind::Bookmark, "https://example.com").unwrap().value, "Example Renamed");
        // Older write loses.
        b.upsert(RecordKind::Setting, "theme", "stale", 50);
        a.merge(&b);
        assert_eq!(a.get(RecordKind::Setting, "theme").unwrap().value, "ember");
        // Delete propagates as tombstone and beats older copies.
        b.delete(RecordKind::Bookmark, "https://example.com", 300);
        let report = a.merge(&b);
        assert_eq!(report.deleted, 1);
        assert!(a.get(RecordKind::Bookmark, "https://example.com").is_none());
        assert_eq!(a.visible(RecordKind::Bookmark).len(), 0);
        // Resurrection only by a NEWER write.
        let mut stale = SyncState::new("device-c");
        stale.upsert(RecordKind::Bookmark, "https://example.com", "Zombie", 250);
        a.merge(&stale);
        assert!(a.get(RecordKind::Bookmark, "https://example.com").is_none());
        stale.upsert(RecordKind::Bookmark, "https://example.com", "Back", 400);
        a.merge(&stale);
        assert_eq!(a.get(RecordKind::Bookmark, "https://example.com").unwrap().value, "Back");
        // Pruning tombstones.
        b.delete(RecordKind::History, "https://news.example", 350);
        a.merge(&b);
        assert_eq!(a.prune_tombstones(400), 1);
    }

    #[test]
    fn merge_is_deterministic_on_ties() {
        // Same timestamp, different devices: both directions converge.
        let mut a = SyncState::new("device-a");
        let mut b = SyncState::new("device-b");
        a.upsert(RecordKind::Setting, "theme", "from-a", 100);
        b.upsert(RecordKind::Setting, "theme", "from-b", 100);
        let (a2, mut b2) = (a.clone(), b.clone());
        a.merge(&b);
        b2.merge(&a2);
        assert_eq!(
            a.get(RecordKind::Setting, "theme").unwrap().value,
            b2.get(RecordKind::Setting, "theme").unwrap().value
        );
    }

    #[test]
    fn bundle_roundtrip_and_wrong_phrase() {
        let phrase = generate_phrase();
        let mut state = SyncState::new("device-a");
        state.upsert(RecordKind::Bookmark, "https://example.com", "Example", 100);
        state.delete(RecordKind::History, "https://gone.example", 110);
        let bundle = export_bundle(&state, &phrase).unwrap();
        // Nothing readable leaks into the bundle.
        let text = String::from_utf8_lossy(&bundle);
        assert!(!text.contains("example.com") && !text.contains("device-a"));
        let restored = import_bundle(&bundle, &phrase).unwrap();
        assert_eq!(restored.records().len(), 2);
        assert_eq!(restored.device_id, "device-a");
        assert!(import_bundle(&bundle, &generate_phrase()).is_err());
        assert!(import_bundle(b"{\"magic\":\"nope\"}", &phrase).is_err());
        assert!(export_bundle(&state, "too short").is_err());
    }

    #[test]
    fn in_memory_transport_sync_round() {
        let phrase = generate_phrase();
        let mut a = SyncState::new("device-a");
        let mut b = SyncState::new("device-b");
        a.upsert(RecordKind::Bookmark, "https://a.example", "A", 100);
        b.upsert(RecordKind::Bookmark, "https://b.example", "B", 100);
        let (mut ta, mut tb) = InMemoryTransport::pair();
        // A sends first (nothing to receive yet), B syncs and merges A,
        // then A receives B's bundle and merges. Both converge.
        assert!(sync_round(&mut a, &phrase, &mut ta).unwrap().is_none());
        let report_b = sync_round(&mut b, &phrase, &mut tb).unwrap().unwrap();
        assert_eq!(report_b.added, 1);
        let report_a = sync_round(&mut a, &phrase, &mut ta).unwrap().unwrap();
        assert_eq!(report_a.added, 1);
        assert_eq!(a.visible(RecordKind::Bookmark).len(), 2);
        assert_eq!(b.visible(RecordKind::Bookmark).len(), 2);
    }
}
