//! Browsing history. Private/Tor visits are refused here, at the data
//! layer, so a shell bug cannot persist them. Only http/https/file URLs.

use crate::persist::{get_arr, get_i64, get_str, get_u64};
use crate::url_util::{host_of, is_persistable_url, normalize_url};
use crate::ProfileKind;
use serde_json::{json, Value};

pub const MAX_ENTRIES: usize = 20_000;
const DAY_MS: i64 = 86_400_000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryEntry {
    pub id: u64,
    pub url: String,
    pub title: String,
    pub visit_count: u32,
    pub typed_count: u32,
    pub first_visit_ms: i64,
    pub last_visit_ms: i64,
}

#[derive(Debug, Clone, Default)]
pub struct History {
    entries: Vec<HistoryEntry>,
    next_id: u64,
}

impl History {
    pub fn new() -> Self { Self::default() }
    pub fn len(&self) -> usize { self.entries.len() }
    pub fn is_empty(&self) -> bool { self.entries.is_empty() }
    pub fn entries(&self) -> &[HistoryEntry] { &self.entries }

    /// Record a visit. Returns the entry id, or None when the visit must
    /// not be persisted (private/Tor profile or transient scheme).
    /// `typed` = user typed/picked it in the omnibox (frecency signal).
    pub fn record_visit(
        &mut self,
        profile: ProfileKind,
        url: &str,
        title: &str,
        typed: bool,
        now_ms: i64,
    ) -> Option<u64> {
        if !profile.persists_to_disk() || !is_persistable_url(url) {
            return None;
        }
        let url = normalize_url(url);
        if let Some(e) = self.entries.iter_mut().find(|e| e.url == url) {
            e.visit_count = e.visit_count.saturating_add(1);
            if typed { e.typed_count = e.typed_count.saturating_add(1); }
            e.last_visit_ms = e.last_visit_ms.max(now_ms);
            if !title.trim().is_empty() { e.title = title.trim().to_string(); }
            return Some(e.id);
        }
        self.next_id += 1;
        let id = self.next_id;
        self.entries.push(HistoryEntry {
            id,
            url,
            title: title.trim().to_string(),
            visit_count: 1,
            typed_count: u32::from(typed),
            first_visit_ms: now_ms,
            last_visit_ms: now_ms,
        });
        self.prune_to(MAX_ENTRIES);
        Some(id)
    }

    /// Title often arrives after navigation commits.
    pub fn set_title(&mut self, url: &str, title: &str) -> bool {
        let url = normalize_url(url);
        match self.entries.iter_mut().find(|e| e.url == url) {
            Some(e) if !title.trim().is_empty() => { e.title = title.trim().to_string(); true }
            _ => false,
        }
    }

    pub fn get(&self, url: &str) -> Option<&HistoryEntry> {
        let url = normalize_url(url);
        self.entries.iter().find(|e| e.url == url)
    }

    /// Most recent first.
    pub fn recent(&self, limit: usize) -> Vec<&HistoryEntry> {
        let mut v: Vec<_> = self.entries.iter().collect();
        v.sort_by(|a, b| b.last_visit_ms.cmp(&a.last_visit_ms).then(b.id.cmp(&a.id)));
        v.truncate(limit);
        v
    }

    /// Substring search over title+url, ranked by a simple frecency:
    /// visits + typed bonus, decayed by age. Empty query = recent.
    pub fn search(&self, query: &str, limit: usize, now_ms: i64) -> Vec<&HistoryEntry> {
        let q = query.trim().to_ascii_lowercase();
        if q.is_empty() { return self.recent(limit); }
        let mut hits: Vec<(&HistoryEntry, f64)> = self
            .entries
            .iter()
            .filter(|e| {
                e.url.to_ascii_lowercase().contains(&q)
                    || e.title.to_ascii_lowercase().contains(&q)
            })
            .map(|e| (e, frecency(e, now_ms)))
            .collect();
        hits.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
        hits.truncate(limit);
        hits.into_iter().map(|(e, _)| e).collect()
    }

    /// Top sites for the new-tab page: one entry per host, frecency-ranked.
    pub fn top_sites(&self, limit: usize, now_ms: i64) -> Vec<&HistoryEntry> {
        let mut best: Vec<(&HistoryEntry, f64)> = Vec::new();
        for e in &self.entries {
            let Some(host) = host_of(&e.url) else { continue };
            let score = frecency(e, now_ms);
            match best.iter_mut().find(|(b, _)| host_of(&b.url).as_deref() == Some(host.as_str())) {
                Some(slot) if score > slot.1 => *slot = (e, score),
                Some(_) => {}
                None => best.push((e, score)),
            }
        }
        best.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
        best.truncate(limit);
        best.into_iter().map(|(e, _)| e).collect()
    }

    pub fn delete(&mut self, id: u64) -> bool {
        let before = self.entries.len();
        self.entries.retain(|e| e.id != id);
        self.entries.len() != before
    }
    pub fn delete_url(&mut self, url: &str) -> bool {
        let url = normalize_url(url);
        let before = self.entries.len();
        self.entries.retain(|e| e.url != url);
        self.entries.len() != before
    }
    /// Delete visits in [from_ms, to_ms). Returns how many were removed.
    pub fn delete_range(&mut self, from_ms: i64, to_ms: i64) -> usize {
        let before = self.entries.len();
        self.entries.retain(|e| e.last_visit_ms < from_ms || e.last_visit_ms >= to_ms);
        before - self.entries.len()
    }
    pub fn delete_host(&mut self, host: &str) -> usize {
        let host = host.to_ascii_lowercase();
        let before = self.entries.len();
        self.entries.retain(|e| host_of(&e.url).as_deref() != Some(host.as_str()));
        before - self.entries.len()
    }
    pub fn clear(&mut self) { self.entries.clear(); }

    fn prune_to(&mut self, max: usize) {
        if self.entries.len() <= max { return; }
        self.entries.sort_by_key(|e| e.last_visit_ms);
        let drop = self.entries.len() - max;
        self.entries.drain(..drop);
    }
    /// Drop entries not visited within `max_age_days` (0 = keep forever).
    pub fn prune_older_than(&mut self, max_age_days: u32, now_ms: i64) -> usize {
        if max_age_days == 0 { return 0; }
        let cutoff = now_ms - i64::from(max_age_days) * DAY_MS;
        let before = self.entries.len();
        self.entries.retain(|e| e.last_visit_ms >= cutoff);
        before - self.entries.len()
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "next_id": self.next_id,
            "entries": self.entries.iter().map(|e| json!({
                "id": e.id, "url": e.url, "title": e.title,
                "visit_count": e.visit_count, "typed_count": e.typed_count,
                "first_visit_ms": e.first_visit_ms, "last_visit_ms": e.last_visit_ms,
            })).collect::<Vec<_>>(),
        })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let mut h = History::new();
        for item in get_arr(v, "entries") {
            let (Some(id), Some(url)) = (get_u64(item, "id"), get_str(item, "url")) else { continue };
            if !is_persistable_url(url) { continue; }
            h.next_id = h.next_id.max(id);
            h.entries.push(HistoryEntry {
                id,
                url: url.to_string(),
                title: get_str(item, "title").unwrap_or("").to_string(),
                visit_count: get_u64(item, "visit_count").unwrap_or(1) as u32,
                typed_count: get_u64(item, "typed_count").unwrap_or(0) as u32,
                first_visit_ms: get_i64(item, "first_visit_ms").unwrap_or(0),
                last_visit_ms: get_i64(item, "last_visit_ms").unwrap_or(0),
            });
        }
        h.next_id = h.next_id.max(get_u64(v, "next_id").unwrap_or(0));
        h
    }
}

fn frecency(e: &HistoryEntry, now_ms: i64) -> f64 {
    let age_days = ((now_ms - e.last_visit_ms).max(0) as f64) / DAY_MS as f64;
    let base = f64::from(e.visit_count) + 2.0 * f64::from(e.typed_count);
    base / (1.0 + age_days)
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;
    #[test]
    fn private_tor_and_transient_never_recorded() {
        let mut h = History::new();
        assert_eq!(h.record_visit(ProfileKind::Private, "https://example.com", "x", false, T), None);
        assert_eq!(h.record_visit(ProfileKind::Tor, "https://example.com", "x", false, T), None);
        assert_eq!(h.record_visit(ProfileKind::Standard, "about:blank", "", false, T), None);
        assert_eq!(h.record_visit(ProfileKind::Standard, "oxide://newtab", "", false, T), None);
        assert!(h.is_empty());
        assert!(h.record_visit(ProfileKind::Container(1), "https://example.com", "x", false, T).is_some());
    }
    #[test]
    fn dedupe_normalises_and_counts() {
        let mut h = History::new();
        let a = h.record_visit(ProfileKind::Standard, "https://Example.com/#a", "One", true, T).unwrap();
        let b = h.record_visit(ProfileKind::Standard, "https://example.com", "", false, T + 10).unwrap();
        assert_eq!(a, b);
        assert_eq!(h.len(), 1);
        let e = h.get("https://EXAMPLE.com/").unwrap();
        assert_eq!((e.visit_count, e.typed_count, e.title.as_str()), (2, 1, "One"));
        assert_eq!(e.last_visit_ms, T + 10);
        assert!(h.set_title("https://example.com", "Two"));
        assert_eq!(h.get("https://example.com").unwrap().title, "Two");
    }
    #[test]
    fn search_ranking_and_recent() {
        let mut h = History::new();
        for _ in 0..5 { h.record_visit(ProfileKind::Standard, "https://rust-lang.org", "Rust", false, T); }
        h.record_visit(ProfileKind::Standard, "https://example.com/rust", "Other", false, T + 1000);
        h.record_visit(ProfileKind::Standard, "https://news.site", "News", false, T + 2000);
        let hits = h.search("RUST", 10, T + 2000);
        assert_eq!(hits.len(), 2);
        assert_eq!(hits[0].url, "https://rust-lang.org");
        assert_eq!(h.search("", 2, T)[0].url, "https://news.site");
        assert!(h.search("nomatch", 10, T).is_empty());
    }
    #[test]
    fn top_sites_one_per_host() {
        let mut h = History::new();
        h.record_visit(ProfileKind::Standard, "https://example.com/a", "A", false, T);
        h.record_visit(ProfileKind::Standard, "https://example.com/b", "B", false, T);
        h.record_visit(ProfileKind::Standard, "https://other.com", "C", false, T);
        let top = h.top_sites(10, T);
        assert_eq!(top.len(), 2);
    }
    #[test]
    fn deletion_variants() {
        let mut h = History::new();
        h.record_visit(ProfileKind::Standard, "https://a.com", "", false, T);
        h.record_visit(ProfileKind::Standard, "https://a.com/x", "", false, T + DAY_MS);
        h.record_visit(ProfileKind::Standard, "https://b.com", "", false, T + 2 * DAY_MS);
        assert_eq!(h.delete_range(T + DAY_MS, T + 2 * DAY_MS), 1);
        assert_eq!(h.delete_host("A.COM"), 1);
        assert!(h.delete_url("https://b.com/"));
        assert!(!h.delete(999));
        h.record_visit(ProfileKind::Standard, "https://c.com", "", false, T);
        assert_eq!(h.prune_older_than(1, T + 2 * DAY_MS), 1);
        assert_eq!(h.prune_older_than(0, T + 999 * DAY_MS), 0);
        h.clear();
        assert!(h.is_empty());
    }
    #[test]
    fn json_roundtrip_skips_bad_rows() {
        let mut h = History::new();
        h.record_visit(ProfileKind::Standard, "https://a.com", "A", true, T);
        let back = History::from_json(&h.to_json());
        assert_eq!(back.entries(), h.entries());
        let dirty = json!({"next_id": 5, "entries": [
            {"id": 3, "url": "javascript:alert(1)"},
            {"url": "https://no-id.com"},
            {"id": 4, "url": "https://ok.com"}
        ]});
        let h2 = History::from_json(&dirty);
        assert_eq!(h2.len(), 1);
        // next id continues past the stored counter, never reuses
        let mut h2 = h2;
        assert_eq!(h2.record_visit(ProfileKind::Standard, "https://new.com", "", false, T), Some(6));
    }
}
