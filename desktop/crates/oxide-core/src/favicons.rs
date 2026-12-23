//! Favicon support for the shell: candidate selection, `/favicon.ico`
//! fallback, a bounded on-disk cache of icon data URIs, and extension
//! icon extraction (unpacked directory or CRX bytes).
//!
//! Everything here is local and deterministic: no fetching happens in
//! core. The shell collects candidate URLs from the page (already
//! resolved to absolute URLs), asks [`pick_favicon_url`] which one to
//! fetch, downloads it under [`MAX_FAVICON_BYTES`], converts the bytes
//! with [`data_uri_from_bytes`], and stores the result in
//! [`FaviconCache`] keyed by host.
//!
//! Privacy: `.onion` hosts never get a fallback URL and are refused by
//! the cache, so Tor browsing cannot leak a host/icon pair to disk
//! through this layer. Private/Tor callers must additionally not write
//! the cache at all (the usual core rule); this is defence in depth.

use crate::error::Result;
use crate::extensions::{crx_manifest_json, crx_zip_offset, zip_extract_entry};
use crate::persist::{load_json, save_json};
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;
use std::path::Path;

/// Largest icon payload accepted from the network / an extension.
/// Anything bigger is not a favicon, it is a photo.
pub const MAX_FAVICON_BYTES: usize = 256 * 1024;
/// Most hosts kept in the on-disk cache; oldest entries are pruned.
pub const MAX_CACHED_FAVICONS: usize = 300;
/// How long a cached icon is served before the shell should refetch.
pub const FAVICON_TTL_MS: i64 = 30 * 24 * 60 * 60 * 1000;

// ------------------------------------------------------------ base64

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// Standard base64 with `=` padding (RFC 4648). Hand-rolled: the core
/// has no base64 dependency and this is the only place it is needed.
pub fn base64_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
        let n = ((b[0] as u32) << 16) | ((b[1] as u32) << 8) | b[2] as u32;
        out.push(B64[(n >> 18) as usize & 63] as char);
        out.push(B64[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 { B64[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if chunk.len() > 2 { B64[n as usize & 63] as char } else { '=' });
    }
    out
}

// ------------------------------------------------------------ sniffing

/// Identify an image by magic bytes (never by a claimed content
/// type). Returns the MIME type for PNG/JPEG/GIF/WebP/ICO/SVG.
pub fn sniff_image_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A]) {
        return Some("image/png");
    }
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Some("image/jpeg");
    }
    if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        return Some("image/gif");
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return Some("image/webp");
    }
    // ICO (00 00 01 00); the CUR variant (00 00 02 00) is not an icon.
    if bytes.starts_with(&[0x00, 0x00, 0x01, 0x00]) {
        return Some("image/x-icon");
    }
    if is_svg(bytes) {
        return Some("image/svg+xml");
    }
    None
}

/// SVG is text: optional BOM + whitespace, then `<?xml` or `<svg`,
/// and an `<svg` element must actually appear (an XML error page or
/// RSS feed served as a favicon is not an icon).
fn is_svg(bytes: &[u8]) -> bool {
    let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    let start = bytes.iter().position(|b| !b.is_ascii_whitespace()).unwrap_or(bytes.len());
    let head = &bytes[start..];
    let starts_ok = starts_with_ascii_ci(head, b"<?xml") || starts_with_ascii_ci(head, b"<svg");
    starts_ok && contains_ascii_ci(bytes, b"<svg")
}

fn starts_with_ascii_ci(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.len() >= needle.len() && haystack[..needle.len()].eq_ignore_ascii_case(needle)
}

fn contains_ascii_ci(haystack: &[u8], needle: &[u8]) -> bool {
    haystack
        .windows(needle.len())
        .any(|w| w.eq_ignore_ascii_case(needle))
}

/// `data:<mime>;base64,...` for icon bytes, or `None` when the
/// payload is empty, over [`MAX_FAVICON_BYTES`], or not a recognised
/// image. This is the only way network/extension bytes should enter
/// the cache or the UI.
pub fn data_uri_from_bytes(bytes: &[u8]) -> Option<String> {
    if bytes.is_empty() || bytes.len() > MAX_FAVICON_BYTES {
        return None;
    }
    let mime = sniff_image_mime(bytes)?;
    Some(format!("data:{mime};base64,{}", base64_encode(bytes)))
}

const ICON_MIMES: [&str; 6] = [
    "image/png",
    "image/jpeg",
    "image/gif",
    "image/webp",
    "image/svg+xml",
    "image/x-icon",
];

/// Validate a `data:image/...;base64,...` icon URI: allowlisted MIME,
/// strict base64 alphabet with padding only at the end, and a decoded
/// size of at most 512 KiB (looser than [`MAX_FAVICON_BYTES`] so a
/// cache written by a future build with a higher cap still loads).
pub fn is_valid_icon_data_uri(s: &str) -> bool {
    let Some(payload) = icon_data_uri_payload(s) else { return false };
    if payload.is_empty() || payload.len() % 4 == 1 {
        return false;
    }
    let padding = payload.bytes().rev().take_while(|&b| b == b'=').count();
    if padding > 2 {
        return false;
    }
    let body = &payload[..payload.len() - padding];
    if !body.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'+' || b == b'/') {
        return false;
    }
    // Approximate decoded size; exactness does not matter for a cap.
    payload.len() / 4 * 3 <= 512 * 1024
}

/// Payload of a `data:<icon-mime>;base64,` URI (scheme/MIME matched
/// case-insensitively, per RFC 2397), else `None`.
fn icon_data_uri_payload(s: &str) -> Option<&str> {
    let (meta, payload) = s.split_once(',')?;
    let meta_lc = meta.to_ascii_lowercase();
    let mime = meta_lc.strip_prefix("data:")?.strip_suffix(";base64")?;
    ICON_MIMES.contains(&mime).then_some(payload)
}

fn icon_data_uri_mime(s: &str) -> Option<&'static str> {
    let (meta, _) = s.split_once(',')?;
    let meta_lc = meta.to_ascii_lowercase();
    let mime = meta_lc.strip_prefix("data:")?.strip_suffix(";base64")?;
    ICON_MIMES.iter().copied().find(|m| *m == mime)
}

// ------------------------------------------------------------ picking

/// Choose the best favicon candidate for `page_url`.
///
/// Candidates must already be absolute: `http(s)://...` URLs, or a
/// small `data:image/...;base64,...` URI. Everything else
/// (`javascript:`, `file:`, `chrome:`, `about:`, `blob:`, relative
/// paths, protocol-relative URLs, URLs with userinfo) is rejected.
///
/// Scoring, highest wins, earliest candidate breaks ties (so the
/// result is deterministic for a given input list):
/// format first (png/svg/webp > ico > jpg/gif, unknown extension in
/// between), then size hints in the URL path/query (32/48/64/128/
/// 180/192, with 16 worth only a little), an `apple-touch-icon`
/// name bonus, a same-host bonus, and a small https bonus. The
/// bonuses are scaled so they never overturn the format ranking.
pub fn pick_favicon_url(urls: &[String], page_url: &str) -> Option<String> {
    let page_host = crate::url_util::host_of(page_url);
    let mut best: Option<(i64, &str)> = None;
    for raw in urls {
        let url = raw.trim();
        let Some(score) = score_candidate(url, page_host.as_deref()) else { continue };
        if best.is_none_or(|(s, _)| score > s) {
            best = Some((score, url));
        }
    }
    best.map(|(_, u)| u.to_string())
}

fn score_candidate(url: &str, page_host: Option<&str>) -> Option<i64> {
    if url.is_empty() || url.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return None;
    }
    if let Some(mime) = icon_data_uri_mime(url) {
        // Inline icon: only when genuinely small.
        if !is_valid_icon_data_uri(url) {
            return None;
        }
        let payload_len = url.split_once(',').map(|(_, p)| p.len()).unwrap_or(0);
        if payload_len / 4 * 3 > MAX_FAVICON_BYTES {
            return None;
        }
        return Some(format_score(mime));
    }
    let (scheme, rest) = url.split_once("://")?;
    let scheme = scheme.to_ascii_lowercase();
    if scheme != "http" && scheme != "https" {
        return None;
    }
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    // Userinfo in an icon URL is a credential leak / phishing shape.
    if authority.is_empty() || authority.contains('@') {
        return None;
    }
    let host = crate::url_util::host_of(url)?;
    let path_query = &rest[authority.len()..];
    let path = path_query.split(['?', '#']).next().unwrap_or("");
    let ext = path
        .rsplit('/')
        .next()
        .and_then(|seg| seg.rsplit_once('.'))
        .map(|(_, e)| e.to_ascii_lowercase())
        .unwrap_or_default();
    let mut score = match ext.as_str() {
        "png" | "svg" | "webp" => 100,
        "ico" => 60,
        "jpg" | "jpeg" | "gif" => 30,
        _ => 45,
    };
    score += size_hint_bonus(path_query);
    let lower = url.to_ascii_lowercase();
    if lower.contains("apple-touch-icon") {
        score += 15;
    }
    if page_host.is_some_and(|h| h == host) {
        score += 10;
    }
    if scheme == "https" {
        score += 4;
    }
    Some(score)
}

fn format_score(mime: &str) -> i64 {
    match mime {
        "image/png" | "image/svg+xml" | "image/webp" => 100,
        "image/x-icon" => 60,
        _ => 30, // jpeg / gif
    }
}

/// Best size hint among the digit runs in path+query (`-32x32`,
/// `icon-180.png`, `?size=64`, `/192/`...). Max, not sum, so
/// `16x16` does not double-count. The authority is excluded by the
/// caller, so a port number is never mistaken for a size.
fn size_hint_bonus(path_query: &str) -> i64 {
    let mut best = 0;
    let mut run: u32 = 0;
    let mut in_run = false;
    for b in path_query.bytes().chain(std::iter::once(b'/')) {
        if b.is_ascii_digit() {
            run = run.saturating_mul(10).saturating_add((b - b'0') as u32);
            in_run = true;
        } else if in_run {
            best = best.max(match run {
                16 => 2,
                32 => 12,
                48 => 16,
                64 => 20,
                128 => 24,
                180 => 28,
                192 => 26,
                _ => 0,
            });
            run = 0;
            in_run = false;
        }
    }
    best
}

/// `scheme://host[:port]/favicon.ico` for an http(s) page, for when
/// the page declares no icon. Userinfo is stripped (never leaked
/// into a fetch or a cache key), scheme/host are lowercased, and
/// `.onion` hosts return `None` (Tor privacy: no clearnet-style
/// probing, nothing to persist). `localhost` and LAN hosts are fine.
pub fn fallback_favicon_url(page_url: &str) -> Option<String> {
    let url = page_url.trim();
    if url.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return None;
    }
    let (scheme, rest) = url.split_once("://")?;
    let scheme = scheme.to_ascii_lowercase();
    if scheme != "http" && scheme != "https" {
        return None;
    }
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let hostport = authority.rsplit('@').next().unwrap_or("");
    let (host_display, host_key) = split_host_port(hostport)?;
    if host_key == "onion" || host_key.ends_with(".onion") {
        return None;
    }
    Some(format!("{scheme}://{host_display}/favicon.ico"))
}

/// Validate `host[:port]` / `[ipv6][:port]`; returns the display form
/// (lowercased, IPv6 brackets kept, port kept) and the bare host.
fn split_host_port(hostport: &str) -> Option<(String, String)> {
    let (host, port) = if let Some(rest) = hostport.strip_prefix('[') {
        let (host, tail) = rest.split_once(']')?;
        let port = match tail {
            "" => None,
            _ => Some(valid_port(tail.strip_prefix(':')?)?),
        };
        // Bracketed form must really be an IPv6 literal.
        host.parse::<std::net::Ipv6Addr>().ok()?;
        (host.to_ascii_lowercase(), port)
    } else {
        match hostport.rsplit_once(':') {
            Some((h, p)) if !h.is_empty() => (h.to_ascii_lowercase(), Some(valid_port(p)?)),
            _ => (hostport.to_ascii_lowercase(), None),
        }
    };
    let host = host.strip_suffix('.').unwrap_or(&host).to_string();
    if !is_valid_cache_host(&host) {
        return None;
    }
    let display = if host.contains(':') {
        format!("[{host}]")
    } else {
        host.clone()
    };
    let display = match port {
        Some(p) => format!("{display}:{p}"),
        None => display,
    };
    Some((display, host))
}

fn valid_port(s: &str) -> Option<u16> {
    if s.is_empty() || s.len() > 5 || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    match s.parse::<u32>() {
        Ok(p) if (1..=65535).contains(&p) => Some(p as u16),
        _ => None,
    }
}

// ------------------------------------------------------------ cache

/// Bounded host -> icon data URI cache with a TTL. Keys are bare
/// lowercased hosts (no scheme, port, or path); `.onion` hosts are
/// refused so Tor sites never reach disk through here.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct FaviconCache {
    entries: BTreeMap<String, (String, i64)>,
}

impl FaviconCache {
    pub fn new() -> Self {
        Self::default()
    }

    /// Cached icon for `host`, or `None` when absent or older than
    /// [`FAVICON_TTL_MS`]. Expired entries stay until pruned/replaced
    /// (this is a read; it never mutates).
    pub fn get(&self, host: &str, now_ms: i64) -> Option<&str> {
        let key = normalize_host(host)?;
        let (icon, ts) = self.entries.get(&key)?;
        (now_ms.saturating_sub(*ts) <= FAVICON_TTL_MS).then_some(icon.as_str())
    }

    /// Insert/replace an icon. Returns `false` (storing nothing) for
    /// an invalid host, a `.onion` host, or a URI that is not a valid
    /// icon data URI. Over [`MAX_CACHED_FAVICONS`], the oldest
    /// entries (smallest timestamp, then smallest host) are pruned.
    pub fn insert(&mut self, host: &str, data_uri: &str, now_ms: i64) -> bool {
        let Some(key) = normalize_host(host) else { return false };
        if key == "onion" || key.ends_with(".onion") {
            return false;
        }
        if !is_valid_icon_data_uri(data_uri) {
            return false;
        }
        self.entries.insert(key, (data_uri.to_string(), now_ms));
        while self.entries.len() > MAX_CACHED_FAVICONS {
            let oldest = self
                .entries
                .iter()
                .min_by(|(ha, (_, ta)), (hb, (_, tb))| ta.cmp(tb).then_with(|| ha.cmp(hb)))
                .map(|(h, _)| h.clone());
            match oldest {
                Some(h) => {
                    self.entries.remove(&h);
                }
                None => break,
            }
        }
        true
    }

    pub fn remove(&mut self, host: &str) -> bool {
        match normalize_host(host) {
            Some(key) => self.entries.remove(&key).is_some(),
            None => false,
        }
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// `(host, icon_data_uri, inserted_ms)` in host order.
    pub fn iter(&self) -> impl Iterator<Item = (&str, &str, i64)> + '_ {
        self.entries.iter().map(|(h, (icon, ts))| (h.as_str(), icon.as_str(), *ts))
    }

    /// `{"host": {"icon": "<data uri>", "ts": <ms>}, ...}`
    pub fn to_json(&self) -> Value {
        let mut map = Map::new();
        for (host, (icon, ts)) in &self.entries {
            map.insert(host.clone(), json!({ "icon": icon, "ts": ts }));
        }
        Value::Object(map)
    }

    /// Tolerant load: invalid hosts/URIs/timestamps are skipped, the
    /// cap is enforced keeping the newest entries.
    pub fn from_json(v: &Value) -> Self {
        let mut out = FaviconCache::new();
        if let Some(map) = v.as_object() {
            for (host, entry) in map {
                let (Some(icon), Some(ts)) = (
                    entry.get("icon").and_then(Value::as_str),
                    entry.get("ts").and_then(Value::as_i64),
                ) else {
                    continue;
                };
                if ts >= 0 {
                    out.insert(host, icon, ts);
                }
            }
        }
        out
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        save_json(path, &self.to_json())
    }

    /// Missing/corrupt file loads as an empty cache (see
    /// [`crate::persist::load_json`] quarantine behaviour).
    pub fn load(path: &Path) -> Result<Self> {
        Ok(Self::from_json(&load_json(path)?.data))
    }
}

/// Trim, lowercase, strip one trailing dot, then validate the shape:
/// DNS labels / `localhost` / IP literal, no scheme, slash, port,
/// userinfo, or whitespace. An IPv6 literal (with colons, no
/// brackets, as `url_util::host_of` returns) is accepted as-is.
fn normalize_host(host: &str) -> Option<String> {
    let host = host.trim().to_ascii_lowercase();
    let host = host.strip_suffix('.').unwrap_or(&host).to_string();
    is_valid_cache_host(&host).then_some(host)
}

fn is_valid_cache_host(host: &str) -> bool {
    if host.is_empty() || host.len() > 253 {
        return false;
    }
    if host.contains(':') {
        return host.parse::<std::net::Ipv6Addr>().is_ok();
    }
    host.split('.').all(|label| {
        !label.is_empty()
            && label.len() <= 63
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    })
}

// ------------------------------------------------- extension icons

/// Best icon path declared by an extension `manifest.json`, as a
/// safe relative path (first of [`manifest_icon_paths`]).
pub fn manifest_icon_path(manifest_json: &str) -> Option<String> {
    manifest_icon_paths(manifest_json).into_iter().next()
}

/// Every usable icon path declared by a manifest, best first:
/// top-level `icons` map, then `action` / `browser_action` /
/// `page_action` `default_icon` (string or size map), then the
/// legacy top-level `default_icon`. Within a size map the largest
/// size <= 128 comes first, then the rest descending from 128, then
/// sizes above 128 ascending — so a missing/corrupt 128px file
/// falls back to 48/32/16 instead of a letter tile (the old code
/// tried exactly one path, which is why installed extensions with
/// a partial icon set showed no icon at all).
pub fn manifest_icon_paths(manifest_json: &str) -> Vec<String> {
    let Ok(v) = serde_json::from_str::<Value>(manifest_json) else {
        return Vec::new();
    };
    let mut out: Vec<String> = Vec::new();
    let push = |path: String, out: &mut Vec<String>| {
        if !out.contains(&path) {
            out.push(path);
        }
    };
    for path in icon_map_paths(v.get("icons")) {
        push(path, &mut out);
    }
    for key in ["action", "browser_action", "page_action"] {
        let Some(default_icon) = v.get(key).and_then(|a| a.get("default_icon")) else {
            continue;
        };
        if let Some(path) = default_icon.as_str().and_then(valid_icon_path) {
            push(path, &mut out);
        }
        for path in icon_map_paths(Some(default_icon)) {
            push(path, &mut out);
        }
    }
    if let Some(path) = v.get("default_icon").and_then(|d| d.as_str())
        .and_then(valid_icon_path)
    {
        push(path, &mut out);
    }
    for path in icon_map_paths(v.get("default_icon")) {
        push(path, &mut out);
    }
    out
}

/// Ordered paths from a `{"16": "icon16.png", "128": "icon128.png"}`
/// map. Keys may be `"128"` or `"128x128"`; unparseable keys and
/// unsafe paths are skipped. Deterministic: preference rank, then
/// path order.
fn icon_map_paths(v: Option<&Value>) -> Vec<String> {
    let Some(map) = v.and_then(|v| v.as_object()) else {
        return Vec::new();
    };
    let mut candidates: Vec<(u32, String)> = Vec::new();
    for (key, value) in map {
        let size_str = key.split(['x', 'X']).next().unwrap_or("");
        let Ok(size) = size_str.trim().parse::<u32>() else { continue };
        if size == 0 {
            continue;
        }
        if let Some(path) = value.as_str().and_then(valid_icon_path) {
            candidates.push((size, path));
        }
    }
    candidates.sort();
    candidates.dedup();
    // Largest <= 128 first, then smaller sizes descending, then
    // larger sizes ascending (still better than no icon).
    let mut ordered: Vec<(u32, String)> = candidates.iter()
        .filter(|(size, _)| *size <= 128).rev().cloned().collect();
    ordered.extend(candidates.iter().filter(|(size, _)| *size > 128).cloned());
    ordered.into_iter().map(|(_, path)| path).collect()
}

/// A manifest-declared icon path is only ever a plain relative path
/// inside the extension. Chromium also accepts a leading `/`
/// (extension-root-relative) and Windows-authored manifests may use
/// `\` separators; both normalise to a plain relative path. `..`,
/// drive/scheme forms and control characters are rejected, `.`
/// components and any query/fragment suffix are dropped.
pub(crate) fn valid_icon_path(path: &str) -> Option<String> {
    let path = path.trim().split(['?', '#']).next().unwrap_or("").trim();
    if path.is_empty() || path.len() > 512 || path.chars().any(|c| c.is_control()) {
        return None;
    }
    let path = path.replace('\\', "/");
    let path = path.trim_start_matches('/');
    if path.is_empty() || has_scheme(path) {
        return None;
    }
    let mut parts: Vec<&str> = Vec::new();
    for part in path.split('/') {
        match part {
            "" | ".." => return None,
            "." => {}
            p => parts.push(p),
        }
    }
    if parts.is_empty() {
        return None;
    }
    Some(parts.join("/"))
}

/// `scheme:` prefix (`https:`, `data:`, `C:` drive letters included).
fn has_scheme(path: &str) -> bool {
    let Some((scheme, _)) = path.split_once(':') else { return false };
    !scheme.is_empty()
        && scheme.chars().next().is_some_and(|c| c.is_ascii_alphabetic())
        && scheme
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "+-.".contains(c))
}

/// Icon data URI for an unpacked extension directory. Every
/// declared candidate is tried in preference order; if the manifest
/// declares none (or all are missing), common icon locations in the
/// extension root / `icons` / `images` / `assets` are probed. Each
/// path is resolved under `dir` with canonicalised containment, so
/// a symlinked icon escaping the extension directory is refused.
pub fn extension_icon_data_uri(dir: &Path, manifest_json: &str) -> Option<String> {
    let base = dir.canonicalize().ok()?;
    let mut candidates = manifest_icon_paths(manifest_json);
    for rel in [
        "icon128.png", "icon-128.png", "icon_128.png", "icon.png",
        "icons/icon128.png", "icons/icon-128.png", "icons/icon_128.png",
        "icons/128.png", "icons/icon.png", "images/icon128.png",
        "images/icon.png", "assets/icon128.png", "assets/icon.png",
        "logo.png", "icons/logo.png",
    ] {
        if !candidates.iter().any(|c| c == rel) {
            candidates.push(rel.to_string());
        }
    }
    for rel in candidates {
        let Ok(file) = base.join(&rel).canonicalize() else { continue };
        if !file.starts_with(&base) || !file.is_file() {
            continue;
        }
        if std::fs::metadata(&file).map(|m| m.len()).unwrap_or(u64::MAX)
            > MAX_FAVICON_BYTES as u64
        {
            continue;
        }
        if let Some(uri) = std::fs::read(&file).ok()
            .and_then(|bytes| data_uri_from_bytes(&bytes))
        {
            return Some(uri);
        }
    }
    None
}

/// Icon data URI straight from CRX bytes (Web Store install prompt
/// and kept Web Store / packed packages). Every declared candidate
/// is tried; entry-name variants (`./` prefix) are accepted.
/// Signature verification stays with Chromium at install time,
/// exactly as for [`crate::extensions::crx_manifest_json`]; the
/// extracted bytes are still sniffed and size-capped.
pub fn crx_icon_data_uri(crx_bytes: &[u8]) -> Option<String> {
    let manifest = crx_manifest_json(crx_bytes).ok()?;
    let offset = crx_zip_offset(crx_bytes).ok()?;
    for rel in manifest_icon_paths(&manifest) {
        for name in [rel.clone(), format!("./{rel}")] {
            if let Ok(raw) = zip_extract_entry(&crx_bytes[offset..], &name) {
                if let Some(uri) = data_uri_from_bytes(&raw) {
                    return Some(uri);
                }
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    const PNG: &[u8] = &[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0];
    const ICO: &[u8] = &[0x00, 0x00, 0x01, 0x00, 1, 0, 16, 16];

    fn png_uri() -> String {
        data_uri_from_bytes(PNG).unwrap()
    }

    #[test]
    fn base64_vectors() {
        assert_eq!(base64_encode(b""), "");
        assert_eq!(base64_encode(b"f"), "Zg==");
        assert_eq!(base64_encode(b"fo"), "Zm8=");
        assert_eq!(base64_encode(b"foo"), "Zm9v");
        assert_eq!(base64_encode(b"foob"), "Zm9vYg==");
        assert_eq!(base64_encode(b"fooba"), "Zm9vYmE=");
        assert_eq!(base64_encode(b"foobar"), "Zm9vYmFy");
        assert_eq!(base64_encode(&[0xFF, 0xFF, 0xFF]), "////");
    }

    #[test]
    fn sniffing_and_data_uri() {
        assert_eq!(sniff_image_mime(PNG), Some("image/png"));
        assert_eq!(sniff_image_mime(&[0xFF, 0xD8, 0xFF, 0xE0]), Some("image/jpeg"));
        assert_eq!(sniff_image_mime(b"GIF89a...."), Some("image/gif"));
        assert_eq!(sniff_image_mime(b"GIF87a...."), Some("image/gif"));
        assert_eq!(sniff_image_mime(b"RIFF\x04\x00\x00\x00WEBP"), Some("image/webp"));
        assert_eq!(sniff_image_mime(ICO), Some("image/x-icon"));
        assert_eq!(sniff_image_mime(&[0x00, 0x00, 0x02, 0x00]), None); // CUR
        assert_eq!(sniff_image_mime(b"<svg xmlns='x'></svg>"), Some("image/svg+xml"));
        assert_eq!(
            sniff_image_mime(b"\xEF\xBB\xBF \n<?xml version=\"1.0\"?><svg></svg>"),
            Some("image/svg+xml")
        );
        // XML that is not SVG, and HTML error pages, are not icons.
        assert_eq!(sniff_image_mime(b"<?xml version=\"1.0\"?><rss></rss>"), None);
        assert_eq!(sniff_image_mime(b"<!DOCTYPE html><html></html>"), None);
        assert_eq!(sniff_image_mime(b""), None);
        assert_eq!(sniff_image_mime(b"plain text"), None);

        let uri = png_uri();
        assert!(uri.starts_with("data:image/png;base64,iVBORw0KGgo"));
        assert!(is_valid_icon_data_uri(&uri));
        assert_eq!(data_uri_from_bytes(b""), None);
        assert_eq!(data_uri_from_bytes(b"not an image"), None);
        let mut big = PNG.to_vec();
        big.resize(MAX_FAVICON_BYTES + 1, 0);
        assert_eq!(data_uri_from_bytes(&big), None);
        big.truncate(MAX_FAVICON_BYTES);
        assert!(data_uri_from_bytes(&big).is_some());
    }

    #[test]
    fn valid_icon_data_uri_rules() {
        assert!(is_valid_icon_data_uri("data:image/png;base64,Zm9v"));
        assert!(is_valid_icon_data_uri("data:image/svg+xml;base64,PHN2Zz4="));
        assert!(is_valid_icon_data_uri("data:image/x-icon;base64,AAABAA=="));
        assert!(!is_valid_icon_data_uri("data:text/html;base64,PHNjcmlwdD4="));
        assert!(!is_valid_icon_data_uri("data:image/png,rawbytes"));
        assert!(!is_valid_icon_data_uri("data:image/png;base64,"));
        assert!(!is_valid_icon_data_uri("data:image/png;base64,Zm9v!"));
        assert!(!is_valid_icon_data_uri("data:image/png;base64,Zm=v"));
        assert!(!is_valid_icon_data_uri("data:image/png;base64,Z")); // len % 4 == 1
        assert!(!is_valid_icon_data_uri("https://example.com/icon.png"));
        let huge = format!("data:image/png;base64,{}", "A".repeat(800_000));
        assert!(!is_valid_icon_data_uri(&huge));
    }

    fn pick(urls: &[&str], page: &str) -> Option<String> {
        pick_favicon_url(&urls.iter().map(|s| s.to_string()).collect::<Vec<_>>(), page)
    }

    #[test]
    fn pick_scoring() {
        let page = "https://example.com/article";
        // Format ranking: png/svg/webp > ico > jpg/gif.
        assert_eq!(
            pick(&["https://example.com/favicon.ico", "https://example.com/icon.png"], page)
                .as_deref(),
            Some("https://example.com/icon.png")
        );
        assert_eq!(
            pick(&["https://example.com/icon.jpg", "https://example.com/favicon.ico"], page)
                .as_deref(),
            Some("https://example.com/favicon.ico")
        );
        assert_eq!(
            pick(&["https://example.com/icon.gif", "https://example.com/icon.webp"], page)
                .as_deref(),
            Some("https://example.com/icon.webp")
        );
        // Size hints: bigger (to a point) wins within a format.
        assert_eq!(
            pick(
                &["https://example.com/icon-16.png", "https://example.com/icon-128.png"],
                page
            )
            .as_deref(),
            Some("https://example.com/icon-128.png")
        );
        assert_eq!(
            pick(
                &["https://example.com/icon.png", "https://example.com/icon-32x32.png"],
                page
            )
            .as_deref(),
            Some("https://example.com/icon-32x32.png")
        );
        // apple-touch-icon and same-host bonuses.
        assert_eq!(
            pick(
                &["https://example.com/icon.png", "https://example.com/apple-touch-icon.png"],
                page
            )
            .as_deref(),
            Some("https://example.com/apple-touch-icon.png")
        );
        assert_eq!(
            pick(&["https://cdn.other.example/icon.png", "https://example.com/icon.png"], page)
                .as_deref(),
            Some("https://example.com/icon.png")
        );
        // https beats http, ties keep the earliest candidate.
        assert_eq!(
            pick(&["http://example.com/icon.png", "https://example.com/icon.png"], page)
                .as_deref(),
            Some("https://example.com/icon.png")
        );
        assert_eq!(
            pick(&["https://example.com/a.png", "https://example.com/b.png"], page).as_deref(),
            Some("https://example.com/a.png")
        );
        // A small inline data URI is a valid candidate.
        let data = png_uri();
        assert_eq!(pick(&[&data], page).as_deref(), Some(data.as_str()));
        assert_eq!(
            pick(&["https://example.com/favicon.ico", &data], page).as_deref(),
            Some(data.as_str())
        );
    }

    #[test]
    fn pick_rejects() {
        let page = "https://example.com/";
        for bad in [
            "javascript:alert(1)",
            "file:///etc/passwd",
            "chrome://favicon/https://example.com",
            "about:blank",
            "blob:https://example.com/1234",
            "/favicon.png",
            "//example.com/favicon.png",
            "https://user:pass@example.com/icon.png",
            "data:text/html;base64,PHNjcmlwdD4=",
            "",
            "   ",
        ] {
            assert_eq!(pick(&[bad], page), None, "{bad:?} must be rejected");
        }
        assert_eq!(pick(&[], page), None);
    }

    #[test]
    fn fallback_urls() {
        assert_eq!(
            fallback_favicon_url("https://example.com/some/page?x=1").as_deref(),
            Some("https://example.com/favicon.ico")
        );
        assert_eq!(
            fallback_favicon_url("http://localhost:3000/app").as_deref(),
            Some("http://localhost:3000/favicon.ico")
        );
        assert_eq!(
            fallback_favicon_url("https://user:secret@Example.COM:8443/a").as_deref(),
            Some("https://example.com:8443/favicon.ico")
        );
        assert_eq!(
            fallback_favicon_url("http://[::1]:8080/").as_deref(),
            Some("http://[::1]:8080/favicon.ico")
        );
        assert_eq!(
            fallback_favicon_url("https://example.com./").as_deref(),
            Some("https://example.com/favicon.ico")
        );
        // Tor / non-http(s) / malformed: no fallback.
        assert_eq!(fallback_favicon_url("http://abcdefghijklmnop.onion/"), None);
        assert_eq!(fallback_favicon_url("https://sub.example.onion/page"), None);
        assert_eq!(fallback_favicon_url("file:///home/user/page.html"), None);
        assert_eq!(fallback_favicon_url("about:blank"), None);
        assert_eq!(fallback_favicon_url("chrome://extensions"), None);
        assert_eq!(fallback_favicon_url("https://example.com:99999/"), None);
        assert_eq!(fallback_favicon_url("https:///path"), None);
        assert_eq!(fallback_favicon_url("not a url"), None);
    }

    #[test]
    fn cache_ttl_and_validation() {
        let mut cache = FaviconCache::new();
        assert!(cache.is_empty());
        assert!(cache.insert("example.com", &png_uri(), 1_000));
        assert_eq!(cache.len(), 1);
        assert_eq!(cache.get("example.com", 1_000), Some(png_uri().as_str()));
        assert_eq!(cache.get("EXAMPLE.com", 1_000), Some(png_uri().as_str()));
        assert_eq!(cache.get("example.com", 1_000 + FAVICON_TTL_MS), Some(png_uri().as_str()));
        assert_eq!(cache.get("example.com", 1_001 + FAVICON_TTL_MS), None);
        assert_eq!(cache.get("other.example", 1_000), None);
        // Replace in place.
        let ico = data_uri_from_bytes(ICO).unwrap();
        assert!(cache.insert("example.com", &ico, 2_000));
        assert_eq!(cache.len(), 1);
        assert_eq!(cache.get("example.com", 2_000), Some(ico.as_str()));
        // Invalid hosts / URIs store nothing.
        for host in ["https://example.com", "example.com/path", "example.com:8080", "", "exa mple.com"] {
            assert!(!cache.insert(host, &png_uri(), 0), "{host:?}");
        }
        assert!(!cache.insert("ok.example", "https://ok.example/icon.png", 0));
        assert!(!cache.insert("ok.example", "data:text/html;base64,PHNjcmlwdD4=", 0));
        // Onion hosts never reach the cache.
        assert!(!cache.insert("abcdefghijklmnop.onion", &png_uri(), 0));
        assert_eq!(cache.len(), 1);
        assert!(cache.remove("example.com"));
        assert!(!cache.remove("example.com"));
        assert!(cache.is_empty());
    }

    #[test]
    fn cache_cap_prunes_oldest() {
        let mut cache = FaviconCache::new();
        for i in 0..(MAX_CACHED_FAVICONS + 5) {
            assert!(cache.insert(&format!("h{i}.example"), &png_uri(), i as i64));
        }
        assert_eq!(cache.len(), MAX_CACHED_FAVICONS);
        assert_eq!(cache.get("h0.example", 400), None);
        assert_eq!(cache.get("h4.example", 400), None);
        assert!(cache.get("h5.example", 400).is_some());
        assert!(cache.get(&format!("h{}.example", MAX_CACHED_FAVICONS + 4), 400).is_some());
        // iter is host-ordered and complete.
        let hosts: Vec<&str> = cache.iter().map(|(h, _, _)| h).collect();
        assert_eq!(hosts.len(), MAX_CACHED_FAVICONS);
        let mut sorted = hosts.clone();
        sorted.sort_unstable();
        assert_eq!(hosts, sorted);
    }

    #[test]
    fn cache_json_and_file_roundtrip() {
        let mut cache = FaviconCache::new();
        cache.insert("example.com", &png_uri(), 123);
        cache.insert("localhost", &data_uri_from_bytes(ICO).unwrap(), 456);
        let json = cache.to_json();
        assert_eq!(json["example.com"]["ts"], 123);
        assert_eq!(FaviconCache::from_json(&json), cache);
        // Tolerant: junk entries skipped, valid ones kept.
        let dirty = json!({
            "good.example": {"icon": png_uri(), "ts": 10},
            "bad-uri.example": {"icon": "https://x.example/i.png", "ts": 10},
            "bad-ts.example": {"icon": png_uri(), "ts": -5},
            "https://scheme.example": {"icon": png_uri(), "ts": 10},
            "onion.onion": {"icon": png_uri(), "ts": 10},
            "not-an-object.example": 42,
        });
        let loaded = FaviconCache::from_json(&dirty);
        assert_eq!(loaded.len(), 1);
        assert!(loaded.get("good.example", 10).is_some());
        assert!(FaviconCache::from_json(&Value::Null).is_empty());

        let dir = std::env::temp_dir().join(format!("oxide-favicon-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("favicons.json");
        assert!(FaviconCache::load(&path).unwrap().is_empty());
        cache.save(&path).unwrap();
        assert_eq!(FaviconCache::load(&path).unwrap(), cache);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn manifest_icon_selection() {
        // Largest <= 128 from the icons map.
        assert_eq!(
            manifest_icon_path(
                r#"{"icons":{"16":"i16.png","48":"i48.png","128":"i128.png","256":"i256.png"}}"#
            )
            .as_deref(),
            Some("i128.png")
        );
        // Only oversized: smallest above 128.
        assert_eq!(
            manifest_icon_path(r#"{"icons":{"512":"i512.png","256":"i256.png"}}"#).as_deref(),
            Some("i256.png")
        );
        // "128x128" keys work too.
        assert_eq!(
            manifest_icon_path(r#"{"icons":{"16x16":"a.png","128x128":"b.png"}}"#).as_deref(),
            Some("b.png")
        );
        // action.default_icon as string and as map.
        assert_eq!(
            manifest_icon_path(r#"{"action":{"default_icon":"icon.png"}}"#).as_deref(),
            Some("icon.png")
        );
        assert_eq!(
            manifest_icon_path(r#"{"action":{"default_icon":{"16":"a16.png","32":"a32.png"}}}"#)
                .as_deref(),
            Some("a32.png")
        );
        // browser_action / page_action fallbacks, icons map wins.
        assert_eq!(
            manifest_icon_path(r#"{"browser_action":{"default_icon":"ba.png"}}"#).as_deref(),
            Some("ba.png")
        );
        assert_eq!(
            manifest_icon_path(r#"{"page_action":{"default_icon":"pa.png"}}"#).as_deref(),
            Some("pa.png")
        );
        assert_eq!(
            manifest_icon_path(
                r#"{"icons":{"32":"top.png"},"action":{"default_icon":"act.png"}}"#
            )
            .as_deref(),
            Some("top.png")
        );
        // Nested relative paths and ./ normalisation.
        assert_eq!(
            manifest_icon_path(r#"{"icons":{"32":"./icons/32.png"}}"#).as_deref(),
            Some("icons/32.png")
        );
        assert_eq!(manifest_icon_path(r#"{"name":"NoIcons"}"#), None);
        assert_eq!(manifest_icon_path("not json"), None);
    }

    #[test]
    fn manifest_icon_traversal_rejected() {
        for bad in [
            "../secret.png",
            "icons/../../secret.png",
            "https://evil.example/icon.png",
            "data:image/png;base64,Zm9v",
            "C:\\icon.png",
            "",
        ] {
            let manifest = json!({ "icons": { "32": bad } }).to_string();
            assert_eq!(manifest_icon_path(&manifest), None, "{bad:?}");
        }
        // Root-relative and Windows-separator paths normalise inside
        // the extension (containment is enforced on read).
        assert_eq!(
            manifest_icon_path(r#"{"icons":{"128":"/icons/128.png"}}"#).as_deref(),
            Some("icons/128.png"));
        assert_eq!(
            manifest_icon_path(&json!({"icons":{"32":r"icons\32.png"}}).to_string())
                .as_deref(),
            Some("icons/32.png"));
        // An unsafe icons entry does not block a safe action icon.
        assert_eq!(
            manifest_icon_path(
                r#"{"icons":{"32":"../evil.png"},"action":{"default_icon":"ok.png"}}"#
            )
            .as_deref(),
            Some("ok.png")
        );
    }

    #[test]
    fn extension_dir_icon() {
        let dir = std::env::temp_dir().join(format!("oxide-ext-icon-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("icons")).unwrap();
        std::fs::write(dir.join("icons/128.png"), PNG).unwrap();
        let manifest = r#"{"icons":{"128":"icons/128.png"}}"#;
        assert_eq!(extension_icon_data_uri(&dir, manifest), Some(png_uri()));
        // Missing 128 falls back to the declared 48, then to a
        // conventional location, instead of a letter tile.
        std::fs::write(dir.join("icons/48.png"), PNG).unwrap();
        assert_eq!(
            extension_icon_data_uri(&dir,
                r#"{"icons":{"128":"icons/missing.png","48":"icons/48.png"}}"#),
            Some(png_uri()));
        assert_eq!(
            extension_icon_data_uri(&dir, r#"{"name":"X"}"#),
            Some(png_uri()), "icons/128.png conventional probe");
        // Candidate order: best first, every size retained.
        assert_eq!(
            manifest_icon_paths(
                r#"{"icons":{"16":"a.png","128":"b.png","256":"c.png","48":"d.png"}}"#),
            vec!["b.png", "d.png", "a.png", "c.png"]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn crx_icon_extraction() {
        let manifest = br#"{"manifest_version":3,"name":"Icony","version":"1.0",
            "icons":{"16":"icons/16.png","128":"icons/128.png"}}"#;
        let zip = make_stored_zip(&[("manifest.json", manifest), ("icons/128.png", PNG)]);
        let mut crx = b"Cr24".to_vec();
        crx.extend_from_slice(&3u32.to_le_bytes());
        crx.extend_from_slice(&4u32.to_le_bytes()); // header len
        crx.extend_from_slice(&[0u8; 4]);
        crx.extend_from_slice(&zip);
        assert_eq!(crx_icon_data_uri(&crx), Some(png_uri()));
        // No icon declared / not a CRX.
        let zip = make_stored_zip(&[(
            "manifest.json",
            br#"{"manifest_version":3,"name":"Plain","version":"1.0"}"#,
        )]);
        let mut crx = b"Cr24".to_vec();
        crx.extend_from_slice(&3u32.to_le_bytes());
        crx.extend_from_slice(&4u32.to_le_bytes());
        crx.extend_from_slice(&[0u8; 4]);
        crx.extend_from_slice(&zip);
        assert_eq!(crx_icon_data_uri(&crx), None);
        assert_eq!(crx_icon_data_uri(b"not a crx at all......"), None);
    }

    /// Stored-entry (method 0) ZIP, same pattern as the helper in
    /// `extensions.rs` tests (its reader ignores CRCs).
    fn make_stored_zip(entries: &[(&str, &[u8])]) -> Vec<u8> {
        let mut out = Vec::new();
        let mut central = Vec::new();
        for (name, data) in entries {
            let local = out.len() as u32;
            out.extend_from_slice(b"PK\x03\x04");
            out.extend_from_slice(&[20, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
            out.extend_from_slice(&0u32.to_le_bytes()); // crc
            out.extend_from_slice(&(data.len() as u32).to_le_bytes());
            out.extend_from_slice(&(data.len() as u32).to_le_bytes());
            out.extend_from_slice(&(name.len() as u16).to_le_bytes());
            out.extend_from_slice(&0u16.to_le_bytes());
            out.extend_from_slice(name.as_bytes());
            out.extend_from_slice(data);
            central.extend_from_slice(b"PK\x01\x02");
            central.extend_from_slice(&[20, 0, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
            central.extend_from_slice(&0u32.to_le_bytes());
            central.extend_from_slice(&(data.len() as u32).to_le_bytes());
            central.extend_from_slice(&(data.len() as u32).to_le_bytes());
            central.extend_from_slice(&(name.len() as u16).to_le_bytes());
            central.extend_from_slice(&[0u8; 12]);
            central.extend_from_slice(&local.to_le_bytes());
            central.extend_from_slice(name.as_bytes());
        }
        let cd_start = out.len() as u32;
        out.extend_from_slice(&central);
        out.extend_from_slice(b"PK\x05\x06");
        out.extend_from_slice(&[0u8; 4]);
        out.extend_from_slice(&(entries.len() as u16).to_le_bytes());
        out.extend_from_slice(&(entries.len() as u16).to_le_bytes());
        out.extend_from_slice(&(central.len() as u32).to_le_bytes());
        out.extend_from_slice(&cd_start.to_le_bytes());
        out.extend_from_slice(&0u16.to_le_bytes());
        out
    }
}
