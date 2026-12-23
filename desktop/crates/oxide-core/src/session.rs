//! Session restore. Only standard/container tabs are written; private
//! and Tor tabs are filtered at save time in this layer, so a restored
//! session can never resurrect them. Crash detection: the shell writes
//! `clean_shutdown: false` while running and flips it on clean exit;
//! finding `false` at startup means the last run crashed/was killed.

use crate::persist::{get_arr, get_bool, get_i64, get_str, get_u64};
use crate::url_util::is_persistable_url;
use crate::ProfileKind;
use serde_json::{json, Value};

pub const MAX_TABS_PER_WINDOW: usize = 500;
pub const MAX_WINDOWS: usize = 50;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionTab {
    pub url: String,
    pub title: String,
    pub pinned: bool,
    /// Container id; None = standard profile. Private/Tor have no
    /// representation here by design.
    pub container: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionWindow {
    pub tabs: Vec<SessionTab>,
    pub active_tab: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Session {
    pub windows: Vec<SessionWindow>,
    pub saved_ms: i64,
    pub clean_shutdown: bool,
}
impl Default for Session {
    fn default() -> Self {
        Session { windows: Vec::new(), saved_ms: 0, clean_shutdown: true }
    }
}

impl Session {
    pub fn tab_count(&self) -> usize { self.windows.iter().map(|w| w.tabs.len()).sum() }
    pub fn is_empty(&self) -> bool { self.tab_count() == 0 }
    /// True when a previous session exists and did not shut down cleanly.
    pub fn crashed_last_run(&self) -> bool {
        !self.is_empty() && !self.clean_shutdown
    }

    /// Build a persistable session from live tabs, dropping anything that
    /// must not reach disk. Input: (profile, url, title, pinned) per tab,
    /// grouped by window, with the active index per window.
    pub fn capture(
        windows: Vec<(Vec<(ProfileKind, String, String, bool)>, usize)>,
        saved_ms: i64,
        clean_shutdown: bool,
    ) -> Session {
        let mut out_windows = Vec::new();
        for (tabs, active) in windows.into_iter().take(MAX_WINDOWS) {
            let mut kept: Vec<SessionTab> = Vec::new();
            let mut new_active = 0usize;
            for (i, (profile, url, title, pinned)) in tabs.into_iter().enumerate() {
                let container = match profile {
                    ProfileKind::Standard => None,
                    ProfileKind::Container(id) => Some(id),
                    ProfileKind::Private | ProfileKind::Tor => continue,
                };
                if !is_persistable_url(&url) { continue; }
                if i <= active { new_active = kept.len(); }
                kept.push(SessionTab { url, title, pinned, container });
                if kept.len() >= MAX_TABS_PER_WINDOW { break; }
            }
            if !kept.is_empty() {
                new_active = new_active.min(kept.len() - 1);
                out_windows.push(SessionWindow { tabs: kept, active_tab: new_active });
            }
        }
        Session { windows: out_windows, saved_ms, clean_shutdown }
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "saved_ms": self.saved_ms,
            "clean_shutdown": self.clean_shutdown,
            "windows": self.windows.iter().map(|w| json!({
                "active_tab": w.active_tab,
                "tabs": w.tabs.iter().map(|t| json!({
                    "url": t.url, "title": t.title,
                    "pinned": t.pinned, "container": t.container,
                })).collect::<Vec<_>>(),
            })).collect::<Vec<_>>(),
        })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let mut session = Session {
            saved_ms: get_i64(v, "saved_ms").unwrap_or(0),
            clean_shutdown: get_bool(v, "clean_shutdown").unwrap_or(true),
            windows: Vec::new(),
        };
        for w in get_arr(v, "windows").iter().take(MAX_WINDOWS) {
            let tabs: Vec<SessionTab> = get_arr(w, "tabs").iter()
                .take(MAX_TABS_PER_WINDOW)
                .filter_map(|t| {
                    let url = get_str(t, "url")?;
                    if !is_persistable_url(url) { return None; }
                    Some(SessionTab {
                        url: url.to_string(),
                        title: get_str(t, "title").unwrap_or("").to_string(),
                        pinned: get_bool(t, "pinned").unwrap_or(false),
                        container: get_u64(t, "container").map(|c| c as u32),
                    })
                })
                .collect();
            if tabs.is_empty() { continue; }
            let active = (get_u64(w, "active_tab").unwrap_or(0) as usize).min(tabs.len() - 1);
            session.windows.push(SessionWindow { tabs, active_tab: active });
        }
        session
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn tab(p: ProfileKind, url: &str) -> (ProfileKind, String, String, bool) {
        (p, url.to_string(), "t".to_string(), false)
    }
    #[test]
    fn capture_drops_private_tor_and_transient() {
        let s = Session::capture(vec![(vec![
            tab(ProfileKind::Standard, "https://a.com"),
            tab(ProfileKind::Private, "https://secret.com"),
            tab(ProfileKind::Tor, "https://x.onion"),
            tab(ProfileKind::Standard, "oxide://newtab"),
            tab(ProfileKind::Container(3), "https://work.com"),
        ], 4)], 100, false);
        assert_eq!(s.tab_count(), 2);
        assert_eq!(s.windows[0].tabs[1].container, Some(3));
        assert_eq!(s.windows[0].active_tab, 1);
        let text = s.to_json().to_string();
        assert!(!text.contains("secret") && !text.contains("onion"));
        assert!(s.crashed_last_run());
    }
    #[test]
    fn active_index_remapped_after_filtering() {
        let s = Session::capture(vec![(vec![
            tab(ProfileKind::Private, "https://secret.com"),
            tab(ProfileKind::Standard, "https://a.com"),
            tab(ProfileKind::Standard, "https://b.com"),
        ], 1)], 0, true);
        assert_eq!(s.windows[0].active_tab, 0);
        assert!(!s.crashed_last_run());
    }
    #[test]
    fn empty_windows_dropped_and_roundtrip() {
        let s = Session::capture(vec![
            (vec![tab(ProfileKind::Private, "https://secret.com")], 0),
            (vec![tab(ProfileKind::Standard, "https://a.com")], 0),
        ], 7, true);
        assert_eq!(s.windows.len(), 1);
        assert_eq!(Session::from_json(&s.to_json()), s);
        assert!(Session::default().is_empty());
        assert!(!Session::default().crashed_last_run());
    }
    #[test]
    fn load_clamps_and_filters() {
        let v = json!({"saved_ms": 1, "clean_shutdown": false, "windows": [
            {"active_tab": 99, "tabs": [
                {"url": "javascript:alert(1)"},
                {"url": "https://ok.com", "pinned": true}
            ]},
            {"active_tab": 0, "tabs": []}
        ]});
        let s = Session::from_json(&v);
        assert_eq!(s.windows.len(), 1);
        assert_eq!(s.windows[0].active_tab, 0);
        assert!(s.windows[0].tabs[0].pinned);
        assert!(s.crashed_last_run());
    }
}
