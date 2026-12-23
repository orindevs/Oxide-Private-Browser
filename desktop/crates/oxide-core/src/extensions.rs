//! Extension registry: MV3 manifest parsing, permission risk
//! classification, and enable/disable/remove + per-site access state.
//!
//! The engine (CEF/Chromium) actually loads and sandboxes extensions;
//! this module is the bookkeeping the shell needs before that: what
//! was installed, what it asked for, how risky that is, whether it is
//! enabled, and on which sites it may run. No extension code is
//! executed or fetched here.
//!
//! Limits: MV3 only (MV2 manifests are rejected with a clear error —
//! Chromium has dropped MV2); manifest fields beyond the ones modelled
//! are ignored, not preserved; match-pattern support is the common
//! subset (`<all_urls>`, `scheme://host/path`, `*.host` wildcards),
//! with path matching as prefix/`*` only.

use crate::crypto::{sha256, to_hex};
use crate::settings::UblockDefault;
use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_bool, get_i64, get_str, get_u64, load_json, save_json};
use crate::url_util::host_of;
use serde_json::{json, Value};
use std::path::Path;

pub const MAX_EXTENSIONS: usize = 128;

// ------------------------------------------------------ uBlock default
//
// Desktop parity with Android v41 (uBlock ON by default, Shield stands
// down to avoid a double engine). Two honest platform differences:
//  * Classic uBlock Origin is Manifest V2; Chromium/CEF 158 no longer
//    loads MV2, and it was removed from the Chrome Web Store. The
//    installable default on desktop is uBlock Origin Lite (MV3).
//    Detection still recognises classic uBO (unpacked/legacy installs).
//  * There is no silent-install API: the shell can only queue the
//    install by opening the Web Store page in the Chrome host window;
//    the user clicks "Add to Chrome". Nothing here claims otherwise.

/// Chrome Web Store id of classic uBlock Origin (MV2, legacy/unpacked).
pub const UBLOCK_ORIGIN_ID: &str = "cjpalhdlnbpafiamejdnhcphjbkeiagm";
/// Chrome Web Store id of uBlock Origin Lite (MV3, the desktop default).
pub const UBLOCK_ORIGIN_LITE_ID: &str = "ddkjiahejlhfcafbddmgiahcphecmpfh";
/// Web Store page the first-run queue opens in the Chrome host window.
pub const UBLOCK_WEBSTORE_URL: &str =
    "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh";

pub fn is_ublock_id(id: &str) -> bool {
    id == UBLOCK_ORIGIN_ID || id == UBLOCK_ORIGIN_LITE_ID
}

/// Name match for unpacked installs, whose registry id is derived from
/// name+version rather than being a store id. Deliberately exact-ish:
/// "uBlock-ish" test fixtures and lookalikes must not count.
pub fn is_ublock_name(name: &str) -> bool {
    matches!(name.trim(), "uBlock Origin" | "uBlock Origin Lite")
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct UblockState {
    pub installed: bool,
    pub enabled: bool,
}

impl ExtensionRegistry {
    /// uBlock presence according to the unpacked-install registry.
    /// (Web Store installs live in the CEF profile on disk; the shell
    /// merges that signal with this one.)
    pub fn ublock_state(&self) -> UblockState {
        let mut out = UblockState::default();
        for r in &self.records {
            if is_ublock_id(&r.id) || is_ublock_name(&r.manifest.name) {
                out.installed = true;
                out.enabled = out.enabled || r.enabled;
            }
        }
        out
    }
}

/// Enabled state of an extension in Chromium's `Secure Preferences`
/// JSON (`extensions.settings.<id>.state`: 1 = enabled, 0 = disabled).
/// `None` when the file/shape/id is absent — caller decides the
/// default (a directory on disk with no pref entry is treated as
/// enabled by the shell, matching Chromium's install default).
pub fn secure_prefs_extension_enabled(prefs_json: &str, id: &str) -> Option<bool> {
    let v: Value = serde_json::from_str(prefs_json).ok()?;
    let state = v.get("extensions")?.get("settings")?.get(id)?.get("state")?;
    state.as_i64().map(|s| s != 0)
}

/// Should the shell queue the first-run uBlock install (open the Web
/// Store page in the Chrome host) right now? Only when the user has
/// never chosen, it is not installed, and we have not already queued
/// it once — re-opening a store window on every launch for someone
/// who ignored it would be hostile. An explicit `On` re-queues via
/// the settings action, not through this path; `Off` never queues.
pub fn should_queue_ublock_install(
    choice: UblockDefault,
    state: UblockState,
    already_queued: bool,
) -> bool {
    choice == UblockDefault::Never && !state.installed && !already_queued
}

/// Shield stand-down: when uBlock is installed AND enabled and the
/// user has not opted out, Shield skips its engine entirely (no list
/// load, no per-request check) instead of double-blocking. Opting out
/// (`Off`) brings Shield back immediately even while uBlock remains
/// installed, so the toggle is always user-controllable; the shell
/// tells the user uBlock itself stays until removed/disabled.
///
/// Note on coverage: the desktop Shield catalog already excludes the
/// phishing-domains list (see filter_lists), so standing down does
/// not drop a phishing feed Shield was providing; it does drop the
/// badware/other list checks, which uBlock's own lists cover.
pub fn shield_stand_down(choice: UblockDefault, state: UblockState) -> bool {
    choice.wants_ublock() && state.installed && state.enabled
}

// ------------------------------------------------- Chrome Web Store brand
//
// The store is Google's and its buttons say "Add to Chrome" /
// "Remove from Chrome" even though the install target here is Oxide
// (Android parity: the AMO relabel). The shell injects
// `webstore_brand.js` into store pages to relabel those buttons in
// place; this classifier is the gate for that injection, so it must
// be exact-host: lookalike hosts and store mentions in a query string
// must never receive the script.

/// True only for real Chrome Web Store pages:
/// `chromewebstore.google.com` (any path) or the legacy
/// `chrome.google.com/webstore...`. Scheme must be https (the store
/// is never served over http; an http lookalike gets no injection).
pub fn is_chrome_web_store_url(url: &str) -> bool {
    let Some(rest) = url.trim().strip_prefix("https://") else {
        return false;
    };
    let (authority, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/"),
    };
    // Strip any userinfo/port; host must then match exactly.
    let host = authority
        .rsplit('@')
        .next()
        .unwrap_or("")
        .split(':')
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    match host.as_str() {
        "chromewebstore.google.com" => true,
        "chrome.google.com" => {
            path == "/webstore" || path.starts_with("/webstore/")
                || path.starts_with("/webstore?")
        }
        _ => false,
    }
}

// ------------------------------------------------------- bundled Getrix
//
// Getrix (the download manager) ships its Chrome extension prebuilt
// in the repo at `extensions/getrix/` and Oxide loads it by default
// via `--load-extension`, like any enabled unpacked extension. The
// user can turn it off in Settings (`getrixExtensionEnabled` extra
// setting) or in the Extensions list; both write the same setting,
// and a disabled Getrix is never re-enabled by first-run seeding.
//
// Honest limits: the extension talks to the Getrix desktop app over
// native messaging (`com.getrix.host`). Bundling guarantees the
// extension itself loads; the handoff additionally needs the Getrix
// app installed with its native host registered where CEF/Chromium
// looks for it, which is unproven on every platform.

/// Manifest name of the bundled Getrix extension.
pub const GETRIX_NAME: &str = "Getrix";
/// Settings key (extra-settings map) for the bundled-Getrix toggle.
/// Absent = enabled (bundled default ON); only explicit "false" is off.
pub const GETRIX_SETTING_KEY: &str = "getrixExtensionEnabled";
/// Directory name of the bundled extension, relative to the app's
/// `extensions/` folder (repo root in dev, next to the exe packaged).
pub const GETRIX_BUNDLED_REL_PATH: &str = "extensions/getrix";

pub fn is_getrix_name(name: &str) -> bool {
    name.trim() == GETRIX_NAME
}

/// Bundled-Getrix enabled policy from the persisted setting value.
pub fn bundled_getrix_enabled(setting: Option<&str>) -> bool {
    !matches!(setting, Some("false") | Some("0") | Some("off"))
}

impl ExtensionRegistry {
    /// The bundled-Getrix record, if seeded/installed.
    pub fn getrix_record(&self) -> Option<&ExtensionRecord> {
        self.records.iter().find(|r| is_getrix_name(&r.manifest.name))
    }
}


#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Manifest {
    pub name: String,
    pub version: String,
    pub manifest_version: u64,
    pub description: String,
    pub permissions: Vec<String>,
    pub host_permissions: Vec<String>,
    /// `matches` from every content_scripts entry, flattened.
    pub content_script_matches: Vec<String>,
    pub background_service_worker: Option<String>,
    pub action_popup: Option<String>,
    pub default_locale: Option<String>,
    /// Best declared icon as a safe relative path inside the
    /// extension (see `favicons::manifest_icon_path`); `None` when
    /// the manifest declares no usable icon.
    pub icon_path: Option<String>,
}

fn str_list(v: &Value, key: &str) -> Vec<String> {
    get_arr(v, key)
        .iter()
        .filter_map(|x| x.as_str().map(|s| s.to_string()))
        .collect()
}

/// Parse + validate an MV3 `manifest.json`. Tolerant of unknown
/// fields; strict about the ones that matter for safety/identity.
pub fn parse_manifest(json_text: &str) -> Result<Manifest> {
    let v: Value =
        serde_json::from_str(json_text).map_err(|e| DataError::parse(format!("manifest: {e}")))?;
    let manifest_version = get_u64(&v, "manifest_version").unwrap_or(0);
    if manifest_version != 3 {
        return Err(DataError::Invalid(format!(
            "only Manifest V3 extensions are supported (got manifest_version {manifest_version})"
        )));
    }
    let name = get_str(&v, "name").unwrap_or("").trim().to_string();
    if name.is_empty() || name.len() > 200 {
        return Err(DataError::Invalid("manifest name missing or too long".into()));
    }
    let version = get_str(&v, "version").unwrap_or("").trim().to_string();
    let version_ok = !version.is_empty()
        && version.split('.').count() <= 4
        && version
            .split('.')
            .all(|p| !p.is_empty() && p.chars().all(|c| c.is_ascii_digit()));
    if !version_ok {
        return Err(DataError::Invalid(format!("bad manifest version: {version}")));
    }
    let mut content_script_matches = Vec::new();
    for cs in get_arr(&v, "content_scripts") {
        content_script_matches.extend(str_list(cs, "matches"));
    }
    Ok(Manifest {
        name,
        version,
        manifest_version,
        description: get_str(&v, "description").unwrap_or("").to_string(),
        permissions: str_list(&v, "permissions"),
        host_permissions: str_list(&v, "host_permissions"),
        content_script_matches,
        background_service_worker: v
            .get("background")
            .and_then(|b| get_str(b, "service_worker"))
            .map(|s| s.to_string()),
        action_popup: v
            .get("action")
            .and_then(|a| get_str(a, "default_popup"))
            .map(|s| s.to_string()),
        default_locale: get_str(&v, "default_locale").map(|s| s.to_string()),
        icon_path: crate::favicons::manifest_icon_path(json_text),
    })
}

// ------------------------------------------------------------ risk model

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum PermissionRisk {
    Low,
    Medium,
    High,
    Critical,
}

impl PermissionRisk {
    pub fn label(self) -> &'static str {
        match self {
            PermissionRisk::Low => "low",
            PermissionRisk::Medium => "medium",
            PermissionRisk::High => "high",
            PermissionRisk::Critical => "critical",
        }
    }
}

/// Risk of one API permission. Unknown permissions are Medium — an
/// unrecognised capability should never default to "safe".
pub fn permission_risk(permission: &str) -> PermissionRisk {
    match permission {
        // Can read/modify everything, or exfiltrate broadly.
        "debugger" | "proxy" | "privacy" | "webRequestBlocking" | "nativeMessaging"
        | "management" | "browsingData" => PermissionRisk::Critical,
        // Broad read access to user data / page content.
        "cookies" | "history" | "tabs" | "webRequest" | "webNavigation"
        | "scripting" | "downloads" | "bookmarks" | "topSites" | "sessions"
        | "clipboardRead" | "pageCapture" | "tabCapture" | "desktopCapture"
        | "geolocation" | "identity" => PermissionRisk::High,
        "activeTab" | "storage" | "alarms" | "notifications" | "contextMenus"
        | "sidePanel" | "offscreen" | "idle" | "power" | "unlimitedStorage"
        | "clipboardWrite" | "favicon" | "readingList" => PermissionRisk::Low,
        _ => PermissionRisk::Medium,
    }
}

/// Risk of one host pattern: `<all_urls>` / `*://*/*` is Critical,
/// a wildcard host is High, a single host is Medium.
pub fn host_pattern_risk(pattern: &str) -> PermissionRisk {
    let p = pattern.trim();
    if p == "<all_urls>" || p == "*://*/*" || p == "http://*/*" || p == "https://*/*" {
        PermissionRisk::Critical
    } else if p.contains("://*.") || p.starts_with("*.") {
        PermissionRisk::High
    } else {
        PermissionRisk::Medium
    }
}

/// Worst risk across API + host + content-script access, for the
/// install prompt. Content scripts on all URLs count as host access.
pub fn overall_risk(manifest: &Manifest) -> PermissionRisk {
    let mut worst = PermissionRisk::Low;
    for p in &manifest.permissions {
        worst = worst.max(permission_risk(p));
    }
    for p in manifest.host_permissions.iter().chain(&manifest.content_script_matches) {
        worst = worst.max(host_pattern_risk(p));
    }
    worst
}

/// Human-readable permission summary lines for the install prompt,
/// riskiest first.
pub fn permission_summary(manifest: &Manifest) -> Vec<String> {
    let mut lines: Vec<(PermissionRisk, String)> = manifest
        .permissions
        .iter()
        .map(|p| (permission_risk(p), format!("permission: {p}")))
        .chain(
            manifest
                .host_permissions
                .iter()
                .map(|p| (host_pattern_risk(p), format!("site access: {p}"))),
        )
        .collect();
    lines.sort_by(|a, b| b.0.cmp(&a.0));
    lines.into_iter().map(|(_, l)| l).collect()
}

// ---------------------------------------------------------- match patterns

/// Simplified Chrome match-pattern check against a URL.
/// Supports `<all_urls>`, `*` scheme, `*.host`, exact host, and a
/// path that is `/*`, an exact path, or a `prefix*`.
pub fn match_pattern_matches(pattern: &str, url: &str) -> bool {
    let pattern = pattern.trim();
    if pattern == "<all_urls>" {
        return url.starts_with("http://") || url.starts_with("https://");
    }
    let Some((scheme_pat, rest)) = pattern.split_once("://") else {
        return false;
    };
    let Some((url_scheme, url_rest)) = url.split_once("://") else {
        return false;
    };
    let scheme_ok = scheme_pat == "*"
        && (url_scheme == "http" || url_scheme == "https")
        || scheme_pat.eq_ignore_ascii_case(url_scheme);
    if !scheme_ok {
        return false;
    }
    let (host_pat, path_pat) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/*"),
    };
    let Some(host) = host_of(url) else { return false };
    let host_ok = if host_pat == "*" {
        true
    } else if let Some(suffix) = host_pat.strip_prefix("*.") {
        host == suffix
            || (host.len() > suffix.len() + 1
                && host.ends_with(suffix)
                && host.as_bytes()[host.len() - suffix.len() - 1] == b'.')
    } else {
        host_pat.eq_ignore_ascii_case(&host)
    };
    if !host_ok {
        return false;
    }
    let path = url_rest
        .find('/')
        .map(|i| &url_rest[i..])
        .unwrap_or("/")
        .split(['?', '#'])
        .next()
        .unwrap_or("/");
    if path_pat == "/*" || path_pat == "*" {
        true
    } else if let Some(prefix) = path_pat.strip_suffix('*') {
        path.starts_with(prefix)
    } else {
        path == path_pat
    }
}

// ---------------------------------------------------------------- registry

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SiteAccess {
    /// May run wherever its manifest host permissions allow.
    OnAllSites,
    /// Only on these host patterns (user-narrowed).
    OnSpecificSites(Vec<String>),
    /// Only after the user clicks the extension (activeTab style).
    OnClick,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExtensionRecord {
    /// Stable id derived from name+version (not a store id).
    pub id: String,
    pub manifest: Manifest,
    pub enabled: bool,
    pub site_access: SiteAccess,
    pub installed_ms: i64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ExtensionRegistry {
    records: Vec<ExtensionRecord>,
}

pub fn extension_id(name: &str, version: &str) -> String {
    to_hex(&sha256(format!("oxide-ext:{name}@{version}").as_bytes()))[..32].to_string()
}

impl ExtensionRegistry {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn list(&self) -> &[ExtensionRecord] {
        &self.records
    }
    pub fn get(&self, id: &str) -> Option<&ExtensionRecord> {
        self.records.iter().find(|r| r.id == id)
    }
    fn get_mut(&mut self, id: &str) -> Result<&mut ExtensionRecord> {
        self.records
            .iter_mut()
            .find(|r| r.id == id)
            .ok_or_else(|| DataError::NotFound(format!("extension {id}")))
    }

    /// Install (or update in place when name+version already exist —
    /// enabled/site-access choices survive an update).
    pub fn install(&mut self, manifest: Manifest, now_ms: i64) -> Result<String> {
        let id = extension_id(&manifest.name, &manifest.version);
        if let Some(existing) = self.records.iter_mut().find(|r| r.id == id) {
            existing.manifest = manifest;
            return Ok(id);
        }
        if self.records.len() >= MAX_EXTENSIONS {
            return Err(DataError::Invalid(format!("at most {MAX_EXTENSIONS} extensions")));
        }
        self.records.push(ExtensionRecord {
            id: id.clone(),
            manifest,
            enabled: true,
            site_access: SiteAccess::OnAllSites,
            installed_ms: now_ms,
        });
        Ok(id)
    }

    /// Install under a caller-supplied id (the real Chrome Web Store
    /// id for store installs, so registry, profile directory and
    /// Chromium's own extension id all agree).
    pub fn install_with_id(&mut self, id: &str, manifest: Manifest, now_ms: i64) -> Result<String> {
        if !is_valid_extension_id(id) {
            return Err(DataError::Invalid(format!("bad extension id: {id}")));
        }
        if let Some(existing) = self.records.iter_mut().find(|r| r.id == id) {
            existing.manifest = manifest;
            return Ok(id.to_string());
        }
        if self.records.len() >= MAX_EXTENSIONS {
            return Err(DataError::Invalid(format!("at most {MAX_EXTENSIONS} extensions")));
        }
        self.records.push(ExtensionRecord {
            id: id.to_string(), manifest, enabled: true,
            site_access: SiteAccess::OnAllSites, installed_ms: now_ms,
        });
        Ok(id.to_string())
    }

    pub fn set_enabled(&mut self, id: &str, enabled: bool) -> Result<()> {
        self.get_mut(id)?.enabled = enabled;
        Ok(())
    }
    pub fn remove(&mut self, id: &str) -> Result<()> {
        let before = self.records.len();
        self.records.retain(|r| r.id != id);
        if self.records.len() == before {
            return Err(DataError::NotFound(format!("extension {id}")));
        }
        Ok(())
    }
    pub fn set_site_access(&mut self, id: &str, access: SiteAccess) -> Result<()> {
        self.get_mut(id)?.site_access = access;
        Ok(())
    }

    /// May this extension run on `url` right now? Disabled extensions
    /// never run; OnClick needs a user gesture (shell passes
    /// `user_invoked`); OnSpecificSites narrows the manifest's own
    /// host permissions, never widens them.
    pub fn allows_site(&self, id: &str, url: &str, user_invoked: bool) -> bool {
        let Some(rec) = self.get(id) else { return false };
        if !rec.enabled {
            return false;
        }
        let manifest_allows = rec.manifest.host_permissions.is_empty()
            && rec.manifest.content_script_matches.is_empty()
            || rec
                .manifest
                .host_permissions
                .iter()
                .chain(&rec.manifest.content_script_matches)
                .any(|p| match_pattern_matches(p, url));
        if !manifest_allows {
            return false;
        }
        match &rec.site_access {
            SiteAccess::OnAllSites => true,
            SiteAccess::OnClick => user_invoked,
            SiteAccess::OnSpecificSites(patterns) => {
                patterns.iter().any(|p| match_pattern_matches(p, url))
            }
        }
    }

    // ---------------------------------------------------------- persist
    pub fn to_json(&self) -> Value {
        json!({ "extensions": self.records.iter().map(|r| json!({
            "id": r.id,
            "enabled": r.enabled,
            "installed_ms": r.installed_ms,
            "site_access": match &r.site_access {
                SiteAccess::OnAllSites => json!({"mode": "all"}),
                SiteAccess::OnClick => json!({"mode": "click"}),
                SiteAccess::OnSpecificSites(p) => json!({"mode": "specific", "patterns": p}),
            },
            "manifest": {
                "name": r.manifest.name,
                "version": r.manifest.version,
                "manifest_version": r.manifest.manifest_version,
                "description": r.manifest.description,
                "permissions": r.manifest.permissions,
                "host_permissions": r.manifest.host_permissions,
                "content_script_matches": r.manifest.content_script_matches,
                "background_service_worker": r.manifest.background_service_worker,
                "action_popup": r.manifest.action_popup,
                "default_locale": r.manifest.default_locale,
                "icon_path": r.manifest.icon_path,
            },
        })).collect::<Vec<_>>() })
    }

    pub fn from_json(v: &Value) -> Self {
        let mut out = ExtensionRegistry::default();
        for r in get_arr(v, "extensions") {
            if out.records.len() >= MAX_EXTENSIONS {
                break;
            }
            let Some(m) = r.get("manifest") else { continue };
            let manifest = Manifest {
                name: get_str(m, "name").unwrap_or("").to_string(),
                version: get_str(m, "version").unwrap_or("").to_string(),
                manifest_version: get_u64(m, "manifest_version").unwrap_or(3),
                description: get_str(m, "description").unwrap_or("").to_string(),
                permissions: str_list(m, "permissions"),
                host_permissions: str_list(m, "host_permissions"),
                content_script_matches: str_list(m, "content_script_matches"),
                background_service_worker: get_str(m, "background_service_worker").map(|s| s.into()),
                action_popup: get_str(m, "action_popup").map(|s| s.into()),
                default_locale: get_str(m, "default_locale").map(|s| s.into()),
                // Re-validate on load: a tampered registry file must
                // not smuggle a traversal path into the shell.
                icon_path: get_str(m, "icon_path")
                    .and_then(crate::favicons::valid_icon_path),
            };
            if manifest.name.is_empty() || manifest.version.is_empty() {
                continue;
            }
            let id = get_str(r, "id")
                .map(|s| s.to_string())
                .unwrap_or_else(|| extension_id(&manifest.name, &manifest.version));
            if out.get(&id).is_some() {
                continue;
            }
            let site_access = match r.get("site_access") {
                Some(sa) => match get_str(sa, "mode") {
                    Some("click") => SiteAccess::OnClick,
                    Some("specific") => SiteAccess::OnSpecificSites(str_list(sa, "patterns")),
                    _ => SiteAccess::OnAllSites,
                },
                None => SiteAccess::OnAllSites,
            };
            out.records.push(ExtensionRecord {
                id,
                manifest,
                enabled: get_bool(r, "enabled").unwrap_or(true),
                site_access,
                installed_ms: get_i64(r, "installed_ms").unwrap_or(0),
            });
        }
        out
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        save_json(path, &self.to_json())
    }
    pub fn load(path: &Path) -> Result<Self> {
        Ok(Self::from_json(&load_json(path)?.data))
    }
}

// ------------------------------------------------- Web Store install (in-tab)
//
// Why this exists (docs/BRAVE-WEBSTORE-CEF.md): Brave is a full
// Chromium fork, so the Web Store is an ordinary tab and Chromium's
// own `chrome.webstorePrivate` install flow runs in it. Oxide is CEF:
// Alloy-style tabs (our whole UI) never get `webstorePrivate`, only
// Chrome-style windows do — which is why the store used to open in a
// separate Chrome-looking window. To keep the store inside an Oxide
// tab like Brave, Oxide runs its own install pipeline instead:
//   1. store detail page in a normal tab, "Add to Oxide" button
//      injected by webstore_brand.js (the store's own button is
//      inert without webstorePrivate);
//   2. shell downloads the signed CRX from Google's update service
//      (same endpoint Chromium's updater uses), reads manifest.json
//      out of it, and shows an Oxide permission prompt;
//   3. on confirm, the CRX is registered as a Chromium *external
//      extension* in the profile, so Chromium itself verifies the
//      CRX signature, unpacks, persists and updates it — no
//      unpacked/developer-mode hack, and it survives restart.
// Honest limits: external extensions are picked up at browser
// startup, so a restart finishes the install; themes/apps and MV2
// are rejected; Google still operates the store and the update
// endpoint (the user chose to install from there).

/// Chrome extension ids are 32 chars from a-p (base16-ish encoding
/// of the first 16 bytes of SHA-256 of the public key).
pub fn is_valid_extension_id(id: &str) -> bool {
    id.len() == 32 && id.bytes().all(|b| (b'a'..=b'p').contains(&b))
}

/// Extension id from a Web Store detail URL
/// (`/detail/<slug>/<id>` or legacy `/detail/<id>`), exact-host only.
pub fn webstore_detail_id(url: &str) -> Option<String> {
    if !is_chrome_web_store_url(url) { return None; }
    let path = url.split(['?', '#']).next().unwrap_or(url);
    let segments: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
    // segments: [https:, host, detail, slug?, id] (legacy adds webstore)
    let pos = segments.iter().position(|s| *s == "detail")?;
    let id = segments.get(pos + 1).filter(|s| is_valid_extension_id(s))
        .or_else(|| segments.get(pos + 2).filter(|s| is_valid_extension_id(s)))?;
    Some(id.to_string())
}

/// Google update-service URL for the signed CRX of `id` — the same
/// on-demand endpoint Chromium browsers use for store installs.
pub fn crx_download_url(id: &str) -> Option<String> {
    if !is_valid_extension_id(id) { return None; }
    Some(format!(
        "https://clients2.google.com/service/update2/crx?response=redirect\
         &prodversion=158.0.0.0&acceptformat=crx2,crx3\
         &x=id%3D{id}%26installsource%3Dondemand%26uc"))
}

/// Byte offset of the ZIP payload inside a CRX2/CRX3 file, after
/// validating the magic + header lengths. Signature verification is
/// deliberately NOT done here: Chromium verifies the CRX when it
/// installs the external extension, and a bad signature simply
/// never installs. We only need the manifest for the prompt.
pub fn crx_zip_offset(bytes: &[u8]) -> Result<usize> {
    let bad = |m: &str| DataError::Invalid(format!("crx: {m}"));
    if bytes.len() < 16 || &bytes[0..4] != b"Cr24" {
        return Err(bad("not a CRX file"));
    }
    let u32le = |o: usize| u32::from_le_bytes(bytes[o..o + 4].try_into().unwrap()) as usize;
    let offset = match u32le(4) {
        2 => {
            // CRX2: pubkey len + signature len follow the version.
            16usize.checked_add(u32le(8)).and_then(|n| n.checked_add(u32le(12)))
                .ok_or_else(|| bad("header overflow"))?
        }
        3 => 12usize.checked_add(u32le(8)).ok_or_else(|| bad("header overflow"))?,
        v => return Err(bad(&format!("unsupported CRX version {v}"))),
    };
    if offset >= bytes.len() || &bytes[offset..offset + 2] != b"PK" {
        return Err(bad("zip payload not found"));
    }
    Ok(offset)
}

/// Extract one file (e.g. `manifest.json`) from a ZIP/CRX payload.
/// Minimal central-directory reader: stored + deflate entries only,
/// size-capped, no path traversal (exact name match only).
pub fn zip_extract_entry(zip: &[u8], wanted: &str) -> Result<Vec<u8>> {
    let bad = |m: &str| DataError::Invalid(format!("zip: {m}"));
    if zip.len() < 22 { return Err(bad("too small")); }
    // End-of-central-directory record, scanning the trailing comment window.
    let scan = zip.len().saturating_sub(22 + 65536);
    let eocd = (scan..=zip.len() - 22).rev()
        .find(|&i| &zip[i..i + 4] == b"PK\x05\x06")
        .ok_or_else(|| bad("no end of central directory"))?;
    let u16le = |o: usize| u16::from_le_bytes(zip[o..o + 2].try_into().unwrap()) as usize;
    let u32le = |o: usize| u32::from_le_bytes(zip[o..o + 4].try_into().unwrap()) as usize;
    let count = u16le(eocd + 10);
    let mut pos = u32le(eocd + 16);
    for _ in 0..count {
        if pos + 46 > zip.len() || &zip[pos..pos + 4] != b"PK\x01\x02" {
            return Err(bad("corrupt central directory"));
        }
        let method = u16le(pos + 10);
        let comp_size = u32le(pos + 20);
        let name_len = u16le(pos + 28);
        let extra_len = u16le(pos + 30);
        let comment_len = u16le(pos + 32);
        let local = u32le(pos + 42);
        let name = String::from_utf8_lossy(
            zip.get(pos + 46..pos + 46 + name_len).ok_or_else(|| bad("truncated"))?)
            .to_string();
        if name == wanted {
            if comp_size > 8 * 1024 * 1024 { return Err(bad("entry too large")); }
            if local + 30 > zip.len() || &zip[local..local + 4] != b"PK\x03\x04" {
                return Err(bad("corrupt local header"));
            }
            let data = local + 30 + u16le(local + 26) + u16le(local + 28);
            let comp = zip.get(data..data + comp_size)
                .ok_or_else(|| bad("truncated entry"))?;
            return match method {
                0 => Ok(comp.to_vec()),
                8 => {
                    use std::io::Read;
                    let mut out = Vec::new();
                    flate2::read::DeflateDecoder::new(comp)
                        .take(8 * 1024 * 1024 + 1)
                        .read_to_end(&mut out)
                        .map_err(|e| bad(&format!("inflate: {e}")))?;
                    if out.len() > 8 * 1024 * 1024 { return Err(bad("entry too large")); }
                    Ok(out)
                }
                m => Err(bad(&format!("unsupported compression {m}"))),
            };
        }
        pos += 46 + name_len + extra_len + comment_len;
    }
    Err(bad(&format!("{wanted} not in archive")))
}

/// `manifest.json` text from CRX bytes.
pub fn crx_manifest_json(bytes: &[u8]) -> Result<String> {
    let offset = crx_zip_offset(bytes)?;
    let raw = zip_extract_entry(&bytes[offset..], "manifest.json")?;
    String::from_utf8(raw).map_err(|_| DataError::Invalid("manifest not utf-8".into()))
}

/// Resolve a `__MSG_key__` manifest name/description against the
/// extension's `_locales/<locale>/messages.json` inside the CRX.
/// Non-localized values pass through unchanged.
pub fn crx_resolve_localized(bytes: &[u8], locale: Option<&str>, value: &str) -> String {
    let Some(key) = value.strip_prefix("__MSG_").and_then(|v| v.strip_suffix("__")) else {
        return value.to_string();
    };
    let Ok(offset) = crx_zip_offset(bytes) else { return value.to_string() };
    for loc in [locale.unwrap_or("en"), "en"] {
        let path = format!("_locales/{loc}/messages.json");
        if let Ok(raw) = zip_extract_entry(&bytes[offset..], &path) {
            if let Ok(v) = serde_json::from_slice::<Value>(&raw) {
                // Message keys are case-insensitive in Chrome.
                for (k, entry) in v.as_object().map(|o| o.iter()).into_iter().flatten() {
                    if k.eq_ignore_ascii_case(key) {
                        if let Some(msg) = entry.get("message").and_then(|m| m.as_str()) {
                            return msg.to_string();
                        }
                    }
                }
            }
        }
    }
    value.to_string()
}

/// Chromium external-extension descriptor JSON
/// (`<profile>/Default/External Extensions/<id>.json`). The update
/// URL makes Chromium keep the extension updated from Google's
/// service exactly like a store install.
pub fn external_extension_json(crx_path: &str, version: &str) -> String {
    json!({
        "external_crx": crx_path,
        "external_version": version,
        "external_update_url": "https://clients2.google.com/service/update2/crx",
    }).to_string()
}


// ------------------------------------------------- developer mode: pack / load packed
//
// Chrome's developer mode adds Load unpacked / Pack extension /
// Update. Oxide mirrors it honestly for CEF: packing produces a
// plain ZIP of the extension folder (a signed .crx needs a private
// key Oxide does not generate or store), and "load packed" accepts
// that ZIP (extracted locally, traversal-safe) or a real signed
// .crx (registered as an external extension so Chromium verifies
// the signature itself).

/// CRC-32 (IEEE) for ZIP entries.
pub fn crc32(bytes: &[u8]) -> u32 {
    let mut crc = 0xffff_ffffu32;
    for &b in bytes {
        crc ^= u32::from(b);
        for _ in 0..8 {
            crc = (crc >> 1) ^ (0xedb8_8320 & (0u32).wrapping_sub(crc & 1));
        }
    }
    !crc
}

/// Build a stored (uncompressed) ZIP from (name, bytes) entries.
/// Names must be relative, forward-slash paths without `..`.
pub fn zip_pack(entries: &[(String, Vec<u8>)]) -> Result<Vec<u8>> {
    let bad = |m: &str| DataError::Invalid(format!("pack: {m}"));
    if entries.is_empty() { return Err(bad("nothing to pack")); }
    if entries.len() > 4096 { return Err(bad("too many files")); }
    let total: usize = entries.iter().map(|(_, d)| d.len()).sum();
    if total > 128 * 1024 * 1024 { return Err(bad("extension too large")); }
    let mut out = Vec::new();
    let mut central = Vec::new();
    for (name, data) in entries {
        if name.is_empty() || name.starts_with('/') || name.contains('\\')
            || name.split('/').any(|p| p == ".." || p.is_empty()) {
            return Err(bad("unsafe file name"));
        }
        let local = out.len() as u32;
        let crc = crc32(data);
        out.extend_from_slice(b"PK\x03\x04");
        out.extend_from_slice(&[20,0,0,0,0,0,0,0,0,0]); // version/flags/method/time/date
        out.extend_from_slice(&crc.to_le_bytes());
        out.extend_from_slice(&(data.len() as u32).to_le_bytes());
        out.extend_from_slice(&(data.len() as u32).to_le_bytes());
        out.extend_from_slice(&(name.len() as u16).to_le_bytes());
        out.extend_from_slice(&0u16.to_le_bytes());
        out.extend_from_slice(name.as_bytes());
        out.extend_from_slice(data);
        central.extend_from_slice(b"PK\x01\x02");
        central.extend_from_slice(&[20,0,20,0,0,0,0,0,0,0,0,0]);
        central.extend_from_slice(&crc.to_le_bytes());
        central.extend_from_slice(&(data.len() as u32).to_le_bytes());
        central.extend_from_slice(&(data.len() as u32).to_le_bytes());
        central.extend_from_slice(&(name.len() as u16).to_le_bytes());
        central.extend_from_slice(&[0u8;12]);
        central.extend_from_slice(&local.to_le_bytes());
        central.extend_from_slice(name.as_bytes());
    }
    let cd = out.len() as u32;
    out.extend_from_slice(&central);
    out.extend_from_slice(b"PK\x05\x06");
    out.extend_from_slice(&[0u8;4]);
    out.extend_from_slice(&(entries.len() as u16).to_le_bytes());
    out.extend_from_slice(&(entries.len() as u16).to_le_bytes());
    out.extend_from_slice(&(central.len() as u32).to_le_bytes());
    out.extend_from_slice(&cd.to_le_bytes());
    out.extend_from_slice(&0u16.to_le_bytes());
    Ok(out)
}

/// All file entries of a ZIP (stored + deflate), traversal-safe
/// names only, capped count/size. Used to load a packed .zip.
pub fn zip_extract_all(zip: &[u8]) -> Result<Vec<(String, Vec<u8>)>> {
    let bad = |m: &str| DataError::Invalid(format!("zip: {m}"));
    if zip.len() < 22 { return Err(bad("too small")); }
    let scan = zip.len().saturating_sub(22 + 65536);
    let eocd = (scan..=zip.len() - 22).rev()
        .find(|&i| &zip[i..i+4] == b"PK\x05\x06")
        .ok_or_else(|| bad("no end of central directory"))?;
    let u16le = |o: usize| u16::from_le_bytes(zip[o..o+2].try_into().unwrap()) as usize;
    let count = u16le(eocd + 10);
    if count > 4096 { return Err(bad("too many files")); }
    // Names first (central directory), then extract each by name.
    let u32le = |o: usize| u32::from_le_bytes(zip[o..o+4].try_into().unwrap()) as usize;
    let mut pos = u32le(eocd + 16);
    let mut names = Vec::new();
    for _ in 0..count {
        if pos + 46 > zip.len() || &zip[pos..pos+4] != b"PK\x01\x02" {
            return Err(bad("corrupt central directory"));
        }
        let name_len = u16le(pos + 28);
        let name = String::from_utf8_lossy(
            zip.get(pos+46..pos+46+name_len).ok_or_else(|| bad("truncated"))?)
            .to_string();
        if !name.ends_with('/') {
            if name.starts_with('/') || name.contains('\\')
                || name.split('/').any(|p| p == "..") {
                return Err(bad("unsafe path in archive"));
            }
            names.push(name);
        }
        pos += 46 + name_len + u16le(pos+30) + u16le(pos+32);
    }
    let mut out = Vec::new();
    let mut total = 0usize;
    for name in names {
        let data = zip_extract_entry(zip, &name)?;
        total += data.len();
        if total > 128 * 1024 * 1024 { return Err(bad("archive too large")); }
        out.push((name, data));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    const MANIFEST: &str = r#"{
        "manifest_version": 3,
        "name": "uBlock-ish",
        "version": "1.2.3",
        "description": "Blocks stuff",
        "permissions": ["storage", "declarativeNetRequest", "tabs"],
        "host_permissions": ["<all_urls>"],
        "background": {"service_worker": "sw.js"},
        "icons": {"16": "icons/16.png", "128": "icons/128.png"},
        "action": {"default_popup": "popup.html"},
        "content_scripts": [{"matches": ["*://*.example.com/*"], "js": ["c.js"]}]
    }"#;

    #[test]
    fn parses_mv3_and_rejects_mv2() {
        let m = parse_manifest(MANIFEST).unwrap();
        assert_eq!(m.name, "uBlock-ish");
        assert_eq!(m.version, "1.2.3");
        assert_eq!(m.background_service_worker.as_deref(), Some("sw.js"));
        assert_eq!(m.icon_path.as_deref(), Some("icons/128.png"));
        assert_eq!(m.content_script_matches, vec!["*://*.example.com/*"]);
        assert!(parse_manifest(r#"{"manifest_version":2,"name":"Old","version":"1.0"}"#).is_err());
        assert!(parse_manifest(r#"{"manifest_version":3,"version":"1.0"}"#).is_err());
        assert!(parse_manifest(r#"{"manifest_version":3,"name":"X","version":"1.x"}"#).is_err());
        assert!(parse_manifest("not json").is_err());
    }

    #[test]
    fn risk_classification() {
        assert_eq!(permission_risk("storage"), PermissionRisk::Low);
        assert_eq!(permission_risk("cookies"), PermissionRisk::High);
        assert_eq!(permission_risk("debugger"), PermissionRisk::Critical);
        assert_eq!(permission_risk("someFutureApi"), PermissionRisk::Medium);
        assert_eq!(host_pattern_risk("<all_urls>"), PermissionRisk::Critical);
        assert_eq!(host_pattern_risk("*://*.example.com/*"), PermissionRisk::High);
        assert_eq!(host_pattern_risk("https://example.com/*"), PermissionRisk::Medium);
        // <all_urls> dominates the summary.
        assert_eq!(overall_risk(&parse_manifest(MANIFEST).unwrap()), PermissionRisk::Critical);
        let tame = parse_manifest(
            r#"{"manifest_version":3,"name":"Tame","version":"1.0","permissions":["storage","activeTab"]}"#,
        )
        .unwrap();
        assert_eq!(overall_risk(&tame), PermissionRisk::Low);
        assert!(permission_summary(&parse_manifest(MANIFEST).unwrap())[0].contains("<all_urls>"));
    }

    #[test]
    fn match_patterns() {
        assert!(match_pattern_matches("<all_urls>", "https://anything.example/x"));
        assert!(!match_pattern_matches("<all_urls>", "file:///etc/passwd"));
        assert!(match_pattern_matches("*://*.example.com/*", "https://a.b.example.com/p"));
        assert!(match_pattern_matches("*://*.example.com/*", "http://example.com/p"));
        assert!(!match_pattern_matches("*://*.example.com/*", "https://notexample.com/p"));
        assert!(match_pattern_matches("https://example.com/foo*", "https://example.com/foobar"));
        assert!(!match_pattern_matches("https://example.com/foo*", "http://example.com/foobar"));
        assert!(!match_pattern_matches("https://example.com/foo", "https://example.com/bar"));
        assert!(!match_pattern_matches("garbage", "https://example.com/"));
    }

    #[test]
    fn registry_lifecycle_and_site_access() {
        let mut reg = ExtensionRegistry::new();
        let id = reg.install(parse_manifest(MANIFEST).unwrap(), 100).unwrap();
        assert_eq!(reg.list().len(), 1);
        assert!(reg.allows_site(&id, "https://news.example/page", false));
        // Narrow to specific sites: manifest allows all, user allows one.
        reg.set_site_access(&id, SiteAccess::OnSpecificSites(vec!["https://*.example.com/*".into()]))
            .unwrap();
        assert!(reg.allows_site(&id, "https://www.example.com/", false));
        assert!(!reg.allows_site(&id, "https://other.example/", false));
        // On-click requires invocation.
        reg.set_site_access(&id, SiteAccess::OnClick).unwrap();
        assert!(!reg.allows_site(&id, "https://www.example.com/", false));
        assert!(reg.allows_site(&id, "https://www.example.com/", true));
        // Disabled never runs.
        reg.set_site_access(&id, SiteAccess::OnAllSites).unwrap();
        reg.set_enabled(&id, false).unwrap();
        assert!(!reg.allows_site(&id, "https://www.example.com/", true));
        // Reinstall same name+version updates in place, keeps choices.
        let id2 = reg.install(parse_manifest(MANIFEST).unwrap(), 200).unwrap();
        assert_eq!(id, id2);
        assert_eq!(reg.list().len(), 1);
        assert!(!reg.get(&id).unwrap().enabled);
        // Remove.
        reg.remove(&id).unwrap();
        assert!(reg.remove(&id).is_err());
        assert!(!reg.allows_site(&id, "https://www.example.com/", true));
    }

    #[test]
    fn site_access_cannot_widen_manifest() {
        let mut reg = ExtensionRegistry::new();
        let narrow = parse_manifest(
            r#"{"manifest_version":3,"name":"Narrow","version":"1.0",
                "host_permissions":["https://example.com/*"]}"#,
        )
        .unwrap();
        let id = reg.install(narrow, 0).unwrap();
        reg.set_site_access(&id, SiteAccess::OnSpecificSites(vec!["<all_urls>".into()])).unwrap();
        assert!(reg.allows_site(&id, "https://example.com/", false));
        assert!(!reg.allows_site(&id, "https://other.example/", false));
    }

    #[test]
    fn persist_roundtrip() {
        let mut reg = ExtensionRegistry::new();
        let id = reg.install(parse_manifest(MANIFEST).unwrap(), 42).unwrap();
        reg.set_enabled(&id, false).unwrap();
        reg.set_site_access(&id, SiteAccess::OnClick).unwrap();
        assert_eq!(ExtensionRegistry::from_json(&reg.to_json()), reg);
        let dir = std::env::temp_dir().join(format!("oxide-ext-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("extensions.json");
        reg.save(&path).unwrap();
        assert_eq!(ExtensionRegistry::load(&path).unwrap(), reg);
        let _ = std::fs::remove_dir_all(&dir);
    }
    #[test]
    fn ublock_detection_and_policy() {
        assert!(is_ublock_id(UBLOCK_ORIGIN_ID) && is_ublock_id(UBLOCK_ORIGIN_LITE_ID));
        assert!(!is_ublock_id("demo-dark-reader"));
        assert!(is_ublock_name("uBlock Origin") && is_ublock_name(" uBlock Origin Lite "));
        assert!(!is_ublock_name("uBlock-ish"), "lookalikes must not count");
        assert!(UBLOCK_WEBSTORE_URL.contains(UBLOCK_ORIGIN_LITE_ID));

        let mut reg = ExtensionRegistry::new();
        assert_eq!(reg.ublock_state(), UblockState::default());
        let lite = parse_manifest(
            r#"{"manifest_version":3,"name":"uBlock Origin Lite","version":"2025.1.1"}"#,
        ).unwrap();
        let id = reg.install(lite, 0).unwrap();
        assert_eq!(reg.ublock_state(), UblockState { installed: true, enabled: true });
        reg.set_enabled(&id, false).unwrap();
        assert_eq!(reg.ublock_state(), UblockState { installed: true, enabled: false });

        let on = UblockState { installed: true, enabled: true };
        let absent = UblockState::default();
        // First-run queue: never-asked + absent + not yet queued only.
        assert!(should_queue_ublock_install(UblockDefault::Never, absent, false));
        assert!(!should_queue_ublock_install(UblockDefault::Never, absent, true));
        assert!(!should_queue_ublock_install(UblockDefault::Never, on, false));
        assert!(!should_queue_ublock_install(UblockDefault::On, absent, false));
        assert!(!should_queue_ublock_install(UblockDefault::Off, absent, false));
        // Stand-down needs installed+enabled and no opt-out.
        assert!(shield_stand_down(UblockDefault::Never, on));
        assert!(shield_stand_down(UblockDefault::On, on));
        assert!(!shield_stand_down(UblockDefault::Off, on), "opt-out brings Shield back");
        assert!(!shield_stand_down(UblockDefault::On, absent));
        assert!(!shield_stand_down(UblockDefault::On,
            UblockState { installed: true, enabled: false }));
    }

    #[test]
    fn web_store_url_classifier_is_exact_host() {
        assert!(is_chrome_web_store_url(
            "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh"));
        assert!(is_chrome_web_store_url("https://chromewebstore.google.com/"));
        assert!(is_chrome_web_store_url("https://chrome.google.com/webstore/category/extensions"));
        assert!(is_chrome_web_store_url("https://chrome.google.com/webstore"));
        // Lookalikes / mentions / downgrades get no injection.
        assert!(!is_chrome_web_store_url("https://chromewebstore.google.com.evil.example/"));
        assert!(!is_chrome_web_store_url("https://evil.example/?u=chromewebstore.google.com"));
        assert!(!is_chrome_web_store_url("http://chromewebstore.google.com/"));
        assert!(!is_chrome_web_store_url("https://chrome.google.com/"));
        assert!(!is_chrome_web_store_url("https://chrome.google.com/webstore-evil"));
        assert!(!is_chrome_web_store_url("chromewebstore.google.com/detail/x"));
        assert!(!is_chrome_web_store_url(""));
    }

    #[test]
    fn bundled_getrix_policy() {
        // Default ON; only an explicit off value disables it.
        assert!(bundled_getrix_enabled(None));
        assert!(bundled_getrix_enabled(Some("true")));
        assert!(!bundled_getrix_enabled(Some("false")));
        assert!(!bundled_getrix_enabled(Some("off")));
        assert!(is_getrix_name("Getrix") && is_getrix_name(" Getrix "));
        assert!(!is_getrix_name("Getrix Pro"), "lookalikes must not count");
        // The real bundled manifest shape parses as MV3.
        let mut reg = ExtensionRegistry::new();
        assert!(reg.getrix_record().is_none());
        let m = parse_manifest(
            r#"{"manifest_version":3,"name":"Getrix","version":"0.1.0",
                "permissions":["downloads","nativeMessaging","scripting","webRequest"],
                "host_permissions":["<all_urls>"],
                "background":{"service_worker":"background/index.js"},
                "action":{"default_popup":"popup/index.html"}}"#).unwrap();
        // nativeMessaging + <all_urls> is honestly Critical risk.
        assert_eq!(overall_risk(&m), PermissionRisk::Critical);
        reg.install(m, 0).unwrap();
        assert!(reg.getrix_record().unwrap().enabled);
    }

    #[test]
    fn secure_prefs_enabled_parsing() {
        let prefs = format!(
            r#"{{"extensions":{{"settings":{{"{}":{{"state":1}},"other":{{"state":0}}}}}}}}"#,
            UBLOCK_ORIGIN_LITE_ID);
        assert_eq!(secure_prefs_extension_enabled(&prefs, UBLOCK_ORIGIN_LITE_ID), Some(true));
        assert_eq!(secure_prefs_extension_enabled(&prefs, "other"), Some(false));
        assert_eq!(secure_prefs_extension_enabled(&prefs, "missing"), None);
        assert_eq!(secure_prefs_extension_enabled("not json", UBLOCK_ORIGIN_LITE_ID), None);
        assert_eq!(secure_prefs_extension_enabled("{}", UBLOCK_ORIGIN_LITE_ID), None);
    }

    #[test]
    fn webstore_install_helpers() {
        let id = UBLOCK_ORIGIN_LITE_ID;
        assert!(is_valid_extension_id(id));
        assert!(!is_valid_extension_id("ddkjiahejlhfcafbddmgiahcphecmpf")); // 31
        assert!(!is_valid_extension_id("zdkjiahejlhfcafbddmgiahcphecmpfh")); // z not a-p
        assert_eq!(webstore_detail_id(&format!(
            "https://chromewebstore.google.com/detail/ublock-origin-lite/{id}?hl=en")).as_deref(),
            Some(id));
        assert_eq!(webstore_detail_id(&format!(
            "https://chrome.google.com/webstore/detail/{id}")).as_deref(), Some(id));
        assert_eq!(webstore_detail_id("https://chromewebstore.google.com/category/extensions"), None);
        assert_eq!(webstore_detail_id(&format!("https://evil.example/detail/x/{id}")), None);
        let url = crx_download_url(id).unwrap();
        assert!(url.starts_with("https://clients2.google.com/service/update2/crx?"));
        assert!(url.contains(&format!("id%3D{id}")));
        assert!(crx_download_url("../etc/passwd").is_none());
        let json = external_extension_json("/p/ext.crx", "1.2.3");
        assert!(json.contains("external_crx") && json.contains("1.2.3"));
        // Registry keeps the real store id.
        let mut reg = ExtensionRegistry::new();
        let m = parse_manifest(
            r#"{"manifest_version":3,"name":"uBlock Origin Lite","version":"1.0"}"#).unwrap();
        assert_eq!(reg.install_with_id(id, m, 0).unwrap(), id);
        assert!(reg.get(id).is_some());
        assert!(reg.install_with_id("nope", parse_manifest(
            r#"{"manifest_version":3,"name":"X","version":"1.0"}"#).unwrap(), 0).is_err());
    }

    #[test]
    fn crx_manifest_extraction() {
        // Minimal stored-entry ZIP with manifest.json, wrapped as CRX3.
        let manifest = br#"{"manifest_version":3,"name":"__MSG_appName__","version":"2.0","default_locale":"en"}"#;
        let messages = br#"{"appName":{"message":"Real Name"}}"#;
        let zip = make_stored_zip(&[("manifest.json", manifest),
            ("_locales/en/messages.json", messages)]);
        let mut crx = b"Cr24".to_vec();
        crx.extend_from_slice(&3u32.to_le_bytes());
        crx.extend_from_slice(&4u32.to_le_bytes()); // header len
        crx.extend_from_slice(&[0u8; 4]);
        crx.extend_from_slice(&zip);
        assert_eq!(crx_zip_offset(&crx).unwrap(), 16);
        let text = crx_manifest_json(&crx).unwrap();
        let m = parse_manifest(&text).unwrap();
        assert_eq!(crx_resolve_localized(&crx, m.default_locale.as_deref(), &m.name),
            "Real Name");
        assert_eq!(crx_resolve_localized(&crx, None, "Plain"), "Plain");
        assert!(crx_manifest_json(b"not a crx at all......").is_err());
        assert!(zip_extract_entry(&zip, "missing.txt").is_err());
    }

    #[test]
    fn pack_and_load_packed_zip() {
        assert_eq!(crc32(b"123456789"), 0xcbf4_3926);
        let entries = vec![
            ("manifest.json".to_string(), br#"{"manifest_version":3,"name":"P","version":"1.0"}"#.to_vec()),
            ("icons/16.png".to_string(), vec![1u8,2,3]),
        ];
        let zip = zip_pack(&entries).unwrap();
        assert_eq!(zip_extract_all(&zip).unwrap(), entries);
        assert_eq!(zip_extract_entry(&zip, "manifest.json").unwrap(), entries[0].1);
        assert!(zip_pack(&[("../evil".into(), vec![1])]).is_err());
        assert!(zip_pack(&[]).is_err());
    }

    fn make_stored_zip(entries: &[(&str, &[u8])]) -> Vec<u8> {
        let mut out = Vec::new();
        let mut central = Vec::new();
        for (name, data) in entries {
            let local = out.len() as u32;
            out.extend_from_slice(b"PK\x03\x04");
            out.extend_from_slice(&[20, 0, 0, 0, 0, 0, 0, 0, 0, 0]); // ver/flags/method/time/date
            out.extend_from_slice(&0u32.to_le_bytes()); // crc (reader ignores)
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
            central.extend_from_slice(&[0u8; 12]); // extra/comment/disk/int-attr/ext-attr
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

