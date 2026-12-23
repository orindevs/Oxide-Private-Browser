//! Bookmark tree: two roots (toolbar / other), folders nest arbitrarily.
//! Adding a bookmark is an explicit user action, so it is allowed from any
//! profile (as in Chrome/Firefox) — but only persistable URLs are stored,
//! and nothing is ever recorded implicitly from private/Tor browsing.

use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_i64, get_str, get_u64};
use crate::url_util::{is_persistable_url, normalize_url};
use serde_json::{json, Value};

pub const TOOLBAR_ID: u64 = 1;
pub const OTHER_ID: u64 = 2;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BookmarkKind {
    Folder,
    Bookmark { url: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BookmarkNode {
    pub id: u64,
    pub parent_id: u64, // 0 for roots
    pub title: String,
    pub kind: BookmarkKind,
    pub created_ms: i64,
    pub modified_ms: i64,
    pub tags: Vec<String>,
}
impl BookmarkNode {
    pub fn is_folder(&self) -> bool { matches!(self.kind, BookmarkKind::Folder) }
    pub fn url(&self) -> Option<&str> {
        match &self.kind { BookmarkKind::Bookmark { url } => Some(url), _ => None }
    }
}

#[derive(Debug, Clone)]
pub struct Bookmarks {
    nodes: Vec<BookmarkNode>, // insertion order = display order within a folder
    next_id: u64,
}

impl Default for Bookmarks {
    fn default() -> Self { Self::new() }
}

impl Bookmarks {
    pub fn new() -> Self {
        let root = |id, title: &str| BookmarkNode {
            id, parent_id: 0, title: title.to_string(), kind: BookmarkKind::Folder,
            created_ms: 0, modified_ms: 0, tags: Vec::new(),
        };
        Bookmarks {
            nodes: vec![root(TOOLBAR_ID, "Bookmarks Bar"), root(OTHER_ID, "Other Bookmarks")],
            next_id: OTHER_ID,
        }
    }
    pub fn nodes(&self) -> &[BookmarkNode] { &self.nodes }
    pub fn get(&self, id: u64) -> Option<&BookmarkNode> { self.nodes.iter().find(|n| n.id == id) }
    pub fn children(&self, parent_id: u64) -> Vec<&BookmarkNode> {
        self.nodes.iter().filter(|n| n.parent_id == parent_id).collect()
    }
    pub fn bookmark_count(&self) -> usize {
        self.nodes.iter().filter(|n| !n.is_folder()).count()
    }

    fn alloc(&mut self) -> u64 { self.next_id += 1; self.next_id }
    fn require_folder(&self, id: u64) -> Result<()> {
        match self.get(id) {
            Some(n) if n.is_folder() => Ok(()),
            Some(_) => Err(DataError::Invalid(format!("node {id} is not a folder"))),
            None => Err(DataError::NotFound(format!("folder {id}"))),
        }
    }

    pub fn add_folder(&mut self, parent_id: u64, title: &str, now_ms: i64) -> Result<u64> {
        self.require_folder(parent_id)?;
        let id = self.alloc();
        self.nodes.push(BookmarkNode {
            id, parent_id, title: clean_title(title, "New Folder"),
            kind: BookmarkKind::Folder, created_ms: now_ms, modified_ms: now_ms, tags: Vec::new(),
        });
        Ok(id)
    }

    pub fn add_bookmark(
        &mut self, parent_id: u64, title: &str, url: &str, now_ms: i64,
    ) -> Result<u64> {
        self.require_folder(parent_id)?;
        if !is_persistable_url(url) {
            return Err(DataError::Invalid(format!("url cannot be bookmarked: {url}")));
        }
        let id = self.alloc();
        self.nodes.push(BookmarkNode {
            id, parent_id,
            title: clean_title(title, url),
            kind: BookmarkKind::Bookmark { url: normalize_url(url) },
            created_ms: now_ms, modified_ms: now_ms, tags: Vec::new(),
        });
        Ok(id)
    }

    /// Find-or-create nested folders by path under `root_id` (import).
    pub fn ensure_folder_path(&mut self, root_id: u64, path: &[String], now_ms: i64) -> Result<u64> {
        self.require_folder(root_id)?;
        let mut parent = root_id;
        for name in path {
            let name = name.trim();
            if name.is_empty() { continue; }
            parent = match self.children(parent).into_iter()
                .find(|n| n.is_folder() && n.title.eq_ignore_ascii_case(name))
            {
                Some(n) => n.id,
                None => self.add_folder(parent, name, now_ms)?,
            };
        }
        Ok(parent)
    }

    pub fn rename(&mut self, id: u64, title: &str, now_ms: i64) -> Result<()> {
        if id == TOOLBAR_ID || id == OTHER_ID {
            return Err(DataError::Invalid("roots cannot be renamed".into()));
        }
        let n = self.nodes.iter_mut().find(|n| n.id == id)
            .ok_or_else(|| DataError::NotFound(format!("node {id}")))?;
        n.title = clean_title(title, &n.title.clone());
        n.modified_ms = now_ms;
        Ok(())
    }

    pub fn set_tags(&mut self, id: u64, tags: Vec<String>, now_ms: i64) -> Result<()> {
        let n = self.nodes.iter_mut().find(|n| n.id == id)
            .ok_or_else(|| DataError::NotFound(format!("node {id}")))?;
        let mut seen = Vec::new();
        for t in tags {
            let t = t.trim().to_ascii_lowercase();
            if !t.is_empty() && !seen.contains(&t) { seen.push(t); }
        }
        n.tags = seen;
        n.modified_ms = now_ms;
        Ok(())
    }

    /// Move a node into another folder. Refuses cycles and moving roots.
    pub fn move_node(&mut self, id: u64, new_parent_id: u64, now_ms: i64) -> Result<()> {
        if id == TOOLBAR_ID || id == OTHER_ID {
            return Err(DataError::Invalid("roots cannot be moved".into()));
        }
        self.require_folder(new_parent_id)?;
        if self.get(id).is_none() {
            return Err(DataError::NotFound(format!("node {id}")));
        }
        // cycle check: new parent must not be the node or its descendant
        let mut cursor = Some(new_parent_id);
        while let Some(c) = cursor {
            if c == id {
                return Err(DataError::Invalid("cannot move a folder into itself".into()));
            }
            cursor = self.get(c).map(|n| n.parent_id).filter(|&p| p != 0);
        }
        let n = self.nodes.iter_mut().find(|n| n.id == id).unwrap();
        n.parent_id = new_parent_id;
        n.modified_ms = now_ms;
        Ok(())
    }

    /// Remove a node; folders remove their whole subtree. Roots refuse.
    /// Returns number of nodes removed.
    pub fn remove(&mut self, id: u64) -> Result<usize> {
        if id == TOOLBAR_ID || id == OTHER_ID {
            return Err(DataError::Invalid("roots cannot be removed".into()));
        }
        if self.get(id).is_none() {
            return Err(DataError::NotFound(format!("node {id}")));
        }
        let mut doomed = vec![id];
        let mut i = 0;
        while i < doomed.len() {
            let parent = doomed[i];
            for n in &self.nodes {
                if n.parent_id == parent && !doomed.contains(&n.id) {
                    doomed.push(n.id);
                }
            }
            i += 1;
        }
        let before = self.nodes.len();
        self.nodes.retain(|n| !doomed.contains(&n.id));
        Ok(before - self.nodes.len())
    }

    pub fn find_by_url(&self, url: &str) -> Vec<&BookmarkNode> {
        let url = normalize_url(url);
        self.nodes.iter().filter(|n| n.url() == Some(url.as_str())).collect()
    }
    pub fn is_bookmarked(&self, url: &str) -> bool { !self.find_by_url(url).is_empty() }

    /// Star-toggle: removes all copies if bookmarked, else adds to toolbar.
    pub fn toggle(&mut self, title: &str, url: &str, now_ms: i64) -> Result<bool> {
        let ids: Vec<u64> = self.find_by_url(url).iter().map(|n| n.id).collect();
        if ids.is_empty() {
            self.add_bookmark(TOOLBAR_ID, title, url, now_ms)?;
            Ok(true)
        } else {
            for id in ids { self.remove(id)?; }
            Ok(false)
        }
    }

    pub fn search(&self, query: &str, limit: usize) -> Vec<&BookmarkNode> {
        let q = query.trim().to_ascii_lowercase();
        self.nodes.iter()
            .filter(|n| !n.is_folder())
            .filter(|n| q.is_empty()
                || n.title.to_ascii_lowercase().contains(&q)
                || n.url().unwrap_or("").to_ascii_lowercase().contains(&q)
                || n.tags.iter().any(|t| t.contains(&q)))
            .take(limit)
            .collect()
    }

    /// Folder path titles from root (exclusive) to the node's parent.
    pub fn folder_path(&self, id: u64) -> Vec<String> {
        let mut path = Vec::new();
        let mut cursor = self.get(id).map(|n| n.parent_id);
        while let Some(c) = cursor {
            if c == TOOLBAR_ID || c == OTHER_ID || c == 0 { break; }
            match self.get(c) {
                Some(n) => { path.push(n.title.clone()); cursor = Some(n.parent_id); }
                None => break,
            }
        }
        path.reverse();
        path
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "next_id": self.next_id,
            "nodes": self.nodes.iter().map(|n| json!({
                "id": n.id, "parent_id": n.parent_id, "title": n.title,
                "url": n.url(), "created_ms": n.created_ms,
                "modified_ms": n.modified_ms, "tags": n.tags,
            })).collect::<Vec<_>>(),
        })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let mut b = Bookmarks::new();
        let mut loaded: Vec<BookmarkNode> = Vec::new();
        for item in get_arr(v, "nodes") {
            let (Some(id), Some(parent_id)) = (get_u64(item, "id"), get_u64(item, "parent_id"))
            else { continue };
            if id == TOOLBAR_ID || id == OTHER_ID { continue; } // roots are canonical
            let kind = match get_str(item, "url") {
                Some(url) if is_persistable_url(url) => {
                    BookmarkKind::Bookmark { url: url.to_string() }
                }
                Some(_) => continue, // unpersistable url: drop the row
                None => BookmarkKind::Folder,
            };
            b.next_id = b.next_id.max(id);
            loaded.push(BookmarkNode {
                id, parent_id,
                title: get_str(item, "title").unwrap_or("").to_string(),
                kind,
                created_ms: get_i64(item, "created_ms").unwrap_or(0),
                modified_ms: get_i64(item, "modified_ms").unwrap_or(0),
                tags: get_arr(item, "tags").iter()
                    .filter_map(|t| t.as_str().map(str::to_string)).collect(),
            });
        }
        // Drop orphans (parent missing / not a folder) iteratively.
        loop {
            let folder_ids: Vec<u64> = b.nodes.iter().chain(&loaded)
                .filter(|n| n.is_folder()).map(|n| n.id).collect();
            let before = loaded.len();
            loaded.retain(|n| folder_ids.contains(&n.parent_id));
            if loaded.len() == before { break; }
        }
        b.nodes.extend(loaded);
        b.next_id = b.next_id.max(get_u64(v, "next_id").unwrap_or(0));
        b
    }
}

fn clean_title(title: &str, fallback: &str) -> String {
    let t = title.trim();
    if t.is_empty() { fallback.to_string() } else { t.to_string() }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;
    #[test]
    fn add_search_toggle() {
        let mut b = Bookmarks::new();
        assert_eq!(b.children(TOOLBAR_ID).len(), 0);
        let f = b.add_folder(TOOLBAR_ID, "Dev", T).unwrap();
        let id = b.add_bookmark(f, "Rust", "https://rust-lang.org/", T).unwrap();
        assert!(b.is_bookmarked("https://RUST-lang.org"));
        assert_eq!(b.search("rust", 10).len(), 1);
        assert_eq!(b.folder_path(id), vec!["Dev".to_string()]);
        assert!(!b.toggle("Rust", "https://rust-lang.org", T).unwrap());
        assert!(!b.is_bookmarked("https://rust-lang.org"));
        assert!(b.toggle("Rust", "https://rust-lang.org", T).unwrap());
        assert_eq!(b.children(TOOLBAR_ID).len(), 2); // folder + toggled bookmark
    }
    #[test]
    fn rejects_bad_urls_and_roots() {
        let mut b = Bookmarks::new();
        assert!(b.add_bookmark(TOOLBAR_ID, "x", "javascript:alert(1)", T).is_err());
        assert!(b.add_bookmark(999, "x", "https://a.com", T).is_err());
        let bm = b.add_bookmark(TOOLBAR_ID, "x", "https://a.com", T).unwrap();
        assert!(b.add_folder(bm, "no", T).is_err()); // parent must be folder
        assert!(b.remove(TOOLBAR_ID).is_err());
        assert!(b.rename(OTHER_ID, "no", T).is_err());
        assert!(b.move_node(TOOLBAR_ID, OTHER_ID, T).is_err());
    }
    #[test]
    fn move_cycle_and_subtree_remove() {
        let mut b = Bookmarks::new();
        let a = b.add_folder(TOOLBAR_ID, "A", T).unwrap();
        let inner = b.add_folder(a, "Inner", T).unwrap();
        b.add_bookmark(inner, "x", "https://a.com", T).unwrap();
        assert!(b.move_node(a, inner, T).is_err());
        assert!(b.move_node(a, a, T).is_err());
        b.move_node(inner, OTHER_ID, T).unwrap();
        assert_eq!(b.children(OTHER_ID).len(), 1);
        assert_eq!(b.remove(inner).unwrap(), 2); // folder + bookmark
        assert_eq!(b.bookmark_count(), 0);
    }
    #[test]
    fn ensure_path_reuses_case_insensitively_and_tags() {
        let mut b = Bookmarks::new();
        let p1 = b.ensure_folder_path(TOOLBAR_ID, &["Dev".into(), "Rust".into()], T).unwrap();
        let p2 = b.ensure_folder_path(TOOLBAR_ID, &["dev".into(), "rust".into()], T).unwrap();
        assert_eq!(p1, p2);
        let id = b.add_bookmark(p1, "x", "https://a.com", T).unwrap();
        b.set_tags(id, vec![" Rust ".into(), "rust".into(), "".into(), "Docs".into()], T).unwrap();
        assert_eq!(b.get(id).unwrap().tags, vec!["rust".to_string(), "docs".to_string()]);
        assert_eq!(b.search("docs", 10).len(), 1);
    }
    #[test]
    fn json_roundtrip_and_orphan_drop() {
        let mut b = Bookmarks::new();
        let f = b.add_folder(OTHER_ID, "F", T).unwrap();
        b.add_bookmark(f, "x", "https://a.com", T).unwrap();
        let back = Bookmarks::from_json(&b.to_json());
        assert_eq!(back.nodes(), b.nodes());
        let dirty = json!({"next_id": 50, "nodes": [
            {"id": 10, "parent_id": 999, "title": "orphan", "url": "https://a.com"},
            {"id": 11, "parent_id": 1, "title": "bad", "url": "data:text/html,x"},
            {"id": 12, "parent_id": 1, "title": "ok", "url": "https://ok.com"}
        ]});
        let b2 = Bookmarks::from_json(&dirty);
        assert_eq!(b2.bookmark_count(), 1);
        assert_eq!(b2.search("ok", 10)[0].title, "ok");
    }
}
