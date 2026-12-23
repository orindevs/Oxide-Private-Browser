//! Cosmetic filtering + scriptlets: extraction from filter-list text
//! and per-URL injection generation.
//!
//! Safety model (lists are third-party text, i.e. untrusted input):
//! - Cosmetic selectors are validated before they can reach CSS: no
//!   `{`/`}`/comment/at-rule break-out, balanced brackets/quotes, and
//!   only standard CSS pseudo-classes. Procedural operators
//!   (`:has-text()`, `:style()`, `:remove()`, `:xpath()`, `##^`, …),
//!   style injection (`#$#`) and script injection (`#%#`) are parsed,
//!   counted in [`CosmeticStats`], and never emitted.
//! - Scriptlets (`##+js(name, args…)`) are NEVER executed as list
//!   text. Only the allow-listed names in [`SUPPORTED_SCRIPTLETS`]
//!   generate code, from Oxide's own templates, with every argument
//!   validated for that scriptlet and JSON-escaped into the output.
//!   `trusted-*` scriptlets and anything unknown are counted as
//!   unsupported and dropped. There is no path from list text to
//!   arbitrary JS.
//! - Cookie-consent auto-reject is Oxide's own fixed script (known
//!   CMP reject buttons + reject-worded buttons inside consent
//!   containers); it never clicks accept/agree/allow controls.
//!
//! Scale: the real catalog carries ~42k generic + ~36k domain
//! selectors. [`CosmeticFilters::injection_for_url`] includes the
//! generic set (large CSS — correct, but ~1 MB); the shell should
//! prefer [`CosmeticFilters::injection_for_url_with_tokens`] with the
//! page's class/id tokens, which keeps only generic selectors that
//! can match plus all domain-specific ones (the uBlock approach).

use std::collections::{HashMap, HashSet};

/// One `domains##selector` rule (empty `domains` = generic).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CosmeticRule {
    pub domains: Vec<String>,
    pub negated_domains: Vec<String>,
    pub selector: String,
}

/// One `domains##+js(name, args…)` rule. `supported` says whether
/// Oxide will generate code for it (allow-listed name + valid args);
/// unsupported scriptlets are reported, never emitted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScriptletRule {
    pub domains: Vec<String>,
    pub negated_domains: Vec<String>,
    pub name: String,
    pub args: Vec<String>,
    pub supported: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CosmeticStats {
    pub lists: usize,
    pub cosmetic_rules: usize,
    pub generic_rules: usize,
    pub domain_rules: usize,
    pub exceptions: usize,
    pub scriptlet_rules: usize,
    pub supported_scriptlets: usize,
    pub unsupported_scriptlets: usize,
    pub scriptlet_exceptions: usize,
    /// Procedural/extended selectors we deliberately do not run.
    pub skipped_procedural: usize,
    /// `#$#`/`#%#`/`#?#` style/script/procedural syntax.
    pub skipped_unsupported_syntax: usize,
    /// Malformed domain list or unsafe/invalid selector.
    pub skipped_invalid: usize,
}

/// Everything extracted from one list's text.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ParsedList {
    pub rules: Vec<CosmeticRule>,
    pub exceptions: Vec<CosmeticRule>,
    pub scriptlets: Vec<ScriptletRule>,
    pub scriptlet_exceptions: Vec<ScriptletRule>,
    pub stats: CosmeticStats,
}

/// Scriptlet names Oxide implements (own templates, validated args).
/// Long uBO names and short aliases both listed.
pub const SUPPORTED_SCRIPTLETS: &[&str] = &[
    "set", "set-constant",
    "abort-on-property-read", "aopr",
    "abort-on-property-write", "aopw",
    "abort-on-event-listener", "aeld",
    "no-setTimeout-if", "nostif",
    "no-setInterval-if", "nosiif",
    "no-window-open-if", "nowoif",
    "no-fetch-if", "no-xhr-if",
    "remove-node-text", "rmnt",
    "remove-attr", "ra",
    "remove-class", "rc",
    "set-local-storage-item", "set-session-storage-item",
    "set-cookie", "remove-cookie", "cookie-remover",
    "noeval", "nowebrtc",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct InjectionOptions {
    /// Cosmetic selectors + scriptlets (Settings::cosmetic_filtering).
    pub cosmetic: bool,
    /// Oxide cookie-consent auto-reject script
    /// (Settings::cookie_consent_auto_reject).
    pub cookie_consent_auto_reject: bool,
    /// Include generic (all-site) selectors. Ignored by the token
    /// API, which always includes token-matching generic selectors.
    pub include_generic: bool,
    /// Cap on emitted selectors (domain-specific first, so truncation
    /// drops generic ones). 0 = unlimited.
    pub max_selectors: usize,
}
impl Default for InjectionOptions {
    fn default() -> Self {
        Self { cosmetic: true, cookie_consent_auto_reject: true,
               include_generic: true, max_selectors: 0 }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppliedScriptlet {
    pub name: String,
    pub args: Vec<String>,
}

/// Injection payload for one page. Inject `js` at document-start
/// (it installs the CSS itself, via adoptedStyleSheets with a
/// `<style>` fallback, runs scriptlets, and starts consent-reject);
/// or apply `css` through a browser CSS API and inject `js` for the
/// scriptlet/consent parts — not both CSS paths.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Injection {
    pub css: String,
    pub js: String,
    pub selectors: Vec<String>,
    pub scriptlets: Vec<AppliedScriptlet>,
    pub cookie_consent_reject: bool,
}
impl Injection {
    pub fn is_empty(&self) -> bool {
        self.selectors.is_empty() && self.scriptlets.is_empty()
            && !self.cookie_consent_reject
    }
}

// ---------------- parsing ----------------

enum Marker { Hide, Exception, Scriptlet, ScriptletException, UnsupportedSyntax }

fn find_marker(line: &str) -> Option<(usize, usize, Marker)> {
    // First '#' that begins a cosmetic marker. The domain part never
    // contains '#'; selectors may (###id, #@##id).
    let b = line.as_bytes();
    for i in 0..b.len() {
        if b[i] != b'#' { continue; }
        let rest = &line[i..];
        for (pat, kind) in [
            ("#@#+js(", Marker::ScriptletException),
            ("##+js(", Marker::Scriptlet),
            ("#@#", Marker::Exception),
            ("##", Marker::Hide),
            ("#$#", Marker::UnsupportedSyntax),
            ("#@$#", Marker::UnsupportedSyntax),
            ("#%#", Marker::UnsupportedSyntax),
            ("#?#", Marker::UnsupportedSyntax),
            ("#@?#", Marker::UnsupportedSyntax),
        ] {
            if rest.starts_with(pat) {
                // For +js( keep the '(' for the arg parser.
                let consumed = if pat.ends_with('(') { pat.len() - 1 } else { pat.len() };
                return Some((i, consumed, kind));
            }
        }
    }
    None
}

fn valid_domain(d: &str) -> bool {
    !d.is_empty() && d.len() <= 253
        && !d.starts_with('.') && !d.ends_with('.')
        && d.split('.').all(|label| {
            !label.is_empty() && label.len() <= 63
                && (label == "*"
                    || label.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_'))
        })
}

/// Parse the domain part. None = not a cosmetic domain list at all
/// (network rule etc.); Some((pos, neg)) otherwise.
fn parse_domains(part: &str) -> Option<(Vec<String>, Vec<String>)> {
    let part = part.trim();
    if part.is_empty() { return Some((Vec::new(), Vec::new())); }
    // Anything with network-rule characters is not cosmetic.
    if part.bytes().any(|c| matches!(c, b'|' | b'/' | b':' | b'$' | b' ' | b'\t' | b'[' | b']')) {
        return None;
    }
    let (mut pos, mut neg) = (Vec::new(), Vec::new());
    for raw in part.split(',') {
        let raw = raw.trim();
        if raw.is_empty() { return None; }
        let (negated, d) = match raw.strip_prefix('~') {
            Some(d) => (true, d),
            None => (false, raw),
        };
        let d = d.to_ascii_lowercase();
        if !valid_domain(&d) { return None; }
        if negated { neg.push(d) } else { pos.push(d) }
    }
    Some((pos, neg))
}

const PROCEDURAL_PSEUDOS: &[&str] = &[
    "has-text", "contains", "style", "remove", "xpath", "upward",
    "matches-attr", "matches-css", "matches-css-before", "matches-css-after",
    "min-text-length", "watch-attr", "if", "if-not", "others", "nth-ancestor",
    "remove-attr", "remove-class", "matches-path", "matches-media",
];
const ALLOWED_PSEUDOS: &[&str] = &[
    "not", "is", "where", "has", "matches", "any",
    "first-child", "last-child", "only-child", "nth-child", "nth-last-child",
    "first-of-type", "last-of-type", "only-of-type", "nth-of-type", "nth-last-of-type",
    "empty", "root", "link", "visited", "any-link", "local-link",
    "hover", "active", "focus", "focus-within", "focus-visible", "target",
    "checked", "disabled", "enabled", "required", "optional",
    "read-only", "read-write", "placeholder-shown", "default",
    "valid", "invalid", "in-range", "out-of-range", "indeterminate",
    "before", "after", "first-line", "first-letter", "marker",
    "placeholder", "selection", "backdrop", "file-selector-button",
    "dir", "lang", "scope", "defined", "host", "host-context",
    "nth-col", "nth-last-col",
];

enum SelectorVerdict { Ok, Procedural, Invalid }

fn check_selector(sel: &str) -> SelectorVerdict {
    if sel.is_empty() || sel.len() > 1024 { return SelectorVerdict::Invalid; }
    if sel.starts_with('^') || sel.starts_with("+js") {
        return SelectorVerdict::Procedural;
    }
    let lower = sel.to_ascii_lowercase();
    if lower.contains(":-abp-") || lower.contains(":contains(")
        || lower.contains("url(") || lower.contains("expression(")
        || lower.contains("@import") {
        return SelectorVerdict::Procedural;
    }
    // CSS break-out / markup break-out characters. A selector never
    // legitimately contains these outside an attribute string, and
    // rejecting the rare quoted case is the safe side.
    if sel.bytes().any(|c| c < 0x20 || c == 0x7f)
        || sel.contains('{') || sel.contains('}')
        || sel.contains("/*") || sel.contains("</") {
        return SelectorVerdict::Invalid;
    }
    // Balanced brackets/parens/quotes; pseudo-class allow-list.
    let chars: Vec<char> = sel.chars().collect();
    let (mut bracket, mut paren) = (0i32, 0i32);
    let mut quote: Option<char> = None;
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if let Some(q) = quote {
            if c == '\\' { i += 2; continue; }
            if c == q { quote = None; }
            i += 1; continue;
        }
        match c {
            '"' | '\'' => quote = Some(c),
            '[' => bracket += 1,
            ']' => { bracket -= 1; if bracket < 0 { return SelectorVerdict::Invalid; } }
            '(' => paren += 1,
            ')' => { paren -= 1; if paren < 0 { return SelectorVerdict::Invalid; } }
            '\\' => { i += 2; continue; }
            ':' if bracket == 0 => {
                let mut j = i + 1;
                if j < chars.len() && chars[j] == ':' { j += 1; }
                let start = j;
                while j < chars.len()
                    && (chars[j].is_ascii_alphanumeric() || chars[j] == '-') { j += 1; }
                if start == j { return SelectorVerdict::Invalid; }
                let name: String = chars[start..j].iter().collect::<String>()
                    .to_ascii_lowercase();
                if PROCEDURAL_PSEUDOS.contains(&name.as_str()) {
                    return SelectorVerdict::Procedural;
                }
                if !ALLOWED_PSEUDOS.contains(&name.as_str())
                    && !name.starts_with("-webkit-") {
                    return SelectorVerdict::Invalid;
                }
                i = j; continue;
            }
            _ => {}
        }
        i += 1;
    }
    if bracket != 0 || paren != 0 || quote.is_some() {
        return SelectorVerdict::Invalid;
    }
    let t = sel.trim_end();
    if t.ends_with(['>', '+', '~', ',']) { return SelectorVerdict::Invalid; }
    SelectorVerdict::Ok
}

/// Whether a selector may be emitted into generated CSS.
pub fn is_safe_cosmetic_selector(sel: &str) -> bool {
    matches!(check_selector(sel.trim()), SelectorVerdict::Ok)
}

/// Split scriptlet arguments on top-level commas, respecting quotes,
/// nesting, regex literals and `\,` escapes. None = malformed.
fn split_args(inner: &str) -> Option<Vec<String>> {
    let mut args = Vec::new();
    let mut cur = String::new();
    let (mut depth, mut quote, mut regex) = (0i32, None::<char>, false);
    let mut chars = inner.chars().peekable();
    while let Some(c) = chars.next() {
        if let Some(q) = quote {
            if c == '\\' {
                match chars.next() {
                    Some(n) => { cur.push(c); cur.push(n); }
                    None => return None,
                }
            } else {
                if c == q { quote = None; }
                cur.push(c);
            }
            continue;
        }
        if regex {
            cur.push(c);
            if c == '\\' {
                if let Some(n) = chars.next() { cur.push(n); }
            } else if c == '/' { regex = false; }
            continue;
        }
        match c {
            '"' | '\'' => { quote = Some(c); cur.push(c); }
            '/' if cur.trim().is_empty() => { regex = true; cur.push(c); }
            '(' | '[' | '{' => { depth += 1; cur.push(c); }
            ')' | ']' | '}' => { depth -= 1; if depth < 0 { return None; } cur.push(c); }
            '\\' if chars.peek() == Some(&',') => { chars.next(); cur.push(','); }
            ',' if depth == 0 => { args.push(cur.trim().to_string()); cur = String::new(); }
            _ => cur.push(c),
        }
    }
    if quote.is_some() || regex || depth != 0 { return None; }
    args.push(cur.trim().to_string());
    // Unquote simple quoted args.
    Some(args.into_iter().map(|a| {
        let b = a.as_bytes();
        if a.len() >= 2 && (b[0] == b'\'' || b[0] == b'"') && b[a.len() - 1] == b[0] {
            a[1..a.len() - 1].replace("\\'", "'").replace("\\\"", "\"")
        } else { a }
    }).collect())
}

fn parse_scriptlet(rest: &str) -> Option<(String, Vec<String>)> {
    // rest = "(name, arg, …)" (marker consumed up to the '(').
    let inner = rest.strip_prefix('(')?.strip_suffix(')')?;
    let mut parts = split_args(inner)?;
    if parts.is_empty() || parts.len() > 17 { return None; }
    let name = parts.remove(0);
    if name.is_empty() || name.len() > 64
        || !name.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_') {
        return None;
    }
    if parts.iter().any(|a| a.len() > 512 || a.bytes().any(|c| c < 0x20)) {
        return None;
    }
    Some((name, parts))
}

/// Extract cosmetic/exception/scriptlet rules from one list's text.
/// Network rules and comments are ignored.
pub fn parse_cosmetic_list(text: &str) -> ParsedList {
    let mut out = ParsedList::default();
    out.stats.lists = 1;
    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('!') || line.starts_with('[') {
            continue;
        }
        let Some((at, consumed, marker)) = find_marker(line) else { continue };
        let Some((domains, negated)) = parse_domains(&line[..at]) else {
            continue; // network rule containing ##, etc.
        };
        let rest = line[at + consumed..].trim();
        match marker {
            Marker::UnsupportedSyntax => out.stats.skipped_unsupported_syntax += 1,
            Marker::Scriptlet | Marker::ScriptletException => {
                let exception = matches!(marker, Marker::ScriptletException);
                match parse_scriptlet(rest) {
                    Some((name, args)) => {
                        let supported = is_supported_scriptlet(&name, &args);
                        if exception {
                            out.stats.scriptlet_exceptions += 1;
                            out.scriptlet_exceptions.push(ScriptletRule {
                                domains, negated_domains: negated,
                                name, args, supported });
                        } else {
                            out.stats.scriptlet_rules += 1;
                            if supported { out.stats.supported_scriptlets += 1; }
                            else { out.stats.unsupported_scriptlets += 1; }
                            out.scriptlets.push(ScriptletRule {
                                domains, negated_domains: negated,
                                name, args, supported });
                        }
                    }
                    None => out.stats.skipped_invalid += 1,
                }
            }
            Marker::Hide | Marker::Exception => {
                match check_selector(rest) {
                    SelectorVerdict::Ok => {
                        let rule = CosmeticRule {
                            domains, negated_domains: negated,
                            selector: rest.to_string() };
                        if matches!(marker, Marker::Exception) {
                            out.stats.exceptions += 1;
                            out.exceptions.push(rule);
                        } else {
                            out.stats.cosmetic_rules += 1;
                            if rule.domains.is_empty() && rule.negated_domains.is_empty() {
                                out.stats.generic_rules += 1;
                            }
                            else { out.stats.domain_rules += 1; }
                            out.rules.push(rule);
                        }
                    }
                    SelectorVerdict::Procedural => out.stats.skipped_procedural += 1,
                    SelectorVerdict::Invalid => out.stats.skipped_invalid += 1,
                }
            }
        }
    }
    out
}

// ---------------- domain matching ----------------

/// Host of an http(s) URL, lowercased, no port/userinfo/trailing dot.
/// None for other schemes or unparseable input (fail closed: no
/// injection into about:/chrome:/file: pages).
pub fn host_of_url(url: &str) -> Option<String> {
    let rest = url.strip_prefix("https://").or_else(|| url.strip_prefix("http://"))?;
    let authority = rest.split(['/', '?', '#']).next()?;
    let authority = authority.rsplit('@').next()?;
    let host = if let Some(v6) = authority.strip_prefix('[') {
        v6.split(']').next()?
    } else {
        authority.split(':').next()?
    };
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    if host.is_empty() || host.bytes().any(|c| c <= b' ') { None } else { Some(host) }
}

/// Index keys under which a rule for `host` may be filed: every
/// suffix of the host, each single label wildcarded, and trailing
/// labels collapsed to one `*` (so `google.*` matches
/// `www.google.co.uk`, `*.example.com` matches `a.b.example.com`,
/// and plain `example.com` matches any subdomain).
fn host_candidates(host: &str) -> Vec<String> {
    let labels: Vec<&str> = host.split('.').collect();
    let mut out: Vec<String> = Vec::new();
    for start in 0..labels.len() {
        let suffix = &labels[start..];
        out.push(suffix.join("."));
        for i in 0..suffix.len() {
            let mut v: Vec<&str> = suffix.to_vec();
            v[i] = "*";
            out.push(v.join("."));
        }
        for keep in 1..suffix.len() {
            let mut v: Vec<&str> = suffix[..keep].to_vec();
            v.push("*");
            out.push(v.join("."));
        }
    }
    out.sort();
    out.dedup();
    out
}

fn domain_pattern_matches(pattern: &str, host: &str) -> bool {
    host_candidates(host).iter().any(|c| c == pattern)
}

/// Does a rule with these domain lists apply on `host`? Empty
/// positive list = applies everywhere except negated domains.
pub fn domains_match(domains: &[String], negated: &[String], host: &str) -> bool {
    (domains.is_empty() || domains.iter().any(|d| domain_pattern_matches(d, host)))
        && !negated.iter().any(|d| domain_pattern_matches(d, host))
}

// ---------------- indexed filter set ----------------

struct RuleEntry {
    selector: String,
    negated: Vec<String>,
}
struct ScriptletEntry {
    name: String,
    args: Vec<String>,
    negated: Vec<String>,
}

/// Indexed cosmetic + scriptlet rules from any number of lists.
/// Build once per enabled-list set; query per navigation. A disabled
/// list is simply never added (see `from_selected_lists`), so its
/// exceptions disappear with it.
#[derive(Default)]
pub struct CosmeticFilters {
    rules: Vec<RuleEntry>,
    generic: Vec<u32>,
    generic_no_token: Vec<u32>,
    token_index: HashMap<String, Vec<u32>>,
    domain_index: HashMap<String, Vec<u32>>,
    negated_only: Vec<u32>,
    generic_exceptions: HashSet<String>,
    domain_exceptions: HashMap<String, HashSet<String>>,
    negated_exceptions: Vec<(Vec<String>, String)>,
    scriptlets: Vec<ScriptletEntry>,
    generic_scriptlets: Vec<u32>,
    scriptlet_domain_index: HashMap<String, Vec<u32>>,
    negated_only_scriptlets: Vec<u32>,
    scriptlet_exceptions: Vec<ScriptletRule>,
    stats: CosmeticStats,
    seen_selectors: HashSet<String>,
}

/// Class/id tokens a selector references (`c:name` / `i:name`),
/// outside attribute brackets and strings.
fn selector_tokens(sel: &str) -> Vec<String> {
    let chars: Vec<char> = sel.chars().collect();
    let (mut out, mut bracket, mut quote) = (Vec::new(), 0i32, None::<char>);
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if let Some(q) = quote {
            if c == '\\' { i += 1; }
            else if c == q { quote = None; }
            i += 1; continue;
        }
        match c {
            '"' | '\'' => quote = Some(c),
            '[' => bracket += 1,
            ']' => bracket -= 1,
            '.' | '#' if bracket == 0 => {
                let mut name = String::new();
                let mut j = i + 1;
                while j < chars.len() {
                    let ch = chars[j];
                    if ch == '\\' && j + 1 < chars.len() {
                        name.push(chars[j + 1]);
                        j += 2;
                    } else if ch.is_ascii_alphanumeric() || ch == '-' || ch == '_'
                        || (ch as u32) >= 0x80 {
                        name.push(ch);
                        j += 1;
                    } else { break; }
                }
                if !name.is_empty() {
                    out.push(format!("{}:{name}", if c == '.' { "c" } else { "i" }));
                }
                i = j; continue;
            }
            _ => {}
        }
        i += 1;
    }
    out.sort();
    out.dedup();
    out
}

impl CosmeticFilters {
    pub fn empty() -> Self { Self::default() }

    pub fn from_lists<'a>(lists: impl IntoIterator<Item = &'a str>) -> Self {
        let mut f = Self::empty();
        for list in lists { f.add_list(list); }
        f
    }

    /// Build from named lists, skipping any `is_enabled(id)` rejects —
    /// the per-list selection hook (pass
    /// `|f| settings.is_filter_list_enabled(f)` from oxide-core).
    pub fn from_selected_lists<'a>(
        lists: impl IntoIterator<Item = (&'a str, &'a str)>,
        is_enabled: impl Fn(&str) -> bool,
    ) -> Self {
        let mut f = Self::empty();
        for (id, text) in lists {
            if is_enabled(id) { f.add_list(text); }
        }
        f
    }

    pub fn add_list(&mut self, text: &str) {
        let parsed = parse_cosmetic_list(text);
        let s = &parsed.stats;
        self.stats.lists += 1;
        self.stats.cosmetic_rules += s.cosmetic_rules;
        self.stats.generic_rules += s.generic_rules;
        self.stats.domain_rules += s.domain_rules;
        self.stats.exceptions += s.exceptions;
        self.stats.scriptlet_rules += s.scriptlet_rules;
        self.stats.supported_scriptlets += s.supported_scriptlets;
        self.stats.unsupported_scriptlets += s.unsupported_scriptlets;
        self.stats.scriptlet_exceptions += s.scriptlet_exceptions;
        self.stats.skipped_procedural += s.skipped_procedural;
        self.stats.skipped_unsupported_syntax += s.skipped_unsupported_syntax;
        self.stats.skipped_invalid += s.skipped_invalid;

        for rule in parsed.rules {
            // Dedup identical generic selectors across lists (the
            // catalog repeats thousands); domain rules dedup per
            // (domain, selector) at query time via rule-id sets.
            if rule.domains.is_empty() && rule.negated_domains.is_empty()
                && !self.seen_selectors.insert(rule.selector.clone()) {
                continue;
            }
            let id = self.rules.len() as u32;
            if rule.domains.is_empty() && rule.negated_domains.is_empty() {
                self.generic.push(id);
                let tokens = selector_tokens(&rule.selector);
                if tokens.is_empty() {
                    self.generic_no_token.push(id);
                } else {
                    for t in tokens {
                        self.token_index.entry(t).or_default().push(id);
                    }
                }
            } else if rule.domains.is_empty() {
                self.negated_only.push(id);
            } else {
                for d in &rule.domains {
                    self.domain_index.entry(d.clone()).or_default().push(id);
                }
            }
            self.rules.push(RuleEntry {
                selector: rule.selector, negated: rule.negated_domains });
        }
        for exc in parsed.exceptions {
            if exc.domains.is_empty() && exc.negated_domains.is_empty() {
                self.generic_exceptions.insert(exc.selector);
            } else if exc.domains.is_empty() {
                self.negated_exceptions.push((exc.negated_domains, exc.selector));
            } else {
                for d in &exc.domains {
                    self.domain_exceptions.entry(d.clone())
                        .or_default().insert(exc.selector.clone());
                }
                if !exc.negated_domains.is_empty() {
                    // Rare shape; the domain bucket over-applies the
                    // exception on negated subdomains. Exceptions err
                    // toward showing content, never toward hiding it.
                }
            }
        }
        for sc in parsed.scriptlets {
            if !sc.supported { continue; } // counted, never stored/emitted
            let id = self.scriptlets.len() as u32;
            if sc.domains.is_empty() && sc.negated_domains.is_empty() {
                self.generic_scriptlets.push(id);
            } else if sc.domains.is_empty() {
                self.negated_only_scriptlets.push(id);
            } else {
                for d in &sc.domains {
                    self.scriptlet_domain_index.entry(d.clone())
                        .or_default().push(id);
                }
            }
            self.scriptlets.push(ScriptletEntry {
                name: sc.name, args: sc.args, negated: sc.negated_domains });
        }
        self.scriptlet_exceptions.extend(parsed.scriptlet_exceptions);
    }

    pub fn stats(&self) -> &CosmeticStats { &self.stats }
    pub fn is_empty(&self) -> bool {
        self.rules.is_empty() && self.scriptlets.is_empty()
    }

    /// All selectors excepted on this host, computed once per query
    /// (per-selector candidate scans made full-generic injection
    /// quadratic-feeling at catalog scale).
    fn excepted_set(&self, candidates: &[String], host: &str) -> HashSet<&str> {
        let mut set: HashSet<&str> = self.generic_exceptions.iter()
            .map(String::as_str).collect();
        for cand in candidates {
            if let Some(sels) = self.domain_exceptions.get(cand) {
                set.extend(sels.iter().map(String::as_str));
            }
        }
        for (neg, sel) in &self.negated_exceptions {
            if !neg.iter().any(|d| domain_pattern_matches(d, host)) {
                set.insert(sel.as_str());
            }
        }
        set
    }

    fn collect(&self, host: &str, generic_ids: Option<&[u32]>,
               token_ids: Option<Vec<u32>>, opts: &InjectionOptions)
        -> (Vec<String>, Vec<AppliedScriptlet>)
    {
        let candidates = host_candidates(host);
        let cand_set: HashSet<&str> = candidates.iter().map(String::as_str).collect();
        let negated_ok = |neg: &[String]| {
            !neg.iter().any(|d| cand_set.contains(d.as_str()))
        };
        let excepted = self.excepted_set(&candidates, host);
        let mut seen_ids: HashSet<u32> = HashSet::new();
        let mut seen_sel: HashSet<&str> = HashSet::new();
        let mut selectors: Vec<String> = Vec::new();
        let mut push_rule = |id: u32, selectors: &mut Vec<String>| {
            if !seen_ids.insert(id) { return; }
            let rule = &self.rules[id as usize];
            if !negated_ok(&rule.negated) { return; }
            if !seen_sel.insert(rule.selector.as_str()) { return; }
            if excepted.contains(rule.selector.as_str()) { return; }
            selectors.push(rule.selector.clone());
        };
        if opts.cosmetic {
            // Domain-specific first (survives max_selectors truncation).
            for cand in &candidates {
                if let Some(ids) = self.domain_index.get(cand) {
                    for &id in ids { push_rule(id, &mut selectors); }
                }
            }
            for &id in &self.negated_only { push_rule(id, &mut selectors); }
            if let Some(ids) = generic_ids {
                for &id in ids { push_rule(id, &mut selectors); }
            }
            if let Some(ids) = token_ids {
                for id in ids { push_rule(id, &mut selectors); }
            }
            if opts.max_selectors > 0 {
                selectors.truncate(opts.max_selectors);
            }
        }
        let mut scriptlets: Vec<AppliedScriptlet> = Vec::new();
        if opts.cosmetic {
            let mut seen_sc: HashSet<u32> = HashSet::new();
            let mut seen_key: HashSet<String> = HashSet::new();
            let mut push_sc = |id: u32, out: &mut Vec<AppliedScriptlet>| {
                if !seen_sc.insert(id) { return; }
                let sc = &self.scriptlets[id as usize];
                if !negated_ok(&sc.negated) { return; }
                let key = format!("{}\u{1}{}", sc.name, sc.args.join("\u{1}"));
                if !seen_key.insert(key) { return; }
                let excepted = self.scriptlet_exceptions.iter().any(|e| {
                    e.name == sc.name
                        && (e.args.is_empty() || e.args == sc.args)
                        && domains_match(&e.domains, &e.negated_domains, host)
                });
                if !excepted {
                    out.push(AppliedScriptlet {
                        name: sc.name.clone(), args: sc.args.clone() });
                }
            };
            for cand in &candidates {
                if let Some(ids) = self.scriptlet_domain_index.get(cand) {
                    for &id in ids { push_sc(id, &mut scriptlets); }
                }
            }
            for &id in &self.negated_only_scriptlets { push_sc(id, &mut scriptlets); }
            for &id in &self.generic_scriptlets { push_sc(id, &mut scriptlets); }
        }
        (selectors, scriptlets)
    }

    /// Full injection for a URL (generic selectors included unless
    /// `opts.include_generic` is false). Empty for non-http(s) URLs.
    pub fn injection_for_url(&self, url: &str, opts: &InjectionOptions) -> Injection {
        let Some(host) = host_of_url(url) else { return Injection::default() };
        let generic = if opts.include_generic { Some(self.generic.as_slice()) }
                      else { None };
        let (selectors, scriptlets) = self.collect(&host, generic, None, opts);
        build_injection(selectors, scriptlets, opts)
    }

    /// Injection for a URL given the page's class and id tokens
    /// (from a DOM scan): domain rules + generic rules that reference
    /// a present token + token-less generic rules. This is the
    /// per-navigation path the shell should use.
    pub fn injection_for_url_with_tokens(
        &self, url: &str, classes: &[&str], ids: &[&str],
        opts: &InjectionOptions,
    ) -> Injection {
        let Some(host) = host_of_url(url) else { return Injection::default() };
        let mut token_ids: Vec<u32> = Vec::new();
        for c in classes {
            if let Some(v) = self.token_index.get(&format!("c:{c}")) {
                token_ids.extend(v.iter().copied());
            }
        }
        for i in ids {
            if let Some(v) = self.token_index.get(&format!("i:{i}")) {
                token_ids.extend(v.iter().copied());
            }
        }
        let (selectors, scriptlets) = self.collect(
            &host, Some(self.generic_no_token.as_slice()),
            Some(token_ids), opts);
        build_injection(selectors, scriptlets, opts)
    }
}

fn build_injection(selectors: Vec<String>, scriptlets: Vec<AppliedScriptlet>,
                   opts: &InjectionOptions) -> Injection {
    let css = selectors_to_css(&selectors);
    let consent = opts.cookie_consent_auto_reject;
    let js = build_js(&css, &scriptlets, consent);
    Injection { css, js, selectors, scriptlets,
                cookie_consent_reject: consent }
}

/// Chunked so one selector a future Chromium rejects drops only its
/// chunk (32), not the whole sheet.
pub fn selectors_to_css(selectors: &[String]) -> String {
    let mut css = String::new();
    for chunk in selectors.chunks(32) {
        css.push_str(&chunk.join(",\n"));
        css.push_str("{display:none!important;}\n");
    }
    css
}

// ---------------- scriptlets: validation + own templates ----------------

fn valid_js_path(path: &str) -> bool {
    let path = path.strip_prefix("window.").unwrap_or(path);
    let path = path.strip_prefix("self.").unwrap_or(path);
    let path = path.strip_prefix("globalThis.").unwrap_or(path);
    !path.is_empty() && path.len() <= 200 && path.split('.').all(|seg| {
        !seg.is_empty()
            && !matches!(seg, "__proto__" | "constructor" | "prototype")
            && seg.bytes().next().map(|c| c.is_ascii_alphabetic() || c == b'_' || c == b'$')
                .unwrap_or(false)
            && seg.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'$')
    })
}

fn set_value_js(v: &str) -> Option<&'static str> {
    Some(match v {
        "true" => "true", "false" => "false",
        "undefined" => "undefined", "null" => "null",
        "noopFunc" => "function(){}",
        "trueFunc" => "function(){return true;}",
        "falseFunc" => "function(){return false;}",
        "throwFunc" => "function(){throw new Error('oxide-shield');}",
        "emptyObj" => "({})", "emptyArr" => "([])", "emptyStr" => "''",
        "yes" => "'yes'", "no" => "'no'",
        "-1" => "-1", "0" => "0", "1" => "1",
        _ => return None,
    })
}

/// Plain needle argument: literal substring only. Regex needles
/// (`/…/`) are rejected — no list-supplied pattern ever compiles.
fn valid_needle(a: &str) -> bool {
    !a.is_empty() && a.len() <= 200 && !a.starts_with('/')
        && !a.bytes().any(|c| c < 0x20)
}
fn valid_token(a: &str, extra: &[u8]) -> bool {
    !a.is_empty() && a.len() <= 128
        && a.bytes().all(|c| c.is_ascii_alphanumeric()
            || matches!(c, b'-' | b'_' | b'.') || extra.contains(&c))
}

/// Allow-list + per-scriptlet argument validation. This is the gate
/// between list text and generated code; anything failing it is
/// counted unsupported and never emitted.
pub fn is_supported_scriptlet(name: &str, args: &[String]) -> bool {
    let a = |i: usize| args.get(i).map(String::as_str);
    match name {
        "set" | "set-constant" => args.len() == 2
            && valid_js_path(&args[0]) && set_value_js(&args[1]).is_some(),
        "abort-on-property-read" | "aopr" | "abort-on-property-write" | "aopw" =>
            args.len() == 1 && valid_js_path(&args[0]),
        "abort-on-event-listener" | "aeld" =>
            (args.len() == 1 || args.len() == 2)
                && valid_token(&args[0], &[])
                && a(1).map(valid_needle).unwrap_or(true),
        "no-setTimeout-if" | "nostif" | "no-setInterval-if" | "nosiif"
        | "no-window-open-if" | "nowoif" =>
            args.len() <= 1 && a(0).map(valid_needle).unwrap_or(true),
        "no-fetch-if" | "no-xhr-if" =>
            args.len() == 1 && valid_needle(&args[0]),
        "remove-node-text" | "rmnt" => args.len() == 2
            && (args[0] == "*" || valid_token(&args[0], &[]))
            && valid_needle(&args[1]),
        "remove-attr" | "ra" => (args.len() == 1 || args.len() == 2)
            && valid_token(&args[0], &[b':'])
            && a(1).map(is_safe_cosmetic_selector).unwrap_or(true),
        "remove-class" | "rc" => (args.len() == 1 || args.len() == 2)
            && valid_token(&args[0], &[])
            && a(1).map(is_safe_cosmetic_selector).unwrap_or(true),
        "set-local-storage-item" | "set-session-storage-item" =>
            args.len() == 2 && valid_token(&args[0], &[b':', b'/'])
                && args[1].len() <= 256 && !args[1].contains('$')
                && !args[1].bytes().any(|c| c < 0x20),
        "set-cookie" => (args.len() == 2 || args.len() == 3)
            && valid_token(&args[0], &[])
            && !args[1].is_empty() && args[1].len() <= 128
            && !args[1].bytes().any(|c| c <= b' ' || c == b';' || c == b'=')
            && a(2).map(|p| p.starts_with('/') && p.len() <= 128
                && !p.bytes().any(|c| c <= b' ' || c == b';')).unwrap_or(true),
        "remove-cookie" | "cookie-remover" =>
            args.len() == 1 && valid_token(&args[0], &[]),
        "noeval" | "nowebrtc" => args.is_empty(),
        _ => false,
    }
}

/// JSON string literal for embedding validated args / CSS into JS.
/// `<` is escaped so the output can never close a script element.
fn js_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '<' => out.push_str("\\u003c"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{2028}' => out.push_str("\\u2028"),
            '\u{2029}' => out.push_str("\\u2029"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn path_parts(path: &str) -> Vec<&str> {
    let path = path.strip_prefix("window.").unwrap_or(path);
    let path = path.strip_prefix("self.").unwrap_or(path);
    let path = path.strip_prefix("globalThis.").unwrap_or(path);
    path.split('.').collect()
}

/// JS that resolves a validated dotted path's parent, creating plain
/// objects for missing intermediates (uBO `set` semantics).
fn resolve_parent_js(parts: &[&str]) -> String {
    let segs: Vec<String> = parts[..parts.len() - 1].iter().map(|s| js_str(s)).collect();
    format!("var o=window;for(var s of [{}]){{if(o[s]==null||(typeof o[s]!=='object'&&typeof o[s]!=='function')){{try{{o[s]={{}};}}catch(e){{}}}}o=o[s];}}",
        segs.join(","))
}

/// Oxide's own template for one supported scriptlet. Callers must
/// have passed `is_supported_scriptlet`; unknown names yield "".
fn scriptlet_js(name: &str, args: &[String]) -> String {
    if !is_supported_scriptlet(name, args) { return String::new(); }
    let a = |i: usize| args.get(i).map(String::as_str).unwrap_or("");
    match name {
        "set" | "set-constant" => {
            let parts = path_parts(&args[0]);
            format!("{}try{{Object.defineProperty(o,{},{{value:{},writable:true,configurable:true}});}}catch(e){{try{{o[{}]={};}}catch(e2){{}}}}",
                resolve_parent_js(&parts), js_str(parts[parts.len() - 1]),
                set_value_js(&args[1]).unwrap(), js_str(parts[parts.len() - 1]),
                set_value_js(&args[1]).unwrap())
        }
        "abort-on-property-read" | "aopr" => {
            let parts = path_parts(&args[0]);
            format!("{}try{{Object.defineProperty(o,{},{{configurable:true,get:function(){{throw new ReferenceError('oxide-shield');}}}});}}catch(e){{}}",
                resolve_parent_js(&parts), js_str(parts[parts.len() - 1]))
        }
        "abort-on-property-write" | "aopw" => {
            let parts = path_parts(&args[0]);
            format!("{}try{{Object.defineProperty(o,{},{{configurable:true,get:function(){{return undefined;}},set:function(){{throw new ReferenceError('oxide-shield');}}}});}}catch(e){{}}",
                resolve_parent_js(&parts), js_str(parts[parts.len() - 1]))
        }
        "abort-on-event-listener" | "aeld" => format!(
            "var t={},n={},orig=EventTarget.prototype.addEventListener;\
             EventTarget.prototype.addEventListener=function(type,fn,opt){{\
             if(type===t&&(!n||String(fn&&fn.handleEvent?fn.handleEvent:fn).includes(n)))return;\
             return orig.call(this,type,fn,opt);}};",
            js_str(&args[0]), js_str(a(1))),
        "no-setTimeout-if" | "nostif" | "no-setInterval-if" | "nosiif" => {
            let f = if name.contains("Interval") || name == "nosiif" {
                "setInterval" } else { "setTimeout" };
            format!("var n={},orig=window.{f};window.{f}=function(cb){{var s=String(cb);\
                     if(!n||s.includes(n))return 0;\
                     return orig.apply(window,arguments);}};", js_str(a(0)))
        }
        "no-window-open-if" | "nowoif" => format!(
            "var n={},orig=window.open;window.open=function(u){{\
             if(!n||String(u||'').includes(n)||String(new Error().stack||'').includes(n))return null;\
             return orig.apply(window,arguments);}};", js_str(a(0))),
        "no-fetch-if" => format!(
            "var n={},orig=window.fetch;if(orig)window.fetch=function(u){{\
             var s=String(u&&u.url?u.url:u||'');\
             if(s.includes(n))return Promise.resolve(new Response(null,{{status:204}}));\
             return orig.apply(window,arguments);}};", js_str(&args[0])),
        "no-xhr-if" => format!(
            "var n={},blocked=new WeakSet(),oOpen=XMLHttpRequest.prototype.open,\
             oSend=XMLHttpRequest.prototype.send;\
             XMLHttpRequest.prototype.open=function(m,u){{if(String(u||'').includes(n))blocked.add(this);\
             return oOpen.apply(this,arguments);}};\
             XMLHttpRequest.prototype.send=function(){{if(blocked.has(this))return;\
             return oSend.apply(this,arguments);}};", js_str(&args[0])),
        "remove-node-text" | "rmnt" => format!(
            "var tag={},n={};var sweep=function(){{var els=document.querySelectorAll(tag);\
             for(var el of els){{if(el.textContent&&el.textContent.includes(n))el.remove();}}}};\
             if(document.documentElement){{sweep();new MutationObserver(sweep)\
             .observe(document.documentElement,{{childList:true,subtree:true}});}}",
            js_str(&args[0]), js_str(&args[1])),
        "remove-attr" | "ra" => format!(
            "var at={},sel={};var sweep=function(){{var els=sel?document.querySelectorAll(sel):[document.documentElement];\
             for(var el of els){{if(el&&el.removeAttribute)el.removeAttribute(at);}}}};\
             if(document.documentElement){{sweep();new MutationObserver(sweep)\
             .observe(document.documentElement,{{childList:true,subtree:true,attributes:true}});}}",
            js_str(&args[0]), js_str(a(1))),
        "remove-class" | "rc" => format!(
            "var cl={},sel={};var sweep=function(){{var els=document.querySelectorAll(sel||('.'+cl));\
             for(var el of els){{el.classList&&el.classList.remove(cl);}}}};\
             if(document.documentElement){{sweep();new MutationObserver(sweep)\
             .observe(document.documentElement,{{childList:true,subtree:true,attributes:true}});}}",
            js_str(&args[0]), js_str(a(1))),
        "set-local-storage-item" | "set-session-storage-item" => format!(
            "try{{window.{}Storage.setItem({},{});}}catch(e){{}}",
            if name.contains("session") { "session" } else { "local" },
            js_str(&args[0]), js_str(&args[1])),
        "set-cookie" => format!(
            "try{{document.cookie={}+'='+{}+';path='+{}+';SameSite=Lax';}}catch(e){{}}",
            js_str(&args[0]), js_str(&args[1]),
            js_str(if args.len() == 3 { &args[2] } else { "/" })),
        "remove-cookie" | "cookie-remover" => format!(
            "try{{var n={},past=';expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/';\
             document.cookie=n+'='+past;\
             document.cookie=n+'='+past+';domain='+location.hostname;\
             document.cookie=n+'='+past+';domain=.'+location.hostname;}}catch(e){{}}",
            js_str(&args[0])),
        "noeval" => "try{window.eval=function(){return undefined;};}catch(e){}".into(),
        "nowebrtc" => "try{window.RTCPeerConnection=undefined;\
                       window.webkitRTCPeerConnection=undefined;}catch(e){}".into(),
        _ => String::new(),
    }
}

// ---------------- cookie-consent auto-reject ----------------

/// Oxide's fixed consent-reject script. Clicks only known CMP
/// reject/decline controls, or reject-worded buttons inside a
/// consent/cookie/GDPR container. Never clicks accept/agree/allow.
/// Bounded: stops after one click or ~15 s of observing.
pub fn cookie_consent_reject_js() -> &'static str {
    r#"(function(){
if(window.__oxideConsentReject)return;window.__oxideConsentReject=true;
var KNOWN=['#onetrust-reject-all-handler','#CybotCookiebotDialogBodyButtonDecline',
'#CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll','#didomi-notice-disagree-button',
'.iubenda-cs-reject-btn','.cmplz-deny','.cmplz-btn.cmplz-deny','.cn-decline',
'.osano-cm-denyAll','#osano-cm-denyAll','.qc-cmp2-summary-buttons button[mode="secondary"]',
'[data-testid="uc-deny-all-button"]','#usercentrics-root [data-testid="uc-deny-all-button"]',
'.borlabs-cookie .brlbs-btn-accept-only-essential','._brlbs-btn-accept-only-essential',
'.klaro .cn-decline','.cc-deny','.cc-btn.cc-deny','#truste-consent-required',
'.termly-styles-deny','.fc-cta-do-not-consent','.sp_choice_type_REJECT_ALL'];
var REJECT=['reject all','reject','decline all','decline','refuse all','refuse',
'only necessary','necessary only','essential only','only essential','disagree',
'do not accept','deny all','deny','alle ablehnen','ablehnen','nur notwendige',
'tout refuser','refuser','rechazar todo','rechazar','rifiuta tutto','rifiuta',
'weigeren','alle weigeren','odrzuc','afvis alle','avvisa alla'];
var ACCEPT=['accept','agree','allow all','allow','consent','ok','got it','understood'];
function visible(el){if(!el||el.disabled)return false;var r=el.getBoundingClientRect();
return r.width>0&&r.height>0&&getComputedStyle(el).visibility!=='hidden';}
function tryClick(){
for(var s of KNOWN){var el;try{el=document.querySelector(s);}catch(e){continue;}
if(visible(el)){el.click();return true;}}
var btns=document.querySelectorAll('button,[role="button"],a,input[type="button"],input[type="submit"]');
for(var b of btns){var text=(b.innerText||b.value||b.getAttribute('aria-label')||'')
.trim().toLowerCase().replace(/\s+/g,' ');
if(!text||text.length>48)continue;
var essentialOnly=['only essential','essential only','only necessary','necessary only']
.some(function(w){return text.includes(w);});
if(!essentialOnly&&ACCEPT.some(function(w){return text===w||text.startsWith(w+' ');}))continue;
if(!REJECT.some(function(w){return text===w||text.startsWith(w+' ')||text.endsWith(' '+w);}))continue;
var box=b.closest('[id*="cookie" i],[class*="cookie" i],[id*="consent" i],[class*="consent" i],'
+'[id*="gdpr" i],[class*="gdpr" i],[id*="privacy" i],[class*="privacy" i]');
if(box&&visible(b)){b.click();return true;}}
return false;}
var deadline=Date.now()+15000;
function attempt(){if(tryClick())return true;return Date.now()>deadline;}
if(attempt())return;
var obs=new MutationObserver(function(){if(attempt())obs.disconnect();});
var root=document.documentElement;
if(root)obs.observe(root,{childList:true,subtree:true});
document.addEventListener('DOMContentLoaded',function(){if(attempt())obs.disconnect();});
setTimeout(function(){obs.disconnect();},16000);
})();"#
}

fn build_js(css: &str, scriptlets: &[AppliedScriptlet], consent: bool) -> String {
    if css.is_empty() && scriptlets.is_empty() && !consent {
        return String::new();
    }
    let mut js = String::from(
        "(function(){if(window.__oxideShieldCosmetic)return;\
         window.__oxideShieldCosmetic=true;\n");
    for sc in scriptlets {
        let frag = scriptlet_js(&sc.name, &sc.args);
        if !frag.is_empty() {
            js.push_str("try{(function(){");
            js.push_str(&frag);
            js.push_str("})();}catch(e){}\n");
        }
    }
    if !css.is_empty() {
        js.push_str(&format!(
            "var css={};var apply=function(){{try{{var sheet=new CSSStyleSheet();\
             sheet.replaceSync(css);document.adoptedStyleSheets=\
             document.adoptedStyleSheets.concat(sheet);return;}}catch(e){{}}\
             try{{var st=document.createElement('style');st.id='oxide-shield-cosmetic';\
             st.textContent=css;(document.head||document.documentElement).appendChild(st);\
             }}catch(e){{}}}};\
             if(document.documentElement)apply();\
             else document.addEventListener('DOMContentLoaded',apply);\n",
            js_str(css)));
    }
    js.push_str("})();\n");
    if consent {
        js.push_str(cookie_consent_reject_js());
        js.push('\n');
    }
    js
}

#[cfg(test)]
mod tests {
    use super::*;

    const LIST: &str = "\
! comment
[Adblock Plus 2.0]
||ads.example.com^
##.generic-ad
###generic-id
example.com##.site-ad
sub.example.com,other.org##.multi-ad
~allowed.example.com##.everywhere-but
example.com#@#.generic-ad
#@#.never-hide
##.never-hide
google.*##.entity-ad
*.example.net##.wild-ad
example.com##.ad:has-text(Sponsored)
example.com##.ad:style(display:none)
example.com#$#.ad{color:red}
example.com#%#alert(1)
example.com##.evil{}body{display:block}
example.com##.bad:made-up-pseudo
example.com##div[data-x=\"a:b\"] > .ok:not(.keep)
example.com##+js(set, adblockDetected, false)
example.com##+js(aeld, click, trackAd)
example.com##+js(trusted-set-cookie, session, abc)
example.com##+js(rpnt, script, /ad/, replacement)
example.com##+js(set, __proto__.polluted, true)
other.org##+js(nowebrtc)
example.com#@#+js(aeld, click, trackAd)
";

    fn opts() -> InjectionOptions {
        InjectionOptions { cookie_consent_auto_reject: false, ..Default::default() }
    }

    #[test]
    fn extraction_counts_and_shapes() {
        let p = parse_cosmetic_list(LIST);
        assert_eq!(p.stats.cosmetic_rules, 9, "{:?}", p.stats);
        assert_eq!(p.stats.generic_rules, 3);
        assert_eq!(p.stats.domain_rules, 6);
        assert_eq!(p.stats.exceptions, 2);
        assert_eq!(p.stats.scriptlet_rules, 6);
        assert_eq!(p.stats.supported_scriptlets, 3);
        assert_eq!(p.stats.unsupported_scriptlets, 3,
            "trusted-*, rpnt and __proto__ set are never supported");
        assert_eq!(p.stats.skipped_procedural, 2);
        assert_eq!(p.stats.skipped_unsupported_syntax, 2);
        assert_eq!(p.stats.skipped_invalid, 2, "CSS break-out + unknown pseudo");
        let site = p.rules.iter().find(|r| r.selector == ".site-ad").unwrap();
        assert_eq!(site.domains, ["example.com"]);
        let neg = p.rules.iter().find(|r| r.selector == ".everywhere-but").unwrap();
        assert_eq!(neg.negated_domains, ["allowed.example.com"]);
        assert!(p.scriptlets.iter().all(|s| s.supported
            == is_supported_scriptlet(&s.name, &s.args)));
    }

    #[test]
    fn injection_domain_generic_and_exceptions() {
        let f = CosmeticFilters::from_lists([LIST]);
        let inj = f.injection_for_url("https://www.example.com/page", &opts());
        assert!(inj.selectors.contains(&".site-ad".to_string()));
        assert!(inj.selectors.contains(&"#generic-id".to_string()));
        assert!(inj.selectors.contains(&".everywhere-but".to_string()));
        assert!(!inj.selectors.contains(&".generic-ad".to_string()),
            "example.com#@#.generic-ad unhides it here");
        assert!(!inj.selectors.contains(&".never-hide".to_string()),
            "generic exception removes it everywhere");
        assert!(!inj.selectors.contains(&".multi-ad".to_string()));
        assert!(inj.css.contains(".site-ad"));
        assert!(inj.css.contains("{display:none!important;}"));
        // set scriptlet applied; aeld removed by its exception;
        // trusted/rpnt/proto never emitted.
        assert_eq!(inj.scriptlets.len(), 1);
        assert_eq!(inj.scriptlets[0].name, "set");
        assert!(inj.js.contains("adblockDetected"));
        assert!(!inj.js.contains("trackAd"));
        assert!(!inj.js.contains("trusted"));
        assert!(!inj.js.contains("polluted"));
        assert!(!inj.js.contains("alert(1)"));

        let other = f.injection_for_url("https://other.org/", &opts());
        assert!(other.selectors.contains(&".multi-ad".to_string()));
        assert!(other.selectors.contains(&".generic-ad".to_string()),
            "exception was example.com-only");
        assert_eq!(other.scriptlets.len(), 1);
        assert_eq!(other.scriptlets[0].name, "nowebrtc");

        // Negated domain, entity wildcard, subdomain wildcard.
        let allowed = f.injection_for_url("https://allowed.example.com/", &opts());
        assert!(!allowed.selectors.contains(&".everywhere-but".to_string()));
        let g = f.injection_for_url("https://www.google.co.uk/", &opts());
        assert!(g.selectors.contains(&".entity-ad".to_string()), "{:?}", g.selectors);
        let w = f.injection_for_url("https://a.b.example.net/", &opts());
        assert!(w.selectors.contains(&".wild-ad".to_string()));
        // No generic when opted out; non-web URLs get nothing.
        let no_generic = f.injection_for_url("https://example.com/",
            &InjectionOptions { include_generic: false, ..opts() });
        assert!(!no_generic.selectors.contains(&"#generic-id".to_string()));
        assert!(no_generic.selectors.contains(&".site-ad".to_string()));
        assert!(f.injection_for_url("about:blank", &opts()).is_empty());
        assert!(f.injection_for_url("file:///etc/passwd", &opts()).is_empty());
    }

    #[test]
    fn token_injection_keeps_only_matching_generic() {
        let f = CosmeticFilters::from_lists([LIST,
            "##.unused-banner\n##div[data-ad-slot]\n##.generic-id-cls\n"]);
        let inj = f.injection_for_url_with_tokens(
            "https://example.com/", &["generic-ad", "unrelated"], &["generic-id"],
            &opts());
        assert!(inj.selectors.contains(&"#generic-id".to_string()));
        assert!(inj.selectors.contains(&"div[data-ad-slot]".to_string()),
            "token-less generic always included");
        assert!(inj.selectors.contains(&".site-ad".to_string()),
            "domain rules ignore tokens");
        assert!(!inj.selectors.contains(&".unused-banner".to_string()));
        assert!(!inj.selectors.contains(&".generic-id-cls".to_string()));
    }

    #[test]
    fn selected_lists_skip_disabled_entirely() {
        let f = CosmeticFilters::from_selected_lists(
            [("easylist.txt", LIST), ("fanboy_annoyance.txt", "##.annoyance\n")],
            |id| id != "fanboy_annoyance.txt");
        let inj = f.injection_for_url("https://example.com/", &opts());
        assert!(!inj.selectors.contains(&".annoyance".to_string()));
        assert_eq!(f.stats().lists, 1);
    }

    #[test]
    fn scriptlet_arg_parsing_is_safe() {
        // Escaped comma, quoted arg, regex arg (parsed, unsupported).
        let p = parse_cosmetic_list(
            "example.com##+js(set-local-storage-item, key, 'a,b')\n\
             example.com##+js(no-fetch-if, /ads/)\n\
             example.com##+js(set, foo.bar, noopFunc)\n\
             example.com##+js(set, foo, evilCode())\n\
             example.com##+js(unknown-thing, x)\n");
        assert_eq!(p.scriptlets[0].args, ["key", "a,b"]);
        assert!(p.scriptlets[0].supported);
        assert!(!p.scriptlets[1].supported, "regex needle rejected");
        assert!(p.scriptlets[2].supported);
        assert!(!p.scriptlets[3].supported, "arbitrary value rejected");
        assert!(!p.scriptlets[4].supported);
        // Generated JS escapes args; no raw list JS anywhere.
        let f = CosmeticFilters::from_lists([
            "example.com##+js(set-local-storage-item, k, '</script><script>alert(1)')\n"]);
        let inj = f.injection_for_url("https://example.com/", &opts());
        assert!(!inj.js.contains("</script>"), "{}", inj.js);
        assert!(inj.js.contains("\\u003c/script>"));
    }

    #[test]
    fn cookie_consent_reject_is_opt_in_and_reject_only() {
        let f = CosmeticFilters::empty();
        let on = f.injection_for_url("https://example.com/",
            &InjectionOptions::default());
        assert!(on.cookie_consent_reject);
        assert!(on.js.contains("onetrust-reject-all-handler"));
        assert!(on.js.contains("reject all"));
        assert!(!on.is_empty());
        let off = f.injection_for_url("https://example.com/", &opts());
        assert!(!off.cookie_consent_reject && off.js.is_empty() && off.is_empty());
        // Cosmetic off + consent on still rejects; both off = empty.
        let f2 = CosmeticFilters::from_lists([LIST]);
        let consent_only = f2.injection_for_url("https://example.com/",
            &InjectionOptions { cosmetic: false, ..Default::default() });
        assert!(consent_only.selectors.is_empty());
        assert!(consent_only.scriptlets.is_empty());
        assert!(consent_only.cookie_consent_reject);
    }

    #[test]
    fn selector_safety_and_host_parsing() {
        assert!(is_safe_cosmetic_selector(".ad > div:not(.keep)"));
        assert!(is_safe_cosmetic_selector("div[class*=\"ad-\"]:has(> img)"));
        assert!(!is_safe_cosmetic_selector(".ad{display:none}"));
        assert!(!is_safe_cosmetic_selector(".ad:has-text(x)"));
        assert!(!is_safe_cosmetic_selector(".ad[unclosed"));
        assert!(!is_safe_cosmetic_selector(""));
        assert_eq!(host_of_url("https://User@WWW.Example.COM:8443/p?q=1").as_deref(),
                   Some("www.example.com"));
        assert_eq!(host_of_url("http://127.0.0.1:8080/x").as_deref(),
                   Some("127.0.0.1"));
        assert_eq!(host_of_url("chrome://settings"), None);
        assert!(domains_match(&["example.com".into()], &[], "a.example.com"));
        assert!(!domains_match(&["example.com".into()], &[], "badexample.com"));
        assert!(domains_match(&[], &["x.example.com".into()], "example.com"));
        assert!(!domains_match(&[], &["x.example.com".into()], "x.example.com"));
    }

    #[test]
    fn css_chunking_bounds_invalid_selector_blast_radius() {
        let sels: Vec<String> = (0..70).map(|i| format!(".ad-{i}")).collect();
        let css = selectors_to_css(&sels);
        assert_eq!(css.matches("{display:none!important;}").count(), 3);
        assert_eq!(selectors_to_css(&[]), "");
    }
}
