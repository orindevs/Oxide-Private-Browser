//! Password vault: logins, cards and secure notes in one encrypted
//! file, unlocked by a master password. Local-only, no account, no
//! server (Oxide rules). The shell owns autofill UI/biometric unlock;
//! this module owns the file format and the matching rules.
//!
//! File format (JSON envelope, secrets never in plaintext):
//! `{format:"oxide-vault", version:1, kdf:"pbkdf2-hmac-sha256",
//!   iterations, salt:<hex>, sealed:<hex>}` where `sealed` is
//! crypto::seal(derive_key(password, salt, iterations), items_json,
//! aad=b"oxide-vault-v1") — ChaCha20 encrypt-then-MAC. A wrong
//! password and a corrupted file are indistinguishable by design.
//!
//! Security rules enforced here:
//! - Autofill matching is EXACT origin (scheme + host + port, default
//!   ports normalised): no subdomain, scheme-downgrade or lookalike
//!   matching, so a credential for bank.example never fills on
//!   evil-bank.example or http://bank.example.
//! - `list_masked` never exposes passwords, CVVs or full card numbers.
//! - `lock()` wipes the derived key and drops decrypted items.
//! - Writes are atomic (persist::atomic_write).
//!
//! Limits: PBKDF2 (memory-soft) rather than Argon2id — see crypto
//! module docs; default iterations are set high to compensate and are
//! stored in the file so they can be raised later. No password
//! recovery exists, by design. Card numbers are stored as given
//! (Luhn-checked on add); this is a personal vault, not PCI scope.

use crate::crypto::{decrypt_then_mac, derive_key, from_hex, random_bytes, seal, to_hex, wipe};
use crate::error::{DataError, Result};
use crate::persist::{atomic_write, get_arr, get_i64, get_str, get_u64, now_ms};
use crate::url_util::host_of;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

pub const VAULT_FORMAT: &str = "oxide-vault";
pub const VAULT_VERSION: u64 = 1;
/// OWASP-tier PBKDF2-HMAC-SHA256 work factor. Pure-Rust SHA-256 makes
/// this ~a second in release; the count is stored per-file so raising
/// it later only needs a re-seal on next unlock.
pub const DEFAULT_ITERATIONS: u32 = 210_000;
pub const MIN_MASTER_PASSWORD: usize = 8;
const AAD: &[u8] = b"oxide-vault-v1";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VaultItemKind {
    Login { origin: String, username: String, password: String },
    Card { holder: String, number: String, exp_month: u32, exp_year: u32, cvv: String },
    Note { body: String },
}

impl VaultItemKind {
    pub fn label(&self) -> &'static str {
        match self {
            VaultItemKind::Login { .. } => "login",
            VaultItemKind::Card { .. } => "card",
            VaultItemKind::Note { .. } => "note",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VaultItem {
    pub id: u64,
    pub title: String,
    pub kind: VaultItemKind,
    pub notes: String,
    pub created_ms: i64,
    pub modified_ms: i64,
}

/// What list UI may see while locked-down rendering: no secrets.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MaskedItem {
    pub id: u64,
    pub title: String,
    pub kind: &'static str,
    /// Login: username @ origin. Card: •••• last4. Note: first line,
    /// truncated — notes are user text, shown only as a hint.
    pub subtitle: String,
}

pub struct Vault {
    path: Option<PathBuf>,
    salt: Vec<u8>,
    iterations: u32,
    key: Option<[u8; 32]>,
    items: Vec<VaultItem>,
    next_id: u64,
}

impl std::fmt::Debug for Vault {
    // Never print key material or decrypted items.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Vault")
            .field("path", &self.path)
            .field("unlocked", &self.is_unlocked())
            .field("items", &self.items.len())
            .finish()
    }
}

impl Drop for Vault {
    fn drop(&mut self) {
        if let Some(k) = &mut self.key {
            wipe(k);
        }
    }
}

/// Canonical origin: `scheme://host[:port]`, default ports dropped,
/// host lowercased. `None` for non-http(s) or hostless URLs — those
/// can never receive autofill.
pub fn origin_of(url: &str) -> Option<String> {
    let (scheme, rest) = url.trim().split_once("://")?;
    let scheme = scheme.to_ascii_lowercase();
    if scheme != "http" && scheme != "https" {
        return None;
    }
    let host = host_of(url)?;
    let authority = rest.split(['/', '?', '#']).next()?;
    let authority = authority.rsplit('@').next()?;
    let port = if authority.starts_with('[') {
        authority.split(']').nth(1).and_then(|t| t.strip_prefix(':'))
    } else {
        authority.rsplit_once(':').map(|(_, p)| p)
    };
    let host_disp = if host.contains(':') { format!("[{host}]") } else { host };
    match port {
        Some(p) if !p.is_empty() && p.chars().all(|c| c.is_ascii_digit()) => {
            let default = (scheme == "https" && p == "443") || (scheme == "http" && p == "80");
            if default {
                Some(format!("{scheme}://{host_disp}"))
            } else {
                Some(format!("{scheme}://{host_disp}:{p}"))
            }
        }
        Some(_) => None, // non-numeric port: refuse rather than guess
        None => Some(format!("{scheme}://{host_disp}")),
    }
}

impl Vault {
    /// Create a new vault file (refuses to overwrite) and return it unlocked.
    pub fn create(path: &Path, master_password: &str) -> Result<Vault> {
        Self::create_with_iterations(path, master_password, DEFAULT_ITERATIONS)
    }

    pub fn create_with_iterations(path: &Path, master_password: &str, iterations: u32) -> Result<Vault> {
        if path.exists() {
            return Err(DataError::Invalid(format!("vault already exists at {}", path.display())));
        }
        if master_password.chars().count() < MIN_MASTER_PASSWORD {
            return Err(DataError::Invalid(format!(
                "master password must be at least {MIN_MASTER_PASSWORD} characters"
            )));
        }
        let salt = random_bytes(16);
        let key = derive_key(master_password, &salt, iterations);
        let mut vault = Vault {
            path: Some(path.to_path_buf()),
            salt,
            iterations,
            key: Some(key),
            items: Vec::new(),
            next_id: 0,
        };
        vault.save()?;
        Ok(vault)
    }

    /// In-memory vault (tests, ephemeral profiles). Never touches disk.
    pub fn ephemeral(master_password: &str, iterations: u32) -> Vault {
        let salt = random_bytes(16);
        let key = derive_key(master_password, &salt, iterations);
        Vault { path: None, salt, iterations, key: Some(key), items: Vec::new(), next_id: 0 }
    }

    /// Read a vault file's header without decrypting. Call `unlock`.
    pub fn open_locked(path: &Path) -> Result<Vault> {
        let text = std::fs::read_to_string(path).map_err(|e| DataError::io(path, e))?;
        let (salt, iterations) = parse_header(&text)?;
        Ok(Vault {
            path: Some(path.to_path_buf()),
            salt,
            iterations,
            key: None,
            items: Vec::new(),
            next_id: 0,
        })
    }

    pub fn is_unlocked(&self) -> bool {
        self.key.is_some()
    }

    pub fn unlock(&mut self, master_password: &str) -> Result<()> {
        let path = self
            .path
            .clone()
            .ok_or_else(|| DataError::Invalid("ephemeral vault has no file to unlock".into()))?;
        let text = std::fs::read_to_string(&path).map_err(|e| DataError::io(&path, e))?;
        let (salt, iterations, sealed) = parse_file(&text)?;
        self.salt = salt;
        self.iterations = iterations;
        let mut key = derive_key(master_password, &self.salt, iterations);
        let plaintext = match decrypt_then_mac(&key, &sealed, AAD) {
            Ok(p) => p,
            Err(_) => {
                wipe(&mut key);
                return Err(DataError::Invalid(
                    "wrong master password or corrupted vault".into(),
                ));
            }
        };
        let value: Value = serde_json::from_slice(&plaintext)
            .map_err(|_| DataError::Invalid("corrupted vault contents".into()))?;
        self.items = items_from_json(&value);
        self.next_id = self.items.iter().map(|i| i.id).max().unwrap_or(0);
        self.key = Some(key);
        Ok(())
    }

    /// Wipe the key and drop decrypted items. The file is untouched.
    pub fn lock(&mut self) {
        if let Some(k) = &mut self.key {
            wipe(k);
        }
        self.key = None;
        self.items.clear();
        self.next_id = 0;
    }

    fn require_unlocked(&self) -> Result<&[u8; 32]> {
        self.key
            .as_ref()
            .ok_or_else(|| DataError::Invalid("vault is locked".into()))
    }

    /// Re-seal and atomically write the file (no-op for ephemeral).
    pub fn save(&mut self) -> Result<()> {
        let key = *self.require_unlocked()?;
        let Some(path) = self.path.clone() else { return Ok(()) };
        let sealed = seal(&key, items_to_json(&self.items).to_string().as_bytes(), AAD);
        let envelope = json!({
            "format": VAULT_FORMAT,
            "version": VAULT_VERSION,
            "kdf": "pbkdf2-hmac-sha256",
            "iterations": self.iterations,
            "salt": to_hex(&self.salt),
            "sealed": to_hex(&sealed),
        });
        atomic_write(&path, &serde_json::to_string_pretty(&envelope).unwrap())
    }

    fn add(&mut self, title: &str, kind: VaultItemKind, notes: &str) -> Result<u64> {
        self.require_unlocked()?;
        self.next_id += 1;
        let id = self.next_id;
        let now = now_ms();
        self.items.push(VaultItem {
            id,
            title: if title.trim().is_empty() { "Untitled".into() } else { title.trim().into() },
            kind,
            notes: notes.to_string(),
            created_ms: now,
            modified_ms: now,
        });
        self.save()?;
        Ok(id)
    }

    /// `url` may be any page URL; only its exact origin is stored.
    pub fn add_login(&mut self, title: &str, url: &str, username: &str, password: &str) -> Result<u64> {
        let origin = origin_of(url)
            .ok_or_else(|| DataError::Invalid(format!("not an http(s) origin: {url}")))?;
        if password.is_empty() {
            return Err(DataError::Invalid("login password must not be empty".into()));
        }
        self.add(
            title,
            VaultItemKind::Login { origin, username: username.to_string(), password: password.to_string() },
            "",
        )
    }

    pub fn add_card(
        &mut self,
        title: &str,
        holder: &str,
        number: &str,
        exp_month: u32,
        exp_year: u32,
        cvv: &str,
    ) -> Result<u64> {
        let digits: String = number.chars().filter(|c| c.is_ascii_digit()).collect();
        if !(13..=19).contains(&digits.len()) || !luhn_ok(&digits) {
            return Err(DataError::Invalid("card number failed validation".into()));
        }
        if !(1..=12).contains(&exp_month) || !(2000..=2100).contains(&exp_year) {
            return Err(DataError::Invalid("card expiry out of range".into()));
        }
        if !(3..=4).contains(&cvv.len()) || !cvv.chars().all(|c| c.is_ascii_digit()) {
            return Err(DataError::Invalid("cvv must be 3-4 digits".into()));
        }
        self.add(
            title,
            VaultItemKind::Card {
                holder: holder.to_string(),
                number: digits,
                exp_month,
                exp_year,
                cvv: cvv.to_string(),
            },
            "",
        )
    }

    pub fn add_note(&mut self, title: &str, body: &str) -> Result<u64> {
        self.add(title, VaultItemKind::Note { body: body.to_string() }, "")
    }

    pub fn remove(&mut self, id: u64) -> Result<()> {
        self.require_unlocked()?;
        let before = self.items.len();
        self.items.retain(|i| i.id != id);
        if self.items.len() == before {
            return Err(DataError::NotFound(format!("vault item {id}")));
        }
        self.save()
    }

    pub fn get(&self, id: u64) -> Result<&VaultItem> {
        self.require_unlocked()?;
        self.items
            .iter()
            .find(|i| i.id == id)
            .ok_or_else(|| DataError::NotFound(format!("vault item {id}")))
    }

    pub fn items(&self) -> Result<&[VaultItem]> {
        self.require_unlocked()?;
        Ok(&self.items)
    }

    /// Secret-free listing for UI. Errors while locked (even titles
    /// are inside the sealed blob, so there is nothing to list).
    pub fn list_masked(&self) -> Result<Vec<MaskedItem>> {
        self.require_unlocked()?;
        Ok(self
            .items
            .iter()
            .map(|i| MaskedItem {
                id: i.id,
                title: i.title.clone(),
                kind: i.kind.label(),
                subtitle: match &i.kind {
                    VaultItemKind::Login { origin, username, .. } => {
                        format!("{username} @ {origin}")
                    }
                    VaultItemKind::Card { number, .. } => {
                        let last4 = &number[number.len().saturating_sub(4)..];
                        format!("•••• {last4}")
                    }
                    VaultItemKind::Note { body } => {
                        body.lines().next().unwrap_or("").chars().take(40).collect()
                    }
                },
            })
            .collect())
    }

    /// Logins whose stored origin EXACTLY equals the page's origin.
    /// This is the autofill allowlist; the shell must not widen it.
    pub fn autofill_candidates(&self, page_url: &str) -> Result<Vec<&VaultItem>> {
        self.require_unlocked()?;
        let Some(origin) = origin_of(page_url) else {
            return Ok(Vec::new());
        };
        Ok(self
            .items
            .iter()
            .filter(|i| matches!(&i.kind, VaultItemKind::Login { origin: o, .. } if *o == origin))
            .collect())
    }

    pub fn change_master_password(&mut self, new_password: &str) -> Result<()> {
        self.require_unlocked()?;
        if new_password.chars().count() < MIN_MASTER_PASSWORD {
            return Err(DataError::Invalid(format!(
                "master password must be at least {MIN_MASTER_PASSWORD} characters"
            )));
        }
        self.salt = random_bytes(16);
        if let Some(k) = &mut self.key {
            wipe(k);
        }
        self.key = Some(derive_key(new_password, &self.salt, self.iterations));
        self.save()
    }
}


// ------------------------------------------------------- password checkup

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PasswordIssue {
    /// Too short / single-class / common / patterned; reasons listed.
    Weak(Vec<&'static str>),
    /// Same password used by `count` logins in total (this one included).
    Reused { count: usize, other_item_ids: Vec<u64> },
    /// Password equals (or contains) the username or site name.
    Predictable,
    /// Not changed in over a year.
    Old { age_days: i64 },
}

/// One login's health. Contains NO password material — safe to render,
/// log, or serialise (asserted in tests).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PasswordHealth {
    pub item_id: u64,
    pub title: String,
    pub origin: String,
    pub username: String,
    /// 0 (terrible) ..= 100 (strong) local strength estimate.
    pub strength: u32,
    pub issues: Vec<PasswordIssue>,
}

impl PasswordHealth {
    pub fn is_weak(&self) -> bool {
        self.issues.iter().any(|i| matches!(i, PasswordIssue::Weak(_)))
    }
    pub fn is_reused(&self) -> bool {
        self.issues.iter().any(|i| matches!(i, PasswordIssue::Reused { .. }))
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PasswordCheckup {
    pub entries: Vec<PasswordHealth>,
    pub total_logins: usize,
    pub weak_count: usize,
    pub reused_count: usize,
    pub old_count: usize,
}

const COMMON_PASSWORDS: &[&str] = &[
    "password", "password1", "123456", "12345678", "123456789", "qwerty",
    "abc123", "letmein", "admin", "welcome", "monkey", "dragon",
    "football", "iloveyou", "sunshine", "princess", "superman",
    "trustno1", "starwars", "whatever", "freedom", "hello123",
];

/// Local strength estimate (0..=100) + weakness reasons. Length and
/// class variety dominate; common/patterned passwords are capped low
/// regardless. This never leaves the device.
pub fn assess_password(password: &str) -> (u32, Vec<&'static str>) {
    let mut reasons = Vec::new();
    let len = password.chars().count();
    let lower = password.to_ascii_lowercase();
    if COMMON_PASSWORDS.contains(&lower.as_str()) {
        reasons.push("common password");
    }
    if len < 8 {
        reasons.push("shorter than 8 characters");
    } else if len < 12 {
        reasons.push("shorter than 12 characters");
    }
    let classes = [
        password.chars().any(|c| c.is_lowercase()),
        password.chars().any(|c| c.is_uppercase()),
        password.chars().any(|c| c.is_ascii_digit()),
        password.chars().any(|c| !c.is_alphanumeric()),
    ]
    .iter()
    .filter(|b| **b)
    .count();
    if classes <= 1 {
        reasons.push("only one character type");
    } else if classes == 2 && len < 14 {
        reasons.push("only two character types");
    }
    // Runs: aaaa, abcd, 1234, qwerty rows.
    let chars: Vec<char> = lower.chars().collect();
    let mut run = 1usize;
    let mut max_run = 1usize;
    let mut seq = 1usize;
    let mut max_seq = 1usize;
    for w in chars.windows(2) {
        run = if w[0] == w[1] { run + 1 } else { 1 };
        max_run = max_run.max(run);
        seq = if (w[1] as u32) == (w[0] as u32) + 1 { seq + 1 } else { 1 };
        max_seq = max_seq.max(seq);
    }
    if max_run >= 4 {
        reasons.push("repeated characters");
    }
    if max_seq >= 5 || lower.contains("qwerty") || lower.contains("asdf") {
        reasons.push("keyboard/sequence pattern");
    }
    let mut score: i64 = 0;
    score += (len as i64 * 4).min(48);
    score += (classes as i64) * 10;
    if len >= 16 {
        score += 12;
    }
    if !reasons.is_empty() {
        score = score.min(45);
    }
    if COMMON_PASSWORDS.contains(&lower.as_str()) {
        score = score.min(5);
    }
    (score.clamp(0, 100) as u32, reasons)
}

impl Vault {
    /// Weak/reused/old password report over all logins. Reuse is
    /// detected by comparing in memory only; the report carries item
    /// ids/titles/origins, never passwords.
    pub fn password_checkup(&self, now_ms: i64) -> Result<PasswordCheckup> {
        self.require_unlocked()?;
        let logins: Vec<&VaultItem> = self
            .items
            .iter()
            .filter(|i| matches!(i.kind, VaultItemKind::Login { .. }))
            .collect();
        let mut checkup = PasswordCheckup { total_logins: logins.len(), ..Default::default() };
        for item in &logins {
            let VaultItemKind::Login { origin, username, password } = &item.kind else {
                unreachable!()
            };
            let (strength, reasons) = assess_password(password);
            let mut issues = Vec::new();
            if !reasons.is_empty() {
                issues.push(PasswordIssue::Weak(reasons));
            }
            let others: Vec<u64> = logins
                .iter()
                .filter(|o| {
                    o.id != item.id
                        && matches!(&o.kind, VaultItemKind::Login { password: p, .. } if p == password)
                })
                .map(|o| o.id)
                .collect();
            if !others.is_empty() {
                issues.push(PasswordIssue::Reused { count: others.len() + 1, other_item_ids: others });
            }
            let pw_lower = password.to_ascii_lowercase();
            let site = host_of(origin).unwrap_or_default();
            let site_label = site.split('.').next().unwrap_or("");
            if (!username.is_empty() && pw_lower.contains(&username.to_ascii_lowercase()))
                || (site_label.len() >= 4 && pw_lower.contains(site_label))
            {
                issues.push(PasswordIssue::Predictable);
            }
            let age_days = (now_ms - item.modified_ms) / 86_400_000;
            if age_days > 365 {
                issues.push(PasswordIssue::Old { age_days });
            }
            let health = PasswordHealth {
                item_id: item.id,
                title: item.title.clone(),
                origin: origin.clone(),
                username: username.clone(),
                strength,
                issues,
            };
            if health.is_weak() {
                checkup.weak_count += 1;
            }
            if health.is_reused() {
                checkup.reused_count += 1;
            }
            if health.issues.iter().any(|i| matches!(i, PasswordIssue::Old { .. })) {
                checkup.old_count += 1;
            }
            checkup.entries.push(health);
        }
        // Weakest first: the order a fix-it list should render in.
        checkup.entries.sort_by_key(|e| e.strength);
        Ok(checkup)
    }
}

fn parse_header(text: &str) -> Result<(Vec<u8>, u32)> {
    let (salt, iterations, _) = parse_file(text)?;
    Ok((salt, iterations))
}

fn parse_file(text: &str) -> Result<(Vec<u8>, u32, Vec<u8>)> {
    let v: Value =
        serde_json::from_str(text).map_err(|e| DataError::parse(format!("vault file: {e}")))?;
    if get_str(&v, "format") != Some(VAULT_FORMAT) {
        return Err(DataError::Invalid("not an oxide vault file".into()));
    }
    if get_u64(&v, "version").unwrap_or(0) > VAULT_VERSION {
        return Err(DataError::Invalid("vault file is from a newer Oxide".into()));
    }
    let salt = from_hex(get_str(&v, "salt").unwrap_or(""))?;
    let sealed = from_hex(get_str(&v, "sealed").unwrap_or(""))?;
    let iterations = get_u64(&v, "iterations").unwrap_or(DEFAULT_ITERATIONS as u64) as u32;
    if salt.len() < 8 || iterations == 0 {
        return Err(DataError::Invalid("corrupted vault header".into()));
    }
    Ok((salt, iterations, sealed))
}

fn items_to_json(items: &[VaultItem]) -> Value {
    json!({ "items": items.iter().map(|i| {
        let mut o = json!({
            "id": i.id, "title": i.title, "notes": i.notes,
            "created_ms": i.created_ms, "modified_ms": i.modified_ms,
            "kind": i.kind.label(),
        });
        match &i.kind {
            VaultItemKind::Login { origin, username, password } => {
                o["origin"] = json!(origin);
                o["username"] = json!(username);
                o["password"] = json!(password);
            }
            VaultItemKind::Card { holder, number, exp_month, exp_year, cvv } => {
                o["holder"] = json!(holder);
                o["number"] = json!(number);
                o["exp_month"] = json!(exp_month);
                o["exp_year"] = json!(exp_year);
                o["cvv"] = json!(cvv);
            }
            VaultItemKind::Note { body } => {
                o["body"] = json!(body);
            }
        }
        o
    }).collect::<Vec<_>>() })
}

fn items_from_json(v: &Value) -> Vec<VaultItem> {
    let mut out = Vec::new();
    for i in get_arr(v, "items") {
        let Some(id) = get_u64(i, "id") else { continue };
        let kind = match get_str(i, "kind") {
            Some("login") => VaultItemKind::Login {
                origin: get_str(i, "origin").unwrap_or("").into(),
                username: get_str(i, "username").unwrap_or("").into(),
                password: get_str(i, "password").unwrap_or("").into(),
            },
            Some("card") => VaultItemKind::Card {
                holder: get_str(i, "holder").unwrap_or("").into(),
                number: get_str(i, "number").unwrap_or("").into(),
                exp_month: get_u64(i, "exp_month").unwrap_or(0) as u32,
                exp_year: get_u64(i, "exp_year").unwrap_or(0) as u32,
                cvv: get_str(i, "cvv").unwrap_or("").into(),
            },
            Some("note") => VaultItemKind::Note { body: get_str(i, "body").unwrap_or("").into() },
            _ => continue,
        };
        out.push(VaultItem {
            id,
            title: get_str(i, "title").unwrap_or("Untitled").into(),
            kind,
            notes: get_str(i, "notes").unwrap_or("").into(),
            created_ms: get_i64(i, "created_ms").unwrap_or(0),
            modified_ms: get_i64(i, "modified_ms").unwrap_or(0),
        });
    }
    out
}

pub fn luhn_ok(digits: &str) -> bool {
    let mut sum = 0u32;
    for (i, c) in digits.chars().rev().enumerate() {
        let Some(mut d) = c.to_digit(10) else { return false };
        if i % 2 == 1 {
            d *= 2;
            if d > 9 {
                d -= 9;
            }
        }
        sum += d;
    }
    !digits.is_empty() && sum % 10 == 0
}

// ------------------------------------------------------- password maker

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PasswordOptions {
    pub length: usize,
    pub lowercase: bool,
    pub uppercase: bool,
    pub digits: bool,
    pub symbols: bool,
    /// Drop lookalikes (0/O, 1/l/I) for passwords read off a screen.
    pub avoid_ambiguous: bool,
}

impl Default for PasswordOptions {
    fn default() -> Self {
        PasswordOptions {
            length: 20,
            lowercase: true,
            uppercase: true,
            digits: true,
            symbols: true,
            avoid_ambiguous: false,
        }
    }
}

/// Generate a password from OS randomness with rejection sampling (no
/// modulo bias) and at least one character from each enabled class.
/// Length is clamped to 8..=128.
pub fn generate_password(opts: PasswordOptions) -> String {
    let length = opts.length.clamp(8, 128);
    let mut classes: Vec<&str> = Vec::new();
    if opts.lowercase {
        classes.push(if opts.avoid_ambiguous { "abcdefghjkmnpqrstuvwxyz" } else { "abcdefghijklmnopqrstuvwxyz" });
    }
    if opts.uppercase {
        classes.push(if opts.avoid_ambiguous { "ABCDEFGHJKMNPQRSTUVWXYZ" } else { "ABCDEFGHIJKLMNOPQRSTUVWXYZ" });
    }
    if opts.digits {
        classes.push(if opts.avoid_ambiguous { "23456789" } else { "0123456789" });
    }
    if opts.symbols {
        classes.push("!@#$%^&*()-_=+[]{};:,.<>?");
    }
    if classes.is_empty() {
        classes.push("abcdefghijklmnopqrstuvwxyz");
    }
    let alphabet: String = classes.concat();
    let pick = |set: &str| -> char {
        let bytes = set.as_bytes();
        // Rejection sampling: discard bytes in the biased tail.
        let limit = 256 - (256 % bytes.len());
        loop {
            let b = random_bytes(1)[0] as usize;
            if b < limit {
                return bytes[b % bytes.len()] as char;
            }
        }
    };
    let mut chars: Vec<char> = classes.iter().map(|c| pick(c)).collect();
    while chars.len() < length {
        chars.push(pick(&alphabet));
    }
    // Fisher-Yates so the guaranteed-class chars aren't up front.
    for i in (1..chars.len()).rev() {
        let j = {
            let limit = 256 - (256 % (i + 1));
            loop {
                let b = random_bytes(1)[0] as usize;
                if b < limit {
                    break b % (i + 1);
                }
            }
        };
        chars.swap(i, j);
    }
    chars.into_iter().collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp_vault(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("oxide-vault-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.join("vault.json")
    }

    #[test]
    fn create_unlock_lock_roundtrip() {
        let path = tmp_vault("rt");
        let mut v = Vault::create_with_iterations(&path, "master-password", 100).unwrap();
        let login = v.add_login("Bank", "https://bank.example/login", "qasim", "hunter2-secret").unwrap();
        v.add_card("Visa", "Alex", "4242 4242 4242 4242", 12, 2030, "123").unwrap();
        v.add_note("Recovery", "codes are in the drawer").unwrap();
        // Plaintext secrets never touch disk.
        let on_disk = std::fs::read_to_string(&path).unwrap();
        for secret in ["hunter2-secret", "4242424242424242", "drawer", "qasim"] {
            assert!(!on_disk.contains(secret), "leaked {secret}");
        }
        // Refuses overwrite and short passwords.
        assert!(Vault::create_with_iterations(&path, "master-password", 100).is_err());
        assert!(Vault::create_with_iterations(&tmp_vault("short"), "short", 100).is_err());

        v.lock();
        assert!(!v.is_unlocked());
        assert!(v.items().is_err());
        assert!(v.list_masked().is_err());

        let mut reopened = Vault::open_locked(&path).unwrap();
        assert!(!reopened.is_unlocked());
        assert!(reopened.unlock("wrong-password").is_err());
        assert!(!reopened.is_unlocked());
        reopened.unlock("master-password").unwrap();
        assert_eq!(reopened.items().unwrap().len(), 3);
        assert_eq!(reopened.get(login).unwrap().title, "Bank");
        // New ids continue past restored ones.
        let id = reopened.add_note("Another", "x").unwrap();
        assert!(id > login);
        reopened.remove(id).unwrap();
        assert!(reopened.remove(id).is_err());
        let _ = std::fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn masked_listing_hides_secrets() {
        let mut v = Vault::ephemeral("master-password", 10);
        v.add_login("Bank", "https://bank.example", "qasim", "hunter2-secret").unwrap();
        v.add_card("Visa", "Alex", "4242424242424242", 1, 2031, "999").unwrap();
        let masked = v.list_masked().unwrap();
        let rendered = format!("{masked:?}");
        for secret in ["hunter2-secret", "4242424242424242", "999"] {
            assert!(!rendered.contains(secret), "masked leak {secret}");
        }
        assert_eq!(masked[0].subtitle, "qasim @ https://bank.example");
        assert_eq!(masked[1].subtitle, "•••• 4242");
    }

    #[test]
    fn autofill_is_exact_origin_only() {
        let mut v = Vault::ephemeral("master-password", 10);
        v.add_login("Bank", "https://bank.example:443/login", "u", "p").unwrap();
        v.add_login("Local", "http://localhost:8080/", "u", "p").unwrap();
        let hits = |url: &str| v.autofill_candidates(url).unwrap().len();
        assert_eq!(hits("https://bank.example/account"), 1);
        assert_eq!(hits("https://BANK.example/"), 1);
        assert_eq!(hits("https://sub.bank.example/"), 0); // no subdomain fill
        assert_eq!(hits("http://bank.example/"), 0); // no scheme downgrade
        assert_eq!(hits("https://bank.example:8443/"), 0); // port matters
        assert_eq!(hits("https://evil-bank.example/"), 0);
        assert_eq!(hits("https://bank.example.evil.io/"), 0);
        assert_eq!(hits("http://localhost:8080/app"), 1);
        assert_eq!(hits("http://localhost:9090/app"), 0);
        assert_eq!(hits("about:blank"), 0);
        assert!(v.add_login("Bad", "javascript:alert(1)", "u", "p").is_err());
    }

    #[test]
    fn origin_normalisation() {
        assert_eq!(origin_of("HTTPS://Example.COM:443/a?b").as_deref(), Some("https://example.com"));
        assert_eq!(origin_of("http://example.com:80/").as_deref(), Some("http://example.com"));
        assert_eq!(origin_of("https://user@example.com:8443/").as_deref(), Some("https://example.com:8443"));
        assert_eq!(origin_of("https://[::1]:8443/").as_deref(), Some("https://[::1]:8443"));
        assert_eq!(origin_of("file:///etc/passwd"), None);
        assert_eq!(origin_of("https://example.com:notaport/"), None);
    }

    #[test]
    fn card_validation() {
        let mut v = Vault::ephemeral("master-password", 10);
        assert!(v.add_card("x", "h", "4242424242424241", 12, 2030, "123").is_err()); // Luhn
        assert!(v.add_card("x", "h", "4242424242424242", 13, 2030, "123").is_err()); // month
        assert!(v.add_card("x", "h", "4242424242424242", 12, 2030, "12").is_err()); // cvv
        assert!(v.add_card("x", "h", "378282246310005", 12, 2030, "1234").is_ok()); // Amex test no.
        assert!(luhn_ok("4242424242424242"));
        assert!(!luhn_ok("4242424242424243"));
    }

    #[test]
    fn password_generator() {
        let p = generate_password(PasswordOptions::default());
        assert_eq!(p.chars().count(), 20);
        assert!(p.chars().any(|c| c.is_ascii_lowercase()));
        assert!(p.chars().any(|c| c.is_ascii_uppercase()));
        assert!(p.chars().any(|c| c.is_ascii_digit()));
        assert!(p.chars().any(|c| !c.is_alphanumeric()));
        assert_ne!(p, generate_password(PasswordOptions::default()));
        let digits = generate_password(PasswordOptions {
            length: 12, lowercase: false, uppercase: false, digits: true,
            symbols: false, avoid_ambiguous: true,
        });
        assert_eq!(digits.len(), 12);
        assert!(digits.chars().all(|c| c.is_ascii_digit() && c != '0' && c != '1'));
        // Length clamps.
        assert_eq!(generate_password(PasswordOptions { length: 1, ..Default::default() }).len(), 8);
    }

    #[test]
    fn password_checkup_weak_reused_no_leakage() {
        let mut v = Vault::ephemeral("master-password", 10);
        v.add_login("Bank", "https://bank.example", "qasim", "password").unwrap();
        v.add_login("Mail", "https://mail.example", "qasim", "password").unwrap();
        v.add_login("Strong", "https://strong.example", "qasim",
                    "correct-Horse-9-Battery!Staple").unwrap();
        v.add_login("Predictable", "https://shop.example", "qasim", "qasim-2024-shop").unwrap();
        v.add_note("Note", "not a login").unwrap();
        let now = now_ms();
        let checkup = v.password_checkup(now).unwrap();
        assert_eq!(checkup.total_logins, 4);
        assert_eq!(checkup.weak_count, 2, "the two 'password' logins");
        assert_eq!(checkup.reused_count, 2);
        assert_eq!(checkup.entries[0].strength, 5, "weakest first, common capped");
        let reused = checkup.entries.iter().find(|e| e.is_reused()).unwrap();
        assert!(matches!(reused.issues.iter().find(|i| matches!(i, PasswordIssue::Reused { .. })),
                         Some(PasswordIssue::Reused { count: 2, .. })));
        let predictable = checkup.entries.iter()
            .find(|e| e.title == "Predictable").unwrap();
        assert!(predictable.issues.contains(&PasswordIssue::Predictable));
        let strong = checkup.entries.iter().find(|e| e.title == "Strong").unwrap();
        assert!(strong.strength >= 80 && strong.issues.is_empty());
        // No plaintext anywhere in the report.
        let rendered = format!("{checkup:?}");
        for secret in ["correct-Horse", "qasim-2024-shop", "password:"] {
            assert!(!rendered.contains(secret), "checkup leaked {secret}");
        }
        // Old-password flag + locked vault refuses.
        let later = v.password_checkup(now + 400 * 86_400_000).unwrap();
        assert_eq!(later.old_count, 4);
        v.lock();
        assert!(v.password_checkup(now).is_err());
        // Strength estimator sanity.
        assert!(assess_password("aaaaaaaa").0 <= 45);
        assert!(assess_password("Tr7!wqZ9#mKp2$xL").0 >= 80);
        assert_eq!(assess_password("123456").0, 5);
    }
    #[test]
    fn change_master_password() {
        let path = tmp_vault("change");
        let mut v = Vault::create_with_iterations(&path, "old-password", 100).unwrap();
        v.add_note("n", "body").unwrap();
        v.change_master_password("new-password").unwrap();
        drop(v);
        let mut reopened = Vault::open_locked(&path).unwrap();
        assert!(reopened.unlock("old-password").is_err());
        reopened.unlock("new-password").unwrap();
        assert_eq!(reopened.items().unwrap().len(), 1);
        let _ = std::fs::remove_dir_all(path.parent().unwrap());
    }
}
