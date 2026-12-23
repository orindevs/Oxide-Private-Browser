//! [`ProfileStore`]: one directory, one JSON file per concern, all local.
//! The shell opens it at startup and calls the `save_*` methods after
//! mutations (or `save_all` on exit). Private/Tor data never enters these
//! structures in persisted form — see history/downloads/shield/session.

use crate::bookmarks::Bookmarks;
use crate::downloads::Downloads;
use crate::error::Result;
use crate::history::History;
use crate::persist::{load_json, save_json};
use crate::search::SearchEngines;
use crate::session::Session;
use crate::settings::{Onboarding, Settings};
use crate::shield::ShieldData;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ClearDataOptions {
    pub history: bool,
    pub downloads: bool,
    pub shield_counters: bool,
    pub session: bool,
    // Bookmarks/settings are user-curated: never part of "clear data".
}
impl ClearDataOptions {
    pub fn all() -> Self {
        ClearDataOptions { history: true, downloads: true, shield_counters: true, session: true }
    }
}

#[derive(Debug)]
pub struct ProfileStore {
    dir: PathBuf,
    pub history: History,
    pub bookmarks: Bookmarks,
    pub downloads: Downloads,
    pub settings: Settings,
    pub onboarding: Onboarding,
    pub search_engines: SearchEngines,
    pub shield: ShieldData,
    pub session: Session,
    /// Files that were corrupt at load and moved aside (tell the user).
    pub quarantined_files: Vec<PathBuf>,
    /// Downloads that were mid-flight at last exit.
    pub interrupted_downloads: usize,
}

impl ProfileStore {
    /// Load (or initialise) a profile directory. Missing files mean
    /// defaults; corrupt files are quarantined, never fatal.
    pub fn open(dir: impl AsRef<Path>) -> Result<Self> {
        let dir = dir.as_ref().to_path_buf();
        std::fs::create_dir_all(&dir)
            .map_err(|e| crate::error::DataError::Io { path: dir.clone(), source: e })?;
        let mut quarantined = Vec::new();
        let mut load = |name: &str| -> Result<serde_json::Value> {
            let loaded = load_json(&dir.join(name))?;
            if let Some(q) = loaded.quarantined { quarantined.push(q); }
            Ok(loaded.data)
        };
        let history = History::from_json(&load("history.json")?);
        let bookmarks = Bookmarks::from_json(&load("bookmarks.json")?);
        let mut downloads = Downloads::from_json(&load("downloads.json")?);
        let interrupted_downloads = downloads.mark_interrupted_on_load();
        let settings = Settings::from_json(&load("settings.json")?);
        let onboarding = Onboarding::from_json(&load("onboarding.json")?);
        let search_engines = SearchEngines::from_json(&load("search_engines.json")?);
        let shield = ShieldData::from_json(&load("shield.json")?);
        let session = Session::from_json(&load("session.json")?);
        Ok(ProfileStore {
            dir, history, bookmarks, downloads, settings, onboarding,
            search_engines, shield, session,
            quarantined_files: quarantined, interrupted_downloads,
        })
    }

    pub fn dir(&self) -> &Path { &self.dir }
    fn path(&self, name: &str) -> PathBuf { self.dir.join(name) }

    pub fn save_history(&self) -> Result<()> { save_json(&self.path("history.json"), &self.history.to_json()) }
    pub fn save_bookmarks(&self) -> Result<()> { save_json(&self.path("bookmarks.json"), &self.bookmarks.to_json()) }
    pub fn save_downloads(&self) -> Result<()> { save_json(&self.path("downloads.json"), &self.downloads.to_json()) }
    pub fn save_settings(&self) -> Result<()> { save_json(&self.path("settings.json"), &self.settings.clone().sanitized().to_json()) }
    pub fn save_onboarding(&self) -> Result<()> { save_json(&self.path("onboarding.json"), &self.onboarding.to_json()) }
    pub fn save_search_engines(&self) -> Result<()> { save_json(&self.path("search_engines.json"), &self.search_engines.to_json()) }
    pub fn save_shield(&self) -> Result<()> { save_json(&self.path("shield.json"), &self.shield.to_json()) }
    pub fn save_session(&self) -> Result<()> { save_json(&self.path("session.json"), &self.session.to_json()) }

    pub fn save_all(&self) -> Result<()> {
        self.save_history()?;
        self.save_bookmarks()?;
        self.save_downloads()?;
        self.save_settings()?;
        self.save_onboarding()?;
        self.save_search_engines()?;
        self.save_shield()?;
        self.save_session()
    }

    /// Apply clear-on-exit preferences, then persist everything.
    /// Call on clean shutdown after marking the session clean.
    pub fn shutdown(&mut self) -> Result<()> {
        if self.settings.clear_history_on_exit { self.history.clear(); }
        if self.settings.clear_downloads_on_exit { self.downloads.clear_finished(); }
        self.downloads.clear_ephemeral();
        self.shield.clear_ephemeral();
        self.session.clean_shutdown = true;
        self.save_all()
    }

    pub fn clear_browsing_data(&mut self, options: ClearDataOptions) -> Result<()> {
        if options.history { self.history.clear(); self.save_history()?; }
        if options.downloads { self.downloads.clear_all(); self.save_downloads()?; }
        if options.shield_counters { self.shield.reset_counters(None); self.save_shield()?; }
        if options.session { self.session = Session::default(); self.save_session()?; }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bookmarks::TOOLBAR_ID;
    use crate::shield::BlockKind;
    use crate::ProfileKind;
    const T: i64 = 1_700_000_000_000;

    fn temp_dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir()
            .join(format!("oxide-store-test-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        d
    }

    #[test]
    fn full_roundtrip_and_private_never_on_disk() {
        let dir = temp_dir("roundtrip");
        {
            let mut store = ProfileStore::open(&dir).unwrap();
            assert!(store.onboarding.should_show());
            store.history.record_visit(ProfileKind::Standard, "https://a.com", "A", false, T);
            store.history.record_visit(ProfileKind::Private, "https://secret.example", "S", false, T);
            store.history.record_visit(ProfileKind::Tor, "https://hidden.onion", "H", false, T);
            store.bookmarks.add_bookmark(TOOLBAR_ID, "A", "https://a.com", T).unwrap();
            store.downloads.start(ProfileKind::Private, "https://secret.example/f.zip", "f.zip", "/tmp/f.zip", "", None, T);
            store.shield.record_blocked(ProfileKind::Private, "https://secret.example", BlockKind::Ad, 9, T);
            store.shield.record_blocked(ProfileKind::Standard, "https://a.com", BlockKind::Ad, 2, T);
            store.session = Session::capture(vec![(vec![
                (ProfileKind::Standard, "https://a.com".into(), "A".into(), false),
                (ProfileKind::Private, "https://secret.example".into(), "S".into(), false),
            ], 0)], T, false);
            store.settings.theme = crate::settings::Theme::Dark;
            store.onboarding.skip(T);
            store.save_all().unwrap();
        }
        // Nothing private/Tor anywhere on disk.
        for entry in std::fs::read_dir(&dir).unwrap() {
            let path = entry.unwrap().path();
            let text = std::fs::read_to_string(&path).unwrap();
            assert!(!text.contains("secret.example"), "leak in {}", path.display());
            assert!(!text.contains("hidden.onion"), "leak in {}", path.display());
        }
        let store = ProfileStore::open(&dir).unwrap();
        assert_eq!(store.history.len(), 1);
        assert_eq!(store.bookmarks.bookmark_count(), 1);
        assert_eq!(store.downloads.records().len(), 0);
        assert_eq!(store.shield.persisted_totals().total(), 2);
        assert_eq!(store.session.tab_count(), 1);
        assert!(store.session.crashed_last_run());
        assert_eq!(store.settings.theme, crate::settings::Theme::Dark);
        assert!(!store.onboarding.should_show());
        assert!(store.quarantined_files.is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn corrupt_file_quarantined_others_load() {
        let dir = temp_dir("corrupt");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("history.json"), "{broken").unwrap();
        let mut store = ProfileStore::open(&dir).unwrap();
        assert_eq!(store.quarantined_files.len(), 1);
        assert!(store.history.is_empty());
        store.history.record_visit(ProfileKind::Standard, "https://a.com", "A", false, T);
        store.save_history().unwrap();
        assert_eq!(ProfileStore::open(&dir).unwrap().history.len(), 1);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn clear_data_and_shutdown_prefs() {
        let dir = temp_dir("clear");
        let mut store = ProfileStore::open(&dir).unwrap();
        store.history.record_visit(ProfileKind::Standard, "https://a.com", "A", false, T);
        store.bookmarks.add_bookmark(TOOLBAR_ID, "A", "https://a.com", T).unwrap();
        store.clear_browsing_data(ClearDataOptions::all()).unwrap();
        assert!(store.history.is_empty());
        assert_eq!(store.bookmarks.bookmark_count(), 1, "bookmarks survive clear-data");
        store.history.record_visit(ProfileKind::Standard, "https://b.com", "B", false, T);
        store.settings.clear_history_on_exit = true;
        store.shutdown().unwrap();
        let reopened = ProfileStore::open(&dir).unwrap();
        assert!(reopened.history.is_empty());
        assert!(reopened.session.clean_shutdown);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
