//! Per-origin site permissions (notifications, camera, microphone, …).
//!
//! This is the per-site override layer only: the global default for each
//! kind lives in `settings::Settings` (`site_notifications`, …) and is
//! passed to [`SitePermissions::effective`] by the shell. An origin with
//! no stored entry follows that global default; storing
//! [`PermissionDecision::Ask`] is represented by *removing* the entry,
//! so the JSON file only ever contains explicit allow/block choices.
//!
//! Privacy rules (same pattern as shield/downloads): decisions made in
//! a private/Tor profile go to a separate in-memory map that `to_json`
//! never emits, and a private/Tor lookup consults only that session map
//! — it does not inherit persisted decisions, so a private window
//! cannot be correlated with the standard profile's choices and never
//! writes an origin to disk. Call [`SitePermissions::clear_session`]
//! when the last private/Tor window closes. Container profiles persist
//! (see `ProfileKind::persists_to_disk`) and share this store unless
//! the shell instantiates one store per container.

use crate::error::Result;
use crate::persist::{get_arr, get_i64, get_str, load_json, save_json};
use crate::ProfileKind;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum PermissionKind {
    Notifications,
    Camera,
    Microphone,
    Location,
    Clipboard,
    Popups,
    Autoplay,
    Midi,
    Usb,
    Serial,
    Bluetooth,
}

impl PermissionKind {
    pub const ALL: [PermissionKind; 11] = [
        PermissionKind::Notifications,
        PermissionKind::Camera,
        PermissionKind::Microphone,
        PermissionKind::Location,
        PermissionKind::Clipboard,
        PermissionKind::Popups,
        PermissionKind::Autoplay,
        PermissionKind::Midi,
        PermissionKind::Usb,
        PermissionKind::Serial,
        PermissionKind::Bluetooth,
    ];

    /// Stable string used in JSON and matching the `site_*` settings
    /// keys where they exist (`microphone`, not `mic`).
    pub fn as_str(self) -> &'static str {
        match self {
            PermissionKind::Notifications => "notifications",
            PermissionKind::Camera => "camera",
            PermissionKind::Microphone => "microphone",
            PermissionKind::Location => "location",
            PermissionKind::Clipboard => "clipboard",
            PermissionKind::Popups => "popups",
            PermissionKind::Autoplay => "autoplay",
            PermissionKind::Midi => "midi",
            PermissionKind::Usb => "usb",
            PermissionKind::Serial => "serial",
            PermissionKind::Bluetooth => "bluetooth",
        }
    }

    pub fn from_str(s: &str) -> Option<Self> {
        Some(match s.trim().to_ascii_lowercase().as_str() {
            "notifications" | "notification" => PermissionKind::Notifications,
            "camera" | "video" => PermissionKind::Camera,
            "microphone" | "mic" | "audio" => PermissionKind::Microphone,
            "location" | "geolocation" => PermissionKind::Location,
            "clipboard" | "clipboard_read" | "clipboard-read" => PermissionKind::Clipboard,
            "popups" | "popup" => PermissionKind::Popups,
            "autoplay" => PermissionKind::Autoplay,
            "midi" => PermissionKind::Midi,
            "usb" => PermissionKind::Usb,
            "serial" => PermissionKind::Serial,
            "bluetooth" => PermissionKind::Bluetooth,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum PermissionDecision {
    /// No stored choice: prompt (or follow the global default).
    #[default]
    Ask,
    Allow,
    Block,
}

impl PermissionDecision {
    pub fn as_str(self) -> &'static str {
        match self {
            PermissionDecision::Ask => "ask",
            PermissionDecision::Allow => "allow",
            PermissionDecision::Block => "block",
        }
    }

    /// Parses the `ask|allow|block` strings used by `Settings`, so the
    /// shell can hand its global default straight to `effective`.
    pub fn from_str(s: &str) -> Option<Self> {
        Some(match s.trim().to_ascii_lowercase().as_str() {
            "ask" => PermissionDecision::Ask,
            "allow" | "allowed" => PermissionDecision::Allow,
            "block" | "blocked" | "deny" | "denied" => PermissionDecision::Block,
            _ => return None,
        })
    }

    pub fn is_allowed(self) -> bool {
        self == PermissionDecision::Allow
    }
}

/// One stored choice, as listed for a settings UI.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PermissionEntry {
    pub origin: String,
    pub kind: PermissionKind,
    pub decision: PermissionDecision, // Allow or Block; Ask is never stored
    pub updated_ms: i64,
}

/// Normalised origin (`scheme://host[:port]`) for a URL or an origin
/// string. Scheme/host are lowercased, userinfo/path/query/fragment
/// dropped, and the default port removed, so
/// `HTTPS://User@Example.COM:443/a?b` and `https://example.com` are
/// the same origin while `https://example.com:8443` and
/// `http://example.com` are different ones (as they should be: an
/// allow on the TLS origin must not leak to the plaintext one).
/// Only http/https have origins here; `about:`, `data:`, `blob:`,
/// `file:` etc. return `None` and can never hold a permission.
pub fn origin_of(url: &str) -> Option<String> {
    let (scheme, rest) = url.trim().split_once("://")?;
    let scheme = scheme.to_ascii_lowercase();
    if scheme != "http" && scheme != "https" {
        return None;
    }
    let authority = rest.split(['/', '?', '#']).next()?;
    let authority = authority.rsplit('@').next()?;
    if authority.is_empty() || authority.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return None;
    }
    // Split host/port, keeping IPv6 brackets for the serialised form.
    let (host, port) = if let Some(stripped) = authority.strip_prefix('[') {
        let (host, tail) = stripped.split_once(']')?;
        let port = match tail {
            "" => None,
            _ => Some(tail.strip_prefix(':')?),
        };
        (format!("[{}]", host.to_ascii_lowercase()), port)
    } else {
        match authority.rsplit_once(':') {
            Some((host, port)) if !host.is_empty() => (host.to_ascii_lowercase(), Some(port)),
            _ => (authority.to_ascii_lowercase(), None),
        }
    };
    let host = host.trim_end_matches('.');
    if host.is_empty() || host == "[]" {
        return None;
    }
    match port {
        None => Some(format!("{scheme}://{host}")),
        Some(p) => {
            let port: u32 = p.parse().ok()?;
            if port == 0 || port > 65535 {
                return None;
            }
            let is_default = (scheme == "http" && port == 80) || (scheme == "https" && port == 443);
            if is_default {
                Some(format!("{scheme}://{host}"))
            } else {
                Some(format!("{scheme}://{host}:{port}"))
            }
        }
    }
}

type EntryMap = BTreeMap<(String, PermissionKind), (PermissionDecision, i64)>;

/// All stored decisions for one origin, grouped for a settings UI
/// ("example.com — camera: allow, location: block").
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OriginPermissions {
    pub origin: String,
    pub entries: Vec<PermissionEntry>,
}

#[derive(Debug, Clone, Default)]
pub struct SitePermissions {
    persisted: EntryMap,
    session: EntryMap, // private/Tor only, memory only, never serialised
}

impl SitePermissions {
    pub fn new() -> Self {
        Self::default()
    }

    fn map_for(&self, profile: ProfileKind) -> &EntryMap {
        if profile.persists_to_disk() {
            &self.persisted
        } else {
            &self.session
        }
    }
    fn map_for_mut(&mut self, profile: ProfileKind) -> &mut EntryMap {
        if profile.persists_to_disk() {
            &mut self.persisted
        } else {
            &mut self.session
        }
    }

    /// Stored decision for this origin+kind, or `Ask` if none.
    /// `url` may be a full URL or a bare origin. Private/Tor profiles
    /// see only session decisions (see module docs).
    pub fn decision(
        &self,
        profile: ProfileKind,
        url: &str,
        kind: PermissionKind,
    ) -> PermissionDecision {
        let Some(origin) = origin_of(url) else {
            return PermissionDecision::Ask;
        };
        self.map_for(profile)
            .get(&(origin, kind))
            .map(|(d, _)| *d)
            .unwrap_or_default()
    }

    /// Stored decision if there is one, otherwise the caller's global
    /// default (from `Settings`). This is what the permission prompt
    /// path should consult.
    pub fn effective(
        &self,
        profile: ProfileKind,
        url: &str,
        kind: PermissionKind,
        global_default: PermissionDecision,
    ) -> PermissionDecision {
        match self.decision(profile, url, kind) {
            PermissionDecision::Ask => global_default,
            stored => stored,
        }
    }

    /// Record a choice. `Ask` clears any stored choice (back to the
    /// global default). Returns false if the URL has no origin.
    pub fn set(
        &mut self,
        profile: ProfileKind,
        url: &str,
        kind: PermissionKind,
        decision: PermissionDecision,
        now_ms: i64,
    ) -> bool {
        let Some(origin) = origin_of(url) else {
            return false;
        };
        let map = self.map_for_mut(profile);
        match decision {
            PermissionDecision::Ask => {
                map.remove(&(origin, kind));
            }
            _ => {
                map.insert((origin, kind), (decision, now_ms));
            }
        }
        true
    }

    /// Forget every kind for one origin in this profile's map.
    /// Returns how many entries were removed.
    pub fn clear_origin(&mut self, profile: ProfileKind, url: &str) -> usize {
        let Some(origin) = origin_of(url) else {
            return 0;
        };
        let map = self.map_for_mut(profile);
        let before = map.len();
        map.retain(|(o, _), _| o != &origin);
        before - map.len()
    }

    /// Revoke one stored decision (back to Ask / global default).
    /// Returns true if an entry existed. This is the per-row "revoke"
    /// action in site-settings UI; `clear_origin` revokes a whole site.
    pub fn revoke(&mut self, profile: ProfileKind, url: &str, kind: PermissionKind) -> bool {
        let Some(origin) = origin_of(url) else { return false };
        self.map_for_mut(profile).remove(&(origin, kind)).is_some()
    }

    /// Revoke every stored decision of one kind (e.g. "reset all
    /// camera permissions"). Returns how many were removed.
    pub fn revoke_kind(&mut self, profile: ProfileKind, kind: PermissionKind) -> usize {
        let map = self.map_for_mut(profile);
        let before = map.len();
        map.retain(|(_, k), _| *k != kind);
        before - map.len()
    }

    /// Mark a stored decision as exercised just now, refreshing its
    /// timestamp. The shell calls this when a permission is actually
    /// used, so `auto_revoke_unused` measures *use*, not just the
    /// original grant date. No-op (false) when nothing is stored.
    pub fn touch(&mut self, profile: ProfileKind, url: &str, kind: PermissionKind, now_ms: i64) -> bool {
        let Some(origin) = origin_of(url) else { return false };
        match self.map_for_mut(profile).get_mut(&(origin, kind)) {
            Some((_, updated_ms)) => {
                *updated_ms = (*updated_ms).max(now_ms);
                true
            }
            None => false,
        }
    }

    /// Entries not exercised within `max_age_ms`, i.e. what an
    /// auto-revoke pass would remove. `only_allow` restricts to Allow
    /// grants (the risky ones); Block entries are harmless to keep and
    /// removing them would re-prompt. Future timestamps (clock skew)
    /// are never stale.
    pub fn unused_entries(&self, now_ms: i64, max_age_ms: i64, only_allow: bool) -> Vec<PermissionEntry> {
        self.entries()
            .into_iter()
            .filter(|e| {
                (!only_allow || e.decision == PermissionDecision::Allow)
                    && now_ms.saturating_sub(e.updated_ms) > max_age_ms
            })
            .collect()
    }

    /// Auto-revoke unused persisted permissions; returns the revoked
    /// entries so the shell can tell the user what was reset.
    pub fn auto_revoke_unused(
        &mut self,
        now_ms: i64,
        max_age_ms: i64,
        only_allow: bool,
    ) -> Vec<PermissionEntry> {
        let stale = self.unused_entries(now_ms, max_age_ms, only_allow);
        for e in &stale {
            self.persisted.remove(&(e.origin.clone(), e.kind));
        }
        stale
    }

    /// Stored entries for one origin (settings page for that site).
    pub fn entries_for_origin(&self, profile: ProfileKind, url: &str) -> Vec<PermissionEntry> {
        let Some(origin) = origin_of(url) else { return Vec::new() };
        Self::list(self.map_for(profile))
            .into_iter()
            .filter(|e| e.origin == origin)
            .collect()
    }

    /// Persisted entries grouped by origin, origin-sorted: the
    /// "site settings" list view.
    pub fn by_origin(&self) -> Vec<OriginPermissions> {
        let mut out: Vec<OriginPermissions> = Vec::new();
        for entry in self.entries() {
            match out.iter_mut().find(|o| o.origin == entry.origin) {
                Some(group) => group.entries.push(entry),
                None => out.push(OriginPermissions {
                    origin: entry.origin.clone(),
                    entries: vec![entry],
                }),
            }
        }
        out
    }

    /// Filtered view, e.g. every site allowed to use the camera.
    pub fn entries_where(
        &self,
        kind: Option<PermissionKind>,
        decision: Option<PermissionDecision>,
    ) -> Vec<PermissionEntry> {
        self.entries()
            .into_iter()
            .filter(|e| kind.map_or(true, |k| e.kind == k))
            .filter(|e| decision.map_or(true, |d| e.decision == d))
            .collect()
    }

    pub fn clear_persisted(&mut self) {
        self.persisted.clear();
    }
    /// Drop private/Tor session decisions (last private window closed).
    pub fn clear_session(&mut self) {
        self.session.clear();
    }

    /// Persisted entries, sorted by origin then kind (settings UI).
    pub fn entries(&self) -> Vec<PermissionEntry> {
        Self::list(&self.persisted)
    }
    pub fn session_entries(&self) -> Vec<PermissionEntry> {
        Self::list(&self.session)
    }
    fn list(map: &EntryMap) -> Vec<PermissionEntry> {
        map.iter()
            .map(|((origin, kind), (decision, updated_ms))| PermissionEntry {
                origin: origin.clone(),
                kind: *kind,
                decision: *decision,
                updated_ms: *updated_ms,
            })
            .collect()
    }
    pub fn is_empty(&self) -> bool {
        self.persisted.is_empty()
    }
    pub fn len(&self) -> usize {
        self.persisted.len()
    }

    pub fn to_json(&self) -> Value {
        // NOTE: session (private/Tor) decisions deliberately absent.
        json!({
            "entries": self.entries().iter().map(|e| json!({
                "origin": e.origin,
                "kind": e.kind.as_str(),
                "decision": e.decision.as_str(),
                "updated_ms": e.updated_ms,
            })).collect::<Vec<_>>(),
        })
    }

    /// Tolerant load: entries with an unknown kind/decision or a
    /// non-http(s) origin are skipped, origins are re-normalised, and
    /// a stored `ask` is dropped (it means "no choice").
    pub fn from_json(v: &Value) -> Self {
        let mut s = SitePermissions::new();
        for item in get_arr(v, "entries") {
            let (Some(origin), Some(kind), Some(decision)) = (
                get_str(item, "origin").and_then(origin_of),
                get_str(item, "kind").and_then(PermissionKind::from_str),
                get_str(item, "decision").and_then(PermissionDecision::from_str),
            ) else {
                continue;
            };
            if decision == PermissionDecision::Ask {
                continue;
            }
            s.persisted.insert(
                (origin, kind),
                (decision, get_i64(item, "updated_ms").unwrap_or(0)),
            );
        }
        s
    }

    /// Save the persisted entries to `path` (atomic, versioned
    /// envelope via `persist`). Session entries are never written.
    pub fn save_to(&self, path: &Path) -> Result<()> {
        save_json(path, &self.to_json())
    }

    /// Load from `path`; a missing file is an empty store. The second
    /// value is the quarantine path if a corrupt file was moved aside
    /// (see `persist::load_json`), so the shell can report it honestly.
    pub fn load_from(path: &Path) -> Result<(Self, Option<PathBuf>)> {
        let loaded = load_json(path)?;
        Ok((Self::from_json(&loaded.data), loaded.quarantined))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;
    use PermissionDecision::{Allow, Ask, Block};
    use PermissionKind::*;

    #[test]
    fn origin_normalisation() {
        assert_eq!(origin_of("HTTPS://User@Example.COM:443/a?b#c").as_deref(), Some("https://example.com"));
        assert_eq!(origin_of("http://example.com:80/").as_deref(), Some("http://example.com"));
        assert_eq!(origin_of("https://example.com:8443/x").as_deref(), Some("https://example.com:8443"));
        assert_eq!(origin_of("https://example.com.").as_deref(), Some("https://example.com"));
        assert_eq!(origin_of("http://[::1]:8080/x").as_deref(), Some("http://[::1]:8080"));
        assert_eq!(origin_of("https://sub.example.com").as_deref(), Some("https://sub.example.com"));
        for no in ["about:blank", "data:text/html,x", "blob:https://a.com/1", "file:///etc/passwd",
                   "https://", "https://a.com:99999", "https://a.com:0", "example.com", ""] {
            assert_eq!(origin_of(no), None, "{no}");
        }
    }

    #[test]
    fn kind_and_decision_strings_roundtrip() {
        for kind in PermissionKind::ALL {
            assert_eq!(PermissionKind::from_str(kind.as_str()), Some(kind));
        }
        assert_eq!(PermissionKind::from_str("mic"), Some(Microphone));
        assert_eq!(PermissionKind::from_str("geolocation"), Some(Location));
        assert_eq!(PermissionKind::from_str("cookies"), None);
        for d in [Ask, Allow, Block] {
            assert_eq!(PermissionDecision::from_str(d.as_str()), Some(d));
        }
        assert_eq!(PermissionDecision::from_str("deny"), Some(Block));
        assert_eq!(PermissionDecision::from_str("maybe"), None);
    }

    #[test]
    fn set_decision_effective_and_clear() {
        let mut p = SitePermissions::new();
        assert_eq!(p.decision(ProfileKind::Standard, "https://a.com/x", Camera), Ask);
        // global default applies until a per-origin choice exists
        assert_eq!(p.effective(ProfileKind::Standard, "https://a.com", Popups, Block), Block);
        assert!(p.set(ProfileKind::Standard, "https://a.com/call", Camera, Allow, T));
        assert_eq!(p.decision(ProfileKind::Standard, "https://a.com/other", Camera), Allow);
        assert_eq!(p.decision(ProfileKind::Standard, "https://a.com", Microphone), Ask);
        // scheme and port are part of the origin
        assert_eq!(p.decision(ProfileKind::Standard, "http://a.com", Camera), Ask);
        assert_eq!(p.decision(ProfileKind::Standard, "https://a.com:8443", Camera), Ask);
        // storing Ask removes the entry
        assert!(p.set(ProfileKind::Standard, "https://a.com", Camera, Ask, T + 1));
        assert!(p.is_empty());
        assert!(!p.set(ProfileKind::Standard, "about:blank", Camera, Allow, T));
        // clear_origin removes all kinds for that origin only
        p.set(ProfileKind::Standard, "https://a.com", Camera, Allow, T);
        p.set(ProfileKind::Standard, "https://a.com", Location, Block, T);
        p.set(ProfileKind::Standard, "https://b.com", Camera, Block, T);
        assert_eq!(p.clear_origin(ProfileKind::Standard, "https://a.com/page"), 2);
        assert_eq!(p.entries().len(), 1);
        assert_eq!(p.entries()[0].origin, "https://b.com");
    }

    #[test]
    fn private_and_tor_are_session_only() {
        let mut p = SitePermissions::new();
        p.set(ProfileKind::Standard, "https://a.com", Camera, Allow, T);
        // private does not inherit the persisted allow…
        assert_eq!(p.decision(ProfileKind::Private, "https://a.com", Camera), Ask);
        p.set(ProfileKind::Private, "https://secret.com", Location, Allow, T);
        p.set(ProfileKind::Tor, "https://x.onion", Notifications, Block, T);
        assert_eq!(p.decision(ProfileKind::Private, "https://secret.com", Location), Allow);
        assert_eq!(p.decision(ProfileKind::Tor, "https://x.onion", Notifications), Block);
        // …and neither reaches disk
        let text = p.to_json().to_string();
        assert!(!text.contains("secret.com") && !text.contains("onion"), "{text}");
        let back = SitePermissions::from_json(&p.to_json());
        assert_eq!(back.decision(ProfileKind::Standard, "https://a.com", Camera), Allow);
        assert_eq!(back.decision(ProfileKind::Private, "https://secret.com", Location), Ask);
        assert_eq!(p.session_entries().len(), 2);
        p.clear_session();
        assert_eq!(p.decision(ProfileKind::Private, "https://secret.com", Location), Ask);
        assert_eq!(p.decision(ProfileKind::Standard, "https://a.com", Camera), Allow);
    }

    #[test]
    fn json_roundtrip_is_tolerant() {
        let v = json!({"entries": [
            {"origin": "HTTPS://A.COM:443/x", "kind": "mic", "decision": "allow", "updated_ms": 5},
            {"origin": "https://b.com", "kind": "camera", "decision": "ask"},
            {"origin": "https://c.com", "kind": "cookies", "decision": "allow"},
            {"origin": "file:///etc", "kind": "camera", "decision": "allow"},
            {"origin": "https://d.com", "kind": "usb", "decision": "shrug"},
            {"kind": "camera", "decision": "allow"},
            "garbage",
        ]});
        let p = SitePermissions::from_json(&v);
        assert_eq!(p.len(), 1);
        assert_eq!(p.entries()[0].origin, "https://a.com");
        assert_eq!(p.entries()[0].kind, Microphone);
        assert_eq!(p.entries()[0].updated_ms, 5);
        assert_eq!(SitePermissions::from_json(&Value::Null).len(), 0);
    }

    #[test]
    fn revoke_and_grouped_views() {
        let mut p = SitePermissions::new();
        p.set(ProfileKind::Standard, "https://a.com", Camera, Allow, T);
        p.set(ProfileKind::Standard, "https://a.com", Location, Block, T);
        p.set(ProfileKind::Standard, "https://b.com", Camera, Allow, T);
        assert_eq!(p.entries_for_origin(ProfileKind::Standard, "https://a.com/page").len(), 2);
        let grouped = p.by_origin();
        assert_eq!(grouped.len(), 2);
        assert_eq!(grouped[0].origin, "https://a.com");
        assert_eq!(grouped[0].entries.len(), 2);
        assert_eq!(p.entries_where(Some(Camera), Some(Allow)).len(), 2);
        assert_eq!(p.entries_where(None, Some(Block)).len(), 1);
        assert!(p.revoke(ProfileKind::Standard, "https://a.com/x", Camera));
        assert!(!p.revoke(ProfileKind::Standard, "https://a.com", Camera), "already gone");
        assert_eq!(p.decision(ProfileKind::Standard, "https://a.com", Camera), Ask);
        assert_eq!(p.revoke_kind(ProfileKind::Standard, Camera), 1);
        assert_eq!(p.len(), 1);
        // Revoking in private does not touch persisted entries.
        assert!(!p.revoke(ProfileKind::Private, "https://a.com", Location));
        assert_eq!(p.len(), 1);
    }

    #[test]
    fn auto_revoke_unused_permissions() {
        const DAY: i64 = 86_400_000;
        let mut p = SitePermissions::new();
        p.set(ProfileKind::Standard, "https://old.com", Camera, Allow, T);
        p.set(ProfileKind::Standard, "https://old.com", Location, Block, T);
        p.set(ProfileKind::Standard, "https://fresh.com", Camera, Allow, T + 80 * DAY);
        // Exercising a permission refreshes it.
        assert!(p.touch(ProfileKind::Standard, "https://old.com", Camera, T + 89 * DAY));
        assert!(!p.touch(ProfileKind::Standard, "https://nope.com", Camera, T));
        let now = T + 90 * DAY;
        // 30-day window, allows only: nothing (camera touched, block kept).
        assert!(p.unused_entries(now, 30 * DAY, true).is_empty());
        // Including blocks: the stale block shows up.
        assert_eq!(p.unused_entries(now, 30 * DAY, false).len(), 1);
        let revoked = p.auto_revoke_unused(now, 30 * DAY, false);
        assert_eq!(revoked.len(), 1);
        assert_eq!(revoked[0].kind, Location);
        assert_eq!(p.len(), 2);
        // Much later everything goes; future stamps never do.
        p.set(ProfileKind::Standard, "https://future.com", Usb, Allow, now + 10 * DAY);
        let revoked = p.auto_revoke_unused(now + 365 * DAY, 30 * DAY, true);
        assert_eq!(revoked.len(), 3);
        assert!(p.is_empty());
    }

    #[test]
    fn save_and_load_file() {
        let dir = std::env::temp_dir().join(format!("oxide-perms-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("site_permissions.json");
        let (empty, quarantined) = SitePermissions::load_from(&path).unwrap();
        assert!(empty.is_empty() && quarantined.is_none());
        let mut p = SitePermissions::new();
        p.set(ProfileKind::Standard, "https://a.com", Bluetooth, Block, T);
        p.set(ProfileKind::Private, "https://secret.com", Camera, Allow, T);
        p.save_to(&path).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(!text.contains("secret.com"));
        let (back, _) = SitePermissions::load_from(&path).unwrap();
        assert_eq!(back.decision(ProfileKind::Standard, "https://a.com", Bluetooth), Block);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
