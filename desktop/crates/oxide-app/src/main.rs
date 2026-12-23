//! Oxide Desktop shell (Phase 1 MVP + Phase 2 slice): Rust + CEF
//! Chromium (direct `cef`,
//! docs/DECISION-shell.md). One CEF Views window: amber-glass chrome
//! BrowserView on top, one content BrowserView per tab below.
//! Chrome/home/panels are the local `ui/` pages served by an embedded
//! loopback server; UI <-> Rust IPC is JSON over that server
//! (GET /api/state, POST /api/action). No external network is required
//! by the shell itself; Tor is NOT started here (Phase 3, RDP proof —
//! sandbox Tor caused per-relay IP approval spam, 2026-12-20).

#[cfg(not(feature = "cef"))]
fn main() {
    println!("oxide-app needs the cef feature: cargo run -p oxide-app --features cef");
}

// ---- Spaces: each Space has its own tabs (pure logic, unit-tested
// without CEF). The shell's authoritative assignment is
// TabSnap.space_id, persisted with the session for standard/container
// tabs; private tabs carry it in memory only and are never persisted.
// A tab belongs to exactly one Space: when Spaces exist there is no
// "unassigned, shown everywhere" state.

/// Claim every tab whose Space is unassigned (0) or unknown (its Space
/// was deleted) for the first known Space, so existing tabs stay in
/// the first Space and a new Space starts empty. With no Spaces, tabs
/// are left unassigned and all show, as before. Returns how many tabs
/// were reassigned.
#[cfg_attr(not(feature = "cef"), allow(dead_code))]
fn reconcile_tab_spaces(tab_spaces: &mut [u64], known_spaces: &[u64]) -> usize {
    let Some(&first) = known_spaces.first() else { return 0 };
    let mut changed = 0;
    for space in tab_spaces.iter_mut() {
        if *space == 0 || !known_spaces.contains(space) {
            *space = first;
            changed += 1;
        }
    }
    changed
}

/// The tab to activate in a Space: the most recently used one (ties go
/// to the later tab in strip order). `tabs` is (id, space_id,
/// last_active). None when the Space is empty — the caller opens Home.
#[cfg_attr(not(feature = "cef"), allow(dead_code))]
fn pick_tab_in_space(tabs: &[(u64, u64, u64)], space: u64) -> Option<u64> {
    tabs.iter()
        .enumerate()
        .filter(|(_, (_, tab_space, _))| *tab_space == space)
        .max_by_key(|(i, (_, _, last_active))| (*last_active, *i))
        .map(|(_, (id, _, _))| *id)
}


/// Primary language subtag from a declared tag ("es-ES" -> "es").
/// Empty for missing/undetermined tags so detection can take over.
#[cfg_attr(not(feature = "cef"), allow(dead_code))]
fn normalize_lang_tag(tag: &str) -> String {
    let primary = tag.trim().to_ascii_lowercase()
        .split(['-', '_']).next().unwrap_or("").to_string();
    if (2..=3).contains(&primary.len())
        && primary.chars().all(|c| c.is_ascii_alphabetic())
        && primary != "und" && primary != "zxx" {
        primary
    } else { String::new() }
}

/// Dominant non-Latin script in a text sample -> representative
/// language code, for pages that declare no lang. Only a script
/// signal (Arabic could be Urdu/Persian): enough to know the page
/// is not in a Latin-script user language and offer Translate.
#[cfg_attr(not(feature = "cef"), allow(dead_code))]
fn dominant_script_lang(text: &str) -> &'static str {
    const SCRIPTS: &[(&str, std::ops::RangeInclusive<char>)] = &[
        ("ar", '\u{0600}'..='\u{06ff}'), ("he", '\u{0590}'..='\u{05ff}'),
        ("ru", '\u{0400}'..='\u{04ff}'), ("el", '\u{0370}'..='\u{03ff}'),
        ("hy", '\u{0530}'..='\u{058f}'), ("ka", '\u{10a0}'..='\u{10ff}'),
        ("hi", '\u{0900}'..='\u{097f}'), ("bn", '\u{0980}'..='\u{09ff}'),
        ("ta", '\u{0b80}'..='\u{0bff}'), ("th", '\u{0e00}'..='\u{0e7f}'),
        ("ko", '\u{ac00}'..='\u{d7af}'), ("ja", '\u{3040}'..='\u{30ff}'),
        ("zh", '\u{4e00}'..='\u{9fff}'),
    ];
    let letters = text.chars().filter(|c| c.is_alphabetic()).count();
    if letters < 20 { return ""; }
    let (lang, count) = SCRIPTS.iter()
        .map(|(lang, range)| (*lang, text.chars().filter(|c| range.contains(c)).count()))
        .max_by_key(|(_, n)| *n).unwrap_or(("", 0));
    if count >= 20 && count * 2 > letters { lang } else { "" }
}

#[cfg(test)]
mod space_tab_tests {
    use super::{dominant_script_lang, normalize_lang_tag, pick_tab_in_space, reconcile_tab_spaces};

    #[test]
    fn unassigned_tabs_are_claimed_by_first_space() {
        let mut tabs = [0, 0, 2];
        assert_eq!(reconcile_tab_spaces(&mut tabs, &[1, 2]), 2);
        assert_eq!(tabs, [1, 1, 2]);
    }

    #[test]
    fn tabs_in_deleted_space_move_to_first_space() {
        let mut tabs = [9, 2, 0];
        assert_eq!(reconcile_tab_spaces(&mut tabs, &[1, 2]), 2);
        assert_eq!(tabs, [1, 2, 1]);
    }

    #[test]
    fn no_spaces_leaves_tabs_unassigned() {
        let mut tabs = [0, 0];
        assert_eq!(reconcile_tab_spaces(&mut tabs, &[]), 0);
        assert_eq!(tabs, [0, 0]);
    }

    #[test]
    fn already_assigned_tabs_are_untouched() {
        let mut tabs = [2, 1, 2];
        assert_eq!(reconcile_tab_spaces(&mut tabs, &[1, 2]), 0);
        assert_eq!(tabs, [2, 1, 2]);
    }

    #[test]
    fn pick_prefers_most_recent_tab_in_space() {
        // (id, space, last_active): tab 3 is newer but in Space 2.
        let tabs = [(1, 1, 10), (2, 1, 30), (3, 2, 99)];
        assert_eq!(pick_tab_in_space(&tabs, 1), Some(2));
        assert_eq!(pick_tab_in_space(&tabs, 2), Some(3));
    }

    #[test]
    fn pick_empty_space_is_none() {
        let tabs = [(1, 1, 10)];
        assert_eq!(pick_tab_in_space(&tabs, 2), None);
        assert_eq!(pick_tab_in_space(&[], 1), None);
    }

    #[test]
    fn pick_tie_goes_to_later_tab() {
        let tabs = [(1, 1, 0), (2, 1, 0), (3, 1, 0)];
        assert_eq!(pick_tab_in_space(&tabs, 1), Some(3));
    }

    #[test]
    fn lang_tag_normalizes_to_primary_subtag() {
        assert_eq!(normalize_lang_tag("es-ES"), "es");
        assert_eq!(normalize_lang_tag(" PT_br "), "pt");
        assert_eq!(normalize_lang_tag("und"), "");
        assert_eq!(normalize_lang_tag(""), "");
        assert_eq!(normalize_lang_tag("english"), "");
    }

    #[test]
    fn dominant_script_detects_non_latin_pages() {
        assert_eq!(dominant_script_lang(&"\u{627}".repeat(40)), "ar");
        assert_eq!(dominant_script_lang(&"\u{6c49}".repeat(40)), "zh");
        assert_eq!(dominant_script_lang("plain english text with no other script at all here"), "");
        assert_eq!(dominant_script_lang("\u{627}\u{627}"), "");
    }
}

#[cfg(feature = "cef")]
mod app {
    use cef::*;
    use oxide_core::filter_lists::{looks_like_filter_list, ListManifest, ListSelection, CATALOG};
    use oxide_core::media_sniff::MediaSniffer;
    use oxide_core::site_permissions::{PermissionDecision, PermissionKind, SitePermissions};
    use oxide_core::containers::Containers;
    use oxide_core::extensions::{
        bundled_getrix_enabled, crx_download_url, crx_manifest_json,
        crx_resolve_localized, external_extension_json, is_chrome_web_store_url,
        is_getrix_name, is_valid_extension_id, overall_risk, parse_manifest,
        permission_summary, secure_prefs_extension_enabled,
        should_queue_ublock_install, shield_stand_down, zip_extract_all,
        zip_pack, ExtensionRegistry, SiteAccess,
        UblockState, GETRIX_BUNDLED_REL_PATH, GETRIX_SETTING_KEY,
        UBLOCK_ORIGIN_ID, UBLOCK_ORIGIN_LITE_ID, UBLOCK_WEBSTORE_URL,
    };
    use oxide_core::favicons::{
        crx_icon_data_uri, data_uri_from_bytes, extension_icon_data_uri,
        fallback_favicon_url, is_valid_icon_data_uri, pick_favicon_url,
        FaviconCache,
    };
    use oxide_core::identity::IdentityConfig;
    use oxide_core::UblockDefault;
    use oxide_core::spaces::Spaces;
    use oxide_core::sync::{export_bundle, generate_phrase, import_bundle, RecordKind, SyncState};
    use oxide_core::vault::Vault;
    use oxide_core::{classify_omnibox, OmniboxIntent, ProfileKind, Workspace};
    use oxide_shield::{CosmeticFilters, Decision, InjectionOptions, Shield};
    use std::cell::RefCell;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::path::{Path, PathBuf};
    use std::sync::{Arc, Mutex, OnceLock, RwLock};
    use std::time::{SystemTime, UNIX_EPOCH};
    #[cfg(target_os = "windows")]
    type OsEvent = sys::MSG;
    #[cfg(not(target_os = "windows"))]
    type OsEvent = sys::XEvent;

    // ---------------- shared snapshot (HTTP threads + CEF handlers) ----
    #[derive(Clone, Default)]
    pub struct TabSnap {
        pub id: u64,
        pub kind: String, // standard | private
        pub title: String,
        pub url: String,
        pub blocked: u64,
        pub loading: bool,
        pub can_back: bool,
        pub can_forward: bool,
        pub sleeping: bool,
        pub pinned: bool,
        pub container_id: u64,
        pub space_id: u64,
        pub last_active: u64,
        // Media session (Task C): muted is CEF host state
        // (set_audio_muted); audible/playing/title/artist come from
        // the token-bound page probe (CEF has no audible-tab API and
        // its AudioHandler mutes output during capture, so it cannot
        // be used for detection). In-memory only, never persisted.
        pub muted: bool,
        pub audible: bool,
        pub playing: bool,
        pub media_title: String,
        pub media_artist: String,
        pub media_pos: f64,
        pub media_dur: f64,
        pub media_video: bool,
        pub media_album: String,
        /// MediaSession artwork / video poster / og:image URL (or a
        /// small data: URI) for the Now Playing thumbnail.
        pub media_artwork: String,
        /// Page has a real media element or MediaSession metadata
        /// (playing OR paused) — drives the Now Playing widget.
        pub media_has: bool,
        /// Page-declared favicon as a data: URI, fetched once by the
        /// shell and cached locally (favicons.json). Standard tabs
        /// only — private/container/Tor icons are never fetched.
        pub favicon: String,
        /// Contextual address-bar signals from the token-bound page
        /// probe (in-memory only, never persisted): detected page
        /// language ("" = unknown), article-like page (Reader icon),
        /// visible password field (Vault icon).
        pub page_lang: String,
        pub reader_available: bool,
        pub login_form: bool,
    }
    /// Web notification captured by the page probe. In-memory only:
    /// never written by persist(), private tabs included (flagged so
    /// the UI can style them; cleared with the session).
    #[derive(Clone, Default)]
    pub struct Notif {
        pub id: u64,
        pub tab: u64,
        pub origin: String,
        pub title: String,
        pub body: String,
        pub ts: u64,
        pub private: bool,
    }
    #[derive(Clone, Default)]
    pub struct Entry {
        pub url: String,
        pub title: String,
        pub ts: u64,
    }
    #[derive(Clone, Default)]
    pub struct Download {
        pub id: u32,
        pub name: String,
        pub url: String,
        pub path: String,
        pub percent: i32,
        // in-progress | paused | complete | canceled | interrupted
        pub state: String,
        pub received: i64,
        pub total: i64, // -1/0 = server did not say
        pub kind: String, // tab kind that started it; private never persists
    }
    #[derive(Clone)]
    pub struct Prefs {
        pub search_engine: String,
        pub shield_level: String,
        pub download_dir: String,
        pub theme: String,
        pub homepage: String,
        /// Phase 8: every other setting (camelCase UI key -> string
        /// value; booleans as "true"/"false"). Persisted generically so
        /// a settings toggle can never again be UI-only/hardcoded.
        pub extra: std::collections::BTreeMap<String, String>,
    }
    impl Prefs {
        pub fn get_bool(&self, key: &str, default: bool) -> bool {
            self.extra.get(key).map(|v| v == "true").unwrap_or(default)
        }
    }
    impl Default for Prefs {
        fn default() -> Self {
            Self {
                search_engine: "duckduckgo".into(),
                shield_level: "standard".into(),
                download_dir: String::new(),
                theme: "dark".into(),
                homepage: "oxide://home".into(),
                extra: std::collections::BTreeMap::new(),
            }
        }
    }
    #[derive(Default)]
    pub struct Snap {
        pub tabs: Vec<TabSnap>,
        pub active: u64,
        pub history: Vec<Entry>,
        pub bookmarks: Vec<Entry>,
        pub downloads: Vec<Download>,
        pub settings: Prefs,
        pub onboarded: bool,
        pub shield_off_sites: Vec<String>,
        pub blocked_total: u64,
        pub notice: String,
        pub next_tab: u64,
        pub workspace: Workspace, // tab groups + split (oxide-core model)
        pub shield_lists_updated_ms: i64,
        pub shield_update_status: String,
        pub containers_json: String,
        pub reader_json: String,
        pub translate_json: String,
        pub vault_json: String,
        pub extensions_json: String,
        pub spaces_json: String,
        pub active_space: u64,
        pub sync_json: String,
        // uBlock-by-default (core UblockDefault as string; "" = never).
        pub ublock_default: String,
        pub ublock_installed: bool,
        pub ublock_enabled: bool,
        pub ublock_queued: bool,
        pub shield_stand_down: bool,
        pub find_json: String,
        pub permission_prompt_json: String,
        pub shield_lists_json: String,
        pub bergamot_json: String,
        pub default_browser_json: String,
        // Task C shell surfaces (all in-memory except script_off_sites).
        pub notifications: Vec<Notif>,
        pub next_notif: u64,
        pub script_off_sites: Vec<String>, // per-site JS blocking, persisted
        pub update_json: String,
        pub task_manager_json: String,
        pub system_json: String, // startup-applied system settings
        pub last_screenshot: String,
        pub pending_ext_json: String, // Web Store install prompt (in-tab)
        /// Local favicon cache (host -> data: URI), persisted in
        /// favicons.json. Cleared with history / Burn.
        pub favicons: FaviconCache,
    }
    fn ublock_choice(snap: &Snap) -> UblockDefault {
        UblockDefault::from_str(&snap.ublock_default).unwrap_or(UblockDefault::Never)
    }

    #[derive(Clone, Debug)]
    pub struct Action {
        pub name: String,
        pub tab: u64,
        pub input: String,
        pub kind: String,
        pub key: String,
        pub value: String,
    }

    pub struct Cfg {
        pub profile: PathBuf,
        pub ui_dir: PathBuf,
        pub port: u16,
        pub test_mode: bool,
        pub shield: RwLock<Arc<Shield>>, // hot-swapped after list update
        pub shield_lists: RwLock<usize>,
        // Shield decision cache: repeated subresource checks are the hot
        // path; cap + clear keeps it bounded (early block, less CPU).
        pub shield_cache: Mutex<std::collections::HashMap<String, bool>>,
        // True while uBlock is the active engine: ShieldHandler allows
        // everything without touching the (freed) engine.
        pub shield_stand_down: std::sync::atomic::AtomicBool,
        pub permissions: Mutex<SitePermissions>,
        pub media: Mutex<MediaSniffer>,
    }
    pub struct Shared {
        pub snap: Mutex<Snap>,
        pub actions: Mutex<Vec<Action>>,
        pub cfg: Cfg,
    }
    static SHARED: OnceLock<Arc<Shared>> = OnceLock::new();
    // One-time reader tokens + per-load media tokens + Bergamot jobs.
    // Page JS receives a token only inside shell-injected script.
    static PAGE_TOKENS: OnceLock<Mutex<std::collections::HashMap<String, (u64, String, u64)>>> =
        OnceLock::new();
    static TRANSLATE_JOBS: OnceLock<Mutex<std::collections::HashMap<String, (String, String, Vec<String>, String)>>> =
        OnceLock::new();
    fn page_tokens() -> &'static Mutex<std::collections::HashMap<String, (u64, String, u64)>> {
        PAGE_TOKENS.get_or_init(|| Mutex::new(std::collections::HashMap::new()))
    }
    fn translate_jobs() -> &'static Mutex<std::collections::HashMap<String, (String, String, Vec<String>, String)>> {
        TRANSLATE_JOBS.get_or_init(|| Mutex::new(std::collections::HashMap::new()))
    }
    fn new_token() -> String {
        oxide_core::crypto::to_hex(&oxide_core::crypto::random_bytes(16))
    }
    // Chrome view height grows for find/bookmarks bars (Phase 6).
    static CHROME_H: std::sync::atomic::AtomicI32 =
        std::sync::atomic::AtomicI32::new(96);
    fn shared() -> Arc<Shared> {
        SHARED.get().expect("shared init").clone()
    }
    fn log(tag: &str, msg: String) {
        println!("OXIDE-{tag} {msg}");
        let _ = std::io::stdout().flush();
    }
    fn now() -> u64 {
        SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
    }
    fn host_of(url: &str) -> String {
        url.split("://").nth(1).unwrap_or(url)
            .split(['/', ':', '?', '#']).next().unwrap_or("").to_lowercase()
    }
    fn esc(s: &str) -> String {
        let mut o = String::with_capacity(s.len() + 8);
        for c in s.chars() {
            match c {
                '"' => o.push_str("\\\""),
                '\\' => o.push_str("\\\\"),
                '\n' => o.push_str("\\n"),
                '\r' => o.push_str("\\r"),
                '\t' => o.push_str("\\t"),
                c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
                c => o.push(c),
            }
        }
        o
    }
    fn ui_url(port: u16, mode: &str) -> String {
        format!("http://127.0.0.1:{port}/ui/index.html?mode={mode}")
    }
    /// Map internal UI urls back to oxide:// display urls.
    fn display_url(url: &str) -> String {
        if url.contains("/ui/index.html") {
            for mode in ["onboarding", "private", "history", "bookmarks", "downloads",
                         "settings", "import", "extensions", "home", "containers",
                         "spaces", "groups", "split", "reader", "translate",
                         "vault", "palette", "menu", "shield", "shortcuts", "privacy",
                         "media", "reading", "notes"] {
                if url.contains(&format!("mode={mode}")) {
                    return format!("oxide://{mode}");
                }
            }
            return "oxide://home".into();
        }
        if url.contains("/ui/bergamot.html") {
            return "oxide://bergamot-runner".into();
        }
        url.to_string()
    }
    fn search_url(engine: &str, q: &str) -> String {
        let q = q.replace(' ', "+").replace('&', "%26").replace('#', "%23");
        match engine {
            "google" => format!("https://www.google.com/search?q={q}"),
            "bing" => format!("https://www.bing.com/search?q={q}"),
            "startpage" => format!("https://www.startpage.com/sp/search?query={q}"),
            "brave" => format!("https://search.brave.com/search?q={q}"),
            "searxng" => format!("https://searx.be/search?q={q}"),
            _ => format!("https://duckduckgo.com/?q={q}"),
        }
    }

    // ---------------- persistence (local only, atomic replace) ---------
    fn state_path(profile: &Path) -> PathBuf { profile.join("oxide-desktop-state.txt") }
    fn enc(s: &str) -> String { s.replace('\\', "\\\\").replace('\t', "\\t").replace('\n', "\\n") }
    fn dec(s: &str) -> String {
        let mut o = String::new();
        let mut it = s.chars();
        while let Some(c) = it.next() {
            if c == '\\' {
                match it.next() { Some('t') => o.push('\t'), Some('n') => o.push('\n'),
                                  Some(x) => o.push(x), None => o.push('\\') }
            } else { o.push(c) }
        }
        o
    }
    pub fn persist(sh: &Shared) {
        let snap = sh.snap.lock().unwrap();
        let mut out = String::from("oxide-desktop-state v1\n");
        out += &format!("onboarded\t{}\n", snap.onboarded as u8);
        out += &format!("blocked_total\t{}\n", snap.blocked_total);
        out += &format!("setting\tsearch_engine\t{}\n", enc(&snap.settings.search_engine));
        out += &format!("setting\tshield_level\t{}\n", enc(&snap.settings.shield_level));
        out += &format!("setting\tdownload_dir\t{}\n", enc(&snap.settings.download_dir));
        out += &format!("setting\ttheme\t{}\n", enc(&snap.settings.theme));
        out += &format!("setting\thomepage\t{}\n", enc(&snap.settings.homepage));
        for (k, v) in snap.settings.extra.iter() {
            out += &format!("setting\textra:{}\t{}\n", enc(k), enc(v));
        }
        out += &format!("setting\tublock_default\t{}\n", ublock_choice(&snap).as_str());
        out += &format!("setting\tublock_queued\t{}\n", snap.ublock_queued as u8);
        for h in snap.shield_off_sites.iter() { out += &format!("shield_off\t{}\n", enc(h)); }
        for h in snap.script_off_sites.iter() { out += &format!("script_off\t{}\n", enc(h)); }
        // notifications / media state / update / task-manager are
        // deliberately NOT persisted (private never recorded).
        for e in snap.history.iter().take(500) {
            out += &format!("history\t{}\t{}\t{}\n", enc(&e.url), enc(&e.title), e.ts);
        }
        for e in snap.bookmarks.iter() {
            out += &format!("bookmark\t{}\t{}\t{}\n", enc(&e.url), enc(&e.title), e.ts);
        }
        for d in snap.downloads.iter().filter(|d| d.kind != "private").take(100) {
            out += &format!("download\t{}\t{}\t{}\t{}\t{}\t{}\n",
                enc(&d.name), enc(&d.url), enc(&d.path), enc(&d.state), d.received, d.total);
        }
        for g in snap.workspace.groups() {
            out += &format!("group\t{}\t{}\t{}\t{}\n",
                g.id, enc(&g.name), enc(&g.color), g.collapsed as u8);
        }
        // Session restore: standard tabs only, never private. Group id
        // rides along; split persists as session indices (tab ids are
        // reissued on restore).
        let session_tabs: Vec<&TabSnap> =
            snap.tabs.iter().filter(|t| t.kind == "standard" || t.kind == "container").collect();
        if let Some(i) = session_tabs.iter().position(|t| t.id == snap.active) {
            out += &format!("active\t{i}\n");
        }
        for t in &session_tabs {
            out += &format!("session\t{}\t{}\t{}\t{}\t{}\t{}\t{}\n", enc(&t.url), enc(&t.title),
                snap.workspace.group_of(t.id).unwrap_or(0), t.container_id, t.space_id, t.sleeping as u8, t.pinned as u8);
        }
        if let Some(sp) = snap.workspace.split() {
            let idx = |id: u64| session_tabs.iter().position(|t| t.id == id);
            if let (Some(l), Some(r)) = (idx(sp.left), idx(sp.right)) {
                out += &format!("split\t{l}\t{r}\t{}\n", sp.ratio);
            }
        }
        let tmp = sh.cfg.profile.join(".state.tmp");
        if std::fs::write(&tmp, out).is_ok() {
            let _ = std::fs::rename(&tmp, state_path(&sh.cfg.profile));
        }
    }
    /// A download left in-progress/paused by a previous run was
    /// interrupted (quit/crash mid-download); retry starts it again.
    fn restored_dl_state(s: &str) -> String {
        match s {
            "in-progress" | "paused" => "interrupted".into(),
            other => other.to_string(),
        }
    }
    fn load_state(profile: &Path) -> Snap {
        let mut snap = Snap::default();
        let Ok(text) = std::fs::read_to_string(state_path(profile)) else { return snap };
        for line in text.lines().skip(1) {
            let f: Vec<&str> = line.split('\t').collect();
            match f.as_slice() {
                ["onboarded", v] => snap.onboarded = *v == "1",
                ["active", v] => snap.active = v.parse().unwrap_or(0),
                ["blocked_total", v] => snap.blocked_total = v.parse().unwrap_or(0),
                ["setting", k, v] => match *k {
                    "search_engine" => snap.settings.search_engine = dec(v),
                    "shield_level" => snap.settings.shield_level = dec(v),
                    "download_dir" => snap.settings.download_dir = dec(v),
                    "theme" => snap.settings.theme = dec(v),
                    "homepage" => snap.settings.homepage = dec(v),
                    "ublock_default" => snap.ublock_default = dec(v),
                    "ublock_queued" => snap.ublock_queued = *v == "1",
                    other => {
                        if let Some(key) = other.strip_prefix("extra:") {
                            snap.settings.extra.insert(dec(key), dec(v));
                        }
                    }
                },
                ["shield_off", h] => snap.shield_off_sites.push(dec(h)),
                ["script_off", h] => snap.script_off_sites.push(dec(h)),
                ["history", u, t, ts] => snap.history.push(Entry {
                    url: dec(u), title: dec(t), ts: ts.parse().unwrap_or(0) }),
                ["bookmark", u, t, ts] => snap.bookmarks.push(Entry {
                    url: dec(u), title: dec(t), ts: ts.parse().unwrap_or(0) }),
                ["download", n, u, p, s] => snap.downloads.push(Download {
                    id: 0, name: dec(n), url: dec(u), path: dec(p),
                    percent: if *s == "complete" { 100 } else { 0 },
                    state: restored_dl_state(s), received: 0, total: 0,
                    kind: "standard".into() }),
                ["download", n, u, p, s, recv, total] => snap.downloads.push(Download {
                    id: 0, name: dec(n), url: dec(u), path: dec(p),
                    percent: if *s == "complete" { 100 } else { 0 },
                    state: restored_dl_state(s),
                    received: recv.parse().unwrap_or(0),
                    total: total.parse().unwrap_or(0), kind: "standard".into() }),
                ["group", id, name, color, collapsed] => {
                    snap.workspace.restore_group(id.parse().unwrap_or(0),
                        &dec(name), &dec(color), *collapsed == "1");
                }
                ["session", u, t] => {
                    snap.next_tab += 1;
                    snap.tabs.push(TabSnap { id: snap.next_tab, kind: "standard".into(),
                        url: dec(u), title: dec(t), ..Default::default() });
                }
                ["session", u, t, g] => {
                    snap.next_tab += 1;
                    let id = snap.next_tab;
                    snap.tabs.push(TabSnap { id, kind: "standard".into(),
                        url: dec(u), title: dec(t), ..Default::default() });
                    let gid: u64 = g.parse().unwrap_or(0);
                    if gid != 0 {
                        snap.workspace.assign(id, gid, ProfileKind::Standard);
                    }
                }
                ["session", u, t, g, c, sp, sl, pin] => {
                    snap.next_tab += 1;
                    let id = snap.next_tab;
                    snap.tabs.push(TabSnap { id, kind: if c.parse::<u64>().unwrap_or(0)>0 {"container".into()} else {"standard".into()},
                        url: dec(u), title: dec(t), container_id: c.parse().unwrap_or(0),
                        space_id: sp.parse().unwrap_or(0), sleeping: *sl=="1", pinned: *pin=="1", ..Default::default() });
                    let gid: u64 = g.parse().unwrap_or(0);
                    if gid != 0 { snap.workspace.assign(id, gid, ProfileKind::Standard); }
                }
                ["session", u, t, g, c, sp, sl] => {
                    snap.next_tab += 1;
                    let id = snap.next_tab;
                    snap.tabs.push(TabSnap { id, kind: if c.parse::<u64>().unwrap_or(0)>0 {"container".into()} else {"standard".into()},
                        url: dec(u), title: dec(t), container_id: c.parse().unwrap_or(0),
                        space_id: sp.parse().unwrap_or(0), sleeping: *sl=="1", ..Default::default() });
                    let gid: u64 = g.parse().unwrap_or(0);
                    if gid != 0 { snap.workspace.assign(id, gid, ProfileKind::Standard); }
                }
                ["split", l, r, ratio] => {
                    let ids: Vec<u64> = snap.tabs.iter().map(|t| t.id).collect();
                    if let (Some(&lid), Some(&rid)) = (
                        l.parse::<usize>().ok().and_then(|i| ids.get(i)),
                        r.parse::<usize>().ok().and_then(|i| ids.get(i)),
                    ) { snap.workspace.open_split(lid, rid);
                        snap.workspace.set_split_ratio(ratio.parse().unwrap_or(0.5)); }
                }
                ["split", l, r] => {
                    let ids: Vec<u64> = snap.tabs.iter().map(|t| t.id).collect();
                    if let (Some(&lid), Some(&rid)) = (
                        l.parse::<usize>().ok().and_then(|i| ids.get(i)),
                        r.parse::<usize>().ok().and_then(|i| ids.get(i)),
                    ) {
                        snap.workspace.open_split(lid, rid);
                    }
                }
                _ => {}
            }
        }
        // snap.active held persisted session index during load.
        snap.active = snap.tabs.get(snap.active as usize)
            .or_else(|| snap.tabs.first()).map(|t| t.id).unwrap_or(0);
        snap
    }

    fn state_json(sh: &Shared) -> String {
        let s = sh.snap.lock().unwrap();
        let tabs: Vec<String> = s.tabs.iter().map(|t| format!(
            "{{\"id\":{},\"kind\":\"{}\",\"title\":\"{}\",\"url\":\"{}\",\"blocked\":{},\"loading\":{},\"canBack\":{},\"canForward\":{},\"group\":{},\"sleeping\":{},\"containerId\":{},\"spaceId\":{},\"pinned\":{},\"muted\":{},\"audible\":{},\"playing\":{},\"mediaTitle\":\"{}\",\"mediaArtist\":\"{}\",\"favicon\":\"{}\",\"pageLang\":\"{}\",\"readerAvailable\":{},\"loginForm\":{}}}",
            t.id, t.kind, esc(&t.title), esc(&t.url), t.blocked, t.loading, t.can_back, t.can_forward,
            s.workspace.group_of(t.id).unwrap_or(0), t.sleeping, t.container_id, t.space_id, t.pinned,
            t.muted, t.audible, t.playing, esc(&t.media_title), esc(&t.media_artist),
            esc(&t.favicon), esc(&t.page_lang), t.reader_available,
            t.login_form)).collect();
        // Media session for Now Playing: any tab's video/audio.
        // Playing/audible wins (active tab first); a paused session
        // still shows so play/seek keep working from Home.
        let media_tab = s.tabs.iter().find(|t| t.id == s.active && (t.playing || t.audible))
            .or_else(|| s.tabs.iter().find(|t| t.audible || t.playing))
            .or_else(|| s.tabs.iter().find(|t| t.id == s.active && t.media_has))
            .or_else(|| s.tabs.iter().find(|t| t.media_has));
        let media_session = match media_tab {
            Some(t) => format!(
                "{{\"tabId\":{},\"playing\":{},\"audible\":{},\"muted\":{},\"title\":\"{}\",\"artist\":\"{}\",\"album\":\"{}\",\"artwork\":\"{}\",\"position\":{},\"duration\":{},\"video\":{},\"supported\":true,\"source\":\"page-probe+cef-mute\"}}",
                t.id, t.playing, t.audible, t.muted,
                esc(if t.media_title.is_empty() { &t.title } else { &t.media_title }),
                esc(&t.media_artist), esc(&t.media_album), esc(&t.media_artwork),
                t.media_pos, t.media_dur, t.media_video),
            None => "{\"tabId\":0,\"playing\":false,\"audible\":false,\"muted\":false,\"title\":\"\",\"artist\":\"\",\"album\":\"\",\"artwork\":\"\",\"supported\":true,\"source\":\"page-probe+cef-mute\"}".into(),
        };
        let notifs: Vec<String> = s.notifications.iter().map(|n| format!(
            "{{\"id\":{},\"tabId\":{},\"origin\":\"{}\",\"title\":\"{}\",\"body\":\"{}\",\"ts\":{},\"private\":{}}}",
            n.id, n.tab, esc(&n.origin), esc(&n.title), esc(&n.body), n.ts, n.private)).collect();
        let content_settings = format!(
            "{{\"scriptBlockedSites\":[{}],\"blockThirdPartyCookies\":{},\"scriptBlockingSupported\":true,\"thirdPartyCookieBlocking\":\"profile.cookie_controls_mode pref (proof owed)\",\"note\":\"Per-site JavaScript via CEF SetContentSetting; third-party cookies via Chromium profile pref, not a CEF content setting.\"}}",
            s.script_off_sites.iter().map(|h| format!("\"{}\"", esc(h))).collect::<Vec<_>>().join(","),
            s.settings.get_bool("blockThirdPartyCookies", true));
        let groups: Vec<String> = s.workspace.groups().iter().map(|g| format!(
            "{{\"id\":{},\"name\":\"{}\",\"color\":\"{}\",\"collapsed\":{}}}",
            g.id, esc(&g.name), esc(&g.color), g.collapsed)).collect();
        let split = match s.workspace.split() {
            Some(sp) => format!("{{\"left\":{},\"right\":{},\"ratio\":{}}}", sp.left, sp.right, sp.ratio),
            None => "null".into(),
        };
        // Favicons for hosts the UI can actually show (tabs, bookmarks,
        // recent history, downloads) — the full cache never rides the
        // 700ms state poll. Oversized icons stay cached but unpushed.
        let favicons_json = {
            let mut hosts: Vec<String> = Vec::new();
            let push_host = |url: &str, hosts: &mut Vec<String>| {
                let h = host_of(url);
                if !h.is_empty() && !hosts.contains(&h) { hosts.push(h); }
            };
            for t in &s.tabs { if t.kind == "standard" { push_host(&t.url, &mut hosts); } }
            for e in &s.bookmarks { push_host(&e.url, &mut hosts); }
            for e in s.history.iter().take(100) { push_host(&e.url, &mut hosts); }
            for d in &s.downloads { push_host(&d.url, &mut hosts); }
            let now_ms = now_ms();
            hosts.iter().filter_map(|h| s.favicons.get(h, now_ms)
                .filter(|uri| uri.len() <= 96 * 1024)
                .map(|uri| format!("\"{}\":\"{}\"", esc(h), esc(uri))))
                .collect::<Vec<_>>().join(",")
        };
        let entries = |v: &Vec<Entry>| -> String {
            v.iter().map(|e| format!("{{\"url\":\"{}\",\"title\":\"{}\",\"ts\":{}}}",
                esc(&e.url), esc(&e.title), e.ts)).collect::<Vec<_>>().join(",")
        };
        let dls: Vec<String> = s.downloads.iter().map(|d| format!(
            "{{\"id\":{},\"name\":\"{}\",\"url\":\"{}\",\"path\":\"{}\",\"percent\":{},\"state\":\"{}\",\"received\":{},\"total\":{}}}",
            d.id, esc(&d.name), esc(&d.url), esc(&d.path), d.percent, d.state,
            d.received, d.total)).collect();
        format!(
            "{{\"tabs\":[{}],\"activeId\":{},\"history\":[{}],\"bookmarks\":[{}],\"downloads\":[{}],\
             \"groups\":[{}],\"split\":{},\"favicons\":{{{}}},\"containers\":{},\"reader\":{},\"translate\":{},\"vault\":{},\"extensions\":{},\"spaces\":{},\"activeSpace\":{},\"sync\":{},\
             \"permissionPrompt\":{},\"pendingExtension\":{},\"mediaItems\":[{}],\"shieldLists\":{},\"bergamot\":{},\"defaultBrowser\":{},\
             \"mediaSession\":{},\"notifications\":[{}],\"update\":{},\"taskManager\":{},\"system\":{},\"contentSettings\":{},\"lastScreenshot\":\"{}\",\
             \"onboarded\":{},\"notice\":\"{}\",\"find\":{},\"shortcuts\":[{}],\"shield\":{{\"level\":\"{}\",\"blockedWeek\":{},\"blockedTotal\":{},\"lists\":{},\"listsUpdatedMs\":{},\"updateStatus\":\"{}\",\"offSites\":[{}],\"ublockDefault\":\"{}\",\"standDown\":{},\"ublockInstalled\":{},\"ublockEnabled\":{},\"ublockQueued\":{}}},\
             \"settings\":{{\"searchEngine\":\"{}\",\"shieldLevel\":\"{}\",\"downloadDir\":\"{}\",\"theme\":\"{}\",\"homepage\":\"{}\",\"ublockDefault\":\"{}\"{}}}}}",
            tabs.join(","), s.active, entries(&s.history), entries(&s.bookmarks), dls.join(","),
            groups.join(","), split, favicons_json,
            if s.containers_json.is_empty() {"[]"} else {&s.containers_json},
            if s.reader_json.is_empty() {"null"} else {&s.reader_json},
            if s.translate_json.is_empty() {"null"} else {&s.translate_json},
            if s.vault_json.is_empty() {"{\"exists\":false,\"unlocked\":false,\"items\":[]}"} else {&s.vault_json},
            if s.extensions_json.is_empty() {"[]"} else {&s.extensions_json},
            if s.spaces_json.is_empty() {"[]"} else {&s.spaces_json},
            s.active_space,
            if s.sync_json.is_empty() {"{}"} else {&s.sync_json},
            if s.permission_prompt_json.is_empty() {"null"} else {&s.permission_prompt_json},
            if s.pending_ext_json.is_empty() {"null"} else {&s.pending_ext_json},
            media_items_json(sh, s.active),
            if s.shield_lists_json.is_empty() {"[]"} else {&s.shield_lists_json},
            if s.bergamot_json.is_empty() {"{\"packs\":[]}"} else {&s.bergamot_json},
            if s.default_browser_json.is_empty() {"null"} else {&s.default_browser_json},
            media_session, notifs.join(","),
            if s.update_json.is_empty() {"{\"status\":\"idle\",\"productionReady\":false,\"detail\":\"Not checked yet. Placeholder signing key: checks fail closed.\"}"} else {&s.update_json},
            if s.task_manager_json.is_empty() {"null"} else {&s.task_manager_json},
            if s.system_json.is_empty() {"null"} else {&s.system_json},
            content_settings, esc(&s.last_screenshot),
            s.onboarded, esc(&s.notice),
            if s.find_json.is_empty() { "{}" } else { &s.find_json },
            shortcuts_json(),
            s.settings.shield_level, s.blocked_total, s.blocked_total,
            *sh.cfg.shield_lists.read().unwrap(), s.shield_lists_updated_ms,
            esc(&s.shield_update_status),
            s.shield_off_sites.iter().map(|h| format!("\"{}\"", esc(h))).collect::<Vec<_>>().join(","),
            ublock_choice(&s).as_str(), s.shield_stand_down,
            s.ublock_installed, s.ublock_enabled, s.ublock_queued,
            esc(&s.settings.search_engine), esc(&s.settings.shield_level),
            esc(&s.settings.download_dir), esc(&s.settings.theme), esc(&s.settings.homepage),
            ublock_choice(&s).as_str(),
            s.settings.extra.iter().map(|(k, v)| {
                // Booleans/numbers unquoted so the UI gets real types.
                if v == "true" || v == "false" || v.parse::<f64>().is_ok() && !v.is_empty() {
                    format!(",\"{}\":{}", esc(k), v)
                } else {
                    format!(",\"{}\":\"{}\"", esc(k), esc(v))
                }
            }).collect::<Vec<_>>().join(""))
    }

    // ---------------- loopback UI/IPC + test server --------------------
    fn json_field(body: &str, key: &str) -> String {
        // Minimal extractor for our own UI's flat JSON actions.
        let pat = format!("\"{key}\"");
        let Some(i) = body.find(&pat) else { return String::new() };
        let rest = &body[i + pat.len()..];
        let Some(c) = rest.find(':') else { return String::new() };
        let rest = rest[c + 1..].trim_start();
        if let Some(r) = rest.strip_prefix('"') {
            let mut o = String::new();
            let mut it = r.chars();
            while let Some(ch) = it.next() {
                match ch {
                    '"' => break,
                    '\\' => match it.next() {
                        Some('n') => o.push('\n'), Some('t') => o.push('\t'),
                        Some('u') => { let h: String = it.by_ref().take(4).collect();
                            if let Some(c) = u32::from_str_radix(&h, 16).ok().and_then(char::from_u32) { o.push(c) } }
                        Some(x) => o.push(x), None => {}
                    },
                    c => o.push(c),
                }
            }
            o
        } else {
            rest.chars().take_while(|c| c.is_ascii_digit() || *c == '-').collect()
        }
    }
    fn post_action(a: Action) {
        let sh = shared();
        sh.actions.lock().unwrap().push(a);
        let mut task = ActionTask::new();
        post_task(ThreadId::UI, Some(&mut task));
    }
    fn handle_http(mut stream: std::net::TcpStream, sh: Arc<Shared>) {
        let mut raw: Vec<u8> = Vec::new();
        let mut chunk = vec![0u8; 65536];
        loop {
            let n = stream.read(&mut chunk).unwrap_or(0);
            if n == 0 { break; }
            raw.extend_from_slice(&chunk[..n]);
            let text = String::from_utf8_lossy(&raw);
            if let Some(split) = text.find("\r\n\r\n") {
                let head = &text[..split];
                let len: usize = head.lines()
                    .find_map(|l| l.to_ascii_lowercase()
                        .strip_prefix("content-length:")
                        .and_then(|v| v.trim().parse().ok()))
                    .unwrap_or(0);
                if len > 4_000_000 { break; }
                if raw.len() >= split + 4 + len { break; }
            }
            if raw.len() > 4_100_000 { break; }
        }
        let req = String::from_utf8_lossy(&raw).to_string();
        let mut parts = req.split_whitespace();
        let method = parts.next().unwrap_or("GET").to_string();
        let path = parts.next().unwrap_or("/").to_string();
        // Slow drip download for pause/resume/cancel proof: 24 x 32 KiB
        // every 250 ms (~6 s). Loopback only, like the rest of /test/.
        if path.starts_with("/test/download-slow") {
            let name = path.split("name=").nth(1)
                .map(|v| v.split('&').next().unwrap_or("oxide-slow-test.bin"))
                .unwrap_or("oxide-slow-test.bin")
                .chars().filter(|c| c.is_ascii_alphanumeric() || "._-".contains(*c))
                .collect::<String>();
            let name = if name.is_empty() { "oxide-slow-test.bin".into() } else { name };
            let chunk = vec![b'x'; 32768];
            let total = chunk.len() * 24;
            let head = format!("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {total}\r\nContent-Disposition: attachment; filename=\"{name}\"\r\nConnection: close\r\n\r\n");
            if stream.write_all(head.as_bytes()).is_err() { return; }
            for _ in 0..24 {
                if stream.write_all(&chunk).is_err() { return; } // cancelled/paused peer
                let _ = stream.flush();
                std::thread::sleep(std::time::Duration::from_millis(250));
            }
            return;
        }
        let body = req.split("\r\n\r\n").nth(1).unwrap_or("").to_string();
        let (status, ctype, payload, extra): (&str, &str, Vec<u8>, String) =
        if path.starts_with("/phishing") {
            let raw_u = path.split("u=").nth(1).unwrap_or("");
            let mut url = String::new();
            let bytes = raw_u.as_bytes();
            let mut i = 0;
            while i < bytes.len() {
                if bytes[i] == b'%' && i + 2 < bytes.len() {
                    if let Ok(v) = u8::from_str_radix(
                        &raw_u[i + 1..i + 3], 16) {
                        url.push(v as char); i += 3; continue;
                    }
                }
                url.push(bytes[i] as char); i += 1;
            }
            let host = host_of(&url);
            if path.starts_with("/phishing-allow") {
                phishing_allowed().lock().unwrap().insert(host.clone());
                let html = format!("<!doctype html><meta charset=utf-8><meta http-equiv=refresh content='0;url={}'>", esc(&url));
                ("200 OK", "text/html", html.into_bytes(), String::new())
            } else {
                let html = format!("<!doctype html><meta charset=utf-8><title>Phishing warning</title><body style='font-family:system-ui;background:#121214;color:#f4f4f6;padding:48px;max-width:640px;margin:auto'><h1 style='color:#ff6b2b'>This site may be phishing</h1><p><strong>{}</strong> is on the local Phishing.Database list of known phishing sites. Checked on this device only — nothing was sent anywhere.</p><p>Phishing sites imitate real ones to steal passwords and card details. Going back is the safe choice.</p><p><a href='/phishing-allow?u={}' style='color:#f5a524'>I understand the risk, open it anyway</a></p></body>", esc(&host), esc(raw_u));
                ("200 OK", "text/html", html.into_bytes(), String::new())
            }
        } else if path.starts_with("/identity-test") {
            // Local Identity Shield self-test page. It deliberately
            // receives the identity script (renderer exception below)
            // so it shows what sites read, not the real device.
            let html = format!("<!doctype html><meta charset=utf-8><title>Identity self-test</title><body style='font-family:system-ui;background:#121214;color:#f4f4f6;padding:32px'><h1>Identity self-test</h1><p>What websites can read with your current Identity Shield settings. This page is local; nothing is sent anywhere.</p><table id=t style='border-collapse:collapse'></table><script>{} .then(function(rows){{var t=document.getElementById('t');rows.forEach(function(r){{var tr=document.createElement('tr');tr.innerHTML='<td style=\"padding:6px 18px 6px 0;color:#9e9ea8\"></td><td style=\"padding:6px 0\"></td>';tr.children[0].textContent=r[0];tr.children[1].textContent=r[1];t.appendChild(tr);}});}});</script></body>", oxide_core::identity::SELF_TEST_JS);
            ("200 OK", "text/html", html.into_bytes(), String::new())
        } else if path.starts_with("/api/state") {
            ("200 OK", "application/json", state_json(&sh).into_bytes(), String::new())
        } else if path.starts_with("/api/action") && method == "POST" {
            let a = Action {
                name: json_field(&body, "action"),
                tab: json_field(&body, "tabId").parse().unwrap_or(0),
                input: json_field(&body, "input"),
                kind: json_field(&body, "kind"),
                key: json_field(&body, "key"),
                value: json_field(&body, "value"),
            };
            log("IPC", format!("action {} tab={} input={:?} kind={} key={}", a.name, a.tab, a.input, a.kind, a.key));
            post_action(a);
            ("200 OK", "application/json", b"{\"ok\":true}".to_vec(), String::new())
        } else if path.starts_with("/api/reader-dom") && method == "POST" {
            let doc: serde_json::Value = serde_json::from_str(&body)
                .unwrap_or(serde_json::Value::Null);
            let token = doc.get("token").and_then(|v| v.as_str()).unwrap_or("");
            let pending = page_tokens().lock().unwrap().remove(token);
            match pending {
                Some((tab_id, url, _)) if doc.get("tab").and_then(|v| v.as_u64()) == Some(tab_id) => {
                    let title = doc.get("title").and_then(|v| v.as_str()).unwrap_or(&url);
                    let text = doc.get("text").and_then(|v| v.as_str()).unwrap_or("");
                    let words = text.split_whitespace().count();
                    let excerpt: String = text.chars().take(240).collect();
                    sh.snap.lock().unwrap().reader_json = format!(
                        "{{\"title\":\"{}\",\"text\":\"{}\",\"wordCount\":{},\"readingMinutes\":{},\"excerpt\":\"{}\",\"url\":\"{}\",\"source\":\"dom\"}}",
                        esc(title), esc(text), words,
                        ((words as f64 / 220.0).ceil() as u64).max(1),
                        esc(&excerpt), esc(&url));
                    log("FEATURE", format!("reader DOM tab={tab_id} words={words}"));
                            sh.snap.lock().unwrap().notice.clear();
                    ("200 OK", "application/json", b"{\"ok\":true}".to_vec(), String::new())
                }
                _ => ("403 Forbidden", "application/json", b"{\"ok\":false}".to_vec(), String::new()),
            }
        } else if path.starts_with("/api/page-signals") && method == "POST" {
            // Token-bound page probe: contextual address-bar signals
            // (page language / article-like / login form) so icons
            // only show when needed. The text sample is used for
            // language detection only, then dropped — never stored
            // or logged; private tabs send no sample at all.
            let doc: serde_json::Value = serde_json::from_str(&body)
                .unwrap_or(serde_json::Value::Null);
            let token = doc.get("token").and_then(|v| v.as_str()).unwrap_or("");
            let pending = page_tokens().lock().unwrap().get(token).cloned();
            match pending {
                Some((tab_id, _url, _))
                    if doc.get("tab").and_then(|v| v.as_u64()) == Some(tab_id) => {
                    let declared = crate::normalize_lang_tag(
                        doc.get("lang").and_then(|v| v.as_str()).unwrap_or(""));
                    let sample: String = doc.get("sample")
                        .and_then(|v| v.as_str()).unwrap_or("")
                        .chars().take(2000).collect();
                    let lang = if !declared.is_empty() {
                        declared
                    } else if !crate::dominant_script_lang(&sample).is_empty() {
                        crate::dominant_script_lang(&sample).to_string()
                    } else {
                        let det = oxide_core::translate::detect_language(&sample);
                        if det.confidence >= 0.5
                            && det.lang != oxide_core::translate::Lang::Unknown {
                            det.lang.code().to_string()
                        } else { String::new() }
                    };
                    let reader = doc.get("reader").and_then(|v| v.as_bool())
                        .unwrap_or(false);
                    let login = doc.get("login").and_then(|v| v.as_bool())
                        .unwrap_or(false);
                    if let Some(t) = sh.snap.lock().unwrap().tabs.iter_mut()
                        .find(|t| t.id == tab_id) {
                        t.page_lang = lang.clone();
                        t.reader_available = reader;
                        t.login_form = login;
                    }
                    log("PAGE", format!(
                        "signals tab={tab_id} lang={lang} reader={reader} login={login}"));
                    ("200 OK", "application/json", b"{\"ok\":true}".to_vec(), String::new())
                }
                _ => ("403 Forbidden", "application/json", b"{\"ok\":false}".to_vec(), String::new()),
            }
        } else if path.starts_with("/api/media-dom") && method == "POST" {
            let doc: serde_json::Value = serde_json::from_str(&body)
                .unwrap_or(serde_json::Value::Null);
            let token = doc.get("token").and_then(|v| v.as_str()).unwrap_or("");
            let pending = page_tokens().lock().unwrap().get(token).cloned();
            match pending {
                Some((tab_id, _url, _)) if doc.get("tab").and_then(|v| v.as_u64()) == Some(tab_id) => {
                    let mut found = 0;
                    if let Some(urls) = doc.get("urls").and_then(|v| v.as_array()) {
                        let mut media = sh.cfg.media.lock().unwrap();
                        for u in urls.iter().take(500) {
                            if let Some(u) = u.as_str() {
                                if media.observe(tab_id, u, None, now_ms()).is_some() {
                                    found += 1;
                                }
                            }
                        }
                    }
                    log("MEDIA", format!("DOM scan tab={tab_id} media={found}"));
                    ("200 OK", "application/json", b"{\"ok\":true}".to_vec(), String::new())
                }
                _ => ("403 Forbidden", "application/json", b"{\"ok\":false}".to_vec(), String::new()),
            }
        } else if path.starts_with("/api/favicon-declared") && method == "POST" {
            // Token-bound page probe reports the icon URLs the page
            // declares (<link rel=icon>). CEF's on_favicon_urlchange
            // does not fire for Alloy tabs in this build, so the probe
            // is the reliable declared-icon source; the shell still
            // does the fetching/caching (standard tabs only).
            let doc: serde_json::Value = serde_json::from_str(&body)
                .unwrap_or(serde_json::Value::Null);
            let token = doc.get("token").and_then(|v| v.as_str()).unwrap_or("");
            let pending = page_tokens().lock().unwrap().get(token).cloned();
            match pending {
                Some((tab_id, _url, _))
                    if doc.get("tab").and_then(|v| v.as_u64()) == Some(tab_id) => {
                    let urls: Vec<String> = doc.get("urls")
                        .and_then(|v| v.as_array())
                        .map(|a| a.iter().take(20)
                            .filter_map(|u| u.as_str().map(|u| u.to_string()))
                            .collect())
                        .unwrap_or_default();
                    if !urls.is_empty() {
                        maybe_fetch_favicon(tab_id, urls);
                    }
                    ("200 OK", "application/json", b"{\"ok\":true}".to_vec(), String::new())
                }
                _ => ("403 Forbidden", "application/json", b"{\"ok\":false}".to_vec(), String::new()),
            }
        } else if (path.starts_with("/api/media-state")
            || path.starts_with("/api/notification")) && method == "POST" {
            // Token-bound page probe (media session + web
            // notifications). CEF 158 has no desktop-notification
            // display handler and no audible-tab API, so the shell
            // injects a probe at load-end; service-worker / pre-load
            // notifications are not captured (honest limit).
            let doc: serde_json::Value = serde_json::from_str(&body)
                .unwrap_or(serde_json::Value::Null);
            let token = doc.get("token").and_then(|v| v.as_str()).unwrap_or("");
            let pending = page_tokens().lock().unwrap().get(token).cloned();
            match pending {
                Some((tab_id, url, _))
                    if doc.get("tab").and_then(|v| v.as_u64()) == Some(tab_id) => {
                    let mut snap = sh.snap.lock().unwrap();
                    let kind = snap.tabs.iter().find(|t| t.id == tab_id)
                        .map(|t| t.kind.clone()).unwrap_or_default();
                    if path.starts_with("/api/media-state") {
                        let playing = doc.get("playing").and_then(|v| v.as_bool()).unwrap_or(false);
                        let audible = doc.get("audible").and_then(|v| v.as_bool()).unwrap_or(false);
                        if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == tab_id) {
                            let changed = t.playing != playing || t.audible != audible;
                            t.playing = playing;
                            t.audible = audible;
                            if let Some(v) = doc.get("title").and_then(|v| v.as_str()) {
                                t.media_title = v.chars().take(200).collect();
                            }
                            if let Some(v) = doc.get("artist").and_then(|v| v.as_str()) {
                                t.media_artist = v.chars().take(200).collect();
                            }
                            t.media_pos = doc.get("pos").and_then(|v| v.as_f64()).unwrap_or(0.0);
                            t.media_dur = doc.get("dur").and_then(|v| v.as_f64()).unwrap_or(0.0);
                            t.media_video = doc.get("video").and_then(|v| v.as_bool()).unwrap_or(false);
                            t.media_has = doc.get("has").and_then(|v| v.as_bool()).unwrap_or(false);
                            if let Some(v) = doc.get("album").and_then(|v| v.as_str()) {
                                t.media_album = v.chars().take(200).collect();
                            }
                            if let Some(v) = doc.get("artwork").and_then(|v| v.as_str()) {
                                // Thumbnail only: web URL or small
                                // data: image; anything else dropped.
                                t.media_artwork = if (v.starts_with("https://")
                                    || v.starts_with("http://")
                                    || (v.starts_with("data:image/") && v.len() <= 256 * 1024))
                                    && v.len() <= 256 * 1024 {
                                    v.to_string()
                                } else { String::new() };
                            }
                            if changed {
                                log("MEDIA", format!(
                                    "session tab={tab_id} playing={playing} audible={audible} muted={}",
                                    t.muted));
                            }
                        }
                    } else {
                        snap.next_notif += 1;
                        let n = Notif {
                            id: snap.next_notif, tab: tab_id,
                            origin: host_of(&url),
                            title: doc.get("title").and_then(|v| v.as_str())
                                .unwrap_or("").chars().take(200).collect(),
                            body: doc.get("body").and_then(|v| v.as_str())
                                .unwrap_or("").chars().take(500).collect(),
                            ts: now(), private: kind == "private",
                        };
                        log("NOTIFY", format!("tab={tab_id} origin={} private={} title={:?}",
                            n.origin, n.private, n.title));
                        snap.notifications.insert(0, n);
                        snap.notifications.truncate(20); // memory only
                    }
                    ("200 OK", "application/json", b"{\"ok\":true}".to_vec(), String::new())
                }
                _ => ("403 Forbidden", "application/json",
                      b"{\"ok\":false}".to_vec(), String::new()),
            }
        } else if path.starts_with("/api/translate-job") {
            let token = path.split("token=").nth(1)
                .map(|v| v.split('&').next().unwrap_or("")).unwrap_or("");
            match translate_jobs().lock().unwrap().get(token).cloned() {
                Some((from, to, pairs, text)) => {
                    let payload = serde_json::json!({
                        "from": from, "to": to, "pairs": pairs, "text": text,
                    }).to_string();
                    ("200 OK", "application/json", payload.into_bytes(), String::new())
                }
                None => ("404 Not Found", "application/json",
                         b"{\"error\":\"translation job expired\"}".to_vec(), String::new()),
            }
        } else if path.starts_with("/api/translate-result") && method == "POST" {
            let doc: serde_json::Value = serde_json::from_str(&body)
                .unwrap_or(serde_json::Value::Null);
            let token = doc.get("token").and_then(|v| v.as_str()).unwrap_or("");
            let job = translate_jobs().lock().unwrap().remove(token);
            if job.is_some() {
                if let Some(text) = doc.get("text").and_then(|v| v.as_str()) {
                    let from = doc.get("from").and_then(|v| v.as_str()).unwrap_or("");
                    let to = doc.get("to").and_then(|v| v.as_str()).unwrap_or("en");
                    sh.snap.lock().unwrap().translate_json = format!(
                        "{{\"from\":\"{}\",\"to\":\"{}\",\"text\":\"{}\",\"coverage\":1,\"engine\":\"bergamot\",\"status\":\"done\"}}",
                        esc(from), esc(to), esc(text));
                    log("BERGAMOT", format!("translated {from}->{to} chars={}", text.len()));
                } else {
                    let err = doc.get("error").and_then(|v| v.as_str()).unwrap_or("unknown");
                    log("BERGAMOT", format!("translation failed: {err}"));
                    sh.snap.lock().unwrap().notice =
                        format!("Bergamot translation failed: {err}");
                }
            }
            ("200 OK", "application/json", b"{\"ok\":true}".to_vec(), String::new())
        } else if path.starts_with("/bergamot/") {
            // Engine/pack files from profile only; bare names, no traversal.
            let rel = path.trim_start_matches("/bergamot/")
                .split('?').next().unwrap_or("");
            let parts: Vec<&str> = rel.split('/').collect();
            let safe = parts.iter().all(|part| !part.is_empty()
                && *part != ".." && part.chars().all(|c|
                    c.is_ascii_alphanumeric() || "._-".contains(c)));
            let file = if safe && parts.len() == 2 {
                // /bergamot/engine/<file>
                Some(sh.cfg.profile.join("bergamot").join(rel))
            } else if safe && parts.len() == 3 && parts[0] == "pack" {
                // /bergamot/pack/<pair>/<file> -> bergamot/<pair>/<file>
                Some(sh.cfg.profile.join("bergamot")
                    .join(parts[1]).join(parts[2]))
            } else { None };
            match file.and_then(|f| std::fs::read(&f).ok().map(|b| (f, b))) {
                Some((f, bytes)) => ("200 OK",
                    if f.extension().map(|e| e == "wasm").unwrap_or(false) {
                        "application/wasm"
                    } else if f.extension().map(|e| e == "js").unwrap_or(false) {
                        "text/javascript"
                    } else if f.extension().map(|e| e == "json").unwrap_or(false) {
                        "application/json"
                    } else { "application/octet-stream" },
                    bytes, String::new()),
                None => ("404 Not Found", "text/plain", b"bergamot file missing".to_vec(), String::new()),
            }
        } else if path.starts_with("/ui/") {
            let file = path.trim_start_matches("/ui/").split('?').next().unwrap_or("index.html");
            let file = if file.is_empty() { "index.html" } else { file };
            // No traversal: bare filenames, plus assets/<bare>,
            // assets/shortcuts/<bare> and assets/wallpapers[/thumbs]/<bare>
            // for bundled Home artwork/logos/wallpapers.
            let bare = file.strip_prefix("assets/wallpapers/thumbs/")
                .or_else(|| file.strip_prefix("assets/wallpapers/"))
                .or_else(|| file.strip_prefix("assets/shortcuts/"))
                .or_else(|| file.strip_prefix("assets/"))
                .unwrap_or(file);
            if bare.contains('/') || file.contains("..") {
                ("403 Forbidden", "text/plain", b"no".to_vec(), String::new())
            } else {
                match std::fs::read(sh.cfg.ui_dir.join(file)) {
                    Ok(bytes) => ("200 OK",
                        if file.ends_with(".css") { "text/css" }
                        else if file.ends_with(".js") { "text/javascript" }
                        else if file.ends_with(".png") { "image/png" }
                        else if file.ends_with(".webp") { "image/webp" }
                        else if file.ends_with(".jpg") || file.ends_with(".jpeg") { "image/jpeg" }
                        else if file.ends_with(".svg") { "image/svg+xml" }
                        else { "text/html" }, bytes, String::new()),
                    Err(_) => ("404 Not Found", "text/plain", b"ui missing".to_vec(), String::new()),
                }
            }
        } else if path.starts_with("/test/page") {
            ("200 OK", "text/html", TEST_PAGE.as_bytes().to_vec(), String::new())
        } else if path.starts_with("/ad.js") {
            log("SERVER", "AD.JS HIT — SHIELD FAILED".into());
            ("200 OK", "text/javascript", b"window.__ad=1;document.getElementById('ad').textContent='AD RAN';".to_vec(), String::new())
        } else if path.starts_with("/good.js") {
            ("200 OK", "text/javascript", b"window.__good=1;document.getElementById('good').textContent='good script ran';".to_vec(), String::new())
        } else if path.starts_with("/test/download") {
            ("200 OK", "text/plain",
             b"Oxide Desktop Phase 1 download test.\nShield, tabs, history, bookmarks, downloads: local only.\n".to_vec(),
             "Content-Disposition: attachment; filename=\"oxide-download-test.txt\"\r\n".into())
        } else if path.starts_with("/test/filter-list/") {
            // Loopback stand-in for a real list host so the daily-update
            // wiring is provable without external network in the sandbox.
            let file = path.trim_start_matches("/test/filter-list/")
                .split('?').next().unwrap_or("");
            log("SERVER", format!("filter-list fetch {file}"));
            ("200 OK", "text/plain",
             format!("[Adblock Plus 2.0]\n! oxide test list {file}\n||ads.example.com^\n||tracker.example.net^$third-party\nexample.com##.ad-banner\n").into_bytes(),
             String::new())
        } else if path.starts_with("/test/phase9") {
            ("200 OK", "text/html", PHASE9_PAGE.as_bytes().to_vec(), String::new())
        } else if path.starts_with("/test/media/clip.mp4") {
            ("200 OK", "video/mp4", vec![0u8; 4096], String::new())
        } else if path.starts_with("/test/media/song.mp3") {
            ("200 OK", "audio/mpeg", vec![0u8; 2048], String::new())
        } else if path.starts_with("/test/media/stream.m3u8") {
            ("200 OK", "application/vnd.apple.mpegurl",
             b"#EXTM3U\n#EXT-X-VERSION:3\n".to_vec(), String::new())
        } else if path.starts_with("/test/shell") {
            ("200 OK", "text/html", SHELL_PAGE.as_bytes().to_vec(), String::new())
        } else if path.starts_with("/test/article") {
            ("200 OK", "text/html", ARTICLE_PAGE.as_bytes().to_vec(), String::new())
        } else if path.starts_with("/test/report") {
            log("REPORT", path.clone());
            ("204 No Content", "text/plain", Vec::new(), String::new())
        } else {
            ("404 Not Found", "text/plain", b"nope".to_vec(), String::new())
        };
        let head = format!("HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\nCache-Control: no-store\r\n{extra}Connection: close\r\n\r\n", payload.len());
        let _ = stream.write_all(head.as_bytes());
        let _ = stream.write_all(&payload);
    }
    const TEST_PAGE: &str = r#"<!doctype html><meta charset="utf-8"><title>Oxide Shield test page</title>
<body style="font-family:sans-serif;background:#171310;color:#f3e9dc;padding:40px">
<h1>Oxide Desktop — Shield test</h1>
<p id="ad">ad slot: blocked if Shield works</p><p id="good">good script: pending</p>
<p><a href="/test/download" style="color:#e8a33d">Download test file</a></p>
<script src="/ad.js"></script><script src="/good.js"></script>
<script>fetch('/test/report?good='+(window.__good?1:0)+'&ad='+(window.__ad?1:0))</script>
</body>"#;

    // Task C shell proof page: tall (full-page screenshot), playing
    // canvas-stream video + mediaSession metadata (media probe),
    // Notification attempt, script marker (script-blocking proof).
    const SHELL_PAGE: &str = r#"<!doctype html><meta charset="utf-8">
<title>Oxide Shell test</title>
<body style="font-family:sans-serif;background:#171310;color:#f3e9dc;padding:36px">
<h1>Shell: media, notifications, screenshot</h1>
<video id="v" width="320" height="180" autoplay playsinline></video>
<audio id="a" loop></audio>
<div style="height:2400px;background:linear-gradient(#171310,#5a3a14)"></div>
<p id="bottom">BOTTOM OF PAGE</p>
<script>
document.title = 'SCRIPT-RAN';
try {
  const c = document.createElement('canvas'); c.width = 320; c.height = 180;
  const g = c.getContext('2d'); g.fillStyle = '#e8a33d'; g.fillRect(0,0,320,180);
  const v = document.getElementById('v');
  v.srcObject = c.captureStream(5); v.volume = 1;
  v.play().then(() => { v.muted = false; }).catch(()=>{});
  // Generated 2s sine WAV so an audio element is genuinely playing
  // unmuted (audible-probe proof; needs mediaAutoplay allowed).
  const sr = 8000, n = sr * 2, buf = new ArrayBuffer(44 + n * 2);
  const dv = new DataView(buf);
  const wstr = (o, s) => { for (let i = 0; i < s.length; i++) dv.setUint8(o + i, s.charCodeAt(i)); };
  wstr(0, 'RIFF'); dv.setUint32(4, 36 + n * 2, true); wstr(8, 'WAVEfmt ');
  dv.setUint32(16, 16, true); dv.setUint16(20, 1, true); dv.setUint16(22, 1, true);
  dv.setUint32(24, sr, true); dv.setUint32(28, sr * 2, true);
  dv.setUint16(32, 2, true); dv.setUint16(34, 16, true); wstr(36, 'data');
  dv.setUint32(40, n * 2, true);
  for (let i = 0; i < n; i++)
    dv.setInt16(44 + i * 2, Math.sin(i / sr * 440 * 6.283) * 8000, true);
  const a = document.getElementById('a');
  a.src = URL.createObjectURL(new Blob([buf], {type: 'audio/wav'}));
  a.volume = 0.5; a.muted = false;
  a.play().then(() => fetch('/test/report?audio-playing=1'))
    .catch(e => fetch('/test/report?audio-error=' + e.name));
  if (navigator.mediaSession) {
    const ac = document.createElement('canvas'); ac.width = 96; ac.height = 96;
    const ag = ac.getContext('2d'); ag.fillStyle = '#e04f16';
    ag.fillRect(0,0,96,96); ag.fillStyle = '#fff7ef';
    ag.beginPath(); ag.arc(48,48,22,0,6.283); ag.fill();
    navigator.mediaSession.metadata = new MediaMetadata(
      {title:'Shell Test Song', artist:'Oxide Probe', album:'Shell Album',
       artwork:[{src:ac.toDataURL('image/png'), sizes:'96x96', type:'image/png'}]});
    navigator.mediaSession.playbackState = 'playing';
    navigator.mediaSession.setActionHandler('nexttrack', () => {
      navigator.mediaSession.metadata.title = 'Shell Next Song'; });
    navigator.mediaSession.setActionHandler('previoustrack', () => {
      navigator.mediaSession.metadata.title = 'Shell Test Song'; });
  }
} catch(e) {}
setTimeout(() => { try {
  fetch('/test/report?notif-perm=' + Notification.permission);
  new Notification('Shell hello', {body: 'from the test page'});
} catch(e) { fetch('/test/report?notif-error=' + e.name); } }, 2500);
</script>
</body>"#;
    const PHASE9_PAGE: &str = r#"<!doctype html><meta charset="utf-8">
<title>Oxide Phase 9 test</title>
<body style="font-family:sans-serif;background:#171310;color:#f3e9dc;padding:36px">
<h1>Phase 9: permissions, media, cosmetic, reader</h1>
<div class="ad-banner" style="background:#7a1f1f;padding:18px">AD BANNER SHOULD BE HIDDEN</div>
<div id="cookie-consent" style="background:#333;padding:14px">We value cookies
<button id="reject-all" onclick="document.getElementById('cookie-consent').textContent='CONSENT REJECTED'">Reject all</button>
<button>Accept all</button></div>
<article><h1>Ember glass, explained</h1>
<p>Oxide uses amber glass on floating chrome and solid content everywhere else, so text stays readable while the browser still feels warm and alive for every reader.</p>
<p>The shield blocks trackers before they download, which is why pages feel faster even though the rendering engine is Chromium and the shell is written in Rust.</p>
<p>Hola mundo. Gracias por usar Oxide. La privacidad es importante para todos los usuarios del navegador. Este navegador protege tus datos porque todo funciona en tu dispositivo y nada se envía a servidores de otras empresas. Las personas quieren un navegador rápido, seguro y honesto, sin publicidad y sin rastreadores que sigan cada página que visitan durante el día.</p></article>
<video controls width="480" src="/test/media/clip.mp4"></video>
<audio controls src="/test/media/song.mp3"></audio>
<p><a href="/test/media/stream.m3u8">HLS stream</a></p>
<form><input type="email" autocomplete="username" placeholder="Email">
<input type="password" autocomplete="current-password" placeholder="Password"></form>
<button id="perm" onclick="Notification.requestPermission()">Request notifications</button>
<script>
fetch('/test/media/stream.m3u8').catch(()=>{});
setTimeout(()=>document.getElementById('perm').click(),1200);
</script></body>"#;
    const ARTICLE_PAGE: &str = r#"<!doctype html><meta charset="utf-8">
<title>Ember glass, explained</title><body><nav>nav junk</nav><article>
<h1>Ember glass, explained</h1>
<p>Oxide uses amber glass on floating chrome and solid content everywhere else, so text stays readable while the browser still feels warm and alive.</p>
<p>The shield blocks trackers before they download, which is why pages feel faster even though the rendering engine is Chromium.</p>
<p>Hola mundo. Gracias por usar Oxide. La privacidad es importante para todos los usuarios del navegador.</p>
</article><footer>footer junk</footer></body>"#;
    // ---------------- UI-thread CEF state ------------------------------
    struct UiTab { id: u64, view: Option<BrowserView> }
    #[derive(Default)]
    struct Ui {
        window: Option<Window>,
        layout: Option<BoxLayout>,
        content: Option<Panel>,
        content_layout: Option<BoxLayout>,
        chrome: Option<BrowserView>,
        chrome_panel: Option<Panel>,
        tabs: Vec<UiTab>,
        chrome_ctx: Option<RequestContext>,
        chrome_host: Option<Browser>,
        priv_ctx: Option<RequestContext>,
        container_ctx: std::collections::HashMap<u64, RequestContext>,
        ctx_ready: usize,
        window_started: bool,
    }
    thread_local! { static UI: RefCell<Ui> = RefCell::new(Ui::default()); }
    thread_local! {
        static TEST_PAUSED_RECEIVED: std::cell::Cell<i64> = const { std::cell::Cell::new(-1) };
        static TEST_PAUSED_STABLE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
        static DL_CALLBACKS: RefCell<std::collections::HashMap<u32, DownloadItemCallback>> =
            RefCell::new(std::collections::HashMap::new());
        // Last find query per tab: CEF find_next=1 continues the same
        // search, a changed query restarts it.
        static LAST_FIND: RefCell<std::collections::HashMap<u64, String>> =
            RefCell::new(std::collections::HashMap::new());
    }

    fn s(u: CefStringUserfree) -> String { CefString::from(&u).to_string() }

    wrap_task! {
        struct ActionTask;
        impl Task { fn execute(&self) { drain_actions(); } }
    }
    wrap_task! {
        struct StepTask { step: i32 }
        impl Task { fn execute(&self) { test_step(self.step); } }
    }
    wrap_task! {
        struct SleepTask;
        impl Task { fn execute(&self) { auto_sleep(); } }
    }
    wrap_task! {
        struct QuitTask;
        impl Task { fn execute(&self) { log("CEF", "quit".into()); quit_message_loop(); } }
    }


    /// Injected into oxide:// UI pages only. Defines window.oxide over
    /// the loopback IPC and polls state into window.oxideOnState in the
    /// UI's documented shape. Web pages never receive this bridge.
    const BRIDGE_JS: &str = r#"
(function(){
  if (window.__oxideBridge) return; window.__oxideBridge = true;
  const post = (action, o) => fetch('/api/action', {method:'POST',
    headers:{'Content-Type':'application/json'},
    body: JSON.stringify(Object.assign({action}, o||{}))}).catch(()=>{});
  window.oxide = {
    navigate:(tabId,input)=>post('navigate',{tabId,input}),
    newTab:(kind)=>post('newTab',{kind}),
    closeTab:(id)=>post('closeTab',{tabId:id}),
    activateTab:(id)=>post('activateTab',{tabId:id}),
    back:(tabId)=>post('back',{tabId}), forward:(tabId)=>post('forward',{tabId}),
    reload:(tabId)=>post('reload',{tabId}), stop:(tabId)=>post('stop',{tabId}),
    setShieldLevel:(level)=>post('setShieldLevel',{value:level}),
    setShieldSite:(host,on)=>post('setShieldSite',{input:host,value:on?'on':'off'}),
    clearHistory:()=>post('clearHistory',{}),
    deleteHistoryItem:(id)=>post('removeHistory',{input:String(id)}),
    addBookmark:(b)=>post('bookmark',{}),
    deleteBookmark:(id)=>post('removeBookmark',{input:String(id)}),
    updateBookmark:()=>{},
    pauseDownload:(id)=>post('pauseDownload',{input:String(id)}),
    resumeDownload:(id)=>post('resumeDownload',{input:String(id)}),
    cancelDownload:(id)=>post('cancelDownload',{input:String(id)}),
    retryDownload:(id)=>post('retryDownload',{input:String(id)}),
    openDownload:()=>{}, showDownloadInFolder:()=>{},
    removeDownload:(id)=>post('removeDownload',{input:String(id)}),
    clearCompletedDownloads:()=>post('clearCompletedDownloads',{}),
    createGroup:(tabId,name,color)=>post('createGroup',{tabId,input:name||'',value:color||''}),
    assignGroup:(tabId,groupId)=>post('assignGroup',{tabId,input:String(groupId)}),
    ungroupTab:(tabId)=>post('ungroupTab',{tabId}),
    toggleGroup:(groupId)=>post('toggleGroup',{input:String(groupId)}),
    deleteGroup:(groupId)=>post('deleteGroup',{input:String(groupId)}),
    splitWith:(tabId)=>post('splitWith',{tabId}),
    unsplit:()=>post('unsplit',{}),
    swapSplit:()=>post('swapSplit',{}),
    sendDownloadToGetrix:(id)=>post('getrixHandoff',{input:String(id)}),
    updateSettings:(patch)=>{ for (const k in patch)
      post('setSetting',{key:k,value:String(patch[k])}); },
    resetSettings:()=>post('resetSettings',{}),
    completeOnboarding:()=>post('completeOnboarding',{}),
    startImport:(sourceId)=>post('import',{input:''}),
    cancelImport:()=>{},
    renameGroup:(id,name)=>post('renameGroup',{input:String(id),value:name||''}),
    recolorGroup:(id,color)=>post('recolorGroup',{input:String(id),value:color||''}),
    setSplitRatio:(r)=>post('setSplitRatio',{value:String(r)}),
    sleepTab:(id)=>post('sleepTab',{tabId:id}),
    wakeTab:(id)=>post('activateTab',{tabId:id}),
    createContainer:(name,color)=>post('createContainer',{input:name||'',value:color||''}),
    openContainerTab:(id)=>post('openContainerTab',{input:String(id)}),
    deleteContainer:(id)=>post('deleteContainer',{input:String(id)}),
    openReader:()=>post('openReader',{}),
    translatePage:(lang)=>post('translatePage',{value:lang||'en'}),
    vaultCreate:(pw)=>post('vaultCreate',{value:pw||''}),
    vaultUnlock:(pw)=>post('vaultUnlock',{value:pw||''}),
    vaultLock:()=>post('vaultLock',{}),
    vaultAddLogin:(site,user,pw)=>post('vaultAddLogin',{input:site||'',key:user||'',value:pw||''}),
    extensionInstall:(path)=>post('extensionInstall',{input:path||''}),
    extensionToggle:(id,enabled)=>post('extensionToggle',{input:String(id),value:enabled===undefined?'':(enabled?'1':'0')}),
    extensionRemove:(id)=>post('extensionRemove',{input:String(id)}),
    extensionPack:(path)=>post('extensionPack',{input:path||''}),
    extensionUpdate:()=>post('extensionUpdate',{}),
    extensionReload:(id)=>post('extensionReload',{input:String(id)}),
    extensionSiteAccess:(id,mode,patterns)=>post('extensionSiteAccess',{input:String(id),key:mode||'all',value:patterns||''}),
    webstoreConfirm:(id)=>post('webstoreConfirm',{input:String(id)}),
    webstoreCancel:(id)=>post('webstoreCancel',{input:String(id)}),
    createSpace:(name)=>post('createSpace',{input:name||''}),
    switchSpace:(id)=>post('switchSpace',{input:String(id)}),
    syncGenerate:()=>post('syncGenerate',{}),
    syncExport:(phrase)=>post('syncExport',{value:phrase||''}),
    syncImport:(phrase)=>post('syncImport',{value:phrase||''}),
    reopenTab:(url)=>post('reopenTab',{input:url||''}),
    duplicateTab:(id)=>post('duplicateTab',{tabId:id}),
    pinTab:(id,pinned)=>post('pinTab',{tabId:id,value:pinned?'1':'0'}),
    burn:(o)=>post('burn',{value:[o&&o.history?'history':'',o&&o.cookies?'cookies':'',o&&o.cache?'cache':'',o&&o.downloads?'downloads':''].filter(Boolean).join(',')}),
    setChromeHeight:(h)=>post('setChromeHeight',{value:String(h|0)}),
    findInPage:(query,forward)=>post('findInPage',{input:String(query||''),value:forward===false?'0':'1'}),
    stopFind:()=>post('stopFind',{}),
    setZoom:(id,percent)=>post('setZoom',{tabId:id,value:String(percent)}),
    printPage:(id)=>post('printPage',{tabId:id}),
    setUblockDefault:(value)=>post('setUblockDefault',{value:String(value)}),
    windowMinimize:()=>post('windowMinimize',{}),
    windowMaximizeToggle:()=>post('windowMaximizeToggle',{}),
    windowClose:()=>post('windowClose',{}),
    windowMoveBy:(dx,dy)=>post('windowMoveBy',{input:String(dx|0),value:String(dy|0)}),
    permissionDecision:(id,decision,remember)=>post('permissionDecision',{input:String(id),value:String(decision),kind:remember?'remember':''}),
    downloadMedia:(url)=>post('downloadMedia',{input:String(url||'')}),
    syncPairStart:()=>post('syncPairStart',{}),
    syncPairJoin:(code)=>post('syncPairJoin',{input:String(code||'')}),
    syncDiscover:()=>post('syncDiscover',{}),
    sendToDevice:(url,title)=>post('sendToDevice',{input:String(url||''),value:String(title||'')}),
    openSentTab:(id)=>post('openSentTab',{input:String(id||'')}),
    dismissSentTab:(id)=>post('dismissSentTab',{input:String(id||'')}),
    vaultAutofill:()=>post('vaultAutofill',{}),
    bergamotInstall:(id)=>post('bergamotInstall',{input:String(id||'')}),
    bergamotRemove:(id)=>post('bergamotRemove',{input:String(id||'')}),
    shieldListToggle:(id,enabled)=>post('shieldListToggle',{input:String(id),value:enabled?'1':'0'}),
    makeDefaultBrowser:()=>post('makeDefaultBrowser',{}),
    muteTab:(id,muted)=>post('muteTab',{tabId:id,value:muted===undefined?'toggle':(muted?'1':'0')}),
    mediaPlayPause:(id)=>post('mediaPlayPause',{tabId:id}),
    mediaControl:(id,action,value)=>post('mediaControl',{tabId:id,input:String(action||''),value:String(value==null?'':value)}),
    profileSwitch:(name)=>post('profileSwitch',{input:String(name||'')}),
    captureScreenshot:(id,fullPage)=>post('captureScreenshot',{tabId:id,value:fullPage===false?'viewport':'full'}),
    checkForUpdate:()=>post('checkForUpdate',{}),
    refreshTaskManager:()=>post('taskManager',{}),
    setScriptBlocking:(host,blocked)=>post('setScriptBlocking',{input:String(host||''),value:blocked?'1':'0'}),
    dismissNotification:(id)=>post('dismissNotification',{input:String(id)}),
    clearNotifications:()=>post('clearNotifications',{}),
  };
  const adapt = (s) => ({
    version:'phase2', tabs:s.tabs, activeId:s.activeId,
    groups:s.groups||[], split:s.split||null, favicons:s.favicons||{},
    containers:s.containers||[], reader:s.reader||null, translate:s.translate||null,
    vault:s.vault||{exists:false,unlocked:false,items:[]},
    extensions:s.extensions||[], spaces:s.spaces||[], activeSpace:s.activeSpace||0,
    webStore:{status:'in-tab',detail:'Web Store opens in an Oxide tab. Add to Oxide downloads the signed package from Google, shows its permissions, and installs it into Oxide (restart finishes).'}, pendingExtension:s.pendingExtension||null,
    sync:s.sync||{},
    find:s.find||null, shortcuts:s.shortcuts||[],
    permissionPrompt:s.permissionPrompt||null, mediaItems:s.mediaItems||[],
    mediaSession:s.mediaSession||null, notifications:s.notifications||[],
    update:s.update||null, taskManager:s.taskManager||null,
    system:s.system||null, contentSettings:s.contentSettings||null,
    lastScreenshot:s.lastScreenshot||'',
    shieldLists:s.shieldLists||[], bergamot:s.bergamot||{packs:[]},
    defaultBrowser:s.defaultBrowser??null,
    shield:{level:s.shield.level, blockedWeek:s.shield.blockedTotal,
      lists:s.shield.lists, listsUpdatedMs:s.shield.listsUpdatedMs||0,
      updateStatus:s.shield.updateStatus||'',
      ublockDefault:s.shield.ublockDefault||'never',
      standDown:!!s.shield.standDown,
      ublockInstalled:!!s.shield.ublockInstalled,
      ublockEnabled:!!s.shield.ublockEnabled,
      ublockQueued:!!s.shield.ublockQueued,
      trackersWeek:null, weekBars:[],
      siteOverrides:Object.fromEntries((s.shield.offSites||[]).map(h=>[h,false]))},
    history:(s.history||[]).map((e)=>({id:e.url,title:e.title||e.url,url:e.url,visitedAt:e.ts*1000})),
    bookmarks:(s.bookmarks||[]).map((e,i)=>({id:e.url,title:e.title||e.url,url:e.url,folder:'Bookmarks',addedAt:e.ts*1000})),
    downloads:(s.downloads||[]).map(d=>({id:d.id,filename:d.name,url:d.url,
      path:d.path,percent:d.percent,
      size:d.total>0?d.total:null,received:d.received||0,
      status:d.state==='complete'?'complete':d.state==='paused'?'paused':
        d.state==='canceled'?'cancelled':d.state==='interrupted'?'failed':'downloading',
      handoff:'oxide',startedAt:Date.now()})),
    settings:Object.assign({startup:'restore',showHomeButton:true,
      blockThirdPartyCookies:true,globalPrivacyControl:true,
      clearOnExit:false,askDownloadLocation:false,
      sendDownloadsToGetrix:false}, s.settings),
    onboarding:{completed:s.onboarded},
    notice:s.notice||'',
  });
  let lastState = '';
  const poll = () => fetch('/api/state').then(r=>r.text())
    .then(t=>{ if (t === lastState) return;
      // Do not mark delivered until UI handler exists: first poll can
      // beat app.js defining oxideOnState, and dedupe would then
      // suppress restored tabs/omnibox forever (Windows RDP bug).
      if (!window.oxideOnState) return;
      const parsed = JSON.parse(t); lastState = t;
      window.oxideOnState(adapt(parsed)); })
    .catch(()=>{});
  poll(); setInterval(poll, 1200);
})();
"#;


    fn media_items_json(sh: &Shared, tab: u64) -> String {
        sh.cfg.media.lock().unwrap().for_tab(tab).iter().map(|m| format!(
            "{{\"url\":\"{}\",\"title\":\"{}\",\"kind\":\"{}\",\"class\":\"{}\",\"format\":\"{}\",\"downloadable\":{}}}",
            esc(&m.url), esc(m.filename_hint.as_deref().unwrap_or("Media")),
            m.kind.as_str(), m.class.as_str(),
            esc(m.extension.as_deref().unwrap_or("")), m.is_downloadable()))
            .collect::<Vec<_>>().join(",")
    }
    fn profile_kind_of(sh: &Shared, tab: u64) -> ProfileKind {
        let found = sh.snap.lock().unwrap().tabs.iter().find(|t| t.id == tab)
            .map(|t| (t.kind.clone(), t.container_id));
        match found {
            Some((k, _)) if k == "private" => ProfileKind::Private,
            Some((k, cid)) if k == "container" || cid > 0 =>
                ProfileKind::Container(cid as u32),
            _ => ProfileKind::Standard,
        }
    }
    fn permission_default(sh: &Shared, kind: PermissionKind) -> PermissionDecision {
        let key = match kind {
            PermissionKind::Notifications => "siteNotifications",
            PermissionKind::Camera => "siteCamera",
            PermissionKind::Microphone => "siteMicrophone",
            PermissionKind::Location => {
                // Identity Shield mock/block location: the page script
                // answers (or denies) itself, so native geolocation is
                // denied as a second layer — real location never leaks.
                let mode = sh.snap.lock().unwrap().settings.extra
                    .get("locationMode").cloned().unwrap_or_else(|| "block".into());
                if mode != "ask" { return PermissionDecision::Block; }
                "siteLocation"
            }
            PermissionKind::Popups => "sitePopups",
            PermissionKind::Autoplay => return if sh.snap.lock().unwrap()
                .settings.get_bool("mediaAutoplay", false) {
                PermissionDecision::Allow } else { PermissionDecision::Block },
            _ => return PermissionDecision::Ask,
        };
        let v = sh.snap.lock().unwrap().settings.extra.get(key).cloned()
            .unwrap_or_else(|| if key == "sitePopups" { "block".into() } else { "ask".into() });
        PermissionDecision::from_str(&v).unwrap_or(PermissionDecision::Ask)
    }
    enum PendingPerm {
        Prompt(PermissionPromptCallback),
        Media(MediaAccessCallback, u32),
    }
    struct PendingInfo { cb: PendingPerm, origin: String, kinds: Vec<PermissionKind>, tab: u64 }
    thread_local! {
        static PENDING_PERMS: RefCell<std::collections::HashMap<u64, PendingInfo>> =
            RefCell::new(std::collections::HashMap::new());
        static NEXT_PERM: std::cell::Cell<u64> = const { std::cell::Cell::new(1) };
    }
    fn queue_permission(tab: u64, origin: &str, kinds: Vec<PermissionKind>, cb: PendingPerm) {
        let id = NEXT_PERM.with(|c| { let v = c.get(); c.set(v + 1); v });
        let label = kinds.iter().map(|k| k.as_str()).collect::<Vec<_>>().join(" + ");
        PENDING_PERMS.with(|m| m.borrow_mut().insert(id, PendingInfo {
            cb, origin: origin.to_string(), kinds, tab }));
        shared().snap.lock().unwrap().permission_prompt_json = format!(
            "{{\"id\":{},\"origin\":\"{}\",\"kind\":\"{}\",\"label\":\"{}\"}}",
            id, esc(origin), esc(&label), esc(&label));
        log("PERM", format!("prompt id={id} tab={tab} origin={origin} kind={label}"));
        std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_secs(60));
            post_action(Action { name: "permissionTimeout".into(), tab: 0,
                input: id.to_string(), kind: String::new(),
                key: String::new(), value: String::new() });
        });
    }
    fn kinds_from_cef(bits: u32) -> Vec<PermissionKind> {
        let mut v = Vec::new();
        let has = |c: PermissionRequestTypes| bits & (c.get_raw() as u32) != 0;
        if has(PermissionRequestTypes::NOTIFICATIONS) { v.push(PermissionKind::Notifications); }
        if has(PermissionRequestTypes::CAMERA_STREAM) { v.push(PermissionKind::Camera); }
        if has(PermissionRequestTypes::MIC_STREAM) { v.push(PermissionKind::Microphone); }
        if has(PermissionRequestTypes::GEOLOCATION) { v.push(PermissionKind::Location); }
        if has(PermissionRequestTypes::CLIPBOARD) { v.push(PermissionKind::Clipboard); }
        if has(PermissionRequestTypes::MIDI_SYSEX) { v.push(PermissionKind::Midi); }
        v // empty = unknown CEF permission type; caller denies
    }
    wrap_permission_handler! {
        struct PermHandler { tab: u64 }
        impl PermissionHandler {
            fn on_show_permission_prompt(&self, _b: Option<&mut Browser>,
                _prompt_id: u64, origin: Option<&CefString>,
                requested: u32, callback: Option<&mut PermissionPromptCallback>)
                -> std::os::raw::c_int {
                let origin = origin.map(|o| o.to_string()).unwrap_or_default();
                let kinds = kinds_from_cef(requested);
                if kinds.is_empty() {
                    if let Some(cb) = callback { cb.cont(PermissionRequestResult::DENY); }
                    log("PERM", format!("unknown permission bits={requested:#x} origin={origin}; denied"));
                    return 1;
                }
                let sh = shared();
                let profile = profile_kind_of(&sh, self.tab);
                let decisions: Vec<_> = kinds.iter().map(|k| sh.cfg.permissions
                    .lock().unwrap().effective(profile, &origin, *k,
                        permission_default(&sh, *k))).collect();
                if decisions.iter().all(|d| *d == PermissionDecision::Allow) {
                    if let Some(cb) = callback { cb.cont(PermissionRequestResult::ACCEPT); }
                    return 1;
                }
                if decisions.iter().any(|d| *d == PermissionDecision::Block) {
                    if let Some(cb) = callback { cb.cont(PermissionRequestResult::DENY); }
                    return 1;
                }
                if let Some(cb) = callback {
                    queue_permission(self.tab, &origin, kinds,
                        PendingPerm::Prompt(cb.clone()));
                    1
                } else { 0 }
            }
            fn on_request_media_access_permission(&self, _b: Option<&mut Browser>,
                _f: Option<&mut Frame>, origin: Option<&CefString>,
                requested: u32, callback: Option<&mut MediaAccessCallback>)
                -> std::os::raw::c_int {
                let origin = origin.map(|o| o.to_string()).unwrap_or_default();
                let mut kinds = Vec::new();
                if requested & (MediaAccessPermissionTypes::DEVICE_VIDEO_CAPTURE.get_raw() as u32) != 0
                    || requested & (MediaAccessPermissionTypes::DESKTOP_VIDEO_CAPTURE.get_raw() as u32) != 0 {
                    kinds.push(PermissionKind::Camera);
                }
                if requested & (MediaAccessPermissionTypes::DEVICE_AUDIO_CAPTURE.get_raw() as u32) != 0
                    || requested & (MediaAccessPermissionTypes::DESKTOP_AUDIO_CAPTURE.get_raw() as u32) != 0 {
                    kinds.push(PermissionKind::Microphone);
                }
                if kinds.is_empty() {
                    if let Some(cb) = callback { cb.cancel(); }
                    return 1;
                }
                let sh = shared();
                let profile = profile_kind_of(&sh, self.tab);
                let decisions: Vec<_> = kinds.iter().map(|k| sh.cfg.permissions
                    .lock().unwrap().effective(profile, &origin, *k,
                        permission_default(&sh, *k))).collect();
                if decisions.iter().all(|d| *d == PermissionDecision::Allow) {
                    if let Some(cb) = callback { cb.cont(requested); }
                    return 1;
                }
                if decisions.iter().any(|d| *d == PermissionDecision::Block) {
                    if let Some(cb) = callback { cb.cancel(); }
                    return 1;
                }
                if let Some(cb) = callback {
                    queue_permission(self.tab, &origin, kinds,
                        PendingPerm::Media(cb.clone(), requested));
                    1
                } else { 0 }
            }
            fn on_dismiss_permission_prompt(&self, _b: Option<&mut Browser>,
                prompt_id: u64, result: PermissionRequestResult) {
                log("PERM", format!("dismiss prompt={prompt_id} result={}", result.get_raw()));
            }
        }
    }
    // ---------------- handlers -----------------------------------------

    // Phishing protection (Android parity): local Phishing.Database
    // list, checked on this device only. Warns before opening a
    // known phishing site; the user can proceed anyway (session
    // allowlist, never persisted).
    fn phishing_domains() -> &'static std::collections::HashSet<String> {
        static SET: OnceLock<std::collections::HashSet<String>> = OnceLock::new();
        SET.get_or_init(|| {
            let mut dirs = Vec::new();
            if let Ok(d) = std::env::var("OXIDE_FILTER_LISTS") { dirs.push(PathBuf::from(d)); }
            if let Ok(profile) = std::env::var("OXIDE_PROFILE") {
                dirs.push(Path::new(&profile).join("filter-lists"));
            }
            dirs.push(PathBuf::from("target/filter-lists"));
            for dir in dirs {
                if let Ok(text) = std::fs::read_to_string(dir.join("phishing_domains.txt")) {
                    let set: std::collections::HashSet<String> = text.lines()
                        .map(|l| l.trim().to_ascii_lowercase())
                        .filter(|l| !l.is_empty()).collect();
                    log("PRIVACY", format!("phishing list loaded: {} domains", set.len()));
                    return set;
                }
            }
            log("PRIVACY", "phishing list not found yet; protection inactive until lists download".into());
            std::collections::HashSet::new()
        })
    }
    fn phishing_allowed() -> &'static Mutex<std::collections::HashSet<String>> {
        static ALLOWED: OnceLock<Mutex<std::collections::HashSet<String>>> = OnceLock::new();
        ALLOWED.get_or_init(|| Mutex::new(std::collections::HashSet::new()))
    }
    fn is_phishing_host(host: &str) -> bool {
        let host = host.to_ascii_lowercase();
        if phishing_allowed().lock().unwrap().contains(&host) { return false; }
        let set = phishing_domains();
        // Exact host or any parent domain on the list.
        let mut h = host.as_str();
        loop {
            if set.contains(h) { return true; }
            match h.split_once('.') {
                Some((_, rest)) if rest.contains('.') => h = rest,
                _ => return false,
            }
        }
    }
    wrap_resource_request_handler! {
        struct ShieldHandler { tab: u64 }
        impl ResourceRequestHandler {
            fn on_before_resource_load(&self, _b: Option<&mut Browser>,
                frame: Option<&mut Frame>, request: Option<&mut Request>,
                _cb: Option<&mut Callback>) -> ReturnValue {
                let Some(request) = request else { return ReturnValue::CONTINUE };
                let sh = shared();
                let url = s(request.url());
                // Phase 8 privacy headers (enforced even when uBlock is
                // the blocking engine): GPC / DNT per settings.
                {
                    let snap = sh.snap.lock().unwrap();
                    if snap.settings.get_bool("globalPrivacyControl", true) {
                        request.set_header_by_name(Some(&CefString::from("Sec-GPC")),
                            Some(&CefString::from("1")), 1);
                    }
                    if snap.settings.get_bool("doNotTrack", false) {
                        request.set_header_by_name(Some(&CefString::from("DNT")),
                            Some(&CefString::from("1")), 1);
                    }
                }
                // Identity Shield headers: UA / client hints /
                // Accept-Language agree with the mocked identity the
                // page script reports. Cookies/IP/network/mouse are
                // never mocked (Android rule).
                if (url.starts_with("http://") || url.starts_with("https://"))
                    && !url.contains("/ui/") && !url.contains("/api/") {
                    let cfg = IdentityConfig::from_extra(
                        &sh.snap.lock().unwrap().settings.extra);
                    if let Some(ua) = cfg.user_agent_override() {
                        request.set_header_by_name(Some(&CefString::from("User-Agent")),
                            Some(&CefString::from(ua.as_str())), 1);
                        request.set_header_by_name(Some(&CefString::from("Sec-CH-UA")),
                            Some(&CefString::from(cfg.device.sec_ch_ua().as_str())), 1);
                        request.set_header_by_name(Some(&CefString::from("Sec-CH-UA-Mobile")),
                            Some(&CefString::from(if cfg.device.mobile { "?1" } else { "?0" })), 1);
                        request.set_header_by_name(Some(&CefString::from("Sec-CH-UA-Platform")),
                            Some(&CefString::from(format!("\"{}\"", cfg.device.platform_name).as_str())), 1);
                    }
                    if let Some(lang) = cfg.accept_language_override() {
                        request.set_header_by_name(Some(&CefString::from("Accept-Language")),
                            Some(&CefString::from(lang.as_str())), 1);
                    }
                }
                // Media sniffing (direct files + HLS/DASH manifests;
                // classifier excludes YouTube/DRM segments/blob DL).
                if self.tab != 0 && !url.contains("/ui/") && !url.contains("/api/") {
                    let private = sh.snap.lock().unwrap().tabs.iter()
                        .any(|t| t.id == self.tab && t.kind == "private");
                    if !private {
                        let _ = sh.cfg.media.lock().unwrap()
                            .observe(self.tab, &url, None, now_ms());
                    }
                }
                if sh.cfg.shield_stand_down.load(std::sync::atomic::Ordering::Relaxed) {
                    return ReturnValue::CONTINUE; // uBlock is the engine
                }
                if url.contains("/ui/") || url.contains("/api/") { return ReturnValue::CONTINUE; }
                // Local/LAN destinations are never Shield-blocked:
                // filter lists must not break localhost dev sites or
                // router/NAS pages the user deliberately opened.
                if is_private_ip_host(&host_of(&url)) {
                    return ReturnValue::CONTINUE;
                }
                let source = frame.map(|f| s(f.url())).unwrap_or_default();
                let site = host_of(&display_url(&source));
                {
                    let snap = sh.snap.lock().unwrap();
                    if snap.shield_off_sites.iter().any(|h| h == &site) {
                        return ReturnValue::CONTINUE;
                    }
                }
                let rtype = match request.resource_type() {
                    ResourceType::MAIN_FRAME => "document",
                    ResourceType::SUB_FRAME => "sub_frame",
                    ResourceType::SCRIPT => "script",
                    ResourceType::IMAGE => "image",
                    ResourceType::STYLESHEET => "stylesheet",
                    ResourceType::MEDIA => "media",
                    ResourceType::XHR => "xmlhttprequest",
                    _ => "other",
                };
                let cache_key = format!("{rtype}|{site}|{url}");
                let cached = sh.cfg.shield_cache.lock().unwrap().get(&cache_key).copied();
                let decision = match cached {
                    Some(true) => Decision::Block,
                    Some(false) => Decision::Allow,
                    None => {
                        let engine = sh.cfg.shield.read().unwrap().clone();
                        let d = engine.check(&url, &source, rtype);
                        let mut cache = sh.cfg.shield_cache.lock().unwrap();
                        if cache.len() > 4096 { cache.clear(); }
                        cache.insert(cache_key, d == Decision::Block);
                        d
                    }
                };
                if rtype == "script" {
                    log("RES", format!("tab={} {decision:?} {} src={}", self.tab, display_url(&url), display_url(&source)));
                }
                match decision {
                    Decision::Block => {
                        log("SHIELD", format!("BLOCK tab={} {rtype} {url}", self.tab));
                        let mut snap = sh.snap.lock().unwrap();
                        snap.blocked_total += 1;
                        if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == self.tab) {
                            t.blocked += 1;
                        }
                        ReturnValue::CANCEL
                    }
                    Decision::Allow => ReturnValue::CONTINUE,
                }
            }
        }
    }
    wrap_request_handler! {
        struct ReqHandler { tab: u64 }
        impl RequestHandler {
            fn on_before_browse(&self, b: Option<&mut Browser>, frame: Option<&mut Frame>,
                request: Option<&mut Request>, _g: std::os::raw::c_int,
                _r: std::os::raw::c_int) -> std::os::raw::c_int {
                let Some(request) = request else { return 0 };
                let url = s(request.url());
                let main = frame.map(|f| f.is_main() != 0).unwrap_or(false);
                if !main { return 0; }
                // Per-site script blocking (Task C): disable script
                // execution before this navigation commits.
                if self.tab != 0 && (url.starts_with("http://")
                    || url.starts_with("https://")) {
                    if let Some(browser) = b {
                        let blocked = shared().snap.lock().unwrap()
                            .script_off_sites.iter()
                            .any(|h| h == &host_of(&url));
                        set_script_execution(browser, self.tab, blocked);
                    }
                }
                // Chrome view must never navigate away from the UI.
                if self.tab == 0 && !url.contains("/ui/") {
                    post_action(Action { name: "navigate".into(), tab: 0,
                        input: url, kind: String::new(), key: String::new(), value: String::new() });
                    return 1;
                }
                // Phishing warning (main frame, http/https only).
                if self.tab != 0 && (url.starts_with("http://")
                    || url.starts_with("https://"))
                    && shared().snap.lock().unwrap()
                        .settings.get_bool("phishingProtection", true)
                    && is_phishing_host(&host_of(&url)) {
                    let port = shared().cfg.port;
                    let enc_url: String = url.bytes().map(|b| match b {
                        b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9'
                        | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
                        _ => format!("%{b:02X}"),
                    }).collect();
                    log("PRIVACY", format!("phishing warning tab={} host={}",
                        self.tab, host_of(&url)));
                    post_action(Action { name: "navigate".into(), tab: self.tab,
                        input: format!("http://127.0.0.1:{port}/phishing?u={enc_url}"),
                        kind: String::new(), key: String::new(), value: String::new() });
                    return 1;
                }
                // HTTPS-only (default on): upgrade main-frame http to
                // https, except loopback/.local/.onion/intranet hosts.
                if url.starts_with("http://") && self.tab != 0 {
                    let host = host_of(&url);
                    let local = host == "localhost" || host.starts_with("127.")
                        || host.ends_with(".local") || host.ends_with(".onion")
                        || !host.contains('.');
                    let https_only = shared().snap.lock().unwrap()
                        .settings.get_bool("httpsOnly", true);
                    if https_only && !local {
                        let upgraded = format!("https://{}", &url["http://".len()..]);
                        log("NAV", format!("https-only upgrade {url} -> {upgraded}"));
                        post_action(Action { name: "navigate".into(), tab: self.tab,
                            input: upgraded, kind: String::new(), key: String::new(), value: String::new() });
                        return 1;
                    }
                }
                // Clear sniffed media on real page navigation only;
                // internal oxide:// panels (media/reader/settings)
                // must keep the page's items visible.
                if self.tab != 0 && !url.contains("/ui/index.html")
                    && (url.starts_with("http://")
                    || url.starts_with("https://") || url.starts_with("file://")) {
                    shared().cfg.media.lock().unwrap().clear_tab(self.tab);
                }
                // In-tab Web Store install: the injected "Add to Oxide"
                // button navigates here; cancel and run Oxide's own
                // permission-prompt pipeline instead.
                if self.tab != 0 {
                    if let Some(id) = url.strip_prefix("oxide://install-extension/") {
                        post_action(Action { name: "webstoreInstall".into(),
                            tab: self.tab, input: id.trim_end_matches('/').into(),
                            kind: String::new(), key: String::new(), value: String::new() });
                        return 1;
                    }
                    if let Some(id) = url.strip_prefix("oxide://remove-extension/") {
                        post_action(Action { name: "webstoreRemove".into(),
                            tab: self.tab, input: id.trim_end_matches('/').into(),
                            kind: String::new(), key: String::new(), value: String::new() });
                        return 1;
                    }
                }
                let ok = ["http://", "https://", "about:", "data:", "blob:", "file://", "view-source:"]
                    .iter().any(|p| url.starts_with(p));
                if !ok {
                    log("NAV", format!("blocked scheme {url}"));
                    return 1;
                }
                0
            }
            fn resource_request_handler(&self, _b: Option<&mut Browser>,
                _f: Option<&mut Frame>, _r: Option<&mut Request>,
                _n: std::os::raw::c_int, _d: std::os::raw::c_int,
                _i: Option<&CefString>, _x: Option<&mut std::os::raw::c_int>)
                -> Option<ResourceRequestHandler> {
                log("RES", format!("handler requested tab={}", self.tab));
                Some(ShieldHandler::new(self.tab))
            }
            fn on_render_process_terminated(&self, _b: Option<&mut Browser>,
                status: TerminationStatus, code: std::os::raw::c_int,
                err: Option<&CefString>) {
                log("CEF", format!("render terminated tab={} {status:?} {code} {}",
                    self.tab, err.map(|e| e.to_string()).unwrap_or_default()));
            }
        }
    }
    // ---------------- favicons (local cache, no third party) --------
    // CEF reports the icon URLs each page declares
    // (on_favicon_urlchange). The shell fetches that icon once —
    // directly from the site/CDN the page named, no cookies, no
    // referrer, size-capped — and caches it as a data: URI in
    // <profile>/favicons.json. Tabs/bookmarks/history/omnibox/top
    // sites render from that cache; the UI never fetches icons and
    // no Google/DuckDuckGo favicon service is ever queried.
    // Standard tabs only: private/container/Tor visits leave no
    // icon trace and trigger no extra request.
    static FAVICON_INFLIGHT: OnceLock<Mutex<std::collections::HashSet<String>>> =
        OnceLock::new();
    static FAVICON_FAILED: OnceLock<Mutex<std::collections::HashMap<String, u64>>> =
        OnceLock::new();
    fn favicon_cache_path(profile: &Path) -> PathBuf {
        profile.join("favicons.json")
    }
    fn is_private_ip_host(host: &str) -> bool {
        if host == "localhost" || host.ends_with(".local") { return true; }
        let parts: Vec<u8> = host.split('.')
            .filter_map(|p| p.parse().ok()).collect();
        if parts.len() != 4 { return false; }
        parts[0] == 10 || parts[0] == 127 || parts[0] == 0
            || (parts[0] == 172 && (16..=31).contains(&parts[1]))
            || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 169 && parts[1] == 254)
    }
    fn apply_favicon_to_tabs(snap: &mut Snap, host: &str, uri: &str) {
        for t in snap.tabs.iter_mut() {
            if t.kind == "standard" && host_of(&t.url) == host {
                t.favicon = uri.to_string();
            }
        }
    }
    /// Fetch/cache the favicon for a standard tab. `declared` is the
    /// CEF-reported list (empty = try the conventional /favicon.ico).
    fn maybe_fetch_favicon(tab: u64, declared: Vec<String>) {
        if tab == 0 { return; }
        let sh = shared();
        let (kind, url) = {
            let snap = sh.snap.lock().unwrap();
            match snap.tabs.iter().find(|t| t.id == tab) {
                Some(t) => (t.kind.clone(), t.url.clone()),
                None => return,
            }
        };
        if kind != "standard" || !url.starts_with("http") { return; }
        let host = host_of(&url);
        if host.is_empty() || host.ends_with(".onion") { return; }
        {
            let mut snap = sh.snap.lock().unwrap();
            if let Some(uri) = snap.favicons.get(&host, now_ms()).map(|u| u.to_string()) {
                apply_favicon_to_tabs(&mut snap, &host, &uri);
                return;
            }
        }
        let Some(icon_url) = pick_favicon_url(&declared, &url)
            .or_else(|| fallback_favicon_url(&url)) else { return };
        // Page-declared data: icon — cache directly, no request.
        if icon_url.starts_with("data:image/") {
            if is_valid_icon_data_uri(&icon_url) {
                let mut snap = sh.snap.lock().unwrap();
                if snap.favicons.insert(&host, &icon_url, now_ms()) {
                    apply_favicon_to_tabs(&mut snap, &host, &icon_url);
                    let _ = snap.favicons.save(&favicon_cache_path(&sh.cfg.profile));
                }
            }
            return;
        }
        let icon_host = host_of(&icon_url);
        // A page must not make the shell probe the LAN: private-IP
        // icon hosts only when the page itself is on that host.
        if is_private_ip_host(&icon_host) && icon_host != host { return; }
        let inflight_key = format!("{host}|{icon_url}");
        {
            // A page-declared icon bypasses the negative cache: the
            // conventional /favicon.ico may 404 while the declared
            // icon exists (and vice versa).
            if declared.is_empty() {
                let failed = FAVICON_FAILED.get_or_init(Default::default);
                if let Some(ts) = failed.lock().unwrap().get(&host) {
                    if now().saturating_sub(*ts) < 3600 { return; }
                }
            }
            let inflight = FAVICON_INFLIGHT.get_or_init(Default::default);
            if !inflight.lock().unwrap().insert(inflight_key.clone()) { return; }
        }
        std::thread::spawn(move || {
            let out = std::process::Command::new("curl")
                .args(["-fsSL", "--max-time", "10",
                       "--max-filesize", "262144",
                       "--proto", "=http,https",
                       "--proto-redir", "=http,https",
                       "-H", "Referer:", &icon_url])
                .output();
            let uri = out.ok().filter(|o| o.status.success())
                .and_then(|o| data_uri_from_bytes(&o.stdout));
            match uri {
                Some(uri) => {
                    let mut snap = sh.snap.lock().unwrap();
                    if snap.favicons.insert(&host, &uri, now_ms()) {
                        apply_favicon_to_tabs(&mut snap, &host, &uri);
                        let _ = snap.favicons
                            .save(&favicon_cache_path(&sh.cfg.profile));
                        FAVICON_FAILED.get_or_init(Default::default)
                            .lock().unwrap().remove(&host);
                        log("FAVICON", format!("cached {host} ({} bytes)",
                            uri.len()));
                    }
                }
                None => {
                    FAVICON_FAILED.get_or_init(Default::default)
                        .lock().unwrap().insert(host.clone(), now());
                }
            }
            FAVICON_INFLIGHT.get_or_init(Default::default)
                .lock().unwrap().remove(&inflight_key);
        });
    }
    fn clear_favicon_cache(sh: &Shared) {
        let mut snap = sh.snap.lock().unwrap();
        snap.favicons = FaviconCache::new();
        for t in snap.tabs.iter_mut() { t.favicon.clear(); }
        drop(snap);
        let _ = std::fs::remove_file(favicon_cache_path(&sh.cfg.profile));
    }
    wrap_display_handler! {
        struct DispHandler { tab: u64 }
        impl DisplayHandler {
            fn on_address_change(&self, _b: Option<&mut Browser>,
                frame: Option<&mut Frame>, url: Option<&CefString>) {
                if self.tab == 0 { return; }
                if frame.map(|f| f.is_main() == 0).unwrap_or(true) { return; }
                let url = display_url(&url.map(|u| u.to_string()).unwrap_or_default());
                let sh = shared();
                let mut snap = sh.snap.lock().unwrap();
                let cached = snap.favicons.get(&host_of(&url), now_ms())
                    .map(|u| u.to_string()).unwrap_or_default();
                if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == self.tab) {
                    if t.url != url {
                        t.blocked = 0;
                        t.playing = false; t.audible = false;
                        t.media_title.clear(); t.media_artist.clear();
                        t.media_album.clear(); t.media_artwork.clear();
                        t.media_has = false; t.media_pos = 0.0; t.media_dur = 0.0;
                        t.page_lang.clear();
                        t.reader_available = false; t.login_form = false;
                    }
                    t.favicon = if t.kind == "standard" { cached }
                        else { String::new() };
                    t.url = url;
                }
            }
            fn on_favicon_urlchange(&self, _b: Option<&mut Browser>,
                icon_urls: Option<&mut CefStringList>) {
                if self.tab == 0 { return; }
                let urls: Vec<String> = icon_urls
                    .map(|l| l.clone().into_iter().collect())
                    .unwrap_or_default();
                if !urls.is_empty() {
                    maybe_fetch_favicon(self.tab, urls);
                }
            }
            fn on_title_change(&self, _b: Option<&mut Browser>, title: Option<&CefString>) {
                if self.tab == 0 { return; }
                let title = title.map(|t| t.to_string()).unwrap_or_default();
                if title.is_empty() { return; }
                let sh = shared();
                let mut snap = sh.snap.lock().unwrap();
                if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == self.tab) {
                    t.title = title;
                }
            }
        }
    }
    wrap_load_handler! {
        struct LoadHandlerImpl { tab: u64 }
        impl LoadHandler {
            fn on_loading_state_change(&self, browser: Option<&mut Browser>,
                loading: std::os::raw::c_int, back: std::os::raw::c_int,
                fwd: std::os::raw::c_int) {
                if self.tab == 0 { return; }
                let sh = shared();
                let mut snap = sh.snap.lock().unwrap();
                if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == self.tab) {
                    t.loading = loading != 0;
                    t.can_back = back != 0;
                    t.can_forward = fwd != 0;
                }
                let _ = browser;
            }
            fn on_load_start(&self, _b: Option<&mut Browser>,
                frame: Option<&mut Frame>,
                _transition: TransitionType) {
                // Store pages reached in a normal tab get the same
                // "Add to Oxide" branding + install button (in-tab store).
                if let Some(frame) = frame { inject_webstore_brand(frame); }
            }
            fn on_load_end(&self, _b: Option<&mut Browser>, frame: Option<&mut Frame>,
                status: std::os::raw::c_int) {
                let Some(frame) = frame else { return };
                if frame.is_main() == 0 { return; }
                inject_webstore_brand(frame);
                if s(frame.url()).contains("/ui/index.html") {
                    frame.execute_java_script(
                        Some(&CefString::from(BRIDGE_JS)),
                        Some(&CefString::from("oxide://bridge")), 0);
                }
                if self.tab == 0 { return; }
                let url = display_url(&s(frame.url()));
                log("CEF", format!("load_end tab={} status={status} {url}", self.tab));
                if !url.starts_with("http") { return; }
                let sh = shared();
                // Cosmetic/scriptlet + cookie-consent injection.
                if !sh.cfg.shield_stand_down.load(std::sync::atomic::Ordering::Relaxed) {
                    let (cosmetic, consent, off) = {
                        let snap = sh.snap.lock().unwrap();
                        (snap.settings.get_bool("cosmeticFiltering", true),
                         snap.settings.get_bool("cookieConsentAutoReject", true),
                         snap.shield_off_sites.iter().any(|h| h == &host_of(&url)))
                    };
                    if !off && (cosmetic || consent) {
                        let engine = sh.cfg.shield.read().unwrap().clone();
                        let inj = engine.injection_for_url(&url, &InjectionOptions {
                            cosmetic, cookie_consent_auto_reject: consent,
                            include_generic: true, max_selectors: 4000 });
                        if !inj.js.is_empty() {
                            log("SHIELD", format!("cosmetic tab={} selectors={} scriptlets={} consent={}",
                                self.tab, inj.selectors.len(), inj.scriptlets.len(),
                                inj.cookie_consent_reject));
                            frame.execute_java_script(
                                Some(&CefString::from(inj.js.as_str())),
                                Some(&CefString::from("oxide://cosmetic")), 0);
                        }
                    }
                }
                // Page probe, token-bound to this tab/load:
                // (a) media DOM scan for download sniffing (private
                // tabs are not scanned or retained);
                // (b) media-session state (playing/audible/metadata)
                // — CEF has no audible-tab API;
                // (c) Notification constructor wrap — CEF 158 has no
                // on_desktop_notification display handler. Only
                // posts when permission is already granted; the
                // native constructor still runs. (b)/(c) are
                // in-memory only, so private tabs are included but
                // never persisted.
                {
                    let private = sh.snap.lock().unwrap().tabs.iter()
                        .any(|t| t.id == self.tab && t.kind == "private");
                    let token = new_token();
                    page_tokens().lock().unwrap().insert(
                        token.clone(), (self.tab, url.clone(), now()));
                    // Bound token growth: drop entries older than 1h.
                    page_tokens().lock().unwrap()
                        .retain(|_, (_, _, ts)| now().saturating_sub(*ts) < 3600);
                    let js = format!(r#"(function(){{
                      if (window.__oxideProbe) return; window.__oxideProbe = true;
                      // text/plain + no-cors: a JSON content type would
                      // trigger a CORS preflight the loopback server
                      // does not answer, silently dropping every probe
                      // post. The unguessable per-load token is the
                      // auth; the server parses the body as JSON.
                      const post=(p,o)=>fetch('http://127.0.0.1:{port}'+p,{{method:'POST',
                        mode:'no-cors',
                        headers:{{'Content-Type':'text/plain'}},
                        body:JSON.stringify(Object.assign({{token:'{token}',tab:{tab}}},o))}}).catch(()=>{{}});
                      if (!{private}) {{
                        const scan=()=>{{try{{
                          const urls=new Set();
                          document.querySelectorAll('video,audio,source').forEach(e=>{{
                            [e.currentSrc,e.src].forEach(u=>{{if(u)urls.add(u)}});
                          }});
                          performance.getEntriesByType('resource').forEach(e=>urls.add(e.name));
                          post('/api/media-dom',{{urls:[...urls].slice(0,500)}});
                        }}catch(e){{}}}};
                        scan(); setTimeout(scan,3000);
                        try{{
                          const icons=[...document.querySelectorAll(
                            'link[rel~="icon"],link[rel="apple-touch-icon"],link[rel="mask-icon"]')]
                            .map(e=>e.href).filter(Boolean).slice(0,20);
                          if(icons.length) post('/api/favicon-declared',{{urls:icons}});
                        }}catch(e){{}}
                      }}
                      // Contextual address-bar signals: page language,
                      // article-like (Reader), login form (Vault), so
                      // those icons only appear when needed. Private
                      // tabs send declared lang + booleans only, no
                      // text sample. Re-run once for late/SPA content.
                      const signals=()=>{{try{{
                        const meta=document.querySelector(
                          'meta[http-equiv="content-language" i],meta[property="og:locale"]');
                        const lang=document.documentElement.lang
                          ||(meta&&meta.content)||'';
                        const root=document.querySelector('article,main,[role=main]');
                        const paras=root?[...root.querySelectorAll('p')]
                          .map(e=>(e.innerText||'').trim()).filter(x=>x.length>=80):[];
                        const chars=paras.reduce((n,x)=>n+x.length,0);
                        const reader=!!root&&paras.length>=3&&chars>=800;
                        const login=[...document.querySelectorAll(
                          'input[type="password"]')].some(e=>{{
                            const r=e.getBoundingClientRect();
                            return r.width>0&&r.height>0;}});
                        const sample={private}?'':((document.body
                          &&document.body.innerText)||'').slice(0,1500);
                        post('/api/page-signals',{{lang,reader,login,sample}});
                      }}catch(e){{}}}};
                      signals(); setTimeout(signals,2500);
                      // Capture MediaSession action handlers so the
                      // Now Playing next/prev buttons can invoke the
                      // site's own handlers (they are write-only via
                      // the standard API). Original behaviour kept.
                      try{{
                        const ms0=navigator.mediaSession;
                        if(ms0&&!ms0._oxideWrapped){{
                          ms0._oxideWrapped=true; ms0._oxideHandlers={{}};
                          const orig=ms0.setActionHandler.bind(ms0);
                          ms0.setActionHandler=(action,handler)=>{{
                            if(handler) ms0._oxideHandlers[action]=handler;
                            else delete ms0._oxideHandlers[action];
                            return orig(action,handler);
                          }};
                        }}
                      }}catch(e){{}}
                      let last='',lastArt=null;
                      const media=()=>{{try{{
                        const els=[...document.querySelectorAll('video,audio')];
                        let playing=false,audible=false;
                        els.forEach(e=>{{
                          if(!e.paused&&!e.ended&&e.readyState>2){{
                            playing=true;
                            if(!e.muted&&e.volume>0) audible=true;
                          }}
                        }});
                        const ms=navigator.mediaSession;
                        if(ms&&ms.playbackState==='playing') playing=true;
                        const md=(ms&&ms.metadata)||{{}};
                        // Main element: the playing one, else the
                        // longest real media (paused YouTube etc.).
                        const usable=els.filter(e=>e.currentSrc||e.srcObject);
                        const main=usable.slice().sort((a,b)=>
                            ((b.paused?0:1)-(a.paused?0:1))
                            ||((isFinite(b.duration)?b.duration:0)
                            -(isFinite(a.duration)?a.duration:0)))[0]
                          ||null;
                        const dur=main&&isFinite(main.duration)?main.duration:0;
                        const pos=main?main.currentTime||0:0;
                        const vid=!!(main&&main.tagName==='VIDEO');
                        let artwork='';
                        try{{
                          const arts=(md.artwork||[]).filter(a=>a&&a.src);
                          if(arts.length) artwork=arts.slice().sort((a,b)=>
                            parseInt((b.sizes||'0').split('x')[0])||0
                            -(parseInt((a.sizes||'0').split('x')[0])||0))[0].src;
                        }}catch(e){{}}
                        if(!artwork&&main&&main.poster) artwork=main.poster;
                        if(!artwork){{
                          const og=document.querySelector(
                            'meta[property="og:image"],meta[name="twitter:image"]');
                          if(og&&og.content) artwork=og.content;
                        }}
                        const has=!!(md.title||(main&&(dur>3||playing)));
                        const o={{playing,audible,has,
                          title:md.title||'',artist:md.artist||'',
                          album:md.album||'',
                          artwork:String(artwork||'').slice(0,262144)===lastArt
                            ?undefined:String(artwork||'').slice(0,262144),
                          pos:Math.round(pos),dur:Math.round(dur),video:vid}};
                        const k=JSON.stringify(o);
                        if(k!==last){{last=k;lastArt=String(artwork||'').slice(0,262144);post('/api/media-state',o);}}
                      }}catch(e){{}}}};
                      media(); setInterval(media,1000);
                      document.addEventListener('play',media,true);
                      document.addEventListener('pause',media,true);
                      document.addEventListener('loadedmetadata',media,true);
                      try{{
                        const Orig=window.Notification;
                        if(Orig&&!Orig.__oxideWrapped){{
                          const Wrapped=function(title,opts){{
                            try{{
                              if(Orig.permission==='granted')
                                post('/api/notification',{{title:String(title||''),
                                  body:String((opts&&opts.body)||'')}});
                            }}catch(e){{}}
                            return new Orig(title,opts);
                          }};
                          Wrapped.__oxideWrapped=true;
                          Wrapped.permission=Orig.permission;
                          Wrapped.requestPermission=Orig.requestPermission.bind(Orig);
                          Wrapped.prototype=Orig.prototype;
                          window.Notification=Wrapped;
                        }}
                      }}catch(e){{}}
                    }})()"#, port = sh.cfg.port, token = token, tab = self.tab,
                        private = private);
                    frame.execute_java_script(
                        Some(&CefString::from(js.as_str())),
                        Some(&CefString::from("oxide://page-probe")), 0);
                }
                {
                    let mut snap = sh.snap.lock().unwrap();
                    let (kind, title) = snap.tabs.iter().find(|t| t.id == self.tab)
                        .map(|t| (t.kind.clone(), t.title.clone())).unwrap_or_default();
                    if kind == "private" { return; } // never persist private
                    snap.history.retain(|e| e.url != url);
                    snap.history.insert(0, Entry { url, title, ts: now() });
                    snap.history.truncate(500);
                }
                persist(&sh);
                // No declared icon seen yet: conventional /favicon.ico
                // (standard tabs only; cache/negative-cache gated).
                maybe_fetch_favicon(self.tab, Vec::new());
            }
            fn on_load_error(&self, _b: Option<&mut Browser>, frame: Option<&mut Frame>,
                code: Errorcode, text: Option<&CefString>, url: Option<&CefString>) {
                if frame.map(|f| f.is_main() != 0).unwrap_or(false) {
                    log("CEF", format!("load_error tab={} {code:?} {} {}",
                        self.tab, text.map(|t| t.to_string()).unwrap_or_default(),
                        display_url(&url.map(|u| u.to_string()).unwrap_or_default())));
                }
            }
        }
    }
    wrap_download_handler! {
        struct DlHandler { tab: u64 }
        impl DownloadHandler {
            fn on_before_download(&self, _b: Option<&mut Browser>,
                item: Option<&mut DownloadItem>, suggested: Option<&CefString>,
                callback: Option<&mut BeforeDownloadCallback>) -> std::os::raw::c_int {
                let sh = shared();
                let name = suggested.map(|n| n.to_string())
                    .filter(|n| !n.is_empty()).unwrap_or_else(|| "download".into());
                let name = name.replace(['/', '\\'], "_");
                let dir = {
                    let snap = sh.snap.lock().unwrap();
                    if snap.settings.download_dir.is_empty() {
                        sh.cfg.profile.join("Downloads")
                    } else { PathBuf::from(&snap.settings.download_dir) }
                };
                let _ = std::fs::create_dir_all(&dir);
                let mut path = dir.join(&name);
                let mut i = 1;
                while path.exists() {
                    path = dir.join(format!("{name}.{i}"));
                    i += 1;
                }
                let url = item.as_ref().map(|d| s(d.url())).unwrap_or_default();
                log("DOWNLOAD", format!("start {name} -> {}", path.display()));
                {
                    let mut snap = sh.snap.lock().unwrap();
                    let kind = snap.tabs.iter().find(|t| t.id == self.tab)
                        .map(|t| t.kind.clone()).unwrap_or_else(|| "standard".into());
                    snap.downloads.insert(0, Download {
                        id: item.as_ref().map(|d| d.id()).unwrap_or(0),
                        name: name.clone(), url, path: path.display().to_string(),
                        percent: 0, state: "in-progress".into(),
                        received: 0, total: 0, kind });
                }
                if let Some(cb) = callback {
                    cb.cont(Some(&CefString::from(path.display().to_string().as_str())), 0);
                }
                1
            }
            fn on_download_updated(&self, _b: Option<&mut Browser>,
                item: Option<&mut DownloadItem>, cb: Option<&mut DownloadItemCallback>) {
                let Some(item) = item else { return };
                let sh = shared();
                let state = if item.is_complete() != 0 { "complete" }
                    else if item.is_canceled() != 0 { "canceled" }
                    else if item.is_interrupted() != 0 { "interrupted" }
                    else if item.is_paused() != 0 { "paused" }
                    else { "in-progress" };
                log("DOWNLOAD", format!("update id={} {}% {state} received={} total={}",
                    item.id(), item.percent_complete(),
                    item.received_bytes(), item.total_bytes()));
                // Keep the callback so UI pause/resume/cancel can drive
                // this download later (UI thread only, like the handler).
                if let Some(cb) = cb {
                    DL_CALLBACKS.with(|m| {
                        m.borrow_mut().insert(item.id(), cb.clone());
                    });
                }
                {
                    let mut snap = sh.snap.lock().unwrap();
                    if let Some(d) = snap.downloads.iter_mut().find(|d| d.id == item.id()) {
                        d.percent = item.percent_complete();
                        d.state = state.into();
                        d.received = item.received_bytes();
                        d.total = item.total_bytes();
                        if state == "complete" { d.percent = 100; }
                    }
                }
                if matches!(state, "complete" | "canceled" | "interrupted") {
                    DL_CALLBACKS.with(|m| { m.borrow_mut().remove(&item.id()); });
                    persist(&sh);
                }
            }
        }
    }
    /// Keyboard shortcut table: single source for shell routing below
    /// and the `shortcuts` state data (oxide://shortcuts). Chrome-UI
    /// keydown handling in ui/app.js mirrors the Ctrl/Cmd subset for
    /// when the chrome view has focus; this handler covers page focus
    /// (and chrome focus too — returning 1 keeps the renderer from
    /// also handling it, so nothing double-fires).
    const SHORTCUTS: &[(&str, &str)] = &[
        ("Ctrl+T", "New tab"), ("Ctrl+N", "New tab (single-window shell)"),
        ("Ctrl+Shift+N", "New private tab"),
        ("Ctrl+Shift+T", "Reopen closed tab"),
        ("Ctrl+W", "Close tab"), ("Ctrl+Shift+W / Ctrl+Q", "Quit Oxide"),
        ("Ctrl+Tab / Ctrl+PageDown", "Next tab"),
        ("Ctrl+Shift+Tab / Ctrl+PageUp", "Previous tab"),
        ("Ctrl+1..8", "Go to tab 1-8"), ("Ctrl+9", "Go to last tab"),
        ("Ctrl+Shift+PageUp/PageDown", "Move tab left/right"),
        ("Ctrl+L / Alt+D / F6", "Focus address bar"),
        ("Ctrl+E", "Focus address bar (search)"),
        ("Alt+Left / Alt+Right", "Back / Forward"),
        ("Alt+Home", "Home"),
        ("Ctrl+R / F5", "Reload"), ("Ctrl+Shift+R", "Reload ignoring cache"),
        ("Esc", "Stop loading"),
        ("Ctrl+D", "Bookmark this page"),
        ("Ctrl+Shift+B", "Toggle bookmarks bar"),
        ("Ctrl+Shift+O", "Bookmarks"),
        ("Ctrl+H", "History"), ("Ctrl+J", "Downloads"),
        ("Ctrl+F", "Find in page"),
        ("Ctrl+G / F3", "Find next"), ("Shift+F3", "Find previous"),
        ("Ctrl+Plus / Ctrl+Minus / Ctrl+0", "Zoom in / out / reset"),
        ("Ctrl+P", "Print"), ("Ctrl+S", "Download this page"),
        ("Ctrl+U", "View page source"),
        ("Ctrl+Shift+I / Ctrl+Shift+J / F12", "Inspect / DevTools"),
        ("Ctrl+K", "Command palette"),
        ("Ctrl+Shift+G", "Group this tab"),
        ("Ctrl+\\", "Toggle split view"),
        ("Ctrl+Shift+Delete", "Burn browsing data"),
        ("F11", "Toggle fullscreen"),
        ("Ctrl+/", "Keyboard shortcuts"),
    ];
    fn shortcuts_json() -> String {
        SHORTCUTS.iter().map(|(keys, action)| format!(
            "{{\"keys\":\"{}\",\"action\":\"{}\"}}", esc(keys), esc(action)))
            .collect::<Vec<_>>().join(",")
    }
    wrap_keyboard_handler! {
        struct KbHandler { tab: u64 }
        impl KeyboardHandler {
            fn on_pre_key_event(&self, browser: Option<&mut Browser>,
                event: Option<&KeyEvent>, _os: Option<&mut OsEvent>,
                _shortcut: Option<&mut std::os::raw::c_int>) -> std::os::raw::c_int {
                let Some(ev) = event else { return 0 };
                if ev.type_ != KeyEventType::RAWKEYDOWN && ev.type_ != KeyEventType::KEYDOWN {
                    return 0;
                }
                // cef_types.h EVENTFLAG_*: SHIFT=2 CONTROL=4 ALT=8 COMMAND=128.
                // Cmd counts as Ctrl so macOS uses the same table.
                let ctrl = ev.modifiers & (4 | 128) != 0;
                let shift = ev.modifiers & 2 != 0;
                let alt = ev.modifiers & 8 != 0;
                let key = ev.windows_key_code;
                let act = |name: &str, kind: &str| Action {
                    name: name.into(), tab: 0, input: String::new(),
                    kind: kind.into(), key: String::new(), value: String::new() };
                let actv = |name: &str, value: &str| Action {
                    name: name.into(), tab: 0, input: String::new(),
                    kind: String::new(), key: String::new(), value: value.into() };
                // Esc stops a load only while loading; otherwise the
                // page keeps it (fullscreen exit, dialogs, ...).
                if key == 27 && !ctrl && !alt && self.tab != 0
                    && browser.as_ref().map(|b| b.is_loading() != 0).unwrap_or(false) {
                    post_action(act("stop", ""));
                    return 1;
                }
                if alt && !ctrl {
                    let a = match key {
                        37 => Some(act("back", "")),       // Alt+Left
                        39 => Some(act("forward", "")),    // Alt+Right
                        36 => Some(act("home", "")),       // Alt+Home
                        68 => Some(act("focusOmnibox", "")), // Alt+D
                        _ => None,
                    };
                    if let Some(a) = a { post_action(a); return 1; }
                    return 0;
                }
                if !ctrl {
                    let a = match (shift, key) {
                        (false, 116) => Some(act("reload", "")),          // F5
                        (false, 117) => Some(act("focusOmnibox", "")),    // F6
                        (false, 122) => Some(act("fullscreen", "")),      // F11
                        (false, 123) => Some(act("inspect", "")),         // F12
                        (false, 114) => Some(actv("findNext", "1")),      // F3
                        (true, 114) => Some(actv("findNext", "0")),       // Shift+F3
                        _ => None,
                    };
                    if let Some(a) = a { post_action(a); return 1; }
                    return 0;
                }
                // Ctrl/Cmd held. Digits first (Ctrl+0 is zoom-reset).
                if !shift && (49..=57).contains(&key) {
                    post_action(actv("activateTabIndex", &(key - 48).to_string()));
                    return 1;
                }
                let a = match (shift, key) {
                    (false, 84) | (false, 78) => Some(act("newTab", "standard")), // T / N
                    (true, 78) => Some(act("newTab", "private")),     // Shift+N
                    (true, 84) => Some(act("uiShortcut", "reopen-closed")), // Shift+T
                    (false, 87) => Some(act("closeActive", "")),      // W
                    (true, 87) | (false, 81) => Some(act("quit", "")), // Shift+W / Q
                    (false, 76) | (false, 69) => Some(act("focusOmnibox", "")), // L / E
                    (false, 82) => Some(act("reload", "")),           // R
                    (true, 82) => Some(act("hardReload", "")),        // Shift+R
                    (false, 68) => Some(act("bookmark", "")),         // D
                    (true, 71) => Some(act("createGroup", "")),       // Shift+G (find-prev is Shift+F3)
                    (false, 220) => Some(act("toggleSplit", "")),     // Ctrl+\
                    (false, 70) => Some(act("uiShortcut", "find")),   // F
                    (false, 71) => Some(actv("findNext", "1")),       // G
                    (true, 66) => Some(act("uiShortcut", "bookmarks-bar")), // Shift+B
                    (true, 79) => Some(act("uiShortcut", "bookmarks")),     // Shift+O
                    (false, 75) => Some(act("uiShortcut", "palette")),      // K
                    (false, 72) => Some(act("uiShortcut", "history")),      // H
                    (false, 74) => Some(act("uiShortcut", "downloads")),    // J
                    (true, 73) | (true, 74) => Some(act("inspect", "")),    // Shift+I/J
                    (false, 85) => Some(act("viewSource", "")),       // U
                    (false, 83) => Some(act("savePage", "")),         // S
                    (false, 79) => Some(act("openFile", "")),         // O
                    (false, 191) | (true, 191) => Some(act("uiShortcut", "shortcuts")), // /
                    (false, 9) | (false, 34) => Some(actv("cycleTab", "1")),   // Tab / PgDn
                    (true, 9) | (false, 33) => Some(actv("cycleTab", "-1")),   // Shift+Tab / PgUp
                    (true, 33) => Some(actv("moveTab", "-1")),        // Shift+PgUp
                    (true, 34) => Some(actv("moveTab", "1")),         // Shift+PgDn
                    (false, 187) | (true, 187) | (false, 107)
                        => Some(act("uiShortcut", "zoom-in")),
                    (false, 189) | (false, 109)
                        => Some(act("uiShortcut", "zoom-out")),
                    (false, 48) | (false, 96)
                        => Some(act("uiShortcut", "zoom-reset")),
                    (true, 46) => Some(act("uiShortcut", "burn")),    // Shift+Del
                    (false, 80) => Some(act("uiShortcut", "print")),  // P
                    _ => None,
                };
                if let Some(a) = a { post_action(a); return 1; }
                0
            }
        }
    }
    wrap_life_span_handler! {
        struct LifeHandler { tab: u64 }
        impl LifeSpanHandler {
            fn on_before_popup(&self, _b: Option<&mut Browser>, _f: Option<&mut Frame>,
                _id: std::os::raw::c_int, target: Option<&CefString>,
                _name: Option<&CefString>, _disp: WindowOpenDisposition,
                _gesture: std::os::raw::c_int, _features: Option<&PopupFeatures>,
                _info: Option<&mut WindowInfo>, _client: Option<&mut Option<Client>>,
                _settings: Option<&mut BrowserSettings>,
                _extra: Option<&mut Option<DictionaryValue>>,
                _no_js: Option<&mut std::os::raw::c_int>) -> std::os::raw::c_int {
                let url = target.map(|t| t.to_string()).unwrap_or_default();
                if !url.is_empty() && url != "about:blank" {
                    post_action(Action { name: "newTabUrl".into(), tab: self.tab,
                        input: url, kind: String::new(), key: String::new(), value: String::new() });
                }
                1 // popups become tabs, never stray windows
            }
            fn on_after_created(&self, browser: Option<&mut Browser>) {
                log("CEF", format!("browser created tab={} id={} style={:?}",
                    self.tab, browser.as_ref().map(|b| b.identifier()).unwrap_or(-1),
                    browser.as_ref().and_then(|b| b.host()).map(|h| h.runtime_style())));
            }
            fn on_before_close(&self, _b: Option<&mut Browser>) {
                log("CEF", format!("browser closing tab={}", self.tab));
            }
        }
    }

    // ---------------- page context menu (CEF ContextMenuHandler) -------
    // Custom ids in CEF's user range (MENU_ID_USER_FIRST=26500..28500).
    // Every item is handled by us in on_context_menu_command; nothing
    // relies on CEF default command handling (unreliable in Alloy).
    const MENU_BACK: i32 = 26601;
    const MENU_FORWARD: i32 = 26602;
    const MENU_RELOAD: i32 = 26603;
    const MENU_STOP: i32 = 26604;
    const MENU_OPEN_LINK: i32 = 26605;
    const MENU_COPY_LINK: i32 = 26606;
    const MENU_SAVE_LINK: i32 = 26607;
    const MENU_OPEN_MEDIA: i32 = 26608;
    const MENU_COPY_MEDIA: i32 = 26609;
    const MENU_SAVE_MEDIA: i32 = 26610;
    const MENU_COPY: i32 = 26611;
    const MENU_CUT: i32 = 26612;
    const MENU_PASTE: i32 = 26613;
    const MENU_SELECT_ALL: i32 = 26614;
    const MENU_SEARCH_SELECTION: i32 = 26615;
    const MENU_FIND: i32 = 26616;
    const MENU_PRINT: i32 = 26617;
    const MENU_VIEW_SOURCE: i32 = 26618;
    const MENU_INSPECT: i32 = 26619;
    // Chrome/Brave parity additions (Phase 11).
    const MENU_QR_PAGE: i32 = 26620;
    const MENU_SEND_PAGE: i32 = 26621;
    const MENU_BOOKMARK_PAGE: i32 = 26622;
    const MENU_SAVE_PAGE: i32 = 26623;
    const MENU_TRANSLATE_PAGE: i32 = 26624;
    const MENU_OPEN_LINK_PRIVATE: i32 = 26625;
    const MENU_BOOKMARK_LINK: i32 = 26626;
    const MENU_QR_LINK: i32 = 26627;
    const MENU_SEND_LINK: i32 = 26628;
    const MENU_QR_MEDIA: i32 = 26629;
    const MENU_SEND_MEDIA: i32 = 26630;
    const MENU_COPY_IMAGE: i32 = 26631;
    const MENU_IMG_PNG: i32 = 26632;
    const MENU_IMG_JPG90: i32 = 26633;
    const MENU_IMG_JPG75: i32 = 26634;
    const MENU_IMG_WEBP90: i32 = 26635;
    const MENU_IMG_WEBP100: i32 = 26636;
    const MENU_MEDIA_PLAY_PAUSE: i32 = 26637;
    const MENU_MEDIA_MUTE: i32 = 26638;
    const MENU_MEDIA_LOOP: i32 = 26639;
    const MENU_UNDO: i32 = 26640;
    const MENU_REDO: i32 = 26641;
    const MENU_PASTE_PLAIN: i32 = 26642;
    const MENU_COPY_HIGHLIGHT: i32 = 26643;
    const MENU_TRANSLATE_SELECTION: i32 = 26644;
    const MENU_ADD_READING: i32 = 26645;
    const MENU_IMG_SUBMENU: i32 = 26646;

    /// CEF exposes no clipboard API to the browser process; copy via
    /// page JS (async clipboard, execCommand fallback). Best effort:
    /// a page that blocks both will silently not copy — the selection
    /// Copy item uses Frame::copy() instead and is exact.
    fn copy_text_via_frame(frame: &Frame, text: &str) {
        let js = format!(
            "(async(t)=>{{try{{await navigator.clipboard.writeText(t)}}catch(e){{const ta=document.createElement('textarea');ta.value=t;ta.style.cssText='position:fixed;opacity:0';document.body.appendChild(ta);ta.select();try{{document.execCommand('copy')}}catch(_){{}}ta.remove()}}}})({:?})",
            text);
        frame.execute_java_script(
            Some(&CefString::from(js.as_str())),
            Some(&CefString::from("oxide://context-menu")), 0);
    }

    /// Save image as PNG/JPEG/WebP: decode + re-encode locally in
    /// the page via canvas (quality for JPEG/WebP), then download
    /// the blob through the normal download handler. Cross-origin
    /// images without CORS cannot be read back; the script falls
    /// back to downloading the original file and says so in title.
    fn save_image_as(frame: &Frame, src: &str, mime: &str, quality: f64, ext: &str) {
        let js = format!(r#"(async(src,mime,q,ext)=>{{
          const name=(src.split('/').pop()||'image').split(/[?#]/)[0]
            .replace(/\.[a-z0-9]+$/i,'')||'image';
          try{{
            const r=await fetch(src); if(!r.ok) throw 0;
            const bmp=await createImageBitmap(await r.blob());
            const c=document.createElement('canvas');
            c.width=bmp.width; c.height=bmp.height;
            const ctx=c.getContext('2d');
            if(mime==='image/jpeg'){{ctx.fillStyle='#fff';ctx.fillRect(0,0,c.width,c.height);}}
            ctx.drawImage(bmp,0,0);
            const blob=await new Promise(res=>c.toBlob(res,mime,q));
            if(!blob) throw 0;
            const a=document.createElement('a');
            a.href=URL.createObjectURL(blob); a.download=name+'.'+ext;
            document.body.appendChild(a); a.click(); a.remove();
            setTimeout(()=>URL.revokeObjectURL(a.href),4000);
          }}catch(e){{
            const a=document.createElement('a');
            a.href=src; a.download=name+'.'+ext;
            document.body.appendChild(a); a.click(); a.remove();
          }}
        }})({src:?},{mime:?},{quality},{ext:?})"#);
        frame.execute_java_script(
            Some(&CefString::from(js.as_str())),
            Some(&CefString::from("oxide://context-menu")), 0);
    }
    fn media_js(frame: &Frame, src: &str, what: &str) {
        let js = format!(r#"(src,what)=>{{
          const els=[...document.querySelectorAll('video,audio')];
          const el=els.find(e=>e.currentSrc===src||e.src===src)||els[0];
          if(!el) return;
          if(what==='playpause'){{ el.paused?el.play():el.pause(); }}
          else if(what==='mute'){{ el.muted=!el.muted; }}
          else if(what==='loop'){{ el.loop=!el.loop; }}
        }})({src:?},{what:?})"#);
        frame.execute_java_script(
            Some(&CefString::from(js.as_str())),
            Some(&CefString::from("oxide://context-menu")), 0);
    }

    wrap_context_menu_handler! {
        struct CtxMenuHandler { tab: u64 }
        impl ContextMenuHandler {
            fn on_before_context_menu(&self, browser: Option<&mut Browser>,
                _frame: Option<&mut Frame>, params: Option<&mut ContextMenuParams>,
                model: Option<&mut MenuModel>) {
                if self.tab == 0 { return; } // chrome UI keeps CEF default menu
                let (Some(model), Some(params)) = (model, params) else { return };
                let link = s(params.link_url());
                let source = s(params.source_url());
                let selection = s(params.selection_text());
                let editable = params.is_editable() != 0;
                let media = params.media_type();
                let is_image = media == ContextMenuMediaType::IMAGE
                    || params.has_image_contents() != 0;
                let has_media = !source.is_empty()
                    && media != ContextMenuMediaType::NONE;
                let (can_back, can_fwd, loading) = browser.as_ref()
                    .map(|b| (b.can_go_back() != 0, b.can_go_forward() != 0,
                              b.is_loading() != 0))
                    .unwrap_or((false, false, false));
                model.clear();
                let add = |id: i32, label: &str, enabled: bool| {
                    model.add_item(id, Some(&CefString::from(label)));
                    if !enabled { model.set_enabled(id, 0); }
                };
                add(MENU_BACK, "Back", can_back);
                add(MENU_FORWARD, "Forward", can_fwd);
                if loading { add(MENU_STOP, "Stop", true); }
                else { add(MENU_RELOAD, "Reload", true); }
                let page_url = s(params.page_url());
                let web_page = page_url.starts_with("http");
                if !link.is_empty() {
                    model.add_separator();
                    add(MENU_OPEN_LINK, "Open link in new tab", true);
                    add(MENU_OPEN_LINK_PRIVATE, "Open link in private tab", true);
                    add(MENU_BOOKMARK_LINK, "Bookmark link", true);
                    add(MENU_COPY_LINK, "Copy link address", true);
                    add(MENU_QR_LINK, "Create QR code for link", true);
                    add(MENU_SEND_LINK, "Send link to your device", true);
                    // Downloads via the normal download handler into the
                    // download folder; there is no save-as dialog yet,
                    // so the label does not promise one.
                    add(MENU_SAVE_LINK, "Download linked file", true);
                }
                if has_media {
                    model.add_separator();
                    let what = if is_image { "image" } else { "media" };
                    if !is_image {
                        add(MENU_MEDIA_PLAY_PAUSE, "Play / pause", true);
                        add(MENU_MEDIA_MUTE, "Mute / unmute", true);
                        add(MENU_MEDIA_LOOP, "Loop", true);
                    }
                    add(MENU_OPEN_MEDIA, &format!("Open {what} in new tab"), true);
                    if is_image {
                        add(MENU_COPY_IMAGE, "Copy image", true);
                        if let Some(sub) = model.add_sub_menu(
                            MENU_IMG_SUBMENU,
                            Some(&CefString::from("Save image as"))) {
                            sub.add_item(MENU_IMG_PNG,
                                Some(&CefString::from("PNG")));
                            sub.add_item(MENU_IMG_JPG90,
                                Some(&CefString::from("JPEG (quality 90)")));
                            sub.add_item(MENU_IMG_JPG75,
                                Some(&CefString::from("JPEG (quality 75)")));
                            sub.add_item(MENU_IMG_WEBP90,
                                Some(&CefString::from("WebP (quality 90)")));
                            sub.add_item(MENU_IMG_WEBP100,
                                Some(&CefString::from("WebP (quality 100)")));
                            sub.add_separator();
                            sub.add_item(MENU_SAVE_MEDIA,
                                Some(&CefString::from("Original file")));
                        }
                    } else {
                        add(MENU_SAVE_MEDIA, &format!("Download {what}"), true);
                    }
                    add(MENU_COPY_MEDIA, &format!("Copy {what} address"), true);
                    add(MENU_QR_MEDIA, &format!("Create QR code for {what}"), true);
                    add(MENU_SEND_MEDIA, &format!("Send {what} to your device"), true);
                }
                if editable || !selection.is_empty() {
                    model.add_separator();
                    if editable {
                        add(MENU_UNDO, "Undo", true);
                        add(MENU_REDO, "Redo", true);
                        model.add_separator();
                        add(MENU_CUT, "Cut", !selection.is_empty());
                        add(MENU_COPY, "Copy", !selection.is_empty());
                        add(MENU_PASTE, "Paste", true);
                        add(MENU_PASTE_PLAIN, "Paste as plain text", true);
                    } else if !selection.is_empty() {
                        add(MENU_COPY, "Copy", true);
                        add(MENU_COPY_HIGHLIGHT, "Copy link to highlight", web_page);
                        let q: String = selection.chars().take(40).collect();
                        add(MENU_SEARCH_SELECTION,
                            &format!("Search for \u{201c}{q}\u{201d}"), true);
                        add(MENU_TRANSLATE_SELECTION, "Translate selection", true);
                    }
                    if editable { add(MENU_SELECT_ALL, "Select all", true); }
                }
                if web_page {
                    model.add_separator();
                    add(MENU_BOOKMARK_PAGE, "Bookmark this page", true);
                    add(MENU_ADD_READING, "Add to reading list", true);
                    add(MENU_SAVE_PAGE, "Save page as\u{2026}", true);
                    add(MENU_TRANSLATE_PAGE, "Translate this page", true);
                    add(MENU_QR_PAGE, "Create QR code for this page", true);
                    add(MENU_SEND_PAGE, "Send to your device", true);
                }
                model.add_separator();
                add(MENU_FIND, "Find in page\u{2026}", true);
                add(MENU_PRINT, "Print\u{2026}", true);
                model.add_separator();
                add(MENU_VIEW_SOURCE, "View page source", true);
                add(MENU_INSPECT, "Inspect element", true);
            }
            fn on_context_menu_command(&self, browser: Option<&mut Browser>,
                frame: Option<&mut Frame>, params: Option<&mut ContextMenuParams>,
                command_id: std::os::raw::c_int,
                _event_flags: EventFlags) -> std::os::raw::c_int {
                let link = params.as_ref().map(|p| s(p.link_url())).unwrap_or_default();
                let source = params.as_ref().map(|p| s(p.source_url())).unwrap_or_default();
                let selection = params.as_ref()
                    .map(|p| s(p.selection_text())).unwrap_or_default();
                let page = params.as_ref().map(|p| s(p.page_url())).unwrap_or_default();
                let (x, y) = params.as_ref()
                    .map(|p| (p.xcoord(), p.ycoord())).unwrap_or((0, 0));
                let act = |name: &str, input: String, kind: &str| Action {
                    name: name.into(), tab: self.tab, input,
                    kind: kind.into(), key: String::new(), value: String::new() };
                match command_id {
                    MENU_BACK => { if let Some(b) = browser { b.go_back(); } }
                    MENU_FORWARD => { if let Some(b) = browser { b.go_forward(); } }
                    MENU_RELOAD => { if let Some(b) = browser { b.reload(); } }
                    MENU_STOP => { if let Some(b) = browser { b.stop_load(); } }
                    // newTabUrl inherits the source tab's kind, so a
                    // private/container tab never leaks into standard.
                    MENU_OPEN_LINK => post_action(act("newTabUrl", link, "")),
                    MENU_OPEN_MEDIA => post_action(act("newTabUrl", source, "")),
                    MENU_COPY_LINK => {
                        if let Some(f) = frame { copy_text_via_frame(f, &link); }
                    }
                    MENU_COPY_MEDIA => {
                        if let Some(f) = frame { copy_text_via_frame(f, &source); }
                    }
                    MENU_SAVE_LINK => {
                        if let Some(h) = browser.and_then(|b| b.host()) {
                            h.start_download(Some(&CefString::from(link.as_str())));
                        }
                    }
                    MENU_SAVE_MEDIA => {
                        if let Some(h) = browser.and_then(|b| b.host()) {
                            h.start_download(Some(&CefString::from(source.as_str())));
                        }
                    }
                    MENU_QR_PAGE => post_action(act("uiShortcut", page, "qr")),
                    MENU_QR_LINK => post_action(act("uiShortcut", link, "qr")),
                    MENU_QR_MEDIA => post_action(act("uiShortcut", source, "qr")),
                    MENU_SEND_PAGE => post_action(act("sendToDevice", page, "")),
                    MENU_SEND_LINK => post_action(act("sendToDevice", link, "")),
                    MENU_SEND_MEDIA => post_action(act("sendToDevice", source, "")),
                    MENU_BOOKMARK_PAGE => post_action(act("bookmark", String::new(), "")),
                    MENU_BOOKMARK_LINK => post_action(act("addBookmarkUrl", link, "")),
                    MENU_SAVE_PAGE => {
                        if let Some(h) = browser.and_then(|b| b.host()) {
                            h.start_download(Some(&CefString::from(page.as_str())));
                        }
                    }
                    MENU_TRANSLATE_PAGE => post_action(act("uiShortcut", String::new(), "translate")),
                    MENU_ADD_READING => post_action(act("uiShortcut", page, "add-reading")),
                    MENU_OPEN_LINK_PRIVATE => {
                        post_action(Action { name: "newPrivateTabUrl".into(),
                            tab: self.tab, input: link, kind: String::new(),
                            key: String::new(), value: String::new() });
                    }
                    MENU_COPY_IMAGE => { if let Some(f) = frame { f.copy(); } }
                    MENU_IMG_PNG => if let Some(f) = frame {
                        save_image_as(f, &source, "image/png", 1.0, "png"); },
                    MENU_IMG_JPG90 => if let Some(f) = frame {
                        save_image_as(f, &source, "image/jpeg", 0.9, "jpg"); },
                    MENU_IMG_JPG75 => if let Some(f) = frame {
                        save_image_as(f, &source, "image/jpeg", 0.75, "jpg"); },
                    MENU_IMG_WEBP90 => if let Some(f) = frame {
                        save_image_as(f, &source, "image/webp", 0.9, "webp"); },
                    MENU_IMG_WEBP100 => if let Some(f) = frame {
                        save_image_as(f, &source, "image/webp", 1.0, "webp"); },
                    MENU_MEDIA_PLAY_PAUSE => if let Some(f) = frame {
                        media_js(f, &source, "playpause"); },
                    MENU_MEDIA_MUTE => if let Some(f) = frame {
                        media_js(f, &source, "mute"); },
                    MENU_MEDIA_LOOP => if let Some(f) = frame {
                        media_js(f, &source, "loop"); },
                    MENU_UNDO => { if let Some(f) = frame { f.undo(); } }
                    MENU_REDO => { if let Some(f) = frame { f.redo(); } }
                    MENU_PASTE_PLAIN => { if let Some(f) = frame { f.paste(); } }
                    MENU_COPY_HIGHLIGHT => {
                        if let Some(f) = frame {
                            let frag: String = selection.chars().take(200).collect();
                            let encoded: String = frag.chars().flat_map(|c| {
                                if c.is_ascii_alphanumeric() || "-_.~".contains(c) {
                                    vec![c]
                                } else {
                                    c.to_string().bytes()
                                        .flat_map(|b| format!("%{b:02X}").chars().collect::<Vec<_>>())
                                        .collect()
                                }
                            }).collect();
                            copy_text_via_frame(f, &format!("{page}#:~:text={encoded}"));
                        }
                    }
                    MENU_TRANSLATE_SELECTION => {
                        post_action(act("uiShortcut", selection, "translate-selection"));
                    }
                    MENU_COPY => { if let Some(f) = frame { f.copy(); } }
                    MENU_CUT => { if let Some(f) = frame { f.cut(); } }
                    MENU_PASTE => { if let Some(f) = frame { f.paste(); } }
                    MENU_SELECT_ALL => { if let Some(f) = frame { f.select_all(); } }
                    MENU_SEARCH_SELECTION => {
                        let engine = shared().snap.lock().unwrap()
                            .settings.search_engine.clone();
                        post_action(act("newTabUrl", search_url(&engine, &selection), ""));
                    }
                    MENU_FIND => post_action(act("uiShortcut", String::new(), "find")),
                    MENU_PRINT => {
                        if let Some(h) = browser.and_then(|b| b.host()) { h.print(); }
                    }
                    MENU_VIEW_SOURCE => {
                        if !page.is_empty() {
                            post_action(act("newTabUrl", format!("view-source:{page}"), ""));
                        }
                    }
                    MENU_INSPECT => {
                        // DevTools in its own window (Alloy has no docked
                        // inspector). Unproven on every platform; logged.
                        if let Some(h) = browser.and_then(|b| b.host()) {
                            let mut client = DevToolsClient::new();
                            let settings = BrowserSettings {
                                background_color: 0xFF171310, ..Default::default() };
                            h.show_dev_tools(None, Some(&mut client),
                                Some(&settings), Some(&Point { x, y }));
                            log("CEF", format!("devtools inspect tab={} at {x},{y}", self.tab));
                        }
                    }
                    _ => return 0,
                }
                1
            }
        }
    }
    wrap_find_handler! {
        struct FindHandlerImpl { tab: u64 }
        impl FindHandler {
            fn on_find_result(&self, _b: Option<&mut Browser>,
                _identifier: std::os::raw::c_int, count: std::os::raw::c_int,
                _rect: Option<&Rect>, active: std::os::raw::c_int,
                final_update: std::os::raw::c_int) {
                log("FIND", format!("tab={} count={count} active={active} final={final_update}",
                    self.tab));
                shared().snap.lock().unwrap().find_json = format!(
                    "{{\"tab\":{},\"count\":{},\"active\":{},\"final\":{}}}",
                    self.tab, count, active, final_update != 0);
            }
        }
    }
    wrap_client! {
        struct OxideClient { tab: u64 }
        impl Client {
            fn life_span_handler(&self) -> Option<LifeSpanHandler> { Some(LifeHandler::new(self.tab)) }
            fn load_handler(&self) -> Option<LoadHandler> { Some(LoadHandlerImpl::new(self.tab)) }
            fn display_handler(&self) -> Option<DisplayHandler> { Some(DispHandler::new(self.tab)) }
            fn download_handler(&self) -> Option<DownloadHandler> { Some(DlHandler::new(self.tab)) }
            fn keyboard_handler(&self) -> Option<KeyboardHandler> { Some(KbHandler::new(self.tab)) }
            fn request_handler(&self) -> Option<RequestHandler> { Some(ReqHandler::new(self.tab)) }
            fn context_menu_handler(&self) -> Option<ContextMenuHandler> {
                Some(CtxMenuHandler::new(self.tab))
            }
            fn find_handler(&self) -> Option<FindHandler> {
                Some(FindHandlerImpl::new(self.tab))
            }
            fn permission_handler(&self) -> Option<PermissionHandler> {
                Some(PermHandler::new(self.tab))
            }
        }
    }
    wrap_browser_view_delegate! {
        struct ViewDelegateImpl { chrome: bool }
        impl ViewDelegate {
            fn preferred_size(&self, _view: Option<&mut View>) -> Size {
                if self.chrome { Size { width: 0, height: CHROME_H.load(std::sync::atomic::Ordering::Relaxed) } }
                else { Size { width: 0, height: 0 } }
            }
        }
        impl BrowserViewDelegate {
            fn browser_runtime_style(&self) -> RuntimeStyle {
                // CEF constraint: Alloy window hosts only Alloy views;
                // Chrome window hosts at most one Chrome view. Tabs
                // (incl. the Web Store) stay Alloy; Oxide's own
                // install pipeline replaces webstorePrivate, which
                // Alloy tabs never receive (docs/BRAVE-WEBSTORE-CEF.md).
                RuntimeStyle::ALLOY
            }
        }
    }

    wrap_life_span_handler! {
        struct ChromeHostLife {}
        impl LifeSpanHandler {
            fn on_after_created(&self, browser: Option<&mut Browser>) {
                if let Some(b) = browser {
                    log("EXT", format!("chrome host browser id={} style={:?}",
                        b.identifier(),
                        b.host().map(|h| h.runtime_style())));
                    UI.with(|ui| ui.borrow_mut().chrome_host = Some(b.clone()));
                }
            }
            fn on_before_close(&self, _b: Option<&mut Browser>) {
                UI.with(|ui| ui.borrow_mut().chrome_host = None);
                log("EXT", "chrome host closed".into());
                post_action(Action { name: "ublockRecheck".into(), tab: 0,
                    input: String::new(), kind: String::new(),
                    key: String::new(), value: String::new() });
            }
        }
    }
    wrap_life_span_handler! {
        struct DevToolsLife {}
        impl LifeSpanHandler {
            fn on_before_close(&self, _b: Option<&mut Browser>) {
                log("CEF", "devtools closed".into());
            }
        }
    }
    wrap_client! {
        struct DevToolsClient {}
        impl Client {
            fn life_span_handler(&self) -> Option<LifeSpanHandler> {
                Some(DevToolsLife::new())
            }
        }
    }
    /// Web Store branding: relabel "Add to Chrome" -> "Add to Oxide"
    /// (etc.) in store pages. Label text only; the store's native
    /// click/install flow is untouched. Gated by the exact-host core
    /// classifier, and the script re-checks the host itself.
    const WEBSTORE_BRAND_JS: &str = include_str!("webstore_brand.js");
    fn inject_webstore_brand(frame: &Frame) {
        if frame.is_main() == 0 { return; }
        let url = s(frame.url());
        if !is_chrome_web_store_url(&url) { return; }
        frame.execute_java_script(
            Some(&CefString::from(WEBSTORE_BRAND_JS)),
            Some(&CefString::from("oxide://webstore-brand")), 0);
        log("EXT", format!("webstore brand injected {url}"));
    }
    wrap_load_handler! {
        struct ChromeHostLoad {}
        impl LoadHandler {
            fn on_load_start(&self, _b: Option<&mut Browser>,
                frame: Option<&mut Frame>,
                _transition: TransitionType) {
                if let Some(frame) = frame { inject_webstore_brand(frame); }
            }
            fn on_load_end(&self, _b: Option<&mut Browser>,
                frame: Option<&mut Frame>,
                _status: std::os::raw::c_int) {
                if let Some(frame) = frame { inject_webstore_brand(frame); }
            }
        }
    }
    wrap_client! {
        struct ChromeHostClient {}
        impl Client {
            fn life_span_handler(&self) -> Option<LifeSpanHandler> {
                Some(ChromeHostLife::new())
            }
            fn load_handler(&self) -> Option<LoadHandler> {
                Some(ChromeHostLoad::new())
            }
        }
    }
    #[allow(dead_code)] // retained for the compatibility-window fallback
    fn is_chrome_host_url(input: &str) -> bool {
        let s = input.trim().to_ascii_lowercase();
        s.starts_with("chrome://extensions") || s.starts_with("chrome://settings")
            || s.contains("chromewebstore.google.com")
            || s.contains("chrome.google.com/webstore")
    }
    fn open_chrome_host(url: &str) {
        let url = if url.contains("://") { url.to_string() }
            else { format!("https://{url}") };
        let existing = UI.with(|ui| ui.borrow().chrome_host.clone());
        if let Some(b) = existing {
            if let Some(f) = b.main_frame() {
                f.load_url(Some(&CefString::from(url.as_str())));
                log("EXT", format!("chrome host navigate {url}"));
                return;
            }
        }
        // Native Chrome-style window (spike-proven path), NOT a Views
        // window: Chrome BrowserView in Views segfaulted on Linux.
        let window_info = WindowInfo {
            window_name: CefString::from("Oxide Extensions"),
            bounds: Rect { x: 80, y: 80, width: 1200, height: 820 },
            runtime_style: RuntimeStyle::CHROME,
            ..Default::default()
        };
        let mut client = ChromeHostClient::new();
        let settings = BrowserSettings {
            background_color: 0xFF171310, ..Default::default() };
        let ok = browser_host_create_browser(
            Some(&window_info), Some(&mut client),
            Some(&CefString::from(url.as_str())), Some(&settings),
            None, None);
        log("EXT", format!("chrome host create_browser -> {ok} url={url}"));
    }

    // ---------------- tabs / window (UI thread) ------------------------
    fn make_view(tab: u64, url: &str, kind: &str, chrome: bool) -> Option<BrowserView> {
        let sh = shared();
        let mut client = OxideClient::new(tab);
        let mut delegate = ViewDelegateImpl::new(chrome);
        let settings = BrowserSettings {
            background_color: 0xFF171310,
            ..Default::default()
        };
        UI.with(|ui| {
            let ui = ui.borrow();
            let mut ctx = match kind {
                "private" => ui.priv_ctx.clone(),
                "chrome" => ui.chrome_ctx.clone(), // trusted UI isolated from extensions
                k if k.starts_with("container:") => {
                    let cid: u64 = k[10..].parse().unwrap_or(0);
                    ui.container_ctx.get(&cid).cloned()
                }
                // Standard tabs use the GLOBAL request context
                // (Settings.cache_path): extensions/Web Store live
                // there. A custom standard context orphaned installs.
                _ => None,
            };
            browser_view_create(
                Some(&mut client),
                Some(&CefString::from(url)),
                Some(&settings),
                None,
                ctx.as_mut(),
                Some(&mut delegate),
            )
        })
        .or_else(|| { log("CEF", format!("browser_view_create failed tab={tab}")); None })
        .inspect(|_| { let _ = &sh; })
    }

    /// Claim unassigned / deleted-Space tabs for the first Space
    /// (migration: tabs from before Spaces owned their tabs). Caller
    /// persists when this returns non-zero.
    fn reconcile_snap_tab_spaces(snap: &mut Snap, known_spaces: &[u64]) -> usize {
        let mut spaces: Vec<u64> = snap.tabs.iter().map(|t| t.space_id).collect();
        let changed = crate::reconcile_tab_spaces(&mut spaces, known_spaces);
        if changed > 0 {
            for (tab, space) in snap.tabs.iter_mut().zip(spaces) {
                tab.space_id = space;
            }
        }
        changed
    }
    /// Make `space` the active Space in the snapshot and on disk, so
    /// the next refresh_features() does not restore the old one.
    fn set_active_space(sh: &Arc<Shared>, space: u64) {
        sh.snap.lock().unwrap().active_space = space;
        let mut spaces = load_spaces(sh);
        if spaces.set_active(space).is_ok() {
            let _ = spaces.save(&feat_path(sh, "spaces.json"));
        }
    }
    /// Switch to a Space: activate its most recently used tab, or open
    /// a fresh Home tab in it when it is empty.
    fn activate_space(sh: &Arc<Shared>, space: u64) {
        set_active_space(sh, space);
        let pick = {
            let snap = sh.snap.lock().unwrap();
            let tabs: Vec<(u64, u64, u64)> = snap.tabs.iter()
                .map(|t| (t.id, t.space_id, t.last_active)).collect();
            crate::pick_tab_in_space(&tabs, space)
        };
        match pick {
            Some(id) => {
                wake_tab(id);
                {
                    let mut snap = sh.snap.lock().unwrap();
                    snap.active = id;
                    if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == id) {
                        t.last_active = now();
                    }
                }
                show_active();
                persist(sh);
            }
            // add_tab stamps the new Home tab with the active Space.
            None => { add_tab("standard", &ui_url(sh.cfg.port, "home"), "Home", true); }
        }
    }
    /// Put a just-opened tab in its source tab's Space (duplicate /
    /// link-opened tabs), following it there if that Space is not the
    /// active one, so the activated tab is never invisible.
    fn adopt_tab_space(sh: &Arc<Shared>, tab: u64, space: u64) {
        if space == 0 { return; }
        {
            let mut snap = sh.snap.lock().unwrap();
            if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == tab) {
                t.space_id = space;
            }
        }
        if sh.snap.lock().unwrap().active_space != space {
            set_active_space(sh, space);
        }
        persist(sh);
    }

    fn add_tab(kind: &str, url: &str, title: &str, activate: bool) -> u64 {
        let sh = shared();
        let id = {
            let mut snap = sh.snap.lock().unwrap();
            snap.next_tab += 1;
            let id = snap.next_tab;
            // Every new tab belongs to the active Space, so it shows
            // only in that Space's strip. Private tabs carry the Space
            // in memory only; persist() never writes private tabs.
            let space_id = snap.active_space;
            snap.tabs.push(TabSnap { id, kind: kind.into(), title: title.into(),
                url: display_url(url), last_active: now(), space_id, container_id: kind.strip_prefix("container:").and_then(|v| v.parse().ok()).unwrap_or(0), ..Default::default() });
            if activate { snap.active = id; }
            id
        };
        let view = make_view(id, url, kind, false);
        UI.with(|ui| {
            let mut ui = ui.borrow_mut();
            if let (Some(view), Some(content)) = (view, ui.content.clone()) {
                let mut v = View::from(&view);
                content.add_child_view(Some(&mut v));
                if let Some(layout) = &ui.content_layout {
                    layout.set_flex_for_view(Some(&mut v), 1);
                }
                v.set_visible(if activate { 1 } else { 0 });
                ui.tabs.push(UiTab { id, view: Some(view) });
            }
        });
        if activate { show_active(); }
        persist(&sh);
        id
    }
    fn show_active() {
        let sh = shared();
        let (active, split) = {
            let snap = sh.snap.lock().unwrap();
            (snap.active, snap.workspace.split())
        };
        UI.with(|ui| {
            let ui = ui.borrow();
            for t in ui.tabs.iter() {
                let Some(view) = &t.view else { continue };
                let visible = t.id == active
                    || split.map(|sp| sp.contains(t.id)).unwrap_or(false);
                let mut v = View::from(view);
                v.set_visible(if visible { 1 } else { 0 });
                if let Some(layout) = &ui.content_layout {
                    // Split divider ratio -> flex weights (min 1).
                    let flex = match split {
                        Some(sp) if sp.left == t.id => ((sp.ratio * 100.0) as i32).max(1),
                        Some(sp) if sp.right == t.id => (((1.0 - sp.ratio) * 100.0) as i32).max(1),
                        _ => 100,
                    };
                    layout.set_flex_for_view(Some(&mut v), flex);
                }
            }
            if let Some(content) = &ui.content { content.layout(); }
        });
    }
    fn tab_browser(id: u64) -> Option<Browser> {
        UI.with(|ui| {
            let ui = ui.borrow();
            ui.tabs.iter().find(|t| t.id == id)
                .and_then(|t| t.view.as_ref().and_then(|v| v.browser()))
        })
    }
    fn load_in_tab(id: u64, url: &str) {
        if let Some(b) = tab_browser(id) {
            if let Some(f) = b.main_frame() {
                f.load_url(Some(&CefString::from(url)));
            }
        }
    }
    fn close_tab(id: u64) {
        let sh = shared();
        UI.with(|ui| {
            let mut ui = ui.borrow_mut();
            if let Some(pos) = ui.tabs.iter().position(|t| t.id == id) {
                let t = ui.tabs.remove(pos);
                if let Some(view) = &t.view {
                    if let Some(content) = ui.content.clone() {
                        let mut v = View::from(view);
                        content.remove_child_view(Some(&mut v));
                    }
                }
                if let Some(b) = t.view.as_ref().and_then(|v| v.browser()) {
                    if let Some(host) = b.host() { host.close_browser(1); }
                }
            }
        });
        // The next active tab stays in the closed tab's Space: closing
        // a Space's last tab opens Home there instead of jumping to
        // another Space's tab.
        let mut open_home_in: Option<u64> = None;
        let mut follow_space: Option<u64> = None;
        {
            let mut snap = sh.snap.lock().unwrap();
            let closed_space = snap.tabs.iter().find(|t| t.id == id)
                .map(|t| t.space_id).unwrap_or(0);
            let was_active = snap.active == id;
            // Closing a split side ends the split; survivor activates.
            let survivor = snap.workspace.on_tab_closed(id);
            snap.tabs.retain(|t| t.id != id);
            if let Some(survivor) = survivor
                .filter(|s| snap.tabs.iter().any(|t| t.id == *s)) {
                snap.active = survivor;
                // A split pair should share a Space; if a legacy pair
                // does not, follow the survivor so it stays visible.
                let space = snap.tabs.iter().find(|t| t.id == survivor)
                    .map(|t| t.space_id).unwrap_or(0);
                if space != 0 && space != snap.active_space {
                    follow_space = Some(space);
                }
            } else if was_active {
                let tabs: Vec<(u64, u64, u64)> = snap.tabs.iter()
                    .map(|t| (t.id, t.space_id, t.last_active)).collect();
                // No Spaces (closed tab unassigned): any remaining tab.
                let pick = if closed_space != 0 {
                    crate::pick_tab_in_space(&tabs, closed_space)
                } else {
                    snap.tabs.last().map(|t| t.id)
                };
                match pick {
                    Some(next) => {
                        snap.active = next;
                        if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == next) {
                            t.last_active = now();
                        }
                    }
                    None => {
                        snap.active = 0;
                        open_home_in = Some(closed_space);
                    }
                }
            } else if snap.tabs.is_empty() {
                open_home_in = Some(closed_space);
            }
        }
        sh.cfg.media.lock().unwrap().clear_tab(id);
        if !sh.snap.lock().unwrap().tabs.iter().any(|t| t.kind == "private") {
            sh.cfg.permissions.lock().unwrap().clear_session();
        }
        if let Some(space) = follow_space {
            set_active_space(&sh, space);
        }
        if let Some(space) = open_home_in {
            if space != 0 {
                set_active_space(&sh, space);
            }
            // add_tab stamps Home with the active Space.
            let url = ui_url(sh.cfg.port, "home");
            add_tab("standard", &url, "Home", true);
        } else {
            show_active();
        }
        persist(&sh);
    }

    /// Discard a tab's renderer (tab sleeping): close its BrowserView,
    /// keep the tab record; waking recreates the view at the same URL.
    /// Never sleeps active/split/private tabs (private state would be lost).
    fn sleep_tab(id: u64) -> bool {
        let sh = shared();
        {
            let snap = sh.snap.lock().unwrap();
            let Some(t) = snap.tabs.iter().find(|t| t.id == id) else { return false };
            if t.sleeping || t.kind == "private" || snap.active == id
                || snap.workspace.split().map(|sp| sp.contains(id)).unwrap_or(false) {
                return false;
            }
        }
        UI.with(|ui| {
            let mut ui = ui.borrow_mut();
            if let Some(t) = ui.tabs.iter_mut().find(|t| t.id == id) {
                if let Some(view) = t.view.take() {
                    if let Some(content) = ui.content.clone() {
                        let mut v = View::from(&view);
                        content.remove_child_view(Some(&mut v));
                    }
                    if let Some(b) = view.browser() {
                        if let Some(host) = b.host() { host.close_browser(1); }
                    }
                }
            }
        });
        sh.snap.lock().unwrap().tabs.iter_mut()
            .find(|t| t.id == id).map(|t| t.sleeping = true);
        log("SLEEP", format!("tab {id} discarded"));
        persist(&sh);
        true
    }
    fn wake_tab(id: u64) {
        let sh = shared();
        let info = {
            let snap = sh.snap.lock().unwrap();
            snap.tabs.iter().find(|t| t.id == id)
                .map(|t| (t.kind.clone(), t.url.clone(), t.sleeping, t.container_id))
        };
        let Some((kind, url, sleeping, cid)) = info else { return };
        if !sleeping { return; }
        let kind = if cid > 0 { format!("container:{cid}") } else { kind };
        let real = if url.starts_with("oxide://") { resolve_input(&sh, &url) } else { url };
        let view = make_view(id, &real, &kind, false);
        UI.with(|ui| {
            let mut ui = ui.borrow_mut();
            if let (Some(view), Some(content)) = (view, ui.content.clone()) {
                let mut v = View::from(&view);
                content.add_child_view(Some(&mut v));
                if let Some(t) = ui.tabs.iter_mut().find(|t| t.id == id) {
                    t.view = Some(view);
                } else {
                    ui.tabs.push(UiTab { id, view: Some(view) });
                }
            }
        });
        {
            let mut snap = sh.snap.lock().unwrap();
            if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == id) {
                t.sleeping = false; t.last_active = now();
            }
        }
        log("SLEEP", format!("tab {id} woken"));
        show_active();
    }
    fn resolve_input(sh: &Shared, input: &str) -> String {
        let input = input.trim();
        if let Some(mode) = input.strip_prefix("oxide://") {
            return ui_url(sh.cfg.port, mode.trim_matches('/'));
        }
        match classify_omnibox(input) {
            OmniboxIntent::Navigate(u) => u,
            OmniboxIntent::Search(q) => {
                let engine = sh.snap.lock().unwrap().settings.search_engine.clone();
                search_url(&engine, &q)
            }
        }
    }

    fn import_bookmarks(sh: &Shared, path_hint: &str) -> usize {
        // Chrome/Brave "Bookmarks" JSON and Firefox bookmarks HTML export.
        // Local files only; nothing leaves the device.
        let home = std::env::var("HOME").unwrap_or_default();
        let mut candidates: Vec<PathBuf> = Vec::new();
        if !path_hint.is_empty() { candidates.push(PathBuf::from(path_hint)); }
        for p in [
            ".config/google-chrome/Default/Bookmarks",
            ".config/chromium/Default/Bookmarks",
            ".config/BraveSoftware/Brave-Browser/Default/Bookmarks",
            ".mozilla/firefox/bookmarks.html",
        ] { candidates.push(PathBuf::from(&home).join(p)); }
        let mut found: Vec<Entry> = Vec::new();
        for cand in candidates {
            let Ok(text) = std::fs::read_to_string(&cand) else { continue };
            log("IMPORT", format!("reading {}", cand.display()));
            match oxide_core::import::parse_auto(&text) {
                Ok(parsed) => {
                    log("IMPORT", format!("parsed {:?} bookmarks={} skipped={}",
                        parsed.source, parsed.bookmarks.len(), parsed.skipped));
                    for b in parsed.bookmarks {
                        found.push(Entry { url: b.url, title: b.title,
                            ts: b.added_ms.map(|ms| (ms / 1000).max(0) as u64).unwrap_or_else(now) });
                    }
                }
                Err(e) => log("IMPORT", format!("parse failed {}: {e}", cand.display())),
            }
            if !found.is_empty() { break; }
        }
        let n = found.len();
        if n > 0 {
            let mut snap = sh.snap.lock().unwrap();
            for e in found {
                if !snap.bookmarks.iter().any(|b| b.url == e.url) {
                    snap.bookmarks.push(e);
                }
            }
            snap.notice = format!("Imported {n} bookmarks (local only).");
        } else {
            sh.snap.lock().unwrap().notice =
                "No Chrome/Brave/Firefox bookmarks file found on this device.".into();
        }
        persist(sh);
        n
    }

    // ---- Phase 2/3 features (core-backed, local files) ----
    thread_local! {
        static VAULT: RefCell<Option<Vault>> = const { RefCell::new(None) };
    }
    fn feat_path(sh: &Shared, name: &str) -> PathBuf { sh.cfg.profile.join(name) }
    fn load_containers(sh: &Shared) -> Containers {
        Containers::load(&feat_path(sh, "containers.json"))
            .unwrap_or_else(|_| Containers::with_defaults(now_ms()))
    }
    fn load_spaces(sh: &Shared) -> Spaces {
        let mut sp = Spaces::load(&feat_path(sh, "spaces.json")).unwrap_or_default();
        if sp.list().is_empty() {
            let _ = sp.create("Personal", "amber", "home");
            let _ = sp.create("Work", "sky", "briefcase");
        }
        sp
    }
    fn load_extensions(sh: &Shared) -> ExtensionRegistry {
        ExtensionRegistry::load(&feat_path(sh, "extensions.json")).unwrap_or_default()
    }
    /// Locate the bundled Getrix extension directory. Packaged
    /// builds ship `extensions/getrix/` next to the executable (Linux
    /// bundle/AppImage, Windows installer); dev runs find it at the
    /// repo root (cwd) or next to `ui/`. OXIDE_GETRIX_EXTENSION_DIR
    /// overrides everything (tests / custom layouts).
    fn bundled_getrix_dir(ui_dir: Option<&Path>) -> Option<PathBuf> {
        let mut candidates: Vec<PathBuf> = Vec::new();
        if let Ok(dir) = std::env::var("OXIDE_GETRIX_EXTENSION_DIR") {
            if !dir.is_empty() { candidates.push(PathBuf::from(dir)); }
        }
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() {
                candidates.push(dir.join(GETRIX_BUNDLED_REL_PATH));
                if let Some(parent) = dir.parent() {
                    candidates.push(parent.join(GETRIX_BUNDLED_REL_PATH));
                }
            }
        }
        if let Some(ui) = ui_dir {
            if let Some(parent) = ui.parent() {
                candidates.push(parent.join(GETRIX_BUNDLED_REL_PATH));
            }
            candidates.push(ui.join(GETRIX_BUNDLED_REL_PATH));
        }
        candidates.push(PathBuf::from(GETRIX_BUNDLED_REL_PATH));
        candidates.into_iter()
            .find(|c| c.join("manifest.json").is_file())
            .map(|c| std::fs::canonicalize(&c).unwrap_or(c))
    }
    fn extension_paths_map(profile: &Path)
        -> std::collections::HashMap<String, String> {
        std::fs::read_to_string(profile.join("extension-paths.json")).ok()
            .and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
    }
    fn save_extension_paths_map(profile: &Path,
        map: &std::collections::HashMap<String, String>) {
        let _ = std::fs::write(profile.join("extension-paths.json"),
            serde_json::to_string(map).unwrap_or_default());
    }
    /// First-run / every-run seeding of bundled Getrix: register it
    /// in the extension registry (so it shows in Extensions with its
    /// real permissions/risk) and record its unpacked path for
    /// --load-extension. The user's toggle is authoritative: the
    /// persisted setting decides `enabled`, seeding never flips a
    /// disabled Getrix back on, and a version bump migrates the
    /// choice instead of duplicating the record.
    fn seed_bundled_getrix(profile: &Path, ui_dir: &Path,
        setting: Option<&str>) -> bool {
        let Some(dir) = bundled_getrix_dir(Some(ui_dir)) else {
            log("EXT", "bundled Getrix not found (extensions/getrix missing); skipping".into());
            return false;
        };
        let manifest = match std::fs::read_to_string(dir.join("manifest.json"))
            .map_err(|e| e.to_string())
            .and_then(|text| parse_manifest(&text).map_err(|e| e.to_string())) {
            Ok(m) if is_getrix_name(&m.name) => m,
            Ok(m) => {
                log("EXT", format!("bundled dir manifest is {:?}, not Getrix; skipping", m.name));
                return false;
            }
            Err(e) => {
                log("EXT", format!("bundled Getrix manifest unreadable: {e}"));
                return false;
            }
        };
        let enabled = bundled_getrix_enabled(setting);
        let mut reg = ExtensionRegistry::load(&profile.join("extensions.json"))
            .unwrap_or_default();
        // Drop stale Getrix records (older bundled version) so the
        // list never shows duplicates after an upgrade.
        let stale: Vec<String> = reg.list().iter()
            .filter(|r| is_getrix_name(&r.manifest.name)
                && r.manifest.version != manifest.version)
            .map(|r| r.id.clone()).collect();
        for id in &stale { let _ = reg.remove(id); }
        let version = manifest.version.clone();
        match reg.install(manifest, now_ms()) {
            Ok(id) => {
                let _ = reg.set_enabled(&id, enabled);
                let _ = reg.save(&profile.join("extensions.json"));
                let mut map = extension_paths_map(profile);
                for stale_id in &stale { map.remove(stale_id); }
                map.insert(id, dir.display().to_string());
                save_extension_paths_map(profile, &map);
                log("EXT", format!(
                    "bundled Getrix v{version} seeded enabled={enabled} path={}",
                    dir.display()));
                true
            }
            Err(e) => {
                log("EXT", format!("bundled Getrix seed failed: {e}"));
                false
            }
        }
    }
    fn enabled_extension_paths() -> Vec<String> {
        // Command-line time: profile not known yet, use env/default path
        // recorded by the shell in OXIDE_PROFILE (set in run()).
        let profile = PathBuf::from(std::env::var("OXIDE_PROFILE")
            .unwrap_or_else(|_| "target/oxide-app-profile".into()));
        let reg = ExtensionRegistry::load(
            &profile.join("extensions.json")).unwrap_or_default();
        let map = extension_paths_map(&profile);
        let mut paths: Vec<String> = reg.list().iter().filter(|r| r.enabled)
            .filter_map(|r| map.get(&r.id).cloned())
            // Never hand Chromium a stale/missing unpacked path.
            .filter(|p| Path::new(p).join("manifest.json").is_file())
            .collect();
        // First run before seeding could persist (or a profile whose
        // registry was lost): bundled Getrix is default-ON, so load
        // it directly unless the user explicitly turned it off. If a
        // Getrix record exists its enabled flag already decided above.
        if reg.getrix_record().is_none() {
            let extra = extra_settings_from_profile(&profile);
            if bundled_getrix_enabled(
                extra.get(GETRIX_SETTING_KEY).map(|v| v.as_str())) {
                if let Some(dir) = bundled_getrix_dir(None) {
                    paths.push(dir.display().to_string());
                }
            }
        }
        paths.sort();
        paths.dedup();
        paths
    }

    // ---------------- uBlock default / Shield stand-down ---------------
    /// Web Store installs live in the CEF profile on disk
    /// (`<profile>/standard/Default/Extensions/<id>/`), unpacked ones
    /// in the core registry. Merge both signals; enabled state comes
    /// from Chromium's Secure Preferences when present.
    fn ublock_disk_state(profile: &Path) -> UblockState {
        let mut out = UblockState::default();
        for id in [UBLOCK_ORIGIN_LITE_ID, UBLOCK_ORIGIN_ID] {
            let installed = ["standard/Default/Extensions", "standard/Extensions"]
                .iter().any(|base| profile.join(base).join(id).is_dir());
            if !installed { continue; }
            out.installed = true;
            let pref_enabled = ["standard/Default/Secure Preferences",
                                  "standard/Secure Preferences"]
                .iter()
                .filter_map(|rel| std::fs::read_to_string(profile.join(rel)).ok())
                .filter_map(|text| secure_prefs_extension_enabled(&text, id))
                .next();
            // No pref entry = Chromium install default (enabled).
            out.enabled = out.enabled || pref_enabled.unwrap_or(true);
        }
        out
    }
    fn detect_ublock(profile: &Path, registry: &ExtensionRegistry) -> UblockState {
        let reg = registry.ublock_state();
        let disk = ublock_disk_state(profile);
        UblockState {
            installed: reg.installed || disk.installed,
            enabled: reg.enabled || disk.enabled,
        }
    }
    /// Swap the Shield engine in/out on a stand-down transition.
    /// Standing down frees the engine (empty placeholder); resuming
    /// rebuilds on a background thread and hot-swaps, then restarts
    /// the daily list update that was skipped while stood down.
    fn apply_shield_stand_down(sh: &Arc<Shared>, stand_down: bool) {
        sh.cfg.shield_stand_down.store(stand_down,
            std::sync::atomic::Ordering::Relaxed);
        sh.cfg.shield_cache.lock().unwrap().clear();
        if stand_down {
            *sh.cfg.shield.write().unwrap() = Arc::new(Shield::empty());
            *sh.cfg.shield_lists.write().unwrap() = 0;
            sh.snap.lock().unwrap().shield_update_status =
                "stand-down: uBlock active".into();
            log("SHIELD", "stand-down: engine freed, uBlock is the blocker".into());
        } else {
            sh.snap.lock().unwrap().shield_update_status = "resuming".into();
            log("SHIELD", "resuming: rebuilding engine in background".into());
            let sh2 = sh.clone();
            std::thread::spawn(move || {
                let (shield, lists) = load_shield(&sh2.cfg.profile);
                if sh2.cfg.shield_stand_down.load(
                    std::sync::atomic::Ordering::Relaxed) {
                    return; // stood down again while building
                }
                *sh2.cfg.shield.write().unwrap() = shield;
                *sh2.cfg.shield_lists.write().unwrap() = lists;
                sh2.cfg.shield_cache.lock().unwrap().clear();
                sh2.snap.lock().unwrap().shield_update_status =
                    if lists > 0 { "fresh".into() } else { "builtin".into() };
                log("SHIELD", format!("resumed: engine rebuilt lists={lists}"));
                spawn_filter_update(sh2);
            });
        }
    }
    /// Re-detect uBlock, update snapshot, apply stand-down transitions.
    /// Returns the detected state.
    fn refresh_ublock(sh: &Arc<Shared>) -> UblockState {
        let state = detect_ublock(&sh.cfg.profile, &load_extensions(sh));
        let transition = {
            let mut snap = sh.snap.lock().unwrap();
            snap.ublock_installed = state.installed;
            snap.ublock_enabled = state.enabled;
            let want = shield_stand_down(ublock_choice(&snap), state);
            if want != snap.shield_stand_down {
                snap.shield_stand_down = want;
                Some(want)
            } else { None }
        };
        if let Some(want) = transition {
            log("EXT", format!("uBlock installed={} enabled={} stand_down={want}",
                state.installed, state.enabled));
            apply_shield_stand_down(sh, want);
        }
        state
    }
    /// Queue the uBlock install: open the Web Store page in the Chrome
    /// host window. There is no silent install; the user clicks
    /// "Add to Oxide" (relabelled store button). Marks queued so first-run
    /// happens once. `explicit` (settings toggle) ignores the
    /// OXIDE_NO_UBLOCK_QUEUE escape hatch and re-opens even if queued.

    // ---- In-tab Web Store install (Brave parity, docs/BRAVE-WEBSTORE-CEF.md)
    fn webstore_staging_dir(sh: &Shared) -> PathBuf {
        sh.cfg.profile.join("webstore-staging")
    }
    /// Step 1: download the signed CRX from Google's update service,
    /// read its manifest, and raise the Oxide permission prompt.
    /// Nothing installs until the user confirms in Oxide UI.
    fn start_webstore_install(sh: &Arc<Shared>, id: &str) {
        let Some(url) = crx_download_url(id) else {
            sh.snap.lock().unwrap().notice = "Not a valid extension id.".into();
            return;
        };
        if load_extensions(sh).get(id).is_some() {
            sh.snap.lock().unwrap().notice =
                "Already installed in Oxide — manage it in Extensions.".into();
            return;
        }
        sh.snap.lock().unwrap().notice =
            "Downloading extension package from Google…".into();
        let sh2 = sh.clone();
        let id = id.to_string();
        std::thread::spawn(move || {
            let dir = webstore_staging_dir(&sh2);
            let _ = std::fs::create_dir_all(&dir);
            let dest = dir.join(format!("{id}.crx"));
            // curl like filter-list fetch; size-capped, no cookies.
            let ok = std::process::Command::new("curl")
                .args(["-fsSL", "--max-time", "120", "--max-filesize", "67108864",
                       "-o"]).arg(&dest).arg(&url)
                .status().map(|st| st.success()).unwrap_or(false);
            let fail = |sh: &Shared, msg: String| {
                sh.snap.lock().unwrap().notice = msg;
            };
            if !ok {
                fail(&sh2, "Extension download failed — check connection and retry.".into());
                return;
            }
            let bytes = match std::fs::read(&dest) {
                Ok(b) if b.len() <= 64 * 1024 * 1024 => b,
                _ => { fail(&sh2, "Extension package unreadable or too large.".into()); return; }
            };
            let manifest = match crx_manifest_json(&bytes)
                .and_then(|t| parse_manifest(&t)) {
                Ok(mut m) => {
                    m.name = crx_resolve_localized(&bytes,
                        m.default_locale.as_deref(), &m.name);
                    m.description = crx_resolve_localized(&bytes,
                        m.default_locale.as_deref(), &m.description);
                    m
                }
                Err(e) => {
                    let _ = std::fs::remove_file(&dest);
                    fail(&sh2, format!(
                        "Cannot install this item in Oxide ({e}). Themes and Manifest V2 extensions are not supported."));
                    return;
                }
            };
            // Persist the parsed manifest for the confirm step.
            let _ = std::fs::write(dir.join(format!("{id}.json")),
                serde_json::json!({"name": manifest.name, "version": manifest.version,
                    "description": manifest.description,
                    "permissions": manifest.permissions,
                    "hostPermissions": manifest.host_permissions}).to_string());
            let perms: Vec<String> = permission_summary(&manifest).iter()
                .map(|l| format!("\"{}\"", esc(l))).collect();
            let icon = crx_icon_data_uri(&bytes).unwrap_or_default();
            sh2.snap.lock().unwrap().pending_ext_json = format!(
                "{{\"id\":\"{}\",\"name\":\"{}\",\"version\":\"{}\",\"description\":\"{}\",\"risk\":\"{}\",\"permissions\":[{}],\"icon\":\"{}\"}}",
                esc(&id), esc(&manifest.name), esc(&manifest.version),
                esc(&manifest.description), overall_risk(&manifest).label(),
                perms.join(","), esc(&icon));
            log("EXT", format!("webstore prompt id={id} name={:?} v{}",
                manifest.name, manifest.version));
        });
    }
    /// Step 2 (user confirmed): register the CRX as a Chromium
    /// external extension in the global profile. Chromium verifies
    /// the signature, unpacks, persists across restart and applies
    /// Google updates — the same end state as Brave's store install.
    /// External extensions load at startup, so restart finishes it.
    fn confirm_webstore_install(sh: &Arc<Shared>, id: &str) {
        sh.snap.lock().unwrap().pending_ext_json = String::new();
        if !is_valid_extension_id(id) { return; }
        let dir = webstore_staging_dir(sh);
        let staged = dir.join(format!("{id}.crx"));
        let meta: serde_json::Value = std::fs::read_to_string(dir.join(format!("{id}.json")))
            .ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
        let version = meta["version"].as_str().unwrap_or("").to_string();
        if !staged.is_file() || version.is_empty() {
            sh.snap.lock().unwrap().notice =
                "Install package expired — click Add to Oxide again.".into();
            return;
        }
        // Keep the CRX beside the profile; the descriptor points at it.
        let keep_dir = sh.cfg.profile.join("webstore-crx");
        let _ = std::fs::create_dir_all(&keep_dir);
        let keep = keep_dir.join(format!("{id}.crx"));
        if std::fs::rename(&staged, &keep).is_err()
            && std::fs::copy(&staged, &keep).is_err() {
            sh.snap.lock().unwrap().notice = "Could not store extension package.".into();
            return;
        }
        let ext_dir = sh.cfg.profile.join("standard/Default/External Extensions");
        let _ = std::fs::create_dir_all(&ext_dir);
        let keep_abs = std::fs::canonicalize(&keep).unwrap_or(keep);
        let _ = std::fs::write(ext_dir.join(format!("{id}.json")),
            external_extension_json(&keep_abs.display().to_string(), &version));
        // Registry record under the real store id (Extensions UI,
        // uBlock detection, Shield stand-down all key off this).
        if let Ok(bytes) = std::fs::read(&keep_abs) {
            if let Ok(mut m) = crx_manifest_json(&bytes).and_then(|t| parse_manifest(&t)) {
                m.name = crx_resolve_localized(&bytes, m.default_locale.as_deref(), &m.name);
                m.description = crx_resolve_localized(&bytes,
                    m.default_locale.as_deref(), &m.description);
                let mut reg = load_extensions(sh);
                let _ = reg.install_with_id(id, m, now_ms());
                let _ = reg.save(&feat_path(sh, "extensions.json"));
            }
        }
        let _ = std::fs::remove_file(dir.join(format!("{id}.json")));
        log("EXT", format!("webstore installed id={id} v{version} (loads on restart)"));
        sh.snap.lock().unwrap().notice = format!(
            "{} added to Oxide — restart Oxide to finish installing. It will keep itself updated from the store.",
            meta["name"].as_str().unwrap_or("Extension"));
        refresh_ublock(sh);
        refresh_features(sh);
    }
    fn remove_webstore_extension(sh: &Arc<Shared>, id: &str) {
        if !is_valid_extension_id(id) { return; }
        let _ = std::fs::remove_file(sh.cfg.profile
            .join(format!("standard/Default/External Extensions/{id}.json")));
        let _ = std::fs::remove_file(sh.cfg.profile.join(format!("webstore-crx/{id}.crx")));
        let mut reg = load_extensions(sh);
        let _ = reg.remove(id);
        let _ = reg.save(&feat_path(sh, "extensions.json"));
        sh.snap.lock().unwrap().notice =
            "Extension removed from Oxide — restart to finish removal.".into();
        refresh_ublock(sh);
        refresh_features(sh);
    }
    fn queue_ublock_install(sh: &Arc<Shared>, explicit: bool) {
        if sh.snap.lock().unwrap().ublock_installed { return; }
        if !explicit && std::env::var("OXIDE_NO_UBLOCK_QUEUE")
            .map(|v| v == "1").unwrap_or(false) {
            log("EXT", "uBlock queue suppressed by OXIDE_NO_UBLOCK_QUEUE".into());
            return; // not marked queued: a later real run still queues
        }
        {
            let mut snap = sh.snap.lock().unwrap();
            snap.ublock_queued = true;
            snap.notice = "uBlock Origin Lite is on by default — click \
                \u{201c}Add to Oxide\u{201d} in the store tab to finish \
                installing. Shield stands down once it is active; turn \
                uBlock off in Settings to opt out.".into();
        }
        persist(sh);
        if sh.cfg.test_mode {
            // Never open an external store from automated tests.
            log("EXT", format!("uBlock install queued (test mode, store not opened) {UBLOCK_WEBSTORE_URL}"));
            return;
        }
        log("EXT", format!("queueing uBlock install in Oxide tab {UBLOCK_WEBSTORE_URL}"));
        post_action(Action { name: "newTabUrl".into(), tab: 0,
            input: UBLOCK_WEBSTORE_URL.into(), kind: String::new(),
            key: String::new(), value: String::new() });
    }
    fn maybe_queue_ublock_first_run(sh: &Arc<Shared>) {
        let state = refresh_ublock(sh);
        let (onboarded, choice, queued) = {
            let snap = sh.snap.lock().unwrap();
            (snap.onboarded, ublock_choice(&snap), snap.ublock_queued)
        };
        if onboarded && should_queue_ublock_install(choice, state, queued) {
            queue_ublock_install(sh, false);
        }
    }

    // ---------------- Burn cookies/cache (CEF request contexts) --------
    static BURN_PENDING: std::sync::atomic::AtomicUsize =
        std::sync::atomic::AtomicUsize::new(0);
    static BURN_DELETED: std::sync::atomic::AtomicI64 =
        std::sync::atomic::AtomicI64::new(0);
    static BURN_SUMMARY: Mutex<String> = Mutex::new(String::new());
    fn burn_part_done(label: &str, deleted: Option<i64>) {
        if let Some(n) = deleted {
            if n > 0 {
                BURN_DELETED.fetch_add(n, std::sync::atomic::Ordering::Relaxed);
            }
        }
        let left = BURN_PENDING.fetch_sub(1,
            std::sync::atomic::Ordering::Relaxed) - 1;
        log("BURN", format!("{label} done deleted={deleted:?} pending={left}"));
        if left == 0 {
            let summary = BURN_SUMMARY.lock().unwrap().clone();
            let deleted = BURN_DELETED.load(std::sync::atomic::Ordering::Relaxed);
            // Honest limit: CEF cookie/cache APIs do not clear site
            // storage (localStorage/IndexedDB/service workers).
            shared().snap.lock().unwrap().notice = format!(
                "{summary} Cookies deleted: {deleted}. Site storage \
                 (localStorage/IndexedDB/service workers) is not cleared \
                 by CEF's cookie/cache APIs.");
        }
    }
    wrap_completion_callback! {
        struct BurnCacheDone { label: String }
        impl CompletionCallback {
            fn on_complete(&self) { burn_part_done(&self.label, None); }
        }
    }
    wrap_delete_cookies_callback! {
        struct BurnCookiesDone { label: String }
        impl DeleteCookiesCallback {
            fn on_complete(&self, num_deleted: std::os::raw::c_int) {
                burn_part_done(&self.label, Some(num_deleted as i64));
            }
        }
    }
    /// Clear cookies and/or HTTP cache in every request context we can
    /// reach: global (standard tabs + extensions), private (in-memory),
    /// and each container. Containers never opened this session have
    /// no live context; create them and retry once after init, then
    /// report any still missing instead of claiming a full wipe.
    fn burn_contexts(sh: &Arc<Shared>, cookies: bool, cache: bool,
                     summary: String, retry: bool) {
        if BURN_PENDING.load(std::sync::atomic::Ordering::Relaxed) > 0 {
            sh.snap.lock().unwrap().notice =
                "A Burn is already in progress.".into();
            return;
        }
        let container_ids: Vec<u64> = load_containers(sh).list()
            .iter().map(|c| c.id as u64).collect();
        let (mut contexts, missing): (Vec<(String, RequestContext)>, Vec<u64>) =
            UI.with(|ui| {
                let ui = ui.borrow();
                let mut v: Vec<(String, RequestContext)> = Vec::new();
                if let Some(g) = request_context_get_global_context() {
                    v.push(("global".into(), g));
                }
                if let Some(p) = &ui.priv_ctx {
                    v.push(("private".into(), p.clone()));
                }
                let mut missing = Vec::new();
                for cid in &container_ids {
                    match ui.container_ctx.get(cid) {
                        Some(ctx) => v.push((format!("container:{cid}"), ctx.clone())),
                        None => missing.push(*cid),
                    }
                }
                (v, missing)
            });
        if !missing.is_empty() && !retry {
            for cid in &missing { ensure_container_ctx(*cid); }
            log("BURN", format!("containers {missing:?} not open; creating contexts, retrying once"));
            let value = [cookies.then_some("cookies"), cache.then_some("cache")]
                .into_iter().flatten().collect::<Vec<_>>().join(",");
            std::thread::spawn(move || {
                std::thread::sleep(std::time::Duration::from_millis(800));
                post_action(Action { name: "burnRetry".into(), tab: 0,
                    input: summary, kind: String::new(),
                    key: String::new(), value });
            });
            sh.snap.lock().unwrap().notice =
                "Burning cookies/cache (opening container contexts)\u{2026}".into();
            return;
        }
        let mut summary = summary;
        if !missing.is_empty() {
            summary += &format!(
                " Containers {missing:?} could not be opened and were NOT cleared.");
        }
        let labels: Vec<String> = contexts.iter().map(|(l, _)| l.clone()).collect();
        let parts = contexts.len() * (cookies as usize + cache as usize);
        if parts == 0 {
            sh.snap.lock().unwrap().notice = summary;
            return;
        }
        BURN_DELETED.store(0, std::sync::atomic::Ordering::Relaxed);
        *BURN_SUMMARY.lock().unwrap() = summary;
        BURN_PENDING.store(parts, std::sync::atomic::Ordering::Relaxed);
        sh.snap.lock().unwrap().notice = format!(
            "Burning {} across {} contexts ({})\u{2026}",
            [cookies.then_some("cookies"), cache.then_some("cache")]
                .into_iter().flatten().collect::<Vec<_>>().join(" + "),
            contexts.len(), labels.join(", "));
        for (label, ctx) in contexts.iter_mut() {
            if cache {
                let mut cb = BurnCacheDone::new(format!("{label} cache"));
                ctx.clear_http_cache(Some(&mut cb));
            }
            if cookies {
                match ctx.cookie_manager(None) {
                    Some(cm) => {
                        let mut cb = BurnCookiesDone::new(format!("{label} cookies"));
                        // Empty url + empty name deletes all cookies.
                        if cm.delete_cookies(None, None, Some(&mut cb)) == 0 {
                            burn_part_done(&format!("{label} cookies (refused)"), None);
                        }
                    }
                    None => burn_part_done(&format!("{label} cookies (no manager)"), None),
                }
            }
        }
    }

    /// Developer mode (Chrome parity): gates Load unpacked / Pack /
    /// Update. Persisted as the `developerMode` extra setting.
    fn developer_mode(sh: &Shared) -> bool {
        sh.snap.lock().unwrap().settings.extra.get("developerMode")
            .map(|v| v == "true").unwrap_or(false)
    }
    fn collect_extension_files(dir: &Path, base: &Path,
        out: &mut Vec<(String, Vec<u8>)>) -> Result<(), String> {
        for entry in std::fs::read_dir(dir).map_err(|e| e.to_string())? {
            let entry = entry.map_err(|e| e.to_string())?;
            let path = entry.path();
            let name = entry.file_name().to_string_lossy().to_string();
            if name.starts_with('.') || name == "node_modules" { continue; }
            let ft = entry.file_type().map_err(|e| e.to_string())?;
            if ft.is_symlink() { continue; }
            if ft.is_dir() { collect_extension_files(&path, base, out)?; }
            else if ft.is_file() {
                let rel = path.strip_prefix(base).map_err(|e| e.to_string())?
                    .display().to_string().replace('\\', "/");
                out.push((rel, std::fs::read(&path).map_err(|e| e.to_string())?));
            }
            if out.len() > 4096 { return Err("too many files".into()); }
        }
        Ok(())
    }
    /// Load a packed extension file: .zip extracted under the profile
    /// (then loaded unpacked from there), .crx registered as a
    /// Chromium external extension (signature verified by Chromium).
    fn install_packed_extension(sh: &Arc<Shared>, path: &Path) -> Result<String, String> {
        let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
        if bytes.len() > 128 * 1024 * 1024 { return Err("package too large".into()); }
        let ext = path.extension().and_then(|e| e.to_str())
            .unwrap_or("").to_ascii_lowercase();
        if ext == "crx" {
            let mut manifest = crx_manifest_json(&bytes)
                .and_then(|t| parse_manifest(&t)).map_err(|e| e.to_string())?;
            manifest.name = crx_resolve_localized(&bytes,
                manifest.default_locale.as_deref(), &manifest.name);
            // Id from name+version (registry id); Chromium derives the
            // real id from the CRX key when it installs on restart.
            let mut reg = load_extensions(sh);
            let id = reg.install(manifest.clone(), now_ms())
                .map_err(|e| e.to_string())?;
            let keep_dir = sh.cfg.profile.join("packed-crx");
            let _ = std::fs::create_dir_all(&keep_dir);
            let keep = keep_dir.join(format!("{id}.crx"));
            std::fs::write(&keep, &bytes).map_err(|e| e.to_string())?;
            let ext_dir = sh.cfg.profile.join("standard/Default/External Extensions");
            let _ = std::fs::create_dir_all(&ext_dir);
            let keep_abs = std::fs::canonicalize(&keep).unwrap_or(keep);
            let _ = std::fs::write(ext_dir.join(format!("{id}.json")),
                external_extension_json(&keep_abs.display().to_string(),
                    &manifest.version));
            let _ = reg.save(&feat_path(sh, "extensions.json"));
            return Ok(format!("{} {} packed extension added — restart Oxide to load it. Chromium verifies its signature.", manifest.name, manifest.version));
        }
        if ext != "zip" { return Err("choose an unpacked folder, a .zip, or a .crx file".into()); }
        let entries = zip_extract_all(&bytes).map_err(|e| e.to_string())?;
        // Allow one wrapping folder (common for zipped extensions).
        let prefix = if entries.iter().any(|(n, _)| n == "manifest.json") {
            String::new()
        } else {
            let first = entries.first().map(|(n, _)| n.clone()).unwrap_or_default();
            let dir = first.split('/').next().unwrap_or("").to_string();
            if dir.is_empty()
                || !entries.iter().any(|(n, _)| *n == format!("{dir}/manifest.json")) {
                return Err("no manifest.json in archive".into());
            }
            format!("{dir}/")
        };
        let manifest_text = entries.iter()
            .find(|(n, _)| *n == format!("{prefix}manifest.json"))
            .map(|(_, d)| String::from_utf8_lossy(d).to_string())
            .ok_or("no manifest.json in archive")?;
        let manifest = parse_manifest(&manifest_text).map_err(|e| e.to_string())?;
        let mut reg = load_extensions(sh);
        let id = reg.install(manifest.clone(), now_ms()).map_err(|e| e.to_string())?;
        let dest = sh.cfg.profile.join("packed-extensions").join(&id);
        let _ = std::fs::remove_dir_all(&dest);
        for (name, data) in &entries {
            let Some(rel) = name.strip_prefix(&prefix) else { continue };
            if rel.is_empty() { continue; }
            let target = dest.join(rel);
            if let Some(parent) = target.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            std::fs::write(&target, data).map_err(|e| e.to_string())?;
        }
        let mut map = extension_paths_map(&sh.cfg.profile);
        map.insert(id, dest.display().to_string());
        save_extension_paths_map(&sh.cfg.profile, &map);
        let _ = reg.save(&feat_path(sh, "extensions.json"));
        Ok(format!("{} {} loaded from packed .zip — restart Oxide to load it.", manifest.name, manifest.version))
    }
    /// Icon from one unpacked directory (manifest-declared
    /// candidates first, conventional locations after).
    fn extension_dir_icon(dir: &Path) -> String {
        std::fs::read_to_string(dir.join("manifest.json")).ok()
            .and_then(|text| extension_icon_data_uri(dir, &text))
            .unwrap_or_default()
    }
    /// Icon from a kept CRX package file.
    fn extension_crx_icon(path: &Path) -> String {
        std::fs::read(path).ok()
            .filter(|b| b.len() <= 64 * 1024 * 1024)
            .and_then(|bytes| crx_icon_data_uri(&bytes))
            .unwrap_or_default()
    }
    /// Web Store icon fetch fallback: a registry record with a real
    /// store id but no local package/profile copy (installed via the
    /// old Chrome host, profile pruned, descriptor-only) would
    /// otherwise show a letter tile forever. Download the signed
    /// CRX once from Google's update service into `webstore-crx/`
    /// (the same package the install pipeline keeps; Chromium still
    /// verifies it if it ever installs from there), then refresh so
    /// the real icon appears. Once per id per 10 minutes, never in
    /// test mode, `OXIDE_NO_EXTENSION_ICON_FETCH=1` opts out.
    fn fetch_webstore_icon(sh: &Arc<Shared>, id: &str) {
        if sh.cfg.test_mode
            || std::env::var("OXIDE_NO_EXTENSION_ICON_FETCH")
                .map(|v| v == "1").unwrap_or(false)
        {
            return;
        }
        static ATTEMPTED: OnceLock<Mutex<std::collections::HashMap<String,
            std::time::Instant>>> = OnceLock::new();
        let attempted = ATTEMPTED.get_or_init(Default::default);
        {
            let mut map = attempted.lock().unwrap();
            if map.get(id).map(|t| t.elapsed() < std::time::Duration::from_secs(600))
                .unwrap_or(false)
            {
                return;
            }
            map.insert(id.to_string(), std::time::Instant::now());
        }
        let Some(url) = crx_download_url(id) else { return };
        let sh2 = sh.clone();
        let id = id.to_string();
        std::thread::spawn(move || {
            let dir = sh2.cfg.profile.join("webstore-crx");
            let _ = std::fs::create_dir_all(&dir);
            let tmp = dir.join(format!("{id}.crx.icon-tmp"));
            let ok = std::process::Command::new("curl")
                .args(["-fsSL", "--max-time", "120",
                       "--max-filesize", "67108864", "-o"])
                .arg(&tmp).arg(&url)
                .status().map(|st| st.success()).unwrap_or(false);
            let usable = ok && std::fs::read(&tmp)
                .map(|b| crx_icon_data_uri(&b).is_some()).unwrap_or(false);
            if usable {
                let dest = dir.join(format!("{id}.crx"));
                if !dest.is_file() {
                    let _ = std::fs::rename(&tmp, &dest)
                        .or_else(|_| std::fs::copy(&tmp, &dest).map(|_| ()));
                }
                log("EXT", format!("webstore icon fetched id={id}"));
                refresh_features(&sh2);
            } else {
                log("EXT", format!("webstore icon fetch failed id={id}"));
            }
            let _ = std::fs::remove_file(&tmp);
        });
    }
    fn extension_icon(sh: &Arc<Shared>, id: &str, name: &str, version: &str)
        -> String
    {
        // Positive results cached briefly (icon files can change on
        // update/reload); empty results are NEVER cached — the old
        // cache stored the letter-tile outcome forever, so an icon
        // that arrived later in the same session never appeared.
        static CACHE: OnceLock<Mutex<std::collections::HashMap<String,
            (String, std::time::Instant)>>> = OnceLock::new();
        let key = format!("{}|{id}@{version}", sh.cfg.profile.display());
        let cache = CACHE.get_or_init(Default::default);
        if let Some((hit, at)) = cache.lock().unwrap().get(&key) {
            if at.elapsed() < std::time::Duration::from_secs(60) {
                return hit.clone();
            }
        }
        let profile = &sh.cfg.profile;
        let mut uri = String::new();
        // 1. Recorded unpacked/bundled path (dir or package file).
        let paths = extension_paths_map(profile);
        if let Some(path) = paths.get(id) {
            let path = Path::new(path);
            uri = if path.is_dir() {
                extension_dir_icon(path)
            } else {
                extension_crx_icon(path)
            };
        }
        // 2. Bundled Getrix, even if the paths map was lost.
        if uri.is_empty() && is_getrix_name(name) {
            if let Some(dir) = bundled_getrix_dir(None) {
                uri = extension_dir_icon(&dir);
            }
        }
        // 3. Packed .zip extraction kept under the profile.
        if uri.is_empty() {
            uri = extension_dir_icon(&profile.join("packed-extensions").join(id));
        }
        // 4. Kept packages: Web Store CRX, packed CRX, staging CRX.
        if uri.is_empty() {
            for rel in [format!("webstore-crx/{id}.crx"),
                        format!("packed-crx/{id}.crx"),
                        format!("webstore-staging/{id}.crx")] {
                uri = extension_crx_icon(&profile.join(rel));
                if !uri.is_empty() { break; }
            }
        }
        // 5. External-extension descriptor pointing at a CRX on disk.
        if uri.is_empty() {
            for base in ["standard/Default/External Extensions",
                         "Default/External Extensions"] {
                let desc = profile.join(base).join(format!("{id}.json"));
                let Some(text) = std::fs::read_to_string(&desc).ok() else {
                    continue;
                };
                let Ok(v) = serde_json::from_str::<serde_json::Value>(&text)
                else { continue };
                if let Some(crx) = v.get("external_crx").and_then(|c| c.as_str()) {
                    uri = extension_crx_icon(Path::new(crx));
                    if !uri.is_empty() { break; }
                }
            }
        }
        // 6. Chromium's unpacked profile copy, every layout Oxide
        //    has used; version subdirs newest first, manifest at the
        //    id root accepted too.
        if uri.is_empty() && is_valid_extension_id(id) {
            for base in ["standard/Default/Extensions", "standard/Extensions",
                         "Default/Extensions", "Extensions"] {
                let root = profile.join(base).join(id);
                uri = extension_dir_icon(&root);
                if !uri.is_empty() { break; }
                let Ok(entries) = std::fs::read_dir(&root) else { continue };
                let mut dirs: Vec<PathBuf> = entries.flatten()
                    .map(|e| e.path()).filter(|p| p.is_dir()).collect();
                dirs.sort();
                for dir in dirs.iter().rev() {
                    uri = extension_dir_icon(dir);
                    if !uri.is_empty() { break; }
                }
                if !uri.is_empty() { break; }
            }
        }
        // 7. Nothing local: fetch the Web Store package for its icon
        //    (async; the next refresh shows the real icon).
        if uri.is_empty() && is_valid_extension_id(id) {
            fetch_webstore_icon(sh, id);
        }
        if !uri.is_empty() {
            cache.lock().unwrap()
                .insert(key, (uri.clone(), std::time::Instant::now()));
        }
        uri
    }
    fn refresh_features(sh: &Arc<Shared>) {
        let containers = load_containers(sh);
        let mut spaces = load_spaces(sh);
        let extensions = load_extensions(sh);
        let vault_path = feat_path(sh, "vault.json");
        let (vault_exists, vault_unlocked, vault_items) = VAULT.with(|v| {
            let v = v.borrow();
            match v.as_ref() {
                Some(vault) if vault.is_unlocked() => {
                    let items = vault.list_masked().unwrap_or_default().iter().map(|i|
                        format!("{{\"id\":{},\"title\":\"{}\",\"kind\":\"{}\",\"subtitle\":\"{}\"}}",
                            i.id, esc(&i.title), i.kind, esc(&i.subtitle)))
                        .collect::<Vec<_>>().join(",");
                    (true, true, items)
                }
                _ => (vault_path.exists(), false, String::new()),
            }
        });
        let mut snap = sh.snap.lock().unwrap();
        snap.containers_json = format!("[{}]", containers.list().iter().map(|c|
            format!("{{\"id\":{},\"name\":\"{}\",\"color\":\"{}\",\"icon\":\"{}\"}}",
                c.id, esc(&c.name), esc(&c.color), esc(&c.icon)))
            .collect::<Vec<_>>().join(","));
        snap.spaces_json = format!("[{}]", spaces.list().iter().map(|sp|
            format!("{{\"id\":{},\"name\":\"{}\",\"color\":\"{}\",\"icon\":\"{}\"}}",
                sp.id, esc(&sp.name), esc(&sp.color), esc(&sp.icon)))
            .collect::<Vec<_>>().join(","));
        snap.active_space = spaces.active().map(|sp| sp.id).unwrap_or(0);
        // Migration: tabs from before Spaces owned their tabs are
        // unassigned (or point at a deleted Space); claim them for the
        // first Space and persist below, so they stop showing in
        // every Space. Private tabs are claimed in memory only.
        let known_spaces: Vec<u64> = spaces.list().iter().map(|sp| sp.id).collect();
        let reconciled_tabs = reconcile_snap_tab_spaces(&mut snap, &known_spaces);
        // Heal a legacy state where the active Space is empty and the
        // tab on screen belongs to another Space (all tabs used to
        // show everywhere): follow the visible tab. Handlers that
        // create/switch Spaces open/activate a tab there before
        // refreshing, so this never fights a real switch.
        let mut healed_space = 0u64;
        if snap.active_space != 0
            && !snap.tabs.iter().any(|t| t.space_id == snap.active_space) {
            if let Some(space) = snap.tabs.iter()
                .find(|t| t.id == snap.active).map(|t| t.space_id)
                .filter(|s| *s != 0 && known_spaces.contains(s)) {
                snap.active_space = space;
                healed_space = space;
            }
        }
        let ext_icons: std::collections::HashMap<String, String> = extensions
            .list().iter()
            .map(|r| (r.id.clone(), extension_icon(sh, &r.id, &r.manifest.name, &r.manifest.version)))
            .collect();
        snap.extensions_json = format!("[{}]", extensions.list().iter().map(|r|
            format!("{{\"id\":\"{}\",\"name\":\"{}\",\"version\":\"{}\",\"enabled\":{},\"description\":\"{}\",\"permissions\":[{}],\"hostPermissions\":[{}],\"siteAccess\":\"{}\",\"sitePatterns\":[{}],\"risk\":\"{}\",\"source\":\"{}\",\"bundled\":{},\"icon\":\"{}\"}}",
                esc(&r.id), esc(&r.manifest.name), esc(&r.manifest.version), r.enabled,
                esc(&r.manifest.description),
                r.manifest.permissions.iter().map(|p| format!("\"{}\"", esc(p)))
                    .collect::<Vec<_>>().join(","),
                r.manifest.host_permissions.iter().chain(&r.manifest.content_script_matches)
                    .map(|p| format!("\"{}\"", esc(p)))
                    .collect::<Vec<_>>().join(","),
                match &r.site_access { SiteAccess::OnAllSites => "all",
                    SiteAccess::OnClick => "click",
                    SiteAccess::OnSpecificSites(_) => "specific" },
                match &r.site_access { SiteAccess::OnSpecificSites(p) => p.iter()
                    .map(|x| format!("\"{}\"", esc(x))).collect::<Vec<_>>().join(","),
                    _ => String::new() },
                oxide_core::extensions::overall_risk(&r.manifest).label(),
                if is_getrix_name(&r.manifest.name) { "bundled" } else if is_valid_extension_id(&r.id) { "webstore" } else { "unpacked" },
                is_getrix_name(&r.manifest.name),
                esc(ext_icons.get(&r.id).map(|u| u.as_str()).unwrap_or(""))))
            .collect::<Vec<_>>().join(","));
        // Vault autofill availability for active tab (no secrets).
        let active_url = snap.tabs.iter().find(|t| t.id == snap.active)
            .map(|t| t.url.clone()).unwrap_or_default();
        let autofill = VAULT.with(|v| {
            let v = v.borrow();
            match v.as_ref() {
                Some(vault) if vault.is_unlocked() => {
                    let c = vault.autofill_candidates(&active_url).unwrap_or_default();
                    format!("{{\"available\":{},\"count\":{},\"site\":\"{}\",\"status\":\"{}\"}}",
                        !c.is_empty(), c.len(), esc(&host_of(&active_url)),
                        if c.is_empty() { "No saved login for this site" }
                        else { "Saved login ready" })
                }
                _ => "{\"available\":false,\"count\":0,\"status\":\"Vault locked\"}".into(),
            }
        });
        snap.vault_json = format!(
            "{{\"exists\":{},\"unlocked\":{},\"items\":[{}],\"autofill\":{}}}",
            vault_exists, vault_unlocked, vault_items, autofill);
        // Per-list Shield rows.
        let disabled: Vec<String> = snap.settings.extra.get("disabledFilterLists")
            .map(|v| v.split(',').map(str::to_string).collect()).unwrap_or_default();
        let sel = ListSelection::from_disabled(disabled.iter());
        let manifest = read_manifest(&sh.cfg.profile.join("filter-lists"));
        snap.shield_lists_json = format!("[{}]", sel.rows().iter().map(|(e, en)|
            format!("{{\"id\":\"{}\",\"name\":\"{}\",\"enabled\":{},\"updatedMs\":{}}}",
                e.file, e.file.trim_end_matches(".txt").replace('_', " "), en,
                manifest.fetched_ms(e.file).unwrap_or(0)))
            .collect::<Vec<_>>().join(","));
        // Bergamot packs on disk.
        let bdir = sh.cfg.profile.join("bergamot");
        let mut packs = Vec::new();
        for pair in ["es-en","en-es","fr-en","en-fr","de-en","en-de","pt-en","en-pt","it-en","en-it"] {
            let pack_path = bdir.join(pair).join("pack.json");
            let installed = pack_path.exists();
            let version = std::fs::read_to_string(&pack_path).ok()
                .and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok())
                .and_then(|v| v.get("version").and_then(|x| x.as_str())
                    .map(str::to_string)).unwrap_or_default();
            packs.push(format!(
                "{{\"id\":\"{pair}\",\"pair\":\"{pair}\",\"name\":\"{}\",\"status\":\"{}\",\"version\":\"{}\"}}",
                pair.replace('-', " → "),
                if installed { "installed" } else { "available" },
                esc(&version)));
        }
        let engine = bdir.join("engine/bergamot-translator.wasm").exists();
        snap.bergamot_json = format!(
            "{{\"status\":\"{}\",\"packs\":[{}]}}",
            if engine { "engine installed" } else { "engine downloads with first pack" },
            packs.join(","));
        if snap.default_browser_json.is_empty() {
            snap.default_browser_json = default_browser_json();
        }
        if snap.sync_json.is_empty() {
            snap.sync_json = "{\"phraseSet\":false}".into();
        }
        drop(snap);
        if reconciled_tabs > 0 {
            log("SPACES", format!("claimed {reconciled_tabs} tab(s) for the first space"));
            persist(sh);
        }
        if healed_space != 0 && spaces.set_active(healed_space).is_ok() {
            let _ = spaces.save(&feat_path(sh, "spaces.json"));
        }
        // Extension changes can flip uBlock/Shield stand-down.
        refresh_ublock(sh);
    }
    fn ensure_container_ctx(cid: u64) {
        let exists = UI.with(|ui| ui.borrow().container_ctx.contains_key(&cid));
        if exists { return; }
        let sh = shared();
        let dir = sh.cfg.profile.join("containers").join(cid.to_string());
        let _ = std::fs::create_dir_all(&dir);
        seed_network_preferences(&sh.cfg.profile);
        let settings = RequestContextSettings {
            cache_path: CefString::from(dir.display().to_string().as_str()),
            persist_session_cookies: 1,
            ..Default::default()
        };
        let mut h = CtxHandler::new(format!("container:{cid}"));
        let ctx = request_context_create_context(Some(&settings), Some(&mut h));
        log("CTX", format!("container {cid} context created={}", ctx.is_some()));
        std::mem::forget(ctx);
    }
    // ---------------- Task C shell surfaces ---------------------------
    fn downloads_dir(sh: &Shared) -> PathBuf {
        let snap = sh.snap.lock().unwrap();
        if snap.settings.download_dir.is_empty() {
            sh.cfg.profile.join("Downloads")
        } else { PathBuf::from(&snap.settings.download_dir) }
    }
    fn base64_decode(input: &str) -> Option<Vec<u8>> {
        let val = |c: u8| -> Option<u32> {
            match c {
                b'A'..=b'Z' => Some((c - b'A') as u32),
                b'a'..=b'z' => Some((c - b'a' + 26) as u32),
                b'0'..=b'9' => Some((c - b'0' + 52) as u32),
                b'+' => Some(62), b'/' => Some(63),
                _ => None,
            }
        };
        let mut out = Vec::with_capacity(input.len() * 3 / 4);
        let mut acc: u32 = 0;
        let mut nbits = 0;
        for &c in input.as_bytes() {
            if c == b'=' { break; }
            if c.is_ascii_whitespace() { continue; }
            acc = (acc << 6) | val(c)?;
            nbits += 6;
            if nbits >= 8 {
                nbits -= 8;
                out.push((acc >> nbits) as u8);
            }
        }
        Some(out)
    }
    // Screenshot via DevTools protocol (CEF has no capture API of its
    // own): Page.captureScreenshot with captureBeyondViewport for
    // full-page. Observer registrations must stay alive per tab.
    thread_local! {
        static DEVTOOLS_REGS: RefCell<std::collections::HashMap<u64, Registration>> =
            RefCell::new(std::collections::HashMap::new());
        static SHOT_PENDING: RefCell<std::collections::HashMap<i32, (u64, PathBuf, bool)>> =
            RefCell::new(std::collections::HashMap::new());
        static NEXT_DEVTOOLS_ID: std::cell::Cell<i32> = const { std::cell::Cell::new(7000) };
    }
    wrap_dev_tools_message_observer! {
        struct ShotObserver { tab: u64 }
        impl DevToolsMessageObserver {
            fn on_dev_tools_method_result(&self, _b: Option<&mut Browser>,
                message_id: std::os::raw::c_int, success: std::os::raw::c_int,
                result: Option<&[u8]>) {
                let pending = SHOT_PENDING.with(|m| m.borrow_mut().remove(&message_id));
                let Some((tab, path, full)) = pending else { return };
                let sh = shared();
                let data = result
                    .and_then(|r| serde_json::from_slice::<serde_json::Value>(r).ok())
                    .and_then(|v| v.get("data").and_then(|d| d.as_str()).map(|d| d.to_string()));
                match (success != 0, data.and_then(|d| base64_decode(&d))) {
                    (true, Some(png)) if png.starts_with(b"\x89PNG") => {
                        let _ = std::fs::create_dir_all(
                            path.parent().unwrap_or(Path::new(".")));
                        match std::fs::write(&path, &png) {
                            Ok(()) => {
                                log("SHOT", format!("tab={tab} full={full} bytes={} path={}",
                                    png.len(), path.display()));
                                let mut snap = sh.snap.lock().unwrap();
                                snap.last_screenshot = path.display().to_string();
                                snap.notice = format!("Screenshot saved: {}",
                                    path.display());
                            }
                            Err(e) => {
                                log("SHOT", format!("tab={tab} write failed: {e}"));
                                sh.snap.lock().unwrap().notice =
                                    format!("Screenshot failed to save: {e}");
                            }
                        }
                    }
                    _ => {
                        log("SHOT", format!("tab={tab} capture failed success={success}"));
                        sh.snap.lock().unwrap().notice =
                            "Screenshot capture failed in this tab.".into();
                    }
                }
            }
        }
    }
    // Per-site script blocking enforcement. CEF SetContentSetting
    // (JAVASCRIPT) is applied too, but Chromium 158 did not stop
    // inline scripts for a host pattern in the Task C proof, so the
    // load-bearing mechanism is DevTools
    // Emulation.setScriptExecutionDisabled on tabs showing a
    // blocked host (set at on_before_browse, before commit).
    thread_local! {
        static SCRIPT_DISABLED: RefCell<std::collections::HashMap<u64, bool>> =
            RefCell::new(std::collections::HashMap::new());
    }
    fn set_script_execution(browser: &Browser, tab: u64, disabled: bool) {
        let changed = SCRIPT_DISABLED.with(|m| {
            let mut m = m.borrow_mut();
            if m.get(&tab) == Some(&disabled) { false }
            else { m.insert(tab, disabled); true }
        });
        if !changed { return; }
        if let Some(host) = browser.host() {
            let mut params = dictionary_value_create();
            if let Some(p) = params.as_mut() {
                p.set_bool(Some(&CefString::from("value")),
                    if disabled { 1 } else { 0 });
            }
            let id = NEXT_DEVTOOLS_ID.with(|c| { let v = c.get() + 1; c.set(v); v });
            let ok = host.execute_dev_tools_method(id,
                Some(&CefString::from("Emulation.setScriptExecutionDisabled")),
                params.as_mut());
            log("CONTENT", format!(
                "script execution tab={tab} disabled={disabled} accepted={ok}"));
        }
    }
    fn capture_screenshot(sh: &Arc<Shared>, tab: u64, full: bool) {
        let Some(host) = tab_browser(tab).and_then(|b| b.host()) else {
            sh.snap.lock().unwrap().notice = "Nothing to capture in this tab.".into();
            return;
        };
        DEVTOOLS_REGS.with(|regs| {
            let mut regs = regs.borrow_mut();
            if !regs.contains_key(&tab) {
                let mut obs = ShotObserver::new(tab);
                if let Some(reg) = host.add_dev_tools_message_observer(Some(&mut obs)) {
                    regs.insert(tab, reg);
                }
            }
        });
        let host_name = {
            let snap = sh.snap.lock().unwrap();
            snap.tabs.iter().find(|t| t.id == tab)
                .map(|t| host_of(&t.url)).unwrap_or_default()
        };
        let host_name: String = host_name.chars()
            .map(|c| if c.is_ascii_alphanumeric() || c == '.' || c == '-' { c } else { '-' })
            .collect();
        let name = format!("oxide-screenshot-{}-{}-{}.png",
            if host_name.is_empty() { "page".into() } else { host_name },
            now(), if full { "full" } else { "viewport" });
        let path = downloads_dir(sh).join(name);
        let mut params = dictionary_value_create();
        if let Some(p) = params.as_mut() {
            p.set_string(Some(&CefString::from("format")),
                Some(&CefString::from("png")));
            p.set_bool(Some(&CefString::from("captureBeyondViewport")),
                if full { 1 } else { 0 });
            p.set_bool(Some(&CefString::from("fromSurface")), 1);
        }
        let id = NEXT_DEVTOOLS_ID.with(|c| { let v = c.get() + 1; c.set(v); v });
        SHOT_PENDING.with(|m| m.borrow_mut().insert(id, (tab, path.clone(), full)));
        let ok = host.execute_dev_tools_method(id,
            Some(&CefString::from("Page.captureScreenshot")), params.as_mut());
        log("SHOT", format!("tab={tab} full={full} devtools_id={id} accepted={ok} path={}",
            path.display()));
        if ok == 0 {
            SHOT_PENDING.with(|m| m.borrow_mut().remove(&id));
            sh.snap.lock().unwrap().notice =
                "Screenshot capture was refused by the engine.".into();
        }
    }
    /// Task manager, honest version: CEF exposes no per-tab CPU/RAM
    /// (renderers are shared per site under process-per-site), so we
    /// report the real child-process list (Linux /proc; other OSes
    /// report count only as unavailable) plus per-tab identity/state.
    fn refresh_task_manager(sh: &Arc<Shared>) {
        #[cfg(target_os = "linux")]
        let (procs, total_rss_kb) = {
            let me = std::process::id();
            let mut rows: Vec<(u32, String, u64)> = Vec::new(); // pid,type,rss_kb
            if let Ok(rd) = std::fs::read_dir("/proc") {
                for e in rd.flatten() {
                    let name = e.file_name().to_string_lossy().to_string();
                    let Ok(pid) = name.parse::<u32>() else { continue };
                    if pid == me { continue; }
                    let stat = std::fs::read_to_string(e.path().join("stat"))
                        .unwrap_or_default();
                    // comm may contain spaces/parens; ppid is field 2
                    // after the closing paren.
                    let ppid: u32 = stat.rsplit(')').next()
                        .and_then(|rest| rest.split_whitespace().nth(1))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    if ppid != me { continue; }
                    let cmd = std::fs::read(e.path().join("cmdline"))
                        .map(|b| String::from_utf8_lossy(&b).replace('\0', " "))
                        .unwrap_or_default();
                    let ptype = cmd.split_whitespace()
                        .find_map(|a| a.strip_prefix("--type="))
                        .unwrap_or("browser-child").to_string();
                    let rss_kb: u64 = std::fs::read_to_string(e.path().join("status"))
                        .unwrap_or_default().lines()
                        .find_map(|l| l.strip_prefix("VmRSS:"))
                        .and_then(|v| v.split_whitespace().next())
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    rows.push((pid, ptype, rss_kb));
                }
            }
            rows.sort_by_key(|r| std::cmp::Reverse(r.2));
            let total: u64 = rows.iter().map(|r| r.2).sum();
            (rows, total)
        };
        #[cfg(not(target_os = "linux"))]
        let (procs, total_rss_kb): (Vec<(u32, String, u64)>, u64) = (Vec::new(), 0);
        let snap = sh.snap.lock().unwrap();
        let tabs: Vec<String> = snap.tabs.iter().map(|t| {
            let cef_id = tab_browser(t.id).map(|b| b.identifier()).unwrap_or(-1);
            format!("{{\"tabId\":{},\"cefBrowserId\":{},\"kind\":\"{}\",\"title\":\"{}\",\"url\":\"{}\",\"loading\":{},\"sleeping\":{},\"audible\":{},\"muted\":{}}}",
                t.id, cef_id, t.kind, esc(&t.title), esc(&t.url),
                t.loading, t.sleeping, t.audible, t.muted)
        }).collect();
        let proc_json: Vec<String> = procs.iter().map(|(pid, ptype, rss)| format!(
            "{{\"pid\":{},\"type\":\"{}\",\"rssKb\":{}}}", pid, esc(ptype), rss)).collect();
        let json = format!(
            "{{\"processCount\":{},\"childRssKb\":{},\"processes\":[{}],\"tabs\":[{}],\"perTabResources\":null,\"note\":\"CEF exposes no per-tab CPU/memory; renderer processes are shared per site. Process list is real (Linux /proc); per-tab rows are identity/state only.\"}}",
            procs.len(), total_rss_kb, proc_json.join(","), tabs.join(","));
        log("TASKMGR", format!("processes={} child_rss_kb={} tabs={}",
            procs.len(), total_rss_kb, snap.tabs.len()));
        drop(snap);
        sh.snap.lock().unwrap().task_manager_json = json;
    }
    /// Check-for-update (Task C): endpoint from the `updateEndpoint`
    /// setting (extra map) or OXIDE_UPDATE_MANIFEST env override.
    /// Accepts a local file path / file:// (tests, sideload) or an
    /// https:// URL fetched with curl like filter lists. Verification
    /// is oxide-core update::Manifest::evaluate against the pinned
    /// keys — currently the placeholder key, so every manifest fails
    /// closed and the state says so. No download/apply here.
    fn spawn_update_check(sh: Arc<Shared>) {
        let (endpoint, channel_s) = {
            let snap = sh.snap.lock().unwrap();
            (std::env::var("OXIDE_UPDATE_MANIFEST").ok().filter(|v| !v.is_empty())
                .or_else(|| snap.settings.extra.get("updateEndpoint").cloned())
                .unwrap_or_default(),
             snap.settings.extra.get("updateChannel").cloned()
                .unwrap_or_else(|| "stable".into()))
        };
        let set_state = {
            let endpoint = endpoint.clone();
            let channel_s = channel_s.clone();
            move |sh: &Shared, status: &str, detail: String, extra: String| {
            let json = format!(
                "{{\"status\":\"{}\",\"detail\":\"{}\",\"productionReady\":{},\"currentVersion\":\"{}\",\"channel\":\"{}\",\"endpointConfigured\":{}{}}}",
                status, esc(&detail),
                oxide_core::update::UPDATER_PRODUCTION_READY,
                env!("CARGO_PKG_VERSION"), esc(&channel_s),
                !endpoint.is_empty(), extra);
            log("UPDATE", format!("status={status} detail={detail}"));
            sh.snap.lock().unwrap().update_json = json;
            }
        };
        if endpoint.is_empty() {
            set_state(&sh, "unconfigured",
                "No update endpoint configured (updateEndpoint setting).".into(),
                String::new());
            sh.snap.lock().unwrap().notice =
                "Update check: no endpoint configured.".into();
            return;
        }
        set_state(&sh, "checking", "Fetching update manifest…".into(), String::new());
        std::thread::spawn(move || {
            let text: Result<String, String> = if let Some(path) =
                endpoint.strip_prefix("file://").map(|p| p.to_string())
                    .or_else(|| (!endpoint.contains("://")).then(|| endpoint.clone())) {
                std::fs::read_to_string(&path)
                    .map_err(|e| format!("cannot read manifest file: {e}"))
            } else if endpoint.starts_with("https://") || endpoint.starts_with("http://") {
                // curl like filter-list fetch; size-capped, no cookies.
                let out = std::process::Command::new("curl")
                    .args(["-fsSL", "--max-time", "30",
                           "--max-filesize",
                           &oxide_core::update::MAX_MANIFEST_BYTES.to_string(),
                           &endpoint])
                    .output();
                match out {
                    Ok(o) if o.status.success() =>
                        String::from_utf8(o.stdout)
                            .map_err(|_| "manifest is not UTF-8".to_string()),
                    Ok(o) => Err(format!("manifest fetch failed (curl exit {:?})",
                        o.status.code())),
                    Err(e) => Err(format!("manifest fetch failed: {e}")),
                }
            } else {
                Err("unsupported update endpoint scheme (use https:// or a file path)".into())
            };
            let text = match text {
                Ok(t) => t,
                Err(e) => {
                    set_state(&sh, "failed", e.clone(), String::new());
                    sh.snap.lock().unwrap().notice = format!("Update check failed: {e}");
                    return;
                }
            };
            let manifest = match oxide_core::update::Manifest::parse(&text) {
                Ok(m) => m,
                Err(e) => {
                    set_state(&sh, "failed", e.to_string(), String::new());
                    sh.snap.lock().unwrap().notice =
                        format!("Update check failed: {e}");
                    return;
                }
            };
            let ctx = oxide_core::update::UpdateContext {
                current_version: oxide_core::update::Version::parse(
                    env!("CARGO_PKG_VERSION")).expect("crate version parses"),
                channel: oxide_core::update::Channel::parse(&channel_s)
                    .unwrap_or(oxide_core::update::Channel::Stable),
                platform: oxide_core::update::current_platform().to_string(),
                now_unix: now() as i64,
                last_seen: None,
            };
            match manifest.evaluate(&ctx) {
                Ok(offer) => {
                    let detail = format!("Update {} available ({}).",
                        offer.version, if offer.security { "security" } else { "regular" });
                    set_state(&sh, "available", detail.clone(), format!(
                        ",\"offeredVersion\":\"{}\",\"security\":{},\"mandatory\":{},\"artifactUrl\":\"{}\",\"artifactSize\":{}",
                        offer.version, offer.security, offer.mandatory,
                        esc(&offer.artifact.url), offer.artifact.size));
                    sh.snap.lock().unwrap().notice = detail;
                }
                Err(oxide_core::update::UpdateError::UpToDate) => {
                    set_state(&sh, "up-to-date", "Oxide is up to date.".into(),
                        String::new());
                    sh.snap.lock().unwrap().notice = "Oxide is up to date.".into();
                }
                Err(e) => {
                    // Includes BadSignature/UnknownKey while the
                    // placeholder key is pinned: fails closed.
                    let detail = if oxide_core::update::UPDATER_PRODUCTION_READY {
                        e.to_string()
                    } else {
                        format!("{e} (placeholder signing key pinned; updater fails closed until a real release key ships)")
                    };
                    set_state(&sh, "failed", detail.clone(), String::new());
                    sh.snap.lock().unwrap().notice =
                        format!("Update check failed: {detail}");
                }
            }
        });
    }
    fn set_pref_int(ctx: &RequestContext, name: &str, value: i32, label: &str) {
        let mut v = value_create();
        if let Some(vv) = v.as_mut() { vv.set_int(value); }
        let mut err = CefString::default();
        let can = ctx.can_set_preference(Some(&CefString::from(name)));
        let ok = ctx.set_preference(Some(&CefString::from(name)), v.as_mut(), Some(&mut err));
        log("PREF", format!("{label} {name}={value} can={can} ok={ok} err={}", err.to_string()));
    }
    /// Content settings (Task C): per-site JavaScript blocking via
    /// CEF SetContentSetting (real API), third-party-cookie blocking
    /// via the Chromium profile.cookie_controls_mode pref (1 = block
    /// third-party; CEF has no third-party-only content setting —
    /// setting COOKIES=BLOCK would block first-party too). Applied
    /// to standard/private/container contexts, never the chrome UI.
    fn apply_content_settings(ctx: &RequestContext, label: &str) {
        let sh = shared();
        let (sites, block_3p, notif_default) = {
            let snap = sh.snap.lock().unwrap();
            (snap.script_off_sites.clone(),
             snap.settings.get_bool("blockThirdPartyCookies", true),
             snap.settings.extra.get("siteNotifications").cloned()
                 .unwrap_or_else(|| "ask".into()))
        };
        for host in &sites {
            for scheme in ["https", "http"] {
                let url = format!("{scheme}://{host}");
                ctx.set_content_setting(
                    Some(&CefString::from(url.as_str())),
                    Some(&CefString::from(url.as_str())),
                    ContentSettingTypes::JAVASCRIPT,
                    ContentSettingValues::BLOCK);
                let back = ctx.content_setting(
                    Some(&CefString::from(url.as_str())),
                    Some(&CefString::from(url.as_str())),
                    ContentSettingTypes::JAVASCRIPT);
                log("CONTENT", format!(
                    "{label} javascript {url} set=BLOCK readback={}",
                    back.get_raw()));
            }
        }
        // Notification permission state must match the user's
        // siteNotifications default, or Notification.permission
        // stays "default" even after they chose Allow (the CEF
        // permission handler only runs on requestPermission).
        let notif_value = match notif_default.as_str() {
            "allow" => ContentSettingValues::ALLOW,
            "block" => ContentSettingValues::BLOCK,
            _ => ContentSettingValues::DEFAULT,
        };
        ctx.set_content_setting(None, None,
            ContentSettingTypes::NOTIFICATIONS, notif_value);
        log("CONTENT", format!("{label} notifications default={notif_default}"));
        set_pref_int(ctx, "profile.cookie_controls_mode",
            if block_3p { 1 } else { 0 }, label);
        set_pref_bool(ctx, "profile.block_third_party_cookies", block_3p, label);
    }
    fn apply_content_settings_all() {
        if let Some(ctx) = request_context_get_global_context() {
            apply_content_settings(&ctx, "global");
        }
        UI.with(|ui| {
            let ui = ui.borrow();
            if let Some(ctx) = &ui.priv_ctx { apply_content_settings(ctx, "private"); }
            for (id, ctx) in &ui.container_ctx {
                apply_content_settings(ctx, &format!("container:{id}"));
            }
        });
    }
    /// Persisted extra settings read straight from the state file
    /// (command-line processing runs before/without the snapshot in
    /// subprocesses). Same pattern as network_settings_from_profile.
    fn extra_settings_from_profile(profile: &Path)
        -> std::collections::BTreeMap<String, String> {
        let text = std::fs::read_to_string(state_path(profile)).unwrap_or_default();
        let mut map = std::collections::BTreeMap::new();
        for line in text.lines() {
            let f: Vec<&str> = line.split('\t').collect();
            if f.len() == 3 && f[0] == "setting" {
                if let Some(k) = f[1].strip_prefix("extra:") {
                    map.insert(k.to_string(), dec(f[2]));
                }
            }
        }
        map
    }
    struct SystemSettings {
        hardware_acceleration: bool,
        background_running: bool,
        proxy_mode: String,   // system | none | manual
        proxy_server: String, // validated, may be empty
        proxy_bypass: String,
    }
    fn system_settings(extra: &std::collections::BTreeMap<String, String>)
        -> SystemSettings {
        let get_bool = |keys: &[&str], default: bool| keys.iter()
            .find_map(|k| extra.get(*k)).map(|v| v == "true").unwrap_or(default);
        let proxy_server_raw = extra.get("proxyServer").cloned().unwrap_or_default();
        // Switch-injection guard: scheme://host[:port] or host:port,
        // no whitespace/quotes/semicolons (Chromium proxy grammar).
        let valid_proxy = !proxy_server_raw.is_empty()
            && proxy_server_raw.chars().all(|c|
                c.is_ascii_alphanumeric() || ".:/-_".contains(c))
            && proxy_server_raw.contains('.');
        SystemSettings {
            hardware_acceleration: get_bool(&["hardwareAcceleration"], true),
            background_running: get_bool(
                &["backgroundRunning", "continueBackgroundApps"], false),
            proxy_mode: extra.get("proxyMode").cloned()
                .unwrap_or_else(|| "system".into()),
            proxy_server: if valid_proxy { proxy_server_raw } else { String::new() },
            proxy_bypass: extra.get("proxyBypass").cloned().unwrap_or_default()
                .chars().filter(|c| c.is_ascii_alphanumeric()
                    || ".:/-_,*<>".contains(*c)).collect(),
        }
    }
    fn system_json(sys: &SystemSettings) -> String {
        format!(
            "{{\"hardwareAcceleration\":{},\"backgroundRunning\":{},\"proxyMode\":\"{}\",\"proxyServer\":\"{}\",\"restartRequired\":true,\"note\":\"Applied from persisted settings at startup as CEF switches; changes need a restart. Background-running has no CEF tray mode: off adds --disable-background-mode, on is recorded only (proof owed).\"}}",
            sys.hardware_acceleration, sys.background_running,
            esc(&sys.proxy_mode), esc(&sys.proxy_server))
    }
    fn drain_actions() {
        let sh = shared();
        let actions: Vec<Action> = std::mem::take(&mut *sh.actions.lock().unwrap());
        for a in actions { handle_action(&sh, a); }
    }
    fn handle_action(sh: &Arc<Shared>, a: Action) {
        let active = sh.snap.lock().unwrap().active;
        let tab = if a.tab == 0 { active } else { a.tab };
        log("ACT", format!("{} tab={tab} input={:?}", a.name, a.input));
        match a.name.as_str() {
            "newTab" => {
                let kind = if a.kind == "private" { "private" } else { "standard" };
                let mode = if kind == "private" { "private" } else { "home" };
                let title = if kind == "private" { "Private" } else { "Home" };
                add_tab(kind, &ui_url(sh.cfg.port, mode), title, true);
            }
            "newTabUrl" => {
                let (kind, space) = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.id == a.tab)
                    .map(|t| (t.kind.clone(), t.space_id))
                    .unwrap_or_else(|| ("standard".into(), 0));
                let id = add_tab(&kind, &a.input, "", true);
                adopt_tab_space(sh, id, space);
            }
            // Frameless themed titlebar controls (all OS): the chrome
            // UI draws Lucide min/max/close in Oxide amber/charcoal;
            // these drive the real CEF window.
            "windowMinimize" => UI.with(|ui| {
                if let Some(w) = &ui.borrow().window { w.minimize(); }
            }),
            "windowMaximizeToggle" => UI.with(|ui| {
                if let Some(w) = &ui.borrow().window {
                    if w.is_maximized() != 0 { w.restore(); } else { w.maximize(); }
                }
            }),
            "windowMoveBy" => UI.with(|ui| {
                if let Some(w) = &ui.borrow().window {
                    if w.is_maximized() == 0 {
                        let b = w.bounds();
                        let dx: i32 = a.input.parse().unwrap_or(0);
                        let dy: i32 = a.value.parse().unwrap_or(0);
                        w.set_bounds(Some(&Rect { x: b.x + dx, y: b.y + dy,
                            width: b.width, height: b.height }));
                    }
                }
            }),
            "windowClose" => {
                // Clear-on-exit settings (Phase 8): history/downloads
                // lists cleared before close when the user opted in.
                {
                    let mut snap = sh.snap.lock().unwrap();
                    if snap.settings.get_bool("clearOnExit", false) {
                        snap.history.clear();
                        snap.favicons = FaviconCache::new();
                        for t in snap.tabs.iter_mut() { t.favicon.clear(); }
                    }
                    if snap.settings.get_bool("clearDownloadsOnExit", false) {
                        snap.downloads.clear();
                    }
                }
                persist(sh);
                UI.with(|ui| {
                    if let Some(w) = &ui.borrow().window { w.close(); }
                })
            }
            "closeTab" => close_tab(tab),
            "closeActive" => close_tab(active),
            "activateTab" => {
                wake_tab(tab);
                let space = {
                    let mut snap = sh.snap.lock().unwrap();
                    snap.active = tab;
                    let mut space = 0;
                    if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == tab) {
                        t.last_active = now();
                        space = t.space_id;
                    }
                    space
                };
                // Switch-to-tab follows the tab into its Space, or the
                // activated tab would be invisible in this strip.
                if space != 0 && sh.snap.lock().unwrap().active_space != space {
                    set_active_space(sh, space);
                }
                show_active();
                persist(sh);
            }
            "sleepTab" => { sleep_tab(tab); }
            "renameGroup" => {
                let gid: u64 = a.input.parse().unwrap_or(0);
                sh.snap.lock().unwrap().workspace.rename_group(gid, &a.value);
                persist(sh);
            }
            "recolorGroup" => {
                let gid: u64 = a.input.parse().unwrap_or(0);
                sh.snap.lock().unwrap().workspace.set_group_color(gid, &a.value);
                persist(sh);
            }
            "setSplitRatio" => {
                let r: f32 = a.value.parse().unwrap_or(0.5);
                sh.snap.lock().unwrap().workspace.set_split_ratio(r);
                show_active();
                persist(sh);
            }
            "toggleSplit" => {
                let has = sh.snap.lock().unwrap().workspace.split().is_some();
                if has {
                    handle_action(sh, Action { name: "unsplit".into(), tab: 0,
                        input: String::new(), kind: String::new(),
                        key: String::new(), value: String::new() });
                } else {
                    handle_action(sh, Action { name: "splitWith".into(), tab: 0,
                        input: String::new(), kind: String::new(),
                        key: String::new(), value: String::new() });
                }
            }
            "navigate" => {
                // Brave parity: the Web Store is an ordinary Oxide
                // tab, never a separate Chrome window. Chromium's
                // own management pages map to Oxide's equivalents.
                let input = a.input.trim();
                if input.starts_with("chrome://extensions") {
                    load_in_tab(tab, &ui_url(sh.cfg.port, "extensions"));
                } else if input.starts_with("chrome://settings") {
                    load_in_tab(tab, &ui_url(sh.cfg.port, "settings"));
                } else {
                    let url = resolve_input(sh, &a.input);
                    load_in_tab(tab, &url);
                }
            }
            "webstoreInstall" => { start_webstore_install(sh, &a.input); }
            "webstoreConfirm" => { confirm_webstore_install(sh, &a.input); }
            "webstoreCancel" => {
                sh.snap.lock().unwrap().pending_ext_json = String::new();
                let _ = std::fs::remove_file(
                    sh.cfg.profile.join("webstore-staging").join(format!("{}.crx", a.input)));
            }
            "webstoreRemove" => { remove_webstore_extension(sh, &a.input); }
            "webstoreHostFallback" => {
                // Compatibility escape hatch (themes, MV2, anything
                // the in-tab pipeline rejects): Chromium's own
                // Chrome-style window. Never the default path.
                if is_chrome_web_store_url(&a.input) { open_chrome_host(&a.input); }
            }
            "home" => {
                let kind = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.id == tab).map(|t| t.kind.clone()).unwrap_or_default();
                let mode = if kind == "private" { "private" } else { "home" };
                load_in_tab(tab, &ui_url(sh.cfg.port, mode));
            }
            "back" => { if let Some(b) = tab_browser(tab) { b.go_back(); } }
            "forward" => { if let Some(b) = tab_browser(tab) { b.go_forward(); } }
            "reload" => { if let Some(b) = tab_browser(tab) { b.reload(); } }
            "stop" => { if let Some(b) = tab_browser(tab) { b.stop_load(); } }
            "focusOmnibox" => {
                UI.with(|ui| {
                    let ui = ui.borrow();
                    if let Some(chrome) = &ui.chrome {
                        if let Some(b) = chrome.browser() {
                            if let Some(f) = b.main_frame() {
                                f.execute_java_script(
                                    Some(&CefString::from(
                                        "document.getElementById('omnibox')?.focus();\
                                         document.getElementById('omnibox')?.select();")),
                                    Some(&CefString::from("oxide://chrome")), 0);
                            }
                        }
                    }
                });
            }
            "bookmark" | "toggleBookmark" => {
                let mut snap = sh.snap.lock().unwrap();
                if let Some(t) = snap.tabs.iter().find(|t| t.id == tab).cloned() {
                    if t.url.starts_with("http") {
                        if let Some(pos) = snap.bookmarks.iter().position(|b| b.url == t.url) {
                            snap.bookmarks.remove(pos);
                            snap.notice = "Bookmark removed.".into();
                        } else {
                            snap.bookmarks.insert(0, Entry { url: t.url, title: t.title, ts: now() });
                            snap.notice = "Bookmarked.".into();
                        }
                    }
                }
                drop(snap);
                persist(sh);
            }
            "addBookmarkUrl" => {
                if a.input.starts_with("http") {
                    let mut snap = sh.snap.lock().unwrap();
                    if !snap.bookmarks.iter().any(|b| b.url == a.input) {
                        let title = if a.value.is_empty() {
                            host_of(&a.input) } else { a.value.clone() };
                        snap.bookmarks.insert(0, Entry {
                            url: a.input.clone(), title, ts: now() });
                        snap.notice = "Bookmarked.".into();
                    }
                    drop(snap);
                    persist(sh);
                }
            }
            "newPrivateTabUrl" => { add_tab("private", &a.input, "", true); }
            "removeBookmark" => {
                sh.snap.lock().unwrap().bookmarks.retain(|b| b.url != a.input);
                persist(sh);
            }
            "removeHistory" => {
                sh.snap.lock().unwrap().history.retain(|e| e.url != a.input);
                persist(sh);
            }
            "clearHistory" => {
                sh.snap.lock().unwrap().history.clear();
                clear_favicon_cache(sh);
                persist(sh);
            }
            "setShieldLevel" => {
                sh.snap.lock().unwrap().settings.shield_level = a.value.clone();
                persist(sh);
            }
            "setShieldSite" => {
                let host = host_of(&a.input);
                let mut snap = sh.snap.lock().unwrap();
                if a.value == "off" {
                    if !snap.shield_off_sites.contains(&host) {
                        snap.shield_off_sites.push(host);
                    }
                } else {
                    snap.shield_off_sites.retain(|h| h != &host);
                }
                drop(snap);
                persist(sh);
                if let Some(b) = tab_browser(tab) { b.reload(); }
            }
            "setSetting" => {
                {
                    let mut snap = sh.snap.lock().unwrap();
                    match a.key.as_str() {
                        "searchEngine" => snap.settings.search_engine = a.value.clone(),
                        "shieldLevel" => snap.settings.shield_level = a.value.clone(),
                        "downloadDir" => snap.settings.download_dir = a.value.clone(),
                        "theme" => snap.settings.theme = a.value.clone(),
                        "homepage" => snap.settings.homepage = a.value.clone(),
                        // Phase 8: persist every other setting generically.
                        key => { snap.settings.extra.insert(key.to_string(), a.value.clone()); }
                    }
                }
                persist(sh);
                if matches!(a.key.as_str(), "dohProvider" | "dohCustomUrl" | "webrtcPolicy") {
                    apply_network_prefs_all();
                    seed_network_preferences(&sh.cfg.profile);
                    sh.snap.lock().unwrap().notice =
                        "Secure DNS / WebRTC policy saved; fully applies on next launch.".into();
                }
                if a.key == "blockThirdPartyCookies" {
                    apply_content_settings_all();
                    seed_network_preferences(&sh.cfg.profile);
                    sh.snap.lock().unwrap().notice =
                        "Third-party cookie setting saved; fully applies on next launch.".into();
                }
                if a.key == GETRIX_SETTING_KEY {
                    let enabled = bundled_getrix_enabled(Some(&a.value));
                    let mut reg = load_extensions(sh);
                    if let Some(id) = reg.getrix_record().map(|r| r.id.clone()) {
                        let _ = reg.set_enabled(&id, enabled);
                        let _ = reg.save(&feat_path(sh, "extensions.json"));
                    }
                    log("EXT", format!("bundled Getrix setting enabled={enabled}"));
                    sh.snap.lock().unwrap().notice = if enabled {
                        "Bundled Getrix extension on — restart Oxide to load it. It hands downloads to the Getrix app.".into()
                    } else {
                        "Bundled Getrix extension off — restart Oxide to unload it.".into()
                    };
                    refresh_features(sh);
                }
                if matches!(a.key.as_str(),
                    "hardwareAcceleration" | "backgroundRunning"
                    | "continueBackgroundApps" | "proxyMode"
                    | "proxyServer" | "proxyBypass") {
                    // CEF switches are read at startup only.
                    log("SYSTEM", format!("{}={} saved; restart required",
                        a.key, a.value));
                    sh.snap.lock().unwrap().notice =
                        "System setting saved — restart Oxide to apply it.".into();
                }
            }
            "resetSettings" => {
                let mut snap = sh.snap.lock().unwrap();
                snap.settings = Prefs::default();
                drop(snap);
                persist(sh);
            }
            "completeOnboarding" => {
                sh.snap.lock().unwrap().onboarded = true;
                persist(sh);
                load_in_tab(tab, &ui_url(sh.cfg.port, "home"));
                maybe_queue_ublock_first_run(sh);
            }
            "import" => { import_bookmarks(sh, &a.input); }
            "download" => {
                if let Some(b) = tab_browser(tab) {
                    if let Some(host) = b.host() {
                        host.start_download(Some(&CefString::from(a.input.as_str())));
                    }
                }
            }
            "getrixHandoff" => {
                // Local handoff file Getrix can pick up; no network, no
                // protocol-handler guesswork.
                let file = sh.cfg.profile.join("getrix-handoff.json");
                let _ = std::fs::write(&file, format!(
                    "{{\"url\":\"{}\",\"from\":\"oxide-desktop\",\"ts\":{}}}",
                    esc(&a.input), now()));
                sh.snap.lock().unwrap().notice =
                    format!("Getrix handoff written: {}", file.display());
            }
            "pauseDownload" | "resumeDownload" | "cancelDownload" => {
                let id: u32 = a.input.parse().unwrap_or(0);
                let cb = DL_CALLBACKS.with(|m| m.borrow().get(&id).cloned());
                match (a.name.as_str(), cb) {
                    ("pauseDownload", Some(cb)) => {
                        cb.pause();
                        log("DOWNLOAD", format!("pause requested id={id}"));
                    }
                    ("resumeDownload", Some(cb)) => {
                        cb.resume();
                        log("DOWNLOAD", format!("resume requested id={id}"));
                    }
                    ("cancelDownload", Some(cb)) => {
                        cb.cancel();
                        log("DOWNLOAD", format!("cancel requested id={id}"));
                    }
                    _ => log("DOWNLOAD", format!("{} id={id}: no live callback (already finished?)", a.name)),
                }
            }
            "retryDownload" => {
                let id: u32 = a.input.parse().unwrap_or(0);
                let url = sh.snap.lock().unwrap().downloads.iter()
                    .find(|d| d.id == id).map(|d| d.url.clone());
                if let Some(url) = url {
                    if let Some(b) = tab_browser(tab) {
                        if let Some(host) = b.host() {
                            host.start_download(Some(&CefString::from(url.as_str())));
                        }
                    }
                }
            }
            "removeDownload" => {
                let id: u32 = a.input.parse().unwrap_or(0);
                sh.snap.lock().unwrap().downloads.retain(|d| d.id != id);
                persist(sh);
            }
            "clearCompletedDownloads" => {
                sh.snap.lock().unwrap().downloads.retain(|d|
                    !matches!(d.state.as_str(), "complete" | "canceled" | "interrupted"));
                persist(sh);
            }
            "createGroup" => {
                let (gid, kind) = {
                    let mut snap = sh.snap.lock().unwrap();
                    let kind = snap.tabs.iter().find(|t| t.id == tab)
                        .map(|t| t.kind.clone()).unwrap_or_default();
                    let name = if a.input.is_empty() { "Group" } else { &a.input };
                    let color = if a.value.is_empty() { "amber" } else { &a.value };
                    (snap.workspace.create_group(name, color), kind)
                };
                if let Some(gid) = gid {
                    let profile = if kind == "private" {
                        ProfileKind::Private
                    } else { ProfileKind::Standard };
                    sh.snap.lock().unwrap().workspace.assign(tab, gid, profile);
                    log("GROUP", format!("created group={gid} tab={tab}"));
                }
                persist(sh);
            }
            "assignGroup" => {
                let gid: u64 = a.input.parse().unwrap_or(0);
                let mut snap = sh.snap.lock().unwrap();
                let profile = if snap.tabs.iter().any(|t| t.id == tab && t.kind == "private") {
                    ProfileKind::Private
                } else { ProfileKind::Standard };
                snap.workspace.assign(tab, gid, profile);
                drop(snap);
                persist(sh);
            }
            "ungroupTab" => {
                sh.snap.lock().unwrap().workspace.unassign(tab);
                persist(sh);
            }
            "toggleGroup" => {
                let gid: u64 = a.input.parse().unwrap_or(0);
                let mut snap = sh.snap.lock().unwrap();
                let collapsed = snap.workspace.group(gid).map(|g| g.collapsed).unwrap_or(false);
                snap.workspace.set_collapsed(gid, !collapsed);
                drop(snap);
                persist(sh);
            }
            "deleteGroup" => {
                let gid: u64 = a.input.parse().unwrap_or(0);
                sh.snap.lock().unwrap().workspace.delete_group(gid);
                persist(sh);
            }
            "splitWith" => {
                // Split active tab with the given tab (left=given,
                // right=active). No argument/other tab: pick next tab.
                let mut snap = sh.snap.lock().unwrap();
                let other = if a.tab != 0 && a.tab != snap.active {
                    a.tab
                } else {
                    snap.tabs.iter().map(|t| t.id).find(|&id| id != snap.active).unwrap_or(0)
                };
                let active_id = snap.active;
                if other != 0 && snap.workspace.open_split(other, active_id) {
                    log("SPLIT", format!("open left={other} right={active_id}"));
                }
                drop(snap);
                show_active();
                persist(sh);
            }
            "unsplit" => {
                sh.snap.lock().unwrap().workspace.close_split();
                show_active();
                persist(sh);
            }
            "swapSplit" => {
                sh.snap.lock().unwrap().workspace.swap_split();
                show_active();
                persist(sh);
            }
            "createContainer" => {
                let mut c = load_containers(sh);
                match c.create(&a.input, &a.value, "box", now_ms()) {
                    Ok(id) => { let _ = c.save(&feat_path(sh, "containers.json"));
                        ensure_container_ctx(id as u64);
                        log("FEATURE", format!("container created id={id}")); }
                    Err(e) => sh.snap.lock().unwrap().notice = format!("Container: {e}"),
                }
                refresh_features(sh);
            }
            "deleteContainer" => {
                let id: u32 = a.input.parse().unwrap_or(0);
                let mut c = load_containers(sh);
                let _ = c.delete(id);
                let _ = c.save(&feat_path(sh, "containers.json"));
                refresh_features(sh);
            }
            "openContainerTab" => {
                let cid: u64 = a.input.parse().unwrap_or(0);
                ensure_container_ctx(cid);
                // Context init is async; brief retry via delayed action
                // is overkill — CEF queues view creation against the
                // context object once created, and make_view falls back
                // only if init has not landed. Poll once after 400ms by
                // re-posting if needed.
                let ready = UI.with(|ui| ui.borrow().container_ctx.contains_key(&cid));
                if ready {
                    add_tab(&format!("container:{cid}"), &ui_url(sh.cfg.port, "home"), "Home", true);
                } else {
                    std::thread::spawn(move || {
                        std::thread::sleep(std::time::Duration::from_millis(500));
                        post_action(Action { name: "openContainerTab".into(), tab: 0,
                            input: cid.to_string(), kind: String::new(),
                            key: String::new(), value: String::new() });
                    });
                }
            }
            "createSpace" => {
                let mut sp = load_spaces(sh);
                let first_space = sp.list().is_empty();
                match sp.create(&a.input, "amber", "layers") {
                    Ok(id) => {
                        let _ = sp.set_active(id);
                        let _ = sp.save(&feat_path(sh, "spaces.json"));
                        if first_space {
                            // The first Space keeps the tabs already
                            // open; claim them and stay on this tab.
                            set_active_space(sh, id);
                            let mut snap = sh.snap.lock().unwrap();
                            for t in snap.tabs.iter_mut() {
                                if t.space_id == 0 { t.space_id = id; }
                            }
                            drop(snap);
                            persist(sh);
                            if sh.snap.lock().unwrap().tabs.is_empty() {
                                activate_space(sh, id);
                            }
                        } else {
                            // A new Space starts empty, with its own
                            // Home tab; existing tabs stay where they are.
                            activate_space(sh, id);
                        }
                        let label = a.input.trim();
                        sh.snap.lock().unwrap().notice = if label.is_empty() {
                            "New space created.".into()
                        } else {
                            format!("Space \u{201c}{label}\u{201d} created.")
                        };
                    }
                    Err(_) => {
                        sh.snap.lock().unwrap().notice =
                            "That space could not be created.".into();
                    }
                }
                refresh_features(sh);
            }
            "switchSpace" => {
                let id: u64 = a.input.parse().unwrap_or(0);
                // Ignore unknown ids (including 0) instead of blanking
                // the active Space; the refresh resyncs the UI.
                if load_spaces(sh).get(id).is_some() {
                    activate_space(sh, id);
                }
                refresh_features(sh);
            }
            "openReader" => {
                let (url, kind) = {
                    let snap = sh.snap.lock().unwrap();
                    snap.tabs.iter().find(|t| t.id == tab)
                        .map(|t| (t.url.clone(), t.kind.clone())).unwrap_or_default()
                };
                if !url.starts_with("http") {
                    sh.snap.lock().unwrap().notice =
                        "Reader works on web pages.".into();
                } else if let Some(frame) = tab_browser(tab)
                    .and_then(|b| b.main_frame()) {
                    // Post-render DOM extraction, local only. Private
                    // pages are extracted from the live DOM (no refetch,
                    // no history/persist); reader state is memory-only.
                    let token = new_token();
                    page_tokens().lock().unwrap().insert(
                        token.clone(), (tab, url.clone(), now()));
                    let js = format!(r#"(function(){{
                      try{{
                        const root=document.querySelector('article,main,[role=main]')||document.body;
                        const clone=root.cloneNode(true);
                        clone.querySelectorAll('nav,header,footer,aside,script,style,form,button,iframe,noscript,svg').forEach(e=>e.remove());
                        let paras=[...clone.querySelectorAll('h1,h2,p,li,blockquote')]
                          .map(e=>e.innerText.trim()).filter(x=>x.length>=40);
                        if(!paras.length) paras=[clone.innerText.trim()];
                        fetch('http://127.0.0.1:{port}/api/reader-dom',{{method:'POST',
                          headers:{{'Content-Type':'application/json'}},
                          body:JSON.stringify({{token:'{token}',tab:{tab},
                            title:document.title,
                            text:paras.join('\n\n').slice(0,200000)}})}}).catch(()=>{{}});
                      }}catch(e){{}}
                    }})()"#, port = sh.cfg.port, token = token, tab = tab);
                    frame.execute_java_script(
                        Some(&CefString::from(js.as_str())),
                        Some(&CefString::from("oxide://reader")), 0);
                    sh.snap.lock().unwrap().notice = "Extracting reader view…".into();
                    if kind != "private" {
                        let token2 = token.clone();
                        std::thread::spawn(move || {
                            std::thread::sleep(std::time::Duration::from_secs(4));
                            post_action(Action { name: "readerFallback".into(),
                                tab: 0, input: token2, kind: String::new(),
                                key: String::new(), value: String::new() });
                        });
                    }
                }
            }
            "readerFallback" => {
                // DOM extraction did not report (CSP/mixed-content):
                // standard tabs only, fetched-HTML extraction.
                if let Some((tab_id, url, _)) =
                    page_tokens().lock().unwrap().remove(&a.input) {
                    let _ = tab_id;
                    let out = std::process::Command::new("curl")
                        .args(["-fsSL", "--max-time", "10", &url]).output();
                    match out {
                        Ok(o) if o.status.success() => {
                            let html = String::from_utf8_lossy(&o.stdout);
                            let art = oxide_core::reader::extract_article(&html, &url);
                            log("FEATURE", format!("reader fallback words={}", art.word_count));
                            sh.snap.lock().unwrap().reader_json = format!(
                                "{{\"title\":\"{}\",\"text\":\"{}\",\"wordCount\":{},\"readingMinutes\":{},\"excerpt\":\"{}\",\"url\":\"{}\",\"source\":\"fetch-fallback\"}}",
                                esc(&art.title), esc(&art.text), art.word_count,
                                art.reading_minutes, esc(&art.excerpt), esc(&url));
                        }
                        _ => sh.snap.lock().unwrap().notice =
                            "Reader could not extract this page.".into(),
                    }
                }
            }
            "translatePage" => {
                let (reader, kind, provider) = {
                    let snap = sh.snap.lock().unwrap();
                    (snap.reader_json.clone(),
                     snap.tabs.iter().find(|t| t.id == tab)
                         .map(|t| t.kind.clone()).unwrap_or_default(),
                     snap.settings.extra.get("translateProvider")
                         .cloned().unwrap_or_else(|| "google".into()))
                };
                let plain = if reader.is_empty() {
                    "Hola mundo. Gracias por usar Oxide. La privacidad es importante para todos.".to_string()
                } else { json_field(&reader, "text") };
                let det = oxide_core::translate::detect_language(&plain);
                let from = det.lang.code().to_string();
                let to = if a.value.is_empty() { "en".to_string() } else { a.value.clone() };
                if provider == "google" {
                    if kind == "private" {
                        sh.snap.lock().unwrap().notice =
                            "Google Translate is never offered in private tabs.".into();
                    } else {
                        // Google is the default engine (product decision);
                        // privacy warning in Settings/Translate UI, and
                        // never in private/Tor tabs (gate above).
                        let sh2 = sh.clone();
                        std::thread::spawn(move || {
                            let encoded: String = plain.chars().take(3500)
                                .flat_map(|c| {
                                    if c.is_ascii_alphanumeric() || "-_.~".contains(c) {
                                        vec![c]
                                    } else {
                                        c.to_string().bytes()
                                            .flat_map(|b| format!("%{b:02X}").chars().collect::<Vec<_>>())
                                            .collect()
                                    }
                                }).collect();
                            let url = format!(
                                "https://translate.googleapis.com/translate_a/single?client=gtx&sl={from}&tl={to}&dt=t&q={encoded}");
                            let out = std::process::Command::new("curl")
                                .args(["-fsSL", "--max-time", "15", &url]).output();
                            let text = out.ok().filter(|o| o.status.success())
                                .and_then(|o| serde_json::from_slice::<serde_json::Value>(&o.stdout).ok())
                                .and_then(|v| v.get(0).and_then(|a| a.as_array()).map(|parts|
                                    parts.iter().filter_map(|part|
                                        part.get(0).and_then(|s| s.as_str()))
                                        .collect::<Vec<_>>().join("")));
                            match text {
                                Some(text) => {
                                    sh2.snap.lock().unwrap().translate_json = format!(
                                        "{{\"from\":\"{}\",\"to\":\"{}\",\"text\":\"{}\",\"coverage\":1,\"engine\":\"google\",\"status\":\"done\"}}",
                                        esc(&from), esc(&to), esc(&text));
                                }
                                None => sh2.snap.lock().unwrap().notice =
                                    "Google Translate failed; page left unchanged.".into(),
                            }
                        });
                        sh.snap.lock().unwrap().notice =
                            "Translating with Google — page text is sent to Google.".into();
                    }
                } else {
                    let pairs: Vec<String> = if from == to { Vec::new() }
                        else if from == "en" || to == "en" {
                            vec![format!("{from}-{to}")]
                        } else {
                            vec![format!("{from}-en"), format!("en-{to}")]
                        };
                    let root = sh.cfg.profile.join("bergamot");
                    let ready = root.join("engine/bergamot-translator.wasm").exists()
                        && pairs.iter().all(|pair|
                            root.join(pair).join("pack.json").exists());
                    if ready && !pairs.is_empty() {
                        let token = new_token();
                        translate_jobs().lock().unwrap().insert(token.clone(),
                            (from.clone(), to.clone(), pairs, plain));
                        sh.snap.lock().unwrap().translate_json = format!(
                            "{{\"from\":\"{}\",\"to\":\"{}\",\"engine\":\"bergamot\",\"status\":\"translating\"}}",
                            esc(&from), esc(&to));
                        add_tab("standard",
                            &format!("http://127.0.0.1:{}/ui/bergamot.html?token={token}",
                                     sh.cfg.port),
                            "Bergamot translation", true);
                    } else {
                        // Honest fallback: glossary, labelled as such.
                        let tr = oxide_core::translate::translate_local(&plain, det.lang);
                        log("FEATURE", format!("translate glossary fallback from={from} pairs={pairs:?} coverage={:.0}%",
                            tr.coverage() * 100.0));
                        sh.snap.lock().unwrap().translate_json = format!(
                            "{{\"from\":\"{}\",\"to\":\"{}\",\"text\":\"{}\",\"coverage\":{},\"engine\":\"local-glossary\",\"status\":\"done\"}}",
                            esc(&from), esc(&to), esc(&tr.text), tr.coverage());
                        if !pairs.is_empty() {
                            sh.snap.lock().unwrap().notice = format!(
                                "Install Bergamot pack(s) {} for offline translation; used local glossary meanwhile.",
                                pairs.join(" + "));
                        }
                    }
                }
            }
            "vaultCreate" => {
                match Vault::create(&feat_path(sh, "vault.json"), &a.value) {
                    Ok(v) => { VAULT.with(|cell| *cell.borrow_mut() = Some(v));
                        log("FEATURE", "vault created+unlocked".into()); }
                    Err(e) => sh.snap.lock().unwrap().notice = format!("Vault: {e}"),
                }
                refresh_features(sh);
            }
            "vaultUnlock" => {
                let r = Vault::open_locked(&feat_path(sh, "vault.json"))
                    .and_then(|mut v| v.unlock(&a.value).map(|_| v));
                match r {
                    Ok(v) => { VAULT.with(|cell| *cell.borrow_mut() = Some(v));
                        log("FEATURE", "vault unlocked".into()); }
                    Err(e) => sh.snap.lock().unwrap().notice = format!("Vault: {e}"),
                }
                refresh_features(sh);
            }
            "vaultLock" => {
                VAULT.with(|cell| if let Some(v) = cell.borrow_mut().as_mut() { v.lock(); });
                refresh_features(sh);
            }
            "vaultAddLogin" => {
                let r = VAULT.with(|cell| {
                    let mut cell = cell.borrow_mut();
                    match cell.as_mut() {
                        Some(v) => v.add_login(&a.input, &a.input, &a.key, &a.value)
                            .and_then(|id| v.save().map(|_| id)),
                        None => Err(oxide_core::DataError::Invalid("vault locked".into())),
                    }
                });
                match r {
                    Ok(id) => log("FEATURE", format!("vault login added id={id}")),
                    Err(e) => sh.snap.lock().unwrap().notice = format!("Vault: {e}"),
                }
                refresh_features(sh);
            }
            "extensionInstall" => {
                if !developer_mode(sh) {
                    sh.snap.lock().unwrap().notice =
                        "Turn on Developer mode (top right of Extensions) to load unpacked or packed extensions.".into();
                    refresh_features(sh);
                } else if PathBuf::from(&a.input).is_file() {
                    // Packed .zip / .crx (Chrome developer mode).
                    match install_packed_extension(sh, &PathBuf::from(&a.input)) {
                        Ok(msg) => sh.snap.lock().unwrap().notice = msg,
                        Err(e) => sh.snap.lock().unwrap().notice =
                            format!("Packed extension: {e}"),
                    }
                    refresh_features(sh);
                } else {
                let dir = PathBuf::from(&a.input);
                let manifest_path = if dir.is_dir() { dir.join("manifest.json") } else { dir.clone() };
                match std::fs::read_to_string(&manifest_path)
                    .map_err(|e| e.to_string())
                    .and_then(|t| parse_manifest(&t).map_err(|e| e.to_string())) {
                    Ok(manifest) => {
                        let mut reg = load_extensions(sh);
                        match reg.install(manifest, now_ms()) {
                            Ok(id) => {
                                let _ = reg.save(&feat_path(sh, "extensions.json"));
                                // Remember unpacked path for --load-extension.
                                let paths_file = feat_path(sh, "extension-paths.json");
                                let mut map: std::collections::HashMap<String, String> =
                                    std::fs::read_to_string(&paths_file).ok()
                                        .and_then(|t| serde_json::from_str(&t).ok())
                                        .unwrap_or_default();
                                map.insert(id.clone(),
                                    manifest_path.parent().unwrap_or(&dir)
                                        .display().to_string());
                                let _ = std::fs::write(&paths_file,
                                    serde_json::to_string(&map).unwrap_or_default());
                                log("FEATURE", format!("extension installed id={id} (loads on restart)"));
                                sh.snap.lock().unwrap().notice =
                                    "Extension installed — restart Oxide to load it.".into();
                            }
                            Err(e) => sh.snap.lock().unwrap().notice = format!("Extension: {e}"),
                        }
                    }
                    Err(e) => sh.snap.lock().unwrap().notice =
                        format!("Extension manifest: {e}"),
                }
                refresh_features(sh);
                }
            }
            "extensionToggle" => {
                let mut reg = load_extensions(sh);
                let (cur, is_getrix) = reg.get(&a.input)
                    .map(|r| (r.enabled, is_getrix_name(&r.manifest.name)))
                    .unwrap_or((false, false));
                let next = match a.value.as_str() { "1" => true, "0" => false, _ => !cur };
                let _ = reg.set_enabled(&a.input, next);
                let _ = reg.save(&feat_path(sh, "extensions.json"));
                if is_getrix {
                    sh.snap.lock().unwrap().settings.extra.insert(
                        GETRIX_SETTING_KEY.into(), next.to_string());
                    persist(sh);
                }
                sh.snap.lock().unwrap().notice =
                    "Extension change applies on restart.".into();
                refresh_features(sh);
            }
            "extensionRemove" => {
                let mut reg = load_extensions(sh);
                let is_getrix = reg.get(&a.input)
                    .map(|r| is_getrix_name(&r.manifest.name)).unwrap_or(false);
                if is_getrix {
                    // Bundled with Oxide: removing = turning it off.
                    // The record stays (disabled) so it can be turned
                    // back on; seeding respects the setting.
                    let _ = reg.set_enabled(&a.input, false);
                    let _ = reg.save(&feat_path(sh, "extensions.json"));
                    sh.snap.lock().unwrap().settings.extra.insert(
                        GETRIX_SETTING_KEY.into(), "false".into());
                    persist(sh);
                    sh.snap.lock().unwrap().notice =
                        "Bundled Getrix extension turned off — restart Oxide to apply. Turn it back on in Settings or Extensions.".into();
                } else {
                    let _ = reg.remove(&a.input);
                    let _ = reg.save(&feat_path(sh, "extensions.json"));
                    if is_valid_extension_id(&a.input) {
                        let _ = std::fs::remove_file(sh.cfg.profile.join(
                            format!("standard/Default/External Extensions/{}.json", a.input)));
                        let _ = std::fs::remove_file(sh.cfg.profile.join(
                            format!("webstore-crx/{}.crx", a.input)));
                    }
                }
                refresh_features(sh);
            }

            "extensionPack" => {
                if !developer_mode(sh) {
                    sh.snap.lock().unwrap().notice =
                        "Turn on Developer mode to pack an extension.".into();
                } else {
                    let dir = PathBuf::from(&a.input);
                    let root = if dir.is_file() {
                        dir.parent().map(|x| x.to_path_buf()).unwrap_or(dir.clone())
                    } else { dir.clone() };
                    let result = (|| -> Result<String, String> {
                        let text = std::fs::read_to_string(root.join("manifest.json"))
                            .map_err(|e| e.to_string())?;
                        let manifest = parse_manifest(&text)
                            .map_err(|e| e.to_string())?;
                        let mut files = Vec::new();
                        collect_extension_files(&root, &root, &mut files)?;
                        files.sort_by(|a, b| a.0.cmp(&b.0));
                        let zip = zip_pack(&files).map_err(|e| e.to_string())?;
                        let slug: String = manifest.name.chars()
                            .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
                            .collect();
                        let out_dir = sh.cfg.profile.join("packed-extensions");
                        let _ = std::fs::create_dir_all(&out_dir);
                        let out = out_dir.join(format!(
                            "{}-{}.zip", slug.trim_matches('-'), manifest.version));
                        std::fs::write(&out, &zip).map_err(|e| e.to_string())?;
                        Ok(format!("Packed {} {} ({} files) to {} — load it with Load packed. Oxide packs a .zip; a signed .crx needs your own key.",
                            manifest.name, manifest.version, files.len(),
                            out.display()))
                    })();
                    sh.snap.lock().unwrap().notice = match result {
                        Ok(m) => m, Err(e) => format!("Pack extension: {e}"),
                    };
                }
                refresh_features(sh);
            }
            "extensionUpdate" => {
                if !developer_mode(sh) {
                    sh.snap.lock().unwrap().notice =
                        "Turn on Developer mode to update extensions.".into();
                    refresh_features(sh);
                } else {
                    // Web Store extensions: re-download signed CRX.
                    // Unpacked: re-read manifest from its folder.
                    let reg = load_extensions(sh);
                    let store_ids: Vec<String> = reg.list().iter()
                        .filter(|r| is_valid_extension_id(&r.id))
                        .map(|r| r.id.clone()).collect();
                    let paths = extension_paths_map(&sh.cfg.profile);
                    let mut reg2 = load_extensions(sh);
                    let mut reloaded = 0;
                    for r in reg.list() {
                        if let Some(dir) = paths.get(&r.id) {
                            if let Ok(text) = std::fs::read_to_string(
                                Path::new(dir).join("manifest.json")) {
                                if let Ok(m) = parse_manifest(&text) {
                                    let _ = reg2.install_with_id(&r.id, m, now_ms())
                                        .or_else(|_| reg2.install(
                                            parse_manifest(&text).unwrap(), now_ms()));
                                    reloaded += 1;
                                }
                            }
                        }
                    }
                    let _ = reg2.save(&feat_path(sh, "extensions.json"));
                    sh.snap.lock().unwrap().notice = format!(
                        "Updating {} Web Store extension(s) from Google and reloaded {} unpacked — restart Oxide to apply.",
                        store_ids.len(), reloaded);
                    let sh2 = sh.clone();
                    std::thread::spawn(move || {
                        for id in store_ids {
                            if let Some(url) = crx_download_url(&id) {
                                let dest = sh2.cfg.profile
                                    .join(format!("webstore-crx/{id}.crx"));
                                let _ = std::fs::create_dir_all(
                                    dest.parent().unwrap());
                                let ok = std::process::Command::new("curl")
                                    .args(["-fsSL", "--max-time", "120",
                                           "--max-filesize", "67108864", "-o"])
                                    .arg(&dest).arg(&url)
                                    .status().map(|st| st.success())
                                    .unwrap_or(false);
                                if ok {
                                    if let Ok(bytes) = std::fs::read(&dest) {
                                        if let Ok(mut m) = crx_manifest_json(&bytes)
                                            .and_then(|t| parse_manifest(&t)) {
                                            m.name = crx_resolve_localized(&bytes,
                                                m.default_locale.as_deref(), &m.name);
                                            let mut reg = load_extensions(&sh2);
                                            let _ = reg.install_with_id(&id, m, now_ms());
                                            let _ = reg.save(&feat_path(&sh2, "extensions.json"));
                                        }
                                    }
                                }
                            }
                        }
                        refresh_features(&sh2);
                    });
                    refresh_features(sh);
                }
            }
            "extensionReload" => {
                // Re-read an unpacked extension's manifest (Chrome's
                // reload button); code loads fresh on restart in CEF.
                let paths = extension_paths_map(&sh.cfg.profile);
                let mut done = false;
                if let Some(dir) = paths.get(&a.input) {
                    if let Ok(text) = std::fs::read_to_string(
                        Path::new(dir).join("manifest.json")) {
                        if let Ok(m) = parse_manifest(&text) {
                            let mut reg = load_extensions(sh);
                            let _ = reg.install_with_id(&a.input, m.clone(), now_ms())
                                .or_else(|_| reg.install(m, now_ms()));
                            let _ = reg.save(&feat_path(sh, "extensions.json"));
                            done = true;
                        }
                    }
                }
                sh.snap.lock().unwrap().notice = if done {
                    "Extension reloaded from its folder — restart Oxide to run the new code.".into()
                } else {
                    "Reload applies to unpacked extensions loaded from a folder.".into()
                };
                refresh_features(sh);
            }
            "extensionSiteAccess" => {
                let access = match a.key.as_str() {
                    "click" => SiteAccess::OnClick,
                    "specific" => SiteAccess::OnSpecificSites(
                        a.value.split(',').map(|x| x.trim().to_string())
                            .filter(|x| !x.is_empty()).collect()),
                    _ => SiteAccess::OnAllSites,
                };
                let mut reg = load_extensions(sh);
                let ok = reg.set_site_access(&a.input, access).is_ok();
                let _ = reg.save(&feat_path(sh, "extensions.json"));
                sh.snap.lock().unwrap().notice = if ok {
                    "Site access saved — restart Oxide to apply.".into()
                } else { "Extension not found.".into() };
                refresh_features(sh);
            }
            "syncGenerate" => {
                let phrase = generate_phrase();
                // Phrase shown once via notice; never persisted in plain.
                sh.snap.lock().unwrap().notice =
                    format!("Sync phrase (write it down, shown once): {phrase}");
                sh.snap.lock().unwrap().sync_json =
                    "{\"phraseSet\":true}".into();
                log("FEATURE", "sync phrase generated".into());
            }
            "syncExport" => {
                let mut state = SyncState::new("oxide-desktop");
                {
                    let snap = sh.snap.lock().unwrap();
                    for b in &snap.bookmarks {
                        state.upsert(RecordKind::Bookmark, &b.url, &b.title, (b.ts * 1000) as i64);
                    }
                    for h in snap.history.iter().take(200) {
                        state.upsert(RecordKind::History, &h.url, &h.title, (h.ts * 1000) as i64);
                    }
                }
                match export_bundle(&state, &a.value) {
                    Ok(bytes) => {
                        let f = feat_path(sh, "sync-bundle.bin");
                        let _ = std::fs::write(&f, &bytes);
                        log("FEATURE", format!("sync bundle exported bytes={}", bytes.len()));
                        sh.snap.lock().unwrap().notice =
                            format!("Encrypted sync bundle written: {}", f.display());
                        sh.snap.lock().unwrap().sync_json =
                            format!("{{\"phraseSet\":true,\"lastExportMs\":{}}}", now_ms());
                    }
                    Err(e) => sh.snap.lock().unwrap().notice = format!("Sync: {e}"),
                }
            }
            "syncImport" => {
                let bytes = std::fs::read(feat_path(sh, "sync-bundle.bin")).unwrap_or_default();
                match import_bundle(&bytes, &a.value) {
                    Ok(incoming) => {
                        let mut merged = 0;
                        let mut snap = sh.snap.lock().unwrap();
                        for r in incoming.visible(RecordKind::Bookmark) {
                            if !snap.bookmarks.iter().any(|b| b.url == r.key) {
                                snap.bookmarks.push(Entry { url: r.key.clone(),
                                    title: r.value.clone(), ts: now() });
                                merged += 1;
                            }
                        }
                        log("FEATURE", format!("sync import merged_bookmarks={merged}"));
                        snap.notice = format!("Sync import merged {merged} bookmarks.");
                    }
                    Err(e) => sh.snap.lock().unwrap().notice = format!("Sync: {e}"),
                }
                persist(sh);
            }
            "preload" => {
                // DNS prefetch on omnibox intent: resolve host in the
                // background so navigation skips the lookup. No fetch.
                let host = host_of(&a.input);
                if host.contains('.') {
                    std::thread::spawn(move || {
                        use std::net::ToSocketAddrs;
                        let _ = format!("{host}:443").to_socket_addrs()
                            .map(|mut it| it.next());
                    });
                }
            }
            "uiShortcut" => {
                // Dispatch into chrome UI (window.oxideShortcut in app.js).
                let name = a.kind.clone();
                let arg = a.input.clone();
                UI.with(|ui| {
                    let ui = ui.borrow();
                    if let Some(chrome) = &ui.chrome {
                        if let Some(b) = chrome.browser() {
                            if let Some(f) = b.main_frame() {
                                f.execute_java_script(
                                    Some(&CefString::from(format!(
                                        "window.oxideShortcut&&window.oxideShortcut('{name}',{})",
                                        serde_json::to_string(&arg).unwrap_or_else(|_| "\"\"".into())).as_str())),
                                    Some(&CefString::from("oxide://chrome")), 0);
                            }
                        }
                    }
                });
            }
            "setChromeHeight" => {
                let h: i32 = a.value.parse().unwrap_or(96);
                CHROME_H.store(h.clamp(96, 560), std::sync::atomic::Ordering::Relaxed);
                UI.with(|ui| {
                    let ui = ui.borrow();
                    if let Some(panel) = &ui.chrome_panel {
                        let b = panel.bounds();
                        panel.set_bounds(Some(&Rect {
                            x: b.x, y: b.y, width: b.width,
                            height: CHROME_H.load(
                                std::sync::atomic::Ordering::Relaxed),
                        }));
                        panel.layout();
                    }
                    if let Some(window) = &ui.window { window.layout(); }
                });
            }
            "reopenTab" => {
                if !a.input.is_empty() {
                    add_tab("standard", &a.input, "", true);
                }
            }
            "duplicateTab" => {
                let src = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.id == tab)
                    .map(|t| (t.kind.clone(), t.url.clone(), t.title.clone(), t.space_id));
                if let Some((kind, url, title, space)) = src {
                    let url = if url.starts_with("oxide://") {
                        resolve_input(sh, &url)
                    } else { url };
                    let id = add_tab(&kind, &url, &title, true);
                    adopt_tab_space(sh, id, space);
                }
            }
            "pinTab" => {
                let pinned = a.value == "1";
                {
                    let mut snap = sh.snap.lock().unwrap();
                    if let Some(t) = snap.tabs.iter_mut().find(|t| t.id == tab) {
                        t.pinned = pinned;
                    }
                    snap.notice = if pinned { "Tab pinned.".into() }
                        else { "Tab unpinned.".into() };
                }
                persist(sh);
            }
            "burn" => {
                // History/download list clear natively; cookies/cache
                // clear through CEF request contexts (global + private
                // + containers) with async completion notice.
                let want = |k: &str| a.value.split(',').any(|x| x == k);
                let mut done: Vec<&str> = Vec::new();
                {
                    let mut snap = sh.snap.lock().unwrap();
                    if want("history") {
                        snap.history.clear();
                        snap.favicons = FaviconCache::new();
                        for t in snap.tabs.iter_mut() { t.favicon.clear(); }
                        done.push("history + favicon cache");
                    }
                    if want("downloads") { snap.downloads.clear(); done.push("download list"); }
                }
                persist(sh);
                let summary = format!("Burned {}.",
                    if done.is_empty() { "nothing".into() } else { done.join(" + ") });
                if want("cookies") || want("cache") {
                    burn_contexts(sh, want("cookies"), want("cache"), summary, false);
                } else {
                    sh.snap.lock().unwrap().notice = summary;
                }
            }
            "burnRetry" => {
                let want = |k: &str| a.value.split(',').any(|x| x == k);
                burn_contexts(sh, want("cookies"), want("cache"),
                    a.input.clone(), true);
            }
            // ---- find / zoom / print (bridge: findInPage/stopFind/
            // setZoom/printPage) ----
            "findInPage" => {
                let query = a.input.clone();
                if query.is_empty() {
                    handle_action(sh, Action { name: "stopFind".into(), tab,
                        input: String::new(), kind: String::new(),
                        key: String::new(), value: String::new() });
                } else if let Some(host) = tab_browser(tab).and_then(|b| b.host()) {
                    let find_next = LAST_FIND.with(|m| {
                        let mut m = m.borrow_mut();
                        let same = m.get(&tab).map(|q| q == &query).unwrap_or(false);
                        m.insert(tab, query.clone());
                        same
                    });
                    host.find(Some(&CefString::from(query.as_str())),
                        if a.value == "0" { 0 } else { 1 }, 0,
                        if find_next { 1 } else { 0 });
                }
            }
            "findNext" => {
                let query = LAST_FIND.with(|m| m.borrow().get(&tab).cloned());
                if let (Some(query), Some(host)) =
                    (query, tab_browser(tab).and_then(|b| b.host())) {
                    host.find(Some(&CefString::from(query.as_str())),
                        if a.value == "0" { 0 } else { 1 }, 0, 1);
                } else {
                    // No active search: open the find bar instead.
                    handle_action(sh, Action { name: "uiShortcut".into(), tab: 0,
                        input: String::new(), kind: "find".into(),
                        key: String::new(), value: String::new() });
                }
            }
            "stopFind" => {
                LAST_FIND.with(|m| { m.borrow_mut().remove(&tab); });
                if let Some(host) = tab_browser(tab).and_then(|b| b.host()) {
                    host.stop_finding(1);
                }
                sh.snap.lock().unwrap().find_json = String::new();
            }
            "setZoom" => {
                // Bridge sends percent (50..300 in the UI ladder).
                let percent: f64 = a.value.parse().unwrap_or(100.0);
                let percent = percent.clamp(25.0, 500.0);
                if let Some(host) = tab_browser(tab).and_then(|b| b.host()) {
                    // CEF zoom level: factor = 1.2^level.
                    host.set_zoom_level((percent / 100.0).ln() / 1.2f64.ln());
                    log("ZOOM", format!("tab={tab} percent={percent}"));
                }
            }
            "printPage" => {
                match tab_browser(tab).and_then(|b| b.host()) {
                    Some(host) => {
                        host.print();
                        log("PRINT", format!("tab={tab} print requested"));
                    }
                    None => sh.snap.lock().unwrap().notice =
                        "Nothing to print in this tab.".into(),
                }
            }
            // ---- Task C: media / screenshot / update / task mgr ----
            "muteTab" => {
                match tab_browser(tab).and_then(|b| b.host()) {
                    Some(host) => {
                        let target = match a.value.as_str() {
                            "1" | "true" => true,
                            "0" | "false" => false,
                            _ => host.is_audio_muted() == 0, // toggle
                        };
                        host.set_audio_muted(if target { 1 } else { 0 });
                        let actual = host.is_audio_muted() != 0;
                        if let Some(t) = sh.snap.lock().unwrap().tabs.iter_mut()
                            .find(|t| t.id == tab) { t.muted = actual; }
                        log("MEDIA", format!("mute tab={tab} muted={actual}"));
                    }
                    None => sh.snap.lock().unwrap().notice =
                        "No live tab to mute.".into(),
                }
            }
            "mediaPlayPause" => {
                if let Some(frame) = tab_browser(tab).and_then(|b| b.main_frame()) {
                    frame.execute_java_script(Some(&CefString::from(
                        "(function(){var els=[...document.querySelectorAll('video,audio')];\
                         var p=els.find(e=>!e.paused&&!e.ended);\
                         if(p){p.pause();}else{var q=els[0];if(q)q.play().catch(()=>{});}})()")),
                        Some(&CefString::from("oxide://media-toggle")), 0);
                    log("MEDIA", format!("play/pause toggle tab={tab}"));
                }
            }
            "mediaControl" => {
                // Chrome media-controls parity: play/pause, next/prev
                // (MediaSession handlers first, then site buttons),
                // seek, mute, picture-in-picture. Runs in the media
                // tab, not necessarily the active tab.
                let target = if a.tab != 0 { a.tab } else { tab };
                let seek = a.value.parse::<f64>().unwrap_or(0.0);
                let js = match a.input.as_str() {
                    "play" => "var els=[...document.querySelectorAll('video,audio')].filter(e=>e.currentSrc||e.srcObject);var e=els.slice().sort((a,b)=>(isFinite(b.duration)?b.duration:0)-(isFinite(a.duration)?a.duration:0))[0];if(e)e.play().catch(()=>{});".to_string(),
                    "pause" => "document.querySelectorAll('video,audio').forEach(e=>e.pause());".to_string(),
                    "next" | "prev" => format!(
                        "var ms=navigator.mediaSession;var done=false;\
                         try{{if(ms&&ms._oxideHandlers&&ms._oxideHandlers['{}']){{ms._oxideHandlers['{}']();done=true;}}}}catch(e){{}}\
                         if(!done){{var sels={};var b=document.querySelector(sels);if(b)b.click();}}",
                        if a.input == "next" { "nexttrack" } else { "previoustrack" },
                        if a.input == "next" { "nexttrack" } else { "previoustrack" },
                        if a.input == "next" {
                            "'.ytp-next-button,[aria-label=\"Next\"],[data-testid=\"control-button-skip-forward\"],.next-button'"
                        } else {
                            "'.ytp-prev-button,[aria-label=\"Previous\"],[data-testid=\"control-button-skip-back\"],.prev-button'"
                        }),
                    "seek" => format!(
                        "var els=[...document.querySelectorAll('video,audio')].filter(e=>e.currentSrc||e.srcObject);var e=els.find(x=>!x.paused)||els.slice().sort((a,b)=>(isFinite(b.duration)?b.duration:0)-(isFinite(a.duration)?a.duration:0))[0];\
                         if(e&&isFinite(e.duration))e.currentTime=Math.max(0,Math.min(e.duration,{}));", seek),
                    "seekBy" => format!(
                        "var els=[...document.querySelectorAll('video,audio')].filter(e=>e.currentSrc||e.srcObject);var e=els.find(x=>!x.paused)||els[0];if(e)e.currentTime=Math.max(0,e.currentTime+({}));", seek),
                    "pip" => "var v=document.querySelector('video');\
                        if(v){if(document.pictureInPictureElement)document.exitPictureInPicture().catch(()=>{});\
                        else if(v.requestPictureInPicture)v.requestPictureInPicture().catch(()=>{});}".to_string(),
                    _ => String::new(),
                };
                if !js.is_empty() {
                    if let Some(frame) = tab_browser(target).and_then(|b| b.main_frame()) {
                        frame.execute_java_script(
                            Some(&CefString::from(format!("(function(){{{js}}})()").as_str())),
                            Some(&CefString::from("oxide://media-control")), 0);
                        log("MEDIA", format!("control {} tab={target}", a.input));
                    }
                }
            }
            "profileSwitch" => {
                // Local profiles, no account: each profile is its own
                // folder beside the current one; switching opens a
                // new Oxide window on that folder (Chrome model).
                let name: String = a.input.trim().chars().take(40).collect();
                let slug: String = name.to_ascii_lowercase().chars()
                    .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
                    .collect();
                let slug = slug.trim_matches('-').to_string();
                if slug.is_empty() {
                    sh.snap.lock().unwrap().notice = "Give the profile a name first.".into();
                } else {
                    let base = sh.cfg.profile.parent()
                        .map(|x| x.to_path_buf())
                        .unwrap_or_else(|| PathBuf::from("."));
                    let dir = if slug == "default" { base.join("oxide-profile-default") }
                        else { base.join(format!("oxide-profile-{slug}")) };
                    let _ = std::fs::create_dir_all(&dir);
                    // Remember the profile list in this profile's settings.
                    {
                        let mut snap = sh.snap.lock().unwrap();
                        let mut list: Vec<String> = snap.settings.extra
                            .get("profiles").cloned().unwrap_or_default()
                            .split(',').map(|x| x.trim().to_string())
                            .filter(|x| !x.is_empty()).collect();
                        if !list.iter().any(|x| x.eq_ignore_ascii_case(&name)) {
                            list.push(name.clone());
                        }
                        snap.settings.extra.insert("profiles".into(), list.join(","));
                        snap.notice = format!(
                            "Opening profile \u{201c}{name}\u{201d} in a new Oxide window — its history, bookmarks, extensions and settings are separate and stay on this device.");
                    }
                    persist(sh);
                    if let Ok(exe) = std::env::current_exe() {
                        let _ = std::process::Command::new(exe)
                            .arg("--profile").arg(&dir)
                            .arg("--ui-dir").arg(&sh.cfg.ui_dir)
                            .spawn();
                    }
                }
            }
            "captureScreenshot" => {
                capture_screenshot(sh, tab, a.value != "viewport");
            }
            "checkForUpdate" => spawn_update_check(sh.clone()),
            "taskManager" => refresh_task_manager(sh),
            "setScriptBlocking" => {
                let host = host_of(&a.input);
                let host = if host.is_empty() {
                    a.input.trim().to_lowercase()
                } else { host };
                if host.is_empty() || !host.contains('.') && host != "localhost" {
                    sh.snap.lock().unwrap().notice =
                        "Script blocking needs a site host.".into();
                } else {
                    let block = a.value == "1" || a.value == "true";
                    {
                        let mut snap = sh.snap.lock().unwrap();
                        snap.script_off_sites.retain(|h| h != &host);
                        if block { snap.script_off_sites.push(host.clone()); }
                        snap.notice = if block {
                            format!("JavaScript blocked on {host} (reload the tab).")
                        } else {
                            format!("JavaScript allowed again on {host} (reload the tab).")
                        };
                    }
                    persist(sh);
                    // Unblocking needs an explicit DEFAULT reset;
                    // apply_content_settings only adds BLOCKs.
                    if !block {
                        let reset = |ctx: &RequestContext| {
                            for scheme in ["https", "http"] {
                                let url = format!("{scheme}://{host}");
                                ctx.set_content_setting(
                                    Some(&CefString::from(url.as_str())),
                                    Some(&CefString::from(url.as_str())),
                                    ContentSettingTypes::JAVASCRIPT,
                                    ContentSettingValues::DEFAULT);
                            }
                        };
                        if let Some(ctx) = request_context_get_global_context() {
                            reset(&ctx);
                        }
                        UI.with(|ui| {
                            let ui = ui.borrow();
                            if let Some(ctx) = &ui.priv_ctx { reset(ctx); }
                            for ctx in ui.container_ctx.values() { reset(ctx); }
                        });
                    }
                    apply_content_settings_all();
                    let matching: Vec<u64> = sh.snap.lock().unwrap().tabs.iter()
                        .filter(|t| host_of(&t.url) == host)
                        .map(|t| t.id).collect();
                    for tid in matching {
                        if let Some(browser) = tab_browser(tid) {
                            set_script_execution(&browser, tid, block);
                        }
                    }
                    log("CONTENT", format!("script blocking host={host} block={block}"));
                }
            }
            "dismissNotification" => {
                let id: u64 = a.input.parse().unwrap_or(0);
                sh.snap.lock().unwrap().notifications.retain(|n| n.id != id);
            }
            "clearNotifications" => {
                sh.snap.lock().unwrap().notifications.clear();
            }
            // ---- uBlock default ----
            "setUblockDefault" => {
                let Some(choice) = UblockDefault::from_str(&a.value) else {
                    log("EXT", format!("setUblockDefault: bad value {:?}", a.value));
                    return;
                };
                {
                    let mut snap = sh.snap.lock().unwrap();
                    snap.ublock_default = choice.as_str().into();
                    if choice == UblockDefault::On { snap.ublock_queued = false; }
                }
                persist(sh);
                let state = refresh_ublock(sh);
                match choice {
                    UblockDefault::On if !state.installed => {
                        queue_ublock_install(sh, true);
                    }
                    UblockDefault::On => sh.snap.lock().unwrap().notice =
                        "uBlock is on — Shield stands down while it is active.".into(),
                    UblockDefault::Off => sh.snap.lock().unwrap().notice =
                        if state.installed {
                            "uBlock default off — Shield is the active blocker \
                             again. uBlock itself stays installed until you \
                             remove or disable it in Extensions.".into()
                        } else {
                            "uBlock default off — Shield stays the blocker.".into()
                        },
                    UblockDefault::Never => maybe_queue_ublock_first_run(sh),
                }
                log("EXT", format!("setUblockDefault={} installed={} enabled={}",
                    choice.as_str(), state.installed, state.enabled));
            }
            "ublockRecheck" => { refresh_ublock(sh); }
            "ublockQueueCheck" => maybe_queue_ublock_first_run(sh),
            // ---- keyboard-shortcut shell actions ----
            "cycleTab" => {
                let dir: i64 = a.value.parse().unwrap_or(1);
                let target = {
                    let snap = sh.snap.lock().unwrap();
                    // Cycle within the active Space's tabs only.
                    let ids: Vec<u64> = snap.tabs.iter()
                        .filter(|t| snap.active_space == 0
                            || t.space_id == snap.active_space)
                        .map(|t| t.id).collect();
                    if ids.is_empty() { 0 } else {
                        let i = ids.iter().position(|id| *id == snap.active)
                            .unwrap_or(0) as i64;
                        let n = ids.len() as i64;
                        ids[(((i + dir) % n) + n) as usize % ids.len()]
                    }
                };
                if target != 0 {
                    handle_action(sh, Action { name: "activateTab".into(),
                        tab: target, input: String::new(), kind: String::new(),
                        key: String::new(), value: String::new() });
                }
            }
            "activateTabIndex" => {
                let n: usize = a.value.parse().unwrap_or(0);
                let target = {
                    let snap = sh.snap.lock().unwrap();
                    // Number keys address the active Space's strip.
                    let ids: Vec<u64> = snap.tabs.iter()
                        .filter(|t| snap.active_space == 0
                            || t.space_id == snap.active_space)
                        .map(|t| t.id).collect();
                    if n == 9 { ids.last().copied() }
                    else if n >= 1 { ids.get(n - 1).copied() }
                    else { None }
                };
                if let Some(target) = target {
                    handle_action(sh, Action { name: "activateTab".into(),
                        tab: target, input: String::new(), kind: String::new(),
                        key: String::new(), value: String::new() });
                }
            }
            "moveTab" => {
                let dir: i64 = a.value.parse().unwrap_or(1);
                let mut snap = sh.snap.lock().unwrap();
                if let Some(i) = snap.tabs.iter().position(|t| t.id == snap.active) {
                    // Swap with the next tab in the same Space, skipping
                    // other Spaces' tabs interleaved in the full list.
                    let space = snap.tabs[i].space_id;
                    let mut j = i as i64 + dir;
                    while j >= 0 && (j as usize) < snap.tabs.len()
                        && snap.tabs[j as usize].space_id != space {
                        j += dir;
                    }
                    if j >= 0 && (j as usize) < snap.tabs.len() {
                        snap.tabs.swap(i, j as usize);
                    }
                }
                drop(snap);
                persist(sh);
            }
            "hardReload" => {
                if let Some(b) = tab_browser(tab) { b.reload_ignore_cache(); }
            }
            "viewSource" => {
                let url = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.id == tab).map(|t| t.url.clone())
                    .unwrap_or_default();
                if url.starts_with("http") {
                    add_tab("standard", &format!("view-source:{url}"), "Source", true);
                } else {
                    sh.snap.lock().unwrap().notice =
                        "View source works on web pages.".into();
                }
            }
            "inspect" => {
                if let Some(host) = tab_browser(tab).and_then(|b| b.host()) {
                    let mut client = DevToolsClient::new();
                    let settings = BrowserSettings {
                        background_color: 0xFF171310, ..Default::default() };
                    host.show_dev_tools(None, Some(&mut client),
                        Some(&settings), None);
                    log("CEF", format!("devtools tab={tab}"));
                }
            }
            "savePage" => {
                let url = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.id == tab).map(|t| t.url.clone())
                    .unwrap_or_default();
                if url.starts_with("http") {
                    if let Some(host) = tab_browser(tab).and_then(|b| b.host()) {
                        host.start_download(Some(&CefString::from(url.as_str())));
                    }
                } else {
                    sh.snap.lock().unwrap().notice =
                        "Nothing to download in this tab.".into();
                }
            }
            "openFile" => {
                sh.snap.lock().unwrap().notice =
                    "Open file is not wired yet — drag a file in or type its path.".into();
            }
            "fullscreen" => {
                UI.with(|ui| {
                    if let Some(window) = &ui.borrow().window {
                        let now = window.is_fullscreen() != 0;
                        window.set_fullscreen(if now { 0 } else { 1 });
                    }
                });
            }
            "quit" => {
                persist(sh);
                log("CEF", "quit (shortcut)".into());
                quit_message_loop();
            }
            "permissionTimeout" => {
                let id: u64 = a.input.parse().unwrap_or(0);
                if let Some(p) = PENDING_PERMS.with(|m| m.borrow_mut().remove(&id)) {
                    match p.cb {
                        PendingPerm::Prompt(cb) => cb.cont(PermissionRequestResult::DISMISS),
                        PendingPerm::Media(cb, _) => cb.cancel(),
                    }
                    sh.snap.lock().unwrap().permission_prompt_json = "null".into();
                    log("PERM", format!("prompt id={id} timed out; dismissed"));
                }
            }
            "permissionDecision" => {
                let id: u64 = a.input.parse().unwrap_or(0);
                let allow = a.value == "allow";
                let remember = a.kind == "remember";
                let pending = PENDING_PERMS.with(|m| m.borrow_mut().remove(&id));
                sh.snap.lock().unwrap().permission_prompt_json = "null".into();
                if let Some(p) = pending {
                    if remember {
                        let profile = profile_kind_of(sh, p.tab);
                        let decision = if allow { PermissionDecision::Allow }
                            else { PermissionDecision::Block };
                        {
                            let mut perms = sh.cfg.permissions.lock().unwrap();
                            for k in &p.kinds {
                                perms.set(profile, &p.origin, *k, decision, now_ms());
                            }
                            if profile.persists_to_disk() {
                                let _ = perms.save_to(&sh.cfg.profile.join("site-permissions.json"));
                            }
                        }
                    }
                    match p.cb {
                        PendingPerm::Prompt(cb) => cb.cont(if allow {
                            PermissionRequestResult::ACCEPT
                        } else { PermissionRequestResult::DENY }),
                        PendingPerm::Media(cb, bits) => {
                            if allow { cb.cont(bits); } else { cb.cancel(); }
                        }
                    }
                    log("PERM", format!("decision id={id} allow={allow} remember={remember} origin={}", p.origin));
                }
            }
            "downloadMedia" => {
                // Only downloadable sniffed items; streams/blob/YouTube
                // are refused honestly (classifier already excluded).
                let item = sh.cfg.media.lock().unwrap().for_tab(tab).iter()
                    .find(|m| m.url == a.input).cloned();
                match item {
                    Some(m) if m.is_downloadable() => {
                        if let Some(host) = tab_browser(tab).and_then(|b| b.host()) {
                            host.start_download(Some(&CefString::from(m.url.as_str())));
                            sh.snap.lock().unwrap().notice = "Media download started.".into();
                        }
                    }
                    Some(m) => sh.snap.lock().unwrap().notice = format!(
                        "{} media is a stream/session item, not a direct download.",
                        m.kind.as_str()),
                    None => sh.snap.lock().unwrap().notice =
                        "That media item is no longer on this page.".into(),
                }
            }
            "shieldListToggle" => {
                let enabled = a.value == "1" || a.value == "true";
                let mut disabled: Vec<String> = sh.snap.lock().unwrap()
                    .settings.extra.get("disabledFilterLists")
                    .map(|v| v.split(',').filter(|s| !s.is_empty())
                        .map(str::to_string).collect()).unwrap_or_default();
                let mut sel = ListSelection::from_disabled(disabled.iter());
                if sel.set_enabled(&a.input, enabled) {
                    disabled = sel.disabled_files().to_vec();
                    sh.snap.lock().unwrap().settings.extra.insert(
                        "disabledFilterLists".into(), disabled.join(","));
                    persist(sh);
                    // Rebuild engine + cosmetic from enabled lists only.
                    let _ = std::fs::remove_file(sh.cfg.profile.join("shield-engine.meta"));
                    if !sh.cfg.shield_stand_down.load(std::sync::atomic::Ordering::Relaxed) {
                        let (shield, n) = load_shield(&sh.cfg.profile);
                        *sh.cfg.shield.write().unwrap() = shield;
                        *sh.cfg.shield_lists.write().unwrap() = n;
                        sh.cfg.shield_cache.lock().unwrap().clear();
                    }
                    spawn_filter_update(sh.clone());
                    sh.snap.lock().unwrap().notice = format!(
                        "Filter list {} {}.", a.input,
                        if enabled { "enabled" } else { "disabled" });
                    refresh_features(sh);
                }
            }
            "vaultAutofill" => {
                let (url, kind) = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.id == tab)
                    .map(|t| (t.url.clone(), t.kind.clone())).unwrap_or_default();
                if kind == "private" || !url.starts_with("https://") {
                    sh.snap.lock().unwrap().notice =
                        "Vault autofill needs an https page and is off in private tabs.".into();
                } else {
                    let cred = VAULT.with(|v| {
                        let v = v.borrow();
                        v.as_ref().filter(|vault| vault.is_unlocked())
                            .and_then(|vault| vault.autofill_candidates(&url).ok()
                                .and_then(|c| c.first().and_then(|i| match &i.kind {
                                    oxide_core::vault::VaultItemKind::Login {
                                        username, password, .. } =>
                                        Some((username.clone(), password.clone())),
                                    _ => None,
                                })))
                    });
                    match cred {
                        Some((user, pass)) => {
                            if let Some(frame) = tab_browser(tab)
                                .and_then(|b| b.main_frame()) {
                                // Fill only; never submit. Exact-origin
                                // candidate selection is in core.
                                let js = format!(r#"(function(u,p){{
                                  const set=(el,v)=>{{if(!el)return false;
                                    const d=Object.getOwnPropertyDescriptor(
                                      Object.getPrototypeOf(el),'value');
                                    if(d&&d.set)d.set.call(el,v);else el.value=v;
                                    el.dispatchEvent(new Event('input',{{bubbles:true}}));
                                    el.dispatchEvent(new Event('change',{{bubbles:true}}));
                                    return true;}};
                                  const pw=document.querySelector(
                                    'input[type="password"]:not([disabled])');
                                  let user=null;
                                  if(pw&&pw.form) user=pw.form.querySelector(
                                    'input[type="email"],input[name*="user" i],input[name*="login" i],input[type="text"]');
                                  if(!user) user=document.querySelector(
                                    'input[type="email"],input[autocomplete="username"]');
                                  set(user,u); set(pw,p);
                                }})({:?},{:?})"#, user, pass);
                                frame.execute_java_script(
                                    Some(&CefString::from(js.as_str())),
                                    Some(&CefString::from("oxide://vault")), 0);
                                log("VAULT", format!(
                                    "autofill injected exact-origin candidate url={url}"));
                                sh.snap.lock().unwrap().notice =
                                    "Vault login filled (not submitted).".into();
                                log("VAULT", format!("autofill tab={tab} origin={}", host_of(&url)));
                            }
                        }
                        None => sh.snap.lock().unwrap().notice =
                            "No unlocked vault login for this exact site.".into(),
                    }
                }
                refresh_features(sh);
            }
            "bergamotInstall" => {
                let pair = a.input.clone();
                let profile = sh.cfg.profile.clone();
                sh.snap.lock().unwrap().notice =
                    format!("Downloading Bergamot {pair} pack + engine…");
                std::thread::spawn(move || {
                    let msg = install_bergamot(&profile, &pair);
                    let sh = shared();
                    sh.snap.lock().unwrap().notice = msg;
                    refresh_features(&sh);
                });
            }
            "bergamotRemove" => {
                let dir = sh.cfg.profile.join("bergamot").join(&a.input);
                let ok = std::fs::remove_dir_all(&dir).is_ok();
                sh.snap.lock().unwrap().notice = if ok {
                    format!("Bergamot {} pack removed.", a.input)
                } else { format!("Bergamot {} pack was not installed.", a.input) };
                refresh_features(sh);
            }
            "makeDefaultBrowser" => {
                let msg = make_default_browser();
                sh.snap.lock().unwrap().default_browser_json = default_browser_json();
                sh.snap.lock().unwrap().notice = msg;
            }
            "syncDiscover" => {
                sh.snap.lock().unwrap().sync_json =
                    "{\"phraseSet\":false,\"discovering\":true,\"peers\":[]}".into();
                std::thread::spawn(|| {
                    let peers = discover_sync_peers();
                    let sh = shared();
                    sh.snap.lock().unwrap().sync_json = format!(
                        "{{\"phraseSet\":false,\"discovering\":false,\"peers\":[{}],\"status\":\"{} peer(s) found on this network\"}}",
                        peers.iter().map(|p| format!(
                            "{{\"name\":\"{}\",\"kind\":\"oxide\",\"status\":\"{}\"}}",
                            esc(&p.instance), esc(&p.host)))
                            .collect::<Vec<_>>().join(","),
                        peers.len());
                    log("SYNC", format!("discovered peers={}", peers.len()));
                });
            }
            "syncPairStart" => {
                // Generate phrase, listen + announce for one exchange.
                let phrase = oxide_core::sync_android::generate_phrase();
                save_sync_phrase(sh, &phrase);
                sh.snap.lock().unwrap().notice = format!(
                    "Sync pairing started. Enter this phrase on the other device: {phrase}");
                sh.snap.lock().unwrap().sync_json =
                    "{\"phraseSet\":true,\"status\":\"waiting for peer on same Wi-Fi\"}".into();
                let sh2 = sh.clone();
                std::thread::spawn(move || {
                    let msg = sync_pair_listen(&sh2, &phrase);
                    sh2.snap.lock().unwrap().notice = msg;
                });
            }
            "syncPairJoin" => {
                let phrase = a.input.clone();
                save_sync_phrase(sh, &phrase);
                sh.snap.lock().unwrap().sync_json =
                    "{\"phraseSet\":true,\"discovering\":true,\"status\":\"joining…\"}".into();
                let sh2 = sh.clone();
                std::thread::spawn(move || {
                    let msg = sync_pair_join(&sh2, &phrase);
                    sh2.snap.lock().unwrap().notice = msg;
                });
            }
            "sendToDevice" => {
                let url = a.input.clone();
                let title = if a.value.is_empty() { url.clone() } else { a.value.clone() };
                let tab_kind = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.id == tab).map(|t| t.kind.clone()).unwrap_or_default();
                if tab_kind == "private" {
                    sh.snap.lock().unwrap().notice =
                        "Send to device is unavailable in private/Tor tabs.".into();
                } else if !oxide_core::sync_android::is_web_url(
                    &serde_json::Value::String(url.clone()))
                    || host_of(&url).ends_with(".onion") {
                    sh.snap.lock().unwrap().notice =
                        "Only http/https pages can be sent to a device.".into();
                } else {
                    queue_sent_tab(sh, &url, &title);
                    match load_sync_phrase(sh) {
                        Some(phrase) => {
                            sh.snap.lock().unwrap().notice =
                                "Sending to your device on this Wi-Fi…".into();
                            let sh2 = sh.clone();
                            std::thread::spawn(move || {
                                let msg = sync_pair_join(&sh2, &phrase);
                                let msg = if msg.starts_with("No pairing") {
                                    // Phone may not be listening yet:
                                    // announce and wait for its Sync now.
                                    sh2.snap.lock().unwrap().notice =
                                        "Waiting for your device — open Oxide there and tap Sync now.".into();
                                    sync_pair_listen(&sh2, &phrase)
                                } else { msg };
                                sh2.snap.lock().unwrap().notice = msg;
                            });
                        }
                        None => {
                            sh.snap.lock().unwrap().notice =
                                "Queued. Pair a device first in Settings > LAN sync, then it will send on the next sync.".into();
                        }
                    }
                }
            }
            "openSentTab" => {
                if let Some(url) = sent_inbox_url(sh, &a.input) {
                    post_action(Action { name: "newTabUrl".into(), tab,
                        input: url, kind: String::new(),
                        key: String::new(), value: String::new() });
                }
            }
            "dismissSentTab" => { dismiss_sent_tab(sh, &a.input); }
            "tor" => {
                sh.snap.lock().unwrap().notice =
                    "Tor tabs arrive in Phase 3 after the Windows/RDP proof. \
                     No Tor network is started in this build.".into();
            }
            other => log("ACT", format!("unknown action {other}")),
        }
    }

    // ---------------- window delegate / contexts -----------------------
    wrap_panel_delegate! {
        struct ChromePanelDelegate {}
        impl ViewDelegate {
            fn preferred_size(&self, _view: Option<&mut View>) -> Size {
                // Width 0 collapses the chrome strip on Windows
                // frameless windows (RDP proof 2026-12-21); give a
                // real preferred width, box layout stretches it.
                Size { width: 1400, height: CHROME_H.load(std::sync::atomic::Ordering::Relaxed) }
            }
            fn minimum_size(&self, _view: Option<&mut View>) -> Size {
                Size { width: 320, height: CHROME_H.load(std::sync::atomic::Ordering::Relaxed) }
            }
            fn maximum_size(&self, _view: Option<&mut View>) -> Size {
                Size { width: 10000, height: CHROME_H.load(std::sync::atomic::Ordering::Relaxed) }
            }
        }
        impl PanelDelegate {}
    }
    wrap_panel_delegate! {
        struct ContentPanelDelegate {}
        impl ViewDelegate {}
        impl PanelDelegate {}
    }
    wrap_window_delegate! {
        struct WinDelegate {}
        impl ViewDelegate {}
        impl PanelDelegate {}
        impl WindowDelegate {
            fn on_window_created(&self, window: Option<&mut Window>) {
                let Some(window) = window else { return };
                let sh = shared();
                log("CEF", "window created".into());
                window.set_title(Some(&CefString::from("Oxide Browser")));
                let layout = window.set_to_box_layout(Some(&BoxLayoutSettings {
                    size: std::mem::size_of::<BoxLayoutSettings>(),
                    horizontal: 0, between_child_spacing: 0,
                    default_flex: 0,
                    cross_axis_alignment: AxisAlignment::STRETCH,
                    ..Default::default()
                }));
                UI.with(|ui| {
                    let mut ui = ui.borrow_mut();
                    ui.window = Some(window.clone());
                    ui.layout = layout;
                });
                // Chrome view (tabs + omnibox) on top.
                if let Some(chrome) = make_view(0, &ui_url(sh.cfg.port, "chrome"), "chrome", true) {
                    let mut pd = ChromePanelDelegate::new();
                    if let Some(panel) = panel_create(Some(&mut pd)) {
                        panel.set_to_fill_layout();
                        let mut v = View::from(&chrome);
                        panel.add_child_view(Some(&mut v));
                        let mut pv = View::from(&panel);
                        window.add_child_view(Some(&mut pv));
                        UI.with(|ui| {
                            let ui = ui.borrow();
                            if let Some(layout) = &ui.layout {
                                layout.set_flex_for_view(Some(&mut pv), 0);
                            }
                        });
                        UI.with(|ui| { ui.borrow_mut().chrome_panel = Some(panel); });
                    }
                    UI.with(|ui| { ui.borrow_mut().chrome = Some(chrome); });
                }
                // Content panel: horizontal box so split view shows two
                // live BrowserViews side by side (Phase 2).
                {
                    let mut pd = ContentPanelDelegate::new();
                    if let Some(panel) = panel_create(Some(&mut pd)) {
                        let content_layout = panel.set_to_box_layout(Some(&BoxLayoutSettings {
                            size: std::mem::size_of::<BoxLayoutSettings>(),
                            horizontal: 1, between_child_spacing: 2,
                            default_flex: 0,
                            cross_axis_alignment: AxisAlignment::STRETCH,
                            ..Default::default()
                        }));
                        let mut pv = View::from(&panel);
                        window.add_child_view(Some(&mut pv));
                        UI.with(|ui| {
                            let mut ui = ui.borrow_mut();
                            if let Some(layout) = &ui.layout {
                                layout.set_flex_for_view(Some(&mut pv), 1);
                            }
                            ui.content_layout = content_layout;
                            ui.content = Some(panel);
                        });
                    }
                }
                // Restore session (standard tabs) or onboarding/home.
                let restored: Vec<TabSnap> = {
                    let mut snap = sh.snap.lock().unwrap();
                    snap.next_tab = 0; // reissue same ids on restore
                    std::mem::take(&mut snap.tabs)
                };
                if !sh.snap.lock().unwrap().onboarded {
                    add_tab("standard", &ui_url(sh.cfg.port, "onboarding"), "Welcome", true);
                } else if restored.is_empty() {
                    add_tab("standard", &ui_url(sh.cfg.port, "home"), "Home", true);
                } else {
                    // Restore reissues tab ids; remap group/split
                    // assignments from persisted ids to live ids.
                    let mut id_map: Vec<(u64, u64)> = Vec::new();
                    let restored_active = sh.snap.lock().unwrap().active;
                    for t in restored.iter() {
                        let url = if t.url.starts_with("oxide://") {
                            resolve_input(&sh, &t.url)
                        } else { t.url.clone() };
                        let kind = if t.container_id > 0 {
                            ensure_container_ctx(t.container_id);
                            format!("container:{}", t.container_id)
                        } else { "standard".into() };
                        let new_id = add_tab(&kind, &url, &t.title, t.id == restored_active);
                        // add_tab defaults space/sleeping; restore them.
                        let mut snap = sh.snap.lock().unwrap();
                        if let Some(nt) = snap.tabs.iter_mut().find(|x| x.id == new_id) {
                            nt.space_id = t.space_id;
                            nt.sleeping = t.sleeping;
                            nt.container_id = t.container_id;
                            nt.pinned = t.pinned;
                        }
                        drop(snap);
                        id_map.push((t.id, new_id));
                    }
                    sh.snap.lock().unwrap().workspace.remap_tab_ids(&id_map);
                    // Open in the restored active tab's Space, so its
                    // strip is the one on screen.
                    let active_space = {
                        let snap = sh.snap.lock().unwrap();
                        snap.tabs.iter().find(|t| t.id == snap.active)
                            .map(|t| t.space_id).unwrap_or(0)
                    };
                    if active_space != 0 {
                        set_active_space(&sh, active_space);
                    }
                    show_active();
                    persist(&sh);
                }
                window.show();
                window.activate();
                // Windows frameless: force chrome strip bounds +
                // relayout so tabs/omnibox are not collapsed/hidden
                // behind content (RDP proof 2026-12-21).
                UI.with(|ui| {
                    let ui = ui.borrow();
                    if let Some(panel) = &ui.chrome_panel {
                        let wb = window.bounds();
                        panel.set_bounds(Some(&Rect {
                            x: 0, y: 0, width: wb.width.max(320),
                            height: CHROME_H.load(
                                std::sync::atomic::Ordering::Relaxed),
                        }));
                        panel.layout();
                    }
                });
                window.layout();
                post_action(Action { name: "ublockQueueCheck".into(), tab: 0,
                    input: String::new(), kind: String::new(),
                    key: String::new(), value: String::new() });
                { let mut task = SleepTask::new();
                  post_delayed_task(ThreadId::UI, Some(&mut task), 30000); }
                log("WIN", format!("window bounds {:?} chrome {:?} tabs {}",
                    { let b = window.bounds(); (b.x, b.y, b.width, b.height) },
                    UI.with(|ui| ui.borrow().chrome.as_ref()
                        .map(|c| { let b = View::from(c).bounds(); (b.x, b.y, b.width, b.height) })),
                    UI.with(|ui| ui.borrow().tabs.len())));
                if sh.cfg.test_mode {
                    let phase = std::env::var("OXIDE_TEST_PHASE").unwrap_or_default();
                    let phase2 = phase == "2";
                    let steps: &[(i32, i64)] = if phase == "perf" {
                        &[(201, 6000), (202, 9000)]
                    } else if phase == "10" {
                        &[(1001, 6000), (1002, 14000), (1003, 18000),
                          (1004, 26000), (1005, 34000)]
                    } else if phase == "9" {
                        &[(901, 6000), (902, 12000), (903, 18000), (904, 24000),
                          (905, 30000), (906, 40000), (907, 46000), (908, 54000)]
                    } else if phase == "3" {
                        &[(301, 5000), (302, 10000), (303, 14000), (304, 18000),
                          (305, 22000), (306, 26000), (307, 29000)]
                    } else if phase2 {
                        &[(101, 6000), (102, 8000), (103, 10500), (104, 13000),
                          (105, 15000), (106, 16000), (107, 17500), (108, 21500),
                          (109, 23000), (110, 25000), (111, 27500)]
                    } else {
                        &[(1, 8000), (2, 11000), (3, 14000), (4, 17000), (5, 20000)]
                    };
                    for (step, delay) in steps {
                        let mut task = StepTask::new(*step);
                        post_delayed_task(ThreadId::UI, Some(&mut task), *delay);
                    }
                    let mut quit = QuitTask::new();
                    post_delayed_task(ThreadId::UI, Some(&mut quit),
                        if phase == "perf" { 90000 }
                        else if phase == "10" { 42000 }
                        else if phase == "9" { 78000 }
                        else if phase == "3" { 38000 }
                        else if phase2 { 31000 } else { 24000 });
                }
            }
            fn on_window_bounds_changed(&self, _w: Option<&mut Window>,
                bounds: Option<&Rect>) {
                let Some(b) = bounds else { return };
                log("WIN", format!("bounds {}x{} at {},{}", b.width, b.height, b.x, b.y));
                UI.with(|ui| {
                    if let Some(window) = &ui.borrow().window { window.layout(); }
                });
            }
            fn on_window_destroyed(&self, _w: Option<&mut Window>) {
                log("CEF", "window destroyed; quit".into());
                quit_message_loop();
            }
            fn initial_bounds(&self, _w: Option<&mut Window>) -> Rect {
                let w = std::env::var("OXIDE_WINDOW_WIDTH").ok()
                    .and_then(|v| v.parse::<i32>().ok()).unwrap_or(1400).clamp(360, 3840);
                let h = std::env::var("OXIDE_WINDOW_HEIGHT").ok()
                    .and_then(|v| v.parse::<i32>().ok()).unwrap_or(900).clamp(480, 2160);
                Rect { x: 0, y: 0, width: w, height: h }
            }
            // Frameless on every OS: Oxide draws its own amber/charcoal
            // titlebar + Lucide window controls in the chrome UI, so
            // Windows/macOS/Linux match dark and light themes instead
            // of inheriting OS caption colors. Drag via
            // -webkit-app-region on the tab strip (no-drag on buttons).
            fn is_frameless(&self, _w: Option<&mut Window>) -> std::os::raw::c_int { 1 }
            fn can_resize(&self, _w: Option<&mut Window>) -> std::os::raw::c_int { 1 }
            fn can_maximize(&self, _w: Option<&mut Window>) -> std::os::raw::c_int { 1 }
            fn can_minimize(&self, _w: Option<&mut Window>) -> std::os::raw::c_int { 1 }
            fn window_runtime_style(&self) -> RuntimeStyle { RuntimeStyle::ALLOY }
        }
    }
    /// Periodic auto-sleep: discard inactive tabs idle longer than
    /// OXIDE_SLEEP_AFTER_SECS (default 0 = off; manual discard still available).
    fn auto_sleep() {
        // Web Store installs have no callback into the shell; poll the
        // profile/registry so Shield stand-down engages after install.
        refresh_ublock(&shared());
        let after: u64 = std::env::var("OXIDE_SLEEP_AFTER_SECS")
            .ok().and_then(|v| v.parse().ok()).unwrap_or(0); // off unless user opts in
        if after > 0 {
            let sh = shared();
            let cutoff = now().saturating_sub(after);
            let ids: Vec<u64> = {
                let snap = sh.snap.lock().unwrap();
                snap.tabs.iter()
                    .filter(|t| !t.sleeping && t.id != snap.active
                        && t.kind != "private" && t.last_active > 0
                        && t.last_active < cutoff)
                    .map(|t| t.id).collect()
            };
            for id in ids { sleep_tab(id); }
        }
        let mut task = SleepTask::new();
        post_delayed_task(ThreadId::UI, Some(&mut task), 30000);
    }
    fn test_step(step: i32) {
        let sh = shared();
        log("TEST", format!("step {step}"));
        let act = |name: &str, input: String, kind: &str| Action {
            name: name.into(), tab: 0, input, kind: kind.into(),
            key: String::new(), value: String::new() };
        match step {
            1 => handle_action(&sh, act("completeOnboarding", String::new(), "")),
            2 => handle_action(&sh, act("navigate",
                format!("http://127.0.0.1:{}/test/page", sh.cfg.port), "")),
            3 => {
                handle_action(&sh, act("bookmark", String::new(), ""));
                handle_action(&sh, act("download",
                    format!("http://127.0.0.1:{}/test/download", sh.cfg.port), ""));
            }
            4 => handle_action(&sh, act("newTab", String::new(), "private")),
            5 => {
                // back to first tab, show history panel, print result
                let first = sh.snap.lock().unwrap().tabs.first().map(|t| t.id).unwrap_or(0);
                handle_action(&sh, Action { name: "activateTab".into(), tab: first,
                    input: String::new(), kind: String::new(), key: String::new(), value: String::new() });
                handle_action(&sh, act("navigate", "oxide://history".into(), ""));
                let snap = sh.snap.lock().unwrap();
                log("RESULT", format!(
                    "tabs={} private={} blocked_total={} history={} bookmarks={} downloads={} dl_complete={} onboarded={}",
                    snap.tabs.len(),
                    snap.tabs.iter().filter(|t| t.kind == "private").count(),
                    snap.blocked_total, snap.history.len(), snap.bookmarks.len(),
                    snap.downloads.len(),
                    snap.downloads.iter().filter(|d| d.state == "complete").count(),
                    snap.onboarded));
            }
            // ---- Phase 2 proof sequence ----
            101 => handle_action(&sh, act("completeOnboarding", String::new(), "")),
            102 => {
                handle_action(&sh, act("navigate",
                    format!("http://127.0.0.1:{}/test/page", sh.cfg.port), ""));
                handle_action(&sh, act("newTab", String::new(), "standard"));
            }
            103 => {
                // Group both tabs, then split: left=test page, right=Home.
                let ids: Vec<u64> = sh.snap.lock().unwrap().tabs.iter().map(|t| t.id).collect();
                if ids.len() >= 2 {
                    handle_action(&sh, Action { name: "createGroup".into(), tab: ids[0],
                        input: "Research".into(), kind: String::new(),
                        key: String::new(), value: "sky".into() });
                    let gid = sh.snap.lock().unwrap().workspace.groups()
                        .first().map(|g| g.id).unwrap_or(0);
                    handle_action(&sh, Action { name: "assignGroup".into(), tab: ids[1],
                        input: gid.to_string(), kind: String::new(),
                        key: String::new(), value: String::new() });
                    handle_action(&sh, Action { name: "splitWith".into(), tab: ids[0],
                        input: String::new(), kind: String::new(),
                        key: String::new(), value: String::new() });
                }
            }
            104 => handle_action(&sh, act("download",
                format!("http://127.0.0.1:{}/test/download-slow?name=oxide-slow-a.bin", sh.cfg.port), "")),
            105 => {
                // Bind first: a guard held across pause() deadlocks when
                // CEF calls on_download_updated synchronously.
                let id = sh.snap.lock().unwrap().downloads.first().map(|d| d.id);
                if let Some(id) = id {
                    handle_action(&sh, act("pauseDownload", id.to_string(), ""));
                }
            }
            106 => {
                let snap = sh.snap.lock().unwrap();
                if let Some(d) = snap.downloads.first() {
                    log("TEST", format!("paused check state={} received={}", d.state, d.received));
                    TEST_PAUSED_RECEIVED.with(|c| c.set(d.received));
                }
            }
            107 => {
                let (id, received, state) = {
                    let snap = sh.snap.lock().unwrap();
                    snap.downloads.first()
                        .map(|d| (d.id, d.received, d.state.clone()))
                        .unwrap_or((0, -1, String::new()))
                };
                let before = TEST_PAUSED_RECEIVED.with(|c| c.get());
                log("TEST", format!("paused stable={} before={before} after={received} state={state}",
                    before == received && state == "paused"));
                TEST_PAUSED_STABLE.with(|c| c.set(before == received && state == "paused"));
                handle_action(&sh, act("resumeDownload", id.to_string(), ""));
            }
            108 => handle_action(&sh, act("download",
                format!("http://127.0.0.1:{}/test/download-slow?name=oxide-slow-b.bin", sh.cfg.port), "")),
            109 => {
                let id = sh.snap.lock().unwrap().downloads.first().map(|d| d.id);
                if let Some(id) = id {
                    handle_action(&sh, act("cancelDownload", id.to_string(), ""));
                }
            }
            110 => handle_action(&sh, act("navigate", "oxide://downloads".into(), "")),
            111 => {
                handle_action(&sh, act("navigate", "oxide://shield".into(), ""));
                let snap = sh.snap.lock().unwrap();
                let dl = |name: &str| snap.downloads.iter().find(|d| d.name == name)
                    .map(|d| format!("{}:{}%", d.state, d.percent))
                    .unwrap_or_else(|| "missing".into());
                let gid = snap.workspace.groups().first().map(|g| g.id).unwrap_or(0);
                log("RESULT", format!(
                    "phase2 tabs={} groups={} group_members={} split={} dl_a={} dl_b={} paused_stable={} shield_lists={} lists_updated_ms={} update_status={:?} blocked_total={}",
                    snap.tabs.len(), snap.workspace.groups().len(),
                    snap.workspace.members(gid).len(),
                    snap.workspace.split().map(|sp| format!("{},{}", sp.left, sp.right))
                        .unwrap_or_else(|| "none".into()),
                    dl("oxide-slow-a.bin"), dl("oxide-slow-b.bin"),
                    TEST_PAUSED_STABLE.with(|c| c.get()),
                    *sh.cfg.shield_lists.read().unwrap(),
                    snap.shield_lists_updated_ms, snap.shield_update_status,
                    snap.blocked_total));
            }
            // ---- Perf proof: 8 tabs on loopback pages ----
            201 => {
                handle_action(&sh, act("completeOnboarding", String::new(), ""));
                handle_action(&sh, act("navigate",
                    format!("http://127.0.0.1:{}/test/page?n=1", sh.cfg.port), ""));
                for n in 2..=8 {
                    let id = add_tab("standard",
                        &format!("http://127.0.0.1:{}/test/page?n={n}", sh.cfg.port),
                        &format!("Perf {n}"), n == 8);
                    log("PERF", format!("opened tab {id} n={n}"));
                }
            }
            202 => {
                let snap = sh.snap.lock().unwrap();
                log("RESULT", format!("perf tabs={} active={} sleeping={}",
                    snap.tabs.len(), snap.active,
                    snap.tabs.iter().filter(|t| t.sleeping).count()));
            }
            // ---- Phase 3 offline proof ----
            301 => {
                handle_action(&sh, act("completeOnboarding", String::new(), ""));
                handle_action(&sh, act("navigate", "oxide://home".into(), ""));
            }
            302 => { handle_action(&sh, act("navigate",
                    format!("http://127.0.0.1:{}/test/article", sh.cfg.port), ""));
                 }
            303 => { handle_action(&sh, act("openReader", String::new(), ""));
                     handle_action(&sh, act("navigate", "oxide://reader".into(), ""));
                     handle_action(&sh, act("translatePage", String::new(), ""));
                     handle_action(&sh, Action { name: "createContainer".into(), tab: 0,
                    input: "Research".into(), kind: String::new(), key: String::new(),
                    value: "sky".into() });
                     }
            304 => {
                handle_action(&sh, act("navigate", "oxide://containers".into(), ""));
                handle_action(&sh, Action { name: "vaultCreate".into(), tab: 0,
                    input: String::new(), kind: String::new(), key: String::new(),
                    value: "correct horse battery staple".into() });
                handle_action(&sh, Action { name: "vaultAddLogin".into(), tab: 0,
                    input: "https://example.com".into(), kind: String::new(),
                    key: "qasim".into(), value: "hunter2-test".into() });
                }
            305 => {
                handle_action(&sh, act("navigate", "oxide://vault".into(), ""));
                // Install the Phase 0 spike extension (unpacked) if present.
                let ext = std::env::var("OXIDE_TEST_EXTENSION").unwrap_or_default();
                if !ext.is_empty() {
                    handle_action(&sh, act("extensionInstall", ext, ""));
                }
                }
            306 => {
                handle_action(&sh, act("navigate", "oxide://extensions".into(), ""));
                handle_action(&sh, act("createSpace", "Research".into(), ""));
                handle_action(&sh, act("syncGenerate", String::new(), ""));
                handle_action(&sh, act("navigate", "oxide://spaces".into(), ""));
            }
            307 => {
                let snap = sh.snap.lock().unwrap();
                log("RESULT", format!(
                    "phase3 containers={} spaces={} extensions={} vault={} reader={} translate={}",
                    snap.containers_json.matches("\"id\"").count(),
                    snap.spaces_json.matches("\"id\"").count(),
                    snap.extensions_json.matches("\"id\"").count(),
                    if snap.vault_json.contains("\"unlocked\":true") {"unlocked"} else {"locked"},
                    if snap.reader_json.is_empty() {"none"} else {"ok"},
                    if snap.translate_json.is_empty() {"none"} else {"ok"}));
            }
            // ---- Phase 9 proof sequence ----
            901 => {
                if std::env::var("OXIDE_TEST_BERGAMOT").map(|v| v == "1").unwrap_or(false) {
                    handle_action(&sh, act("bergamotInstall", "es-en".into(), ""));
                }
                handle_action(&sh, act("completeOnboarding", String::new(), ""));
                handle_action(&sh, act("navigate",
                    format!("http://127.0.0.1:{}/test/phase9", sh.cfg.port), ""));
            }
            902 => {
                // Permission prompt should be queued by page; block+remember.
                let prompt = sh.snap.lock().unwrap().permission_prompt_json.clone();
                log("TEST", format!("phase9 permission_prompt={prompt}"));
                let id = json_field(&prompt, "id");
                if !id.is_empty() {
                    handle_action(&sh, Action { name: "permissionDecision".into(),
                        tab: 0, input: id, kind: "remember".into(),
                        key: String::new(), value: "block".into() });
                }
                handle_action(&sh, act("openReader", String::new(), ""));
            }
            903 => {
                handle_action(&sh, act("navigate", "oxide://reader".into(), ""));
            }
            904 => {
                handle_action(&sh, act("navigate", "oxide://settings".into(), ""));
                handle_action(&sh, act("syncDiscover", String::new(), ""));
            }
            905 => {
                // Vault autofill proof on loopback https is not possible;
                // create vault + login for example.com, check state only.
                handle_action(&sh, Action { name: "vaultCreate".into(), tab: 0,
                    input: String::new(), kind: String::new(), key: String::new(),
                    value: "correct horse battery staple".into() });
                handle_action(&sh, Action { name: "vaultAddLogin".into(), tab: 0,
                    input: "https://example.com".into(), kind: String::new(),
                    key: "qasim".into(), value: "hunter2-test".into() });
                handle_action(&sh, act("navigate", "oxide://vault".into(), ""));
            }
            906 => {
                handle_action(&sh, act("navigate", "oxide://media".into(), ""));
            }
            907 => {
                handle_action(&sh, act("navigate", "oxide://shield".into(), ""));
                // Toggle one list off and back on (rebuild proof).
                handle_action(&sh, Action { name: "shieldListToggle".into(),
                    tab: 0, input: "fanboy_annoyance.txt".into(),
                    kind: String::new(), key: String::new(), value: "0".into() });
            }
            908 => {
                if std::env::var("OXIDE_TEST_DEFAULT").map(|v| v == "1").unwrap_or(false) {
                    handle_action(&sh, act("makeDefaultBrowser", String::new(), ""));
                }
                handle_action(&sh, Action { name: "shieldListToggle".into(),
                    tab: 0, input: "fanboy_annoyance.txt".into(),
                    kind: String::new(), key: String::new(), value: "1".into() });
                handle_action(&sh, act("translatePage", String::new(), "en"));
                let snap = sh.snap.lock().unwrap();
                let active = snap.active;
                log("RESULT", format!(
                    "phase9 tabs={} reader={} translate={} media_active={} shield_lists={} shield_rows={} bergamot={} default_browser={} sync={} permissions_saved={}",
                    snap.tabs.len(),
                    if snap.reader_json.contains("dom") { "dom" }
                    else if snap.reader_json.is_empty() { "none" } else { "fallback" },
                    if snap.translate_json.is_empty() { "none" } else { "ok" },
                    sh.cfg.media.lock().unwrap().len_for_tab(active),
                    *sh.cfg.shield_lists.read().unwrap(),
                    snap.shield_lists_json.matches("\"id\"").count(),
                    if snap.bergamot_json.contains("packs") { "ok" } else { "none" },
                    if snap.default_browser_json.is_empty() { "none" } else { "ok" },
                    if snap.sync_json.is_empty() { "none" } else { "ok" },
                    sh.cfg.permissions.lock().unwrap().len()));
            }
            // ---- Task C shell proof (OXIDE_TEST_PHASE=10) ----
            1001 => {
                handle_action(&sh, act("completeOnboarding", String::new(), ""));
                handle_action(&sh, act("navigate",
                    format!("http://127.0.0.1:{}/test/shell", sh.cfg.port), ""));
            }
            1002 => {
                let snap = sh.snap.lock().unwrap();
                let t = snap.tabs.iter().find(|t| t.id == snap.active);
                log("RESULT", format!(
                    "shell media playing={} audible={} title={:?} artist={:?} has={} artwork={} dur={} notifications={}",
                    t.map(|t| t.playing).unwrap_or(false),
                    t.map(|t| t.audible).unwrap_or(false),
                    t.map(|t| t.media_title.clone()).unwrap_or_default(),
                    t.map(|t| t.media_artist.clone()).unwrap_or_default(),
                    t.map(|t| t.media_has).unwrap_or(false),
                    t.map(|t| t.media_artwork.len()).unwrap_or(0),
                    t.map(|t| t.media_dur).unwrap_or(0.0),
                    snap.notifications.len()));
                drop(snap);
                handle_action(&sh, Action { name: "muteTab".into(), tab: 0,
                    input: String::new(), kind: String::new(),
                    key: String::new(), value: "1".into() });
            }
            1003 => {
                let muted = sh.snap.lock().unwrap().tabs.iter()
                    .find(|t| t.muted).map(|t| t.id).unwrap_or(0);
                log("RESULT", format!("shell muted_tab={muted}"));
                handle_action(&sh, Action { name: "captureScreenshot".into(),
                    tab: 0, input: String::new(), kind: String::new(),
                    key: String::new(), value: "full".into() });
                handle_action(&sh, act("taskManager", String::new(), ""));
                handle_action(&sh, act("checkForUpdate", String::new(), ""));
            }
            1004 => {
                let snap = sh.snap.lock().unwrap();
                log("RESULT", format!(
                    "shell screenshot={:?} update={} taskmgr={}",
                    snap.last_screenshot,
                    if snap.update_json.contains("failed") { "failed-closed" }
                        else { &snap.update_json },
                    if snap.task_manager_json.contains("\"processCount\":0")
                        { "zero-processes" } else { "has-processes" }));
                drop(snap);
                handle_action(&sh, Action { name: "setScriptBlocking".into(),
                    tab: 0, input: "127.0.0.1".into(), kind: String::new(),
                    key: String::new(), value: "1".into() });
                handle_action(&sh, act("reload", String::new(), ""));
            }
            1005 => {
                let snap = sh.snap.lock().unwrap();
                let title = snap.tabs.iter().find(|t| t.id == snap.active)
                    .map(|t| t.title.clone()).unwrap_or_default();
                log("RESULT", format!(
                    "shell script_blocked_title={title:?} script_off={:?}",
                    snap.script_off_sites));
            }
            _ => {}
        }
    }


    // ---------------- Phase 9 helpers ----------------
    fn run_spec(spec: &oxide_core::default_browser::CommandSpec)
        -> Option<(bool, String)> {
        let out = std::process::Command::new(&spec.program)
            .args(&spec.args).output().ok()?;
        Some((out.status.success(),
              String::from_utf8_lossy(&out.stdout).to_string()))
    }
    fn default_browser_status()
        -> oxide_core::default_browser::DefaultStatus {
        use oxide_core::default_browser::*;
        let platform = Platform::current();
        let mut identity = BrowserIdentity::oxide();
        identity.executable_path = std::env::current_exe().ok()
            .map(|p| p.display().to_string());
        let Ok(plan) = check_plan(platform, &identity) else {
            return DefaultStatus::Unknown;
        };
        let statuses: Vec<_> = plan.iter().map(|spec| {
            match run_spec(spec) {
                Some((true, out)) => parse_status(platform, &out, &identity),
                _ => DefaultStatus::Unknown,
            }
        }).collect();
        combine_statuses(&statuses)
    }
    fn default_browser_json() -> String {
        use oxide_core::default_browser::DefaultStatus;
        match default_browser_status() {
            DefaultStatus::IsDefault =>
                "{\"isDefault\":true,\"status\":\"Oxide is your default browser.\",\"canSet\":true}".into(),
            DefaultStatus::NotDefault { current } => format!(
                "{{\"isDefault\":false,\"status\":\"{} is your default browser.\",\"name\":\"{}\",\"canSet\":true}}",
                esc(current.as_deref().unwrap_or("Another browser")),
                esc(current.as_deref().unwrap_or("Another browser"))),
            DefaultStatus::Unknown =>
                "{\"isDefault\":false,\"status\":\"Default-browser status could not be read on this system.\",\"canSet\":true}".into(),
        }
    }
    fn make_default_browser() -> String {
        use oxide_core::default_browser::*;
        let platform = Platform::current();
        let mut identity = BrowserIdentity::oxide();
        identity.executable_path = std::env::current_exe().ok()
            .map(|p| p.display().to_string());
        let plan = match set_plan(platform, &identity) {
            Ok(p) => p,
            Err(e) => return format!("Default browser: {e}"),
        };
        if platform == Platform::Linux {
            // xdg-settings can only select a desktop file that exists;
            // install ours per-user (no sudo) pointing at this binary.
            let data_home = std::env::var("XDG_DATA_HOME").ok()
                .filter(|s| !s.is_empty()).map(PathBuf::from)
                .or_else(|| std::env::var("HOME").ok()
                    .map(|h| PathBuf::from(h).join(".local/share")));
            if let (Some(data), Some(exe)) = (data_home,
                identity.executable_path.clone()) {
                let dir = data.join("applications");
                let _ = std::fs::create_dir_all(&dir);
                let desktop = format!(
                    "[Desktop Entry]\nType=Application\nName=Oxide Desktop\n\
                     GenericName=Web Browser\n\
                     Comment=Private, local-first web browser with Shield blocking\n\
                     Exec=\"{exe}\" %U\nIcon=oxide-desktop\nTerminal=false\n\
                     Categories=Network;WebBrowser;\n\
                     MimeType=text/html;text/xml;application/xhtml+xml;\
                     x-scheme-handler/http;x-scheme-handler/https;\n\
                     StartupNotify=true\nStartupWMClass=oxide-app\n");
                let path = dir.join("oxide-desktop.desktop");
                match std::fs::write(&path, desktop) {
                    Ok(()) => log("DEFAULT",
                        format!("installed {}", path.display())),
                    Err(e) => log("DEFAULT",
                        format!("desktop file write failed: {e}")),
                }
            }
        }
        let mut failed = 0;
        for spec in &plan.steps {
            log("DEFAULT", format!("{} ({})", spec.display(), spec.purpose));
            match run_spec(spec) {
                Some((true, _)) => {}
                _ => failed += 1,
            }
        }
        if !plan.manual_steps.is_empty() {
            return plan.manual_steps.join(" ");
        }
        if failed > 0 {
            return format!("Default-browser registration: {failed} step(s) failed \
                (is oxide-desktop.desktop installed?). Status re-checked in Settings.");
        }
        match default_browser_status() {
            DefaultStatus::IsDefault => "Oxide is now your default browser.".into(),
            _ => "Registration ran, but the OS does not report Oxide as default yet.".into(),
        }
    }

    fn curl_to(url: &str, dest: &Path, max_secs: u32) -> bool {
        if let Some(parent) = dest.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let tmp = dest.with_extension("part");
        let ok = std::process::Command::new("curl")
            .args(["-fsSL", "--retry", "2", "--max-time",
                   &max_secs.to_string(), "-o"])
            .arg(&tmp).arg(url)
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status().map(|s| s.success()).unwrap_or(false);
        ok && std::fs::rename(&tmp, dest).is_ok()
    }
    fn sha256_hex_file(path: &Path) -> Option<String> {
        oxide_core::bergamot::sha256_file(path).ok()
    }
    /// Bergamot install: pinned Mozilla engine (WASM+glue+LICENSE,
    /// SHA-256 verified, same pins as Android) + one language pack
    /// from Mozilla Remote Settings translations-models (model major
    /// 1-2, complete same-version file set, catalog hash+size
    /// verified per file). pack.json written last.
    fn install_bergamot(profile: &Path, pair: &str) -> String {
        let Some((from, to)) = pair.split_once('-') else {
            return format!("Bergamot: unknown pack {pair}");
        };
        if ![from, to].iter().all(|l| (2..=8).contains(&l.len())
            && l.chars().all(|c| c.is_ascii_alphabetic())) {
            return format!("Bergamot: unknown pack {pair}");
        }
        let root = profile.join("bergamot");
        let engine = root.join("engine");
        let pins: [(&str, &str, &str); 3] = [
            ("bergamot-translator.wasm",
             "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-wasm/05082c31-aee8-4249-9e01-c1865afd7520.wasm",
             "a3a89d9ad0a4ed8f27bf3e403701b23f5709816f6376438503f2fa5b0182c2dc"),
            ("bergamot-translator.js",
             "https://raw.githubusercontent.com/mozilla-firefox/firefox/ac8fd43fe1a87308d30ba1faab5f6a2c3cb33f68/toolkit/components/translations/bergamot-translator/bergamot-translator.js",
             "faff1ef6285b0d26f01787776fd49299dfb756ecb9688aa990c250e66797b47d"),
            ("LICENSE",
             "https://raw.githubusercontent.com/mozilla-firefox/firefox/ac8fd43fe1a87308d30ba1faab5f6a2c3cb33f68/toolkit/components/translations/bergamot-translator/LICENSE",
             "1f256ecad192880510e84ad60474eab7589218784b9a50bc7ceee34c2b91f1d5"),
        ];
        for (name, url, sha) in pins {
            let dest = engine.join(name);
            if sha256_hex_file(&dest).as_deref() == Some(sha) { continue; }
            if !curl_to(url, &dest, 180)
                || sha256_hex_file(&dest).as_deref() != Some(sha) {
                let _ = std::fs::remove_file(&dest);
                return format!("Bergamot engine download failed or hash mismatch ({name}).");
            }
        }
        // Catalog.
        let catalog_path = root.join("catalog.json");
        if !curl_to("https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/translations-models/records",
                    &catalog_path, 60) {
            return "Bergamot pack catalog download failed (offline?).".into();
        }
        let Ok(body) = std::fs::read_to_string(&catalog_path) else {
            return "Bergamot pack catalog unreadable.".into();
        };
        let Ok(doc) = serde_json::from_str::<serde_json::Value>(&body) else {
            return "Bergamot pack catalog is not valid JSON.".into();
        };
        // Group complete same-version sets for this pair, major 1-2.
        let mut groups: std::collections::BTreeMap<String, Vec<serde_json::Value>> =
            std::collections::BTreeMap::new();
        if let Some(data) = doc.get("data").and_then(|v| v.as_array()) {
            for rec in data {
                if rec.get("fromLang").and_then(|v| v.as_str()) != Some(from)
                    || rec.get("toLang").and_then(|v| v.as_str()) != Some(to) {
                    continue;
                }
                let version = rec.get("version").and_then(|v| v.as_str())
                    .unwrap_or("");
                let major: u32 = version.split('.').next()
                    .and_then(|v| v.parse().ok()).unwrap_or(0);
                if !(1..=2).contains(&major) { continue; }
                groups.entry(version.to_string()).or_default()
                    .push(rec.clone());
            }
        }
        let version_key = |v: &str| -> Vec<u32> {
            v.split(|c: char| !c.is_ascii_digit())
                .filter(|s| !s.is_empty())
                .map(|s| s.parse().unwrap_or(0)).collect()
        };
        let mut best: Option<(String, Vec<serde_json::Value>)> = None;
        for (version, files) in groups {
            let types: Vec<&str> = files.iter()
                .filter_map(|f| f.get("fileType").and_then(|v| v.as_str()))
                .collect();
            let complete = types.contains(&"model") && types.contains(&"lex")
                && types.iter().any(|t| t.contains("vocab"));
            if complete && best.as_ref().map(|(bv, _)| {
                version_key(&version) > version_key(bv)
            }).unwrap_or(true) {
                best = Some((version, files));
            }
        }
        let Some((version, files)) = best else {
            return format!("Bergamot: no complete {pair} pack in Mozilla catalog.");
        };
        let dir = root.join(pair);
        let staging = root.join(format!(".{pair}.staging"));
        let _ = std::fs::remove_dir_all(&staging);
        let _ = std::fs::create_dir_all(&staging);
        let mut manifest_files = Vec::new();
        for rec in &files {
            let ftype = rec.get("fileType").and_then(|v| v.as_str()).unwrap_or("");
            let att = rec.get("attachment");
            let location = att.and_then(|a| a.get("location"))
                .and_then(|v| v.as_str()).unwrap_or("");
            let hash = att.and_then(|a| a.get("hash"))
                .and_then(|v| v.as_str()).unwrap_or("");
            let size = att.and_then(|a| a.get("size"))
                .and_then(|v| v.as_u64()).unwrap_or(0);
            let raw_name = rec.get("name").and_then(|v| v.as_str())
                .or_else(|| att.and_then(|a| a.get("filename"))
                    .and_then(|v| v.as_str())).unwrap_or(ftype);
            let name = raw_name.rsplit(['/', '\\']).next().unwrap_or(ftype)
                .to_string();
            if location.is_empty() || name.is_empty() || name == ".." {
                return format!("Bergamot {pair}: catalog entry incomplete.");
            }
            let dest = staging.join(&name);
            let url = format!(
                "https://firefox-settings-attachments.cdn.mozilla.net/{location}");
            if !curl_to(&url, &dest, 300) {
                return format!("Bergamot {pair}: download failed ({name}).");
            }
            if size > 0 && std::fs::metadata(&dest).map(|m| m.len()).unwrap_or(0) != size {
                return format!("Bergamot {pair}: size mismatch ({name}).");
            }
            if !hash.is_empty()
                && sha256_hex_file(&dest).as_deref() != Some(hash) {
                return format!("Bergamot {pair}: hash mismatch ({name}).");
            }
            manifest_files.push(serde_json::json!({
                "type": ftype, "name": name, "hash": hash, "size": size,
            }));
        }
        let pack_json = serde_json::json!({
            "pair": pair, "from": from, "to": to, "version": version,
            "files": manifest_files,
        });
        if std::fs::write(staging.join("pack.json"), pack_json.to_string()).is_err() {
            return format!("Bergamot {pair}: could not write pack manifest.");
        }
        let _ = std::fs::remove_dir_all(&dir);
        if std::fs::rename(&staging, &dir).is_err() {
            return format!("Bergamot {pair}: could not install pack.");
        }
        log("BERGAMOT", format!("installed {pair} v{version} files={}", files.len()));
        format!("Bergamot {pair} pack installed (v{version}) — works offline.")
    }

    fn local_ipv4s() -> Vec<std::net::IpAddr> {
        // UDP connect trick per common route + loopback; no packets sent.
        let mut out = vec![std::net::IpAddr::V4(std::net::Ipv4Addr::LOCALHOST)];
        if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
            if sock.connect("192.168.1.1:9").is_ok() {
                if let Ok(addr) = sock.local_addr() {
                    if !out.contains(&addr.ip()) { out.push(addr.ip()); }
                }
            }
        }
        out
    }
    fn mdns_socket() -> Option<std::net::UdpSocket> {
        let sock = std::net::UdpSocket::bind(("0.0.0.0", 0)).ok()?;
        let _ = sock.set_broadcast(true);
        let _ = sock.join_multicast_v4(
            &oxide_core::mdns::MDNS_IPV4_GROUP,
            &std::net::Ipv4Addr::UNSPECIFIED);
        let _ = sock.set_read_timeout(Some(std::time::Duration::from_millis(400)));
        Some(sock)
    }
    fn discover_sync_peers() -> Vec<oxide_core::mdns::SyncPeerAdvert> {
        let mut peers: Vec<oxide_core::mdns::SyncPeerAdvert> = Vec::new();
        let Some(sock) = mdns_socket() else { return peers };
        let query = oxide_core::mdns::ptr_query(true);
        let group = std::net::SocketAddr::new(
            std::net::IpAddr::V4(oxide_core::mdns::MDNS_IPV4_GROUP),
            oxide_core::mdns::MDNS_PORT);
        for _ in 0..3 {
            let _ = sock.send_to(&query, group);
            std::thread::sleep(std::time::Duration::from_millis(350));
        }
        let deadline = std::time::Instant::now()
            + std::time::Duration::from_millis(1800);
        let mut buf = vec![0u8; 65536];
        while std::time::Instant::now() < deadline {
            match sock.recv_from(&mut buf) {
                Ok((n, _)) => {
                    if let Ok(found) = oxide_core::mdns::discover_peers(&buf[..n]) {
                        for peer in found {
                            if !peers.iter().any(|p| p.instance == peer.instance) {
                                peers.push(peer);
                            }
                        }
                    }
                }
                Err(_) => break,
            }
        }
        peers
    }
    fn sync_types() -> std::collections::HashSet<String> {
        oxide_core::sync_android::types::DEFAULT_ON.iter()
            .map(|s| s.to_string()).collect()
    }
    fn sync_item(pairs: &[(&str, serde_json::Value)])
        -> oxide_core::sync_android::Item {
        pairs.iter().map(|(k, v)| (k.to_string(), v.clone())).collect()
    }
    fn sync_payload(sh: &Shared) -> String {
        use serde_json::json;
        let snap = sh.snap.lock().unwrap();
        let bookmarks: Vec<_> = snap.bookmarks.iter().map(|b| sync_item(&[
            ("url", json!(b.url)), ("title", json!(b.title)),
            ("folder", json!("")), ("tags", json!([])),
            ("at", json!((b.ts * 1000) as i64)),
        ])).collect();
        let tabs: Vec<_> = snap.tabs.iter()
            .filter(|t| t.kind == "standard" && t.url.starts_with("http")
                && !host_of(&t.url).ends_with(".onion"))
            .map(|t| sync_item(&[
                ("url", json!(t.url)), ("title", json!(t.title)),
            ])).collect();
        let settings = sync_item(&[
            ("shieldLevel", json!(snap.settings.shield_level)),
            ("themeMode", json!(snap.settings.theme)),
            ("globalPrivacyControl",
             json!(snap.settings.get_bool("globalPrivacyControl", true))),
            ("showHomeButton",
             json!(snap.settings.get_bool("showHomeButton", true))),
            ("showSearchSuggestions",
             json!(snap.settings.get_bool("localSuggestions", true))),
        ]);
        let types = sync_types();
        let sent_tabs = load_sent_items(&sh.cfg.profile, "sent-pending.json");
        oxide_core::sync_android::build_payload(
            &oxide_core::sync_android::AndroidPayloadInput {
                types: &types,
                bookmarks: &bookmarks,
                speed_dials: &[],
                settings: &settings,
                settings_at: now_ms(),
                tabs: &tabs,
                reading_list: &[],
                shield_exceptions: &[],
                history: &[],
                sent_tabs: &sent_tabs,
                now_ms: now_ms(),
            })
    }
    fn apply_sync_payload(sh: &Shared, raw: &str) -> String {
        use serde_json::json;
        let Some(peer) = oxide_core::sync_android::parse_payload(raw, now_ms())
        else {
            return "Sync peer sent an invalid payload.".into();
        };
        let (plan, peer_tabs) = {
            let snap = sh.snap.lock().unwrap();
            let local_bookmarks: Vec<_> = snap.bookmarks.iter().map(|b| sync_item(&[
                ("url", json!(b.url)), ("title", json!(b.title)),
                ("at", json!((b.ts * 1000) as i64)),
            ])).collect();
            let types = sync_types();
            let local = oxide_core::sync_android::AndroidLocalState {
                types: &types,
                bookmarks: &local_bookmarks,
                speed_dials: &[],
                settings_at: 0,
                reading_list: &[],
                shield_exceptions: &std::collections::HashSet::new(),
                history: &[],
                now_ms: now_ms(),
            };
            let plan = oxide_core::sync_android::plan_merge(&peer, &local);
            let tabs = plan.tabs.clone().unwrap_or_default();
            (plan, tabs)
        };
        let received_sent = ingest_sent_tabs(sh, &plan.sent_tabs);
        let mut added = 0;
        {
            let mut snap = sh.snap.lock().unwrap();
            for b in &plan.bookmarks {
                let url = b.get("url").and_then(|v| v.as_str()).unwrap_or("");
                let title = b.get("title").and_then(|v| v.as_str()).unwrap_or(url);
                if !url.is_empty() && !snap.bookmarks.iter().any(|x| x.url == url) {
                    snap.bookmarks.push(Entry {
                        url: url.into(), title: title.into(), ts: now() });
                    added += 1;
                }
            }
            if let Some(settings) = &plan.settings {
                if let Some(v) = settings.get("shieldLevel")
                    .and_then(|v| v.as_str()) {
                    snap.settings.shield_level = v.into();
                }
                if let Some(v) = settings.get("themeMode")
                    .and_then(|v| v.as_str()) {
                    snap.settings.theme = v.into();
                }
            }
            snap.sync_json = sync_json_paired(sh, peer_tabs.len());
        }
        persist(sh);
        log("SYNC", format!("merged bookmarks={added} peer_tabs={}", peer_tabs.len()));
        if received_sent > 0 {
            format!("Received {received_sent} sent tab(s) — open from the menu or Settings > LAN sync. LAN sync complete — {added} new bookmark(s).")
        } else {
            format!("LAN sync complete — {added} new bookmark(s), {} tab(s) from the other device.",
                peer_tabs.len())
        }
    }

    // ---- send-to-device (LAN, no server) ----
    fn sent_file(profile: &Path, name: &str) -> PathBuf { profile.join(name) }
    fn load_sent_items(profile: &Path, name: &str)
        -> Vec<oxide_core::sync_android::Item> {
        std::fs::read_to_string(sent_file(profile, name)).ok()
            .and_then(|t| serde_json::from_str::<Vec<serde_json::Value>>(&t).ok())
            .map(|v| v.into_iter().filter_map(|x| x.as_object().cloned()).collect())
            .unwrap_or_default()
    }
    fn save_sent_items(profile: &Path, name: &str,
                       items: &[oxide_core::sync_android::Item]) {
        let arr: Vec<serde_json::Value> = items.iter()
            .map(|i| serde_json::Value::Object(i.clone())).collect();
        if let Ok(text) = serde_json::to_string(&arr) {
            let _ = std::fs::write(sent_file(profile, name), text);
        }
    }
    fn save_sync_phrase(sh: &Shared, phrase: &str) {
        let path = feat_path(sh, "sync-phrase.txt");
        if std::fs::write(&path, phrase.trim()).is_ok() {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = std::fs::set_permissions(&path,
                    std::fs::Permissions::from_mode(0o600));
            }
        }
    }
    fn load_sync_phrase(sh: &Shared) -> Option<String> {
        std::fs::read_to_string(feat_path(sh, "sync-phrase.txt")).ok()
            .map(|t| t.trim().to_string()).filter(|t| !t.is_empty())
    }
    fn queue_sent_tab(sh: &Shared, url: &str, title: &str) {
        let mut pending = load_sent_items(&sh.cfg.profile, "sent-pending.json");
        let mut item = oxide_core::sync_android::Item::new();
        item.insert("id".into(), serde_json::json!(new_token()));
        item.insert("url".into(), serde_json::json!(url));
        item.insert("title".into(), serde_json::json!(title));
        item.insert("at".into(), serde_json::json!(now_ms()));
        item.insert("from".into(), serde_json::json!("Oxide Desktop"));
        pending.push(item);
        let pending = oxide_core::sync_android::sanitise_sent_tabs(&pending, now_ms());
        save_sent_items(&sh.cfg.profile, "sent-pending.json", &pending);
        log("SYNC", format!("queued sent tab pending={}", pending.len()));
    }
    fn clear_sent_pending(sh: &Shared) {
        save_sent_items(&sh.cfg.profile, "sent-pending.json", &[]);
    }
    /// Dedupe by id against persisted seen set; append to inbox.
    /// Returns how many were newly received.
    fn ingest_sent_tabs(sh: &Shared, incoming: &[oxide_core::sync_android::Item]) -> usize {
        if incoming.is_empty() { return 0; }
        let mut seen: Vec<String> = std::fs::read_to_string(
            sent_file(&sh.cfg.profile, "sent-seen.json")).ok()
            .and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
        let mut inbox = load_sent_items(&sh.cfg.profile, "sent-inbox.json");
        let mut fresh = 0;
        for item in incoming {
            let id = item.get("id").and_then(|v| v.as_str()).unwrap_or_default();
            if id.is_empty() || seen.iter().any(|s| s == id) { continue; }
            seen.push(id.to_string());
            inbox.push(item.clone());
            fresh += 1;
        }
        if seen.len() > 200 { seen.drain(..seen.len() - 200); }
        if inbox.len() > 50 { inbox.drain(..inbox.len() - 50); }
        if let Ok(text) = serde_json::to_string(&seen) {
            let _ = std::fs::write(sent_file(&sh.cfg.profile, "sent-seen.json"), text);
        }
        save_sent_items(&sh.cfg.profile, "sent-inbox.json", &inbox);
        fresh
    }
    fn sent_inbox_url(sh: &Shared, id: &str) -> Option<String> {
        load_sent_items(&sh.cfg.profile, "sent-inbox.json").iter()
            .find(|i| i.get("id").and_then(|v| v.as_str()) == Some(id))
            .and_then(|i| i.get("url").and_then(|v| v.as_str()).map(str::to_string))
    }
    fn dismiss_sent_tab(sh: &Shared, id: &str) {
        let inbox: Vec<_> = load_sent_items(&sh.cfg.profile, "sent-inbox.json")
            .into_iter()
            .filter(|i| i.get("id").and_then(|v| v.as_str()) != Some(id))
            .collect();
        save_sent_items(&sh.cfg.profile, "sent-inbox.json", &inbox);
        let peer_tabs = 0;
        sh.snap.lock().unwrap().sync_json = sync_json_paired(sh, peer_tabs);
    }
    fn sync_json_paired(sh: &Shared, peer_tabs: usize) -> String {
        let inbox = load_sent_items(&sh.cfg.profile, "sent-inbox.json");
        let pending = load_sent_items(&sh.cfg.profile, "sent-pending.json");
        let inbox_json: Vec<String> = inbox.iter().map(|i| format!(
            "{{\"id\":\"{}\",\"url\":\"{}\",\"title\":\"{}\",\"from\":\"{}\",\"at\":{}}}",
            esc(i.get("id").and_then(|v| v.as_str()).unwrap_or_default()),
            esc(i.get("url").and_then(|v| v.as_str()).unwrap_or_default()),
            esc(i.get("title").and_then(|v| v.as_str()).unwrap_or_default()),
            esc(i.get("from").and_then(|v| v.as_str()).unwrap_or_default()),
            i.get("at").and_then(|v| v.as_i64()).unwrap_or(0))).collect();
        format!(
            "{{\"phraseSet\":true,\"transport\":\"wifi\",\"status\":\"paired\",\"peers\":[{{\"name\":\"Oxide device\",\"kind\":\"oxide\",\"status\":\"paired\"}}],\"peerTabs\":{},\"lastSyncAt\":{},\"sentInbox\":[{}],\"sentPending\":{}}}",
            peer_tabs, now_ms(), inbox_json.join(","), pending.len())
    }
    fn sync_pair_listen(sh: &Arc<Shared>, phrase: &str) -> String {
        let sync = match oxide_core::sync_android::AndroidSync::from_phrase(phrase) {
            Ok(s) => s,
            Err(e) => return format!("Sync pairing: {e}"),
        };
        sync.rotate_run_id();
        let listener = match std::net::TcpListener::bind("0.0.0.0:0") {
            Ok(l) => l,
            Err(e) => return format!("Sync pairing could not listen: {e}"),
        };
        let port = listener.local_addr().map(|a| a.port()).unwrap_or(0);
        let _ = listener.set_nonblocking(true);
        // Announce on mDNS with the Android service type
        // (_oxidesync._tcp, instance oxide-<tag>) and keep announcing
        // while waiting up to 3 minutes.
        let device = sync.service_instance_name();
        let addrs = local_ipv4s();
        let deadline = std::time::Instant::now()
            + std::time::Duration::from_secs(180);
        let mut last_announce = std::time::Instant::now()
            - std::time::Duration::from_secs(10);
        log("SYNC", format!("pairing listen port={port} device={device}"));
        sh.snap.lock().unwrap().sync_json = format!(
            "{{\"phraseSet\":true,\"transport\":\"wifi\",\"status\":\"pairing\",\"pairCode\":\"{}\",\"peers\":[]}}",
            esc(phrase));
        loop {
            if std::time::Instant::now() > deadline {
                sh.snap.lock().unwrap().sync_json =
                    "{\"phraseSet\":true,\"transport\":\"wifi\",\"status\":\"pairing timed out\",\"peers\":[]}".into();
                return "Sync pairing timed out — no device joined on this Wi-Fi.".into();
            }
            if last_announce.elapsed() > std::time::Duration::from_secs(5) {
                last_announce = std::time::Instant::now();
                if let (Some(sock), Ok(packet)) = (mdns_socket(),
                    oxide_core::mdns::announcement(&device, port, &addrs, 120)) {
                    let group = std::net::SocketAddr::new(
                        std::net::IpAddr::V4(oxide_core::mdns::MDNS_IPV4_GROUP),
                        oxide_core::mdns::MDNS_PORT);
                    let _ = sock.send_to(&packet, group);
                }
            }
            match listener.accept() {
                Ok((stream, peer)) => {
                    log("SYNC", format!("pairing connection from {peer}"));
                    let payload = sync_payload(sh);
                    return match sync.exchange(stream, &payload) {
                        Ok(raw) => { clear_sent_pending(sh); apply_sync_payload(sh, &raw) }
                        Err(e) => format!("Sync pairing failed authentication/exchange: {e}"),
                    };
                }
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(std::time::Duration::from_millis(250));
                }
                Err(e) => return format!("Sync pairing accept failed: {e}"),
            }
        }
    }
    fn sync_pair_join(sh: &Arc<Shared>, phrase: &str) -> String {
        let sync = match oxide_core::sync_android::AndroidSync::from_phrase(phrase) {
            Ok(s) => s,
            Err(e) => return format!("Sync join: {e}"),
        };
        sync.rotate_run_id();
        let peers = discover_sync_peers();
        if peers.is_empty() {
            sh.snap.lock().unwrap().sync_json =
                "{\"phraseSet\":true,\"transport\":\"wifi\",\"status\":\"no pairing device found\",\"peers\":[]}".into();
            return "No pairing Oxide device found on this Wi-Fi. Start pairing on the other device first.".into();
        }
        let payload = sync_payload(sh);
        let mut last = String::new();
        for peer in &peers {
            if sync.is_own_advert(peer.device_id.as_deref()) { continue; }
            for addr in peer.socket_addrs() {
                match sync.connect_and_exchange(addr, &payload) {
                    Ok(raw) => { clear_sent_pending(sh); return apply_sync_payload(sh, &raw); }
                    Err(e) => last = e.to_string(),
                }
            }
        }
        format!("Sync join failed for {} peer(s): {last}", peers.len())
    }
    fn doh_template(provider: &str, custom: &str) -> Option<String> {
        Some(match provider {
            "off" => return None,
            "cloudflare" => "https://cloudflare-dns.com/dns-query".into(),
            "quad9" => "https://dns.quad9.net/dns-query".into(),
            "mullvad" => "https://dns.mullvad.net/dns-query".into(),
            "adguard" => "https://dns.adguard-dns.com/dns-query".into(),
            "controld" => "https://freedns.controld.com/p0".into(),
            "nextdns" => "https://dns.nextdns.io".into(),
            "google" => "https://dns.google/dns-query".into(),
            "custom" if custom.starts_with("https://") => custom.to_string(),
            _ => "https://dns.quad9.net/dns-query".into(),
        })
    }

    fn network_settings_from_profile(profile: &Path) -> (String, String, String) {
        let text = std::fs::read_to_string(state_path(profile)).unwrap_or_default();
        let (mut provider, mut custom, mut webrtc) =
            ("quad9".to_string(), String::new(), "default_public_only".to_string());
        for line in text.lines() {
            let f: Vec<&str> = line.split('\t').collect();
            if f.len() == 3 && f[0] == "setting" {
                match f[1] {
                    "extra:dohProvider" => provider = dec(f[2]),
                    "extra:dohCustomUrl" => custom = dec(f[2]),
                    "extra:webrtcPolicy" => webrtc = dec(f[2]),
                    _ => {}
                }
            }
        }
        (provider, custom, webrtc)
    }
    fn webrtc_policy_value(setting: &str) -> &'static str {
        match setting {
            "disabled" => "disable_non_proxied_udp",
            "allow_all" => "default",
            _ => "default_public_interface_only",
        }
    }
    /// CEF's set_preference refuses dns_over_https.* (can=0 in Phase 9
    /// logs), so enforcement is seeded into each persistent profile's
    /// Chromium Preferences before CEF starts, plus the WebRTC
    /// command-line switch. Private (in-memory) contexts get the
    /// switch + pref attempt; DoH there inherits the global network
    /// service configuration in CEF.
    fn seed_network_preferences(profile: &Path) {
        let (provider, custom, webrtc) = network_settings_from_profile(profile);
        let mut dirs = vec![profile.join("standard")];
        if let Ok(rd) = std::fs::read_dir(profile.join("containers")) {
            for e in rd.flatten() { if e.path().is_dir() { dirs.push(e.path()); } }
        }
        for dir in dirs {
            let pref_dir = dir.join("Default");
            let _ = std::fs::create_dir_all(&pref_dir);
            let path = pref_dir.join("Preferences");
            let mut root: serde_json::Value = std::fs::read_to_string(&path).ok()
                .and_then(|s| serde_json::from_str(&s).ok())
                .unwrap_or_else(|| serde_json::json!({}));
            if !root.is_object() { root = serde_json::json!({}); }
            let obj = root.as_object_mut().unwrap();
            match doh_template(&provider, &custom) {
                Some(tpl) => {
                    obj.insert("dns_over_https".into(), serde_json::json!({
                        "mode": "secure", "templates": tpl }));
                }
                None => {
                    obj.insert("dns_over_https".into(), serde_json::json!({
                        "mode": "off", "templates": "" }));
                }
            }
            obj.insert("webrtc".into(), serde_json::json!({
                "ip_handling_policy": webrtc_policy_value(&webrtc),
                "multiple_routes_enabled": webrtc == "allow_all" }));
            // Third-party-cookie blocking (Task C): CEF
            // set_preference refuses profile.cookie_controls_mode
            // (can=1 ok=0 in proof logs), so seed it like DoH.
            // 1 = block third-party cookies, 0 = allow all.
            let block_3p = extra_settings_from_profile(profile)
                .get("blockThirdPartyCookies").map(|v| v == "true")
                .unwrap_or(true);
            let prof = obj.entry("profile".to_string())
                .or_insert_with(|| serde_json::json!({}));
            if let Some(prof) = prof.as_object_mut() {
                prof.insert("cookie_controls_mode".into(),
                    serde_json::json!(if block_3p { 1 } else { 0 }));
                prof.insert("block_third_party_cookies".into(),
                    serde_json::json!(block_3p));
            }
            if let Ok(text) = serde_json::to_string(&root) {
                let _ = std::fs::write(&path, text);
            }
            log("PREF", format!("seeded {} doh={provider} webrtc={} cookie_controls_mode={}",
                path.display(), webrtc_policy_value(&webrtc),
                if block_3p { 1 } else { 0 }));
        }
    }
    fn set_pref_str(ctx: &RequestContext, name: &str, value: &str, label: &str) {
        let mut v = value_create();
        if let Some(vv) = v.as_mut() { vv.set_string(Some(&CefString::from(value))); }
        let mut err = CefString::default();
        let can = ctx.can_set_preference(Some(&CefString::from(name)));
        let ok = ctx.set_preference(Some(&CefString::from(name)), v.as_mut(), Some(&mut err));
        log("PREF", format!("{label} {name}={value} can={can} ok={ok} err={}", err.to_string()));
    }
    fn set_pref_bool(ctx: &RequestContext, name: &str, value: bool, label: &str) {
        let mut v = value_create();
        if let Some(vv) = v.as_mut() { vv.set_bool(if value { 1 } else { 0 }); }
        let mut err = CefString::default();
        let can = ctx.can_set_preference(Some(&CefString::from(name)));
        let ok = ctx.set_preference(Some(&CefString::from(name)), v.as_mut(), Some(&mut err));
        log("PREF", format!("{label} {name}={value} can={can} ok={ok} err={}", err.to_string()));
    }
    fn apply_network_prefs(ctx: &RequestContext, label: &str) {
        let (provider, custom, webrtc) = {
            let sh = shared();
            let snap = sh.snap.lock().unwrap();
            (snap.settings.extra.get("dohProvider").cloned().unwrap_or_else(|| "quad9".into()),
             snap.settings.extra.get("dohCustomUrl").cloned().unwrap_or_default(),
             snap.settings.extra.get("webrtcPolicy").cloned()
                 .unwrap_or_else(|| "default_public_only".into()))
        };
        match doh_template(&provider, &custom) {
            Some(tpl) => {
                set_pref_str(ctx, "dns_over_https.mode", "secure", label);
                set_pref_str(ctx, "dns_over_https.templates", &tpl, label);
            }
            None => set_pref_str(ctx, "dns_over_https.mode", "off", label),
        }
        let policy = webrtc_policy_value(&webrtc);
        set_pref_str(ctx, "webrtc.ip_handling_policy", policy, label);
        set_pref_bool(ctx, "webrtc.multiple_routes_enabled",
            webrtc == "allow_all", label);
    }
    fn apply_network_prefs_all() {
        if let Some(ctx) = request_context_get_global_context() {
            apply_network_prefs(&ctx, "global");
        }
        UI.with(|ui| {
            let ui = ui.borrow();
            if let Some(ctx) = &ui.priv_ctx { apply_network_prefs(ctx, "private"); }
            for (id, ctx) in &ui.container_ctx {
                apply_network_prefs(ctx, &format!("container:{id}"));
            }
        });
    }
    wrap_request_context_handler! {
        struct CtxHandler { kind: String }
        impl RequestContextHandler {
            fn on_request_context_initialized(&self, ctx: Option<&mut RequestContext>) {
                let Some(ctx) = ctx else { return };
                log("CTX", format!("{} initialized cache={:?}", self.kind, s(ctx.cache_path())));
                apply_network_prefs(ctx, &self.kind);
                if self.kind != "chrome-ui" {
                    apply_content_settings(ctx, &self.kind);
                }
                let start = UI.with(|ui| {
                    let mut ui = ui.borrow_mut();
                    match self.kind.as_str() {
                        "private" => ui.priv_ctx = Some(ctx.clone()),
                        k if k.starts_with("container:") => {
                            let cid: u64 = k[10..].parse().unwrap_or(0);
                            ui.container_ctx.insert(cid, ctx.clone());
                        }
                        "global" => {}
                        _ => ui.chrome_ctx = Some(ctx.clone()),
                    }
                    if !self.kind.starts_with("container:") && self.kind != "global" { ui.ctx_ready += 1; }
                    if ui.ctx_ready >= 2 && !ui.window_started {
                        ui.window_started = true;
                        true
                    } else { false }
                });
                if start {
                    let mut delegate = WinDelegate::new();
                    let window = window_create_top_level(Some(&mut delegate));
                    log("CEF", format!("window_create_top_level -> {}", window.is_some()));
                    // Window delegate owns lifetime via CEF; keep no Rust ref.
                    std::mem::forget(window);
                }
            }
        }
    }
    wrap_browser_process_handler! {
        struct BrowserHandler;
        impl BrowserProcessHandler {
            fn on_context_initialized(&self) {
                let sh = shared();
                log("CEF", "context initialized; creating chrome-ui+private contexts".into());
                let _ = &sh;
                // The global (standard profile) context's handler
                // does not fire on_request_context_initialized at
                // startup in CEF 158 (proof logs), so apply network
                // + content settings to it directly here.
                if let Some(ctx) = request_context_get_global_context() {
                    apply_network_prefs(&ctx, "global");
                    apply_content_settings(&ctx, "global");
                }
                let mut h1 = CtxHandler::new("chrome-ui".into());
                let chrome_ctx = request_context_create_context(
                    Some(&RequestContextSettings::default()), Some(&mut h1));
                let mut h2 = CtxHandler::new("private".into());
                // Empty cache_path = in-memory private context.
                let priv_ctx = request_context_create_context(
                    Some(&RequestContextSettings::default()), Some(&mut h2));
                log("CTX", format!("created chrome-ui={} private={}",
                    chrome_ctx.is_some(), priv_ctx.is_some()));
                std::mem::forget((chrome_ctx, priv_ctx));
            }
            fn default_client(&self) -> Option<Client> {
                Some(ChromeHostClient::new())
            }
            fn default_request_context_handler(&self) -> Option<RequestContextHandler> {
                Some(CtxHandler::new("global".into()))
            }
        }
    }

    // ---------------- Identity Shield (document start) ----------------
    // Per-launch random guard name: never an __oxide… page marker
    // (Android eliminated those; sites detected Oxide itself).
    fn identity_guard() -> &'static str {
        static GUARD: OnceLock<String> = OnceLock::new();
        GUARD.get_or_init(|| {
            let n = SystemTime::now().duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos()).unwrap_or(0)
                ^ ((std::process::id() as u128) << 64);
            format!("g{:x}", n & 0xffff_ffff_ffff)
        })
    }
    /// Extra settings read straight from the profile state file.
    /// Renderer subprocesses have no Shared snapshot; the file is the
    /// same one persist() writes, so Identity Shield changes apply
    /// on the next page load without a restart.
    fn extra_settings_from_state_file() -> std::collections::BTreeMap<String, String> {
        let mut out = std::collections::BTreeMap::new();
        let Ok(profile) = std::env::var("OXIDE_PROFILE") else { return out };
        let text = std::fs::read_to_string(
            state_path(Path::new(&profile))).unwrap_or_default();
        for line in text.lines() {
            let f: Vec<&str> = line.split('\t').collect();
            if f.len() == 3 && f[0] == "setting" {
                if let Some(key) = f[1].strip_prefix("extra:") {
                    out.insert(dec(key), dec(f[2]));
                }
            }
        }
        out
    }
    wrap_render_process_handler! {
        struct IdentityRenderHandler;
        impl RenderProcessHandler {
            fn on_context_created(&self, _b: Option<&mut Browser>,
                frame: Option<&mut Frame>, context: Option<&mut V8Context>) {
                let (Some(frame), Some(context)) = (frame, context) else { return };
                let url = s(frame.url());
                // Web pages only: never Oxide's own UI, extension
                // pages, or internal schemes.
                if !(url.starts_with("http://") || url.starts_with("https://")
                    || url.starts_with("file://")) { return; }
                if url.contains("/ui/")
                    || (url.contains("127.0.0.1")
                        && !url.contains("/identity-test")) { return; }
                let cfg = IdentityConfig::from_extra(
                    &extra_settings_from_state_file());
                let js = cfg.script(identity_guard());
                if js.is_empty() { return; }
                let mut retval: Option<V8Value> = None;
                let mut exception: Option<V8Exception> = None;
                context.eval(Some(&CefString::from(js.as_str())),
                    Some(&CefString::from("about:blank")), 0,
                    Some(&mut retval), Some(&mut exception));
            }
        }
    }
    wrap_app! {
        struct OxideApp;
        impl App {
            fn on_before_command_line_processing(&self, p: Option<&CefString>,
                command_line: Option<&mut CommandLine>) {
                let is_browser_process = p.map(|t| t.to_string().is_empty())
                    .unwrap_or(true);
                if let Some(cl) = command_line {
                    // Perf profile (docs/PERFORMANCE.md): fewer renderer
                    // processes for same-site tabs, bounded V8 heap and
                    // caches, no background services. OXIDE_NO_OPT=1
                    // restores stock CEF for A/B measurement. GPU stays
                    // enabled on real desktops; OXIDE_DISABLE_GPU=1 (or
                    // Xvfb tests) forces software rendering.
                    let no_opt = std::env::var("OXIDE_NO_OPT").map(|v| v=="1").unwrap_or(false);
                    let no_sandbox = cfg!(target_os = "windows")
                        || std::env::var("OXIDE_NO_SANDBOX")
                        .map(|v| v == "1").unwrap_or(false);
                    let mut switches: Vec<String> = vec![
                        "disable-dev-shm-usage".into(),
                        "no-first-run".into(),
                        "disable-domain-reliability".into(), "disable-sync".into(),
                        "no-pings".into(), "metrics-recording-only".into(),
                        "disable-features=Translate,MediaRouter,OptimizationHints,AutofillServerCommunication,CertificateTransparencyComponentUpdater,InterestFeedContentSuggestions".into(),
                    ];
                    if no_sandbox {
                        // Root/Xvfb/CI only; Chromium sandbox cannot run
                        // as root. Real installs keep sandbox ON.
                        switches.push("no-sandbox".into());
                        log("SECURITY", "CEF sandbox DISABLED (OXIDE_NO_SANDBOX=1 or Windows bootstrap pending)".into());
                    }
                    // System settings (Task C) from the persisted
                    // settings map: hardware acceleration, background
                    // running, manual proxy. Startup-only CEF
                    // switches; the UI labels them restart-required.
                    let extra = std::env::var("OXIDE_PROFILE").ok()
                        .map(|p| extra_settings_from_profile(Path::new(&p)))
                        .unwrap_or_default();
                    // Media autoplay setting -> Chromium policy
                    // (the CEF permission handler alone does not
                    // lift autoplay blocking; proof log
                    // NotAllowedError). Restart-required.
                    if extra.get("mediaAutoplay").map(|v| v == "true")
                        .unwrap_or(false) {
                        switches.push(
                            "autoplay-policy=no-user-gesture-required".into());
                    }
                    let sys = Some(system_settings(&extra));
                    if let (Some(sys), true) = (&sys, is_browser_process) {
                        log("SYSTEM", format!(
                            "startup hardware_acceleration={} background_running={} proxy_mode={} proxy_server={:?} (restart-required settings)",
                            sys.hardware_acceleration, sys.background_running,
                            sys.proxy_mode, sys.proxy_server));
                    }
                    let hw_accel = sys.as_ref()
                        .map(|s| s.hardware_acceleration).unwrap_or(true);
                    if std::env::var("OXIDE_DISABLE_GPU").map(|v| v=="1").unwrap_or(false)
                        || std::env::var("OXIDE_TEST_PHASE").is_ok()
                        || !hw_accel {
                        switches.push("disable-gpu".into());
                        if !hw_accel {
                            switches.push("disable-gpu-rasterization".into());
                        }
                    } else {
                        switches.push("enable-gpu-rasterization".into());
                        switches.push("enable-zero-copy".into());
                    }
                    if let Some(sys) = &sys {
                        if !sys.background_running {
                            switches.push("disable-background-mode".into());
                        }
                        match sys.proxy_mode.as_str() {
                            "manual" if !sys.proxy_server.is_empty() => {
                                switches.push(format!(
                                    "proxy-server={}", sys.proxy_server));
                                if !sys.proxy_bypass.is_empty() {
                                    switches.push(format!(
                                        "proxy-bypass-list={}", sys.proxy_bypass));
                                }
                            }
                            "manual" => log("SYSTEM",
                                "proxyMode=manual but proxyServer missing/invalid; no proxy switch".into()),
                            "none" | "direct" => {
                                switches.push("no-proxy-server".into());
                            }
                            _ => {} // system proxy: Chromium default
                        }
                    }
                    if !no_opt {
                        for sw in [
                            "process-per-site",
                            "renderer-process-limit=6",
                            "js-flags=--max-old-space-size=512",
                            "disk-cache-size=268435456",
                            "media-cache-size=67108864",
                            "disable-back-forward-cache",
                            "enable-features=NetworkServiceInProcess,Prerender2",
                        ] { switches.push(sw.into()); }
                    }
                    // Extensions system always enabled: Web Store
                    // install/persist requires it even with zero
                    // unpacked extensions (disable-extensions was a
                    // root cause of the Windows RDP failure).
                    if let Ok(profile) = std::env::var("OXIDE_PROFILE") {
                        let (_, _, webrtc) =
                            network_settings_from_profile(Path::new(&profile));
                        switches.push(format!("webrtc-ip-handling-policy={}",
                            webrtc_policy_value(&webrtc)));
                    }
                    let ext_paths = enabled_extension_paths();
                    if !ext_paths.is_empty() {
                        switches.push(format!("load-extension={}", ext_paths.join(",")));
                    }
                    for sw in &switches {
                        if let Some((k, v)) = sw.split_once('=') {
                            cl.append_switch_with_value(
                                Some(&CefString::from(k)), Some(&CefString::from(v)));
                        } else {
                            cl.append_switch(Some(&CefString::from(sw.as_str())));
                        }
                    }
                    log("PERF", format!("switches={} no_opt={no_opt} extensions={}",
                        switches.len(), ext_paths.len()));
                }
            }
            fn render_process_handler(&self) -> Option<RenderProcessHandler> {
                Some(IdentityRenderHandler::new())
            }
            fn browser_process_handler(&self) -> Option<BrowserProcessHandler> {
                Some(BrowserHandler::new())
            }
        }
    }

    // ---------------- shield loading / daily update / entry ------------
    fn shield_list_files(dir: &Path) -> Vec<PathBuf> {
        let Ok(rd) = std::fs::read_dir(dir) else { return Vec::new() };
        let mut files: Vec<PathBuf> = rd.flatten().map(|e| e.path())
            .filter(|p| p.extension().map(|e| e == "txt").unwrap_or(false))
            .filter(|p| {
                let n = p.file_name().unwrap_or_default().to_string_lossy().to_string();
                !n.contains("phishing") && !n.contains("android")
            }).collect();
        files.sort();
        files
    }
    fn disabled_lists_from_profile(profile: &Path) -> ListSelection {
        let text = std::fs::read_to_string(state_path(profile)).unwrap_or_default();
        for line in text.lines() {
            let f: Vec<&str> = line.split('\t').collect();
            if f.len() == 3 && f[0] == "setting" && f[1] == "extra:disabledFilterLists" {
                return ListSelection::from_disabled(dec(f[2]).split(','));
            }
        }
        ListSelection::all_enabled()
    }
    fn build_shield(profile: &Path, dir: &Path) -> Option<(Shield, usize)> {
        let selection = disabled_lists_from_profile(profile);
        let files: Vec<PathBuf> = shield_list_files(dir).into_iter()
            .filter(|p| selection.is_enabled(
                &p.file_name().unwrap_or_default().to_string_lossy()))
            .collect();
        if files.is_empty() { return None; }
        let mut named: Vec<(String, String)> = files.iter().filter_map(|p| {
            let name = p.file_name()?.to_string_lossy().to_string();
            std::fs::read_to_string(p).ok().map(|text| (name, text))
        }).collect();
        if let Ok(extra) = std::env::var("OXIDE_SHIELD_EXTRA_RULES") {
            if !extra.is_empty() {
                named.push(("oxide-test-extra.txt".into(), extra));
            }
        }
        if named.is_empty() { return None; }
        let total: usize = named.iter().map(|(_, text)| text.len()).sum();
        let cache = profile.join("shield-engine.bin");
        let meta = profile.join("shield-engine.meta");
        let key = format!("v9:{}:{}:{}:{}",
            named.iter().map(|(n, text)| format!("{n}:{}", text.len()))
                .collect::<Vec<_>>().join(","),
            selection.disabled_files().join(","),
            total,
            std::env::var("OXIDE_SHIELD_EXTRA_RULES").map(|e| e.len()).unwrap_or(0));
        if std::fs::read_to_string(&meta).map(|m| m == key).unwrap_or(false) {
            if let Ok(bytes) = std::fs::read(&cache) {
                if let Some(shield) = Shield::from_serialized(&bytes) {
                    let shield = shield.with_cosmetic(
                        CosmeticFilters::from_selected_lists(
                            named.iter().map(|(n, text)| (n.as_str(), text.as_str())),
                            |id| selection.is_enabled(id)));
                    log("SHIELD", format!("loaded cached engine lists={} bytes={total} disabled={}",
                        named.len(), selection.disabled_count()));
                    return Some((shield, named.len()));
                }
            }
        }
        let lists = named;
        let n = files.len();
        let shield = Shield::from_selected_lists(lists,
            |id| selection.is_enabled(id));
        let _ = std::fs::write(&cache, shield.serialized());
        let _ = std::fs::write(&meta, &key);
        log("SHIELD", format!("built engine lists={n} bytes={total} disabled={} dir={}",
            selection.disabled_count(), dir.display()));
        Some((shield, n))
    }
    fn load_shield(profile: &Path) -> (Arc<Shield>, usize) {
        let mut dirs: Vec<PathBuf> = Vec::new();
        if let Ok(d) = std::env::var("OXIDE_FILTER_LISTS") { dirs.push(PathBuf::from(d)); }
        dirs.push(profile.join("filter-lists"));
        dirs.push(PathBuf::from("target/filter-lists"));
        dirs.push(PathBuf::from("../../target/filter-lists"));
        for dir in dirs {
            if let Some((shield, n)) = build_shield(profile, &dir) {
                return (Arc::new(shield), n);
            }
        }
        log("SHIELD", "no filter lists found; builtin rules only (daily update will fetch)".into());
        (Arc::new(Shield::from_rules(
            "||ads.example.com^\n/ad.js$script,domain=127.0.0.1|oxide.test\n")), 0)
    }
    fn now_ms() -> i64 { (now() as i64) * 1000 }
    fn read_manifest(dir: &Path) -> ListManifest {
        std::fs::read_to_string(dir.join("manifest.json"))
            .ok()
            .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
            .map(|v| ListManifest::from_json(&v))
            .unwrap_or_default()
    }
    fn write_manifest(dir: &Path, m: &ListManifest) {
        let tmp = dir.join(".manifest.tmp");
        if std::fs::write(&tmp, m.to_json().to_string()).is_ok() {
            let _ = std::fs::rename(&tmp, dir.join("manifest.json"));
        }
    }
    /// Daily filter-list auto-update (Phase 2): check on launch, fetch
    /// only stale/missing lists into `<profile>/filter-lists/` (runtime
    /// download, never bundled), validate, atomically replace, rebuild
    /// + hot-swap the engine. Runs on a background thread; offline or
    /// failed fetches keep the previous lists and never block launch.
    /// OXIDE_FILTER_LIST_BASE overrides the host (loopback tests);
    /// OXIDE_NO_FILTER_UPDATE=1 disables (offline proof / user opt-out
    /// plumbing). curl is used for HTTPS (present on Linux/macOS and
    /// Windows 10+ as curl.exe); no telemetry, plain list GETs only.
    fn spawn_filter_update(sh: Arc<Shared>) {
        if sh.cfg.shield_stand_down.load(std::sync::atomic::Ordering::Relaxed) {
            log("SHIELD", "filter-list update skipped: Shield stand-down (uBlock active)".into());
            return;
        }
        if std::env::var("OXIDE_NO_FILTER_UPDATE").map(|v| v == "1").unwrap_or(false) {
            log("SHIELD", "filter-list update disabled by env".into());
            sh.snap.lock().unwrap().shield_update_status = "disabled".into();
            return;
        }
        std::thread::spawn(move || {
            let dir = sh.cfg.profile.join("filter-lists");
            let _ = std::fs::create_dir_all(&dir);
            let mut manifest = read_manifest(&dir);
            let selection = disabled_lists_from_profile(&sh.cfg.profile);
            let due: Vec<_> = manifest.due_selected(&selection, now_ms(),
                |f| dir.join(f).exists()).into_iter().cloned().collect();
            if due.is_empty() {
                log("SHIELD", format!("filter lists fresh ({} lists, updated {} ms ago)",
                    CATALOG.len(),
                    now_ms() - manifest.oldest_fetched_ms().unwrap_or(now_ms())));
                let mut snap = sh.snap.lock().unwrap();
                snap.shield_lists_updated_ms = manifest.oldest_fetched_ms().unwrap_or(0);
                snap.shield_update_status = "fresh".into();
                return;
            }
            log("SHIELD", format!("filter-list update: {} of {} lists stale/missing",
                due.len(), CATALOG.len()));
            sh.snap.lock().unwrap().shield_update_status = "checking".into();
            let base = std::env::var("OXIDE_FILTER_LIST_BASE").ok()
                .filter(|b| !b.is_empty());
            let (mut ok, mut failed) = (0usize, 0usize);
            for entry in &due {
                let urls: Vec<String> = match &base {
                    Some(b) => vec![format!("{}/{}", b.trim_end_matches('/'), entry.file)],
                    None => {
                        let mut v = vec![entry.url.to_string()];
                        if let Some(f) = entry.fallback { v.push(f.to_string()); }
                        v
                    }
                };
                let tmp = dir.join(format!(".{}.tmp", entry.file));
                let mut fetched = false;
                for url in &urls {
                    let status = std::process::Command::new("curl")
                        .args(["-fsSL", "--max-time", "30", "-o"])
                        .arg(&tmp).arg(url)
                        .stdout(std::process::Stdio::null())
                        .stderr(std::process::Stdio::null())
                        .status();
                    if status.map(|st| st.success()).unwrap_or(false) {
                        if let Ok(body) = std::fs::read_to_string(&tmp) {
                            if looks_like_filter_list(&body) {
                                if std::fs::rename(&tmp, dir.join(entry.file)).is_ok() {
                                    manifest.record(entry.file, now_ms(), body.len() as u64);
                                    fetched = true;
                                    break;
                                }
                            } else {
                                log("SHIELD", format!("rejected {} from {url}: not a filter list", entry.file));
                            }
                        }
                    }
                }
                let _ = std::fs::remove_file(&tmp);
                if fetched { ok += 1; } else { failed += 1; }
            }
            manifest.last_attempt_ms = now_ms();
            manifest.last_attempt_ok = failed == 0;
            write_manifest(&dir, &manifest);
            if ok > 0 && sh.cfg.shield_stand_down.load(
                std::sync::atomic::Ordering::Relaxed) {
                log("SHIELD", "filter lists updated on disk; engine swap skipped (stand-down)".into());
            } else if ok > 0 {
                // Invalidate serialized cache: list bytes changed.
                let _ = std::fs::remove_file(sh.cfg.profile.join("shield-engine.meta"));
                if let Some((shield, n)) = build_shield(&sh.cfg.profile, &dir) {
                    *sh.cfg.shield.write().unwrap() = Arc::new(shield);
                    *sh.cfg.shield_lists.write().unwrap() = n;
                    log("SHIELD", format!("filter-list update done ok={ok} failed={failed}; engine hot-swapped lists={n}"));
                }
            } else {
                log("SHIELD", format!("filter-list update failed (offline?): ok=0 failed={failed}; keeping previous lists"));
            }
            let mut snap = sh.snap.lock().unwrap();
            snap.shield_lists_updated_ms = manifest.oldest_fetched_ms().unwrap_or(0);
            if sh.cfg.shield_stand_down.load(std::sync::atomic::Ordering::Relaxed) {
                snap.shield_update_status = "stand-down: uBlock active".into();
                return;
            }
            snap.shield_update_status = if failed == 0 {
                "updated".into()
            } else if ok > 0 {
                format!("partial ({ok} ok, {failed} failed)")
            } else {
                "offline — keeping previous lists".into()
            };
        });
    }

    pub fn run() -> i32 {
        let _ = api_hash(sys::CEF_API_VERSION_LAST, 0);
        let argv: Vec<String> = std::env::args().collect();
        let arg = |name: &str| argv.windows(2)
            .find(|w| w[0] == name).map(|w| w[1].clone());
        let profile = PathBuf::from(arg("--profile")
            .unwrap_or_else(|| "target/oxide-app-profile".into()));
        let ui_dir = PathBuf::from(arg("--ui-dir").unwrap_or_else(|| "ui".into()));
        let test_mode = argv.iter().any(|a| a == "--test-mode");
        let _ = std::fs::create_dir_all(profile.join("standard"));
        let _ = std::fs::create_dir_all(profile.join("standard"));
        let _ = std::fs::create_dir_all(profile.join("Downloads"));

        // Subprocesses re-exec this binary with --type=...; hand to CEF
        // before starting servers/shield (renderer must stay lean).
        if argv.iter().any(|a| a.starts_with("--type=")) {
            let args = args::Args::new();
            let mut app = OxideApp::new();
            return execute_process(Some(args.as_main_args()), Some(&mut app),
                std::ptr::null_mut());
        }

        let want_port: u16 = arg("--port").and_then(|v| v.parse().ok()).unwrap_or(0);
        let listener = TcpListener::bind(("127.0.0.1", want_port)).expect("loopback bind");
        let port = listener.local_addr().unwrap().port();
        let mut snap = load_state(&profile);
        snap.favicons = FaviconCache::load(&favicon_cache_path(&profile))
            .unwrap_or_default();
        for t in snap.tabs.iter_mut() {
            if t.kind == "standard" {
                let host = host_of(&t.url);
                t.favicon = snap.favicons.get(&host, now_ms())
                    .map(|u| u.to_string()).unwrap_or_default();
            }
        }
        if let Some(url) = argv.iter().skip(1)
            .find(|a| a.starts_with("https://") || a.starts_with("http://")) {
            let id = snap.next_tab.max(1);
            snap.next_tab = id + 1;
            snap.tabs.push(TabSnap { id, kind: "standard".into(),
                title: url.clone(), url: url.clone(), ..Default::default() });
            snap.active = id;
            log("APP", format!("opened URL from argv tab={id}"));
        }
        // Bundled Getrix extension: seed registry + path before CEF
        // builds its command line, so --load-extension includes it on
        // first run too. Respects the persisted user toggle.
        seed_bundled_getrix(&profile, &ui_dir,
            snap.settings.extra.get(GETRIX_SETTING_KEY).map(|v| v.as_str()));
        // uBlock-by-default: if it is already installed+enabled and the
        // user has not opted out, Shield stands down from the start —
        // the engine is never built (no list parse, no memory).
        let ublock_state = detect_ublock(&profile,
            &ExtensionRegistry::load(&profile.join("extensions.json"))
                .unwrap_or_default());
        snap.ublock_installed = ublock_state.installed;
        snap.ublock_enabled = ublock_state.enabled;
        snap.shield_stand_down =
            shield_stand_down(ublock_choice(&snap), ublock_state);
        let (shield, shield_lists) = if snap.shield_stand_down {
            log("SHIELD", format!(
                "stand-down at startup: uBlock installed={} enabled={} choice={}; engine not built",
                ublock_state.installed, ublock_state.enabled,
                ublock_choice(&snap).as_str()));
            (Arc::new(Shield::empty()), 0)
        } else {
            load_shield(&profile)
        };
        if snap.shield_stand_down {
            snap.shield_update_status = "stand-down: uBlock active".into();
        }
        snap.shield_lists_updated_ms =
            read_manifest(&profile.join("filter-lists")).oldest_fetched_ms().unwrap_or(0);
        log("APP", format!("profile={} ui={} port={port} test={test_mode} onboarded={} restored_tabs={}",
            profile.display(), ui_dir.display(), snap.onboarded, snap.tabs.len()));
        snap.system_json = system_json(&system_settings(&snap.settings.extra));
        let stand_down = snap.shield_stand_down;
        let sh_arc = Arc::new(Shared {
            snap: Mutex::new(snap),
            actions: Mutex::new(Vec::new()),
            cfg: Cfg { profile: profile.clone(), ui_dir, port, test_mode,
                shield: RwLock::new(shield), shield_lists: RwLock::new(shield_lists),
                shield_cache: Mutex::new(std::collections::HashMap::new()),
                shield_stand_down: std::sync::atomic::AtomicBool::new(
                    stand_down),
                permissions: Mutex::new(SitePermissions::load_from(
                    &profile.join("site-permissions.json"))
                    .map(|(s, _)| s).unwrap_or_default()),
                media: Mutex::new(MediaSniffer::new()) },
        });
        std::env::set_var("OXIDE_PROFILE", profile.display().to_string());
        let _ = SHARED.set(sh_arc.clone());
        refresh_features(&sh_arc);
        // Clear-cookies-on-exit + history retention (Android parity):
        // enforced before CEF starts, so no page ever sees the old
        // cookies/history. Cookie stores are per-context files.
        {
            let extra = &sh_arc.snap.lock().unwrap().settings.extra.clone();
            if extra.get("clearCookiesOnExit").map(|v| v == "true").unwrap_or(false) {
                let mut dirs = vec![profile.join("standard")];
                if let Ok(rd) = std::fs::read_dir(profile.join("containers")) {
                    dirs.extend(rd.flatten().map(|e| e.path()));
                }
                for d in dirs {
                    for f in ["Default/Cookies", "Default/Network/Cookies",
                              "Cookies", "Network/Cookies"] {
                        let _ = std::fs::remove_file(d.join(f));
                    }
                }
                log("PRIVACY", "clearCookiesOnExit: cookie stores wiped".into());
            }
            let days: u64 = extra.get("historyRetentionDays")
                .and_then(|v| v.parse().ok()).unwrap_or(0);
            if days > 0 {
                let cutoff = now().saturating_sub(days * 86400);
                let mut snap = sh_arc.snap.lock().unwrap();
                let before = snap.history.len();
                snap.history.retain(|e| e.ts >= cutoff);
                if snap.history.len() != before {
                    log("PRIVACY", format!(
                        "historyRetentionDays={days}: pruned {} entries",
                        before - snap.history.len()));
                }
            }
        }
        seed_network_preferences(&profile);
        spawn_filter_update(sh_arc.clone());
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let sh = sh_arc.clone();
                std::thread::spawn(move || handle_http(stream, sh));
            }
        });

        let args = args::Args::new();
        let mut app = OxideApp::new();
        let code = execute_process(Some(args.as_main_args()), Some(&mut app),
            std::ptr::null_mut());
        if code >= 0 { return code; }
        let no_sandbox = cfg!(target_os = "windows")
            || std::env::var("OXIDE_NO_SANDBOX")
            .map(|v| v == "1").unwrap_or(false);
        let settings = Settings {
            no_sandbox: if no_sandbox { 1 } else { 0 },
            root_cache_path: CefString::from(profile.display().to_string().as_str()),
            // Global/default profile = pre-existing "standard" dir so
            // cookies/extensions share one persistent profile.
            cache_path: CefString::from(profile.join("standard").display().to_string().as_str()),
            log_severity: LogSeverity::WARNING,
            ..Default::default()
        };
        let ok = initialize(Some(args.as_main_args()), Some(&settings),
            Some(&mut app), std::ptr::null_mut());
        log("CEF", format!("initialize -> {ok}"));
        if ok == 0 { return 1; }
        run_message_loop();
        shutdown();
        persist(&shared());
        log("APP", "shutdown clean".into());
        0
    }
}

#[cfg(feature = "cef")]
fn main() {
    std::process::exit(app::run());
}
