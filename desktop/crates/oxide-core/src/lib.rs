#![recursion_limit = "256"]
//! Engine-agnostic Oxide core. CEF/Tauri types must never leak in here:
//! the shell decision (docs/DECISION-shell.md) stays reversible.
//!
//! Data layer (history, bookmarks, downloads, settings, onboarding,
//! import, session restore, Shield prefs/counters, search engines) is
//! local-only: JSON files in a profile directory, written atomically.
//! Private/Tor browsing is refused at this layer, not just in the shell,
//! so it cannot reach disk even if a caller saves unconditionally.

pub mod backup;
pub mod bergamot;
pub mod bookmarks;
pub mod clear_data;
pub mod custom_filters;
pub mod containers;
pub mod crypto;
pub mod default_browser;
pub mod downloads;
pub mod error;
pub mod extensions;
pub mod favicons;
pub mod filter_lists;
pub mod history;
pub mod identity;
pub mod import;
pub mod media_sniff;
pub mod persist;
pub mod reader;
pub mod safety;
pub mod search;
pub mod session;
pub mod settings;
pub mod mdns;
pub mod shield;
pub mod site_permissions;
pub mod spaces;
pub mod store;
pub mod sync;
pub mod sync_android;
pub mod sync_transport;
pub mod translate;
pub mod update;
pub mod url_util;
pub mod vault;
pub mod workspace;

pub use bergamot::{BergamotPacks, LangPair};
pub use backup::ExportBundle;
pub use bookmarks::Bookmarks;
pub use clear_data::{ClearPlan, DataRecord, DataType, ShredRegistry, TimeRange};
pub use custom_filters::{CustomFilters, CustomLists};
pub use containers::{Containers, RouteDecision};
pub use default_browser::{BrowserIdentity, CommandSpec, DefaultBrowserPlan, DefaultStatus};
pub use downloads::Downloads;
pub use error::{DataError, Result};
pub use extensions::ExtensionRegistry;
pub use favicons::FaviconCache;
pub use history::History;
pub use media_sniff::{MediaClass, MediaKind, MediaSniffer, SniffedMedia};
pub use reader::Article;
pub use safety::{run_checkup, SafetyCheckup, SafetyExtras};
pub use search::{SearchContext, SearchEngines};
pub use session::Session;
pub use settings::{Onboarding, Settings, UblockDefault};
pub use shield::ShieldData;
pub use site_permissions::{OriginPermissions, PermissionDecision, PermissionEntry, PermissionKind, SitePermissions};
pub use spaces::Spaces;
pub use store::ProfileStore;
pub use sync::SyncState;
pub use translate::Lang;
pub use vault::Vault;
pub use workspace::Workspace;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProfileKind {
    Standard,
    Private, // in-memory CEF request context, no disk
    Tor,     // isolated context, SOCKS via Arti, WebRTC off
    Container(u32),
}

impl ProfileKind {
    pub fn persists_to_disk(self) -> bool {
        matches!(self, ProfileKind::Standard | ProfileKind::Container(_))
    }
    pub fn shield_applies(self) -> bool {
        true // Shield in every context, incl. private/Tor (Android parity)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OmniboxIntent {
    Navigate(String),
    Search(String),
}

/// Omnibox classification: decide whether typed text is a URL to
/// navigate to or a query to search for. Local-suggestion ranking is
/// a separate layer; this is only the navigate/search split.
///
/// Navigates (scheme added when missing):
/// - explicit `http://` / `https://` URLs (any host, path/query kept);
/// - internal pages: `chrome://extensions`, `oxide://settings`, any
///   `chrome://` / `oxide://` host, plus `about:blank`-style pages;
/// - bare domains with optional port/path/query/fragment, e.g.
///   `chromewebstore.google.com/detail/<id>`, `example.com:8443/a?b=1`
///   (`https://` is added; `.onion` and `.local` get `http://`);
/// - `localhost`, `*.localhost`, IPv4/IPv6 literals, each with
///   optional port/path (`localhost:3000/app`, `192.168.1.1`,
///   `[::1]:8080`). Loopback/private/link-local targets get
///   `http://` (LAN devices rarely serve TLS); public IPs get
///   `https://`. A single-label host with an explicit port
///   (`nas:5000`) is treated as a LAN host too.
///
/// Everything else is a search: anything with whitespace, a single
/// word, numbers/versions (`3.14`, `v1.2.3`), e-mail addresses,
/// invalid hosts/ports (`example.com:99999`), and non-allowlisted
/// schemes (`javascript:…`, `data:…` are searched, never navigated
/// to from typed text).
pub fn classify_omnibox(input: &str) -> OmniboxIntent {
    let s = input.trim();
    if s.is_empty() || s.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return OmniboxIntent::Search(s.to_string());
    }

    // Explicit scheme. Only an allowlist navigates; anything else
    // with a scheme (`javascript:`, `data:`, `mailto:`, …) is a
    // search, so typed/pasted text can never smuggle a script URL.
    if let Some((scheme, rest)) = s.split_once("://") {
        let scheme_lc = scheme.to_ascii_lowercase();
        return match scheme_lc.as_str() {
            "http" | "https" => {
                // Require a plausible authority so `https://` or
                // `https://not a host` (already excluded) searches.
                if valid_authority(rest) {
                    OmniboxIntent::Navigate(format!("{scheme_lc}://{rest}"))
                } else {
                    OmniboxIntent::Search(s.to_string())
                }
            }
            // Internal pages: host is a page name, not a DNS name
            // (`chrome://extensions`, `oxide://settings/privacy`).
            "chrome" | "oxide" => {
                if valid_internal_authority(rest) {
                    OmniboxIntent::Navigate(format!("{scheme_lc}://{rest}"))
                } else {
                    OmniboxIntent::Search(s.to_string())
                }
            }
            "file" if !rest.is_empty() => OmniboxIntent::Navigate(format!("file://{rest}")),
            _ => OmniboxIntent::Search(s.to_string()),
        };
    }
    // Scheme without `//`: only `about:` pages navigate.
    if let Some(rest) = strip_scheme(s, "about") {
        if !rest.is_empty()
            && rest.chars().all(|c| c.is_ascii_alphanumeric() || "-_/.#?=&".contains(c))
        {
            return OmniboxIntent::Navigate(format!("about:{rest}"));
        }
        return OmniboxIntent::Search(s.to_string());
    }
    // A `word:` prefix that is not a host:port is some other scheme
    // (`javascript:…`, `mailto:…`, `tel:…`) or a time (`12:30`):
    // search, unless the part before the colon is a host and the
    // part after starts with a valid port (handled below).
    // Protocol-relative URL: `//example.com/path`.
    let bare = s.strip_prefix("//").unwrap_or(s);
    match bare_host_scheme(bare) {
        Some(scheme) => {
            // A bare IPv6 literal needs brackets to be a URL.
            let authority = authority_of(bare);
            if authority.contains("::") && !authority.starts_with('[') {
                OmniboxIntent::Navigate(format!(
                    "{scheme}://[{authority}]{}",
                    &bare[authority.len()..]
                ))
            } else {
                OmniboxIntent::Navigate(format!("{scheme}://{bare}"))
            }
        }
        None => OmniboxIntent::Search(s.to_string()),
    }
}

/// Case-insensitive `scheme:` prefix strip (rest must not start
/// with `//`, which the caller handles separately).
fn strip_scheme<'a>(s: &'a str, scheme: &str) -> Option<&'a str> {
    let (head, rest) = s.split_once(':')?;
    if head.eq_ignore_ascii_case(scheme) && !rest.starts_with("//") {
        Some(rest)
    } else {
        None
    }
}

/// Split `authority[/path][?query][#fragment]` into the authority.
fn authority_of(rest: &str) -> &str {
    rest.split(['/', '?', '#']).next().unwrap_or("")
}

/// Validate an authority for an explicit http(s) URL. More lenient
/// than the bare-host rules (the user typed the scheme, so a
/// single-label intranet host is fine), but the host must still be
/// host-shaped and any port must be a real port.
fn valid_authority(rest: &str) -> bool {
    let authority = authority_of(rest);
    if authority.is_empty() {
        return false;
    }
    let hostport = authority.rsplit('@').next().unwrap_or("");
    match parse_host_port(hostport) {
        // Underscore hostnames exist on intranets; with an
        // explicit scheme the intent is clear enough to allow
        // them (bare `exa_mple.com` still searches).
        Some((host, _port)) => is_host_shaped(host, true),
        None => false,
    }
}

/// `chrome://extensions`, `oxide://settings`: page name (labels,
/// digits, `-`/`_`/`.`), optional port is not meaningful but a
/// path/query/fragment tail is allowed verbatim.
fn valid_internal_authority(rest: &str) -> bool {
    let authority = authority_of(rest);
    !authority.is_empty()
        && authority.len() <= 128
        && authority
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c))
        && authority.chars().next().is_some_and(|c| c.is_ascii_alphanumeric())
}

/// Parse `host[:port]` / `[ipv6][:port]`. Returns the host (IPv6
/// without brackets) and the port if present. `None` on a malformed
/// bracket or a non-numeric / out-of-range port.
fn parse_host_port(authority: &str) -> Option<(&str, Option<u16>)> {
    if let Some(rest) = authority.strip_prefix('[') {
        let (host, tail) = rest.split_once(']')?;
        let port = match tail {
            "" => None,
            _ => Some(parse_port(tail.strip_prefix(':')?)?),
        };
        return Some((host, port));
    }
    match authority.rsplit_once(':') {
        // A colon whose tail is not a valid port means this is not
        // host:port (a scheme, a time, a bare IPv6 handled by the
        // caller, …) — reject rather than guess.
        Some((host, port)) if !host.is_empty() => Some((host, Some(parse_port(port)?))),
        _ => Some((authority, None)),
    }
}

fn parse_port(s: &str) -> Option<u16> {
    if s.is_empty() || s.len() > 5 || !s.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    match s.parse::<u32>() {
        Ok(p) if (1..=65535).contains(&p) => Some(p as u16),
        _ => None,
    }
}

/// Host-shaped at all (domain labels, localhost, IP literal)?
/// Used for explicit-scheme URLs where intent is unambiguous.
fn is_host_shaped(host: &str, allow_underscore: bool) -> bool {
    if host.parse::<std::net::IpAddr>().is_ok() {
        return true;
    }
    let host = host.strip_suffix('.').unwrap_or(host);
    !host.is_empty()
        && host.len() <= 253
        && host.split('.').all(|l| valid_label(l, allow_underscore))
}

/// One DNS label: 1–63 chars, alphanumeric (Unicode allowed for
/// IDN; the engine punycodes) or interior hyphens. Percent-escapes
/// are never host characters here.
fn valid_label(label: &str, allow_underscore: bool) -> bool {
    !label.is_empty()
        && label.len() <= 63
        && !label.starts_with('-')
        && !label.ends_with('-')
        && label
            .chars()
            .all(|c| c.is_alphanumeric() || c == '-' || (allow_underscore && c == '_'))
}

/// For schemeless text, decide if it is a bare host (with optional
/// port/path/query/fragment) and which scheme to prepend.
fn bare_host_scheme(bare: &str) -> Option<&'static str> {
    let authority = authority_of(bare);
    if authority.is_empty() {
        return None;
    }
    // Bare IPv6 without brackets (`::1`, `fe80::1`): only when the
    // whole authority parses as an address (a port cannot be
    // expressed this way, matching browser behaviour).
    if authority.contains("::") && !authority.starts_with('[') {
        if let Ok(ip) = authority.parse::<std::net::Ipv6Addr>() {
            return Some(ip_scheme(std::net::IpAddr::V6(ip)));
        }
        return None;
    }
    // `user@host` with no path/port is an e-mail address, not a
    // URL. With a path or port the URL reading wins.
    let (userinfo, hostport) = match authority.rsplit_once('@') {
        Some((ui, hp)) => (Some(ui), hp),
        None => (None, authority),
    };
    let (host, port) = parse_host_port(hostport)?;
    if userinfo.is_some() && port.is_none() && bare.len() == authority.len() {
        return None;
    }
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        // Reject non-canonical IPv4 (`010.0.0.1`, `1.2.3`): Rust's
        // parser already refuses leading zeros / short forms.
        return Some(ip_scheme(ip));
    }
    let host_lc = host.strip_suffix('.').unwrap_or(host).to_ascii_lowercase();
    if host_lc == "localhost" || host_lc.ends_with(".localhost") {
        return Some("http");
    }
    if !is_host_shaped(host, false) {
        return None;
    }
    let labels: Vec<&str> = host_lc.split('.').collect();
    if labels.len() == 1 {
        // Single word: a search, unless an explicit port shows
        // host intent (`nas:5000`, `router:8080/admin`). A purely
        // numeric label is a time/ratio (`12:30`), not a host.
        if port.is_some() && labels[0].chars().any(|c| c.is_alphabetic()) {
            return Some("http");
        }
        return None;
    }
    let tld = labels[labels.len() - 1];
    // TLD: at least two letters (IDN TLDs included) or punycode.
    // This keeps `3.14`, `v1.2.3`, `file.123` as searches.
    let tld_ok = (tld.chars().count() >= 2 && tld.chars().all(|c| c.is_alphabetic()))
        || (tld.starts_with("xn--") && tld.len() > 4);
    if !tld_ok {
        return None;
    }
    // Suffixes that are never public TLS sites.
    if matches!(tld, "onion" | "local") {
        return Some("http");
    }
    Some("https")
}

fn ip_scheme(ip: std::net::IpAddr) -> &'static str {
    let local = match ip {
        std::net::IpAddr::V4(v4) => {
            v4.is_loopback() || v4.is_private() || v4.is_link_local() || v4.is_unspecified()
        }
        std::net::IpAddr::V6(v6) => {
            v6.is_loopback()
                || v6.is_unspecified()
                || (v6.segments()[0] & 0xfe00) == 0xfc00 // unique-local fc00::/7
                || (v6.segments()[0] & 0xffc0) == 0xfe80 // link-local fe80::/10
        }
    };
    if local { "http" } else { "https" }
}

#[derive(Debug, Clone)]
pub struct Tab {
    pub id: u64,
    pub profile: ProfileKind,
    pub url: String,
    pub title: String,
    pub pinned: bool,
    pub sleeping: bool,
}

#[derive(Debug, Default)]
pub struct TabStrip {
    tabs: Vec<Tab>,
    active: Option<u64>,
    next_id: u64,
}

impl TabStrip {
    pub fn open(&mut self, profile: ProfileKind, url: impl Into<String>) -> u64 {
        self.next_id += 1;
        let id = self.next_id;
        self.tabs.push(Tab { id, profile, url: url.into(), title: String::new(), pinned: false, sleeping: false });
        self.active = Some(id);
        id
    }
    pub fn close(&mut self, id: u64) -> bool {
        let before = self.tabs.len();
        self.tabs.retain(|t| t.id != id);
        if self.active == Some(id) {
            self.active = self.tabs.last().map(|t| t.id);
        }
        self.tabs.len() != before
    }
    pub fn active(&self) -> Option<&Tab> {
        self.tabs.iter().find(|t| Some(t.id) == self.active)
    }
    pub fn len(&self) -> usize { self.tabs.len() }
    pub fn is_empty(&self) -> bool { self.tabs.is_empty() }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn private_and_tor_never_persist() {
        assert!(!ProfileKind::Private.persists_to_disk());
        assert!(!ProfileKind::Tor.persists_to_disk());
        assert!(ProfileKind::Standard.persists_to_disk());
    }
    #[test]
    fn omnibox_classifies() {
        assert_eq!(classify_omnibox("example.com"), OmniboxIntent::Navigate("https://example.com".into()));
        assert_eq!(classify_omnibox("rust browser"), OmniboxIntent::Search("rust browser".into()));
        assert!(matches!(classify_omnibox("abc.onion"), OmniboxIntent::Navigate(_)));
    }

    fn nav(input: &str) -> String {
        match classify_omnibox(input) {
            OmniboxIntent::Navigate(u) => u,
            other => panic!("{input:?} should navigate, got {other:?}"),
        }
    }
    fn search(input: &str) {
        assert_eq!(
            classify_omnibox(input),
            OmniboxIntent::Search(input.trim().to_string()),
            "{input:?} should search"
        );
    }

    #[test]
    fn omnibox_bare_domain_with_path_query_port() {
        // The reported bug: a path made the old TLD check fail.
        assert_eq!(
            nav("chromewebstore.google.com/detail/abcdefghijklmnopqrstuvwxyz012345"),
            "https://chromewebstore.google.com/detail/abcdefghijklmnopqrstuvwxyz012345"
        );
        assert_eq!(nav("example.com/path/to/page"), "https://example.com/path/to/page");
        assert_eq!(nav("example.com/search?q=rust&lang=en"), "https://example.com/search?q=rust&lang=en");
        assert_eq!(nav("example.com?query=1"), "https://example.com?query=1");
        assert_eq!(nav("example.com#section"), "https://example.com#section");
        assert_eq!(nav("example.com:8443/app"), "https://example.com:8443/app");
        assert_eq!(nav("sub.deep.example.co.uk/a?b=c#d"), "https://sub.deep.example.co.uk/a?b=c#d");
        assert_eq!(nav("example.com."), "https://example.com.");
        assert_eq!(nav("EXAMPLE.COM/Path"), "https://EXAMPLE.COM/Path");
        assert_eq!(nav("  example.com/a  "), "https://example.com/a");
        assert_eq!(nav("//example.com/a"), "https://example.com/a");
        assert_eq!(nav("xn--mnchen-3ya.de"), "https://xn--mnchen-3ya.de");
        assert_eq!(nav("münchen.de"), "https://münchen.de");
        assert_eq!(nav("abc123.onion/path"), "http://abc123.onion/path");
        assert_eq!(nav("printer.local"), "http://printer.local");
        assert_eq!(nav("nas.local:5000/files"), "http://nas.local:5000/files");
    }

    #[test]
    fn omnibox_localhost_and_ips() {
        assert_eq!(nav("localhost"), "http://localhost");
        assert_eq!(nav("localhost:3000"), "http://localhost:3000");
        assert_eq!(nav("localhost:3000/app?debug=1"), "http://localhost:3000/app?debug=1");
        assert_eq!(nav("app.localhost:5173"), "http://app.localhost:5173");
        assert_eq!(nav("127.0.0.1"), "http://127.0.0.1");
        assert_eq!(nav("127.0.0.1:8080/admin"), "http://127.0.0.1:8080/admin");
        assert_eq!(nav("192.168.1.1"), "http://192.168.1.1");
        assert_eq!(nav("10.0.0.5:9000/ui"), "http://10.0.0.5:9000/ui");
        assert_eq!(nav("172.16.0.9"), "http://172.16.0.9");
        assert_eq!(nav("8.8.8.8"), "https://8.8.8.8");
        assert_eq!(nav("[::1]"), "http://[::1]");
        assert_eq!(nav("[::1]:8080/x"), "http://[::1]:8080/x");
        assert_eq!(nav("::1"), "http://[::1]");
        assert_eq!(nav("[fe80::1]:9000"), "http://[fe80::1]:9000");
        assert_eq!(nav("[2606:4700:4700::1111]"), "https://[2606:4700:4700::1111]");
        // Single-label LAN host: only with an explicit port.
        assert_eq!(nav("nas:5000"), "http://nas:5000");
        assert_eq!(nav("router:8080/admin"), "http://router:8080/admin");
    }

    #[test]
    fn omnibox_internal_and_explicit_schemes() {
        assert_eq!(nav("chrome://extensions"), "chrome://extensions");
        assert_eq!(nav("chrome://extensions/"), "chrome://extensions/");
        assert_eq!(nav("chrome://settings/privacy"), "chrome://settings/privacy");
        assert_eq!(nav("CHROME://Extensions"), "chrome://Extensions");
        assert_eq!(nav("oxide://settings"), "oxide://settings");
        assert_eq!(nav("oxide://history"), "oxide://history");
        assert_eq!(nav("oxide://home"), "oxide://home");
        assert_eq!(nav("about:blank"), "about:blank");
        assert_eq!(nav("https://example.com/a?b=c"), "https://example.com/a?b=c");
        assert_eq!(nav("http://localhost:3000"), "http://localhost:3000");
        assert_eq!(nav("HTTP://EXAMPLE.COM"), "http://EXAMPLE.COM");
        assert_eq!(nav("https://192.168.1.1:8443"), "https://192.168.1.1:8443");
        assert_eq!(nav("file:///home/user/page.html"), "file:///home/user/page.html");
        assert_eq!(nav("http://my_server:8080"), "http://my_server:8080");
    }

    #[test]
    fn omnibox_searches_stay_searches() {
        for q in [
            "rust browser",
            "how to cook rice",
            "what is example.com",
            "example . com",
            "rust",
            "3.14",
            "v1.2.3",
            "12:30",
            "user@example.com",
            "example.com:99999",
            "example.com:0",
            "example.com:abc",
            "localhost:abc",
            "999.999.999.999",
            "010.0.0.1",
            "-example.com",
            "example-.com",
            "exa_mple.com",
            "example..com",
            ".example.com",
            "example.c",
            "https://",
            "chrome://",
            "oxide://",
            "javascript:alert(1)",
            "data:text/html,hello",
            "mailto:user@example.com",
            "ftp://example.com/file",
            "",
            "   ",
        ] {
            search(q);
        }
    }
    #[test]
    fn tab_close_moves_active() {
        let mut s = TabStrip::default();
        let a = s.open(ProfileKind::Standard, "https://example.com");
        let b = s.open(ProfileKind::Private, "https://example.org");
        assert_eq!(s.active().unwrap().id, b);
        assert!(s.close(b));
        assert_eq!(s.active().unwrap().id, a);
    }
}
