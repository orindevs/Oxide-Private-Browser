//! Signed update-manifest verification + staging logic (Phase 4 slice A).
//!
//! Pure core logic only: the shell fetches the manifest/artifact over
//! HTTPS, downloads to a staging file, and executes the apply plan;
//! everything that decides *whether bytes may be trusted* lives here so
//! it is unit-testable without a network or a CEF shell. Design and
//! threat model: docs/UPDATER.md.
//!
//! Trust rules, in order (see `Manifest::evaluate`):
//! 1. Ed25519 signature (ed25519-dalek, `verify_strict`) against a
//!    pinned public key selected by `key_id` — checked before any other
//!    manifest field is believed. Ed25519 is never hand-rolled here.
//! 2. Channel gating (a stable install never takes a beta manifest).
//! 3. Freshness: not expired, not from the future, newer than the last
//!    manifest this install has seen (freeze/replay defence).
//! 4. Anti-rollback: version must exceed the running version (and the
//!    last-seen version), unless the signed manifest explicitly carries
//!    `allow_downgrade` (broken-release recovery) *and* is fresher than
//!    anything seen before.
//! 5. An artifact exists for this platform; its bytes are later checked
//!    against the signed SHA-256 + size before staging completes.
//!
//! No telemetry: the check request is a static per-channel URL (see
//! `manifest_url`) carrying no install identifier, version or platform.

use crate::crypto::{constant_time_eq, from_hex};
use ed25519_dalek::{Signature, VerifyingKey};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::cmp::Ordering;
use std::fmt;
use std::io::Read;
use std::path::{Path, PathBuf};

// ------------------------------------------------------------------ consts

/// Only manifest schema understood by this build. A newer schema is
/// refused, never best-effort parsed: unknown fields could carry
/// semantics this build would silently ignore.
pub const MANIFEST_SCHEMA: u64 = 1;
/// Hard cap on manifest size; a real one is a few hundred bytes.
pub const MAX_MANIFEST_BYTES: usize = 256 * 1024;
pub const MAX_ARTIFACTS: usize = 16;
/// CEF bundles are a few hundred MB; 4 GiB leaves generous headroom
/// while still bounding a hostile/broken manifest.
pub const MAX_ARTIFACT_SIZE: u64 = 4 * 1024 * 1024 * 1024;
/// A manifest may be valid for at most this long. Bounds freeze attacks
/// (a withheld update eventually becomes an expired manifest, which is
/// a visible failure) and forces the release process to re-sign /
/// republish regularly even when there is no new version.
pub const MAX_VALIDITY_SECS: i64 = 90 * 24 * 60 * 60;
/// How far `released_unix` may be ahead of the local clock.
pub const MAX_CLOCK_SKEW_SECS: i64 = 24 * 60 * 60;

/// Domain separator for the canonical signing payload. Changing the
/// payload encoding requires bumping this string (and the schema).
const SIGNING_DOMAIN: &[u8] = b"oxide-update-manifest-v1\0";

// ------------------------------------------------------------- pinned keys

/// A release-signing public key pinned in the binary. Key rotation =
/// ship a build whose list contains both the old and new key, sign
/// with the new key once that build is widespread, drop the old key in
/// a later build. `key_id` in the manifest selects the entry; an
/// unknown id is refused, never tried against every key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PinnedKey {
    pub key_id: &'static str,
    pub public_key: [u8; 32],
}

/// PLACEHOLDER — NOT A REAL RELEASE KEY. All-zero bytes are a
/// small-order point, which `verify_strict` always rejects, so until a
/// real offline-generated key is pinned here the updater fails closed:
/// every manifest is refused. Replace before any public release; see
/// docs/UPDATER.md "Release signing process".
pub const PINNED_KEYS: &[PinnedKey] = &[PinnedKey {
    key_id: "oxide-release-PLACEHOLDER",
    public_key: [0u8; 32],
}];

/// False while `PINNED_KEYS` holds the placeholder. The shell must not
/// present update checks as functional (or ship) while this is false.
pub const UPDATER_PRODUCTION_READY: bool = false;

// ------------------------------------------------------------------ errors

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdateError {
    /// Malformed JSON / field validation failed. Carries a reason safe
    /// to log; never includes manifest-controlled strings verbatim
    /// beyond short field names.
    Parse(String),
    UnsupportedSchema(u64),
    UnknownKey(String),
    BadSignature,
    WrongChannel { manifest: Channel, install: Channel },
    /// `released_unix` too far in the future (clock or forgery).
    NotYetValid,
    Expired,
    /// Older than (or equivocating with) the last manifest seen.
    StaleManifest,
    /// Manifest version equals the running version: not an error in
    /// spirit, but `evaluate` returns it so callers cannot mistake
    /// "no update" for an offer.
    UpToDate,
    /// Version does not exceed current/last-seen and the manifest does
    /// not carry a signed downgrade allowance.
    Rollback { offered: Version, current: Version },
    NoArtifactForPlatform(String),
    ArtifactSizeMismatch { expected: u64, actual: u64 },
    ArtifactHashMismatch,
    InvalidTransition { state: &'static str, action: &'static str },
    Io(String),
}

impl fmt::Display for UpdateError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            UpdateError::Parse(m) => write!(f, "update manifest parse error: {m}"),
            UpdateError::UnsupportedSchema(v) => write!(f, "unsupported manifest schema {v}"),
            UpdateError::UnknownKey(id) => write!(f, "unknown update signing key id {id:?}"),
            UpdateError::BadSignature => write!(f, "update manifest signature verification failed"),
            UpdateError::WrongChannel { manifest, install } => {
                write!(f, "manifest channel {} not accepted by {} install", manifest.as_str(), install.as_str())
            }
            UpdateError::NotYetValid => write!(f, "update manifest released in the future"),
            UpdateError::Expired => write!(f, "update manifest expired"),
            UpdateError::StaleManifest => write!(f, "update manifest older than last seen"),
            UpdateError::UpToDate => write!(f, "already up to date"),
            UpdateError::Rollback { offered, current } => {
                write!(f, "refusing rollback from {current} to {offered}")
            }
            UpdateError::NoArtifactForPlatform(p) => write!(f, "no update artifact for platform {p}"),
            UpdateError::ArtifactSizeMismatch { expected, actual } => {
                write!(f, "artifact size mismatch: expected {expected}, got {actual}")
            }
            UpdateError::ArtifactHashMismatch => write!(f, "artifact SHA-256 mismatch"),
            UpdateError::InvalidTransition { state, action } => {
                write!(f, "cannot {action} while update state is {state}")
            }
            UpdateError::Io(m) => write!(f, "update io error: {m}"),
        }
    }
}
impl std::error::Error for UpdateError {}
pub type UpdateResult<T> = std::result::Result<T, UpdateError>;

fn parse_err(msg: impl Into<String>) -> UpdateError {
    UpdateError::Parse(msg.into())
}

// ----------------------------------------------------------------- version

/// Semver-ish version: `major[.minor[.patch]][-prerelease][+build]`.
/// Build metadata is validated then dropped (semver precedence ignores
/// it). Ordering follows semver: numeric core, a release outranks its
/// prereleases, prerelease segments compare numerically when numeric.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Version {
    pub major: u32,
    pub minor: u32,
    pub patch: u32,
    pub prerelease: Option<String>,
}

impl Version {
    pub fn parse(s: &str) -> UpdateResult<Version> {
        let bad = || parse_err(format!("invalid version {s:?}"));
        if s.is_empty() || s.len() > 64 || s.trim() != s {
            return Err(bad());
        }
        let (rest, build) = match s.split_once('+') {
            Some((r, b)) => (r, Some(b)),
            None => (s, None),
        };
        if let Some(b) = build {
            if b.is_empty() || !b.split('.').all(valid_ident) {
                return Err(bad());
            }
        }
        let (core, prerelease) = match rest.split_once('-') {
            Some((c, p)) => (c, Some(p.to_string())),
            None => (rest, None),
        };
        if let Some(p) = &prerelease {
            if p.is_empty()
                || !p.split('.').all(|seg| {
                    valid_ident(seg)
                        && !(seg.len() > 1 && seg.starts_with('0') && seg.bytes().all(|b| b.is_ascii_digit()))
                })
            {
                return Err(bad());
            }
        }
        let parts: Vec<&str> = core.split('.').collect();
        if parts.is_empty() || parts.len() > 3 {
            return Err(bad());
        }
        let mut nums = [0u32; 3];
        for (i, part) in parts.iter().enumerate() {
            if part.is_empty()
                || !part.bytes().all(|b| b.is_ascii_digit())
                || (part.len() > 1 && part.starts_with('0'))
            {
                return Err(bad());
            }
            nums[i] = part.parse::<u32>().map_err(|_| bad())?;
        }
        Ok(Version { major: nums[0], minor: nums[1], patch: nums[2], prerelease })
    }
}

fn valid_ident(seg: &str) -> bool {
    !seg.is_empty() && seg.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

impl fmt::Display for Version {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}.{}.{}", self.major, self.minor, self.patch)?;
        if let Some(p) = &self.prerelease {
            write!(f, "-{p}")?;
        }
        Ok(())
    }
}

impl Ord for Version {
    fn cmp(&self, other: &Self) -> Ordering {
        (self.major, self.minor, self.patch)
            .cmp(&(other.major, other.minor, other.patch))
            .then_with(|| match (&self.prerelease, &other.prerelease) {
                (None, None) => Ordering::Equal,
                (None, Some(_)) => Ordering::Greater,
                (Some(_), None) => Ordering::Less,
                (Some(a), Some(b)) => cmp_prerelease(a, b),
            })
    }
}
impl PartialOrd for Version {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

fn cmp_prerelease(a: &str, b: &str) -> Ordering {
    let mut ai = a.split('.');
    let mut bi = b.split('.');
    loop {
        match (ai.next(), bi.next()) {
            (None, None) => return Ordering::Equal,
            (None, Some(_)) => return Ordering::Less,
            (Some(_), None) => return Ordering::Greater,
            (Some(x), Some(y)) => {
                let ord = match (x.parse::<u64>(), y.parse::<u64>()) {
                    (Ok(xn), Ok(yn)) => xn.cmp(&yn),
                    // Numeric segments sort before alphanumeric (semver).
                    (Ok(_), Err(_)) => Ordering::Less,
                    (Err(_), Ok(_)) => Ordering::Greater,
                    (Err(_), Err(_)) => x.cmp(y),
                };
                if ord != Ordering::Equal {
                    return ord;
                }
            }
        }
    }
}

// ----------------------------------------------------------------- channel

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Channel {
    Stable,
    Beta,
}

impl Channel {
    pub fn parse(s: &str) -> UpdateResult<Channel> {
        match s {
            "stable" => Ok(Channel::Stable),
            "beta" => Ok(Channel::Beta),
            _ => Err(parse_err(format!("invalid channel {s:?}"))),
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Channel::Stable => "stable",
            Channel::Beta => "beta",
        }
    }
    /// May an install on `self` accept a manifest for `manifest`?
    /// Beta installs also take stable (so a beta user is never stranded
    /// behind a stable security release); stable never takes beta.
    pub fn accepts(self, manifest: Channel) -> bool {
        self == manifest || self == Channel::Beta
    }
}

/// Platform string used in artifact selection, e.g. `linux-x86_64`.
/// The release process must publish exactly these strings.
pub fn current_platform() -> &'static str {
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    { "linux-x86_64" }
    #[cfg(all(target_os = "linux", target_arch = "aarch64"))]
    { "linux-aarch64" }
    #[cfg(all(target_os = "windows", target_arch = "x86_64"))]
    { "windows-x86_64" }
    #[cfg(all(target_os = "windows", target_arch = "aarch64"))]
    { "windows-aarch64" }
    #[cfg(all(target_os = "macos", target_arch = "x86_64"))]
    { "macos-x86_64" }
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    { "macos-aarch64" }
    #[cfg(not(any(
        all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")),
        all(target_os = "windows", any(target_arch = "x86_64", target_arch = "aarch64")),
        all(target_os = "macos", any(target_arch = "x86_64", target_arch = "aarch64")),
    )))]
    { "unknown" }
}

// ---------------------------------------------------------------- manifest

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Artifact {
    pub platform: String,
    pub url: String,
    /// Lowercase hex SHA-256 of the artifact bytes.
    pub sha256: String,
    pub size: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Manifest {
    pub schema: u64,
    pub version: Version,
    pub channel: Channel,
    pub released_unix: i64,
    pub expires_unix: i64,
    /// Installs older than this are unsupported: the offer becomes
    /// mandatory. Must be <= `version` (checked at parse).
    pub min_supported_version: Option<Version>,
    /// Security release: urgent UI treatment + shorter check cadence.
    pub security: bool,
    /// Signed allowance to install a version *below* the running one
    /// (broken-release recovery). Absent/false = downgrades refused.
    pub allow_downgrade: bool,
    pub key_id: String,
    pub artifacts: Vec<Artifact>,
    /// Lowercase hex Ed25519 signature over `signing_payload()`.
    pub signature: String,
}

const MANIFEST_FIELDS: &[&str] = &[
    "schema", "version", "channel", "released_unix", "expires_unix",
    "min_supported_version", "security", "allow_downgrade", "key_id",
    "artifacts", "signature",
];
const ARTIFACT_FIELDS: &[&str] = &["platform", "url", "sha256", "size"];

impl Manifest {
    /// Strict parse: required fields, exact types, no unknown fields,
    /// bounded sizes. A manifest that parses is *well-formed*, not yet
    /// *trusted* — call `evaluate` (or at least `verify_signature`)
    /// before believing any field.
    pub fn parse(text: &str) -> UpdateResult<Manifest> {
        if text.len() > MAX_MANIFEST_BYTES {
            return Err(parse_err("manifest too large"));
        }
        let v: Value = serde_json::from_str(text).map_err(|e| parse_err(e.to_string()))?;
        let obj = v.as_object().ok_or_else(|| parse_err("manifest is not an object"))?;
        for k in obj.keys() {
            if !MANIFEST_FIELDS.contains(&k.as_str()) {
                return Err(parse_err(format!("unknown field {k:?}")));
            }
        }
        let schema = req_u64(&v, "schema")?;
        if schema != MANIFEST_SCHEMA {
            return Err(UpdateError::UnsupportedSchema(schema));
        }
        let version = Version::parse(req_str(&v, "version")?)?;
        let channel = Channel::parse(req_str(&v, "channel")?)?;
        let released_unix = req_i64(&v, "released_unix")?;
        let expires_unix = req_i64(&v, "expires_unix")?;
        if released_unix <= 0 || expires_unix <= released_unix {
            return Err(parse_err("released/expires timestamps out of order"));
        }
        if expires_unix - released_unix > MAX_VALIDITY_SECS {
            return Err(parse_err("manifest validity window too long"));
        }
        let min_supported_version = match v.get("min_supported_version") {
            None | Some(Value::Null) => None,
            Some(Value::String(s)) => Some(Version::parse(s)?),
            Some(_) => return Err(parse_err("min_supported_version must be a string")),
        };
        if let Some(min) = &min_supported_version {
            if *min > version {
                return Err(parse_err("min_supported_version above version"));
            }
        }
        let security = opt_bool(&v, "security")?;
        let allow_downgrade = opt_bool(&v, "allow_downgrade")?;
        let key_id = req_str(&v, "key_id")?.to_string();
        if key_id.is_empty() || key_id.len() > 64 || !key_id.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b)) {
            return Err(parse_err("invalid key_id"));
        }
        let raw_artifacts = v
            .get("artifacts")
            .and_then(Value::as_array)
            .ok_or_else(|| parse_err("artifacts must be an array"))?;
        if raw_artifacts.is_empty() || raw_artifacts.len() > MAX_ARTIFACTS {
            return Err(parse_err("artifacts count out of range"));
        }
        let mut artifacts = Vec::with_capacity(raw_artifacts.len());
        for raw in raw_artifacts {
            artifacts.push(parse_artifact(raw)?);
        }
        let mut platforms: Vec<&str> = artifacts.iter().map(|a| a.platform.as_str()).collect();
        platforms.sort_unstable();
        if platforms.windows(2).any(|w| w[0] == w[1]) {
            return Err(parse_err("duplicate artifact platform"));
        }
        let signature = req_str(&v, "signature")?.to_ascii_lowercase();
        if signature.len() != 128 || from_hex(&signature).map_or(true, |b| b.len() != 64) {
            return Err(parse_err("signature must be 64 bytes hex"));
        }
        Ok(Manifest {
            schema, version, channel, released_unix, expires_unix,
            min_supported_version, security, allow_downgrade, key_id,
            artifacts, signature,
        })
    }

    /// Serialise back to the wire format (release tooling + tests).
    pub fn to_json(&self) -> Value {
        json!({
            "schema": self.schema,
            "version": self.version.to_string(),
            "channel": self.channel.as_str(),
            "released_unix": self.released_unix,
            "expires_unix": self.expires_unix,
            "min_supported_version": self.min_supported_version.as_ref().map(|v| v.to_string()),
            "security": self.security,
            "allow_downgrade": self.allow_downgrade,
            "key_id": self.key_id,
            "artifacts": self.artifacts.iter().map(|a| json!({
                "platform": a.platform, "url": a.url,
                "sha256": a.sha256, "size": a.size,
            })).collect::<Vec<_>>(),
            "signature": self.signature,
        })
    }

    /// Deterministic bytes that the signature covers: everything except
    /// the signature itself, length-prefixed binary encoding under a
    /// domain separator. Deliberately NOT re-serialised JSON (key
    /// order / whitespace / number formatting must not matter), and
    /// artifacts are sorted by platform so array order cannot matter.
    pub fn signing_payload(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(512);
        out.extend_from_slice(SIGNING_DOMAIN);
        put_u64(&mut out, self.schema);
        put_str(&mut out, &self.version.to_string());
        put_str(&mut out, self.channel.as_str());
        put_i64(&mut out, self.released_unix);
        put_i64(&mut out, self.expires_unix);
        match &self.min_supported_version {
            None => out.push(0),
            Some(v) => { out.push(1); put_str(&mut out, &v.to_string()); }
        }
        out.push(self.security as u8);
        out.push(self.allow_downgrade as u8);
        put_str(&mut out, &self.key_id);
        let mut artifacts: Vec<&Artifact> = self.artifacts.iter().collect();
        artifacts.sort_by(|a, b| a.platform.cmp(&b.platform));
        put_u64(&mut out, artifacts.len() as u64);
        for a in artifacts {
            put_str(&mut out, &a.platform);
            put_str(&mut out, &a.url);
            put_str(&mut out, &a.sha256);
            put_u64(&mut out, a.size);
        }
        out
    }

    /// Verify the signature against an explicit key list (tests,
    /// rotation rehearsal). Production callers use
    /// `verify_signature_pinned`.
    pub fn verify_signature(&self, keys: &[PinnedKey]) -> UpdateResult<()> {
        let key = keys
            .iter()
            .find(|k| k.key_id == self.key_id)
            .ok_or_else(|| UpdateError::UnknownKey(self.key_id.clone()))?;
        let verifying = VerifyingKey::from_bytes(&key.public_key)
            .map_err(|_| UpdateError::BadSignature)?;
        let sig_bytes = from_hex(&self.signature).map_err(|_| UpdateError::BadSignature)?;
        let sig_arr: [u8; 64] = sig_bytes.try_into().map_err(|_| UpdateError::BadSignature)?;
        // verify_strict additionally rejects small-order public keys /
        // R components (the placeholder key can never verify).
        verifying
            .verify_strict(&self.signing_payload(), &Signature::from_bytes(&sig_arr))
            .map_err(|_| UpdateError::BadSignature)
    }

    pub fn verify_signature_pinned(&self) -> UpdateResult<()> {
        self.verify_signature(PINNED_KEYS)
    }

    pub fn artifact_for(&self, platform: &str) -> Option<&Artifact> {
        self.artifacts.iter().find(|a| a.platform.eq_ignore_ascii_case(platform))
    }
}

fn parse_artifact(v: &Value) -> UpdateResult<Artifact> {
    let obj = v.as_object().ok_or_else(|| parse_err("artifact is not an object"))?;
    for k in obj.keys() {
        if !ARTIFACT_FIELDS.contains(&k.as_str()) {
            return Err(parse_err(format!("unknown artifact field {k:?}")));
        }
    }
    let platform = req_str(v, "platform")?.to_ascii_lowercase();
    if platform.is_empty()
        || platform.len() > 32
        || !platform.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
    {
        return Err(parse_err("invalid artifact platform"));
    }
    let url = req_str(v, "url")?.to_string();
    validate_https_url(&url)?;
    let sha256 = req_str(v, "sha256")?.to_ascii_lowercase();
    if sha256.len() != 64 || from_hex(&sha256).map_or(true, |b| b.len() != 32) {
        return Err(parse_err("artifact sha256 must be 32 bytes hex"));
    }
    let size = req_u64(v, "size")?;
    if size == 0 || size > MAX_ARTIFACT_SIZE {
        return Err(parse_err("artifact size out of range"));
    }
    Ok(Artifact { platform, url, sha256, size })
}

/// Artifact/manifest URLs are HTTPS-only, with a real host and no
/// embedded credentials. (The signature is the trust anchor; TLS is
/// defence in depth and protects the download's confidentiality.)
fn validate_https_url(url: &str) -> UpdateResult<()> {
    let bad = || parse_err("url must be https with a host and no credentials");
    if url.len() > 2048 || url.bytes().any(|b| b.is_ascii_whitespace() || b.is_ascii_control()) {
        return Err(bad());
    }
    let rest = url.strip_prefix("https://").ok_or_else(bad)?;
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    if host.is_empty() || host.contains('@') || !host.contains('.') && host != "localhost" {
        return Err(bad());
    }
    Ok(())
}

fn req_str<'a>(v: &'a Value, key: &str) -> UpdateResult<&'a str> {
    v.get(key).and_then(Value::as_str).ok_or_else(|| parse_err(format!("{key} must be a string")))
}
fn req_u64(v: &Value, key: &str) -> UpdateResult<u64> {
    v.get(key).and_then(Value::as_u64).ok_or_else(|| parse_err(format!("{key} must be an unsigned integer")))
}
fn req_i64(v: &Value, key: &str) -> UpdateResult<i64> {
    v.get(key).and_then(Value::as_i64).ok_or_else(|| parse_err(format!("{key} must be an integer")))
}
fn opt_bool(v: &Value, key: &str) -> UpdateResult<bool> {
    match v.get(key) {
        None | Some(Value::Null) => Ok(false),
        Some(Value::Bool(b)) => Ok(*b),
        Some(_) => Err(parse_err(format!("{key} must be a boolean"))),
    }
}

fn put_u64(out: &mut Vec<u8>, n: u64) {
    out.extend_from_slice(&n.to_be_bytes());
}
fn put_i64(out: &mut Vec<u8>, n: i64) {
    out.extend_from_slice(&n.to_be_bytes());
}
fn put_str(out: &mut Vec<u8>, s: &str) {
    out.extend_from_slice(&(s.len() as u32).to_be_bytes());
    out.extend_from_slice(s.as_bytes());
}

// ---------------------------------------------------------------- evaluate

/// The newest manifest this install has accepted (offered or applied).
/// The shell persists this in the profile and passes it back on every
/// check; it is the anti-freeze/anti-replay anchor. Record it when an
/// offer is accepted, not merely when bytes were fetched, so a
/// dismissed-but-not-applied offer can be re-offered (same
/// `released_unix` + version is explicitly allowed through).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SeenManifest {
    pub version: Version,
    pub released_unix: i64,
}

#[derive(Debug, Clone)]
pub struct UpdateContext {
    pub current_version: Version,
    pub channel: Channel,
    pub platform: String,
    pub now_unix: i64,
    pub last_seen: Option<SeenManifest>,
}

/// A verified, policy-approved update ready to offer/download.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdateOffer {
    pub version: Version,
    pub channel: Channel,
    pub released_unix: i64,
    pub expires_unix: i64,
    pub security: bool,
    /// True when the running version is below `min_supported_version`
    /// or this is a security release: UI should not offer "skip".
    pub mandatory: bool,
    /// True only for a signed `allow_downgrade` recovery release.
    pub downgrade: bool,
    pub artifact: Artifact,
}

impl Manifest {
    /// Full trust decision against the pinned keys.
    pub fn evaluate(&self, ctx: &UpdateContext) -> UpdateResult<UpdateOffer> {
        self.evaluate_with_keys(ctx, PINNED_KEYS)
    }

    pub fn evaluate_with_keys(&self, ctx: &UpdateContext, keys: &[PinnedKey]) -> UpdateResult<UpdateOffer> {
        // 1. Signature first: no other field is believed before this.
        self.verify_signature(keys)?;
        // 2. Channel gating.
        if !ctx.channel.accepts(self.channel) {
            return Err(UpdateError::WrongChannel { manifest: self.channel, install: ctx.channel });
        }
        // 3. Freshness.
        if self.released_unix > ctx.now_unix.saturating_add(MAX_CLOCK_SKEW_SECS) {
            return Err(UpdateError::NotYetValid);
        }
        if ctx.now_unix > self.expires_unix {
            return Err(UpdateError::Expired);
        }
        if let Some(seen) = &ctx.last_seen {
            let same_manifest =
                self.released_unix == seen.released_unix && self.version == seen.version;
            if self.released_unix < seen.released_unix
                || (self.released_unix == seen.released_unix && !same_manifest)
            {
                return Err(UpdateError::StaleManifest);
            }
            // A version below the last seen is a replay unless this is a
            // fresher, explicitly signed downgrade (recovery) manifest.
            if self.version < seen.version
                && !(self.allow_downgrade && self.released_unix > seen.released_unix)
            {
                return Err(UpdateError::StaleManifest);
            }
        }
        // 4. Anti-rollback against the running version.
        let downgrade = match self.version.cmp(&ctx.current_version) {
            Ordering::Equal => return Err(UpdateError::UpToDate),
            Ordering::Less => {
                if !self.allow_downgrade {
                    return Err(UpdateError::Rollback {
                        offered: self.version.clone(),
                        current: ctx.current_version.clone(),
                    });
                }
                true
            }
            Ordering::Greater => false,
        };
        // 5. Platform artifact.
        let artifact = self
            .artifact_for(&ctx.platform)
            .cloned()
            .ok_or_else(|| UpdateError::NoArtifactForPlatform(ctx.platform.clone()))?;
        let mandatory = self.security
            || self
                .min_supported_version
                .as_ref()
                .map_or(false, |min| ctx.current_version < *min);
        Ok(UpdateOffer {
            version: self.version.clone(),
            channel: self.channel,
            released_unix: self.released_unix,
            expires_unix: self.expires_unix,
            security: self.security,
            mandatory,
            downgrade,
            artifact,
        })
    }
}

// ------------------------------------------------------- artifact checking

/// Verify downloaded bytes against the signed size + SHA-256.
pub fn verify_artifact_bytes(artifact: &Artifact, bytes: &[u8]) -> UpdateResult<()> {
    if bytes.len() as u64 != artifact.size {
        return Err(UpdateError::ArtifactSizeMismatch {
            expected: artifact.size,
            actual: bytes.len() as u64,
        });
    }
    let digest = Sha256::digest(bytes);
    check_digest(artifact, &digest)
}

/// Streaming variant for the staged download file: hashes in 64 KiB
/// chunks (never buffers the bundle) and aborts as soon as the stream
/// exceeds the signed size, so a hostile server cannot fill the disk
/// through the verifier. Returns bytes consumed.
pub fn verify_artifact_reader<R: Read>(artifact: &Artifact, mut reader: R) -> UpdateResult<u64> {
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    let mut total: u64 = 0;
    loop {
        let n = reader.read(&mut buf).map_err(|e| UpdateError::Io(e.to_string()))?;
        if n == 0 {
            break;
        }
        total = total.saturating_add(n as u64);
        if total > artifact.size {
            return Err(UpdateError::ArtifactSizeMismatch { expected: artifact.size, actual: total });
        }
        hasher.update(&buf[..n]);
    }
    if total != artifact.size {
        return Err(UpdateError::ArtifactSizeMismatch { expected: artifact.size, actual: total });
    }
    check_digest(artifact, &hasher.finalize())?;
    Ok(total)
}

pub fn verify_artifact_file(artifact: &Artifact, path: &Path) -> UpdateResult<u64> {
    let file = std::fs::File::open(path)
        .map_err(|e| UpdateError::Io(format!("{}: {e}", path.display())))?;
    verify_artifact_reader(artifact, std::io::BufReader::new(file))
}

fn check_digest(artifact: &Artifact, digest: &[u8]) -> UpdateResult<()> {
    let expected = from_hex(&artifact.sha256).map_err(|_| UpdateError::ArtifactHashMismatch)?;
    if constant_time_eq(&expected, digest) {
        Ok(())
    } else {
        Err(UpdateError::ArtifactHashMismatch)
    }
}

// ------------------------------------------------------------ state machine

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdateState {
    Idle,
    Available,
    Downloading { downloaded: u64 },
    Verified,
    ReadyToApply,
    Failed { reason: String },
}

impl UpdateState {
    pub fn name(&self) -> &'static str {
        match self {
            UpdateState::Idle => "idle",
            UpdateState::Available => "available",
            UpdateState::Downloading { .. } => "downloading",
            UpdateState::Verified => "verified",
            UpdateState::ReadyToApply => "ready-to-apply",
            UpdateState::Failed { .. } => "failed",
        }
    }
}

/// Staging state machine. Pure transitions; the shell performs the
/// network fetch and executes the apply plan. Any verification failure
/// lands in `Failed` with the offer retained for a retry.
#[derive(Debug, Clone)]
pub struct Updater {
    state: UpdateState,
    offer: Option<UpdateOffer>,
    staged_path: Option<PathBuf>,
}

impl Default for Updater {
    fn default() -> Self {
        Self::new()
    }
}

impl Updater {
    pub fn new() -> Updater {
        Updater { state: UpdateState::Idle, offer: None, staged_path: None }
    }
    pub fn state(&self) -> &UpdateState {
        &self.state
    }
    pub fn offer(&self) -> Option<&UpdateOffer> {
        self.offer.as_ref()
    }
    pub fn staged_path(&self) -> Option<&Path> {
        self.staged_path.as_deref()
    }

    fn invalid(&self, action: &'static str) -> UpdateError {
        UpdateError::InvalidTransition { state: self.state.name(), action }
    }

    /// A newer offer may supersede an un-downloaded or failed one, but
    /// never yanks an in-flight download/verified staging: the shell
    /// must `reset()` first (e.g. security supersede), making the
    /// interruption explicit.
    pub fn offer_received(&mut self, offer: UpdateOffer) -> UpdateResult<()> {
        match self.state {
            UpdateState::Idle | UpdateState::Available | UpdateState::Failed { .. } => {
                self.offer = Some(offer);
                self.staged_path = None;
                self.state = UpdateState::Available;
                Ok(())
            }
            _ => Err(self.invalid("accept offer")),
        }
    }

    pub fn begin_download(&mut self) -> UpdateResult<()> {
        match self.state {
            UpdateState::Available => {
                self.state = UpdateState::Downloading { downloaded: 0 };
                Ok(())
            }
            _ => Err(self.invalid("begin download")),
        }
    }

    pub fn download_progress(&mut self, downloaded: u64) -> UpdateResult<()> {
        match self.state {
            UpdateState::Downloading { downloaded: prev } => {
                if downloaded < prev {
                    return Err(self.invalid("report regressing progress"));
                }
                if let Some(offer) = &self.offer {
                    if downloaded > offer.artifact.size {
                        let reason = format!(
                            "download exceeded signed size {}",
                            offer.artifact.size
                        );
                        self.state = UpdateState::Failed { reason: reason.clone() };
                        return Err(UpdateError::ArtifactSizeMismatch {
                            expected: offer.artifact.size,
                            actual: downloaded,
                        });
                    }
                }
                self.state = UpdateState::Downloading { downloaded };
                Ok(())
            }
            _ => Err(self.invalid("report progress")),
        }
    }

    /// Download finished: verify the staged file against the signed
    /// hash/size. Mismatch => `Failed`, staged path not retained.
    pub fn complete_download(&mut self, staged: PathBuf) -> UpdateResult<()> {
        if !matches!(self.state, UpdateState::Downloading { .. }) {
            return Err(self.invalid("complete download"));
        }
        let offer = self.offer.clone().ok_or_else(|| self.invalid("complete download"))?;
        match verify_artifact_file(&offer.artifact, &staged) {
            Ok(_) => {
                self.staged_path = Some(staged);
                self.state = UpdateState::Verified;
                Ok(())
            }
            Err(e) => {
                self.staged_path = None;
                self.state = UpdateState::Failed { reason: e.to_string() };
                Err(e)
            }
        }
    }

    pub fn mark_ready(&mut self) -> UpdateResult<()> {
        match self.state {
            UpdateState::Verified => {
                self.state = UpdateState::ReadyToApply;
                Ok(())
            }
            _ => Err(self.invalid("mark ready")),
        }
    }

    /// Rename-swap plan for the shell to execute (see `plan_apply`).
    /// `staged_dir` is the extracted new install tree, sibling of
    /// `install_dir`. State is unchanged; call `applied()` after the
    /// shell confirms the new version launched.
    pub fn apply_plan(&self, install_dir: &Path, staged_dir: &Path, current: &Version) -> UpdateResult<ApplyPlan> {
        if self.state != UpdateState::ReadyToApply {
            return Err(self.invalid("plan apply"));
        }
        let offer = self.offer.as_ref().ok_or_else(|| self.invalid("plan apply"))?;
        plan_apply(install_dir, staged_dir, current, &offer.version)
    }

    pub fn applied(&mut self) -> UpdateResult<()> {
        match self.state {
            UpdateState::ReadyToApply => {
                self.reset();
                Ok(())
            }
            _ => Err(self.invalid("mark applied")),
        }
    }

    pub fn fail(&mut self, reason: impl Into<String>) -> UpdateResult<()> {
        match self.state {
            UpdateState::Idle => Err(self.invalid("fail")),
            _ => {
                self.state = UpdateState::Failed { reason: reason.into() };
                Ok(())
            }
        }
    }

    /// Failed -> Available for a fresh download attempt.
    pub fn retry(&mut self) -> UpdateResult<()> {
        match self.state {
            UpdateState::Failed { .. } if self.offer.is_some() => {
                self.staged_path = None;
                self.state = UpdateState::Available;
                Ok(())
            }
            _ => Err(self.invalid("retry")),
        }
    }

    pub fn reset(&mut self) {
        self.state = UpdateState::Idle;
        self.offer = None;
        self.staged_path = None;
    }
}

// --------------------------------------------------------------- apply plan

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ApplyStep {
    Rename { from: PathBuf, to: PathBuf },
    RemoveDir { path: PathBuf },
    /// fsync the directory so the renames survive a power loss.
    SyncDir { path: PathBuf },
    /// Relaunch from the (new) install dir; shell resolves the exe.
    Relaunch { install_dir: PathBuf },
}

/// Rename-swap apply plan. No step is executed here. Layout: the new
/// tree is extracted to a sibling of the install dir (same filesystem,
/// so renames are atomic); the old tree is renamed aside, not deleted,
/// and only removed (`cleanup_steps`) after the new version has
/// launched healthy. `rollback_steps` restore it if it has not.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApplyPlan {
    pub install_dir: PathBuf,
    pub staged_dir: PathBuf,
    pub backup_dir: PathBuf,
    pub steps: Vec<ApplyStep>,
    pub rollback_steps: Vec<ApplyStep>,
    pub cleanup_steps: Vec<ApplyStep>,
}

pub fn plan_apply(
    install_dir: &Path,
    staged_dir: &Path,
    current: &Version,
    new: &Version,
) -> UpdateResult<ApplyPlan> {
    let bad = |m: &str| parse_err(format!("apply plan: {m}"));
    let parent = install_dir.parent().ok_or_else(|| bad("install dir has no parent"))?;
    let name = install_dir
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| bad("install dir has no name"))?;
    if staged_dir.parent() != Some(parent) {
        return Err(bad("staged dir must be a sibling of install dir (same filesystem)"));
    }
    if staged_dir == install_dir {
        return Err(bad("staged dir equals install dir"));
    }
    let backup_dir = parent.join(format!("{name}.oxide-backup-{current}"));
    let failed_dir = parent.join(format!("{name}.oxide-failed-{new}"));
    if backup_dir == staged_dir || failed_dir == staged_dir {
        return Err(bad("staged dir collides with backup/failed dir"));
    }
    let steps = vec![
        ApplyStep::Rename { from: install_dir.to_path_buf(), to: backup_dir.clone() },
        ApplyStep::Rename { from: staged_dir.to_path_buf(), to: install_dir.to_path_buf() },
        ApplyStep::SyncDir { path: parent.to_path_buf() },
        ApplyStep::Relaunch { install_dir: install_dir.to_path_buf() },
    ];
    let rollback_steps = vec![
        ApplyStep::Rename { from: install_dir.to_path_buf(), to: failed_dir },
        ApplyStep::Rename { from: backup_dir.clone(), to: install_dir.to_path_buf() },
        ApplyStep::SyncDir { path: parent.to_path_buf() },
        ApplyStep::Relaunch { install_dir: install_dir.to_path_buf() },
    ];
    let cleanup_steps = vec![
        ApplyStep::RemoveDir { path: backup_dir.clone() },
        ApplyStep::SyncDir { path: parent.to_path_buf() },
    ];
    Ok(ApplyPlan {
        install_dir: install_dir.to_path_buf(),
        staged_dir: staged_dir.to_path_buf(),
        backup_dir,
        steps,
        rollback_steps,
        cleanup_steps,
    })
}

// ------------------------------------------------------------- check policy

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CheckPolicy {
    pub interval_secs: u64,
    /// Delay is spread ±jitter/2 around the interval so installs do
    /// not check in lockstep (load + timing-correlation hygiene).
    pub jitter_secs: u64,
}

/// Normal cadence. Chromium security releases land roughly weekly with
/// out-of-band fixes; 6 h keeps worst-case exposure small without
/// chatty polling. See docs/UPDATER.md on the CEF cadence duty.
pub const DEFAULT_CHECK_POLICY: CheckPolicy = CheckPolicy { interval_secs: 6 * 60 * 60, jitter_secs: 60 * 60 };
/// While a security update is known but not yet applied.
pub const SECURITY_CHECK_POLICY: CheckPolicy = CheckPolicy { interval_secs: 60 * 60, jitter_secs: 10 * 60 };

pub fn policy_for(security_pending: bool) -> CheckPolicy {
    if security_pending { SECURITY_CHECK_POLICY } else { DEFAULT_CHECK_POLICY }
}

/// Delay until the next check. `entropy` must be a locally generated
/// random u64 stored in the profile (stable across restarts, never
/// sent anywhere, NOT derived from any device/user identifier).
pub fn next_delay_secs(policy: CheckPolicy, entropy: u64) -> u64 {
    let jitter = policy.jitter_secs.min(policy.interval_secs);
    if jitter == 0 {
        return policy.interval_secs;
    }
    let spread = entropy % (jitter + 1);
    policy.interval_secs - jitter / 2 + spread
}

pub fn check_due(last_check_unix: Option<i64>, now_unix: i64, policy: CheckPolicy, entropy: u64) -> bool {
    match last_check_unix {
        None => true,
        Some(t) if t <= 0 => true,
        // Clock moved backwards: wait, don't hammer (filter_lists rule).
        Some(t) if now_unix < t => false,
        Some(t) => (now_unix - t) as u64 >= next_delay_secs(policy, entropy),
    }
}

/// Exponential backoff after failed checks: 5 min doubling, capped at
/// the normal interval, plus up to 60 s of entropy jitter.
pub fn failure_backoff_secs(consecutive_failures: u32, entropy: u64) -> u64 {
    if consecutive_failures == 0 {
        return 0;
    }
    let shift = (consecutive_failures - 1).min(16);
    let base = (5 * 60u64).saturating_mul(1u64 << shift);
    base.min(DEFAULT_CHECK_POLICY.interval_secs) + entropy % 61
}

/// The one and only update-check URL shape: a static per-channel
/// manifest. No version, platform, or identifier is sent; the same URL
/// is fetched by every install on the channel, so it is CDN-cacheable
/// and the server learns nothing beyond "some Oxide install checked".
/// (Artifact URLs inside the signed manifest are likewise static.)
pub fn manifest_url(base: &str, channel: Channel) -> UpdateResult<String> {
    let base = base.trim_end_matches('/');
    validate_https_url(&format!("{base}/manifest.json"))?;
    Ok(format!("{base}/{}/manifest.json", channel.as_str()))
}

// -------------------------------------------------------------------- tests

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto::to_hex;
    use ed25519_dalek::{Signer, SigningKey};

    const NOW: i64 = 1_800_000_000;
    const ARTIFACT_BYTES: &[u8] = b"fake oxide bundle bytes for tests";

    /// Test-only keypair from a fixed seed. Never a release key; the
    /// shipped core contains no signing code path at all.
    fn test_signing_key() -> SigningKey {
        SigningKey::from_bytes(&[0x42; 32])
    }
    fn test_keys() -> Vec<PinnedKey> {
        vec![PinnedKey {
            key_id: "test-key-1",
            public_key: test_signing_key().verifying_key().to_bytes(),
        }]
    }

    fn artifact(platform: &str) -> Artifact {
        Artifact {
            platform: platform.to_string(),
            url: format!("https://updates.example.com/oxide-1.2.0-{platform}.tar.zst"),
            sha256: to_hex(&Sha256::digest(ARTIFACT_BYTES)),
            size: ARTIFACT_BYTES.len() as u64,
        }
    }

    fn unsigned_manifest() -> Manifest {
        Manifest {
            schema: MANIFEST_SCHEMA,
            version: Version::parse("1.2.0").unwrap(),
            channel: Channel::Stable,
            released_unix: NOW - 3600,
            expires_unix: NOW + 30 * 24 * 3600,
            min_supported_version: None,
            security: false,
            allow_downgrade: false,
            key_id: "test-key-1".to_string(),
            artifacts: vec![artifact("windows-x86_64"), artifact("linux-x86_64")],
            signature: "00".repeat(64),
        }
    }

    fn signed(mut m: Manifest) -> Manifest {
        let sig = test_signing_key().sign(&m.signing_payload());
        m.signature = to_hex(&sig.to_bytes());
        m
    }

    fn ctx() -> UpdateContext {
        UpdateContext {
            current_version: Version::parse("1.1.0").unwrap(),
            channel: Channel::Stable,
            platform: "linux-x86_64".to_string(),
            now_unix: NOW,
            last_seen: None,
        }
    }

    #[test]
    fn valid_signature_accepted_and_offer_built() {
        let m = signed(unsigned_manifest());
        // Round-trip through the wire format first.
        let parsed = Manifest::parse(&m.to_json().to_string()).unwrap();
        assert_eq!(parsed, m);
        let offer = parsed.evaluate_with_keys(&ctx(), &test_keys()).unwrap();
        assert_eq!(offer.version.to_string(), "1.2.0");
        assert_eq!(offer.artifact.platform, "linux-x86_64");
        assert!(!offer.mandatory && !offer.security && !offer.downgrade);
    }

    #[test]
    fn tampered_manifest_rejected() {
        let m = signed(unsigned_manifest());
        // Every signed field, flipped after signing.
        let mut variants: Vec<Manifest> = Vec::new();
        let mut v = m.clone(); v.version = Version::parse("9.9.9").unwrap(); variants.push(v);
        let mut v = m.clone(); v.channel = Channel::Beta; variants.push(v);
        let mut v = m.clone(); v.released_unix += 1; variants.push(v);
        let mut v = m.clone(); v.expires_unix += 86_400; variants.push(v);
        let mut v = m.clone(); v.security = true; variants.push(v);
        let mut v = m.clone(); v.allow_downgrade = true; variants.push(v);
        let mut v = m.clone(); v.min_supported_version = Some(Version::parse("1.0.0").unwrap()); variants.push(v);
        let mut v = m.clone(); v.artifacts[0].url = "https://evil.example.com/x".into(); variants.push(v);
        let mut v = m.clone(); v.artifacts[0].sha256 = "00".repeat(32); variants.push(v);
        let mut v = m.clone(); v.artifacts[0].size += 1; variants.push(v);
        let mut v = m.clone(); v.signature = "11".repeat(64); variants.push(v);
        for v in variants {
            assert_eq!(v.evaluate_with_keys(&ctx(), &test_keys()), Err(UpdateError::BadSignature));
        }
    }

    #[test]
    fn wrong_key_rejected() {
        let m = signed(unsigned_manifest());
        // Known key_id, wrong key bytes.
        let wrong = vec![PinnedKey {
            key_id: "test-key-1",
            public_key: SigningKey::from_bytes(&[0x99; 32]).verifying_key().to_bytes(),
        }];
        assert_eq!(m.evaluate_with_keys(&ctx(), &wrong), Err(UpdateError::BadSignature));
        // Unknown key_id.
        let mut m2 = m.clone();
        m2.key_id = "attacker-key".into();
        assert!(matches!(
            m2.evaluate_with_keys(&ctx(), &test_keys()),
            Err(UpdateError::UnknownKey(_))
        ));
        // Pinned placeholder keys reject everything (fail closed).
        assert!(!UPDATER_PRODUCTION_READY);
        assert!(m.evaluate(&ctx()).is_err());
    }

    #[test]
    fn key_rotation_list_accepts_either_key() {
        // Manifest signed by the *second* key in the pinned list.
        let new_key = SigningKey::from_bytes(&[0x77; 32]);
        let mut m = unsigned_manifest();
        m.key_id = "test-key-2".into();
        m.signature = to_hex(&new_key.sign(&m.signing_payload()).to_bytes());
        let mut keys = test_keys();
        keys.push(PinnedKey { key_id: "test-key-2", public_key: new_key.verifying_key().to_bytes() });
        assert!(m.evaluate_with_keys(&ctx(), &keys).is_ok());
        // Once the old key is dropped, its manifests are refused.
        let old = signed(unsigned_manifest());
        assert!(matches!(
            old.evaluate_with_keys(&ctx(), &keys[1..]),
            Err(UpdateError::UnknownKey(_))
        ));
    }

    #[test]
    fn rollback_and_up_to_date_rejected() {
        let mut m = unsigned_manifest();
        m.version = Version::parse("1.0.0").unwrap();
        let m = signed(m);
        assert!(matches!(
            m.evaluate_with_keys(&ctx(), &test_keys()),
            Err(UpdateError::Rollback { .. })
        ));
        let mut m = unsigned_manifest();
        m.version = Version::parse("1.1.0").unwrap();
        let m = signed(m);
        assert_eq!(m.evaluate_with_keys(&ctx(), &test_keys()), Err(UpdateError::UpToDate));
    }

    #[test]
    fn signed_downgrade_allowed_only_when_fresher() {
        let mut m = unsigned_manifest();
        m.version = Version::parse("1.0.1").unwrap();
        m.allow_downgrade = true;
        m.security = true;
        let m = signed(m);
        let mut c = ctx();
        c.last_seen = Some(SeenManifest {
            version: Version::parse("1.2.0").unwrap(),
            released_unix: NOW - 7200,
        });
        let offer = m.evaluate_with_keys(&c, &test_keys()).unwrap();
        assert!(offer.downgrade && offer.mandatory);
        // Same downgrade manifest replayed after a newer one was seen.
        c.last_seen = Some(SeenManifest {
            version: Version::parse("1.2.0").unwrap(),
            released_unix: NOW - 60,
        });
        assert_eq!(m.evaluate_with_keys(&c, &test_keys()), Err(UpdateError::StaleManifest));
    }

    #[test]
    fn stale_replay_and_freeze_rejected() {
        let m = signed(unsigned_manifest()); // 1.2.0, released NOW-3600
        let mut c = ctx();
        // Newer manifest already seen.
        c.last_seen = Some(SeenManifest {
            version: Version::parse("1.3.0").unwrap(),
            released_unix: NOW - 60,
        });
        assert_eq!(m.evaluate_with_keys(&c, &test_keys()), Err(UpdateError::StaleManifest));
        // Same release time, different version: equivocation.
        c.last_seen = Some(SeenManifest {
            version: Version::parse("1.2.1").unwrap(),
            released_unix: NOW - 3600,
        });
        assert_eq!(m.evaluate_with_keys(&c, &test_keys()), Err(UpdateError::StaleManifest));
        // Identical manifest re-offered (dismissed, not applied): fine.
        c.last_seen = Some(SeenManifest {
            version: Version::parse("1.2.0").unwrap(),
            released_unix: NOW - 3600,
        });
        assert!(m.evaluate_with_keys(&c, &test_keys()).is_ok());
    }

    #[test]
    fn expired_and_future_manifests_rejected() {
        let mut m = unsigned_manifest();
        m.released_unix = NOW - 40 * 24 * 3600;
        m.expires_unix = NOW - 3600;
        let m = signed(m);
        assert_eq!(m.evaluate_with_keys(&ctx(), &test_keys()), Err(UpdateError::Expired));

        let mut m = unsigned_manifest();
        m.released_unix = NOW + MAX_CLOCK_SKEW_SECS + 1;
        m.expires_unix = m.released_unix + 3600;
        let m = signed(m);
        assert_eq!(m.evaluate_with_keys(&ctx(), &test_keys()), Err(UpdateError::NotYetValid));
    }

    #[test]
    fn channel_gating() {
        let mut m = unsigned_manifest();
        m.channel = Channel::Beta;
        let m = signed(m);
        assert!(matches!(
            m.evaluate_with_keys(&ctx(), &test_keys()),
            Err(UpdateError::WrongChannel { .. })
        ));
        let mut beta_ctx = ctx();
        beta_ctx.channel = Channel::Beta;
        assert!(m.evaluate_with_keys(&beta_ctx, &test_keys()).is_ok());
        // Beta install also accepts the stable manifest.
        let stable = signed(unsigned_manifest());
        assert!(stable.evaluate_with_keys(&beta_ctx, &test_keys()).is_ok());
    }

    #[test]
    fn platform_selection() {
        let m = signed(unsigned_manifest());
        let mut c = ctx();
        c.platform = "windows-x86_64".into();
        assert_eq!(m.evaluate_with_keys(&c, &test_keys()).unwrap().artifact.platform, "windows-x86_64");
        c.platform = "macos-aarch64".into();
        assert!(matches!(
            m.evaluate_with_keys(&c, &test_keys()),
            Err(UpdateError::NoArtifactForPlatform(_))
        ));
        assert!(!current_platform().is_empty());
    }

    #[test]
    fn min_supported_and_security_make_mandatory() {
        let mut m = unsigned_manifest();
        m.min_supported_version = Some(Version::parse("1.1.5").unwrap());
        let m = signed(m);
        assert!(m.evaluate_with_keys(&ctx(), &test_keys()).unwrap().mandatory);

        let mut m = unsigned_manifest();
        m.security = true;
        let m = signed(m);
        let offer = m.evaluate_with_keys(&ctx(), &test_keys()).unwrap();
        assert!(offer.security && offer.mandatory);
    }

    #[test]
    fn version_compare_edge_cases() {
        let v = |s: &str| Version::parse(s).unwrap();
        assert!(v("1.10.0") > v("1.9.9"));
        assert!(v("2.0.0") > v("1.999.999"));
        assert_eq!(v("1.0"), v("1.0.0"));
        assert_eq!(v("1"), v("1.0.0"));
        assert_eq!(v("1.2.3+build.5"), v("1.2.3"));
        assert!(v("1.2.3") > v("1.2.3-rc.1"));
        assert!(v("1.2.3-rc.2") > v("1.2.3-rc.1"));
        assert!(v("1.2.3-rc.10") > v("1.2.3-rc.2"));
        assert!(v("1.2.3-alpha") < v("1.2.3-alpha.1"));
        assert!(v("1.2.3-alpha.1") < v("1.2.3-alpha.beta"));
        assert!(v("1.2.3-1") < v("1.2.3-alpha")); // numeric < alphanumeric
        assert_eq!(v("1.2").to_string(), "1.2.0");
        for bad in ["", "v1.2.3", "1.2.3.4", "01.2.3", "1..2", "1.2-", "1.2+", "-1.2.3", "1.2.3-rc..1", "99999999999999999999.0.0", "1.2.3 "] {
            assert!(Version::parse(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn parse_strictness() {
        let m = signed(unsigned_manifest());
        let good = m.to_json();
        let mut bad = good.clone();
        bad["telemetry_id"] = json!("abc");
        assert!(Manifest::parse(&bad.to_string()).is_err());
        let mut bad = good.clone();
        bad["schema"] = json!(2);
        assert_eq!(Manifest::parse(&bad.to_string()), Err(UpdateError::UnsupportedSchema(2)));
        let mut bad = good.clone();
        bad["artifacts"][0]["url"] = json!("http://updates.example.com/x");
        assert!(Manifest::parse(&bad.to_string()).is_err());
        let mut bad = good.clone();
        bad["artifacts"][0]["url"] = json!("https://user:pass@updates.example.com/x");
        assert!(Manifest::parse(&bad.to_string()).is_err());
        let mut bad = good.clone();
        bad["artifacts"][1]["platform"] = json!("windows-x86_64");
        assert!(Manifest::parse(&bad.to_string()).is_err()); // duplicate platform
        let mut bad = good.clone();
        bad["signature"] = json!("abcd");
        assert!(Manifest::parse(&bad.to_string()).is_err());
        let mut bad = good.clone();
        bad["expires_unix"] = json!(NOW + 200 * 24 * 3600);
        assert!(Manifest::parse(&bad.to_string()).is_err()); // validity too long
        assert!(Manifest::parse("not json").is_err());
        assert!(Manifest::parse(&"x".repeat(MAX_MANIFEST_BYTES + 1)).is_err());
    }

    #[test]
    fn canonical_payload_ignores_json_and_array_order() {
        let m = signed(unsigned_manifest());
        let mut reordered = m.clone();
        reordered.artifacts.reverse();
        assert_eq!(m.signing_payload(), reordered.signing_payload());
        // Same manifest, different JSON key order/whitespace.
        let text = format!(
            "{{ \"signature\": {:?}, \"artifacts\": {}, \"key_id\": \"test-key-1\", \
             \"allow_downgrade\": false, \"security\": false, \
             \"min_supported_version\": null, \"expires_unix\": {}, \
             \"released_unix\": {}, \"channel\": \"stable\", \
             \"version\": \"1.2.0\", \"schema\": 1 }}",
            m.signature,
            serde_json::to_string(&m.to_json()["artifacts"]).unwrap(),
            m.expires_unix,
            m.released_unix,
        );
        let parsed = Manifest::parse(&text).unwrap();
        assert!(parsed.evaluate_with_keys(&ctx(), &test_keys()).is_ok());
    }

    #[test]
    fn artifact_verification() {
        let a = artifact("linux-x86_64");
        assert!(verify_artifact_bytes(&a, ARTIFACT_BYTES).is_ok());
        assert!(verify_artifact_reader(&a, ARTIFACT_BYTES).is_ok());
        let mut tampered = ARTIFACT_BYTES.to_vec();
        tampered[0] ^= 1;
        assert_eq!(verify_artifact_bytes(&a, &tampered), Err(UpdateError::ArtifactHashMismatch));
        assert_eq!(verify_artifact_reader(&a, &tampered[..]), Err(UpdateError::ArtifactHashMismatch));
        assert!(matches!(
            verify_artifact_bytes(&a, &ARTIFACT_BYTES[..4]),
            Err(UpdateError::ArtifactSizeMismatch { .. })
        ));
        let mut oversize = ARTIFACT_BYTES.to_vec();
        oversize.push(0);
        assert!(matches!(
            verify_artifact_reader(&a, &oversize[..]),
            Err(UpdateError::ArtifactSizeMismatch { .. })
        ));
    }

    fn offer() -> UpdateOffer {
        signed(unsigned_manifest()).evaluate_with_keys(&ctx(), &test_keys()).unwrap()
    }

    #[test]
    fn state_machine_happy_path_and_invalid_transitions() {
        let dir = std::env::temp_dir().join(format!("oxide-update-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let staged = dir.join("staged.bin");
        std::fs::write(&staged, ARTIFACT_BYTES).unwrap();

        let mut u = Updater::new();
        assert!(u.begin_download().is_err());
        assert!(u.mark_ready().is_err());
        u.offer_received(offer()).unwrap();
        assert_eq!(u.state().name(), "available");
        assert!(u.complete_download(staged.clone()).is_err());
        u.begin_download().unwrap();
        assert!(u.offer_received(offer()).is_err()); // no yanking in-flight
        u.download_progress(10).unwrap();
        assert!(u.download_progress(5).is_err()); // regression
        u.download_progress(ARTIFACT_BYTES.len() as u64).unwrap();
        u.complete_download(staged.clone()).unwrap();
        assert_eq!(u.state(), &UpdateState::Verified);
        assert_eq!(u.staged_path(), Some(staged.as_path()));
        u.mark_ready().unwrap();
        let plan = u
            .apply_plan(
                Path::new("/opt/oxide"),
                Path::new("/opt/oxide-staged-1.2.0"),
                &Version::parse("1.1.0").unwrap(),
            )
            .unwrap();
        assert_eq!(plan.backup_dir, PathBuf::from("/opt/oxide.oxide-backup-1.1.0"));
        u.applied().unwrap();
        assert_eq!(u.state(), &UpdateState::Idle);
        assert!(u.offer().is_none());
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn state_machine_verification_failure_and_retry() {
        let dir = std::env::temp_dir().join(format!("oxide-update-test-bad-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let staged = dir.join("staged.bin");
        std::fs::write(&staged, b"tampered bytes of wrong length").unwrap();

        let mut u = Updater::new();
        u.offer_received(offer()).unwrap();
        u.begin_download().unwrap();
        // Oversize progress fails the staging outright.
        assert!(u.download_progress(u64::MAX).is_err());
        assert_eq!(u.state().name(), "failed");
        u.retry().unwrap();
        u.begin_download().unwrap();
        assert!(u.complete_download(staged).is_err());
        assert_eq!(u.state().name(), "failed");
        assert!(u.staged_path().is_none());
        u.reset();
        assert_eq!(u.state(), &UpdateState::Idle);
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn apply_plan_steps_and_validation() {
        let plan = plan_apply(
            Path::new("/opt/oxide"),
            Path::new("/opt/oxide-staged-1.2.0"),
            &Version::parse("1.1.0").unwrap(),
            &Version::parse("1.2.0").unwrap(),
        )
        .unwrap();
        assert_eq!(
            plan.steps[0],
            ApplyStep::Rename {
                from: PathBuf::from("/opt/oxide"),
                to: PathBuf::from("/opt/oxide.oxide-backup-1.1.0"),
            }
        );
        assert_eq!(
            plan.steps[1],
            ApplyStep::Rename {
                from: PathBuf::from("/opt/oxide-staged-1.2.0"),
                to: PathBuf::from("/opt/oxide"),
            }
        );
        assert!(matches!(plan.steps[3], ApplyStep::Relaunch { .. }));
        // Rollback restores the backup; cleanup only removes it.
        assert_eq!(
            plan.rollback_steps[1],
            ApplyStep::Rename {
                from: PathBuf::from("/opt/oxide.oxide-backup-1.1.0"),
                to: PathBuf::from("/opt/oxide"),
            }
        );
        assert!(matches!(plan.cleanup_steps[0], ApplyStep::RemoveDir { .. }));
        // Cross-directory staging would break atomic rename.
        assert!(plan_apply(
            Path::new("/opt/oxide"),
            Path::new("/tmp/oxide-staged"),
            &Version::parse("1.1.0").unwrap(),
            &Version::parse("1.2.0").unwrap(),
        )
        .is_err());
    }

    #[test]
    fn check_policy_jitter_backoff_and_url() {
        let p = DEFAULT_CHECK_POLICY;
        for entropy in [0u64, 1, 12345, u64::MAX] {
            let d = next_delay_secs(p, entropy);
            assert!(d >= p.interval_secs - p.jitter_secs / 2);
            assert!(d <= p.interval_secs + p.jitter_secs / 2);
        }
        assert!(check_due(None, NOW, p, 7));
        assert!(!check_due(Some(NOW), NOW, p, 7));
        assert!(check_due(Some(NOW - 24 * 3600), NOW, p, 7));
        assert!(!check_due(Some(NOW + 3600), NOW, p, 7)); // clock backwards
        assert_eq!(failure_backoff_secs(0, 7), 0);
        assert!(failure_backoff_secs(1, 0) >= 300);
        assert!(failure_backoff_secs(2, 0) > failure_backoff_secs(1, 0));
        assert!(failure_backoff_secs(100, 0) <= DEFAULT_CHECK_POLICY.interval_secs + 60);
        assert_eq!(policy_for(true), SECURITY_CHECK_POLICY);
        assert_eq!(
            manifest_url("https://updates.example.com/oxide/", Channel::Stable).unwrap(),
            "https://updates.example.com/oxide/stable/manifest.json"
        );
        assert!(manifest_url("http://updates.example.com", Channel::Stable).is_err());
    }
}
