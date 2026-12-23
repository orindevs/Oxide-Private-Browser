//! URL helpers shared by history/bookmarks/shield/session. Deliberately
//! small: full URL parsing belongs to the engine; here we only need scheme
//! checks, host extraction and a stable per-site key.

/// Schemes that may be written to disk in history/session/bookmarks.
/// Everything else (about:, oxide:, data:, blob:, javascript:, chrome:,
/// view-source:, devtools:) is transient and never persisted.
pub fn is_persistable_url(url: &str) -> bool {
    let u = url.trim();
    let lower = u.get(..16).unwrap_or(u).to_ascii_lowercase();
    (lower.starts_with("http://") || lower.starts_with("https://") || lower.starts_with("file://"))
        && host_of(u).map_or(lower.starts_with("file://"), |h| !h.is_empty())
}

pub fn scheme_of(url: &str) -> Option<&str> {
    let (scheme, _) = url.trim().split_once("://")?;
    if scheme.is_empty() || !scheme.chars().all(|c| c.is_ascii_alphanumeric() || "+-.".contains(c)) {
        return None;
    }
    Some(scheme)
}

/// Host without port/userinfo, lowercased, brackets kept off IPv6 literals.
pub fn host_of(url: &str) -> Option<String> {
    let rest = url.trim().split_once("://")?.1;
    let authority = rest.split(['/', '?', '#']).next()?;
    let authority = authority.rsplit('@').next()?;
    let host = if let Some(stripped) = authority.strip_prefix('[') {
        stripped.split(']').next()?
    } else {
        authority.split(':').next()?
    };
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    if host.is_empty() { None } else { Some(host) }
}

/// Per-site key for Shield prefs/counters: host with a leading `www.`
/// folded away so toggling on www.example.com covers example.com.
pub fn site_key(url: &str) -> Option<String> {
    let host = host_of(url)?;
    Some(host.strip_prefix("www.").unwrap_or(&host).to_string())
}

/// Normalisation for history/bookmark de-duplication: trim, drop fragment,
/// lowercase scheme+host, drop default ports and a lone trailing slash on
/// the root path. Path/query case is preserved (it can be significant).
pub fn normalize_url(url: &str) -> String {
    let u = url.trim();
    let u = u.split('#').next().unwrap_or(u);
    let Some((scheme, rest)) = u.split_once("://") else {
        return u.to_string();
    };
    let scheme = scheme.to_ascii_lowercase();
    let (authority, tail) = match rest.find(['/', '?']) {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, ""),
    };
    let (userinfo, hostport) = match authority.rsplit_once('@') {
        Some((ui, hp)) => (Some(ui), hp),
        None => (None, authority),
    };
    let hostport = hostport.to_ascii_lowercase();
    let hostport = match (scheme.as_str(), hostport.rsplit_once(':')) {
        ("http", Some((h, "80"))) | ("https", Some((h, "443"))) => h.to_string(),
        _ => hostport,
    };
    let tail = if tail == "/" { "" } else { tail };
    match userinfo {
        Some(ui) => format!("{scheme}://{ui}@{hostport}{tail}"),
        None => format!("{scheme}://{hostport}{tail}"),
    }
}

/// Percent-encode a query component (RFC 3986 unreserved set kept).
pub fn percent_encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}


// ------------------------------------------------------- homograph check

/// Writing systems relevant to lookalike-domain detection. Deliberately
/// coarse: the question is only "does this label mix scripts that
/// contain visually confusable letters", not full Unicode script data.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Script {
    Latin,
    Cyrillic,
    Greek,
    Armenian,
    Georgian,
    Hebrew,
    Arabic,
    Han,
    Hiragana,
    Katakana,
    Hangul,
    Other,
}

pub fn script_of(c: char) -> Script {
    match c {
        'a'..='z' | 'A'..='Z' | '\u{00c0}'..='\u{024f}' | '\u{1e00}'..='\u{1eff}' => Script::Latin,
        '\u{0400}'..='\u{04ff}' | '\u{0500}'..='\u{052f}' => Script::Cyrillic,
        '\u{0370}'..='\u{03ff}' | '\u{1f00}'..='\u{1fff}' => Script::Greek,
        '\u{0530}'..='\u{058f}' => Script::Armenian,
        '\u{10a0}'..='\u{10ff}' => Script::Georgian,
        '\u{0590}'..='\u{05ff}' => Script::Hebrew,
        '\u{0600}'..='\u{06ff}' | '\u{0750}'..='\u{077f}' => Script::Arabic,
        '\u{4e00}'..='\u{9fff}' => Script::Han,
        '\u{3040}'..='\u{309f}' => Script::Hiragana,
        '\u{30a0}'..='\u{30ff}' => Script::Katakana,
        '\u{ac00}'..='\u{d7af}' => Script::Hangul,
        _ => Script::Other,
    }
}

/// Letters from other scripts that render (near-)identical to a Latin
/// letter — the classic phishing alphabet. Maps to the Latin lookalike.
fn confusable_latin(c: char) -> Option<char> {
    Some(match c {
        // Cyrillic
        'а' => 'a', 'е' => 'e', 'о' => 'o', 'р' => 'p', 'с' => 'c',
        'у' => 'y', 'х' => 'x', 'і' => 'i', 'ј' => 'j', 'ѕ' => 's',
        'һ' => 'h', 'ԁ' => 'd', 'ԝ' => 'w', 'ԛ' => 'q',
        'А' => 'A', 'В' => 'B', 'Е' => 'E', 'К' => 'K', 'М' => 'M',
        'Н' => 'H', 'О' => 'O', 'Р' => 'P', 'С' => 'C', 'Т' => 'T',
        'Х' => 'X', 'І' => 'I', 'Ј' => 'J', 'Ѕ' => 'S',
        // Greek
        'α' => 'a', 'ο' => 'o', 'ρ' => 'p', 'τ' => 't', 'υ' => 'u',
        'χ' => 'x', 'ι' => 'i', 'κ' => 'k', 'ν' => 'v', 'ω' => 'w',
        'Α' => 'A', 'Β' => 'B', 'Ε' => 'E', 'Η' => 'H', 'Ι' => 'I',
        'Κ' => 'K', 'Μ' => 'M', 'Ν' => 'N', 'Ο' => 'O', 'Ρ' => 'P',
        'Τ' => 'T', 'Χ' => 'X', 'Ζ' => 'Z',
        // Armenian / others
        'ո' => 'n', 'ս' => 'u', 'ց' => 'g',
        _ => return None,
    })
}

/// ASCII skeleton of a label: confusables folded to Latin, digit
/// lookalikes folded (0->o, 1->l), lowercased. `pаypal` (Cyrillic а)
/// and `paypa1` both skeletonise to a brand-shaped string.
pub fn label_skeleton(label: &str) -> String {
    label
        .chars()
        .map(|c| match c {
            '0' => 'o',
            '1' => 'l',
            _ => confusable_latin(c).unwrap_or(c),
        })
        .collect::<String>()
        .to_ascii_lowercase()
}

/// Brands whose names in a *different* domain are a phishing signal.
/// Small and conservative; exact-token matching only.
const LOOKALIKE_BRANDS: &[&str] = &[
    "paypal", "google", "apple", "microsoft", "amazon", "netflix",
    "facebook", "instagram", "whatsapp", "binance", "coinbase",
    "chase", "wellsfargo", "bankofamerica",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HomographReason {
    /// One label mixes two alphabetic scripts (e.g. Latin + Cyrillic).
    MixedScript { label: String, scripts: Vec<Script> },
    /// Label contains letters that look like Latin but are not.
    ConfusableCharacters { label: String, chars: Vec<char> },
    /// `xn--` label that decodes to something suspicious (the decoded
    /// form is what the user would be fooled by).
    Punycode { label: String, decoded: String },
    /// Label skeletonises to a known brand but is not that brand's
    /// own domain.
    BrandLookalike { label: String, brand: &'static str },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HostWarning {
    pub host: String,
    pub reasons: Vec<HomographReason>,
}

impl HostWarning {
    pub fn is_suspicious(&self) -> bool {
        !self.reasons.is_empty()
    }
}

fn label_scripts(label: &str) -> Vec<Script> {
    let mut out: Vec<Script> = Vec::new();
    for c in label.chars().filter(|c| c.is_alphabetic()) {
        let s = script_of(c);
        if s != Script::Other && !out.contains(&s) {
            out.push(s);
        }
    }
    out.sort();
    out
}

/// Analyse a host (or URL) for homograph/lookalike signals. Purely
/// local and heuristic: a warning means "show the user the real host",
/// never a hard block — legitimate IDN domains exist, so a single
/// non-Latin script with no confusables does NOT warn. Punycode labels
/// are decoded first and judged on their decoded form.
pub fn analyze_host(host_or_url: &str) -> HostWarning {
    let host = host_of(host_or_url)
        .unwrap_or_else(|| host_or_url.trim().trim_end_matches('.').to_ascii_lowercase());
    let mut reasons = Vec::new();
    let label_count = host.split('.').count();
    for (label_idx, label) in host.split('.').enumerate() {
        if label.is_empty() {
            continue;
        }
        let (effective, puny) = match label.strip_prefix("xn--") {
            Some(rest) => match punycode_decode(rest) {
                Some(decoded) => (decoded, true),
                None => (label.to_string(), false),
            },
            None => (label.to_string(), false),
        };
        let scripts = label_scripts(&effective);
        let confusables: Vec<char> = effective
            .chars()
            .filter(|c| confusable_latin(*c).is_some())
            .collect();
        let mixed = scripts.len() > 1;
        // Han+Hiragana+Katakana legitimately mix in Japanese domains.
        let japanese_mix = scripts.iter().all(|s| {
            matches!(s, Script::Han | Script::Hiragana | Script::Katakana | Script::Latin)
        }) && scripts.iter().any(|s| matches!(s, Script::Hiragana | Script::Katakana));
        if mixed && !japanese_mix {
            reasons.push(HomographReason::MixedScript {
                label: effective.clone(),
                scripts: scripts.clone(),
            });
        }
        if !confusables.is_empty() && (mixed || scripts.len() == 1 && scripts[0] != Script::Latin) {
            // Whole-label confusable (e.g. all-Cyrillic "раураl"-style
            // or a single-script lookalike) only counts when the
            // skeleton is plain ASCII — a real Russian word is not a
            // warning just for being Cyrillic.
            if label_skeleton(&effective).chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
                reasons.push(HomographReason::ConfusableCharacters {
                    label: effective.clone(),
                    chars: confusables.clone(),
                });
            }
        }
        if puny && (mixed && !japanese_mix || !confusables.is_empty()) {
            reasons.push(HomographReason::Punycode {
                label: label.to_string(),
                decoded: effective.clone(),
            });
        }
        // Brand lookalike: skeleton token equals a brand, but this is
        // not the brand's own domain (brand.com / *.brand.com).
        let skeleton = label_skeleton(&effective);
        for brand in LOOKALIKE_BRANDS {
            let own_domain = host == format!("{brand}.com")
                || host.ends_with(&format!(".{brand}.com"));
            if own_domain {
                continue;
            }
            let token_hit = skeleton.split('-').any(|t| t == *brand);
            // The brand as the registrable label under another TLD
            // (paypal.co.uk, apple.org) is plausibly legitimate; the
            // brand buried as a subdomain of a foreign domain
            // (paypal.evil.io) or decorated (paypal-secure) is not.
            let registrable = label_idx + 2 == label_count;
            if token_hit && !(registrable && effective.to_ascii_lowercase() == *brand) {
                reasons.push(HomographReason::BrandLookalike {
                    label: effective.clone(),
                    brand,
                });
            }
        }
    }
    HostWarning { host, reasons }
}

/// RFC 3492 punycode decoding of one label (without the `xn--`
/// prefix). Returns None on malformed input.
pub fn punycode_decode(input: &str) -> Option<String> {
    const BASE: u32 = 36;
    const TMIN: u32 = 1;
    const TMAX: u32 = 26;
    const SKEW: u32 = 38;
    const DAMP: u32 = 700;
    const INITIAL_BIAS: u32 = 72;
    const INITIAL_N: u32 = 128;
    fn adapt(mut delta: u32, num_points: u32, first: bool) -> u32 {
        delta = if first { delta / DAMP } else { delta / 2 };
        delta += delta / num_points;
        let mut k = 0;
        while delta > ((BASE - TMIN) * TMAX) / 2 {
            delta /= BASE - TMIN;
            k += BASE;
        }
        k + (((BASE - TMIN + 1) * delta) / (delta + SKEW))
    }
    fn digit(c: u8) -> Option<u32> {
        match c {
            b'a'..=b'z' => Some(u32::from(c - b'a')),
            b'A'..=b'Z' => Some(u32::from(c - b'A')),
            b'0'..=b'9' => Some(u32::from(c - b'0') + 26),
            _ => None,
        }
    }
    let (basic, rest) = match input.rfind('-') {
        Some(i) => (&input[..i], &input[i + 1..]),
        None => ("", input),
    };
    if !basic.chars().all(|c| c.is_ascii()) {
        return None;
    }
    let mut output: Vec<char> = basic.chars().collect();
    let mut n = INITIAL_N;
    let mut i: u32 = 0;
    let mut bias = INITIAL_BIAS;
    let bytes = rest.as_bytes();
    let mut idx = 0;
    while idx < bytes.len() {
        let oldi = i;
        let mut w: u32 = 1;
        let mut k = BASE;
        loop {
            if idx >= bytes.len() {
                return None;
            }
            let d = digit(bytes[idx])?;
            idx += 1;
            i = i.checked_add(d.checked_mul(w)?)?;
            let t = if k <= bias { TMIN } else if k >= bias + TMAX { TMAX } else { k - bias };
            if d < t {
                break;
            }
            w = w.checked_mul(BASE - t)?;
            k += BASE;
            if k > BASE * 20 {
                return None;
            }
        }
        let out_len = output.len() as u32 + 1;
        bias = adapt(i - oldi, out_len, oldi == 0);
        n = n.checked_add(i / out_len)?;
        i %= out_len;
        let ch = char::from_u32(n)?;
        output.insert(i as usize, ch);
        i += 1;
        if output.len() > 128 {
            return None;
        }
    }
    Some(output.into_iter().collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn persistable_schemes() {
        for ok in ["https://example.com", "http://a.b/c", "file:///home/x.html", "HTTPS://EXAMPLE.COM"] {
            assert!(is_persistable_url(ok), "{ok}");
        }
        for no in ["about:blank", "oxide://newtab", "data:text/html,x", "javascript:alert(1)",
                   "blob:https://example.com/1", "chrome://settings", "", "example.com", "https://"] {
            assert!(!is_persistable_url(no), "{no}");
        }
    }
    #[test]
    fn host_extraction() {
        assert_eq!(host_of("https://User@WWW.Example.COM:8443/p?q=1").as_deref(), Some("www.example.com"));
        assert_eq!(host_of("http://[::1]:8080/").as_deref(), Some("::1"));
        assert_eq!(host_of("https://example.com./").as_deref(), Some("example.com"));
        assert_eq!(host_of("about:blank"), None);
        assert_eq!(site_key("https://www.example.com/x").as_deref(), Some("example.com"));
        assert_eq!(site_key("https://news.example.com/x").as_deref(), Some("news.example.com"));
    }
    #[test]
    fn normalize() {
        assert_eq!(normalize_url(" HTTPS://Example.COM:443/Path#frag "), "https://example.com/Path");
        assert_eq!(normalize_url("http://example.com:80"), "http://example.com");
        assert_eq!(normalize_url("http://example.com:8080/"), "http://example.com:8080");
        assert_eq!(normalize_url("https://example.com/a/"), "https://example.com/a/");
        assert_eq!(normalize_url("https://example.com/?Q=AbC"), "https://example.com/?Q=AbC");
    }
    #[test]
    fn homograph_detection() {
        // Plain domains and legitimate single-script IDN: no warning.
        for ok in ["example.com", "münchen.de", "пример.рф", "日本語.jp",
                   "paypal.com", "www.paypal.com", "docs.google.com"] {
            assert!(!analyze_host(ok).is_suspicious(), "{ok}: {:?}", analyze_host(ok).reasons);
        }
        // Cyrillic а in "pаypal".
        let w = analyze_host("https://p\u{0430}ypal.com/login");
        assert!(w.is_suspicious());
        assert!(w.reasons.iter().any(|r| matches!(r,
            HomographReason::MixedScript { .. } | HomographReason::ConfusableCharacters { .. })));
        assert!(w.reasons.iter().any(|r| matches!(r,
            HomographReason::BrandLookalike { brand: "paypal", .. })));
        // Digit lookalike + hyphenated brand token on a foreign domain.
        assert!(analyze_host("paypa1.com").is_suspicious());
        assert!(analyze_host("paypal-secure.example.com").is_suspicious());
        assert!(analyze_host("login.paypal.evil.io").is_suspicious());
        // Greek omicron in google.
        assert!(analyze_host("g\u{03bf}ogle.com").is_suspicious());
        assert_eq!(label_skeleton("p\u{0430}ypa1"), "paypal");
        assert_eq!(script_of('а'), Script::Cyrillic);
        assert_eq!(script_of('a'), Script::Latin);
    }
    #[test]
    fn punycode_decoding_and_warning() {
        assert_eq!(punycode_decode("mnchen-3ya").as_deref(), Some("münchen"));
        assert_eq!(punycode_decode("n3h").as_deref(), Some("\u{2603}")); // snowman
        assert_eq!(punycode_decode("bcher-kva").as_deref(), Some("bücher"));
        assert_eq!(punycode_decode("!!!"), None);
        // xn--pypal-4ve is pаypal with Cyrillic а.
        let w = analyze_host("xn--pypal-4ve.com");
        assert!(w.is_suspicious(), "{:?}", w.reasons);
        assert!(w.reasons.iter().any(|r| matches!(r, HomographReason::Punycode { .. })));
        // Benign punycode (münchen) does not warn.
        assert!(!analyze_host("xn--mnchen-3ya.de").is_suspicious());
    }
    #[test]
    fn encode() {
        assert_eq!(percent_encode("a b&c/d?e"), "a%20b%26c%2Fd%3Fe");
        assert_eq!(percent_encode("café"), "caf%C3%A9");
        assert_eq!(percent_encode("a-_.~Z9"), "a-_.~Z9");
    }
}
