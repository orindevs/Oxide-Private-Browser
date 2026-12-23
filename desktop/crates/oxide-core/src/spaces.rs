//! Spaces (Arc-style workspaces) + command palette search.
//!
//! A Space is a named, coloured set of tabs with its own active tab —
//! coarser than tab groups (workspace.rs), which live inside a space.
//! Definitions and standard-tab assignments persist; assignments for
//! private/Tor tabs are memory-only and never serialised, matching
//! the workspace module's privacy rule.
//!
//! The command palette is a fuzzy finder over items the shell
//! supplies (commands, open tabs, history, bookmarks). Scoring is
//! subsequence-based with word-start/consecutive bonuses — small,
//! deterministic, and unit-testable; it is not a learned ranker.
//!
//! Limits: max 32 spaces; palette search is O(items * title) and
//! intended for thousands of items, not a full-text index.

use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_str, get_u64, load_json, save_json};
use crate::ProfileKind;
use serde_json::{json, Value};
use std::path::Path;

pub const SPACE_COLORS: [&str; 8] =
    ["amber", "ember", "sage", "sky", "violet", "rose", "teal", "slate"];
pub const MAX_SPACES: usize = 32;
pub const MAX_SPACE_NAME: usize = 40;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Space {
    pub id: u64,
    pub name: String,
    pub color: String,
    pub icon: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Assignment {
    tab: u64,
    space: u64,
    ephemeral: bool, // private/Tor tab: never persisted
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Spaces {
    spaces: Vec<Space>,
    assignments: Vec<Assignment>,
    active: Option<u64>,
    next_id: u64,
}

fn clean_name(name: &str, fallback: &str) -> String {
    let n: String = name.trim().chars().take(MAX_SPACE_NAME).collect();
    if n.is_empty() { fallback.to_string() } else { n }
}
fn clean_color(color: &str) -> String {
    if SPACE_COLORS.contains(&color) { color.into() } else { "amber".into() }
}

impl Spaces {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn list(&self) -> &[Space] {
        &self.spaces
    }
    pub fn get(&self, id: u64) -> Option<&Space> {
        self.spaces.iter().find(|s| s.id == id)
    }
    pub fn active(&self) -> Option<&Space> {
        self.active.and_then(|id| self.get(id))
    }

    pub fn create(&mut self, name: &str, color: &str, icon: &str) -> Result<u64> {
        if self.spaces.len() >= MAX_SPACES {
            return Err(DataError::Invalid(format!("at most {MAX_SPACES} spaces")));
        }
        self.next_id += 1;
        let id = self.next_id;
        self.spaces.push(Space {
            id,
            name: clean_name(name, &format!("Space {id}")),
            color: clean_color(color),
            icon: if icon.trim().is_empty() { "circle".into() } else { icon.trim().into() },
        });
        if self.active.is_none() {
            self.active = Some(id);
        }
        Ok(id)
    }

    pub fn rename(&mut self, id: u64, name: &str) -> Result<()> {
        let s = self
            .spaces
            .iter_mut()
            .find(|s| s.id == id)
            .ok_or_else(|| DataError::NotFound(format!("space {id}")))?;
        s.name = clean_name(name, &s.name.clone());
        Ok(())
    }
    pub fn recolor(&mut self, id: u64, color: &str) -> Result<()> {
        let s = self
            .spaces
            .iter_mut()
            .find(|s| s.id == id)
            .ok_or_else(|| DataError::NotFound(format!("space {id}")))?;
        s.color = clean_color(color);
        Ok(())
    }

    /// Delete a space; its tabs become unassigned (shell decides
    /// whether to close or move them). Active falls to the first
    /// remaining space.
    pub fn delete(&mut self, id: u64) -> Result<()> {
        let before = self.spaces.len();
        self.spaces.retain(|s| s.id != id);
        if self.spaces.len() == before {
            return Err(DataError::NotFound(format!("space {id}")));
        }
        self.assignments.retain(|a| a.space != id);
        if self.active == Some(id) {
            self.active = self.spaces.first().map(|s| s.id);
        }
        Ok(())
    }

    pub fn set_active(&mut self, id: u64) -> Result<()> {
        if self.get(id).is_none() {
            return Err(DataError::NotFound(format!("space {id}")));
        }
        self.active = Some(id);
        Ok(())
    }

    /// Assign a tab to a space (moving it if it was elsewhere).
    /// Private/Tor tabs are assigned in memory only.
    pub fn assign_tab(&mut self, tab: u64, space: u64, profile: ProfileKind) -> Result<()> {
        if self.get(space).is_none() {
            return Err(DataError::NotFound(format!("space {space}")));
        }
        self.assignments.retain(|a| a.tab != tab);
        self.assignments.push(Assignment {
            tab,
            space,
            ephemeral: !profile.persists_to_disk(),
        });
        Ok(())
    }
    pub fn unassign_tab(&mut self, tab: u64) {
        self.assignments.retain(|a| a.tab != tab);
    }
    pub fn space_of_tab(&self, tab: u64) -> Option<u64> {
        self.assignments.iter().find(|a| a.tab == tab).map(|a| a.space)
    }
    pub fn tabs_in(&self, space: u64) -> Vec<u64> {
        self.assignments
            .iter()
            .filter(|a| a.space == space)
            .map(|a| a.tab)
            .collect()
    }

    // ---------------------------------------------------------- persist
    pub fn to_json(&self) -> Value {
        json!({
            "next_id": self.next_id,
            "active": self.active,
            "spaces": self.spaces.iter().map(|s| json!({
                "id": s.id, "name": s.name, "color": s.color, "icon": s.icon,
            })).collect::<Vec<_>>(),
            // Ephemeral (private/Tor) assignments are NEVER written.
            "assignments": self.assignments.iter().filter(|a| !a.ephemeral).map(|a| json!({
                "tab": a.tab, "space": a.space,
            })).collect::<Vec<_>>(),
        })
    }

    pub fn from_json(v: &Value) -> Self {
        let mut out = Spaces::default();
        for s in get_arr(v, "spaces") {
            let Some(id) = get_u64(s, "id").filter(|&i| i > 0) else { continue };
            if out.spaces.len() >= MAX_SPACES || out.get(id).is_some() {
                continue;
            }
            out.next_id = out.next_id.max(id);
            out.spaces.push(Space {
                id,
                name: clean_name(get_str(s, "name").unwrap_or(""), "Space"),
                color: clean_color(get_str(s, "color").unwrap_or("")),
                icon: get_str(s, "icon").unwrap_or("circle").to_string(),
            });
        }
        for a in get_arr(v, "assignments") {
            if let (Some(tab), Some(space)) = (get_u64(a, "tab"), get_u64(a, "space")) {
                if out.get(space).is_some() && out.space_of_tab(tab).is_none() {
                    out.assignments.push(Assignment { tab, space, ephemeral: false });
                }
            }
        }
        out.active = get_u64(v, "active")
            .filter(|id| out.get(*id).is_some())
            .or_else(|| out.spaces.first().map(|s| s.id));
        out.next_id = out.next_id.max(get_u64(v, "next_id").unwrap_or(0));
        out
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        save_json(path, &self.to_json())
    }
    pub fn load(path: &Path) -> Result<Self> {
        Ok(Self::from_json(&load_json(path)?.data))
    }
}

// --------------------------------------------------------- command palette

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PaletteKind {
    Command,
    Tab,
    History,
    Bookmark,
}

impl PaletteKind {
    pub fn label(self) -> &'static str {
        match self {
            PaletteKind::Command => "command",
            PaletteKind::Tab => "tab",
            PaletteKind::History => "history",
            PaletteKind::Bookmark => "bookmark",
        }
    }
    /// Tie-break priority at equal score: commands, then open tabs,
    /// then bookmarks, then history.
    fn priority(self) -> u8 {
        match self {
            PaletteKind::Command => 0,
            PaletteKind::Tab => 1,
            PaletteKind::Bookmark => 2,
            PaletteKind::History => 3,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PaletteItem {
    pub kind: PaletteKind,
    /// Stable id the shell acts on: command id, tab id, or URL.
    pub id: String,
    pub title: String,
    pub subtitle: String,
}

impl PaletteItem {
    pub fn command(id: &str, title: &str) -> Self {
        PaletteItem { kind: PaletteKind::Command, id: id.into(), title: title.into(), subtitle: String::new() }
    }
    pub fn tab(tab_id: u64, title: &str, url: &str) -> Self {
        PaletteItem { kind: PaletteKind::Tab, id: tab_id.to_string(), title: title.into(), subtitle: url.into() }
    }
    pub fn history(url: &str, title: &str) -> Self {
        PaletteItem { kind: PaletteKind::History, id: url.into(), title: title.into(), subtitle: url.into() }
    }
    pub fn bookmark(url: &str, title: &str) -> Self {
        PaletteItem { kind: PaletteKind::Bookmark, id: url.into(), title: title.into(), subtitle: url.into() }
    }
}

/// Built-in palette commands (ids are the shell's action names).
pub fn builtin_commands() -> Vec<PaletteItem> {
    [
        ("new-tab", "New Tab"),
        ("new-private-tab", "New Private Tab"),
        ("new-tor-tab", "New Tor Tab"),
        ("close-tab", "Close Tab"),
        ("reopen-closed-tab", "Reopen Closed Tab"),
        ("history", "Open History"),
        ("bookmarks", "Open Bookmarks"),
        ("downloads", "Open Downloads"),
        ("settings", "Open Settings"),
        ("reader-mode", "Toggle Reader Mode"),
        ("translate-page", "Translate Page"),
        ("vault", "Open Password Vault"),
        ("shield", "Toggle Shield for This Site"),
        ("split-view", "Toggle Split View"),
        ("new-space", "New Space"),
        ("new-container-tab", "New Container Tab"),
        ("extensions", "Manage Extensions"),
        ("clear-browsing-data", "Clear Browsing Data"),
    ]
    .iter()
    .map(|(id, title)| PaletteItem::command(id, title))
    .collect()
}

/// Fuzzy subsequence score; `None` when `query` is not a subsequence
/// of `target` (case-insensitive). Bonuses: start-of-string,
/// word-start (after space/-/_//.), consecutive runs, exact-case.
/// Penalties: gaps and unmatched tail length.
pub fn fuzzy_score(query: &str, target: &str) -> Option<i32> {
    let q: Vec<char> = query.chars().collect();
    if q.is_empty() {
        return Some(0);
    }
    let t: Vec<char> = target.chars().collect();
    let mut score: i32 = 0;
    let mut ti = 0usize;
    let mut prev_matched = false;
    for (qi, qc) in q.iter().enumerate() {
        let mut found = false;
        while ti < t.len() {
            let tc = t[ti];
            if tc.to_lowercase().eq(qc.to_lowercase()) {
                score += 10;
                if tc == *qc {
                    score += 1;
                }
                if ti == 0 {
                    score += 15;
                } else if matches!(t[ti - 1], ' ' | '-' | '_' | '/' | '.' | ':') {
                    score += 12;
                }
                if prev_matched {
                    score += 8;
                }
                if qi == 0 {
                    score -= ti as i32; // late first match is worse
                }
                prev_matched = true;
                ti += 1;
                found = true;
                break;
            }
            score -= 1; // gap
            prev_matched = false;
            ti += 1;
        }
        if !found {
            return None;
        }
    }
    // Prefer shorter targets (less unmatched tail).
    score -= ((t.len() - ti) / 4) as i32;
    Some(score)
}

/// Search palette items: title scored, subtitle scored at a discount,
/// best of the two. Empty query returns items in priority order
/// (commands first) — the palette's resting state.
pub fn search_palette<'a>(query: &str, items: &'a [PaletteItem], limit: usize) -> Vec<(i32, &'a PaletteItem)> {
    let query = query.trim();
    let mut scored: Vec<(i32, &PaletteItem)> = items
        .iter()
        .filter_map(|item| {
            if query.is_empty() {
                return Some((0, item));
            }
            let kind_bonus = match item.kind {
                PaletteKind::Command => 15,
                PaletteKind::Tab => 10,
                PaletteKind::Bookmark => 5,
                PaletteKind::History => 0,
            };
            let title = fuzzy_score(query, &item.title).map(|s| s + kind_bonus);
            let subtitle = fuzzy_score(query, &item.subtitle).map(|s| s - 20);
            match (title, subtitle) {
                (Some(a), Some(b)) => Some((a.max(b), item)),
                (Some(a), None) => Some((a, item)),
                (None, Some(b)) => Some((b, item)),
                (None, None) => None,
            }
        })
        .collect();
    scored.sort_by(|a, b| {
        b.0.cmp(&a.0)
            .then(a.1.kind.priority().cmp(&b.1.kind.priority()))
            .then(a.1.title.len().cmp(&b.1.title.len()))
            .then(a.1.title.cmp(&b.1.title))
    });
    scored.truncate(limit);
    scored
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spaces_crud_and_assignment() {
        let mut s = Spaces::new();
        let personal = s.create("Personal", "amber", "person").unwrap();
        let work = s.create("Work", "sky", "briefcase").unwrap();
        assert_eq!(s.active().unwrap().id, personal);
        s.set_active(work).unwrap();
        assert_eq!(s.active().unwrap().name, "Work");
        s.assign_tab(1, personal, ProfileKind::Standard).unwrap();
        s.assign_tab(2, work, ProfileKind::Standard).unwrap();
        s.assign_tab(2, personal, ProfileKind::Standard).unwrap(); // move
        assert_eq!(s.tabs_in(personal), vec![1, 2]);
        assert_eq!(s.space_of_tab(2), Some(personal));
        s.unassign_tab(1);
        assert_eq!(s.space_of_tab(1), None);
        s.rename(work, "Job").unwrap();
        s.recolor(work, "bogus").unwrap();
        assert_eq!(s.get(work).unwrap().color, "amber");
        assert!(s.assign_tab(9, 999, ProfileKind::Standard).is_err());
        // Deleting the active space falls back and unassigns its tabs.
        s.delete(work).unwrap();
        assert_eq!(s.active().unwrap().id, personal);
        assert!(s.delete(work).is_err());
    }

    #[test]
    fn private_assignments_never_persist() {
        let mut s = Spaces::new();
        let space = s.create("Personal", "amber", "person").unwrap();
        s.assign_tab(1, space, ProfileKind::Standard).unwrap();
        s.assign_tab(2, space, ProfileKind::Private).unwrap();
        s.assign_tab(3, space, ProfileKind::Tor).unwrap();
        let json = s.to_json().to_string();
        let restored = Spaces::from_json(&s.to_json());
        assert_eq!(restored.tabs_in(space), vec![1]);
        assert!(!json.contains("\"tab\":2") && !json.contains("\"tab\":3"));
        // Definitions + active survive.
        assert_eq!(restored.active().unwrap().id, space);
    }

    #[test]
    fn fuzzy_scoring() {
        assert!(fuzzy_score("", "anything").is_some());
        assert!(fuzzy_score("xyz", "example").is_none());
        // Word-start beats mid-word; consecutive beats scattered.
        assert!(fuzzy_score("nt", "New Tab") > fuzzy_score("nt", "internet"));
        assert!(fuzzy_score("hist", "History") > fuzzy_score("hist", "this thing"));
        // Case-insensitive, exact case slightly better.
        assert!(fuzzy_score("HIST", "History").is_some());
        assert!(fuzzy_score("History", "History") > fuzzy_score("history", "History"));
    }

    #[test]
    fn palette_search_mixes_kinds() {
        let mut items = builtin_commands();
        items.push(PaletteItem::tab(7, "Rust Browser News", "https://news.example/rust"));
        items.push(PaletteItem::history("https://example.com/history-of-rust", "History of Rust"));
        items.push(PaletteItem::bookmark("https://example.com", "Example"));
        let results = search_palette("hist", &items, 10);
        assert!(!results.is_empty());
        // "Open History" command should outrank the history entry.
        assert_eq!(results[0].1.id, "history");
        assert!(results.iter().any(|(_, i)| i.kind == PaletteKind::History));
        // Subtitle (URL) matches count too.
        let by_url = search_palette("news.example", &items, 10);
        assert!(by_url.iter().any(|(_, i)| i.kind == PaletteKind::Tab));
        // Empty query: commands first, limit honoured.
        let resting = search_palette("", &items, 3);
        assert_eq!(resting.len(), 3);
        assert!(resting.iter().all(|(_, i)| i.kind == PaletteKind::Command));
        // No match.
        assert!(search_palette("qqqqzz", &items, 10).is_empty());
    }

    #[test]
    fn persist_roundtrip_file() {
        let mut s = Spaces::new();
        let a = s.create("Personal", "amber", "person").unwrap();
        s.assign_tab(5, a, ProfileKind::Standard).unwrap();
        let dir = std::env::temp_dir().join(format!("oxide-spaces-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("spaces.json");
        s.save(&path).unwrap();
        assert_eq!(Spaces::load(&path).unwrap(), s);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
