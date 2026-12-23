//! Export-all bundle + encrypted backup.
//!
//! The bundle is a manifest plus named JSON sections (bookmarks,
//! history, settings, …) so a future import can pick sections and an
//! older build can ignore sections it does not know. Passwords are
//! NEVER a plaintext section: the manifest says `passwords: "excluded"`,
//! or `"encrypted_vault"` when the already-sealed vault file contents
//! are attached verbatim as the `vault_sealed` section (still encrypted
//! under the master password — attaching it does not weaken it).
//!
//! The encrypted backup wraps the whole bundle with the existing
//! crypto stack (PBKDF2-HMAC-SHA256 + ChaCha20 encrypt-then-MAC, same
//! envelope shape as the vault) under a backup password. Local file
//! only; nothing here touches a network.

use crate::bookmarks::Bookmarks;
use crate::crypto::{decrypt_then_mac, derive_key, from_hex, random_bytes, seal, sha256, to_hex};
use crate::error::{DataError, Result};
use crate::history::History;
use crate::persist::{get_str, get_u64};
use crate::settings::Settings;
use crate::vault::VAULT_FORMAT;
use serde_json::{json, Map, Value};

pub const BACKUP_FORMAT: &str = "oxide-backup";
pub const BUNDLE_FORMAT: &str = "oxide-export";
pub const BACKUP_VERSION: u64 = 1;
pub const MIN_BACKUP_PASSWORD: usize = 8;
const AAD: &[u8] = b"oxide-backup-v1";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BundleManifest {
    pub created_ms: i64,
    pub bookmark_count: usize,
    pub history_count: usize,
    pub section_names: Vec<String>,
    /// `"excluded"` or `"encrypted_vault"` — never `"plaintext"`.
    pub passwords: String,
    /// SHA-256 hex of the canonical sections JSON (tamper evidence for
    /// the plaintext export; the encrypted form has a MAC as well).
    pub sections_sha256: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ExportBundle {
    pub manifest: BundleManifest,
    pub sections: Map<String, Value>,
}

fn sections_checksum(sections: &Map<String, Value>) -> String {
    // serde_json Map is BTree-backed by default (preserve_order off in
    // this workspace), so serialisation is key-sorted and stable.
    to_hex(&sha256(Value::Object(sections.clone()).to_string().as_bytes()))
}

impl ExportBundle {
    /// Build from the live stores. `vault_sealed` is the vault file's
    /// text, attached only if it really is a sealed vault envelope.
    pub fn build(
        bookmarks: &Bookmarks,
        history: &History,
        settings: &Settings,
        vault_sealed: Option<&str>,
        created_ms: i64,
    ) -> Result<Self> {
        let mut sections = Map::new();
        sections.insert("bookmarks".into(), bookmarks.to_json());
        sections.insert("history".into(), history.to_json());
        sections.insert("settings".into(), settings.clone().sanitized().to_json());
        let passwords = match vault_sealed {
            Some(text) => {
                let parsed: Value = serde_json::from_str(text)
                    .map_err(|_| DataError::Invalid("vault attachment is not JSON".into()))?;
                if get_str(&parsed, "format") != Some(VAULT_FORMAT)
                    || get_str(&parsed, "sealed").is_none()
                {
                    return Err(DataError::Invalid(
                        "vault attachment is not a sealed oxide vault".into(),
                    ));
                }
                sections.insert("vault_sealed".into(), parsed);
                "encrypted_vault"
            }
            None => "excluded",
        };
        let manifest = BundleManifest {
            created_ms,
            bookmark_count: bookmarks.bookmark_count(),
            history_count: history.len(),
            section_names: sections.keys().cloned().collect(),
            passwords: passwords.to_string(),
            sections_sha256: sections_checksum(&sections),
        };
        Ok(ExportBundle { manifest, sections })
    }

    pub fn to_json(&self) -> Value {
        json!({
            "format": BUNDLE_FORMAT,
            "version": BACKUP_VERSION,
            "manifest": {
                "created_ms": self.manifest.created_ms,
                "bookmark_count": self.manifest.bookmark_count,
                "history_count": self.manifest.history_count,
                "sections": self.manifest.section_names,
                "passwords": self.manifest.passwords,
                "sections_sha256": self.manifest.sections_sha256,
            },
            "sections": self.sections,
        })
    }

    /// Parse + verify: format, checksum, and the passwords rule (a
    /// bundle claiming plaintext passwords is refused outright).
    pub fn from_json(v: &Value) -> Result<Self> {
        if get_str(v, "format") != Some(BUNDLE_FORMAT) {
            return Err(DataError::Invalid("not an oxide export bundle".into()));
        }
        if get_u64(v, "version").unwrap_or(0) > BACKUP_VERSION {
            return Err(DataError::Invalid("export bundle is from a newer Oxide".into()));
        }
        let manifest_v = v.get("manifest").cloned().unwrap_or(Value::Null);
        let passwords = get_str(&manifest_v, "passwords").unwrap_or("excluded").to_string();
        if passwords != "excluded" && passwords != "encrypted_vault" {
            return Err(DataError::Invalid(
                "bundle claims plaintext passwords; refusing".into(),
            ));
        }
        let sections = v
            .get("sections")
            .and_then(Value::as_object)
            .cloned()
            .ok_or_else(|| DataError::Invalid("bundle has no sections".into()))?;
        let expected = get_str(&manifest_v, "sections_sha256").unwrap_or("");
        if !expected.is_empty() && sections_checksum(&sections) != expected {
            return Err(DataError::Invalid("bundle checksum mismatch (corrupt or tampered)".into()));
        }
        Ok(ExportBundle {
            manifest: BundleManifest {
                created_ms: crate::persist::get_i64(&manifest_v, "created_ms").unwrap_or(0),
                bookmark_count: get_u64(&manifest_v, "bookmark_count").unwrap_or(0) as usize,
                history_count: get_u64(&manifest_v, "history_count").unwrap_or(0) as usize,
                section_names: sections.keys().cloned().collect(),
                passwords,
                sections_sha256: expected.to_string(),
            },
            sections,
        })
    }

    /// Typed section accessors for import.
    pub fn bookmarks(&self) -> Option<Bookmarks> {
        self.sections.get("bookmarks").map(Bookmarks::from_json)
    }
    pub fn history(&self) -> Option<History> {
        self.sections.get("history").map(History::from_json)
    }
    pub fn settings(&self) -> Option<Settings> {
        self.sections.get("settings").map(Settings::from_json)
    }
}

/// Encrypt a bundle under a backup password; returns the envelope JSON
/// text to write to a `.oxide-backup` file.
pub fn encrypt_backup(bundle: &ExportBundle, password: &str, iterations: u32) -> Result<String> {
    if password.chars().count() < MIN_BACKUP_PASSWORD {
        return Err(DataError::Invalid(format!(
            "backup password must be at least {MIN_BACKUP_PASSWORD} characters"
        )));
    }
    let salt = random_bytes(16);
    let key = derive_key(password, &salt, iterations.max(1));
    let sealed = seal(&key, bundle.to_json().to_string().as_bytes(), AAD);
    let envelope = json!({
        "format": BACKUP_FORMAT,
        "version": BACKUP_VERSION,
        "kdf": "pbkdf2-hmac-sha256",
        "iterations": iterations.max(1),
        "salt": to_hex(&salt),
        "sealed": to_hex(&sealed),
        // Manifest summary stays readable so a restore UI can show
        // what/when without the password. Counts only, no content.
        "created_ms": bundle.manifest.created_ms,
        "passwords": bundle.manifest.passwords,
    });
    Ok(serde_json::to_string_pretty(&envelope).unwrap())
}

/// Decrypt a backup envelope. Wrong password and corruption are the
/// same opaque error, as with the vault.
pub fn decrypt_backup(text: &str, password: &str) -> Result<ExportBundle> {
    let v: Value =
        serde_json::from_str(text).map_err(|e| DataError::parse(format!("backup file: {e}")))?;
    if get_str(&v, "format") != Some(BACKUP_FORMAT) {
        return Err(DataError::Invalid("not an oxide backup file".into()));
    }
    if get_u64(&v, "version").unwrap_or(0) > BACKUP_VERSION {
        return Err(DataError::Invalid("backup is from a newer Oxide".into()));
    }
    let salt = from_hex(get_str(&v, "salt").unwrap_or(""))?;
    let sealed = from_hex(get_str(&v, "sealed").unwrap_or(""))?;
    let iterations = get_u64(&v, "iterations").unwrap_or(0) as u32;
    if salt.len() < 8 || iterations == 0 {
        return Err(DataError::Invalid("corrupted backup header".into()));
    }
    let key = derive_key(password, &salt, iterations);
    let plaintext = decrypt_then_mac(&key, &sealed, AAD)
        .map_err(|_| DataError::Invalid("wrong backup password or corrupted backup".into()))?;
    let bundle_v: Value = serde_json::from_slice(&plaintext)
        .map_err(|_| DataError::Invalid("corrupted backup contents".into()))?;
    ExportBundle::from_json(&bundle_v)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bookmarks::TOOLBAR_ID;
    use crate::ProfileKind;
    const T: i64 = 1_700_000_000_000;

    fn sample_bundle() -> ExportBundle {
        let mut bookmarks = Bookmarks::new();
        bookmarks.add_bookmark(TOOLBAR_ID, "Example", "https://example.com", T).unwrap();
        let mut history = History::new();
        history.record_visit(ProfileKind::Standard, "https://example.com", "Example", false, T);
        history.record_visit(ProfileKind::Private, "https://secret.example", "S", false, T);
        ExportBundle::build(&bookmarks, &history, &Settings::default(), None, T).unwrap()
    }

    #[test]
    fn bundle_manifest_and_roundtrip() {
        let bundle = sample_bundle();
        assert_eq!(bundle.manifest.bookmark_count, 1);
        assert_eq!(bundle.manifest.history_count, 1, "private visit never in history");
        assert_eq!(bundle.manifest.passwords, "excluded");
        assert_eq!(bundle.manifest.section_names, ["bookmarks", "history", "settings"]);
        let text = bundle.to_json().to_string();
        assert!(!text.contains("secret.example"));
        let back = ExportBundle::from_json(&bundle.to_json()).unwrap();
        assert_eq!(back, bundle);
        assert_eq!(back.bookmarks().unwrap().bookmark_count(), 1);
        assert_eq!(back.history().unwrap().len(), 1);
        assert!(back.settings().is_some());
        // Tampered section -> checksum refusal.
        let mut evil = bundle.to_json();
        evil["sections"]["history"] = json!({"entries": []});
        assert!(ExportBundle::from_json(&evil).is_err());
        // Plaintext-password claim -> refusal even with valid checksum.
        let mut evil2 = bundle.to_json();
        evil2["manifest"]["passwords"] = json!("plaintext");
        assert!(ExportBundle::from_json(&evil2).is_err());
    }

    #[test]
    fn vault_attachment_must_be_sealed() {
        let bookmarks = Bookmarks::new();
        let history = History::new();
        let settings = Settings::default();
        assert!(ExportBundle::build(&bookmarks, &history, &settings,
                                     Some("{\"passwords\": []}"), T).is_err());
        let sealed = json!({"format": VAULT_FORMAT, "version": 1,
                            "salt": "00", "sealed": "abcd"}).to_string();
        let bundle = ExportBundle::build(&bookmarks, &history, &settings,
                                         Some(&sealed), T).unwrap();
        assert_eq!(bundle.manifest.passwords, "encrypted_vault");
        assert!(bundle.sections.contains_key("vault_sealed"));
    }

    #[test]
    fn encrypted_backup_roundtrip() {
        let bundle = sample_bundle();
        assert!(encrypt_backup(&bundle, "short", 100).is_err());
        let text = encrypt_backup(&bundle, "backup-password", 100).unwrap();
        assert!(!text.contains("example.com"), "content is sealed");
        assert!(text.contains("\"passwords\": \"excluded\""), "summary readable");
        let back = decrypt_backup(&text, "backup-password").unwrap();
        assert_eq!(back, bundle);
        assert!(decrypt_backup(&text, "wrong-password").is_err());
        // Tampering with the sealed blob fails authentication.
        let mut v: Value = serde_json::from_str(&text).unwrap();
        let sealed = v["sealed"].as_str().unwrap().to_string();
        v["sealed"] = json!(format!("ff{}", &sealed[2..]));
        assert!(decrypt_backup(&v.to_string(), "backup-password").is_err());
        assert!(decrypt_backup("{\"format\": \"other\"}", "backup-password").is_err());
    }
}
