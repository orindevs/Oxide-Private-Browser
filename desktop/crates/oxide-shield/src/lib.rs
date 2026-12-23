//! Shield decision layer. The CEF resource handler will call `check`
//! from `OnBeforeResourceLoad`; keeping it CEF-free makes it benchable
//! and unit-testable without a Chromium download.

pub mod cosmetic;

pub use cosmetic::{
    cookie_consent_reject_js, domains_match, host_of_url,
    is_safe_cosmetic_selector, is_supported_scriptlet, parse_cosmetic_list,
    selectors_to_css, AppliedScriptlet, CosmeticFilters, CosmeticRule,
    CosmeticStats, Injection, InjectionOptions, ParsedList, ScriptletRule,
    SUPPORTED_SCRIPTLETS,
};

use adblock::request::Request;
use adblock::lists::ParseOptions;
use adblock::{Engine, FilterSet};
use std::sync::RwLock;

pub struct Shield {
    engine: RwLock<Engine>,
    cosmetic: CosmeticFilters,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    Allow,
    Block,
}

impl Shield {
    /// Empty engine: Shield stand-down state (uBlock active). Frees the
    /// real engine's memory when swapped in; every check allows.
    pub fn empty() -> Self {
        Self { engine: RwLock::new(Engine::default()),
               cosmetic: CosmeticFilters::empty() }
    }

    pub fn from_rules(rules: &str) -> Self {
        Self::from_lists([rules.to_owned()])
    }

    /// Build ONE engine from many lists (the real catalog: EasyList,
    /// EasyPrivacy, uBO, Brave, Fanboy...). All lists must be present at
    /// build time so `$badfilter`/unbreak rules resolve across lists;
    /// building per-list engines and OR-ing them would break exceptions.
    pub fn from_lists(lists: impl IntoIterator<Item = String>) -> Self {
        let lists: Vec<String> = lists.into_iter().collect();
        // Cosmetic/scriptlet rules come from the same list texts, so
        // network and cosmetic views can never disagree about which
        // lists are active.
        let cosmetic = CosmeticFilters::from_lists(
            lists.iter().map(String::as_str));
        let mut set = FilterSet::new(false);
        for list in lists {
            set.add_filter_list(list, ParseOptions::default());
        }
        Self { engine: RwLock::new(Engine::new_with_filter_set(set)), cosmetic }
    }

    /// Build from named lists with per-list enable/disable selection:
    /// a list `is_enabled(id)` rejects contributes no network,
    /// cosmetic, scriptlet, or exception rules. Pass oxide-core's
    /// `|f| settings.is_filter_list_enabled(f)`. Toggling a list
    /// means rebuilding through here (and invalidating the
    /// serialized-engine cache, whose key must include the selection).
    pub fn from_selected_lists(
        lists: impl IntoIterator<Item = (String, String)>,
        is_enabled: impl Fn(&str) -> bool,
    ) -> Self {
        Self::from_lists(lists.into_iter()
            .filter(|(id, _)| is_enabled(id))
            .map(|(_, text)| text))
    }

    /// Serialized engine (adblock-rust flatbuffer cache format). Lets
    /// desktop skip re-parsing ~10 MB of list text on every startup;
    /// format is versioned by the crate, not stable across upgrades.
    pub fn serialized(&self) -> Vec<u8> {
        let engine = self.engine.read().unwrap_or_else(|p| p.into_inner());
        engine.serialize()
    }

    /// Reload a `serialized()` engine. `None` on corrupt/version-mismatch
    /// data; caller falls back to `from_lists`. The serialized form
    /// carries network rules only: cosmetic/scriptlet rules are NOT
    /// restored, so pair this with `with_cosmetic` (built from the
    /// same enabled list texts) or cosmetic filtering silently
    /// stays off on the cache path.
    pub fn from_serialized(bytes: &[u8]) -> Option<Self> {
        let mut engine = Engine::default();
        engine.deserialize(bytes).ok()?;
        Some(Self { engine: RwLock::new(engine),
                    cosmetic: CosmeticFilters::empty() })
    }

    /// Attach cosmetic/scriptlet rules (see `from_serialized`).
    pub fn with_cosmetic(mut self, cosmetic: CosmeticFilters) -> Self {
        self.cosmetic = cosmetic;
        self
    }
    pub fn cosmetic(&self) -> &CosmeticFilters { &self.cosmetic }

    /// Cosmetic + scriptlet + cookie-consent injection for a page.
    /// Prefer `injection_for_url_with_tokens` per navigation; this
    /// full-generic form is for shells without a DOM token scan.
    pub fn injection_for_url(&self, url: &str, opts: &InjectionOptions) -> Injection {
        self.cosmetic.injection_for_url(url, opts)
    }
    pub fn injection_for_url_with_tokens(
        &self, url: &str, classes: &[&str], ids: &[&str],
        opts: &InjectionOptions,
    ) -> Injection {
        self.cosmetic.injection_for_url_with_tokens(url, classes, ids, opts)
    }

    /// Fail-open on unparseable requests: a Shield bug must never break
    /// navigation (Android parity).
    pub fn check(&self, url: &str, source_url: &str, request_type: &str) -> Decision {
        let Ok(req) = Request::new(url, source_url, request_type, "get") else {
            return Decision::Allow;
        };
        let engine = self.engine.read().unwrap_or_else(|p| p.into_inner());
        if engine.check_network_request(&req).should_block() {
            Decision::Block
        } else {
            Decision::Allow
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn blocks_ad_allows_content() {
        let s = Shield::from_rules("||ads.example.com^\n||tracker.example.net^$third-party\n");
        assert_eq!(s.check("https://ads.example.com/banner.js", "https://news.example/", "script"), Decision::Block);
        assert_eq!(s.check("https://news.example/article", "https://news.example/", "document"), Decision::Allow);
        assert_eq!(s.check("not a url", "", "script"), Decision::Allow);
    }
    #[test]
    fn blocks_same_host_ad_path() {
        // CEF window spike rule shape: ad script on the page's own host.
        // Note: `||host/path` does not match when the URL carries a port
        // in adblock-rust 0.13.9 (probed 2026-12-20); domain= form does.
        let s = Shield::from_rules("/ad.js$script,domain=127.0.0.1|oxide.test\n");
        assert_eq!(s.check("http://127.0.0.1:8080/ad.js", "http://127.0.0.1:8080/page", "script"), Decision::Block);
        assert_eq!(s.check("http://oxide.test:8080/ad.js", "http://oxide.test:8080/page", "script"), Decision::Block);
        assert_eq!(s.check("http://127.0.0.1:8080/good.js", "http://127.0.0.1:8080/page", "script"), Decision::Allow);
    }
    #[test]
    fn from_lists_and_serialized_roundtrip() {
        let s = Shield::from_lists([
            "||ads.example.com^\n".to_owned(),
            "@@||ads.example.com/allowed.js$script\n||tracker.example.net^\n".to_owned(),
        ]);
        // Exception in list 2 must override the block in list 1.
        assert_eq!(s.check("https://ads.example.com/allowed.js", "https://news.example/", "script"), Decision::Allow);
        assert_eq!(s.check("https://ads.example.com/banner.js", "https://news.example/", "script"), Decision::Block);
        let bytes = s.serialized();
        assert!(!bytes.is_empty());
        let reloaded = Shield::from_serialized(&bytes).expect("deserialize");
        assert_eq!(reloaded.check("https://tracker.example.net/pixel", "https://news.example/", "image"), Decision::Block);
        assert_eq!(reloaded.check("https://news.example/article", "https://news.example/", "document"), Decision::Allow);
        assert!(Shield::from_serialized(b"not an engine").is_none());
    }
    #[test]
    fn empty_engine_allows_everything() {
        let s = Shield::empty();
        assert_eq!(s.check("https://ads.example.com/banner.js", "https://news.example/", "script"), Decision::Allow);
    }
    #[test]
    fn selected_lists_and_cosmetic_integration() {
        let lists = vec![
            ("easylist.txt".to_string(),
             "||ads.example.com^\nexample.com##.site-ad\n".to_string()),
            ("fanboy_annoyance.txt".to_string(),
             "||annoy.example.com^\n##.annoyance\n".to_string()),
        ];
        let s = Shield::from_selected_lists(lists.clone(),
            |id| id != "fanboy_annoyance.txt");
        assert_eq!(s.check("https://ads.example.com/x.js",
            "https://example.com/", "script"), Decision::Block);
        assert_eq!(s.check("https://annoy.example.com/x.js",
            "https://example.com/", "script"), Decision::Allow,
            "disabled list contributes no network rules");
        let opts = InjectionOptions {
            cookie_consent_auto_reject: false, ..Default::default() };
        let inj = s.injection_for_url("https://example.com/", &opts);
        assert!(inj.selectors.contains(&".site-ad".to_string()));
        assert!(!inj.selectors.contains(&".annoyance".to_string()));
        assert_eq!(s.cosmetic().stats().lists, 1);
        // Serialized cache path: network rules survive, cosmetic
        // must be re-attached explicitly.
        let cached = Shield::from_serialized(&s.serialized()).unwrap();
        assert!(cached.injection_for_url("https://example.com/", &opts)
            .selectors.is_empty());
        let cached = cached.with_cosmetic(CosmeticFilters::from_selected_lists(
            lists.iter().map(|(id, t)| (id.as_str(), t.as_str())),
            |id| id != "fanboy_annoyance.txt"));
        assert!(cached.injection_for_url("https://example.com/", &opts)
            .selectors.contains(&".site-ad".to_string()));
    }
    #[test]
    fn shield_is_send_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<Shield>();
    }
}
