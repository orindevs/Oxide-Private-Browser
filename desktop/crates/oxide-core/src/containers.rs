//! Containers (Firefox-style isolated identities): named, coloured
//! buckets with their own cookie/storage partition in the shell
//! (`ProfileKind::Container(id)`), plus host assignment rules so e.g.
//! banking sites always open in the Banking container.
//!
//! This module owns definitions + rules only; storage partitioning is
//! the engine's job. Rules match on host only (never path/query, which
//! would leak browsing detail into a persisted rule): an exact host
//! (`bank.example`) or a suffix wildcard (`*.example.com`, matching
//! subdomains at any depth but not the bare domain). Longest match
//! wins; exact beats wildcard at equal length.
//!
//! Limits: max 32 containers / 512 rules, names 40 chars. Assignments
//! are advisory routing for the shell, not a security boundary by
//! themselves — the partition is.

use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_i64, get_str, get_u64, load_json, save_json};
use crate::url_util::host_of;
use serde_json::{json, Value};
use std::path::Path;

pub const CONTAINER_COLORS: [&str; 8] =
    ["amber", "ember", "sage", "sky", "violet", "rose", "teal", "slate"];
pub const MAX_CONTAINERS: usize = 32;
pub const MAX_RULES: usize = 512;
pub const MAX_NAME: usize = 40;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Container {
    pub id: u32,
    pub name: String,
    pub color: String,
    pub icon: String,
    pub created_ms: i64,
    /// Temporary containers (Firefox Temporary Containers parity) are
    /// deleted — with their storage partition, by the shell — when they
    /// expire or their last tab closes. Defaults false for old files.
    pub temporary: bool,
    /// Expiry for temporary containers; `None` = until last tab closes.
    pub expires_ms: Option<i64>,
}

/// Default lifetime of a temporary container created without a TTL
/// choice: long enough for a task, short enough to not linger.
pub const DEFAULT_TEMP_TTL_MS: i64 = 24 * 60 * 60 * 1000;

/// What the shell should do with a navigation, given the container the
/// current tab is in (`None` = standard profile).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RouteDecision {
    /// No rule, or the rule already matches the current container.
    Stay,
    /// A domain rule assigns this site to another container: open
    /// there instead (auto-open in container).
    OpenIn(u32),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HostRule {
    /// Normalised pattern: `bank.example` or `*.example.com`.
    pub pattern: String,
    pub container_id: u32,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Containers {
    containers: Vec<Container>,
    rules: Vec<HostRule>,
    next_id: u32,
}

fn clean_name(name: &str, fallback: &str) -> String {
    let n: String = name.trim().chars().take(MAX_NAME).collect();
    if n.is_empty() { fallback.to_string() } else { n }
}
fn clean_color(color: &str) -> String {
    if CONTAINER_COLORS.contains(&color) { color.into() } else { "amber".into() }
}

/// Normalise + validate a host pattern. Accepts a bare host, a
/// `*.suffix` wildcard, or a full URL (host is extracted).
pub fn normalize_pattern(input: &str) -> Result<String> {
    let raw = input.trim().to_ascii_lowercase();
    let raw = raw.strip_suffix('.').unwrap_or(&raw);
    let (wildcard, host) = match raw.strip_prefix("*.") {
        Some(rest) => (true, rest.to_string()),
        None => (false, host_of(&raw).unwrap_or_else(|| {
            raw.split(['/', '?', '#', ':']).next().unwrap_or("").to_string()
        })),
    };
    let host = host.trim_end_matches('.');
    let valid = !host.is_empty()
        && host.contains('.')
        && !host.starts_with('.')
        && !host.ends_with('.')
        && !host.contains("..")
        && host.chars().all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-')
        && host.split('.').all(|label| {
            !label.is_empty() && !label.starts_with('-') && !label.ends_with('-')
        });
    if !valid {
        return Err(DataError::Invalid(format!("bad host pattern: {input}")));
    }
    Ok(if wildcard { format!("*.{host}") } else { host.to_string() })
}

/// Does `pattern` (already normalised) match `host` (lowercase)?
pub fn pattern_matches(pattern: &str, host: &str) -> bool {
    match pattern.strip_prefix("*.") {
        Some(suffix) => {
            host.len() > suffix.len() + 1
                && host.ends_with(suffix)
                && host.as_bytes()[host.len() - suffix.len() - 1] == b'.'
        }
        None => pattern == host,
    }
}

impl Containers {
    pub fn new() -> Self {
        Self::default()
    }

    /// Personal / Work / Banking starter set (shell seeds on first run).
    pub fn with_defaults(now_ms: i64) -> Self {
        let mut c = Self::new();
        let _ = c.create("Personal", "amber", "person", now_ms);
        let _ = c.create("Work", "sky", "briefcase", now_ms);
        let _ = c.create("Banking", "sage", "shield", now_ms);
        c
    }

    pub fn list(&self) -> &[Container] {
        &self.containers
    }
    pub fn rules(&self) -> &[HostRule] {
        &self.rules
    }
    pub fn get(&self, id: u32) -> Option<&Container> {
        self.containers.iter().find(|c| c.id == id)
    }
    fn get_mut(&mut self, id: u32) -> Result<&mut Container> {
        self.containers
            .iter_mut()
            .find(|c| c.id == id)
            .ok_or_else(|| DataError::NotFound(format!("container {id}")))
    }

    pub fn create(&mut self, name: &str, color: &str, icon: &str, now_ms: i64) -> Result<u32> {
        if self.containers.len() >= MAX_CONTAINERS {
            return Err(DataError::Invalid(format!("at most {MAX_CONTAINERS} containers")));
        }
        self.next_id += 1;
        let id = self.next_id;
        self.containers.push(Container {
            id,
            name: clean_name(name, &format!("Container {id}")),
            color: clean_color(color),
            icon: if icon.trim().is_empty() { "circle".into() } else { icon.trim().into() },
            created_ms: now_ms,
            temporary: false,
            expires_ms: None,
        });
        Ok(id)
    }

    /// Create a temporary container. `ttl_ms` <= 0 means "until the
    /// shell reports its last tab closed" (no clock expiry).
    pub fn create_temporary(
        &mut self,
        name: &str,
        color: &str,
        icon: &str,
        now_ms: i64,
        ttl_ms: i64,
    ) -> Result<u32> {
        let id = self.create(name, color, icon, now_ms)?;
        let c = self.get_mut(id)?;
        c.temporary = true;
        c.expires_ms = if ttl_ms > 0 { Some(now_ms.saturating_add(ttl_ms)) } else { None };
        Ok(id)
    }

    pub fn is_temporary(&self, id: u32) -> bool {
        self.get(id).map_or(false, |c| c.temporary)
    }
    pub fn temporary_containers(&self) -> Vec<&Container> {
        self.containers.iter().filter(|c| c.temporary).collect()
    }
    /// Push a temporary container's expiry out (activity in its tabs).
    /// False for permanent/unknown containers.
    pub fn extend_temporary(&mut self, id: u32, now_ms: i64, ttl_ms: i64) -> bool {
        match self.containers.iter_mut().find(|c| c.id == id && c.temporary) {
            Some(c) => {
                c.expires_ms = Some(now_ms.saturating_add(ttl_ms.max(1)));
                true
            }
            None => false,
        }
    }
    /// Keep a temporary container permanently (user pinned it).
    pub fn promote_to_permanent(&mut self, id: u32) -> Result<()> {
        let c = self.get_mut(id)?;
        c.temporary = false;
        c.expires_ms = None;
        Ok(())
    }
    /// Temporary containers whose clock expiry has passed. The shell
    /// closes their tabs, wipes partitions, then calls `delete` (or
    /// `purge_expired` when no tabs are open).
    pub fn expired_temporary(&self, now_ms: i64) -> Vec<u32> {
        self.containers
            .iter()
            .filter(|c| c.temporary && c.expires_ms.map_or(false, |e| e <= now_ms))
            .map(|c| c.id)
            .collect()
    }
    /// Delete every expired temporary container (and its rules).
    /// Returns the deleted ids so the shell can wipe partitions.
    pub fn purge_expired(&mut self, now_ms: i64) -> Vec<u32> {
        let expired = self.expired_temporary(now_ms);
        for id in &expired {
            let _ = self.delete(*id);
        }
        expired
    }
    /// Last tab of a temporary container closed: delete it now,
    /// whatever its clock expiry. False if permanent/unknown (a
    /// permanent container must never vanish on tab close).
    pub fn close_temporary(&mut self, id: u32) -> bool {
        if self.is_temporary(id) {
            self.delete(id).is_ok()
        } else {
            false
        }
    }

    pub fn rename(&mut self, id: u32, name: &str) -> Result<()> {
        let c = self.get_mut(id)?;
        c.name = clean_name(name, &c.name.clone());
        Ok(())
    }
    pub fn recolor(&mut self, id: u32, color: &str) -> Result<()> {
        self.get_mut(id)?.color = clean_color(color);
        Ok(())
    }
    pub fn set_icon(&mut self, id: u32, icon: &str) -> Result<()> {
        if !icon.trim().is_empty() {
            self.get_mut(id)?.icon = icon.trim().into();
        }
        Ok(())
    }

    /// Delete a container and every rule pointing at it. (The shell is
    /// responsible for closing/migrating its tabs and wiping its
    /// storage partition.)
    pub fn delete(&mut self, id: u32) -> Result<()> {
        let before = self.containers.len();
        self.containers.retain(|c| c.id != id);
        if self.containers.len() == before {
            return Err(DataError::NotFound(format!("container {id}")));
        }
        self.rules.retain(|r| r.container_id != id);
        Ok(())
    }

    /// Assign a host pattern to a container. Re-assigning the same
    /// pattern moves it (one container per pattern, never ambiguous).
    pub fn assign_host(&mut self, container_id: u32, pattern: &str) -> Result<String> {
        if self.get(container_id).is_none() {
            return Err(DataError::NotFound(format!("container {container_id}")));
        }
        let pattern = normalize_pattern(pattern)?;
        if let Some(rule) = self.rules.iter_mut().find(|r| r.pattern == pattern) {
            rule.container_id = container_id;
            return Ok(pattern);
        }
        if self.rules.len() >= MAX_RULES {
            return Err(DataError::Invalid(format!("at most {MAX_RULES} host rules")));
        }
        self.rules.push(HostRule { pattern: pattern.clone(), container_id });
        Ok(pattern)
    }

    /// Assign a whole domain (bare host AND all subdomains) to a
    /// container: stores the exact + `*.domain` rule pair, which is
    /// what "always open example.com in Work" means to a user.
    pub fn assign_domain(&mut self, container_id: u32, domain: &str) -> Result<()> {
        let exact = normalize_pattern(domain)?;
        let bare = exact.strip_prefix("*.").unwrap_or(&exact).to_string();
        self.assign_host(container_id, &bare)?;
        self.assign_host(container_id, &format!("*.{bare}"))?;
        Ok(())
    }
    /// Remove both halves of an `assign_domain` pair.
    pub fn unassign_domain(&mut self, domain: &str) -> Result<usize> {
        let exact = normalize_pattern(domain)?;
        let bare = exact.strip_prefix("*.").unwrap_or(&exact).to_string();
        let mut removed = 0;
        if self.unassign_host(&bare)? { removed += 1; }
        if self.unassign_host(&format!("*.{bare}"))? { removed += 1; }
        Ok(removed)
    }

    /// Auto-open decision for a navigation from `current` container.
    pub fn route(&self, url: &str, current: Option<u32>) -> RouteDecision {
        match self.container_for_url(url) {
            Some(id) if Some(id) != current => RouteDecision::OpenIn(id),
            _ => RouteDecision::Stay,
        }
    }

    pub fn unassign_host(&mut self, pattern: &str) -> Result<bool> {
        let pattern = normalize_pattern(pattern)?;
        let before = self.rules.len();
        self.rules.retain(|r| r.pattern != pattern);
        Ok(self.rules.len() != before)
    }

    pub fn rules_for(&self, container_id: u32) -> Vec<&HostRule> {
        self.rules.iter().filter(|r| r.container_id == container_id).collect()
    }

    /// Routing decision for a URL: longest matching pattern wins,
    /// exact beats wildcard. `None` = default (standard) profile.
    pub fn container_for_url(&self, url: &str) -> Option<u32> {
        let host = host_of(url)?;
        self.container_for_host(&host)
    }
    pub fn container_for_host(&self, host: &str) -> Option<u32> {
        let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
        self.rules
            .iter()
            .filter(|r| pattern_matches(&r.pattern, &host))
            .max_by_key(|r| {
                let exact = !r.pattern.starts_with("*.");
                (r.pattern.trim_start_matches("*.").len(), exact)
            })
            .map(|r| r.container_id)
    }

    // ---------------------------------------------------------- persist
    pub fn to_json(&self) -> Value {
        json!({
            "next_id": self.next_id,
            "containers": self.containers.iter().map(|c| json!({
                "id": c.id, "name": c.name, "color": c.color,
                "icon": c.icon, "created_ms": c.created_ms,
                "temporary": c.temporary, "expires_ms": c.expires_ms,
            })).collect::<Vec<_>>(),
            "rules": self.rules.iter().map(|r| json!({
                "pattern": r.pattern, "container_id": r.container_id,
            })).collect::<Vec<_>>(),
        })
    }

    pub fn from_json(v: &Value) -> Self {
        let mut out = Containers::default();
        for c in get_arr(v, "containers") {
            let Some(id) = get_u64(c, "id").filter(|&i| i > 0 && i <= u32::MAX as u64) else {
                continue;
            };
            if out.containers.len() >= MAX_CONTAINERS || out.get(id as u32).is_some() {
                continue;
            }
            out.next_id = out.next_id.max(id as u32);
            out.containers.push(Container {
                id: id as u32,
                name: clean_name(get_str(c, "name").unwrap_or(""), "Container"),
                color: clean_color(get_str(c, "color").unwrap_or("")),
                icon: get_str(c, "icon").unwrap_or("circle").to_string(),
                created_ms: get_i64(c, "created_ms").unwrap_or(0),
                // Missing in old files = permanent container.
                temporary: crate::persist::get_bool(c, "temporary").unwrap_or(false),
                expires_ms: get_i64(c, "expires_ms"),
            });
        }
        for r in get_arr(v, "rules") {
            let (Some(p), Some(cid)) = (get_str(r, "pattern"), get_u64(r, "container_id")) else {
                continue;
            };
            // Drop rules that are malformed or point at a dead container.
            if out.rules.len() < MAX_RULES
                && out.get(cid as u32).is_some()
                && normalize_pattern(p).map_or(false, |n| n == p)
                && !out.rules.iter().any(|x| x.pattern == p)
            {
                out.rules.push(HostRule { pattern: p.to_string(), container_id: cid as u32 });
            }
        }
        out.next_id = out.next_id.max(get_u64(v, "next_id").unwrap_or(0) as u32);
        out
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        save_json(path, &self.to_json())
    }
    pub fn load(path: &Path) -> Result<Self> {
        Ok(Self::from_json(&load_json(path)?.data))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crud_and_defaults() {
        let mut c = Containers::with_defaults(100);
        assert_eq!(c.list().len(), 3);
        assert_eq!(c.list()[2].name, "Banking");
        let id = c.create("  Shopping  ", "not-a-color", "", 101).unwrap();
        assert_eq!(c.get(id).unwrap().name, "Shopping");
        assert_eq!(c.get(id).unwrap().color, "amber"); // invalid colour falls back
        c.rename(id, "Deals").unwrap();
        c.recolor(id, "rose").unwrap();
        assert_eq!(c.get(id).unwrap().color, "rose");
        assert!(c.rename(999, "x").is_err());
        c.delete(id).unwrap();
        assert!(c.get(id).is_none());
        assert!(c.delete(id).is_err());
        // Ids are never reused after deletion.
        assert_ne!(c.create("Again", "sky", "x", 102).unwrap(), id);
    }

    #[test]
    fn host_rules_routing() {
        let mut c = Containers::with_defaults(0);
        let (work, bank) = (c.list()[1].id, c.list()[2].id);
        c.assign_host(bank, "https://Bank.Example.com/login?x=1").unwrap();
        c.assign_host(work, "*.example.com").unwrap();
        c.assign_host(bank, "*.bank.example.com").unwrap();
        // Exact beats wildcard; longest suffix wins.
        assert_eq!(c.container_for_url("https://bank.example.com/"), Some(bank));
        assert_eq!(c.container_for_url("https://app.bank.example.com/"), Some(bank));
        assert_eq!(c.container_for_url("https://docs.example.com/"), Some(work));
        // Wildcard does not match the bare domain or a lookalike.
        assert_eq!(c.container_for_url("https://example.com/"), None);
        assert_eq!(c.container_for_url("https://notexample.com/"), None);
        assert_eq!(c.container_for_url("https://example.com.evil.io/"), None);
        assert_eq!(c.container_for_url("about:blank"), None);
        // Re-assigning moves the rule.
        c.assign_host(work, "bank.example.com").unwrap();
        assert_eq!(c.container_for_url("https://bank.example.com/"), Some(work));
        assert_eq!(c.rules().iter().filter(|r| r.pattern == "bank.example.com").count(), 1);
        // Unassign + delete cascade.
        assert!(c.unassign_host("bank.example.com").unwrap());
        assert!(!c.unassign_host("bank.example.com").unwrap());
        c.delete(bank).unwrap();
        assert!(c.rules_for(bank).is_empty());
        assert_eq!(c.container_for_url("https://app.bank.example.com/"), Some(work));
    }

    #[test]
    fn pattern_validation() {
        for ok in ["example.com", "*.example.co.uk", "a-b.example.com"] {
            assert!(normalize_pattern(ok).is_ok(), "{ok}");
        }
        for bad in ["", "localhost", "*.com", "exa mple.com", "-bad.example.com",
                    "example..com", "https://", "*."] {
            // "*.com" is a single-label suffix: rejected by the dot rule.
            assert!(normalize_pattern(bad).is_err(), "{bad}");
        }
        assert_eq!(normalize_pattern("EXAMPLE.com.").unwrap(), "example.com");
    }

    #[test]
    fn persist_roundtrip_and_tolerance() {
        let mut c = Containers::with_defaults(5);
        let bank = c.list()[2].id;
        c.assign_host(bank, "*.bank.example").unwrap();
        let restored = Containers::from_json(&c.to_json());
        assert_eq!(restored, c);
        // Corrupt entries are dropped, good ones survive.
        let messy = json!({
            "containers": [
                {"id": 7, "name": "Ok", "color": "sky"},
                {"id": 7, "name": "Dupe"},
                {"name": "No id"},
            ],
            "rules": [
                {"pattern": "ok.example", "container_id": 7},
                {"pattern": "bad pattern", "container_id": 7},
                {"pattern": "ghost.example", "container_id": 99},
            ],
        });
        let loaded = Containers::from_json(&messy);
        assert_eq!(loaded.list().len(), 1);
        assert_eq!(loaded.rules().len(), 1);
        // New ids continue past loaded ones.
        let mut loaded = loaded;
        assert!(loaded.create("New", "sky", "x", 0).unwrap() > 7);
    }

    #[test]
    fn domain_assignment_and_routing() {
        let mut c = Containers::with_defaults(0);
        let work = c.list()[1].id;
        c.assign_domain(work, "https://Example.com/inbox").unwrap();
        assert_eq!(c.container_for_url("https://example.com/"), Some(work));
        assert_eq!(c.container_for_url("https://mail.example.com/"), Some(work));
        assert_eq!(c.container_for_url("https://deep.mail.example.com/"), Some(work));
        assert_eq!(c.route("https://example.com/", None), RouteDecision::OpenIn(work));
        assert_eq!(c.route("https://example.com/", Some(work)), RouteDecision::Stay);
        assert_eq!(c.route("https://other.com/", None), RouteDecision::Stay);
        assert_eq!(c.unassign_domain("example.com").unwrap(), 2);
        assert_eq!(c.container_for_url("https://mail.example.com/"), None);
    }

    #[test]
    fn temporary_container_lifecycle() {
        let mut c = Containers::with_defaults(1_000);
        let temp = c.create_temporary("Temp", "rose", "clock", 1_000, 60_000).unwrap();
        let no_clock = c.create_temporary("Temp2", "sky", "clock", 1_000, 0).unwrap();
        assert!(c.is_temporary(temp) && c.is_temporary(no_clock));
        assert_eq!(c.temporary_containers().len(), 2);
        assert!(c.expired_temporary(60_999).is_empty());
        assert_eq!(c.expired_temporary(61_000), [temp]);
        // Activity extends; promotion makes it permanent.
        assert!(c.extend_temporary(temp, 61_000, 60_000));
        assert!(c.expired_temporary(61_000).is_empty());
        c.promote_to_permanent(temp).unwrap();
        assert!(!c.is_temporary(temp));
        assert!(!c.extend_temporary(temp, 0, 1), "permanent cannot extend");
        assert!(!c.close_temporary(temp), "permanent survives tab close");
        assert!(c.get(temp).is_some());
        // Last-tab close deletes a temporary container + its rules.
        c.assign_host(no_clock, "temp.example.com").unwrap();
        assert!(c.close_temporary(no_clock));
        assert!(c.get(no_clock).is_none());
        assert!(c.rules_for(no_clock).is_empty());
        // Clock purge.
        let t3 = c.create_temporary("Temp3", "teal", "clock", 0, 10).unwrap();
        assert_eq!(c.purge_expired(10), [t3]);
        assert!(c.get(t3).is_none());
        // Persisted + old-file tolerance.
        let t4 = c.create_temporary("Temp4", "amber", "clock", 5, DEFAULT_TEMP_TTL_MS).unwrap();
        let back = Containers::from_json(&c.to_json());
        assert_eq!(back, c);
        assert!(back.is_temporary(t4));
        let old = json!({"containers": [{"id": 3, "name": "Old", "color": "sky"}]});
        assert!(!Containers::from_json(&old).is_temporary(3));
    }

    #[test]
    fn save_load_file() {
        let dir = std::env::temp_dir().join(format!("oxide-containers-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("containers.json");
        let c = Containers::with_defaults(1);
        c.save(&path).unwrap();
        assert_eq!(Containers::load(&path).unwrap(), c);
        assert_eq!(Containers::load(&dir.join("missing.json")).unwrap().list().len(), 0);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
