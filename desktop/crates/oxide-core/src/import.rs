//! Import parsers: Chrome/Brave `Bookmarks` JSON, Firefox bookmarks JSON
//! backup (places export), and Netscape bookmarks HTML (Firefox/Chrome/
//! Safari export). Parsers are pure `&str -> ParsedImport`; applying to a
//! [`Bookmarks`] tree is separate, so the shell can preview counts first.
//! Nothing here reads files or touches the network.

use crate::bookmarks::{Bookmarks, TOOLBAR_ID};
use crate::error::{DataError, Result};
use crate::url_util::{is_persistable_url, normalize_url};
use serde_json::Value;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImportSource { ChromeJson, FirefoxJson, BookmarksHtml }

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImportedBookmark {
    pub title: String,
    pub url: String,
    /// Folder titles below the import root, outermost first.
    pub folder_path: Vec<String>,
    pub added_ms: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ParsedImport {
    pub source: Option<ImportSource>,
    pub bookmarks: Vec<ImportedBookmark>,
    pub folders_seen: usize,
    /// Rows dropped: separators, javascript:/place:/data: URLs, malformed.
    pub skipped: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DedupeMode {
    /// Skip if the URL is bookmarked anywhere already.
    ByUrl,
    /// Skip only if same URL in the same folder path.
    ByUrlAndFolder,
    /// Import everything, duplicates included.
    None,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ImportOutcome {
    pub added: usize,
    pub duplicates: usize,
    pub skipped: usize,
}

pub fn parse_auto(text: &str) -> Result<ParsedImport> {
    let trimmed = text.trim_start_matches('\u{feff}').trim_start();
    if trimmed.starts_with('<') {
        return Ok(parse_bookmarks_html(text));
    }
    let value: Value = serde_json::from_str(trimmed)
        .map_err(|e| DataError::parse(format!("not bookmarks JSON or HTML: {e}")))?;
    if value.get("roots").is_some() {
        parse_chrome_bookmarks(&value)
    } else if value.get("children").is_some()
        || value.get("type").and_then(Value::as_str).is_some_and(|t| t.contains("moz"))
    {
        Ok(parse_firefox_bookmarks(&value))
    } else {
        Err(DataError::parse("unrecognised bookmarks format"))
    }
}

// ---------------- Chrome / Brave ----------------

/// Chrome epoch: microseconds since 1601-01-01.
fn chrome_date_ms(v: &Value) -> Option<i64> {
    let raw = match v {
        Value::String(s) => s.parse::<i64>().ok()?,
        Value::Number(n) => n.as_i64()?,
        _ => return None,
    };
    if raw <= 0 { return None; }
    Some(raw / 1000 - 11_644_473_600_000)
}

pub fn parse_chrome_bookmarks(root: &Value) -> Result<ParsedImport> {
    let roots = root.get("roots")
        .ok_or_else(|| DataError::parse("Chrome bookmarks: missing roots"))?;
    let mut out = ParsedImport { source: Some(ImportSource::ChromeJson), ..Default::default() };
    // (root key, folder prefix): bar lands at top level, others keep a
    // labelled folder so nothing silently merges.
    for (key, prefix) in [
        ("bookmark_bar", None),
        ("other", Some("Other Bookmarks")),
        ("synced", Some("Mobile Bookmarks")),
    ] {
        if let Some(node) = roots.get(key) {
            let path: Vec<String> = prefix.map(|p| vec![p.to_string()]).unwrap_or_default();
            walk_chrome(node, &path, true, &mut out);
        }
    }
    Ok(out)
}

fn walk_chrome(node: &Value, path: &[String], is_root: bool, out: &mut ParsedImport) {
    match node.get("type").and_then(Value::as_str) {
        Some("url") => {
            let url = node.get("url").and_then(Value::as_str).unwrap_or("");
            push_bookmark(out, node.get("name").and_then(Value::as_str).unwrap_or(""),
                          url, path, node.get("date_added").and_then(chrome_date_ms));
        }
        Some("folder") | None => {
            let mut child_path = path.to_vec();
            if !is_root {
                if let Some(name) = node.get("name").and_then(Value::as_str) {
                    if !name.trim().is_empty() {
                        child_path.push(name.trim().to_string());
                        out.folders_seen += 1;
                    }
                }
            }
            if let Some(children) = node.get("children").and_then(Value::as_array) {
                for child in children {
                    walk_chrome(child, &child_path, false, out);
                }
            }
        }
        _ => out.skipped += 1,
    }
}

// ---------------- Firefox JSON ----------------

pub fn parse_firefox_bookmarks(root: &Value) -> ParsedImport {
    let mut out = ParsedImport { source: Some(ImportSource::FirefoxJson), ..Default::default() };
    walk_firefox(root, &[], true, &mut out);
    out
}

fn firefox_root_prefix(node: &Value) -> Option<Option<&'static str>> {
    // Some(prefix) if this container is a well-known root.
    match node.get("guid").and_then(Value::as_str) {
        Some("toolbar_____") => Some(None),
        Some("menu________") => Some(Some("Menu")),
        Some("unfiled_____") => Some(Some("Other Bookmarks")),
        Some("mobile______") => Some(Some("Mobile Bookmarks")),
        Some("root________") => Some(None),
        _ => None,
    }
}

fn walk_firefox(node: &Value, path: &[String], is_root: bool, out: &mut ParsedImport) {
    let kind = node.get("type").and_then(Value::as_str).unwrap_or("");
    if kind == "text/x-moz-place" {
        let url = node.get("uri").and_then(Value::as_str).unwrap_or("");
        // dateAdded: microseconds since unix epoch
        let added = node.get("dateAdded").and_then(Value::as_i64)
            .filter(|&v| v > 0).map(|v| v / 1000);
        push_bookmark(out, node.get("title").and_then(Value::as_str).unwrap_or(""),
                      url, path, added);
        return;
    }
    if kind == "text/x-moz-place-separator" {
        out.skipped += 1;
        return;
    }
    // container (or untyped node with children)
    let mut child_path = path.to_vec();
    if let Some(prefix) = firefox_root_prefix(node) {
        if let Some(p) = prefix { child_path.push(p.to_string()); }
    } else if !is_root {
        if let Some(title) = node.get("title").and_then(Value::as_str) {
            if !title.trim().is_empty() {
                child_path.push(title.trim().to_string());
                out.folders_seen += 1;
            }
        }
    }
    if let Some(children) = node.get("children").and_then(Value::as_array) {
        for child in children {
            walk_firefox(child, &child_path, false, out);
        }
    }
}

fn push_bookmark(
    out: &mut ParsedImport, title: &str, url: &str, path: &[String], added_ms: Option<i64>,
) {
    if !is_persistable_url(url) {
        out.skipped += 1;
        return;
    }
    out.bookmarks.push(ImportedBookmark {
        title: if title.trim().is_empty() { url.to_string() } else { title.trim().to_string() },
        url: normalize_url(url),
        folder_path: path.to_vec(),
        added_ms,
    });
}

// ---------------- Netscape bookmarks HTML ----------------

pub fn parse_bookmarks_html(html: &str) -> ParsedImport {
    let mut out = ParsedImport { source: Some(ImportSource::BookmarksHtml), ..Default::default() };
    let lower = html.to_ascii_lowercase();
    let bytes = html.as_bytes();
    let mut stack: Vec<String> = Vec::new();       // open folders
    let mut pending_folder: Option<String> = None; // <H3> awaiting its <DL>
    let mut i = 0;
    while i < bytes.len() {
        let Some(rel) = lower[i..].find('<') else { break };
        let start = i + rel;
        let Some(end_rel) = lower[start..].find('>') else { break };
        let end = start + end_rel;
        let tag = &lower[start + 1..end];
        let tag_name: String = tag.chars()
            .skip_while(|c| *c == '/')
            .take_while(|c| c.is_ascii_alphanumeric())
            .collect();
        match tag_name.as_str() {
            "h3" if !tag.starts_with('/') => {
                let (text, next) = inner_text(html, &lower, end + 1, "</h3>");
                pending_folder = Some(decode_entities(text.trim()));
                i = next;
                continue;
            }
            "dl" if !tag.starts_with('/') => {
                if let Some(folder) = pending_folder.take() {
                    if !folder.is_empty() {
                        stack.push(folder);
                        out.folders_seen += 1;
                    } else {
                        stack.push(String::new());
                    }
                } else {
                    stack.push(String::new()); // root <DL>
                }
            }
            "dl" => { stack.pop(); }
            "a" if !tag.starts_with('/') => {
                let attrs = &html[start + 1..end];
                let (text, next) = inner_text(html, &lower, end + 1, "</a>");
                if let Some(href) = attr(attrs, "href") {
                    let added = attr(attrs, "add_date")
                        .and_then(|v| v.parse::<i64>().ok())
                        .filter(|&v| v > 0)
                        .map(|v| v * 1000); // seconds -> ms
                    let path: Vec<String> = stack.iter()
                        .filter(|f| !f.is_empty()).cloned().collect();
                    push_bookmark(&mut out, &decode_entities(text.trim()),
                                  &decode_entities(&href), &path, added);
                } else {
                    out.skipped += 1;
                }
                i = next;
                continue;
            }
            _ => {}
        }
        i = end + 1;
    }
    out
}

/// Text between `from` and the closing tag; returns (text, index past it).
fn inner_text<'a>(html: &'a str, lower: &str, from: usize, close: &str) -> (&'a str, usize) {
    match lower[from..].find(close) {
        Some(rel) => (&html[from..from + rel], from + rel + close.len()),
        None => (&html[from..], html.len()),
    }
}

/// Case-insensitive attribute extraction from a tag body.
fn attr(tag_body: &str, name: &str) -> Option<String> {
    let lower = tag_body.to_ascii_lowercase();
    let mut search_from = 0;
    loop {
        let rel = lower[search_from..].find(name)?;
        let pos = search_from + rel;
        // must be a whole attribute name (preceded by space)
        let before_ok = pos == 0 || lower.as_bytes()[pos - 1].is_ascii_whitespace();
        let after = &tag_body[pos + name.len()..];
        let after_trim = after.trim_start();
        if before_ok && after_trim.starts_with('=') {
            let value = after_trim[1..].trim_start();
            if let Some(rest) = value.strip_prefix('"') {
                return rest.split('"').next().map(str::to_string);
            }
            if let Some(rest) = value.strip_prefix('\'') {
                return rest.split('\'').next().map(str::to_string);
            }
            return value.split_whitespace().next().map(str::to_string);
        }
        search_from = pos + name.len();
    }
}

pub fn decode_entities(s: &str) -> String {
    if !s.contains('&') { return s.to_string(); }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(pos) = rest.find('&') {
        out.push_str(&rest[..pos]);
        let tail = &rest[pos..];
        let Some(semi) = tail.find(';').filter(|&i| i <= 10) else {
            out.push('&');
            rest = &tail[1..];
            continue;
        };
        let entity = &tail[1..semi];
        let decoded = match entity {
            "amp" => Some('&'), "lt" => Some('<'), "gt" => Some('>'),
            "quot" => Some('"'), "apos" => Some('\''), "nbsp" => Some(' '),
            _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                u32::from_str_radix(&entity[2..], 16).ok().and_then(char::from_u32)
            }
            _ if entity.starts_with('#') => {
                entity[1..].parse::<u32>().ok().and_then(char::from_u32)
            }
            _ => None,
        };
        match decoded {
            Some(c) => { out.push(c); rest = &tail[semi + 1..]; }
            None => { out.push('&'); rest = &tail[1..]; }
        }
    }
    out.push_str(rest);
    out
}

// ---------------- apply + export ----------------

pub fn apply_import(
    bookmarks: &mut Bookmarks, parsed: &ParsedImport,
    target_root_id: u64, dedupe: DedupeMode, now_ms: i64,
) -> Result<ImportOutcome> {
    let mut outcome = ImportOutcome { skipped: parsed.skipped, ..Default::default() };
    for item in &parsed.bookmarks {
        let duplicate = match dedupe {
            DedupeMode::None => false,
            DedupeMode::ByUrl => bookmarks.is_bookmarked(&item.url),
            DedupeMode::ByUrlAndFolder => bookmarks.find_by_url(&item.url).iter().any(|n| {
                bookmarks.folder_path(n.id) == item.folder_path
                    || (item.folder_path.is_empty() && n.parent_id == target_root_id)
            }),
        };
        if duplicate {
            outcome.duplicates += 1;
            continue;
        }
        let parent = bookmarks.ensure_folder_path(target_root_id, &item.folder_path, now_ms)?;
        match bookmarks.add_bookmark(parent, &item.title, &item.url, item.added_ms.unwrap_or(now_ms)) {
            Ok(_) => outcome.added += 1,
            Err(_) => outcome.skipped += 1,
        }
    }
    Ok(outcome)
}

/// Netscape HTML export (round-trips through [`parse_bookmarks_html`]).
pub fn export_bookmarks_html(bookmarks: &Bookmarks) -> String {
    let mut out = String::from(
        "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n",
    );
    export_children(bookmarks, TOOLBAR_ID, 1, &mut out);
    export_children(bookmarks, crate::bookmarks::OTHER_ID, 1, &mut out);
    out.push_str("</DL><p>\n");
    out
}

fn export_children(bookmarks: &Bookmarks, parent_id: u64, depth: usize, out: &mut String) {
    let indent = "    ".repeat(depth);
    for node in bookmarks.children(parent_id) {
        if node.is_folder() {
            out.push_str(&format!(
                "{indent}<DT><H3 ADD_DATE=\"{}\">{}</H3>\n{indent}<DL><p>\n",
                node.created_ms / 1000, escape_html(&node.title)
            ));
            export_children(bookmarks, node.id, depth + 1, out);
            out.push_str(&format!("{indent}</DL><p>\n"));
        } else if let Some(url) = node.url() {
            out.push_str(&format!(
                "{indent}<DT><A HREF=\"{}\" ADD_DATE=\"{}\">{}</A>\n",
                escape_html(url), node.created_ms / 1000, escape_html(&node.title)
            ));
        }
    }
}

fn escape_html(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;

    const CHROME: &str = r#"{
      "checksum": "abc",
      "roots": {
        "bookmark_bar": {"type":"folder","name":"Bookmarks Bar","children":[
          {"type":"url","name":"Rust","url":"https://rust-lang.org/","date_added":"13350000000000000"},
          {"type":"folder","name":"Dev","children":[
            {"type":"url","name":"Docs","url":"https://docs.rs/","date_added":"0"},
            {"type":"url","name":"Bad","url":"javascript:alert(1)"}
          ]}
        ]},
        "other": {"type":"folder","name":"Other Bookmarks","children":[
          {"type":"url","name":"Example","url":"https://example.com/"}
        ]},
        "synced": {"type":"folder","name":"Mobile Bookmarks","children":[]}
      },
      "version": 1
    }"#;

    #[test]
    fn chrome_parse() {
        let parsed = parse_auto(CHROME).unwrap();
        assert_eq!(parsed.source, Some(ImportSource::ChromeJson));
        assert_eq!(parsed.bookmarks.len(), 3);
        assert_eq!(parsed.skipped, 1);
        let rust = &parsed.bookmarks[0];
        assert_eq!(rust.folder_path, Vec::<String>::new());
        // 13350000000000000 us since 1601 -> known unix ms
        assert_eq!(rust.added_ms, Some(1_705_526_400_000));
        assert_eq!(parsed.bookmarks[1].folder_path, vec!["Dev".to_string()]);
        assert_eq!(parsed.bookmarks[1].added_ms, None);
        assert_eq!(parsed.bookmarks[2].folder_path, vec!["Other Bookmarks".to_string()]);
    }

    const FIREFOX: &str = r#"{
      "guid":"root________","title":"","type":"text/x-moz-place-container","children":[
        {"guid":"menu________","title":"menu","type":"text/x-moz-place-container","children":[
          {"guid":"aaaaaaaaaaaa","title":"Menu Item","type":"text/x-moz-place",
           "uri":"https://menu.example.com/","dateAdded":1700000000000000}
        ]},
        {"guid":"toolbar_____","title":"toolbar","type":"text/x-moz-place-container","children":[
          {"guid":"bbbbbbbbbbbb","title":"TB","type":"text/x-moz-place","uri":"https://tb.example.com/"},
          {"guid":"cccccccccccc","title":"","type":"text/x-moz-place-separator"},
          {"guid":"dddddddddddd","title":"Smart","type":"text/x-moz-place","uri":"place:sort=8&maxResults=10"}
        ]},
        {"guid":"unfiled_____","title":"unfiled","type":"text/x-moz-place-container","children":[]}
      ]
    }"#;

    #[test]
    fn firefox_parse() {
        let parsed = parse_auto(FIREFOX).unwrap();
        assert_eq!(parsed.source, Some(ImportSource::FirefoxJson));
        assert_eq!(parsed.bookmarks.len(), 2);
        assert_eq!(parsed.skipped, 2); // separator + place:
        assert_eq!(parsed.bookmarks[0].folder_path, vec!["Menu".to_string()]);
        assert_eq!(parsed.bookmarks[0].added_ms, Some(1_700_000_000_000));
        assert_eq!(parsed.bookmarks[1].folder_path, Vec::<String>::new());
    }

    const HTML: &str = r#"<!DOCTYPE NETSCAPE-Bookmark-file-1>
<TITLE>Bookmarks</TITLE><H1>Bookmarks Menu</H1>
<DL><p>
    <DT><H3 ADD_DATE="1700000000">Dev &amp; Tools</H3>
    <DL><p>
        <DT><A HREF="https://example.com/?a=1&amp;b=2" ADD_DATE="1700000001">Ex &lt;ample&gt;</A>
        <DT><A HREF='https://single.example.com/'>Single</A>
    </DL><p>
    <DT><A HREF="https://top.example.com/">Top</A>
    <DT><A HREF="place:folder=BOOKMARKS_MENU">Smart</A>
</DL><p>"#;

    #[test]
    fn html_parse() {
        let parsed = parse_auto(HTML).unwrap();
        assert_eq!(parsed.source, Some(ImportSource::BookmarksHtml));
        assert_eq!(parsed.bookmarks.len(), 3);
        assert_eq!(parsed.skipped, 1);
        assert_eq!(parsed.bookmarks[0].title, "Ex <ample>");
        assert_eq!(parsed.bookmarks[0].url, "https://example.com/?a=1&b=2");
        assert_eq!(parsed.bookmarks[0].folder_path, vec!["Dev & Tools".to_string()]);
        assert_eq!(parsed.bookmarks[0].added_ms, Some(1_700_000_001_000));
        assert_eq!(parsed.bookmarks[2].folder_path, Vec::<String>::new());
    }

    #[test]
    fn apply_with_dedupe_modes() {
        let parsed = parse_auto(CHROME).unwrap();
        let mut b = Bookmarks::new();
        let outcome = apply_import(&mut b, &parsed, TOOLBAR_ID, DedupeMode::ByUrl, T).unwrap();
        assert_eq!((outcome.added, outcome.duplicates, outcome.skipped), (3, 0, 1));
        assert_eq!(b.bookmark_count(), 3);
        // re-import: everything is a duplicate under ByUrl
        let outcome = apply_import(&mut b, &parsed, TOOLBAR_ID, DedupeMode::ByUrl, T).unwrap();
        assert_eq!((outcome.added, outcome.duplicates), (0, 3));
        // ByUrlAndFolder: Dev/Docs matches, top-level Rust matches, Other matches
        let outcome = apply_import(&mut b, &parsed, TOOLBAR_ID, DedupeMode::ByUrlAndFolder, T).unwrap();
        assert_eq!(outcome.added, 0);
        // None: duplicates allowed
        let outcome = apply_import(&mut b, &parsed, TOOLBAR_ID, DedupeMode::None, T).unwrap();
        assert_eq!(outcome.added, 3);
        assert_eq!(b.bookmark_count(), 6);
        // folder structure preserved (Dev created once)
        let dev = b.children(TOOLBAR_ID).into_iter().filter(|n| n.title == "Dev").count();
        assert_eq!(dev, 1);
    }

    #[test]
    fn export_roundtrips() {
        let mut b = Bookmarks::new();
        let f = b.add_folder(TOOLBAR_ID, "A & B", T).unwrap();
        b.add_bookmark(f, "T<1>", "https://a.com/?x=1&y=2", T).unwrap();
        b.add_bookmark(TOOLBAR_ID, "Top", "https://top.com/", T).unwrap();
        let html = export_bookmarks_html(&b);
        let parsed = parse_bookmarks_html(&html);
        assert_eq!(parsed.bookmarks.len(), 2);
        assert_eq!(parsed.bookmarks[0].title, "T<1>");
        assert_eq!(parsed.bookmarks[0].folder_path, vec!["A & B".to_string()]);
        assert_eq!(parsed.bookmarks[0].added_ms, Some(T));
    }

    #[test]
    fn rejects_garbage() {
        assert!(parse_auto("not json at all").is_err());
        assert!(parse_auto("{\"unrelated\": true}").is_err());
        assert_eq!(decode_entities("a &unknown; b &#65; &#x42;"), "a &unknown; b A B");
    }
}
