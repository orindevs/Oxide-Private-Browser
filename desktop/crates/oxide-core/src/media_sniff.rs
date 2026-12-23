//! Media sniffing: spot downloadable / streamable media in the URLs a
//! tab loads, from the URL and (when the shell has it) the response
//! Content-Type. Pure classification — no network, no manifest parsing.
//!
//! Scope limits, deliberately:
//! - No DRM handling: encrypted manifests/segments are never decrypted
//!   or licence-fetched, and nothing here extracts media from a page.
//!   Classification is URL/Content-Type only, so a stream the site
//!   protects will simply fail downstream; the shell must not present
//!   it as downloadable.
//! - No YouTube extraction: youtube.com / youtu.be /
//!   youtube-nocookie.com and the googlevideo.com CDN are excluded
//!   outright (their URLs are signed, segmented and ToS-bound).
//! - Stream segments (`.ts`, `.m4s`, `video/mp2t`, …) are not media
//!   items; only the HLS/DASH manifest that references them is.
//! - `blob:` URLs are session-only: they exist only inside the page
//!   that minted them, so they are classified but never downloadable
//!   or persistable.
//!
//! The shell feeds every response (or `<video>`/`<audio>` source) to
//! [`MediaSniffer::observe`] and calls [`MediaSniffer::clear_tab`] on
//! main-frame navigation and tab close. Nothing here is persisted.

use crate::downloads::filename_from_url;
use crate::url_util::{host_of, normalize_url};
use std::collections::BTreeMap;

/// Per-tab cap; oldest entries are evicted beyond this so a page that
/// loads thousands of media URLs cannot grow the list unboundedly.
pub const MAX_MEDIA_PER_TAB: usize = 200;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaKind {
    Video,
    Audio,
    /// HLS playlist (`.m3u8` / mpegurl Content-Type).
    Hls,
    /// DASH manifest (`.mpd` / dash+xml Content-Type).
    Dash,
    /// `blob:` URL minted by the page.
    Blob,
}

impl MediaKind {
    pub fn as_str(self) -> &'static str {
        match self {
            MediaKind::Video => "video",
            MediaKind::Audio => "audio",
            MediaKind::Hls => "hls",
            MediaKind::Dash => "dash",
            MediaKind::Blob => "blob",
        }
    }
}

/// What the shell may offer for a sniffed item.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaClass {
    /// A single file: offer "Download media" directly.
    Downloadable,
    /// HLS/DASH manifest: a stream, not a file. Offer only via a
    /// stream-capable downloader, never as a plain file download.
    Stream,
    /// `blob:` — usable only from within the live page/tab.
    SessionOnly,
}

impl MediaClass {
    pub fn as_str(self) -> &'static str {
        match self {
            MediaClass::Downloadable => "downloadable",
            MediaClass::Stream => "stream",
            MediaClass::SessionOnly => "session_only",
        }
    }
}

/// Result of classifying one URL (+ optional Content-Type).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaClassification {
    pub kind: MediaKind,
    pub class: MediaClass,
    /// Normalised Content-Type (lowercase, parameters stripped), if given.
    pub content_type: Option<String>,
    /// File extension without the dot, from the URL or Content-Type.
    pub extension: Option<String>,
    /// Last path segment, when it looks like a filename.
    pub filename_hint: Option<String>,
}

impl MediaClassification {
    pub fn is_downloadable(&self) -> bool {
        self.class == MediaClass::Downloadable
    }
}

/// One sniffed item in a tab's list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SniffedMedia {
    /// First-seen URL verbatim (signed query strings are kept: they
    /// are usually required to fetch the file).
    pub url: String,
    pub kind: MediaKind,
    pub class: MediaClass,
    pub content_type: Option<String>,
    pub extension: Option<String>,
    pub filename_hint: Option<String>,
    pub first_seen_ms: i64,
    pub last_seen_ms: i64,
    pub seen_count: u64,
}

impl SniffedMedia {
    pub fn is_downloadable(&self) -> bool {
        self.class == MediaClass::Downloadable
    }
}

const VIDEO_EXTS: &[&str] = &[
    "mp4", "m4v", "webm", "mkv", "mov", "avi", "wmv", "flv", "ogv", "3gp", "3gpp", "mpg", "mpeg",
];
const AUDIO_EXTS: &[&str] = &[
    "mp3", "m4a", "aac", "ogg", "oga", "opus", "wav", "wave", "flac", "wma", "aiff", "aif",
];
/// Segment/fragment extensions: parts of a stream, not standalone media.
const SEGMENT_EXTS: &[&str] = &["ts", "m4s", "cmfv", "cmfa", "m4f", "mts", "m2ts"];
/// Content-Types that say nothing about the payload: fall back to the
/// URL extension. Any other explicit non-media type (text/html,
/// image/*, application/json, …) is trusted and rejects the item.
const GENERIC_CONTENT_TYPES: &[&str] = &[
    "application/octet-stream",
    "binary/octet-stream",
    "application/x-download",
    "application/force-download",
    "text/plain",
];

fn is_youtube_host(host: &str) -> bool {
    const HOSTS: &[&str] = &[
        "youtube.com",
        "youtu.be",
        "youtube-nocookie.com",
        "googlevideo.com",
    ];
    HOSTS.iter().any(|h| host == *h || host.ends_with(&format!(".{h}")))
}

fn normalize_content_type(content_type: Option<&str>) -> Option<String> {
    let ct = content_type?.split(';').next()?.trim().to_ascii_lowercase();
    if ct.is_empty() || !ct.contains('/') {
        None
    } else {
        Some(ct)
    }
}

/// Extension of the URL path's last segment (query/fragment ignored).
fn url_extension(url: &str) -> Option<String> {
    let path = url.split(['?', '#']).next().unwrap_or(url);
    let segment = path.rsplit('/').next()?;
    let (_, ext) = segment.rsplit_once('.')?;
    let ext = ext.to_ascii_lowercase();
    if ext.is_empty() || ext.len() > 8 || !ext.chars().all(|c| c.is_ascii_alphanumeric()) {
        None
    } else {
        Some(ext)
    }
}

fn extension_for_content_type(ct: &str) -> Option<&'static str> {
    Some(match ct {
        "video/mp4" => "mp4",
        "video/webm" => "webm",
        "video/quicktime" => "mov",
        "video/x-matroska" => "mkv",
        "video/ogg" => "ogv",
        "audio/mpeg" => "mp3",
        "audio/mp4" | "audio/x-m4a" => "m4a",
        "audio/ogg" => "ogg",
        "audio/opus" => "opus",
        "audio/wav" | "audio/x-wav" | "audio/wave" => "wav",
        "audio/flac" | "audio/x-flac" => "flac",
        "audio/aac" | "audio/x-aac" => "aac",
        _ => return None,
    })
}

fn kind_for_extension(ext: &str) -> Option<(MediaKind, MediaClass)> {
    if VIDEO_EXTS.contains(&ext) {
        Some((MediaKind::Video, MediaClass::Downloadable))
    } else if AUDIO_EXTS.contains(&ext) {
        Some((MediaKind::Audio, MediaClass::Downloadable))
    } else if ext == "m3u8" || ext == "m3u" {
        Some((MediaKind::Hls, MediaClass::Stream))
    } else if ext == "mpd" {
        Some((MediaKind::Dash, MediaClass::Stream))
    } else {
        None
    }
}

fn kind_for_content_type(ct: &str) -> Option<(MediaKind, MediaClass)> {
    if ct.contains("mpegurl") {
        // application/vnd.apple.mpegurl, application/x-mpegurl,
        // audio/mpegurl, application/vnd.apple.mpegurl.audio, …
        Some((MediaKind::Hls, MediaClass::Stream))
    } else if ct.contains("dash+xml") || ct == "application/vnd.mpeg.dash.mpd" {
        Some((MediaKind::Dash, MediaClass::Stream))
    } else if ct == "video/mp2t" {
        None // HLS segment, handled by the caller as a rejection
    } else if ct.starts_with("video/") {
        Some((MediaKind::Video, MediaClass::Downloadable))
    } else if ct.starts_with("audio/") {
        Some((MediaKind::Audio, MediaClass::Downloadable))
    } else {
        None
    }
}

/// Classify one URL. `content_type` is the response Content-Type if
/// the shell knows it; an explicit media type wins over the URL
/// extension, a generic type (`application/octet-stream`, …) falls
/// back to the extension, and an explicit non-media type rejects the
/// item even if the URL ends in `.mp4`. Returns `None` for non-media,
/// stream segments, non-http(s)/blob schemes, and YouTube hosts.
pub fn classify_media(url: &str, content_type: Option<&str>) -> Option<MediaClassification> {
    let url = url.trim();
    let ct = normalize_content_type(content_type);
    let lower = url.to_ascii_lowercase();

    if let Some(inner) = lower.strip_prefix("blob:") {
        // blob:https://host/<uuid> — only http(s) inner origins, and
        // never YouTube's (its blob: player URLs are not downloads).
        let inner_url = &url[url.len() - inner.len()..];
        let host = host_of(inner_url)?;
        if is_youtube_host(&host) {
            return None;
        }
        return Some(MediaClassification {
            kind: MediaKind::Blob,
            class: MediaClass::SessionOnly,
            content_type: ct,
            extension: None,
            filename_hint: None,
        });
    }

    if !lower.starts_with("http://") && !lower.starts_with("https://") {
        return None;
    }
    let host = host_of(url)?;
    if is_youtube_host(&host) {
        return None;
    }

    let ext = url_extension(url);
    if ext.as_deref().is_some_and(|e| SEGMENT_EXTS.contains(&e)) {
        return None;
    }

    let (kind, class) = match &ct {
        Some(ct) if ct == "video/mp2t" => return None,
        Some(ct) => match kind_for_content_type(ct) {
            Some(k) => k,
            None if GENERIC_CONTENT_TYPES.contains(&ct.as_str()) => {
                kind_for_extension(ext.as_deref()?)?
            }
            None => return None,
        },
        None => kind_for_extension(ext.as_deref()?)?,
    };

    let extension = ext
        .filter(|e| kind_for_extension(e).is_some())
        .or_else(|| ct.as_deref().and_then(extension_for_content_type).map(str::to_string))
        .or_else(|| match kind {
            MediaKind::Hls => Some("m3u8".to_string()),
            MediaKind::Dash => Some("mpd".to_string()),
            _ => None,
        });
    let filename_hint = {
        let name = filename_from_url(url);
        if name == "download" { None } else { Some(name) }
    };
    Some(MediaClassification {
        kind,
        class,
        content_type: ct,
        extension,
        filename_hint,
    })
}

/// Per-tab sniffed-media lists with de-duplication.
#[derive(Debug, Clone, Default)]
pub struct MediaSniffer {
    tabs: BTreeMap<u64, Vec<SniffedMedia>>,
}

impl MediaSniffer {
    pub fn new() -> Self {
        Self::default()
    }

    /// Observe one loaded URL in a tab. Returns `Some(true)` if it is
    /// a new item, `Some(false)` if it duplicates an existing one
    /// (fragment/default-port/case differences aside; a different
    /// query string is a different item, as signed/quality variants
    /// differ there), and `None` if it is not sniffable media.
    pub fn observe(
        &mut self,
        tab_id: u64,
        url: &str,
        content_type: Option<&str>,
        now_ms: i64,
    ) -> Option<bool> {
        let class = classify_media(url, content_type)?;
        let key = normalize_url(url.trim());
        let items = self.tabs.entry(tab_id).or_default();
        if let Some(existing) = items.iter_mut().find(|m| normalize_url(&m.url) == key) {
            existing.last_seen_ms = existing.last_seen_ms.max(now_ms);
            existing.seen_count += 1;
            if existing.content_type.is_none() {
                existing.content_type = class.content_type;
            }
            return Some(false);
        }
        items.push(SniffedMedia {
            url: url.trim().to_string(),
            kind: class.kind,
            class: class.class,
            content_type: class.content_type,
            extension: class.extension,
            filename_hint: class.filename_hint,
            first_seen_ms: now_ms,
            last_seen_ms: now_ms,
            seen_count: 1,
        });
        if items.len() > MAX_MEDIA_PER_TAB {
            items.remove(0); // oldest first-seen
        }
        Some(true)
    }

    /// Items for a tab, in first-seen order.
    pub fn for_tab(&self, tab_id: u64) -> &[SniffedMedia] {
        self.tabs.get(&tab_id).map(Vec::as_slice).unwrap_or(&[])
    }
    /// Only the directly downloadable items (no streams, no blobs).
    pub fn downloadable_for_tab(&self, tab_id: u64) -> Vec<&SniffedMedia> {
        self.for_tab(tab_id).iter().filter(|m| m.is_downloadable()).collect()
    }
    pub fn len_for_tab(&self, tab_id: u64) -> usize {
        self.for_tab(tab_id).len()
    }
    pub fn tab_count(&self) -> usize {
        self.tabs.values().filter(|v| !v.is_empty()).count()
    }
    /// Forget a tab's items (main-frame navigation or tab close).
    pub fn clear_tab(&mut self, tab_id: u64) -> usize {
        self.tabs.remove(&tab_id).map(|v| v.len()).unwrap_or(0)
    }
    /// Drop lists for tabs that no longer exist.
    pub fn retain_tabs(&mut self, live_tab_ids: &[u64]) {
        self.tabs.retain(|id, _| live_tab_ids.contains(id));
    }
    pub fn clear_all(&mut self) {
        self.tabs.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;

    fn kind(url: &str, ct: Option<&str>) -> (MediaKind, MediaClass) {
        let c = classify_media(url, ct).unwrap_or_else(|| panic!("{url} {ct:?} should classify"));
        (c.kind, c.class)
    }

    #[test]
    fn direct_media_by_extension_and_content_type() {
        assert_eq!(kind("https://cdn.example.com/v/movie.MP4?token=1", None),
                   (MediaKind::Video, MediaClass::Downloadable));
        assert_eq!(kind("https://example.com/song.mp3", None),
                   (MediaKind::Audio, MediaClass::Downloadable));
        assert_eq!(kind("https://example.com/watch?id=9", Some("video/webm; codecs=vp9")),
                   (MediaKind::Video, MediaClass::Downloadable));
        assert_eq!(kind("https://example.com/stream", Some("Audio/MPEG")),
                   (MediaKind::Audio, MediaClass::Downloadable));
        // generic content type falls back to the extension
        assert_eq!(kind("https://example.com/movie.mkv", Some("application/octet-stream")),
                   (MediaKind::Video, MediaClass::Downloadable));
        let c = classify_media("https://example.com/v/movie.mp4?x=1", None).unwrap();
        assert_eq!(c.extension.as_deref(), Some("mp4"));
        assert_eq!(c.filename_hint.as_deref(), Some("movie.mp4"));
        let c = classify_media("https://example.com/play/9", Some("video/quicktime")).unwrap();
        assert_eq!(c.extension.as_deref(), Some("mov"));
        assert_eq!(c.filename_hint, None);
    }

    #[test]
    fn hls_dash_and_blob_are_not_plain_downloads() {
        assert_eq!(kind("https://example.com/live/master.m3u8", None),
                   (MediaKind::Hls, MediaClass::Stream));
        assert_eq!(kind("https://example.com/live", Some("application/vnd.apple.mpegurl")),
                   (MediaKind::Hls, MediaClass::Stream));
        assert_eq!(kind("https://example.com/live", Some("audio/x-mpegurl")),
                   (MediaKind::Hls, MediaClass::Stream));
        assert_eq!(kind("https://example.com/movie.mpd", None),
                   (MediaKind::Dash, MediaClass::Stream));
        assert_eq!(kind("https://example.com/manifest", Some("application/dash+xml")),
                   (MediaKind::Dash, MediaClass::Stream));
        let blob = classify_media("blob:https://example.com/550e8400-e29b-41d4-a716-446655440000", None).unwrap();
        assert_eq!((blob.kind, blob.class), (MediaKind::Blob, MediaClass::SessionOnly));
        assert!(!blob.is_downloadable());
    }

    #[test]
    fn rejects_non_media_segments_and_youtube() {
        for (url, ct) in [
            ("https://example.com/page.html", Some("text/html")),
            ("https://example.com/movie.mp4", Some("text/html")), // explicit type wins
            ("https://example.com/poster.jpg", Some("image/jpeg")),
            ("https://example.com/api", Some("application/json")),
            ("https://example.com/live/seg-001.ts", None),
            ("https://example.com/live/init.m4s", Some("video/iso.segment")),
            ("https://example.com/live/seg", Some("video/mp2t")),
            ("https://www.youtube.com/watch?v=abc", Some("text/html")),
            ("https://www.youtube.com/video.mp4", Some("video/mp4")),
            ("https://youtu.be/abc", None),
            ("https://rr1---sn.googlevideo.com/videoplayback?expire=1", Some("video/mp4")),
            ("blob:https://www.youtube.com/550e8400-e29b-41d4-a716-446655440000", None),
            ("data:video/mp4;base64,AAAA", None),
            ("file:///home/user/movie.mp4", None),
            ("about:blank", None),
            ("https://example.com/no-extension", None),
            ("", None),
        ] {
            assert_eq!(classify_media(url, ct), None, "{url} {ct:?}");
        }
    }

    #[test]
    fn dedupe_per_tab() {
        let mut s = MediaSniffer::new();
        assert_eq!(s.observe(1, "https://cdn.example.com/movie.mp4?token=a", None, T), Some(true));
        // same item: fragment + host case differ, query identical
        assert_eq!(s.observe(1, "https://CDN.example.com/movie.mp4?token=a#t=10", Some("video/mp4"), T + 5), Some(false));
        // different signed query = different item; other tab = its own list
        assert_eq!(s.observe(1, "https://cdn.example.com/movie.mp4?token=b", None, T + 6), Some(true));
        assert_eq!(s.observe(2, "https://cdn.example.com/movie.mp4?token=a", None, T), Some(true));
        assert_eq!(s.observe(1, "https://example.com/page.html", Some("text/html"), T), None);

        let items = s.for_tab(1);
        assert_eq!(items.len(), 2);
        assert_eq!(items[0].seen_count, 2);
        assert_eq!(items[0].last_seen_ms, T + 5);
        assert_eq!(items[0].content_type.as_deref(), Some("video/mp4"), "filled in on re-observe");
        assert_eq!(s.downloadable_for_tab(1).len(), 2);
        assert_eq!(s.len_for_tab(2), 1);
        assert_eq!(s.tab_count(), 2);

        assert_eq!(s.clear_tab(1), 2);
        assert!(s.for_tab(1).is_empty());
        s.retain_tabs(&[]);
        assert_eq!(s.tab_count(), 0);
    }

    #[test]
    fn streams_and_blobs_listed_but_not_downloadable() {
        let mut s = MediaSniffer::new();
        s.observe(7, "https://example.com/live.m3u8", None, T);
        s.observe(7, "blob:https://example.com/550e8400-e29b-41d4-a716-446655440000", None, T);
        s.observe(7, "https://example.com/song.flac", None, T);
        assert_eq!(s.len_for_tab(7), 3);
        let dl = s.downloadable_for_tab(7);
        assert_eq!(dl.len(), 1);
        assert_eq!(dl[0].kind, MediaKind::Audio);
    }

    #[test]
    fn per_tab_cap_evicts_oldest() {
        let mut s = MediaSniffer::new();
        for i in 0..(MAX_MEDIA_PER_TAB + 5) {
            s.observe(1, &format!("https://example.com/v{i}.mp4"), None, T + i as i64);
        }
        assert_eq!(s.len_for_tab(1), MAX_MEDIA_PER_TAB);
        assert!(s.for_tab(1)[0].url.ends_with("v5.mp4"));
    }
}
