//! User settings. Defaults encode the product guardrails: Shield on,
//! third-party cookies blocked, GPC on, Tor prewarm off (an ISP can see
//! Tor use), Google Translate opt-in only, extensions off in private/Tor,
//! uBlock is ON by default (Android parity, 2026-12-21): the choice is
//! tri-state (`UblockDefault::Never` = never asked, first run queues the
//! install; `On` = explicit yes; `Off` = explicit opt-out, never
//! re-queued). Loading is per-field tolerant:
//! a missing/wrong-typed field falls back to its default, unknown fields
//! are ignored, so old and new builds can share a profile directory.

use crate::filter_lists::ListSelection;
use crate::persist::{get_arr, get_bool, get_f64, get_i64, get_str, get_u64};
use serde_json::{json, Value};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Theme { System, Dark, Light }
impl Theme {
    pub fn as_str(self) -> &'static str {
        match self { Theme::System => "system", Theme::Dark => "dark", Theme::Light => "light" }
    }
    fn from_str(s: &str) -> Option<Self> {
        Some(match s { "system" => Theme::System, "dark" => Theme::Dark, "light" => Theme::Light, _ => return None })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShieldLevel { Standard, Aggressive }
impl ShieldLevel {
    pub fn as_str(self) -> &'static str {
        match self { ShieldLevel::Standard => "standard", ShieldLevel::Aggressive => "aggressive" }
    }
    pub fn from_str(s: &str) -> Option<Self> {
        Some(match s { "standard" => ShieldLevel::Standard, "aggressive" => ShieldLevel::Aggressive, _ => return None })
    }
}

/// uBlock-by-default choice (desktop parity with Android v41).
/// `Never` means the user has never been asked / never chosen: it is
/// the fresh-profile default and behaves as ON for the one-time
/// first-run install queue, but is distinguishable from an explicit
/// `On` so the queue fires once, not on every launch. `Off` is an
/// explicit opt-out: never queue, and Shield stays the active engine
/// even if uBlock happens to still be installed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UblockDefault { Never, On, Off }
impl UblockDefault {
    pub fn as_str(self) -> &'static str {
        match self { UblockDefault::Never => "never", UblockDefault::On => "on", UblockDefault::Off => "off" }
    }
    pub fn from_str(s: &str) -> Option<Self> {
        Some(match s.trim().to_ascii_lowercase().as_str() {
            "never" => UblockDefault::Never,
            "on" | "true" | "1" => UblockDefault::On,
            "off" | "false" | "0" => UblockDefault::Off,
            _ => return None,
        })
    }
    /// Default-ON semantics: anything but an explicit opt-out wants
    /// uBlock present.
    pub fn wants_ublock(self) -> bool { self != UblockDefault::Off }
    pub fn is_opt_out(self) -> bool { self == UblockDefault::Off }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WebRtcPolicy {
    /// Default: only the default public interface (no local IP leak).
    DefaultPublicInterfaceOnly,
    /// Tor/private hardening: no WebRTC at all.
    Disabled,
    /// Explicit user opt-in (breaks some calls less, leaks more).
    AllowAll,
}
impl WebRtcPolicy {
    pub fn as_str(self) -> &'static str {
        match self {
            WebRtcPolicy::DefaultPublicInterfaceOnly => "default_public_only",
            WebRtcPolicy::Disabled => "disabled",
            WebRtcPolicy::AllowAll => "allow_all",
        }
    }
    fn from_str(s: &str) -> Option<Self> {
        Some(match s {
            "default_public_only" => WebRtcPolicy::DefaultPublicInterfaceOnly,
            "disabled" => WebRtcPolicy::Disabled,
            "allow_all" => WebRtcPolicy::AllowAll,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StartupBehavior { RestoreSession, NewTab, HomePage }
impl StartupBehavior {
    pub fn as_str(self) -> &'static str {
        match self {
            StartupBehavior::RestoreSession => "restore_session",
            StartupBehavior::NewTab => "new_tab",
            StartupBehavior::HomePage => "home_page",
        }
    }
    fn from_str(s: &str) -> Option<Self> {
        Some(match s {
            "restore_session" => StartupBehavior::RestoreSession,
            "new_tab" => StartupBehavior::NewTab,
            "home_page" => StartupBehavior::HomePage,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Settings {
    pub theme: Theme,
    pub accent: String, // ember/amber glass identity; hex or named token
    pub homepage: String,
    pub search_engine_id: String,
    pub shield_enabled: bool,
    pub shield_level: ShieldLevel,
    pub https_only: bool,
    pub global_privacy_control: bool,
    pub do_not_track: bool,
    pub block_third_party_cookies: bool,
    pub fingerprint_protection: bool,
    pub webrtc_policy: WebRtcPolicy,
    pub startup: StartupBehavior,
    pub download_dir: Option<String>,
    pub ask_where_to_save: bool,
    pub tor_prewarm: bool,
    pub google_translate_opt_in: bool,
    pub extensions_in_private: bool,
    pub ublock_suggestion_dismissed: bool,
    pub ublock_default: UblockDefault,
    pub media_autoplay: bool,
    pub tab_sleeping: bool,
    pub tab_sleep_after_minutes: u32,
    pub default_zoom: f64,
    pub font_size: u32,
    pub language: String,
    pub clear_history_on_exit: bool,
    pub clear_downloads_on_exit: bool,
    pub history_retention_days: u32, // 0 = forever
    pub show_bookmarks_bar: bool,
    pub show_home_button: bool,
    // Phase 8 settings expansion (Android parity + desktop breadth).
    pub doh_provider: String, // off|cloudflare|quad9|mullvad|adguard|controld|nextdns|google|custom
    pub doh_custom_url: String,
    pub cosmetic_filtering: bool,
    pub cookie_consent_auto_reject: bool,
    /// Catalog filter lists the user turned off (file names, catalog
    /// order). Empty = all enabled; see `filter_lists::ListSelection`.
    pub disabled_filter_lists: Vec<String>,
    pub search_suggestions: bool, // local history/bookmarks/tabs only, never network
    pub custom_search_url: String, // template containing %s
    pub glass_intensity: String, // solid|subtle|vivid
    pub reduce_motion: bool,
    pub warn_close_multiple_tabs: bool,
    pub site_notifications: String, // ask|block|allow
    pub site_camera: String,
    pub site_microphone: String,
    pub site_location: String,
    pub site_popups: String,
    pub phishing_protection: bool,
    pub pwned_password_check: bool, // opt-in, prefix-only
    pub clear_cookies_on_exit: bool,
    pub tab_layout: String, // top|vertical
    pub check_default_browser: bool,
    // Separate search engines for private/Tor windows. Empty = inherit
    // (private inherits the standard engine; Tor inherits private, then
    // standard), so old profiles keep exactly their old behaviour.
    pub private_search_engine_id: String,
    pub tor_search_engine_id: String,
    /// Preferred web languages in order (BCP-47 tags). Empty = derive
    /// from `language` alone.
    pub accept_languages: Vec<String>,
    pub spellcheck_enabled: bool,
    /// Spellcheck dictionaries (BCP-47 tags). Empty = `language`.
    pub spellcheck_languages: Vec<String>,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            theme: Theme::System,
            accent: "ember".to_string(),
            homepage: String::new(),
            search_engine_id: "duckduckgo".to_string(),
            shield_enabled: true,
            shield_level: ShieldLevel::Standard,
            https_only: true,
            global_privacy_control: true,
            do_not_track: false,
            block_third_party_cookies: true,
            fingerprint_protection: true,
            webrtc_policy: WebRtcPolicy::DefaultPublicInterfaceOnly,
            startup: StartupBehavior::RestoreSession,
            download_dir: None,
            ask_where_to_save: false,
            tor_prewarm: false,
            google_translate_opt_in: false,
            extensions_in_private: false,
            ublock_suggestion_dismissed: false,
            ublock_default: UblockDefault::Never,
            media_autoplay: false,
            tab_sleeping: false, // Qasim: no auto sleeping tabs by default
            tab_sleep_after_minutes: 30,
            default_zoom: 1.0,
            font_size: 16,
            language: "en".to_string(),
            clear_history_on_exit: false,
            clear_downloads_on_exit: false,
            history_retention_days: 0,
            show_bookmarks_bar: true,
            show_home_button: true,
            doh_provider: "quad9".to_string(),
            doh_custom_url: String::new(),
            cosmetic_filtering: true,
            cookie_consent_auto_reject: true,
            disabled_filter_lists: Vec::new(),
            search_suggestions: true,
            custom_search_url: String::new(),
            glass_intensity: "subtle".to_string(),
            reduce_motion: false,
            warn_close_multiple_tabs: true,
            site_notifications: "ask".to_string(),
            site_camera: "ask".to_string(),
            site_microphone: "ask".to_string(),
            site_location: "ask".to_string(),
            site_popups: "block".to_string(),
            phishing_protection: true,
            pwned_password_check: false,
            clear_cookies_on_exit: false,
            tab_layout: "top".to_string(),
            check_default_browser: true,
            private_search_engine_id: String::new(),
            tor_search_engine_id: String::new(),
            accept_languages: Vec::new(),
            spellcheck_enabled: true,
            spellcheck_languages: Vec::new(),
        }
    }
}

impl Settings {
    /// Per-list Shield selection view of `disabled_filter_lists`.
    pub fn filter_list_selection(&self) -> ListSelection {
        ListSelection::from_disabled(self.disabled_filter_lists.iter())
    }
    pub fn is_filter_list_enabled(&self, file: &str) -> bool {
        self.filter_list_selection().is_enabled(file)
    }
    /// Enable/disable one catalog list; false for a non-catalog name.
    /// The shell must rebuild the Shield engine + cosmetic set and
    /// re-check the update manifest after a change takes effect.
    pub fn set_filter_list_enabled(&mut self, file: &str, enabled: bool) -> bool {
        let mut sel = self.filter_list_selection();
        if !sel.set_enabled(file, enabled) { return false; }
        self.disabled_filter_lists = sel.disabled_files().to_vec();
        true
    }

    /// Clamp numeric fields into sane ranges; called after load and edit.
    pub fn sanitized(mut self) -> Self {
        self.default_zoom = if self.default_zoom.is_finite() {
            self.default_zoom.clamp(0.25, 5.0)
        } else { 1.0 };
        self.font_size = self.font_size.clamp(9, 32);
        self.tab_sleep_after_minutes = self.tab_sleep_after_minutes.clamp(1, 24 * 60);
        self.history_retention_days = self.history_retention_days.min(3650);
        if self.search_engine_id.trim().is_empty() {
            self.search_engine_id = Settings::default().search_engine_id;
        }
        if self.language.trim().is_empty() { self.language = "en".to_string(); }
        if self.accent.trim().is_empty() { self.accent = "ember".to_string(); }
        let perm = |v: &str| matches!(v, "ask" | "block" | "allow");
        if !perm(&self.site_notifications) { self.site_notifications = "ask".into(); }
        if !perm(&self.site_camera) { self.site_camera = "ask".into(); }
        if !perm(&self.site_microphone) { self.site_microphone = "ask".into(); }
        if !perm(&self.site_location) { self.site_location = "ask".into(); }
        if !perm(&self.site_popups) { self.site_popups = "block".into(); }
        if !matches!(self.glass_intensity.as_str(), "solid" | "subtle" | "vivid") {
            self.glass_intensity = "subtle".into();
        }
        if !matches!(self.tab_layout.as_str(), "top" | "vertical") {
            self.tab_layout = "top".into();
        }
        // Drop unknown/duplicate list names, catalog order.
        self.disabled_filter_lists =
            ListSelection::from_disabled(self.disabled_filter_lists.iter())
                .disabled_files().to_vec();
        if !matches!(self.doh_provider.as_str(),
            "off" | "cloudflare" | "quad9" | "mullvad" | "adguard" | "controld" | "nextdns" | "google" | "custom") {
            self.doh_provider = "quad9".into();
        }
        self.private_search_engine_id = self.private_search_engine_id.trim().to_string();
        self.tor_search_engine_id = self.tor_search_engine_id.trim().to_string();
        self.accept_languages = clean_language_tags(&self.accept_languages);
        self.spellcheck_languages = clean_language_tags(&self.spellcheck_languages);
        self
    }

    /// Effective search engine id for a window kind, following the
    /// inherit chain Tor -> private -> standard. Never empty (the
    /// standard id is defaulted in `sanitized`).
    pub fn search_engine_id_for(&self, profile: crate::ProfileKind) -> &str {
        use crate::ProfileKind::*;
        match profile {
            Tor if !self.tor_search_engine_id.is_empty() => &self.tor_search_engine_id,
            Tor | Private if !self.private_search_engine_id.is_empty() => {
                &self.private_search_engine_id
            }
            _ => &self.search_engine_id,
        }
    }

    /// Languages to advertise, most-preferred first. Falls back to the
    /// UI `language` when no explicit list is set.
    pub fn effective_accept_languages(&self) -> Vec<String> {
        if self.accept_languages.is_empty() {
            vec![self.language.clone()]
        } else {
            self.accept_languages.clone()
        }
    }

    /// `Accept-Language` header value with descending q-values, e.g.
    /// `en-US,en;q=0.9,de;q=0.8`. The first language carries no q
    /// (implicit 1.0); q floors at 0.1 so later entries stay valid.
    pub fn accept_language_header(&self) -> String {
        self.effective_accept_languages()
            .iter()
            .enumerate()
            .map(|(i, tag)| {
                if i == 0 {
                    tag.clone()
                } else {
                    let q = (1.0 - 0.1 * i as f64).max(0.1);
                    format!("{tag};q={q:.1}")
                }
            })
            .collect::<Vec<_>>()
            .join(",")
    }

    /// Dictionaries to load for spellcheck (empty when disabled).
    pub fn effective_spellcheck_languages(&self) -> Vec<String> {
        if !self.spellcheck_enabled {
            return Vec::new();
        }
        if self.spellcheck_languages.is_empty() {
            vec![self.language.clone()]
        } else {
            self.spellcheck_languages.clone()
        }
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "theme": self.theme.as_str(), "accent": self.accent,
            "homepage": self.homepage, "search_engine_id": self.search_engine_id,
            "shield_enabled": self.shield_enabled,
            "shield_level": self.shield_level.as_str(),
            "https_only": self.https_only,
            "global_privacy_control": self.global_privacy_control,
            "do_not_track": self.do_not_track,
            "block_third_party_cookies": self.block_third_party_cookies,
            "fingerprint_protection": self.fingerprint_protection,
            "webrtc_policy": self.webrtc_policy.as_str(),
            "startup": self.startup.as_str(),
            "download_dir": self.download_dir,
            "ask_where_to_save": self.ask_where_to_save,
            "tor_prewarm": self.tor_prewarm,
            "google_translate_opt_in": self.google_translate_opt_in,
            "extensions_in_private": self.extensions_in_private,
            "ublock_suggestion_dismissed": self.ublock_suggestion_dismissed,
            "ublock_default": self.ublock_default.as_str(),
            "media_autoplay": self.media_autoplay,
            "tab_sleeping": self.tab_sleeping,
            "tab_sleep_after_minutes": self.tab_sleep_after_minutes,
            "default_zoom": self.default_zoom, "font_size": self.font_size,
            "language": self.language,
            "clear_history_on_exit": self.clear_history_on_exit,
            "clear_downloads_on_exit": self.clear_downloads_on_exit,
            "history_retention_days": self.history_retention_days,
            "show_bookmarks_bar": self.show_bookmarks_bar,
            "show_home_button": self.show_home_button,
            "doh_provider": self.doh_provider, "doh_custom_url": self.doh_custom_url,
            "cosmetic_filtering": self.cosmetic_filtering,
            "cookie_consent_auto_reject": self.cookie_consent_auto_reject,
            "disabled_filter_lists": self.disabled_filter_lists,
            "search_suggestions": self.search_suggestions,
            "custom_search_url": self.custom_search_url,
            "glass_intensity": self.glass_intensity,
            "reduce_motion": self.reduce_motion,
            "warn_close_multiple_tabs": self.warn_close_multiple_tabs,
            "site_notifications": self.site_notifications,
            "site_camera": self.site_camera,
            "site_microphone": self.site_microphone,
            "site_location": self.site_location,
            "site_popups": self.site_popups,
            "phishing_protection": self.phishing_protection,
            "pwned_password_check": self.pwned_password_check,
            "clear_cookies_on_exit": self.clear_cookies_on_exit,
            "tab_layout": self.tab_layout,
            "check_default_browser": self.check_default_browser,
            "private_search_engine_id": self.private_search_engine_id,
            "tor_search_engine_id": self.tor_search_engine_id,
            "accept_languages": self.accept_languages,
            "spellcheck_enabled": self.spellcheck_enabled,
            "spellcheck_languages": self.spellcheck_languages,
        })
    }

    pub(crate) fn from_json(v: &Value) -> Self {
        let d = Settings::default();
        let s = Settings {
            theme: get_str(v, "theme").and_then(Theme::from_str).unwrap_or(d.theme),
            accent: get_str(v, "accent").unwrap_or(&d.accent).to_string(),
            homepage: get_str(v, "homepage").unwrap_or("").to_string(),
            search_engine_id: get_str(v, "search_engine_id")
                .unwrap_or(&d.search_engine_id).to_string(),
            shield_enabled: get_bool(v, "shield_enabled").unwrap_or(d.shield_enabled),
            shield_level: get_str(v, "shield_level")
                .and_then(ShieldLevel::from_str).unwrap_or(d.shield_level),
            https_only: get_bool(v, "https_only").unwrap_or(d.https_only),
            global_privacy_control: get_bool(v, "global_privacy_control")
                .unwrap_or(d.global_privacy_control),
            do_not_track: get_bool(v, "do_not_track").unwrap_or(d.do_not_track),
            block_third_party_cookies: get_bool(v, "block_third_party_cookies")
                .unwrap_or(d.block_third_party_cookies),
            fingerprint_protection: get_bool(v, "fingerprint_protection")
                .unwrap_or(d.fingerprint_protection),
            webrtc_policy: get_str(v, "webrtc_policy")
                .and_then(WebRtcPolicy::from_str).unwrap_or(d.webrtc_policy),
            startup: get_str(v, "startup")
                .and_then(StartupBehavior::from_str).unwrap_or(d.startup),
            download_dir: get_str(v, "download_dir").map(str::to_string),
            ask_where_to_save: get_bool(v, "ask_where_to_save").unwrap_or(d.ask_where_to_save),
            tor_prewarm: get_bool(v, "tor_prewarm").unwrap_or(d.tor_prewarm),
            google_translate_opt_in: get_bool(v, "google_translate_opt_in")
                .unwrap_or(d.google_translate_opt_in),
            extensions_in_private: get_bool(v, "extensions_in_private")
                .unwrap_or(d.extensions_in_private),
            ublock_suggestion_dismissed: get_bool(v, "ublock_suggestion_dismissed")
                .unwrap_or(d.ublock_suggestion_dismissed),
            // Legacy migration: a dismissed uBlock suggestion in an old
            // profile is an opt-out; never resurrect the install queue
            // for someone who already said no.
            ublock_default: get_str(v, "ublock_default")
                .and_then(UblockDefault::from_str)
                .unwrap_or(if get_bool(v, "ublock_suggestion_dismissed").unwrap_or(false) {
                    UblockDefault::Off
                } else { d.ublock_default }),
            media_autoplay: get_bool(v, "media_autoplay").unwrap_or(d.media_autoplay),
            tab_sleeping: get_bool(v, "tab_sleeping").unwrap_or(d.tab_sleeping),
            tab_sleep_after_minutes: get_u64(v, "tab_sleep_after_minutes")
                .unwrap_or(u64::from(d.tab_sleep_after_minutes)) as u32,
            default_zoom: get_f64(v, "default_zoom").unwrap_or(d.default_zoom),
            font_size: get_u64(v, "font_size").unwrap_or(u64::from(d.font_size)) as u32,
            language: get_str(v, "language").unwrap_or(&d.language).to_string(),
            clear_history_on_exit: get_bool(v, "clear_history_on_exit")
                .unwrap_or(d.clear_history_on_exit),
            clear_downloads_on_exit: get_bool(v, "clear_downloads_on_exit")
                .unwrap_or(d.clear_downloads_on_exit),
            history_retention_days: get_u64(v, "history_retention_days")
                .unwrap_or(u64::from(d.history_retention_days)) as u32,
            show_bookmarks_bar: get_bool(v, "show_bookmarks_bar").unwrap_or(d.show_bookmarks_bar),
            show_home_button: get_bool(v, "show_home_button").unwrap_or(d.show_home_button),
            doh_provider: get_str(v, "doh_provider").unwrap_or(&d.doh_provider).to_string(),
            doh_custom_url: get_str(v, "doh_custom_url").unwrap_or("").to_string(),
            cosmetic_filtering: get_bool(v, "cosmetic_filtering").unwrap_or(d.cosmetic_filtering),
            cookie_consent_auto_reject: get_bool(v, "cookie_consent_auto_reject").unwrap_or(d.cookie_consent_auto_reject),
            // Missing/wrong-typed (old profile) = all lists enabled.
            disabled_filter_lists: ListSelection::from_json(
                &Value::Array(get_arr(v, "disabled_filter_lists").to_vec()))
                .disabled_files().to_vec(),
            search_suggestions: get_bool(v, "search_suggestions").unwrap_or(d.search_suggestions),
            custom_search_url: get_str(v, "custom_search_url").unwrap_or("").to_string(),
            glass_intensity: get_str(v, "glass_intensity").unwrap_or(&d.glass_intensity).to_string(),
            reduce_motion: get_bool(v, "reduce_motion").unwrap_or(d.reduce_motion),
            warn_close_multiple_tabs: get_bool(v, "warn_close_multiple_tabs").unwrap_or(d.warn_close_multiple_tabs),
            site_notifications: get_str(v, "site_notifications").unwrap_or(&d.site_notifications).to_string(),
            site_camera: get_str(v, "site_camera").unwrap_or(&d.site_camera).to_string(),
            site_microphone: get_str(v, "site_microphone").unwrap_or(&d.site_microphone).to_string(),
            site_location: get_str(v, "site_location").unwrap_or(&d.site_location).to_string(),
            site_popups: get_str(v, "site_popups").unwrap_or(&d.site_popups).to_string(),
            phishing_protection: get_bool(v, "phishing_protection").unwrap_or(d.phishing_protection),
            pwned_password_check: get_bool(v, "pwned_password_check").unwrap_or(d.pwned_password_check),
            clear_cookies_on_exit: get_bool(v, "clear_cookies_on_exit").unwrap_or(d.clear_cookies_on_exit),
            tab_layout: get_str(v, "tab_layout").unwrap_or(&d.tab_layout).to_string(),
            check_default_browser: get_bool(v, "check_default_browser").unwrap_or(d.check_default_browser),
            // Missing (old profile) = inherit / derive, never a surprise
            // engine or language change.
            private_search_engine_id: get_str(v, "private_search_engine_id").unwrap_or("").to_string(),
            tor_search_engine_id: get_str(v, "tor_search_engine_id").unwrap_or("").to_string(),
            accept_languages: get_arr(v, "accept_languages").iter()
                .filter_map(|i| i.as_str().map(str::to_string)).collect(),
            spellcheck_enabled: get_bool(v, "spellcheck_enabled").unwrap_or(d.spellcheck_enabled),
            spellcheck_languages: get_arr(v, "spellcheck_languages").iter()
                .filter_map(|i| i.as_str().map(str::to_string)).collect(),
        };
        s.sanitized()
    }
}

/// BCP-47-ish language tag sanity: primary subtag 2-3 letters, then
/// `-`-separated alphanumeric subtags of 2-8 chars (`en`, `en-US`,
/// `zh-Hant-TW`, `es-419`). Not a full BCP-47 validator — it rejects
/// header-injection shapes (spaces, commas, semicolons, q-values).
pub fn valid_language_tag(tag: &str) -> bool {
    let tag = tag.trim();
    if tag.is_empty() || tag.len() > 35 {
        return false;
    }
    let mut parts = tag.split('-');
    let primary = parts.next().unwrap_or("");
    if !(2..=3).contains(&primary.len()) || !primary.chars().all(|c| c.is_ascii_alphabetic()) {
        return false;
    }
    parts.all(|p| (2..=8).contains(&p.len()) && p.chars().all(|c| c.is_ascii_alphanumeric()))
}

/// Normalise a language list: valid tags only, primary subtag
/// lowercased / region uppercased (`EN-us` -> `en-US`), deduped
/// case-insensitively, capped at 10.
pub fn clean_language_tags(tags: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for tag in tags {
        let tag = tag.trim();
        if !valid_language_tag(tag) {
            continue;
        }
        let normalised = tag
            .split('-')
            .enumerate()
            .map(|(i, p)| {
                if i == 0 {
                    p.to_ascii_lowercase()
                } else if p.len() == 2 && p.chars().all(|c| c.is_ascii_alphabetic()) {
                    p.to_ascii_uppercase()
                } else if p.len() == 4 && p.chars().all(|c| c.is_ascii_alphabetic()) {
                    // Script subtag: Titlecase (Hant, Cyrl).
                    let lower = p.to_ascii_lowercase();
                    let mut chars = lower.chars();
                    match chars.next() {
                        Some(first) => first.to_ascii_uppercase().to_string() + chars.as_str(),
                        None => lower,
                    }
                } else {
                    p.to_string()
                }
            })
            .collect::<Vec<_>>()
            .join("-");
        if !out.iter().any(|t| t.eq_ignore_ascii_case(&normalised)) {
            out.push(normalised);
        }
        if out.len() >= 10 {
            break;
        }
    }
    out
}

/// Onboarding ("Your browser, your rules", Android parity): four screens,
/// resumable, versioned so a future major onboarding can re-show once.
pub const ONBOARDING_VERSION: u32 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum OnboardingStep { Welcome, ChooseShield, MakeItYours, Protected, Done }
impl OnboardingStep {
    pub fn as_str(self) -> &'static str {
        match self {
            OnboardingStep::Welcome => "welcome",
            OnboardingStep::ChooseShield => "choose_shield",
            OnboardingStep::MakeItYours => "make_it_yours",
            OnboardingStep::Protected => "protected",
            OnboardingStep::Done => "done",
        }
    }
    fn from_str(s: &str) -> Option<Self> {
        Some(match s {
            "welcome" => OnboardingStep::Welcome,
            "choose_shield" => OnboardingStep::ChooseShield,
            "make_it_yours" => OnboardingStep::MakeItYours,
            "protected" => OnboardingStep::Protected,
            "done" => OnboardingStep::Done,
            _ => return None,
        })
    }
    fn next(self) -> Self {
        match self {
            OnboardingStep::Welcome => OnboardingStep::ChooseShield,
            OnboardingStep::ChooseShield => OnboardingStep::MakeItYours,
            OnboardingStep::MakeItYours => OnboardingStep::Protected,
            OnboardingStep::Protected | OnboardingStep::Done => OnboardingStep::Done,
        }
    }
    fn prev(self) -> Self {
        match self {
            OnboardingStep::Welcome => OnboardingStep::Welcome,
            OnboardingStep::ChooseShield => OnboardingStep::Welcome,
            OnboardingStep::MakeItYours => OnboardingStep::ChooseShield,
            OnboardingStep::Protected => OnboardingStep::MakeItYours,
            OnboardingStep::Done => OnboardingStep::Protected,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Onboarding {
    pub step: OnboardingStep,
    pub completed_version: u32, // 0 = never completed
    pub completed_ms: Option<i64>,
    pub import_offered: bool,
    pub import_done: bool,
    pub skipped: bool,
}
impl Default for Onboarding {
    fn default() -> Self {
        Onboarding {
            step: OnboardingStep::Welcome, completed_version: 0,
            completed_ms: None, import_offered: false, import_done: false, skipped: false,
        }
    }
}
impl Onboarding {
    pub fn should_show(&self) -> bool { self.completed_version < ONBOARDING_VERSION }
    pub fn advance(&mut self, now_ms: i64) {
        self.step = self.step.next();
        if self.step == OnboardingStep::Done { self.finish(now_ms, false); }
    }
    pub fn back(&mut self) { self.step = self.step.prev(); }
    pub fn skip(&mut self, now_ms: i64) {
        self.step = OnboardingStep::Done;
        self.finish(now_ms, true);
    }
    fn finish(&mut self, now_ms: i64, skipped: bool) {
        self.completed_version = ONBOARDING_VERSION;
        self.completed_ms = Some(now_ms);
        self.skipped = skipped;
    }
    pub fn reset(&mut self) { *self = Onboarding::default(); }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "step": self.step.as_str(),
            "completed_version": self.completed_version,
            "completed_ms": self.completed_ms,
            "import_offered": self.import_offered,
            "import_done": self.import_done,
            "skipped": self.skipped,
        })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let d = Onboarding::default();
        Onboarding {
            step: get_str(v, "step").and_then(OnboardingStep::from_str).unwrap_or(d.step),
            completed_version: get_u64(v, "completed_version").unwrap_or(0) as u32,
            completed_ms: get_i64(v, "completed_ms"),
            import_offered: get_bool(v, "import_offered").unwrap_or(false),
            import_done: get_bool(v, "import_done").unwrap_or(false),
            skipped: get_bool(v, "skipped").unwrap_or(false),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn guardrail_defaults() {
        let s = Settings::default();
        assert!(s.shield_enabled && s.https_only && s.block_third_party_cookies);
        assert!(s.global_privacy_control && s.fingerprint_protection);
        assert!(!s.tor_prewarm, "Tor prewarm must be opt-in");
        assert!(!s.google_translate_opt_in && !s.extensions_in_private);
        assert!(!s.media_autoplay);
        assert_eq!(s.search_engine_id, "duckduckgo");
        assert!(s.cosmetic_filtering && s.search_suggestions && s.phishing_protection);
        assert!(!s.pwned_password_check, "Pwned check is opt-in");
        assert_eq!(s.site_popups, "block");
        assert_eq!(s.glass_intensity, "subtle");
        // uBlock default ON, but un-asked on a fresh profile.
        assert_eq!(s.ublock_default, UblockDefault::Never);
        assert!(s.ublock_default.wants_ublock() && !s.ublock_default.is_opt_out());
    }
    #[test]
    fn ublock_default_tri_state_and_legacy_migration() {
        assert_eq!(UblockDefault::from_str("never"), Some(UblockDefault::Never));
        assert_eq!(UblockDefault::from_str("ON"), Some(UblockDefault::On));
        assert_eq!(UblockDefault::from_str("off"), Some(UblockDefault::Off));
        assert_eq!(UblockDefault::from_str("maybe"), None);
        assert!(UblockDefault::Off.is_opt_out() && !UblockDefault::Off.wants_ublock());
        let mut s = Settings::default();
        s.ublock_default = UblockDefault::Off;
        assert_eq!(Settings::from_json(&s.to_json()).ublock_default, UblockDefault::Off);
        // Old profile, suggestion dismissed, no tri-state field: opt-out.
        let legacy = json!({"ublock_suggestion_dismissed": true});
        assert_eq!(Settings::from_json(&legacy).ublock_default, UblockDefault::Off);
        // Explicit choice beats the legacy flag.
        let explicit = json!({"ublock_suggestion_dismissed": true, "ublock_default": "on"});
        assert_eq!(Settings::from_json(&explicit).ublock_default, UblockDefault::On);
        // Garbage value falls back to never-asked, not to opt-out.
        let garbage = json!({"ublock_default": "banana"});
        assert_eq!(Settings::from_json(&garbage).ublock_default, UblockDefault::Never);
    }
    #[test]
    fn disabled_filter_lists_roundtrip_and_tolerance() {
        let mut s = Settings::default();
        assert!(s.disabled_filter_lists.is_empty(), "all lists on by default");
        assert!(s.is_filter_list_enabled("easylist.txt"));
        assert!(s.set_filter_list_enabled("fanboy_annoyance.txt", false));
        assert!(!s.set_filter_list_enabled("not-a-list.txt", false));
        assert!(!s.is_filter_list_enabled("fanboy_annoyance.txt"));
        let back = Settings::from_json(&s.to_json());
        assert_eq!(back.disabled_filter_lists, ["fanboy_annoyance.txt"]);
        assert_eq!(back.filter_list_selection().disabled_count(), 1);
        // Old profile without the field, and tampered values: all on /
        // unknown names dropped, never a phantom disabled list.
        assert!(Settings::from_json(&json!({})).disabled_filter_lists.is_empty());
        let evil = json!({"disabled_filter_lists": ["../../etc/passwd", 7, "easylist.txt", "easylist.txt"]});
        assert_eq!(Settings::from_json(&evil).disabled_filter_lists, ["easylist.txt"]);
        assert!(Settings::from_json(&json!({"disabled_filter_lists": "easylist.txt"}))
            .disabled_filter_lists.is_empty());
    }
    #[test]
    fn roundtrip() {
        let mut s = Settings::default();
        s.theme = Theme::Dark;
        s.shield_level = ShieldLevel::Aggressive;
        s.default_zoom = 1.25;
        s.download_dir = Some("/home/u/Downloads".into());
        assert_eq!(Settings::from_json(&s.to_json()), s);
    }
    #[test]
    fn tolerant_load_and_clamping() {
        let v = json!({
            "theme": "plaid", "shield_enabled": "yes", "default_zoom": 99.0,
            "font_size": 500, "tab_sleep_after_minutes": 0,
            "search_engine_id": "", "unknown_future_field": {"x": 1},
            "tor_prewarm": true
        });
        let s = Settings::from_json(&v);
        assert_eq!(s.theme, Theme::System);
        assert!(s.shield_enabled);
        assert_eq!(s.default_zoom, 5.0);
        assert_eq!(s.font_size, 32);
        assert_eq!(s.tab_sleep_after_minutes, 1);
        assert_eq!(s.search_engine_id, "duckduckgo");
        assert!(s.cosmetic_filtering && s.search_suggestions && s.phishing_protection);
        assert!(!s.pwned_password_check, "Pwned check is opt-in");
        assert_eq!(s.site_popups, "block");
        assert_eq!(s.glass_intensity, "subtle");
        assert!(s.tor_prewarm);
        assert_eq!(Settings::from_json(&Value::Null), Settings::default());
    }
    #[test]
    fn onboarding_flow() {
        let mut o = Onboarding::default();
        assert!(o.should_show());
        o.advance(1);
        assert_eq!(o.step, OnboardingStep::ChooseShield);
        o.back();
        assert_eq!(o.step, OnboardingStep::Welcome);
        o.back(); // clamped
        assert_eq!(o.step, OnboardingStep::Welcome);
        for _ in 0..4 { o.advance(100); }
        assert_eq!(o.step, OnboardingStep::Done);
        assert!(!o.should_show());
        assert_eq!(o.completed_ms, Some(100));
        assert!(!o.skipped);
        let back = Onboarding::from_json(&o.to_json());
        assert_eq!(back, o);
        let mut o2 = Onboarding::default();
        o2.skip(5);
        assert!(o2.skipped && !o2.should_show());
        o2.reset();
        assert!(o2.should_show());
    }
    #[test]
    fn private_tor_search_engine_inherit_chain() {
        use crate::ProfileKind::*;
        let mut s = Settings::default();
        // Old profile: everything inherits the standard engine.
        assert_eq!(s.search_engine_id_for(Standard), "duckduckgo");
        assert_eq!(s.search_engine_id_for(Private), "duckduckgo");
        assert_eq!(s.search_engine_id_for(Tor), "duckduckgo");
        s.private_search_engine_id = "brave".into();
        assert_eq!(s.search_engine_id_for(Private), "brave");
        assert_eq!(s.search_engine_id_for(Tor), "brave", "Tor inherits private");
        assert_eq!(s.search_engine_id_for(Standard), "duckduckgo");
        s.tor_search_engine_id = "startpage".into();
        assert_eq!(s.search_engine_id_for(Tor), "startpage");
        assert_eq!(s.search_engine_id_for(Container(1)), "duckduckgo");
        let back = Settings::from_json(&s.to_json());
        assert_eq!(back.private_search_engine_id, "brave");
        assert_eq!(back.tor_search_engine_id, "startpage");
        assert_eq!(Settings::from_json(&json!({})).private_search_engine_id, "");
    }
    #[test]
    fn accept_language_and_spellcheck() {
        let mut s = Settings::default();
        assert_eq!(s.accept_language_header(), "en");
        assert_eq!(s.effective_spellcheck_languages(), ["en"]);
        s.language = "de".into();
        assert_eq!(s.accept_language_header(), "de", "derives from UI language");
        s.accept_languages = vec!["EN-us".into(), "en".into(), "de".into(),
                                  "en-US".into(), "bad tag".into(), "fr;q=0.5".into()];
        s.spellcheck_languages = vec!["en-GB".into(), "zh-hant-tw".into()];
        let s = s.sanitized();
        assert_eq!(s.accept_languages, ["en-US", "en", "de"]);
        assert_eq!(s.accept_language_header(), "en-US,en;q=0.9,de;q=0.8");
        assert_eq!(s.spellcheck_languages, ["en-GB", "zh-Hant-TW"]);
        let back = Settings::from_json(&s.to_json());
        assert_eq!(back.accept_languages, s.accept_languages);
        assert_eq!(back.spellcheck_languages, s.spellcheck_languages);
        let mut off = back.clone();
        off.spellcheck_enabled = false;
        assert!(off.effective_spellcheck_languages().is_empty());
        assert!(!Settings::from_json(&off.to_json()).spellcheck_enabled);
        // Old profile: spellcheck on, languages derived.
        let old = Settings::from_json(&json!({"language": "fr"}));
        assert!(old.spellcheck_enabled);
        assert_eq!(old.accept_language_header(), "fr");
        assert!(valid_language_tag("es-419"));
        assert!(!valid_language_tag("en_US"));
        assert!(!valid_language_tag("e"));
        assert!(!valid_language_tag("en-"));
    }
    #[test]
    fn onboarding_resume_mid_flow() {
        let v = json!({"step": "make_it_yours", "completed_version": 0});
        let o = Onboarding::from_json(&v);
        assert_eq!(o.step, OnboardingStep::MakeItYours);
        assert!(o.should_show());
    }
}
