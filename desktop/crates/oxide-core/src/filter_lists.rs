//! Shield filter-list catalog + daily-update staleness logic (Phase 2).
//!
//! Lists are third-party works (EasyList/EasyPrivacy/Fanboy CC BY-SA/GPL,
//! uBlock Origin uAssets + Brave lists GPL-3.0): downloaded at runtime
//! into the profile, NEVER bundled or committed — same rule as Android
//! and `scripts/fetch-filter-lists.sh`, whose catalog this mirrors minus
//! the Android-specific list (desktop drop, per that script's note) and
//! Phishing.Database (plain domain list, separate check path, not fed to
//! the adblock engine).
//!
//! This module is pure logic: what to fetch, when it is stale, whether a
//! downloaded body looks like a filter list, and the on-disk manifest.
//! The shell does the actual HTTPS fetch (curl) on a background thread;
//! a failed/offline update must never block launch or drop the old lists.

use crate::persist::{get_arr, get_i64, get_str, get_u64};
use serde_json::{json, Value};

/// Daily auto-update cadence: a list older than this is stale.
pub const UPDATE_INTERVAL_MS: i64 = 24 * 60 * 60 * 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CatalogEntry {
    pub file: &'static str,
    pub url: &'static str,
    /// Mirror tried when the primary fails (easylist.to truncation
    /// observed through some proxies, 2026-12-20).
    pub fallback: Option<&'static str>,
}

const fn e(file: &'static str, url: &'static str) -> CatalogEntry {
    CatalogEntry { file, url, fallback: None }
}
const fn ef(file: &'static str, url: &'static str, fallback: &'static str) -> CatalogEntry {
    CatalogEntry { file, url, fallback: Some(fallback) }
}

/// Desktop catalog: Android default catalog minus brave_android_specific
/// and phishing_domains (see module docs). 21 lists.
pub const CATALOG: &[CatalogEntry] = &[
    ef("easylist.txt", "https://easylist.to/easylist/easylist.txt",
       "https://easylist-downloads.adblockplus.org/easylist.txt"),
    ef("easyprivacy.txt", "https://easylist.to/easylist/easyprivacy.txt",
       "https://easylist-downloads.adblockplus.org/easyprivacy.txt"),
    e("ubo_filters.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt"),
    e("ubo_filters_general.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-general.txt"),
    e("ubo_filters_2020.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2020.txt"),
    e("ubo_filters_2021.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2021.txt"),
    e("ubo_filters_2022.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2022.txt"),
    e("ubo_filters_2023.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2023.txt"),
    e("ubo_filters_2024.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2024.txt"),
    e("ubo_filters_2025.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2025.txt"),
    e("ubo_filters_2026.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters-2026.txt"),
    e("ubo_privacy.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/privacy.txt"),
    e("ubo_resource_abuse.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/resource-abuse.txt"),
    e("ubo_quick_fixes.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt"),
    e("ubo_unbreak.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/unbreak.txt"),
    e("ubo_badware.txt", "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt"),
    e("brave_unbreak.txt", "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-unbreak.txt"),
    e("brave_specific.txt", "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-specific.txt"),
    e("brave_social.txt", "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-social.txt"),
    e("brave_firstparty.txt", "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-firstparty.txt"),
    ef("fanboy_annoyance.txt", "https://easylist.to/easylist/fanboy-annoyance.txt",
       "https://easylist-downloads.adblockplus.org/fanboy-annoyance.txt"),
];

/// Per-list enable/disable selection (user choice in Shield settings).
///
/// Stored as the *disabled* set so a fresh profile, an old profile with
/// no such field, and a future catalog addition all default to "every
/// catalog list enabled" — a new list must never silently arrive
/// disabled, and an unknown/tampered name can never disable anything
/// (non-catalog names are dropped on construction/load, exactly like
/// the manifest tamper guard). Disabling a list means: do not download
/// it (`ListManifest::due_selected`), and do not feed its text to the
/// network engine or the cosmetic/scriptlet parser on rebuild — its
/// exceptions/unbreak rules go away with it, which is the honest
/// meaning of turning a list off. Re-enabling a stale/missing list
/// makes it due again on the next update check.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ListSelection {
    /// Catalog `file` names the user turned off, catalog order, deduped.
    disabled: Vec<String>,
}

impl ListSelection {
    /// Every catalog list enabled (the default).
    pub fn all_enabled() -> Self { Self::default() }

    /// Build from disabled file names; unknown names dropped, result
    /// normalised to catalog order with duplicates removed.
    pub fn from_disabled<I, S>(disabled: I) -> Self
    where I: IntoIterator<Item = S>, S: AsRef<str> {
        let wanted: Vec<String> = disabled.into_iter()
            .map(|s| s.as_ref().trim().to_string()).collect();
        Self {
            disabled: CATALOG.iter()
                .filter(|c| wanted.iter().any(|w| w == c.file))
                .map(|c| c.file.to_string()).collect(),
        }
    }

    pub fn is_enabled(&self, file: &str) -> bool {
        !self.disabled.iter().any(|d| d == file)
    }
    pub fn is_disabled(&self, file: &str) -> bool { !self.is_enabled(file) }

    /// Enable/disable one catalog list. Returns false (no change) for a
    /// non-catalog name, so UI bugs cannot persist phantom lists.
    pub fn set_enabled(&mut self, file: &str, enabled: bool) -> bool {
        if !CATALOG.iter().any(|c| c.file == file) { return false; }
        if enabled {
            self.disabled.retain(|d| d != file);
        } else if self.is_enabled(file) {
            *self = Self::from_disabled(
                self.disabled.iter().cloned().chain([file.to_string()]));
        }
        true
    }
    /// Flip one list; returns its new enabled state, or None if the
    /// name is not in the catalog.
    pub fn toggle(&mut self, file: &str) -> Option<bool> {
        if !CATALOG.iter().any(|c| c.file == file) { return None; }
        let now = !self.is_enabled(file);
        self.set_enabled(file, now);
        Some(now)
    }

    pub fn disabled_files(&self) -> &[String] { &self.disabled }
    pub fn enabled_count(&self) -> usize { CATALOG.len() - self.disabled.len() }
    pub fn disabled_count(&self) -> usize { self.disabled.len() }
    pub fn enabled_entries(&self) -> Vec<&'static CatalogEntry> {
        CATALOG.iter().filter(|c| self.is_enabled(c.file)).collect()
    }
    pub fn disabled_entries(&self) -> Vec<&'static CatalogEntry> {
        CATALOG.iter().filter(|c| self.is_disabled(c.file)).collect()
    }
    /// (entry, enabled) for every catalog list, catalog order: the
    /// exact shape a settings list UI renders.
    pub fn rows(&self) -> Vec<(&'static CatalogEntry, bool)> {
        CATALOG.iter().map(|c| (c, self.is_enabled(c.file))).collect()
    }
    /// Keep only the enabled (file, payload) pairs, order preserved.
    /// The shell passes the list texts it read from disk through this
    /// before handing them to `oxide_shield::Shield::from_lists`, so a
    /// disabled list contributes neither network nor cosmetic rules.
    pub fn retain_enabled<T>(&self, lists: Vec<(String, T)>) -> Vec<(String, T)> {
        lists.into_iter().filter(|(f, _)| self.is_enabled(f)).collect()
    }

    pub fn to_json(&self) -> Value { json!(self.disabled) }
    /// Tolerant load: anything but an array of strings = all enabled.
    pub fn from_json(v: &Value) -> Self {
        match v.as_array() {
            Some(items) => Self::from_disabled(
                items.iter().filter_map(|i| i.as_str())),
            None => Self::all_enabled(),
        }
    }
}

/// Stale = never fetched, or fetched more than 24h ago. A timestamp in
/// the future (clock moved backwards) is NOT stale: re-downloading on
/// every launch because of clock skew would be worse than waiting.
pub fn is_stale(last_fetched_ms: Option<i64>, now_ms: i64) -> bool {
    match last_fetched_ms {
        None => true,
        Some(t) if t <= 0 => true,
        Some(t) => now_ms.saturating_sub(t) > UPDATE_INTERVAL_MS,
    }
}

/// When the next check is due (for UI copy / scheduling). None = due now.
pub fn next_check_ms(last_fetched_ms: Option<i64>, now_ms: i64) -> Option<i64> {
    if is_stale(last_fetched_ms, now_ms) {
        None
    } else {
        last_fetched_ms.map(|t| t + UPDATE_INTERVAL_MS)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ManifestEntry {
    pub file: String,
    pub fetched_ms: i64,
    pub bytes: u64,
}

/// What we know about the lists on disk. Stored as manifest.json next to
/// the lists in `<profile>/filter-lists/` (runtime download target).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ListManifest {
    pub entries: Vec<ManifestEntry>,
    /// Last update attempt (success or failure), so the UI can be honest
    /// about offline failures instead of claiming lists are current.
    pub last_attempt_ms: i64,
    pub last_attempt_ok: bool,
}

impl ListManifest {
    pub fn fetched_ms(&self, file: &str) -> Option<i64> {
        self.entries.iter().find(|e| e.file == file).map(|e| e.fetched_ms)
    }
    /// Catalog entries due for (re)download at `now_ms`. `present` says
    /// whether the file actually exists on disk: a manifest entry whose
    /// file was deleted is due again regardless of age.
    pub fn due<'a>(&self, now_ms: i64, present: impl Fn(&str) -> bool) -> Vec<&'a CatalogEntry> {
        CATALOG.iter()
            .filter(|c| !present(c.file) || is_stale(self.fetched_ms(c.file), now_ms))
            .collect()
    }
    pub fn all_fresh(&self, now_ms: i64, present: impl Fn(&str) -> bool) -> bool {
        self.due(now_ms, present).is_empty()
    }
    /// `due`, restricted to lists the user has enabled: a disabled
    /// list is never downloaded (no network for a list that will not
    /// be used), and re-enabling a stale/missing one makes it due.
    pub fn due_selected(&self, selection: &ListSelection, now_ms: i64,
                        present: impl Fn(&str) -> bool) -> Vec<&'static CatalogEntry> {
        self.due(now_ms, present).into_iter()
            .filter(|c| selection.is_enabled(c.file)).collect()
    }
    pub fn all_fresh_selected(&self, selection: &ListSelection, now_ms: i64,
                              present: impl Fn(&str) -> bool) -> bool {
        self.due_selected(selection, now_ms, present).is_empty()
    }
    /// Oldest fetch across the catalog (the honest "lists updated" time
    /// for UI: the engine is only as fresh as its stalest list).
    pub fn oldest_fetched_ms(&self) -> Option<i64> {
        CATALOG.iter().filter_map(|c| self.fetched_ms(c.file)).min()
    }
    pub fn record(&mut self, file: &str, fetched_ms: i64, bytes: u64) {
        if let Some(e) = self.entries.iter_mut().find(|e| e.file == file) {
            e.fetched_ms = fetched_ms;
            e.bytes = bytes;
        } else {
            self.entries.push(ManifestEntry { file: file.to_string(), fetched_ms, bytes });
        }
    }
    pub fn to_json(&self) -> Value {
        json!({
            "last_attempt_ms": self.last_attempt_ms,
            "last_attempt_ok": self.last_attempt_ok,
            "entries": self.entries.iter().map(|e| json!({
                "file": e.file, "fetched_ms": e.fetched_ms, "bytes": e.bytes,
            })).collect::<Vec<_>>(),
        })
    }
    pub fn from_json(v: &Value) -> Self {
        let mut m = ListManifest {
            last_attempt_ms: get_i64(v, "last_attempt_ms").unwrap_or(0),
            last_attempt_ok: crate::persist::get_bool(v, "last_attempt_ok").unwrap_or(false),
            entries: Vec::new(),
        };
        for item in get_arr(v, "entries") {
            if let Some(file) = get_str(item, "file") {
                // Only catalog files: a tampered manifest cannot point
                // the updater at arbitrary filenames.
                if CATALOG.iter().any(|c| c.file == file) {
                    m.entries.push(ManifestEntry {
                        file: file.to_string(),
                        fetched_ms: get_i64(item, "fetched_ms").unwrap_or(0),
                        bytes: get_u64(item, "bytes").unwrap_or(0),
                    });
                }
            }
        }
        m
    }
}

/// Cheap sanity gate before a downloaded body replaces a working list:
/// non-empty, not an HTML error page, and contains rule-shaped lines.
/// A captive-portal / proxy error page must never wipe the Shield.
pub fn looks_like_filter_list(body: &str) -> bool {
    if body.len() < 32 {
        return false;
    }
    let head = body.trim_start().to_ascii_lowercase();
    if head.starts_with("<!doctype") || head.starts_with("<html") {
        return false;
    }
    let mut rules = 0usize;
    for line in body.lines().take(4000) {
        let l = line.trim();
        if l.is_empty() || l.starts_with('!') || l.starts_with('[') {
            continue; // comments / [Adblock Plus] header
        }
        if l.starts_with("||") || l.contains("##") || l.contains("#@#")
            || l.contains('$') || l.starts_with("@@") || l.contains("://")
            || (l.contains('.') && !l.contains(char::is_whitespace))
        {
            rules += 1;
            if rules >= 3 {
                return true;
            }
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;
    const H: i64 = 60 * 60 * 1000;

    #[test]
    fn staleness_window() {
        assert!(is_stale(None, T), "never fetched is stale");
        assert!(is_stale(Some(0), T));
        assert!(!is_stale(Some(T), T));
        assert!(!is_stale(Some(T - 23 * H), T), "23h old is fresh");
        assert!(!is_stale(Some(T - UPDATE_INTERVAL_MS), T), "exactly 24h is not yet stale");
        assert!(is_stale(Some(T - UPDATE_INTERVAL_MS - 1), T), ">24h is stale");
        assert!(!is_stale(Some(T + 5 * H), T), "future ts (clock skew) is not stale");
        assert_eq!(next_check_ms(Some(T), T), Some(T + UPDATE_INTERVAL_MS));
        assert_eq!(next_check_ms(None, T), None);
        assert_eq!(next_check_ms(Some(T - 25 * H), T), None);
    }

    #[test]
    fn catalog_is_desktop_only_and_unique() {
        assert_eq!(CATALOG.len(), 21);
        let mut files: Vec<_> = CATALOG.iter().map(|c| c.file).collect();
        files.sort(); files.dedup();
        assert_eq!(files.len(), CATALOG.len(), "no duplicate files");
        assert!(CATALOG.iter().all(|c| c.url.starts_with("https://")));
        assert!(CATALOG.iter().all(|c| !c.file.contains("android") && !c.file.contains("phishing")),
            "android-specific + phishing stay out of the desktop engine catalog");
    }

    #[test]
    fn due_respects_manifest_and_presence() {
        let mut m = ListManifest::default();
        assert_eq!(m.due(T, |_| true).len(), CATALOG.len(), "empty manifest: all due");
        for c in CATALOG { m.record(c.file, T, 100); }
        assert!(m.all_fresh(T + H, |_| true));
        assert_eq!(m.due(T + 25 * H, |_| true).len(), CATALOG.len(), "all stale after 25h");
        // One file deleted from disk -> due again even though manifest is fresh.
        let due = m.due(T + H, |f| f != "easylist.txt");
        assert_eq!(due.len(), 1);
        assert_eq!(due[0].file, "easylist.txt");
        assert_eq!(m.oldest_fetched_ms(), Some(T));
    }

    #[test]
    fn manifest_roundtrip_and_tamper_guard() {
        let mut m = ListManifest::default();
        m.record("easylist.txt", T, 1234);
        m.record("easylist.txt", T + H, 2000); // update in place
        m.last_attempt_ms = T + H;
        m.last_attempt_ok = true;
        let back = ListManifest::from_json(&m.to_json());
        assert_eq!(back, m);
        assert_eq!(back.entries.len(), 1);
        let evil = json!({"entries": [
            {"file": "../../etc/passwd", "fetched_ms": T, "bytes": 1},
            {"file": "ubo_privacy.txt", "fetched_ms": T, "bytes": 1},
        ]});
        let parsed = ListManifest::from_json(&evil);
        assert_eq!(parsed.entries.len(), 1);
        assert_eq!(parsed.entries[0].file, "ubo_privacy.txt");
    }

    #[test]
    fn list_selection_defaults_and_toggles() {
        let mut sel = ListSelection::all_enabled();
        assert_eq!(sel.enabled_count(), CATALOG.len());
        assert!(sel.is_enabled("easylist.txt"));
        assert!(sel.set_enabled("fanboy_annoyance.txt", false));
        assert!(sel.set_enabled("easylist.txt", false));
        assert!(sel.is_disabled("easylist.txt"));
        // Catalog order regardless of toggle order.
        assert_eq!(sel.disabled_files(), ["easylist.txt", "fanboy_annoyance.txt"]);
        assert_eq!(sel.enabled_count(), CATALOG.len() - 2);
        assert_eq!(sel.rows().len(), CATALOG.len());
        assert_eq!(sel.toggle("easylist.txt"), Some(true));
        assert!(sel.is_enabled("easylist.txt"));
        // Unknown names: no change, reported.
        assert!(!sel.set_enabled("../../etc/passwd", false));
        assert_eq!(sel.toggle("nope.txt"), None);
        assert_eq!(sel.disabled_files(), ["fanboy_annoyance.txt"]);
        // retain_enabled drops disabled payloads, keeps order.
        let kept = sel.retain_enabled(vec![
            ("easylist.txt".to_string(), 1),
            ("fanboy_annoyance.txt".to_string(), 2),
            ("ubo_privacy.txt".to_string(), 3),
        ]);
        assert_eq!(kept, vec![("easylist.txt".to_string(), 1),
                               ("ubo_privacy.txt".to_string(), 3)]);
    }

    #[test]
    fn list_selection_json_is_tolerant_and_tamper_guarded() {
        let sel = ListSelection::from_disabled(
            ["ubo_privacy.txt", "ubo_privacy.txt", "evil.txt", " easylist.txt "]);
        assert_eq!(sel.disabled_files(), ["easylist.txt", "ubo_privacy.txt"]);
        assert_eq!(ListSelection::from_json(&sel.to_json()), sel);
        assert_eq!(ListSelection::from_json(&Value::Null), ListSelection::all_enabled());
        assert_eq!(ListSelection::from_json(&json!("easylist.txt")),
                   ListSelection::all_enabled());
        assert_eq!(ListSelection::from_json(&json!([1, true, "easylist.txt"]))
                       .disabled_files(), ["easylist.txt"]);
    }

    #[test]
    fn due_selected_skips_disabled_lists() {
        let m = ListManifest::default(); // nothing fetched: all due
        let sel = ListSelection::from_disabled(["easylist.txt", "easyprivacy.txt"]);
        let due = m.due_selected(&sel, T, |_| false);
        assert_eq!(due.len(), CATALOG.len() - 2);
        assert!(due.iter().all(|c| c.file != "easylist.txt"));
        assert!(!m.all_fresh_selected(&sel, T, |_| false));
        // Everything disabled: nothing to fetch, trivially fresh.
        let none = ListSelection::from_disabled(CATALOG.iter().map(|c| c.file));
        assert!(m.due_selected(&none, T, |_| false).is_empty());
        assert!(m.all_fresh_selected(&none, T, |_| false));
    }

    #[test]
    fn body_validation() {
        assert!(looks_like_filter_list(
            "[Adblock Plus 2.0]\n! comment\n||ads.example.com^\n||tracker.example.net^$third-party\nexample.com##.ad-banner\n"));
        assert!(!looks_like_filter_list(""));
        assert!(!looks_like_filter_list("tiny"));
        assert!(!looks_like_filter_list(
            "<!DOCTYPE html><html><body>Captive portal login required, please sign in to continue browsing the web today.</body></html>"));
        assert!(!looks_like_filter_list(
            "This is a plain English error message from a proxy server explaining the failure in words.\nNo rules here at all, just prose sentences.\n"));
    }
}
