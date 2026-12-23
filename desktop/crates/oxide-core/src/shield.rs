//! Shield per-site preferences and blocked counters.
//!
//! Privacy rules: counters for private/Tor are kept in a separate
//! in-memory map that is never serialised (a persisted per-site counter
//! would be a browsing-history side channel). Per-site *preferences*
//! (user explicitly turned Shield off for a site) are settings, not
//! history, and persist regardless of where they were set.

use crate::persist::{get_arr, get_bool, get_i64, get_str, get_u64};
use crate::settings::ShieldLevel;
use crate::url_util::site_key;
use crate::ProfileKind;
use serde_json::{json, Value};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BlockKind { Ad, Tracker, Fingerprinter, Other }

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SiteCounters {
    pub ads: u64,
    pub trackers: u64,
    pub fingerprinters: u64,
    pub other: u64,
    pub last_blocked_ms: i64,
}
impl SiteCounters {
    pub fn total(&self) -> u64 { self.ads + self.trackers + self.fingerprinters + self.other }
    fn add(&mut self, kind: BlockKind, count: u64, now_ms: i64) {
        match kind {
            BlockKind::Ad => self.ads += count,
            BlockKind::Tracker => self.trackers += count,
            BlockKind::Fingerprinter => self.fingerprinters += count,
            BlockKind::Other => self.other += count,
        }
        self.last_blocked_ms = self.last_blocked_ms.max(now_ms);
    }
    fn merge(&mut self, other: &SiteCounters) {
        self.ads += other.ads;
        self.trackers += other.trackers;
        self.fingerprinters += other.fingerprinters;
        self.other += other.other;
        self.last_blocked_ms = self.last_blocked_ms.max(other.last_blocked_ms);
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SitePref {
    /// None = follow global setting.
    pub shield_enabled: Option<bool>,
    pub level: Option<ShieldLevel>,
    pub allow_scripts: bool,
    pub cosmetic_filtering: Option<bool>,
}

#[derive(Debug, Clone, Default)]
pub struct ShieldData {
    prefs: BTreeMap<String, SitePref>,
    counters: BTreeMap<String, SiteCounters>,           // persisted
    ephemeral_counters: BTreeMap<String, SiteCounters>, // private/Tor, memory only
}

impl ShieldData {
    pub fn new() -> Self { Self::default() }

    pub fn pref_for_url(&self, url: &str) -> SitePref {
        site_key(url)
            .and_then(|site| self.prefs.get(&site).cloned())
            .unwrap_or_default()
    }
    pub fn set_site_enabled(&mut self, url: &str, enabled: Option<bool>) -> bool {
        let Some(site) = site_key(url) else { return false };
        match enabled {
            Some(v) => { self.prefs.entry(site).or_default().shield_enabled = Some(v); }
            None => {
                if let Some(p) = self.prefs.get_mut(&site) {
                    p.shield_enabled = None;
                    self.prune_pref(&site);
                }
            }
        }
        true
    }
    pub fn set_site_level(&mut self, url: &str, level: Option<ShieldLevel>) -> bool {
        let Some(site) = site_key(url) else { return false };
        match level {
            Some(v) => { self.prefs.entry(site).or_default().level = Some(v); }
            None => {
                if let Some(p) = self.prefs.get_mut(&site) {
                    p.level = None;
                    self.prune_pref(&site);
                }
            }
        }
        true
    }
    fn prune_pref(&mut self, site: &str) {
        if self.prefs.get(site) == Some(&SitePref::default()) {
            self.prefs.remove(site);
        }
    }
    pub fn clear_site_pref(&mut self, url: &str) -> bool {
        site_key(url).map_or(false, |site| self.prefs.remove(&site).is_some())
    }
    /// Revoke one site's exception by site key or URL (the "remove"
    /// action in the exceptions list). Same as `clear_site_pref`, but
    /// also accepts a bare site key as shown in `exceptions()`.
    pub fn revoke_exception(&mut self, site_or_url: &str) -> bool {
        if self.prefs.remove(site_or_url.trim().to_ascii_lowercase().as_str()).is_some() {
            return true;
        }
        self.clear_site_pref(site_or_url)
    }
    /// Every site with a non-default Shield pref, site-sorted: the
    /// per-site exceptions list for settings UI.
    pub fn exceptions(&self) -> Vec<(&str, &SitePref)> {
        self.prefs
            .iter()
            .filter(|(_, p)| **p != SitePref::default())
            .map(|(k, v)| (k.as_str(), v))
            .collect()
    }
    /// Sites where Shield is explicitly OFF (the risky exceptions a
    /// safety checkup counts).
    pub fn shield_off_sites(&self) -> Vec<&str> {
        self.prefs
            .iter()
            .filter(|(_, p)| p.shield_enabled == Some(false))
            .map(|(k, _)| k.as_str())
            .collect()
    }
    pub fn set_allow_scripts(&mut self, url: &str, allow: bool) -> bool {
        let Some(site) = site_key(url) else { return false };
        self.prefs.entry(site.clone()).or_default().allow_scripts = allow;
        self.prune_pref(&site);
        true
    }
    pub fn set_site_cosmetic(&mut self, url: &str, enabled: Option<bool>) -> bool {
        let Some(site) = site_key(url) else { return false };
        match enabled {
            Some(v) => { self.prefs.entry(site).or_default().cosmetic_filtering = Some(v); }
            None => {
                if let Some(p) = self.prefs.get_mut(&site) {
                    p.cosmetic_filtering = None;
                    self.prune_pref(&site);
                }
            }
        }
        true
    }
    pub fn effective_cosmetic(&self, url: &str, global_enabled: bool) -> bool {
        self.pref_for_url(url).cosmetic_filtering.unwrap_or(global_enabled)
    }
    pub fn scripts_allowed(&self, url: &str) -> bool {
        self.pref_for_url(url).allow_scripts
    }
    pub fn sites_with_prefs(&self) -> Vec<(&str, &SitePref)> {
        self.prefs.iter().map(|(k, v)| (k.as_str(), v)).collect()
    }

    /// Effective on/off for a page: per-site override wins over global.
    pub fn effective_enabled(&self, url: &str, global_enabled: bool) -> bool {
        self.pref_for_url(url).shield_enabled.unwrap_or(global_enabled)
    }
    pub fn effective_level(&self, url: &str, global_level: ShieldLevel) -> ShieldLevel {
        self.pref_for_url(url).level.unwrap_or(global_level)
    }

    pub fn record_blocked(
        &mut self, profile: ProfileKind, page_url: &str, kind: BlockKind,
        count: u64, now_ms: i64,
    ) {
        if count == 0 { return; }
        let Some(site) = site_key(page_url) else { return };
        let map = if profile.persists_to_disk() {
            &mut self.counters
        } else {
            &mut self.ephemeral_counters
        };
        map.entry(site).or_default().add(kind, count, now_ms);
    }

    /// Counters for display: persisted + this session's ephemeral.
    pub fn counters_for_url(&self, url: &str) -> SiteCounters {
        let Some(site) = site_key(url) else { return SiteCounters::default() };
        let mut total = self.counters.get(&site).cloned().unwrap_or_default();
        if let Some(e) = self.ephemeral_counters.get(&site) { total.merge(e); }
        total
    }
    /// Persisted totals only (what survives restart / shown in stats).
    pub fn persisted_totals(&self) -> SiteCounters {
        let mut total = SiteCounters::default();
        for c in self.counters.values() { total.merge(c); }
        total
    }
    pub fn top_blocked_sites(&self, limit: usize) -> Vec<(&str, &SiteCounters)> {
        let mut v: Vec<_> = self.counters.iter().map(|(k, c)| (k.as_str(), c)).collect();
        v.sort_by(|a, b| b.1.total().cmp(&a.1.total()).then(a.0.cmp(b.0)));
        v.truncate(limit);
        v
    }
    pub fn reset_counters(&mut self, url: Option<&str>) {
        match url.and_then(site_key) {
            Some(site) => {
                self.counters.remove(&site);
                self.ephemeral_counters.remove(&site);
            }
            None => {
                self.counters.clear();
                self.ephemeral_counters.clear();
            }
        }
    }
    pub fn clear_ephemeral(&mut self) { self.ephemeral_counters.clear(); }
    /// Drop counters idle since before `cutoff_ms` (keeps the file bounded).
    pub fn prune_counters(&mut self, cutoff_ms: i64) -> usize {
        let before = self.counters.len();
        self.counters.retain(|_, c| c.last_blocked_ms >= cutoff_ms);
        before - self.counters.len()
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "prefs": self.prefs.iter().map(|(site, p)| json!({
                "site": site, "shield_enabled": p.shield_enabled,
                "level": p.level.map(|l| l.as_str()),
                "allow_scripts": p.allow_scripts,
                "cosmetic_filtering": p.cosmetic_filtering,
            })).collect::<Vec<_>>(),
            // NOTE: ephemeral_counters deliberately absent.
            "counters": self.counters.iter().map(|(site, c)| json!({
                "site": site, "ads": c.ads, "trackers": c.trackers,
                "fingerprinters": c.fingerprinters, "other": c.other,
                "last_blocked_ms": c.last_blocked_ms,
            })).collect::<Vec<_>>(),
        })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let mut s = ShieldData::new();
        for item in get_arr(v, "prefs") {
            let Some(site) = get_str(item, "site") else { continue };
            let pref = SitePref {
                shield_enabled: get_bool(item, "shield_enabled"),
                level: get_str(item, "level").and_then(ShieldLevel::from_str),
                allow_scripts: get_bool(item, "allow_scripts").unwrap_or(false),
                cosmetic_filtering: get_bool(item, "cosmetic_filtering"),
            };
            // A stored all-default pref is not an exception; drop it so
            // the exceptions list never shows phantom rows.
            if pref != SitePref::default() {
                s.prefs.insert(site.to_ascii_lowercase(), pref);
            }
        }
        for item in get_arr(v, "counters") {
            let Some(site) = get_str(item, "site") else { continue };
            s.counters.insert(site.to_ascii_lowercase(), SiteCounters {
                ads: get_u64(item, "ads").unwrap_or(0),
                trackers: get_u64(item, "trackers").unwrap_or(0),
                fingerprinters: get_u64(item, "fingerprinters").unwrap_or(0),
                other: get_u64(item, "other").unwrap_or(0),
                last_blocked_ms: get_i64(item, "last_blocked_ms").unwrap_or(0),
            });
        }
        s
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;
    #[test]
    fn per_site_override_and_www_folding() {
        let mut s = ShieldData::new();
        assert!(s.effective_enabled("https://example.com", true));
        assert!(s.set_site_enabled("https://www.example.com/page", Some(false)));
        assert!(!s.effective_enabled("https://example.com/other", true));
        assert!(!s.effective_enabled("https://www.example.com", true));
        assert!(s.effective_enabled("https://news.example.com", true)); // subdomain separate
        assert!(s.set_site_enabled("https://example.com", None));
        assert!(s.effective_enabled("https://example.com", true));
        assert!(s.sites_with_prefs().is_empty(), "default pref pruned");
        assert!(!s.set_site_enabled("about:blank", Some(false)));
    }
    #[test]
    fn level_override() {
        let mut s = ShieldData::new();
        s.set_site_level("https://a.com", Some(ShieldLevel::Aggressive));
        assert_eq!(s.effective_level("https://a.com/x", ShieldLevel::Standard), ShieldLevel::Aggressive);
        assert_eq!(s.effective_level("https://b.com", ShieldLevel::Standard), ShieldLevel::Standard);
    }
    #[test]
    fn private_counters_never_persisted() {
        let mut s = ShieldData::new();
        s.record_blocked(ProfileKind::Standard, "https://a.com", BlockKind::Ad, 3, T);
        s.record_blocked(ProfileKind::Private, "https://secret.com", BlockKind::Tracker, 5, T);
        s.record_blocked(ProfileKind::Tor, "https://x.onion", BlockKind::Ad, 2, T);
        // display merges both…
        assert_eq!(s.counters_for_url("https://secret.com").total(), 5);
        // …but disk + persisted totals do not
        let text = s.to_json().to_string();
        assert!(!text.contains("secret.com") && !text.contains("onion"));
        assert_eq!(s.persisted_totals().total(), 3);
        let back = ShieldData::from_json(&s.to_json());
        assert_eq!(back.counters_for_url("https://a.com").ads, 3);
        assert_eq!(back.counters_for_url("https://secret.com").total(), 0);
        s.clear_ephemeral();
        assert_eq!(s.counters_for_url("https://secret.com").total(), 0);
    }
    #[test]
    fn exceptions_list_and_revoke() {
        let mut s = ShieldData::new();
        s.set_site_enabled("https://a.com", Some(false));
        s.set_site_level("https://b.com", Some(ShieldLevel::Aggressive));
        s.set_allow_scripts("https://c.com", true);
        s.set_site_cosmetic("https://d.com", Some(false));
        assert_eq!(s.exceptions().len(), 4);
        assert_eq!(s.shield_off_sites(), ["a.com"]);
        assert!(s.scripts_allowed("https://www.c.com/x"));
        assert!(!s.effective_cosmetic("https://d.com", true));
        assert!(s.effective_cosmetic("https://e.com", true));
        // Revoke by bare site key (as listed) and by URL.
        assert!(s.revoke_exception("a.com"));
        assert!(s.effective_enabled("https://a.com", true));
        assert!(s.revoke_exception("https://b.com/page"));
        assert!(!s.revoke_exception("b.com"), "already revoked");
        // Clearing the last deviation prunes the row entirely.
        s.set_allow_scripts("https://c.com", false);
        assert_eq!(s.exceptions().len(), 1);
        // Stored all-default prefs are dropped on load.
        let v = json!({"prefs": [
            {"site": "phantom.com"},
            {"site": "real.com", "shield_enabled": false},
        ]});
        let loaded = ShieldData::from_json(&v);
        assert_eq!(loaded.exceptions().len(), 1);
        assert_eq!(loaded.exceptions()[0].0, "real.com");
    }
    #[test]
    fn totals_top_and_reset() {
        let mut s = ShieldData::new();
        s.record_blocked(ProfileKind::Standard, "https://a.com", BlockKind::Ad, 10, T);
        s.record_blocked(ProfileKind::Standard, "https://b.com", BlockKind::Tracker, 4, T);
        s.record_blocked(ProfileKind::Standard, "https://b.com", BlockKind::Fingerprinter, 1, T + 5);
        assert_eq!(s.persisted_totals().total(), 15);
        assert_eq!(s.top_blocked_sites(1)[0].0, "a.com");
        assert_eq!(s.prune_counters(T + 1), 1); // a.com idle since T
        s.reset_counters(Some("https://b.com"));
        assert_eq!(s.persisted_totals().total(), 0);
        s.record_blocked(ProfileKind::Standard, "https://c.com", BlockKind::Other, 0, T);
        assert_eq!(s.persisted_totals().total(), 0, "zero count is a no-op");
    }
}
