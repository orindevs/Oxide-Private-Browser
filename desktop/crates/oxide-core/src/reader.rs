//! Reader mode: extract a clean article (title + paragraphs) from raw
//! HTML, entirely locally. No network, no DOM — a small tolerant
//! scanner over the markup the shell already fetched.
//!
//! Heuristic, honestly labelled: this is not Mozilla Readability.
//! It drops script/style/nav/header/footer/aside/form/etc. subtrees,
//! prefers the largest `<article>`/`<main>` region when one holds a
//! substantial share of the text, turns block elements into
//! paragraphs, decodes HTML entities and collapses whitespace.
//! Link-heavy short paragraphs (menus, "related" rails) are dropped.
//! Pages that render text only via JS yield little — the shell should
//! pass post-render HTML (serialized DOM) for those.
//!
//! Limits: input is capped (`MAX_HTML_BYTES`), output paragraphs are
//! plain text (no images/links/formatting preserved).

pub const MAX_HTML_BYTES: usize = 4 * 1024 * 1024;
const WORDS_PER_MINUTE: usize = 200;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Article {
    pub title: String,
    pub paragraphs: Vec<String>,
    /// Paragraphs joined by blank lines.
    pub text: String,
    pub word_count: usize,
    /// Ceiling of word_count / 200; 0 for an empty article.
    pub reading_minutes: usize,
    /// First ~200 chars of text, for list/preview UI.
    pub excerpt: String,
}

const DROP_TAGS: [&str; 18] = [
    "script", "style", "noscript", "nav", "header", "footer", "aside",
    "form", "button", "select", "textarea", "svg", "iframe", "object",
    "embed", "template", "head", "title",
];
const BLOCK_TAGS: [&str; 18] = [
    "p", "div", "section", "article", "main", "h1", "h2", "h3", "h4",
    "h5", "h6", "li", "blockquote", "pre", "tr", "figcaption", "br", "hr",
];

/// Extract an article. `fallback_title` (usually the tab title) is used
/// when the page has no usable title of its own.
pub fn extract_article(html: &str, fallback_title: &str) -> Article {
    let html = if html.len() > MAX_HTML_BYTES {
        // Cut on a char boundary.
        let mut end = MAX_HTML_BYTES;
        while !html.is_char_boundary(end) {
            end -= 1;
        }
        &html[..end]
    } else {
        html
    };
    let lower = html.to_ascii_lowercase();

    let title = meta_content(html, &lower, "og:title")
        .filter(|t| !t.trim().is_empty())
        .or_else(|| tag_text(html, &lower, "title"))
        .or_else(|| tag_text(html, &lower, "h1"))
        .map(|t| clean_inline(&decode_entities(&t)))
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| fallback_title.trim().to_string());

    // Prefer <article>/<main> when it carries real content.
    let region = best_region(html, &lower);
    let raw_paragraphs = paragraphs_of(region);
    let paragraphs: Vec<String> = raw_paragraphs
        .into_iter()
        .filter(|p| keep_paragraph(p, &title))
        .collect();

    let text = paragraphs.join("\n\n");
    let word_count = text.split_whitespace().count();
    let reading_minutes = if word_count == 0 {
        0
    } else {
        word_count.div_ceil(WORDS_PER_MINUTE).max(1)
    };
    let excerpt: String = text.chars().take(200).collect();
    Article { title, paragraphs, text, word_count, reading_minutes, excerpt }
}

fn keep_paragraph(p: &str, title: &str) -> bool {
    let words = p.split_whitespace().count();
    if words == 0 || p == title {
        return false;
    }
    // Headings/short lines survive only if they look like prose, not
    // menu items: require 4+ words, or sentence punctuation.
    words >= 4 || p.ends_with(['.', '!', '?', ':', ';'])
}

/// Largest <article>/<main> slice if it holds >= 40% of the body text
/// (rough byte proxy), else the whole document.
fn best_region<'a>(html: &'a str, lower: &str) -> &'a str {
    let mut best: Option<&str> = None;
    for tag in ["article", "main"] {
        let open = format!("<{tag}");
        let close = format!("</{tag}>");
        let mut from = 0;
        while let Some(start) = lower[from..].find(&open).map(|i| i + from) {
            let Some(gt) = lower[start..].find('>').map(|i| i + start) else { break };
            let Some(end) = lower[gt..].find(&close).map(|i| i + gt) else { break };
            let slice = &html[gt + 1..end];
            if best.map_or(true, |b: &str| slice.len() > b.len()) {
                best = Some(slice);
            }
            from = end + close.len();
        }
    }
    match best {
        Some(slice) if slice.len() * 5 >= html.len() * 2 && slice.len() > 200 => slice,
        _ => html,
    }
}

/// Split a region into cleaned paragraphs, dropping boilerplate subtrees.
fn paragraphs_of(region: &str) -> Vec<String> {
    let lower = region.to_ascii_lowercase();
    let bytes = region.as_bytes();
    let mut out: Vec<String> = Vec::new();
    let mut cur = String::new();
    let mut i = 0;
    let flush = |cur: &mut String, out: &mut Vec<String>| {
        let cleaned = clean_inline(&decode_entities(cur));
        if !cleaned.is_empty() {
            out.push(cleaned);
        }
        cur.clear();
    };
    while i < region.len() {
        if bytes[i] == b'<' {
            // Comments.
            if lower[i..].starts_with("<!--") {
                i = lower[i..].find("-->").map(|j| i + j + 3).unwrap_or(region.len());
                continue;
            }
            let Some(gt) = region[i..].find('>').map(|j| i + j) else { break };
            let tag_inner = lower[i + 1..gt].trim();
            let closing = tag_inner.starts_with('/');
            let name: String = tag_inner
                .trim_start_matches('/')
                .chars()
                .take_while(|c| c.is_ascii_alphanumeric())
                .collect();
            if !closing && DROP_TAGS.contains(&name.as_str()) {
                // Skip to the matching close tag (nesting of the same
                // tag is rare in boilerplate; first close wins).
                let close = format!("</{name}>");
                i = lower[gt..]
                    .find(&close)
                    .map(|j| gt + j + close.len())
                    .unwrap_or(region.len());
                cur.push(' ');
                continue;
            }
            if BLOCK_TAGS.contains(&name.as_str()) {
                flush(&mut cur, &mut out);
            } else {
                cur.push(' ');
            }
            i = gt + 1;
        } else {
            // Copy one char (UTF-8 safe: '<' is ASCII, boundaries hold).
            let ch_len = region[i..].chars().next().map(|c| c.len_utf8()).unwrap_or(1);
            cur.push_str(&region[i..i + ch_len]);
            i += ch_len;
        }
    }
    flush(&mut cur, &mut out);
    out
}

/// Text inside the first `<tag>...</tag>`, tags stripped.
fn tag_text(html: &str, lower: &str, tag: &str) -> Option<String> {
    let open = format!("<{tag}");
    let start = lower.find(&open)?;
    let gt = lower[start..].find('>').map(|i| i + start)?;
    let close = format!("</{tag}>");
    let end = lower[gt..].find(&close).map(|i| i + gt)?;
    Some(paragraphs_of(&html[gt + 1..end]).join(" "))
}

/// `<meta property="og:title" content="...">` (either attribute order).
fn meta_content(html: &str, lower: &str, property: &str) -> Option<String> {
    let mut from = 0;
    while let Some(start) = lower[from..].find("<meta").map(|i| i + from) {
        let gt = lower[start..].find('>').map(|i| i + start)?;
        let tag = &html[start..gt];
        let tag_lower = &lower[start..gt];
        if tag_lower.contains(property) {
            if let Some(c) = attr_value(tag, tag_lower, "content") {
                return Some(c);
            }
        }
        from = gt + 1;
    }
    None
}

fn attr_value(tag: &str, tag_lower: &str, attr: &str) -> Option<String> {
    let pos = tag_lower.find(attr)?;
    let rest = &tag[pos + attr.len()..];
    let rest = rest.trim_start().strip_prefix('=')?.trim_start();
    let quote = rest.chars().next()?;
    if quote == '"' || quote == '\'' {
        let end = rest[1..].find(quote)?;
        Some(rest[1..1 + end].to_string())
    } else {
        Some(rest.split_whitespace().next()?.trim_end_matches('>').to_string())
    }
}

fn clean_inline(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Decode the common named entities + numeric (&#39; / &#x27;) forms.
/// Unknown entities are left as-is rather than guessed.
pub fn decode_entities(s: &str) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let tail = &rest[amp..];
        let Some(semi) = tail.find(';').filter(|&i| i <= 10) else {
            out.push('&');
            rest = &tail[1..];
            continue;
        };
        let entity = &tail[1..semi];
        let decoded: Option<String> = match entity {
            "amp" => Some("&".into()),
            "lt" => Some("<".into()),
            "gt" => Some(">".into()),
            "quot" => Some("\"".into()),
            "apos" => Some("'".into()),
            "nbsp" => Some(" ".into()),
            "mdash" => Some("—".into()),
            "ndash" => Some("–".into()),
            "hellip" => Some("…".into()),
            "rsquo" => Some("’".into()),
            "lsquo" => Some("‘".into()),
            "rdquo" => Some("”".into()),
            "ldquo" => Some("“".into()),
            "copy" => Some("©".into()),
            "eacute" => Some("é".into()),
            "egrave" => Some("è".into()),
            "agrave" => Some("à".into()),
            "ccedil" => Some("ç".into()),
            "ntilde" => Some("ñ".into()),
            "uuml" => Some("ü".into()),
            "ouml" => Some("ö".into()),
            "auml" => Some("ä".into()),
            "szlig" => Some("ß".into()),
            _ => {
                let num = entity
                    .strip_prefix("#x")
                    .or_else(|| entity.strip_prefix("#X"))
                    .map(|h| u32::from_str_radix(h, 16))
                    .or_else(|| entity.strip_prefix('#').map(|d| d.parse::<u32>()));
                num.and_then(|r| r.ok())
                    .and_then(char::from_u32)
                    .map(|c| c.to_string())
            }
        };
        match decoded {
            Some(d) => {
                out.push_str(&d);
                rest = &tail[semi + 1..];
            }
            None => {
                out.push('&');
                rest = &tail[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const PAGE: &str = r#"<!DOCTYPE html><html><head>
        <title>Site Name | The Big Story</title>
        <meta property="og:title" content="The Big Story &amp; More">
        <style>body{color:red}</style><script>track()</script></head>
        <body>
        <header><p>Site header navigation links here now</p></header>
        <nav><ul><li>Home</li><li>About</li><li>Contact us today</li></ul></nav>
        <article>
          <h1>The Big Story &amp; More</h1>
          <p>First paragraph of the story has plenty of words in it for reading.</p>
          <p>Second paragraph mentions caf&eacute; society &mdash; and &#39;quotes&#39; too.</p>
          <script>evil()</script>
          <p>Third and final paragraph wraps the whole story up neatly here.</p>
        </article>
        <aside><p>Related stories you might also enjoy reading today</p></aside>
        <footer><p>Copyright notice and legal links go here</p></footer>
        </body></html>"#;

    #[test]
    fn extracts_article_stripping_boilerplate() {
        let a = extract_article(PAGE, "fallback");
        assert_eq!(a.title, "The Big Story & More");
        assert_eq!(a.paragraphs.len(), 3);
        assert!(a.text.contains("First paragraph"));
        assert!(a.text.contains("café society — and 'quotes' too."));
        for banned in ["navigation", "Home", "Related stories", "Copyright", "track", "evil"] {
            assert!(!a.text.contains(banned), "leaked: {banned}");
        }
        assert!(a.word_count > 25);
        assert_eq!(a.reading_minutes, 1);
        assert!(a.excerpt.starts_with("First paragraph"));
    }

    #[test]
    fn title_fallbacks() {
        let a = extract_article("<html><body><p>Some body text with enough words here.</p></body></html>", "Tab Title");
        assert_eq!(a.title, "Tab Title");
        let b = extract_article(
            "<title>Only Title</title><body><p>Body words go here in this paragraph.</p></body>",
            "Tab",
        );
        assert_eq!(b.title, "Only Title");
        let c = extract_article("<body><h1>Heading Title</h1><p>Body words go here in this paragraph.</p></body>", "");
        assert_eq!(c.title, "Heading Title");
    }

    #[test]
    fn no_article_region_uses_body_and_drops_short_menus() {
        let html = "<body><div>Menu</div><p>A real paragraph with quite a few words inside it.</p>\
                    <p>Another real paragraph also containing several words here.</p></body>";
        let a = extract_article(html, "t");
        assert_eq!(a.paragraphs.len(), 2);
    }

    #[test]
    fn wordcount_and_minutes() {
        let words = vec!["word"; 450].join(" ");
        let html = format!("<article><p>{words}</p></article>");
        let a = extract_article(&html, "t");
        assert_eq!(a.word_count, 450);
        assert_eq!(a.reading_minutes, 3); // ceil(450/200)
        let empty = extract_article("", "t");
        assert_eq!(empty.word_count, 0);
        assert_eq!(empty.reading_minutes, 0);
        assert_eq!(empty.title, "t");
    }

    #[test]
    fn entities() {
        assert_eq!(decode_entities("a &amp; b &lt;x&gt; &quot;q&quot;"), "a & b <x> \"q\"");
        assert_eq!(decode_entities("&#65;&#x42;&#39;"), "AB'");
        assert_eq!(decode_entities("fish &chips; shop"), "fish &chips; shop");
        assert_eq!(decode_entities("no entities"), "no entities");
        assert_eq!(decode_entities("a & b"), "a & b");
    }

    #[test]
    fn malformed_html_does_not_panic() {
        for html in ["<p>unclosed", "<<<>>>", "<script>never closed", "<p>\u{1f600} emoji paragraph with words here</p>", "plain text only, several words in a row"] {
            let a = extract_article(html, "t");
            let _ = a.word_count;
        }
        let a = extract_article("plain text only, several words in a row", "t");
        assert!(a.text.contains("plain text"));
    }
}
