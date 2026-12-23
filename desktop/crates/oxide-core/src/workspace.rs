//! Tab groups + split view model (Phase 2 desktop parity basics).
//!
//! Engine-agnostic: the shell maps tab ids to CEF BrowserViews; this
//! module owns the grouping/split invariants so they are unit-testable
//! without CEF. Privacy rule matches the rest of core: assignments for
//! private/Tor tabs are memory-only and never serialised (a persisted
//! "private tab was in group X" would leak browsing structure), while
//! group definitions themselves (user-named, standard-profile chrome)
//! persist.

use crate::persist::{get_arr, get_bool, get_str, get_u64};
use crate::ProfileKind;
use serde_json::{json, Value};

pub const GROUP_COLORS: [&str; 6] = ["amber", "ember", "sage", "sky", "violet", "rose"];
pub const MAX_GROUPS: usize = 64;
pub const MAX_GROUP_NAME: usize = 40;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TabGroup {
    pub id: u64,
    pub name: String,
    pub color: String,
    pub collapsed: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Assignment {
    tab: u64,
    group: u64,
    ephemeral: bool, // private/Tor tab: never persisted
}

/// Two live tabs side by side. Ratio is the left pane's share.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SplitView {
    pub left: u64,
    pub right: u64,
    pub ratio: f32,
}
impl SplitView {
    pub fn new(left: u64, right: u64) -> Option<Self> {
        if left == right || left == 0 || right == 0 {
            return None;
        }
        Some(SplitView { left, right, ratio: 0.5 })
    }
    pub fn contains(&self, tab: u64) -> bool {
        self.left == tab || self.right == tab
    }
    pub fn other(&self, tab: u64) -> Option<u64> {
        if self.left == tab { Some(self.right) }
        else if self.right == tab { Some(self.left) }
        else { None }
    }
    pub fn swap(&mut self) {
        std::mem::swap(&mut self.left, &mut self.right);
        self.ratio = 1.0 - self.ratio;
    }
    pub fn set_ratio(&mut self, ratio: f32) {
        self.ratio = ratio.clamp(0.2, 0.8);
    }
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Workspace {
    groups: Vec<TabGroup>,
    assignments: Vec<Assignment>,
    split: Option<SplitView>,
    next_group: u64,
}

fn clean_name(name: &str, fallback: &str) -> String {
    let n: String = name.trim().chars().take(MAX_GROUP_NAME).collect();
    if n.is_empty() { fallback.to_string() } else { n }
}
fn clean_color(color: &str) -> String {
    if GROUP_COLORS.contains(&color) { color.to_string() } else { "amber".into() }
}

impl Workspace {
    pub fn new() -> Self { Self::default() }
    pub fn groups(&self) -> &[TabGroup] { &self.groups }
    pub fn group(&self, id: u64) -> Option<&TabGroup> {
        self.groups.iter().find(|g| g.id == id)
    }
    pub fn split(&self) -> Option<SplitView> { self.split }

    pub fn create_group(&mut self, name: &str, color: &str) -> Option<u64> {
        if self.groups.len() >= MAX_GROUPS {
            return None;
        }
        self.next_group += 1;
        let id = self.next_group;
        let fallback = format!("Group {id}");
        self.groups.push(TabGroup {
            id,
            name: clean_name(name, &fallback),
            color: clean_color(color),
            collapsed: false,
        });
        Some(id)
    }
    /// Re-insert a persisted group with its original id (session
    /// restore). Refuses id 0 and duplicates.
    pub fn restore_group(&mut self, id: u64, name: &str, color: &str, collapsed: bool) -> bool {
        if id == 0 || self.group(id).is_some() || self.groups.len() >= MAX_GROUPS {
            return false;
        }
        self.next_group = self.next_group.max(id);
        let fallback = format!("Group {id}");
        self.groups.push(TabGroup {
            id,
            name: clean_name(name, &fallback),
            color: clean_color(color),
            collapsed,
        });
        true
    }
    pub fn rename_group(&mut self, id: u64, name: &str) -> bool {
        match self.groups.iter_mut().find(|g| g.id == id) {
            Some(g) => { g.name = clean_name(name, &g.name.clone()); true }
            None => false,
        }
    }
    pub fn set_group_color(&mut self, id: u64, color: &str) -> bool {
        match self.groups.iter_mut().find(|g| g.id == id) {
            Some(g) => { g.color = clean_color(color); true }
            None => false,
        }
    }
    pub fn set_collapsed(&mut self, id: u64, collapsed: bool) -> bool {
        match self.groups.iter_mut().find(|g| g.id == id) {
            Some(g) => { g.collapsed = collapsed; true }
            None => false,
        }
    }
    /// Delete the group; its tabs become ungrouped (never closed).
    pub fn delete_group(&mut self, id: u64) -> bool {
        let before = self.groups.len();
        self.groups.retain(|g| g.id != id);
        if self.groups.len() == before {
            return false;
        }
        self.assignments.retain(|a| a.group != id);
        true
    }

    /// Assign a tab to a group (moving it out of any previous group).
    /// Private/Tor assignments are ephemeral by construction.
    pub fn assign(&mut self, tab: u64, group: u64, profile: ProfileKind) -> bool {
        if tab == 0 || self.group(group).is_none() {
            return false;
        }
        self.assignments.retain(|a| a.tab != tab);
        self.assignments.push(Assignment {
            tab,
            group,
            ephemeral: !profile.persists_to_disk(),
        });
        true
    }
    pub fn unassign(&mut self, tab: u64) -> bool {
        let before = self.assignments.len();
        self.assignments.retain(|a| a.tab != tab);
        self.assignments.len() != before
    }
    pub fn group_of(&self, tab: u64) -> Option<u64> {
        self.assignments.iter().find(|a| a.tab == tab).map(|a| a.group)
    }
    pub fn members(&self, group: u64) -> Vec<u64> {
        self.assignments.iter().filter(|a| a.group == group).map(|a| a.tab).collect()
    }

    /// Open split with `left`/`right`. Replaces any existing split.
    pub fn open_split(&mut self, left: u64, right: u64) -> bool {
        match SplitView::new(left, right) {
            Some(s) => { self.split = Some(s); true }
            None => false,
        }
    }
    pub fn close_split(&mut self) -> Option<SplitView> {
        self.split.take()
    }
    pub fn swap_split(&mut self) -> bool {
        match &mut self.split {
            Some(s) => { s.swap(); true }
            None => false,
        }
    }
    pub fn set_split_ratio(&mut self, ratio: f32) -> bool {
        match &mut self.split {
            Some(s) => { s.set_ratio(ratio); true }
            None => false,
        }
    }
    /// A tab closed: drop its assignment; if it was a split side, the
    /// split ends and the surviving tab is returned so the shell can
    /// activate it full-width.
    pub fn on_tab_closed(&mut self, tab: u64) -> Option<u64> {
        self.unassign(tab);
        if let Some(s) = self.split {
            if s.contains(tab) {
                self.split = None;
                return s.other(tab);
            }
        }
        None
    }
    /// Session restore reissues tab ids: remap assignments + split
    /// from persisted ids to live ids, dropping anything unmapped.
    pub fn remap_tab_ids(&mut self, map: &[(u64, u64)]) {
        let lookup = |id: u64| map.iter().find(|(o, _)| *o == id).map(|(_, n)| *n);
        self.assignments.retain_mut(|a| match lookup(a.tab) {
            Some(n) => { a.tab = n; true }
            None => false,
        });
        if let Some(sp) = self.split {
            self.split = match (lookup(sp.left), lookup(sp.right)) {
                (Some(l), Some(r)) => SplitView::new(l, r).map(|mut s| {
                    s.ratio = sp.ratio; s
                }),
                _ => None,
            };
        }
    }
    /// Drop assignments/split referencing tabs that no longer exist
    /// (session restore, crash recovery).
    pub fn prune(&mut self, live_tabs: &[u64]) {
        self.assignments.retain(|a| live_tabs.contains(&a.tab));
        if let Some(s) = self.split {
            if !live_tabs.contains(&s.left) || !live_tabs.contains(&s.right) {
                self.split = None;
            }
        }
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "next_group": self.next_group,
            "groups": self.groups.iter().map(|g| json!({
                "id": g.id, "name": g.name, "color": g.color,
                "collapsed": g.collapsed,
            })).collect::<Vec<_>>(),
            // Ephemeral (private/Tor) assignments deliberately absent.
            "assignments": self.assignments.iter()
                .filter(|a| !a.ephemeral)
                .map(|a| json!({"tab": a.tab, "group": a.group}))
                .collect::<Vec<_>>(),
            "split": self.split.map(|s| json!({
                "left": s.left, "right": s.right, "ratio": s.ratio,
            })),
        })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let mut w = Workspace::new();
        for item in get_arr(v, "groups").iter().take(MAX_GROUPS) {
            if let Some(id) = get_u64(item, "id") {
                if id == 0 || w.group(id).is_some() { continue; }
                w.next_group = w.next_group.max(id);
                let fallback = format!("Group {id}");
                w.groups.push(TabGroup {
                    id,
                    name: clean_name(get_str(item, "name").unwrap_or(""), &fallback),
                    color: clean_color(get_str(item, "color").unwrap_or("")),
                    collapsed: get_bool(item, "collapsed").unwrap_or(false),
                });
            }
        }
        w.next_group = w.next_group.max(get_u64(v, "next_group").unwrap_or(0));
        for item in get_arr(v, "assignments") {
            if let (Some(tab), Some(group)) = (get_u64(item, "tab"), get_u64(item, "group")) {
                if tab != 0 && w.group(group).is_some() && w.group_of(tab).is_none() {
                    w.assignments.push(Assignment { tab, group, ephemeral: false });
                }
            }
        }
        if let Some(s) = v.get("split") {
            if let (Some(l), Some(r)) = (get_u64(s, "left"), get_u64(s, "right")) {
                if let Some(mut split) = SplitView::new(l, r) {
                    if let Some(ratio) = s.get("ratio").and_then(|x| x.as_f64()) {
                        split.set_ratio(ratio as f32);
                    }
                    w.split = Some(split);
                }
            }
        }
        w
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn group_lifecycle() {
        let mut w = Workspace::new();
        let g = w.create_group("Research", "sky").unwrap();
        let g2 = w.create_group("", "not-a-color").unwrap();
        assert_eq!(w.group(g2).unwrap().name, format!("Group {g2}"));
        assert_eq!(w.group(g2).unwrap().color, "amber", "unknown color falls back");
        assert!(w.assign(10, g, ProfileKind::Standard));
        assert!(w.assign(11, g, ProfileKind::Standard));
        assert!(w.assign(11, g2, ProfileKind::Standard), "move between groups");
        assert_eq!(w.members(g), vec![10]);
        assert_eq!(w.group_of(11), Some(g2));
        assert!(!w.assign(12, 999, ProfileKind::Standard), "unknown group refused");
        assert!(w.rename_group(g, "  Deep dive  "));
        assert_eq!(w.group(g).unwrap().name, "Deep dive");
        assert!(w.set_collapsed(g, true) && w.group(g).unwrap().collapsed);
        assert!(w.delete_group(g));
        assert_eq!(w.group_of(10), None, "tabs ungrouped, not closed");
        assert!(!w.delete_group(g));
    }

    #[test]
    fn private_assignments_never_persisted() {
        let mut w = Workspace::new();
        let g = w.create_group("Work", "amber").unwrap();
        w.assign(1, g, ProfileKind::Standard);
        w.assign(2, g, ProfileKind::Private);
        w.assign(3, g, ProfileKind::Tor);
        let back = Workspace::from_json(&w.to_json());
        assert_eq!(back.members(g), vec![1]);
        assert_eq!(back.group(g).unwrap().name, "Work");
    }

    #[test]
    fn split_invariants() {
        let mut w = Workspace::new();
        assert!(!w.open_split(5, 5), "same tab both sides refused");
        assert!(!w.open_split(0, 5));
        assert!(w.open_split(5, 6));
        assert!(w.set_split_ratio(0.95));
        assert_eq!(w.split().unwrap().ratio, 0.8, "ratio clamped");
        assert!(w.swap_split());
        let s = w.split().unwrap();
        assert_eq!((s.left, s.right), (6, 5));
        assert!((s.ratio - 0.2).abs() < 1e-6);
        // Closing a split side ends split, survivor returned.
        assert_eq!(w.on_tab_closed(6), Some(5));
        assert!(w.split().is_none());
        assert_eq!(w.on_tab_closed(5), None);
    }

    #[test]
    fn prune_and_roundtrip() {
        let mut w = Workspace::new();
        let g = w.create_group("News", "rose").unwrap();
        w.assign(1, g, ProfileKind::Standard);
        w.assign(2, g, ProfileKind::Standard);
        w.open_split(1, 2);
        w.set_split_ratio(0.6);
        let back = Workspace::from_json(&w.to_json());
        assert_eq!(back, w);
        let mut w2 = back;
        w2.prune(&[1]);
        assert_eq!(w2.members(g), vec![1]);
        assert!(w2.split().is_none(), "split with dead side pruned");
    }

    #[test]
    fn remap_on_restore() {
        let mut w = Workspace::new();
        let g = w.create_group("Research", "sky").unwrap();
        w.assign(1, g, ProfileKind::Standard);
        w.assign(2, g, ProfileKind::Standard);
        w.assign(9, g, ProfileKind::Standard);
        w.open_split(1, 2);
        w.remap_tab_ids(&[(1, 101), (2, 102)]);
        assert_eq!(w.members(g), vec![101, 102], "unmapped assignment dropped");
        let sp = w.split().unwrap();
        assert_eq!((sp.left, sp.right), (101, 102));
    }
    #[test]
    fn load_guards() {
        let v = json!({
            "groups": [
                {"id": 0, "name": "zero"},
                {"id": 3, "name": "ok", "color": "evil", "collapsed": true},
                {"id": 3, "name": "dup"},
            ],
            "assignments": [
                {"tab": 1, "group": 3}, {"tab": 1, "group": 3},
                {"tab": 2, "group": 99}, {"tab": 0, "group": 3},
            ],
            "split": {"left": 4, "right": 4, "ratio": 9.0},
        });
        let w = Workspace::from_json(&v);
        assert_eq!(w.groups().len(), 1);
        assert_eq!(w.group(3).unwrap().color, "amber");
        assert_eq!(w.members(3), vec![1]);
        assert!(w.split().is_none());
    }
}
