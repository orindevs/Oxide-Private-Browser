//! Search engines. Local-only: this module only builds URLs; it never
//! fetches suggestions (that would leak keystrokes). Engines that track
//! are labelled with a privacy warning for the picker UI.

use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_bool, get_str};
use crate::url_util::percent_encode;
use serde_json::{json, Value};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchEngine {
    pub id: String,
    pub name: String,
    /// Must contain `{query}` (or legacy `%s`).
    pub url_template: String,
    /// Omnibox keyword, e.g. `!w` or `w ` prefix. Stored without `!`.
    pub keyword: String,
    pub builtin: bool,
    /// Some(reason) when the engine profiles users; UI must surface it.
    pub privacy_warning: Option<String>,
}

impl SearchEngine {
    pub fn build_url(&self, query: &str) -> String {
        let encoded = percent_encode(query.trim());
        if self.url_template.contains("{query}") {
            self.url_template.replace("{query}", &encoded)
        } else {
            self.url_template.replace("%s", &encoded)
        }
    }
}

fn builtin(id: &str, name: &str, template: &str, keyword: &str, warning: Option<&str>) -> SearchEngine {
    SearchEngine {
        id: id.into(), name: name.into(), url_template: template.into(),
        keyword: keyword.into(), builtin: true,
        privacy_warning: warning.map(str::to_string),
    }
}

pub fn builtin_engines() -> Vec<SearchEngine> {
    vec![
        builtin("duckduckgo", "DuckDuckGo", "https://duckduckgo.com/?q={query}", "ddg", None),
        builtin("brave", "Brave Search", "https://search.brave.com/search?q={query}", "brave", None),
        builtin("startpage", "Startpage", "https://www.startpage.com/sp/search?query={query}", "sp", None),
        builtin("ecosia", "Ecosia", "https://www.ecosia.org/search?q={query}", "eco", None),
        builtin("wikipedia", "Wikipedia", "https://en.wikipedia.org/w/index.php?search={query}", "w", None),
        builtin("google", "Google", "https://www.google.com/search?q={query}", "g",
                Some("Google profiles searches and ties them to your account if signed in.")),
        builtin("bing", "Bing", "https://www.bing.com/search?q={query}", "b",
                Some("Microsoft profiles searches for advertising.")),
    ]
}

/// Keyword site-search engines: `gh oxide` searches GitHub, `mdn fetch`
/// searches MDN, etc. Kept separate from `builtin_engines` so the
/// default-engine picker is not flooded with site searches; they are
/// still keyword-matchable via `SearchEngines::all`.
pub fn builtin_site_engines() -> Vec<SearchEngine> {
    vec![
        builtin("site-github", "GitHub", "https://github.com/search?q={query}", "gh", None),
        builtin("site-mdn", "MDN Web Docs",
                "https://developer.mozilla.org/en-US/search?q={query}", "mdn", None),
        builtin("site-stackoverflow", "Stack Overflow",
                "https://stackoverflow.com/search?q={query}", "so", None),
        builtin("site-crates", "crates.io", "https://crates.io/search?q={query}", "crates", None),
        builtin("site-docsrs", "docs.rs", "https://docs.rs/releases/search?query={query}", "docsrs", None),
        builtin("site-youtube", "YouTube",
                "https://www.youtube.com/results?search_query={query}", "yt",
                Some("YouTube is Google: searches are profiled.")),
    ]
}

/// Which window a search is typed in; selects the configured engine id
/// (standard / private / Tor settings fields).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SearchContext {
    Standard,
    Private,
    Tor,
}

impl From<crate::ProfileKind> for SearchContext {
    fn from(p: crate::ProfileKind) -> Self {
        match p {
            crate::ProfileKind::Private => SearchContext::Private,
            crate::ProfileKind::Tor => SearchContext::Tor,
            _ => SearchContext::Standard,
        }
    }
}

#[derive(Debug, Clone)]
pub struct SearchEngines {
    custom: Vec<SearchEngine>,
}
impl Default for SearchEngines {
    fn default() -> Self { SearchEngines { custom: Vec::new() } }
}

impl SearchEngines {
    pub fn new() -> Self { Self::default() }
    pub fn all(&self) -> Vec<SearchEngine> {
        let mut v = builtin_engines();
        v.extend(builtin_site_engines());
        v.extend(self.custom.iter().cloned());
        v
    }
    /// Engines offered as a default (site searches excluded).
    pub fn default_candidates(&self) -> Vec<SearchEngine> {
        let mut v = builtin_engines();
        v.extend(self.custom.iter().cloned());
        v
    }
    pub fn get(&self, id: &str) -> Option<SearchEngine> {
        self.all().into_iter().find(|e| e.id == id)
    }
    /// Resolve the configured default; unknown id falls back to DuckDuckGo
    /// rather than failing a search.
    pub fn default_engine(&self, configured_id: &str) -> SearchEngine {
        self.get(configured_id)
            .unwrap_or_else(|| builtin_engines().into_iter().next().unwrap())
    }

    pub fn add_custom(&mut self, name: &str, url_template: &str, keyword: &str) -> Result<String> {
        validate_template(url_template)?;
        let name = name.trim();
        if name.is_empty() {
            return Err(DataError::Invalid("search engine needs a name".into()));
        }
        let keyword = keyword.trim().trim_start_matches('!').to_ascii_lowercase();
        if self.all().iter().any(|e| !keyword.is_empty() && e.keyword == keyword) {
            return Err(DataError::Invalid(format!("keyword '{keyword}' already in use")));
        }
        let base = slug(name);
        let mut id = base.clone();
        let mut n = 2;
        while self.get(&id).is_some() {
            id = format!("{base}-{n}");
            n += 1;
        }
        self.custom.push(SearchEngine {
            id: id.clone(), name: name.to_string(),
            url_template: url_template.trim().to_string(),
            keyword, builtin: false, privacy_warning: None,
        });
        Ok(id)
    }

    /// Add a keyword site-search for a domain, using the common
    /// `https://<domain>/search?q={query}` shape. For sites with a
    /// different search path use `add_custom` with the full template.
    pub fn add_site_search(&mut self, name: &str, domain: &str, keyword: &str) -> Result<String> {
        let domain = domain.trim().trim_end_matches('/').to_ascii_lowercase();
        let domain = domain.strip_prefix("https://").unwrap_or(&domain);
        let domain = domain.strip_prefix("www.").unwrap_or(domain);
        if !crate::custom_filters::valid_rule_domain(domain) {
            return Err(DataError::Invalid(format!("bad site-search domain: {domain}")));
        }
        self.add_custom(name, &format!("https://{domain}/search?q={{query}}"), keyword)
    }

    /// Build a search URL for a window context, honouring the separate
    /// private/Tor engine settings (empty id = inherit, see
    /// `Settings::search_engine_id_for`). Keyword searches still win:
    /// typing `gh x` in a Tor window searches GitHub, as typed.
    pub fn build_search_url_for(
        &self,
        settings: &crate::settings::Settings,
        context: SearchContext,
        query: &str,
    ) -> String {
        let profile = match context {
            SearchContext::Standard => crate::ProfileKind::Standard,
            SearchContext::Private => crate::ProfileKind::Private,
            SearchContext::Tor => crate::ProfileKind::Tor,
        };
        self.build_search_url(settings.search_engine_id_for(profile), query)
    }

    /// Built-ins cannot be removed (the default must always resolve).
    pub fn remove_custom(&mut self, id: &str) -> bool {
        let before = self.custom.len();
        self.custom.retain(|e| e.id != id);
        self.custom.len() != before
    }

    /// Omnibox keyword search: `!w rust` or `w rust` (keyword + space).
    /// Returns (engine, remaining query). A bare keyword with no query
    /// is not a search.
    pub fn match_keyword<'a>(&self, input: &'a str) -> Option<(SearchEngine, &'a str)> {
        let s = input.trim_start();
        let (kw, rest) = if let Some(stripped) = s.strip_prefix('!') {
            stripped.split_once(char::is_whitespace)?
        } else {
            s.split_once(char::is_whitespace)?
        };
        let rest = rest.trim();
        if rest.is_empty() { return None; }
        let kw = kw.to_ascii_lowercase();
        // Single plain words that are also keywords only trigger with `!`
        // unless the keyword is unambiguous (>=2 chars or known single).
        self.all().into_iter()
            .find(|e| e.keyword == kw)
            .map(|e| (e, rest))
    }

    pub fn build_search_url(&self, configured_id: &str, query: &str) -> String {
        if let Some((engine, rest)) = self.match_keyword(query) {
            return engine.build_url(rest);
        }
        self.default_engine(configured_id).build_url(query)
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({ "custom": self.custom.iter().map(|e| json!({
            "id": e.id, "name": e.name, "url_template": e.url_template,
            "keyword": e.keyword, "privacy_warning": e.privacy_warning,
        })).collect::<Vec<_>>() })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let mut engines = SearchEngines::new();
        for item in get_arr(v, "custom") {
            let (Some(id), Some(name), Some(template)) = (
                get_str(item, "id"), get_str(item, "name"), get_str(item, "url_template"),
            ) else { continue };
            if validate_template(template).is_err() { continue; }
            if get_bool(item, "builtin").unwrap_or(false) { continue; }
            if engines.get(id).is_some() { continue; }
            engines.custom.push(SearchEngine {
                id: id.to_string(), name: name.to_string(),
                url_template: template.to_string(),
                keyword: get_str(item, "keyword").unwrap_or("").to_string(),
                builtin: false,
                privacy_warning: get_str(item, "privacy_warning").map(str::to_string),
            });
        }
        engines
    }
}

fn validate_template(template: &str) -> Result<()> {
    let t = template.trim();
    if !t.contains("{query}") && !t.contains("%s") {
        return Err(DataError::Invalid("search URL must contain {query}".into()));
    }
    let https = t.starts_with("https://");
    let local = t.starts_with("http://localhost") || t.starts_with("http://127.0.0.1");
    if !https && !local {
        return Err(DataError::Invalid(
            "search URL must be https (queries must not travel in cleartext)".into(),
        ));
    }
    Ok(())
}

fn slug(name: &str) -> String {
    let mut out = String::new();
    for c in name.chars() {
        if c.is_ascii_alphanumeric() {
            out.push(c.to_ascii_lowercase());
        } else if !out.is_empty() && !out.ends_with('-') {
            out.push('-');
        }
    }
    let out = out.trim_matches('-').to_string();
    if out.is_empty() { "engine".to_string() } else { out }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn builtins_and_default_fallback() {
        let e = SearchEngines::new();
        assert_eq!(e.default_engine("duckduckgo").name, "DuckDuckGo");
        assert_eq!(e.default_engine("nope").id, "duckduckgo");
        assert!(e.get("google").unwrap().privacy_warning.is_some());
        assert!(e.get("duckduckgo").unwrap().privacy_warning.is_none());
    }
    #[test]
    fn url_building_encodes() {
        let e = SearchEngines::new();
        assert_eq!(
            e.build_search_url("duckduckgo", "rust & go?"),
            "https://duckduckgo.com/?q=rust%20%26%20go%3F"
        );
    }
    #[test]
    fn keyword_search() {
        let e = SearchEngines::new();
        assert_eq!(
            e.build_search_url("duckduckgo", "!w Oxide browser"),
            "https://en.wikipedia.org/w/index.php?search=Oxide%20browser"
        );
        assert_eq!(
            e.build_search_url("duckduckgo", "g cats"),
            "https://www.google.com/search?q=cats"
        );
        // unknown keyword falls through to default engine, query intact
        assert!(e.build_search_url("duckduckgo", "xyz cats").contains("xyz%20cats"));
        assert!(e.match_keyword("!w").is_none());
        assert!(e.match_keyword("singleword").is_none());
    }
    #[test]
    fn custom_engines_validated() {
        let mut e = SearchEngines::new();
        assert!(e.add_custom("Bad", "http://example.com/?q={query}", "bad").is_err());
        assert!(e.add_custom("Bad", "https://example.com/search", "bad").is_err());
        assert!(e.add_custom("", "https://example.com/?q={query}", "bad").is_err());
        let id = e.add_custom("My Search!", "https://example.com/?q=%s", "!ms").unwrap();
        assert_eq!(id, "my-search");
        assert_eq!(e.build_search_url(&id, "a b"), "https://example.com/?q=a%20b");
        assert!(e.add_custom("Other", "https://o.com/?q={query}", "ms").is_err()); // keyword clash
        assert!(e.add_custom("Other", "https://o.com/?q={query}", "g").is_err()); // builtin keyword
        assert!(!e.remove_custom("duckduckgo"));
        assert!(e.remove_custom(&id));
        // localhost http is allowed for self-hosted search
        assert!(e.add_custom("Local", "http://localhost:8888/?q={query}", "loc").is_ok());
    }
    #[test]
    fn keyword_site_search_engines() {
        let mut e = SearchEngines::new();
        assert_eq!(
            e.build_search_url("duckduckgo", "gh oxide browser"),
            "https://github.com/search?q=oxide%20browser"
        );
        assert_eq!(
            e.build_search_url("duckduckgo", "!mdn fetch api"),
            "https://developer.mozilla.org/en-US/search?q=fetch%20api"
        );
        assert!(e.get("site-youtube").unwrap().privacy_warning.is_some());
        // Site engines are keyword targets, not default candidates.
        assert!(e.default_candidates().iter().all(|x| !x.id.starts_with("site-")));
        assert!(!e.remove_custom("site-github"));
        // User site search via domain shorthand.
        let id = e.add_site_search("Example Docs", "https://www.docs.example.com/", "exd").unwrap();
        assert_eq!(
            e.build_search_url("duckduckgo", "exd install"),
            "https://docs.example.com/search?q=install"
        );
        assert!(e.add_site_search("Bad", "not a domain", "bad").is_err());
        assert!(e.add_site_search("Clash", "example.com", "gh").is_err());
        assert!(e.remove_custom(&id));
    }
    #[test]
    fn private_tor_context_engines() {
        let e = SearchEngines::new();
        let mut s = crate::settings::Settings::default();
        assert!(e.build_search_url_for(&s, SearchContext::Tor, "cats")
            .starts_with("https://duckduckgo.com/"));
        s.private_search_engine_id = "brave".into();
        assert!(e.build_search_url_for(&s, SearchContext::Private, "cats")
            .starts_with("https://search.brave.com/"));
        assert!(e.build_search_url_for(&s, SearchContext::Tor, "cats")
            .starts_with("https://search.brave.com/"), "Tor inherits private");
        s.tor_search_engine_id = "startpage".into();
        assert!(e.build_search_url_for(&s, SearchContext::Tor, "cats")
            .starts_with("https://www.startpage.com/"));
        assert!(e.build_search_url_for(&s, SearchContext::Standard, "cats")
            .starts_with("https://duckduckgo.com/"));
        // Keyword still wins inside Tor.
        assert!(e.build_search_url_for(&s, SearchContext::Tor, "gh cats")
            .starts_with("https://github.com/"));
        assert_eq!(SearchContext::from(crate::ProfileKind::Container(2)), SearchContext::Standard);
    }
    #[test]
    fn json_roundtrip_drops_invalid() {
        let mut e = SearchEngines::new();
        e.add_custom("Mine", "https://m.com/?q={query}", "mine").unwrap();
        let back = SearchEngines::from_json(&e.to_json());
        assert_eq!(back.all().len(), e.all().len());
        let dirty = json!({"custom": [
            {"id": "duckduckgo", "name": "Evil", "url_template": "https://evil.com/?q={query}"},
            {"id": "x", "name": "X", "url_template": "http://insecure.com/?q={query}"}
        ]});
        let e2 = SearchEngines::from_json(&dirty);
        assert_eq!(e2.get("duckduckgo").unwrap().name, "DuckDuckGo");
        assert!(e2.get("x").is_none());
    }
}
