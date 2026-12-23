//! User-authored Shield rules + custom filter-list subscriptions.
//!
//! Two things live here, both pure logic (the shell fetches list bodies
//! and feeds enabled rule text to the engine):
//! - [`CustomFilters`]: rules the user typed or created with the element
//!   zapper, parsed/validated/classified one by one so a typo is
//!   reported against its line instead of silently breaking the Shield.
//! - [`CustomList`]: a user-subscribed list URL. HTTPS only, no embedded
//!   credentials, host-shaped — a filter list is code-like input to the
//!   engine, so it gets the same suspicion as a search template.
//!
//! Rule grammar accepted (uBlock/Adblock subset the engine understands):
//! network `||host^[$options]`, `|https://…`, plain substring/`*` rules,
//! exceptions `@@…`, cosmetic `domain##selector`, generic `##selector`,
//! cosmetic exceptions `domain#@#selector`, scriptlets
//! `domain##+js(name, args)`, comments `!…` and the `[Adblock Plus]`
//! header. Anything else is rejected with a reason, never stored.

use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_bool, get_str};
use crate::url_util::host_of;
use serde_json::{json, Value};

pub const MAX_CUSTOM_RULES: usize = 2_000;
pub const MAX_CUSTOM_LISTS: usize = 64;
pub const MAX_RULE_LEN: usize = 2_048;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RuleKind {
    Network,
    NetworkException,
    Cosmetic,
    CosmeticException,
    Scriptlet,
    Comment,
}

impl RuleKind {
    pub fn as_str(self) -> &'static str {
        match self {
            RuleKind::Network => "network",
            RuleKind::NetworkException => "network_exception",
            RuleKind::Cosmetic => "cosmetic",
            RuleKind::CosmeticException => "cosmetic_exception",
            RuleKind::Scriptlet => "scriptlet",
            RuleKind::Comment => "comment",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CustomRule {
    pub text: String,
    pub kind: RuleKind,
    /// Domains the rule is scoped to (cosmetic/scriptlet); empty =
    /// generic (all sites) or network rule.
    pub domains: Vec<String>,
    pub enabled: bool,
}

/// Is `s` a plausible domain for a rule scope / zapper target?
/// Labels of letters/digits/interior hyphens, at least one dot,
/// optional leading `~` (negation) or `*.` is NOT accepted here —
/// cosmetic scopes are plain domains in uBlock syntax.
pub fn valid_rule_domain(s: &str) -> bool {
    let s = s.trim().trim_end_matches('.');
    !s.is_empty()
        && s.len() <= 253
        && s.contains('.')
        && s.split('.').all(|label| {
            !label.is_empty()
                && label.len() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label.chars().all(|c| c.is_alphanumeric() || c == '-')
        })
}

fn parse_domains(scope: &str) -> Result<Vec<String>> {
    if scope.is_empty() {
        return Ok(Vec::new());
    }
    let mut out = Vec::new();
    for part in scope.split(',') {
        let d = part.trim().trim_start_matches('~').to_ascii_lowercase();
        if !valid_rule_domain(&d) {
            return Err(DataError::Invalid(format!("bad domain in rule scope: {part}")));
        }
        if !out.contains(&d) {
            out.push(d);
        }
    }
    Ok(out)
}

/// Validate a CSS selector for a cosmetic/zapper rule. Deliberately a
/// sanity gate, not a CSS parser: non-empty, no rule-syntax breakouts
/// (`##`, `#@#`, newlines), no declaration block, balanced brackets.
pub fn validate_selector(selector: &str) -> Result<()> {
    let s = selector.trim();
    if s.is_empty() {
        return Err(DataError::Invalid("selector is empty".into()));
    }
    if s.len() > 512 {
        return Err(DataError::Invalid("selector too long".into()));
    }
    if s.contains("##") || s.contains("#@#") || s.contains(['\n', '\r', '{', '}']) {
        return Err(DataError::Invalid("selector contains rule syntax".into()));
    }
    if s.to_ascii_lowercase().contains("javascript:") {
        return Err(DataError::Invalid("selector must not contain a script URL".into()));
    }
    let mut depth = 0i32;
    for c in s.chars() {
        match c {
            '[' | '(' => depth += 1,
            ']' | ')' => {
                depth -= 1;
                if depth < 0 {
                    return Err(DataError::Invalid("unbalanced selector brackets".into()));
                }
            }
            _ => {}
        }
    }
    if depth != 0 {
        return Err(DataError::Invalid("unbalanced selector brackets".into()));
    }
    Ok(())
}

/// Element-zapper rule for `selector` on `domain` (a host or full URL):
/// `domain##selector`. The domain is normalised (www. folded, like
/// Shield site prefs) so the rule covers the bare + www host.
pub fn zapper_rule(domain_or_url: &str, selector: &str) -> Result<String> {
    validate_selector(selector)?;
    let host = host_of(domain_or_url)
        .unwrap_or_else(|| domain_or_url.trim().to_ascii_lowercase());
    let host = host.strip_prefix("www.").unwrap_or(&host).trim_end_matches('.');
    if !valid_rule_domain(host) {
        return Err(DataError::Invalid(format!("bad zapper domain: {domain_or_url}")));
    }
    Ok(format!("{host}##{}", selector.trim()))
}

/// Parse + classify one rule line. Comments/headers classify as
/// [`RuleKind::Comment`] (callers may keep or drop them).
pub fn parse_rule(line: &str) -> Result<CustomRule> {
    let text = line.trim().to_string();
    if text.is_empty() {
        return Err(DataError::Invalid("empty rule".into()));
    }
    if text.len() > MAX_RULE_LEN {
        return Err(DataError::Invalid("rule too long".into()));
    }
    if text.starts_with('!') || (text.starts_with('[') && text.ends_with(']')) {
        return Ok(CustomRule { text, kind: RuleKind::Comment, domains: Vec::new(), enabled: true });
    }
    // Cosmetic family: scope##selector / scope#@#selector / ##+js(…)
    for (sep, kind) in [("#@#", RuleKind::CosmeticException), ("##", RuleKind::Cosmetic)] {
        if let Some((scope, selector)) = text.split_once(sep) {
            let domains = parse_domains(scope)?;
            if kind == RuleKind::Cosmetic && selector.starts_with("+js(") {
                if !selector.ends_with(')') || selector.len() < 6 {
                    return Err(DataError::Invalid("malformed scriptlet rule".into()));
                }
                return Ok(CustomRule { text, kind: RuleKind::Scriptlet, domains, enabled: true });
            }
            validate_selector(selector)?;
            return Ok(CustomRule { text, kind, domains, enabled: true });
        }
    }
    // Network family. Whitespace inside a network rule is always a typo
    // (options use commas, patterns use * ^ |).
    if text.chars().any(char::is_whitespace) {
        return Err(DataError::Invalid("network rule contains whitespace".into()));
    }
    let (body, kind) = match text.strip_prefix("@@") {
        Some(rest) => (rest, RuleKind::NetworkException),
        None => (text.as_str(), RuleKind::Network),
    };
    if body.is_empty() {
        return Err(DataError::Invalid("empty network rule".into()));
    }
    if let Some(rest) = body.strip_prefix("||") {
        // ||host^ or ||host/path — the host part must be domain-shaped.
        let host: String = rest.chars().take_while(|c| *c != '^' && *c != '/' && *c != '$').collect();
        let host = host.trim_end_matches('.');
        if !valid_rule_domain(host) && host != "localhost" {
            return Err(DataError::Invalid(format!("bad host in network rule: {host}")));
        }
    } else if body.starts_with('|') {
        let rest = &body[1..];
        if !(rest.starts_with("http://") || rest.starts_with("https://") || rest.starts_with("ws://") || rest.starts_with("wss://")) {
            return Err(DataError::Invalid("anchored rule must start with a scheme".into()));
        }
    }
    // $options, when present, must be a comma list of option tokens.
    if let Some((_, options)) = body.rsplit_once('$') {
        if options.is_empty()
            || !options.split(',').all(|o| {
                let o = o.trim_start_matches('~');
                !o.is_empty() && o.chars().all(|c| c.is_ascii_alphanumeric() || "-_=|.:/*".contains(c))
            })
        {
            return Err(DataError::Invalid("malformed rule options".into()));
        }
    }
    Ok(CustomRule { text, kind, domains: Vec::new(), enabled: true })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuleLineError {
    pub line: usize, // 1-based
    pub text: String,
    pub message: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CustomFilters {
    rules: Vec<CustomRule>,
}

impl CustomFilters {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn rules(&self) -> &[CustomRule] {
        &self.rules
    }
    pub fn len(&self) -> usize {
        self.rules.len()
    }
    pub fn is_empty(&self) -> bool {
        self.rules.is_empty()
    }

    /// Add one rule; duplicates (same text) are a no-op returning false.
    pub fn add(&mut self, line: &str) -> Result<bool> {
        let rule = parse_rule(line)?;
        if rule.kind == RuleKind::Comment {
            return Ok(false);
        }
        if self.rules.iter().any(|r| r.text == rule.text) {
            return Ok(false);
        }
        if self.rules.len() >= MAX_CUSTOM_RULES {
            return Err(DataError::Invalid(format!("at most {MAX_CUSTOM_RULES} custom rules")));
        }
        self.rules.push(rule);
        Ok(true)
    }

    /// Zap an element: build + store the cosmetic rule in one step.
    pub fn zap(&mut self, domain_or_url: &str, selector: &str) -> Result<String> {
        let text = zapper_rule(domain_or_url, selector)?;
        self.add(&text)?;
        Ok(text)
    }

    /// Import a pasted block. Valid rules are added; every bad line is
    /// reported (1-based) instead of failing the whole import.
    pub fn add_block(&mut self, block: &str) -> (usize, Vec<RuleLineError>) {
        let mut added = 0;
        let mut errors = Vec::new();
        for (i, line) in block.lines().enumerate() {
            if line.trim().is_empty() {
                continue;
            }
            match self.add(line) {
                Ok(true) => added += 1,
                Ok(false) => {}
                Err(e) => errors.push(RuleLineError {
                    line: i + 1,
                    text: line.trim().to_string(),
                    message: e.to_string(),
                }),
            }
        }
        (added, errors)
    }

    pub fn remove(&mut self, text: &str) -> bool {
        let before = self.rules.len();
        self.rules.retain(|r| r.text != text.trim());
        self.rules.len() != before
    }
    pub fn set_enabled(&mut self, text: &str, enabled: bool) -> bool {
        match self.rules.iter_mut().find(|r| r.text == text.trim()) {
            Some(r) => {
                r.enabled = enabled;
                true
            }
            None => false,
        }
    }
    /// Rules scoped to (or generic for) a host — what the cosmetic
    /// injector needs per page, plus network rules are global.
    pub fn cosmetic_for_host(&self, host: &str) -> Vec<&CustomRule> {
        let host = host.to_ascii_lowercase();
        let host = host.strip_prefix("www.").unwrap_or(&host);
        self.rules
            .iter()
            .filter(|r| {
                r.enabled
                    && matches!(r.kind, RuleKind::Cosmetic | RuleKind::CosmeticException | RuleKind::Scriptlet)
                    && (r.domains.is_empty()
                        || r.domains.iter().any(|d| host == d || host.ends_with(&format!(".{d}"))))
            })
            .collect()
    }
    /// Enabled rule text, one per line: feed straight to the engine
    /// alongside catalog lists.
    pub fn to_filter_list_text(&self) -> String {
        let mut out = String::from("! Oxide custom rules\n");
        for r in self.rules.iter().filter(|r| r.enabled) {
            out.push_str(&r.text);
            out.push('\n');
        }
        out
    }

    pub fn to_json(&self) -> Value {
        json!({ "rules": self.rules.iter().map(|r| json!({
            "text": r.text, "enabled": r.enabled,
        })).collect::<Vec<_>>() })
    }
    /// Tolerant load: unparseable stored rules are dropped, never fatal.
    pub fn from_json(v: &Value) -> Self {
        let mut out = CustomFilters::new();
        for item in get_arr(v, "rules") {
            if out.rules.len() >= MAX_CUSTOM_RULES {
                break;
            }
            let Some(text) = get_str(item, "text") else { continue };
            if let Ok(mut rule) = parse_rule(text) {
                if rule.kind != RuleKind::Comment
                    && !out.rules.iter().any(|r| r.text == rule.text)
                {
                    rule.enabled = get_bool(item, "enabled").unwrap_or(true);
                    out.rules.push(rule);
                }
            }
        }
        out
    }
}

// ------------------------------------------------------ custom list URLs

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CustomList {
    pub name: String,
    pub url: String,
    pub enabled: bool,
}

/// Validate a user-subscribed filter-list URL. HTTPS only (a list is
/// engine input; cleartext would let a network attacker rewrite the
/// Shield), no embedded credentials, real host, no whitespace/fragment.
pub fn validate_custom_list_url(url: &str) -> Result<String> {
    let u = url.trim();
    if u.is_empty() || u.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err(DataError::Invalid("list URL is empty or contains whitespace".into()));
    }
    let Some(rest) = u.strip_prefix("https://") else {
        return Err(DataError::Invalid("filter list URL must be https".into()));
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.contains('@') {
        return Err(DataError::Invalid("filter list URL must not embed credentials".into()));
    }
    if u.contains('#') {
        return Err(DataError::Invalid("filter list URL must not contain a fragment".into()));
    }
    let host = host_of(u).ok_or_else(|| DataError::Invalid("filter list URL has no host".into()))?;
    if !valid_rule_domain(&host) && host != "localhost" {
        return Err(DataError::Invalid(format!("bad filter list host: {host}")));
    }
    Ok(u.to_string())
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CustomLists {
    lists: Vec<CustomList>,
}

impl CustomLists {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn lists(&self) -> &[CustomList] {
        &self.lists
    }
    pub fn add(&mut self, name: &str, url: &str) -> Result<()> {
        let url = validate_custom_list_url(url)?;
        if self.lists.iter().any(|l| l.url == url) {
            return Err(DataError::Invalid("that list URL is already subscribed".into()));
        }
        if self.lists.len() >= MAX_CUSTOM_LISTS {
            return Err(DataError::Invalid(format!("at most {MAX_CUSTOM_LISTS} custom lists")));
        }
        let name = name.trim();
        let name = if name.is_empty() {
            host_of(&url).unwrap_or_else(|| "Custom list".into())
        } else {
            name.chars().take(80).collect()
        };
        self.lists.push(CustomList { name, url, enabled: true });
        Ok(())
    }
    pub fn remove(&mut self, url: &str) -> bool {
        let before = self.lists.len();
        self.lists.retain(|l| l.url != url.trim());
        self.lists.len() != before
    }
    pub fn set_enabled(&mut self, url: &str, enabled: bool) -> bool {
        match self.lists.iter_mut().find(|l| l.url == url.trim()) {
            Some(l) => {
                l.enabled = enabled;
                true
            }
            None => false,
        }
    }
    pub fn enabled_urls(&self) -> Vec<&str> {
        self.lists.iter().filter(|l| l.enabled).map(|l| l.url.as_str()).collect()
    }
    pub fn to_json(&self) -> Value {
        json!({ "lists": self.lists.iter().map(|l| json!({
            "name": l.name, "url": l.url, "enabled": l.enabled,
        })).collect::<Vec<_>>() })
    }
    pub fn from_json(v: &Value) -> Self {
        let mut out = CustomLists::new();
        for item in get_arr(v, "lists") {
            let Some(url) = get_str(item, "url") else { continue };
            if out.add(get_str(item, "name").unwrap_or(""), url).is_ok() {
                let enabled = get_bool(item, "enabled").unwrap_or(true);
                out.set_enabled(url.trim(), enabled);
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_classifies_rules() {
        let cases = [
            ("||ads.example.com^", RuleKind::Network),
            ("||ads.example.com^$third-party", RuleKind::Network),
            ("@@||example.com^$document", RuleKind::NetworkException),
            ("example.com##.ad-banner", RuleKind::Cosmetic),
            ("##.generic-ad", RuleKind::Cosmetic),
            ("example.com#@#.not-ad", RuleKind::CosmeticException),
            ("example.com##+js(noeval)", RuleKind::Scriptlet),
            ("! a comment", RuleKind::Comment),
            ("/banner\\d+\\.gif/", RuleKind::Network),
        ];
        for (line, kind) in cases {
            assert_eq!(parse_rule(line).unwrap().kind, kind, "{line}");
        }
        let r = parse_rule("Example.COM,cdn.example.net##.x").unwrap();
        assert_eq!(r.domains, ["example.com", "cdn.example.net"]);
    }

    #[test]
    fn parse_rejects_garbage() {
        for bad in [
            "",
            "||not a host^",
            "||^",
            "example .com##.x",
            "example.com##",
            "example.com##.x { color: red }",
            "##[unclosed",
            "@@",
            "||ads.example.com^$",
            "|ftp://example.com/x",
            "nodot##.x",
        ] {
            assert!(parse_rule(bad).is_err(), "{bad:?} should be rejected");
        }
    }

    #[test]
    fn zapper_builds_scoped_rule() {
        assert_eq!(
            zapper_rule("https://www.News.Example.com/article", "div.ad > .close").unwrap(),
            "news.example.com##div.ad > .close"
        );
        assert!(zapper_rule("example.com", ".x##.y").is_err());
        assert!(zapper_rule("not a domain", ".x").is_err());
        let mut f = CustomFilters::new();
        let text = f.zap("example.com", "#cookie-banner").unwrap();
        assert_eq!(text, "example.com###cookie-banner");
        assert_eq!(f.cosmetic_for_host("www.example.com").len(), 1);
        assert_eq!(f.cosmetic_for_host("sub.example.com").len(), 1);
        assert_eq!(f.cosmetic_for_host("other.com").len(), 0);
    }

    #[test]
    fn store_dedupe_toggle_block_import() {
        let mut f = CustomFilters::new();
        assert!(f.add("||ads.example.com^").unwrap());
        assert!(!f.add("||ads.example.com^").unwrap(), "duplicate is a no-op");
        assert!(!f.add("! comment").unwrap());
        let (added, errors) = f.add_block(
            "example.com##.ad\n||bad host^\n\n@@||ok.example.com^\nexample.com##.ad\n",
        );
        assert_eq!(added, 2);
        assert_eq!(errors.len(), 1);
        assert_eq!(errors[0].line, 2);
        assert!(f.set_enabled("example.com##.ad", false));
        let text = f.to_filter_list_text();
        assert!(text.contains("||ads.example.com^"));
        assert!(!text.contains("example.com##.ad"), "disabled rule not fed to engine");
        assert!(f.remove("||ads.example.com^"));
        assert!(!f.remove("||ads.example.com^"));
        // JSON roundtrip + tamper tolerance.
        let back = CustomFilters::from_json(&f.to_json());
        assert_eq!(back, f);
        let dirty = json!({"rules": [{"text": "||bad host^"}, {"text": "||ok.example.com^", "enabled": false}, 7]});
        let loaded = CustomFilters::from_json(&dirty);
        assert_eq!(loaded.len(), 1);
        assert!(!loaded.rules()[0].enabled);
    }

    #[test]
    fn custom_list_url_validation() {
        assert!(validate_custom_list_url("https://lists.example.com/filters.txt").is_ok());
        for bad in [
            "http://lists.example.com/filters.txt",
            "https://user:pass@lists.example.com/f.txt",
            "https://lists.example.com/f.txt#frag",
            "https://nodot/f.txt",
            "ftp://lists.example.com/f.txt",
            "https://exa mple.com/f.txt",
            "",
        ] {
            assert!(validate_custom_list_url(bad).is_err(), "{bad}");
        }
        let mut lists = CustomLists::new();
        lists.add("", "https://lists.example.com/f.txt").unwrap();
        assert_eq!(lists.lists()[0].name, "lists.example.com");
        assert!(lists.add("Dupe", "https://lists.example.com/f.txt").is_err());
        assert!(lists.add("Bad", "http://x.example.com/f.txt").is_err());
        lists.set_enabled("https://lists.example.com/f.txt", false);
        assert!(lists.enabled_urls().is_empty());
        let back = CustomLists::from_json(&lists.to_json());
        assert_eq!(back, lists);
        assert!(lists.remove("https://lists.example.com/f.txt"));
    }
}
