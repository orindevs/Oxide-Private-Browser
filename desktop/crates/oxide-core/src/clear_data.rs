//! Clear-browsing-data planning + forget-site / shred-on-close registry.
//!
//! Pure logic: the shell gathers records (history rows, download rows,
//! cookie/site-data entries it owns, permission entries, …) as
//! [`DataRecord`]s, asks for a [`ClearPlan`], shows the counts, then
//! executes the plan against each store. Planning separately from
//! execution is what lets the UI say "this will delete N items" before
//! anything is destroyed, and lets tests pin the range/type semantics.
//!
//! Bookmarks, settings and vault items are deliberately NOT data types
//! here: they are user-curated and never part of "clear browsing data".

use crate::persist::get_arr;
use crate::url_util::site_key;
use serde_json::{json, Value};
use std::collections::BTreeMap;

pub const HOUR_MS: i64 = 3_600_000;
pub const DAY_MS: i64 = 86_400_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum DataType {
    History,
    Downloads,
    Cookies,
    Cache,
    SiteData, // localStorage / IndexedDB / service workers
    SitePermissions,
    ShieldCounters,
    Session, // saved tabs/windows
    Autofill, // form-fill data (not vault passwords)
}

impl DataType {
    pub const ALL: [DataType; 9] = [
        DataType::History,
        DataType::Downloads,
        DataType::Cookies,
        DataType::Cache,
        DataType::SiteData,
        DataType::SitePermissions,
        DataType::ShieldCounters,
        DataType::Session,
        DataType::Autofill,
    ];
    pub fn as_str(self) -> &'static str {
        match self {
            DataType::History => "history",
            DataType::Downloads => "downloads",
            DataType::Cookies => "cookies",
            DataType::Cache => "cache",
            DataType::SiteData => "site_data",
            DataType::SitePermissions => "site_permissions",
            DataType::ShieldCounters => "shield_counters",
            DataType::Session => "session",
            DataType::Autofill => "autofill",
        }
    }
    pub fn from_str(s: &str) -> Option<Self> {
        DataType::ALL.into_iter().find(|t| t.as_str() == s.trim().to_ascii_lowercase())
    }
    /// Types pre-checked in a clear-data dialog (Chrome-like defaults):
    /// history + cookies + cache; downloads/session/permissions are
    /// opt-in because users notice losing them.
    pub fn default_selected(self) -> bool {
        matches!(self, DataType::History | DataType::Cookies | DataType::Cache)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TimeRange {
    LastHour,
    Last24Hours,
    Last7Days,
    Last30Days,
    AllTime,
    Custom { from_ms: i64, to_ms: i64 },
}

impl TimeRange {
    pub fn as_str(self) -> &'static str {
        match self {
            TimeRange::LastHour => "last_hour",
            TimeRange::Last24Hours => "last_24_hours",
            TimeRange::Last7Days => "last_7_days",
            TimeRange::Last30Days => "last_30_days",
            TimeRange::AllTime => "all_time",
            TimeRange::Custom { .. } => "custom",
        }
    }
    /// Half-open window `[from, to)` a record timestamp must fall in.
    /// `to` is `now + 1` for relative ranges so a record stamped
    /// exactly "now" is included; future-stamped records (clock skew)
    /// are included in AllTime only, never silently in a narrow range.
    pub fn window(self, now_ms: i64) -> (i64, i64) {
        match self {
            TimeRange::LastHour => (now_ms - HOUR_MS, now_ms + 1),
            TimeRange::Last24Hours => (now_ms - DAY_MS, now_ms + 1),
            TimeRange::Last7Days => (now_ms - 7 * DAY_MS, now_ms + 1),
            TimeRange::Last30Days => (now_ms - 30 * DAY_MS, now_ms + 1),
            TimeRange::AllTime => (i64::MIN, i64::MAX),
            TimeRange::Custom { from_ms, to_ms } => (from_ms.min(to_ms), from_ms.max(to_ms)),
        }
    }
    pub fn contains(self, ts_ms: i64, now_ms: i64) -> bool {
        let (from, to) = self.window(now_ms);
        ts_ms >= from && ts_ms < to
    }
}

/// One deletable record, as reported by whichever store owns it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DataRecord {
    pub id: u64,
    pub data_type: DataType,
    /// Last-activity timestamp the range filter applies to.
    pub timestamp_ms: i64,
    /// Site key (`example.com`) when the record belongs to a site;
    /// `None` for global records (cache, session).
    pub site: Option<String>,
}

impl DataRecord {
    pub fn new(id: u64, data_type: DataType, timestamp_ms: i64, url: Option<&str>) -> Self {
        DataRecord {
            id,
            data_type,
            timestamp_ms,
            site: url.and_then(site_key),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ClearPlan {
    /// (type, id) pairs to delete, input order preserved.
    pub delete: Vec<(DataType, u64)>,
    pub counts: BTreeMap<DataType, usize>,
    pub kept: usize,
}

impl ClearPlan {
    pub fn total(&self) -> usize {
        self.delete.len()
    }
    pub fn is_empty(&self) -> bool {
        self.delete.is_empty()
    }
    pub fn ids_for(&self, data_type: DataType) -> Vec<u64> {
        self.delete.iter().filter(|(t, _)| *t == data_type).map(|(_, id)| *id).collect()
    }
    pub fn count_for(&self, data_type: DataType) -> usize {
        self.counts.get(&data_type).copied().unwrap_or(0)
    }
}

fn build_plan(records: &[DataRecord], mut pred: impl FnMut(&DataRecord) -> bool) -> ClearPlan {
    let mut plan = ClearPlan::default();
    for r in records {
        if pred(r) {
            plan.delete.push((r.data_type, r.id));
            *plan.counts.entry(r.data_type).or_insert(0) += 1;
        } else {
            plan.kept += 1;
        }
    }
    plan
}

/// Plan a per-type + time-range clear. Empty `types` deletes nothing
/// (never "everything" by accident).
pub fn plan_clear(
    records: &[DataRecord],
    types: &[DataType],
    range: TimeRange,
    now_ms: i64,
) -> ClearPlan {
    build_plan(records, |r| {
        types.contains(&r.data_type) && range.contains(r.timestamp_ms, now_ms)
    })
}

/// Does a record site belong to `site`? Exact, or a subdomain of it
/// when `include_subdomains` (forgetting example.com should offer to
/// forget news.example.com too, but the caller decides).
pub fn site_matches(record_site: &str, site: &str, include_subdomains: bool) -> bool {
    let record_site = record_site.to_ascii_lowercase();
    let site = site.to_ascii_lowercase();
    let site = site.strip_prefix("www.").unwrap_or(&site);
    record_site == site
        || (include_subdomains && record_site.ends_with(&format!(".{site}")))
}

/// Plan "forget this site": every record type for one site, all time.
/// Global records (no site) are never included.
pub fn plan_forget_site(
    records: &[DataRecord],
    site_or_url: &str,
    include_subdomains: bool,
) -> ClearPlan {
    let site = site_key(site_or_url)
        .unwrap_or_else(|| site_or_url.trim().to_ascii_lowercase());
    build_plan(records, |r| {
        r.site
            .as_deref()
            .map_or(false, |s| site_matches(s, &site, include_subdomains))
    })
}

// ------------------------------------------------- shred-on-close registry

/// Sites whose data (cookies/site-data/history for the site) is wiped
/// when the last tab for the site closes — Firefox "forget"/Brave
/// shredding parity. The registry itself is a user setting (persisted);
/// the wipe is executed by the shell via [`plan_forget_site`].
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ShredRegistry {
    sites: Vec<String>, // site keys, sorted, deduped
}

impl ShredRegistry {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn sites(&self) -> &[String] {
        &self.sites
    }
    pub fn is_empty(&self) -> bool {
        self.sites.is_empty()
    }
    fn key(site_or_url: &str) -> Option<String> {
        site_key(site_or_url).or_else(|| {
            let s = site_or_url.trim().to_ascii_lowercase();
            let s = s.strip_prefix("www.").unwrap_or(&s).trim_end_matches('.');
            if s.contains('.') && !s.contains(char::is_whitespace) {
                Some(s.to_string())
            } else {
                None
            }
        })
    }
    /// Mark a site for shredding. False if it has no site key.
    pub fn add(&mut self, site_or_url: &str) -> bool {
        let Some(key) = Self::key(site_or_url) else { return false };
        if !self.sites.contains(&key) {
            self.sites.push(key);
            self.sites.sort();
        }
        true
    }
    pub fn remove(&mut self, site_or_url: &str) -> bool {
        let Some(key) = Self::key(site_or_url) else { return false };
        let before = self.sites.len();
        self.sites.retain(|s| s != &key);
        self.sites.len() != before
    }
    /// Toggle; returns the new marked state, None if unkeyable.
    pub fn toggle(&mut self, site_or_url: &str) -> Option<bool> {
        if self.should_shred(site_or_url) {
            self.remove(site_or_url);
            Some(false)
        } else if self.add(site_or_url) {
            Some(true)
        } else {
            None
        }
    }
    /// Exact site-key match (subdomains are their own site keys and
    /// must be marked separately — shredding is destructive, so no
    /// surprise widening).
    pub fn should_shred(&self, site_or_url: &str) -> bool {
        Self::key(site_or_url).map_or(false, |k| self.sites.contains(&k))
    }
    pub fn to_json(&self) -> Value {
        json!({ "sites": self.sites })
    }
    pub fn from_json(v: &Value) -> Self {
        let mut out = ShredRegistry::new();
        for item in get_arr(v, "sites") {
            if let Some(s) = item.as_str() {
                out.add(s);
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;

    fn records() -> Vec<DataRecord> {
        vec![
            DataRecord::new(1, DataType::History, T, Some("https://a.com/x")),
            DataRecord::new(2, DataType::History, T - 2 * DAY_MS, Some("https://b.com")),
            DataRecord::new(3, DataType::Cookies, T - 30 * 60_000, Some("https://www.a.com")),
            DataRecord::new(4, DataType::Cache, T - 40 * DAY_MS, None),
            DataRecord::new(5, DataType::Downloads, T, Some("https://a.com/f.zip")),
            DataRecord::new(6, DataType::History, T + DAY_MS, Some("https://future.com")),
        ]
    }

    #[test]
    fn plan_by_type_and_range() {
        let r = records();
        let plan = plan_clear(&r, &[DataType::History], TimeRange::Last24Hours, T);
        assert_eq!(plan.ids_for(DataType::History), [1], "old + future excluded");
        assert_eq!(plan.kept, 5);
        let plan = plan_clear(
            &r,
            &[DataType::History, DataType::Cookies, DataType::Cache],
            TimeRange::AllTime,
            T,
        );
        assert_eq!(plan.total(), 5);
        assert_eq!(plan.count_for(DataType::History), 3);
        assert_eq!(plan.count_for(DataType::Downloads), 0, "unselected type kept");
        // Empty type selection deletes nothing, ever.
        assert!(plan_clear(&r, &[], TimeRange::AllTime, T).is_empty());
        // Custom range is half-open and order-tolerant.
        let plan = plan_clear(
            &r,
            &[DataType::History],
            TimeRange::Custom { from_ms: T, to_ms: T - 3 * DAY_MS },
            T,
        );
        assert_eq!(plan.ids_for(DataType::History), [2]);
        assert!(TimeRange::LastHour.contains(T, T));
        assert!(!TimeRange::LastHour.contains(T - HOUR_MS - 1, T));
    }

    #[test]
    fn forget_site_plan() {
        let r = records();
        let plan = plan_forget_site(&r, "https://www.a.com/page", false);
        assert_eq!(plan.total(), 3, "history+cookies+downloads for a.com");
        assert_eq!(plan.count_for(DataType::Cache), 0, "global records untouched");
        let mut r2 = records();
        r2.push(DataRecord::new(7, DataType::Cookies, T, Some("https://news.a.com")));
        assert_eq!(plan_forget_site(&r2, "a.com", false).total(), 3);
        assert_eq!(plan_forget_site(&r2, "a.com", true).total(), 4);
        assert!(site_matches("news.a.com", "a.com", true));
        assert!(!site_matches("nota.com", "a.com", true));
        assert!(!site_matches("a.com.evil.io", "a.com", true));
    }

    #[test]
    fn shred_registry_lifecycle() {
        let mut reg = ShredRegistry::new();
        assert!(reg.add("https://www.Bank.Example.com/login"));
        assert!(reg.add("bank.example.com"), "dedupe");
        assert_eq!(reg.sites(), ["bank.example.com"]);
        assert!(reg.should_shred("https://bank.example.com/other"));
        assert!(!reg.should_shred("https://sub.bank.example.com"), "exact only");
        assert!(!reg.add("about:blank"));
        assert_eq!(reg.toggle("bank.example.com"), Some(false));
        assert!(!reg.should_shred("bank.example.com"));
        assert_eq!(reg.toggle("bank.example.com"), Some(true));
        let back = ShredRegistry::from_json(&reg.to_json());
        assert_eq!(back, reg);
        assert!(reg.remove("bank.example.com"));
        assert!(reg.is_empty());
        assert_eq!(ShredRegistry::from_json(&Value::Null).sites().len(), 0);
    }

    #[test]
    fn type_strings_and_defaults() {
        for t in DataType::ALL {
            assert_eq!(DataType::from_str(t.as_str()), Some(t));
        }
        assert_eq!(DataType::from_str("bookmarks"), None, "never clearable");
        assert!(DataType::History.default_selected());
        assert!(!DataType::Downloads.default_selected());
    }
}
