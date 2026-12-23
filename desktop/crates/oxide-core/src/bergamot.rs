//! Bergamot language-pack manager — core logic only.
//!
//! Bergamot (Mozilla's offline translation engine) is Oxide's
//! eventual local translation backend; [`crate::translate`]'s
//! glossary is the stopgap until packs land. This module owns
//! everything about packs except downloading them and running the
//! engine:
//!
//! - the pack **manifest** format (pair, version, files with
//!   SHA-256 + size, optional source URL for the shell's
//!   downloader);
//! - **install** from a staged directory: every file is verified
//!   (size + streaming SHA-256) before and after copying, then the
//!   pack directory is renamed into place atomically, so a failed
//!   or interrupted install never leaves a half-pack that looks
//!   usable;
//! - **availability**: which pairs are installed and usable, and
//!   routing — direct pair if present, otherwise pivot through
//!   English (`es->en` + `en->de`), which is how Bergamot packs
//!   are normally combined;
//! - **verification** of an installed pack on demand.
//!
//! Honest limits:
//! - **No models are bundled** with Oxide and none are downloaded
//!   here: [`bundled_pack_count`] is 0 and this module has no
//!   network code. The shell downloads pack files (only on user
//!   request — packs are tens of MB) into a staging directory and
//!   calls [`BergamotPacks::install_staged`].
//! - A manifest's hashes are only as trustworthy as the manifest.
//!   The shell must obtain catalogs/manifests over HTTPS from a
//!   source it trusts (ideally a signed catalog, like the update
//!   manifest in [`crate::update`]); this module verifies files
//!   match the manifest, not that the manifest is genuine.
//! - [`BergamotPacks::status`] is a quick check (manifest parses,
//!   files exist with the right sizes). Full hash verification is
//!   [`BergamotPacks::verify_installed`] — call it after install
//!   (install already does), on suspicion, or periodically; hashing
//!   tens of MB on every availability check would be wasteful.
//! - The engine itself (loading models, translating) is not here.
//!
//! Install layout under the manager root (e.g.
//! `<profile>/bergamot/`):
//!
//! ```text
//! bergamot/
//!   es_en/                 <- one directory per pair
//!     1.2.0/               <- one directory per version
//!       manifest.json
//!       model.esen.intgemm.alphas.bin
//!       vocab.esen.spm
//!       lex.50.50.esen.s2t.bin
//! ```

use crate::crypto::{constant_time_eq, from_hex, random_bytes, to_hex};
use crate::error::{DataError, Result};
use crate::persist::{get_arr, get_str, get_u64};
use crate::translate::Lang;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::cmp::Ordering;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

pub const MANIFEST_FILE: &str = "manifest.json";
pub const MANIFEST_FORMAT: u64 = 1;
/// A single model file beyond this is not a Bergamot pack.
pub const MAX_PACK_FILE_BYTES: u64 = 512 * 1024 * 1024;
pub const MAX_PACK_BYTES: u64 = 1024 * 1024 * 1024;
pub const MAX_PACK_FILES: usize = 32;
/// Pivot language for pairs without a direct pack.
pub const PIVOT_LANG: &str = "en";

/// Models bundled with Oxide. Currently none — packs are
/// downloaded on request, never silently shipped or fetched.
pub fn bundled_pack_count() -> usize {
    0
}

fn invalid(message: impl Into<String>) -> DataError {
    DataError::Invalid(message.into())
}

// ---------------------------------------------------------------- language

/// A directed language pair (`es -> en` is not `en -> es`; each
/// direction is its own Bergamot model).
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct LangPair {
    pub from: String,
    pub to: String,
}

/// Validate/normalise a language code: 2–3 letter base with
/// optional `-segment` suffixes (`en`, `es`, `zh-hans`, `pt-br`).
fn normalize_lang(code: &str) -> Result<String> {
    let code = code.trim().to_ascii_lowercase();
    let mut segments = code.split('-');
    let base = segments.next().unwrap_or("");
    if !(2..=3).contains(&base.len()) || !base.chars().all(|c| c.is_ascii_alphabetic()) {
        return Err(invalid(format!("invalid language code {code:?}")));
    }
    for segment in segments {
        if segment.is_empty()
            || segment.len() > 8
            || !segment.chars().all(|c| c.is_ascii_alphanumeric())
        {
            return Err(invalid(format!("invalid language code {code:?}")));
        }
    }
    if code.len() > 16 {
        return Err(invalid(format!("invalid language code {code:?}")));
    }
    Ok(code)
}

impl LangPair {
    pub fn new(from: &str, to: &str) -> Result<Self> {
        let from = normalize_lang(from)?;
        let to = normalize_lang(to)?;
        if from == to {
            return Err(invalid(format!("language pair {from}->{to} is the same language")));
        }
        Ok(LangPair { from, to })
    }

    pub fn from_langs(from: Lang, to: Lang) -> Result<Self> {
        if from == Lang::Unknown || to == Lang::Unknown {
            return Err(invalid("unknown language has no Bergamot pack"));
        }
        LangPair::new(from.code(), to.code())
    }

    /// Directory name under the manager root (`es_en`,
    /// `zh-hans_en`). Underscore separator keeps `-` inside codes
    /// unambiguous.
    pub fn dir_name(&self) -> String {
        format!("{}_{}", self.from, self.to)
    }

    pub fn from_dir_name(name: &str) -> Option<Self> {
        let (from, to) = name.split_once('_')?;
        LangPair::new(from, to).ok()
    }

    pub fn label(&self) -> String {
        format!("{}->{}", self.from, self.to)
    }
}

impl std::fmt::Display for LangPair {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.label())
    }
}

// ---------------------------------------------------------------- manifest

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileRole {
    Model,
    Vocab,
    Lexicon,
    Config,
    Other,
}

impl FileRole {
    pub fn label(self) -> &'static str {
        match self {
            FileRole::Model => "model",
            FileRole::Vocab => "vocab",
            FileRole::Lexicon => "lexicon",
            FileRole::Config => "config",
            FileRole::Other => "other",
        }
    }
    fn from_label(s: &str) -> FileRole {
        match s {
            "model" => FileRole::Model,
            "vocab" => FileRole::Vocab,
            "lexicon" => FileRole::Lexicon,
            "config" => FileRole::Config,
            // Forward compatibility: unknown roles are kept as
            // opaque files, still hash-verified like the rest.
            _ => FileRole::Other,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PackFile {
    /// Bare file name inside the pack directory — never a path.
    pub name: String,
    pub role: FileRole,
    /// Lowercase hex SHA-256 of the file contents.
    pub sha256: String,
    pub size: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PackManifest {
    pub pair: LangPair,
    pub version: String,
    pub files: Vec<PackFile>,
    /// Where the shell may download the files from. Recorded for
    /// the shell; this module never fetches it.
    pub source_url: Option<String>,
    pub license: Option<String>,
}

fn valid_version(version: &str) -> bool {
    !version.is_empty()
        && version.len() <= 64
        && !version.starts_with('.')
        && version != ".."
        && version
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._+-".contains(c))
}

fn valid_file_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 128
        && name != "."
        && name != ".."
        && name != MANIFEST_FILE
        && !name.starts_with('.')
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._+-".contains(c))
}

impl PackManifest {
    pub fn validate(&self) -> Result<()> {
        if !valid_version(&self.version) {
            return Err(invalid(format!("invalid pack version {:?}", self.version)));
        }
        if self.files.is_empty() || self.files.len() > MAX_PACK_FILES {
            return Err(invalid(format!(
                "pack must list 1..={MAX_PACK_FILES} files"
            )));
        }
        let mut total: u64 = 0;
        for (i, file) in self.files.iter().enumerate() {
            if !valid_file_name(&file.name) {
                return Err(invalid(format!(
                    "pack file name {:?} is not a bare file name",
                    file.name
                )));
            }
            if self.files[..i].iter().any(|f| f.name == file.name) {
                return Err(invalid(format!("duplicate pack file {:?}", file.name)));
            }
            if file.size == 0 || file.size > MAX_PACK_FILE_BYTES {
                return Err(invalid(format!(
                    "pack file {:?} has an implausible size {}",
                    file.name, file.size
                )));
            }
            total = total.saturating_add(file.size);
            if file.sha256.len() != 64
                || from_hex(&file.sha256).map_or(true, |b| b.len() != 32)
            {
                return Err(invalid(format!(
                    "pack file {:?} sha256 must be 32 bytes hex",
                    file.name
                )));
            }
        }
        if total > MAX_PACK_BYTES {
            return Err(invalid("pack exceeds the maximum total size"));
        }
        // A usable Bergamot pack needs at least a model and a
        // vocabulary; anything less cannot translate.
        if !self.files.iter().any(|f| f.role == FileRole::Model) {
            return Err(invalid("pack has no model file"));
        }
        if !self.files.iter().any(|f| f.role == FileRole::Vocab) {
            return Err(invalid("pack has no vocab file"));
        }
        if let Some(url) = &self.source_url {
            if !url.starts_with("https://") {
                return Err(invalid("pack source_url must be https"));
            }
        }
        Ok(())
    }

    pub fn total_size(&self) -> u64 {
        self.files.iter().map(|f| f.size).sum()
    }

    pub fn to_json(&self) -> Value {
        json!({
            "format": MANIFEST_FORMAT,
            "engine": "bergamot",
            "from": self.pair.from,
            "to": self.pair.to,
            "version": self.version,
            "source_url": self.source_url,
            "license": self.license,
            "files": self.files.iter().map(|f| json!({
                "name": f.name,
                "role": f.role.label(),
                "sha256": f.sha256.to_ascii_lowercase(),
                "size": f.size,
            })).collect::<Vec<_>>(),
        })
    }

    pub fn from_json(v: &Value) -> Result<Self> {
        if let Some(format) = get_u64(v, "format") {
            if format != MANIFEST_FORMAT {
                return Err(invalid(format!("unsupported pack manifest format {format}")));
            }
        }
        if let Some(engine) = get_str(v, "engine") {
            if engine != "bergamot" {
                return Err(invalid(format!("pack is for engine {engine:?}, not bergamot")));
            }
        }
        let pair = LangPair::new(
            get_str(v, "from").ok_or_else(|| invalid("pack manifest missing \"from\""))?,
            get_str(v, "to").ok_or_else(|| invalid("pack manifest missing \"to\""))?,
        )?;
        let version = get_str(v, "version")
            .ok_or_else(|| invalid("pack manifest missing \"version\""))?
            .to_string();
        let mut files = Vec::new();
        for f in get_arr(v, "files") {
            files.push(PackFile {
                name: get_str(f, "name")
                    .ok_or_else(|| invalid("pack file missing \"name\""))?
                    .to_string(),
                role: FileRole::from_label(get_str(f, "role").unwrap_or("other")),
                sha256: get_str(f, "sha256")
                    .ok_or_else(|| invalid("pack file missing \"sha256\""))?
                    .to_ascii_lowercase(),
                size: get_u64(f, "size")
                    .ok_or_else(|| invalid("pack file missing \"size\""))?,
            });
        }
        let manifest = PackManifest {
            pair,
            version,
            files,
            source_url: get_str(v, "source_url").map(str::to_string),
            license: get_str(v, "license").map(str::to_string),
        };
        manifest.validate()?;
        Ok(manifest)
    }

    pub fn from_json_str(text: &str) -> Result<Self> {
        let v: Value = serde_json::from_str(text)
            .map_err(|e| invalid(format!("pack manifest is not valid JSON: {e}")))?;
        Self::from_json(&v)
    }
}

/// A catalog of downloadable packs, as fetched (and ideally
/// signature-checked) by the shell. Parsing only — no network.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PackCatalog {
    pub packs: Vec<PackManifest>,
}

impl PackCatalog {
    pub fn from_json_str(text: &str) -> Result<Self> {
        let v: Value = serde_json::from_str(text)
            .map_err(|e| invalid(format!("pack catalog is not valid JSON: {e}")))?;
        if let Some(format) = get_u64(&v, "format") {
            if format != MANIFEST_FORMAT {
                return Err(invalid(format!("unsupported pack catalog format {format}")));
            }
        }
        let mut packs = Vec::new();
        for entry in get_arr(&v, "packs") {
            let manifest = PackManifest::from_json(entry)?;
            if packs
                .iter()
                .any(|p: &PackManifest| p.pair == manifest.pair && p.version == manifest.version)
            {
                return Err(invalid(format!(
                    "catalog lists {} {} twice",
                    manifest.pair, manifest.version
                )));
            }
            packs.push(manifest);
        }
        Ok(PackCatalog { packs })
    }

    /// Newest catalog entry for a pair, if any.
    pub fn latest(&self, pair: &LangPair) -> Option<&PackManifest> {
        self.packs
            .iter()
            .filter(|p| &p.pair == pair)
            .max_by(|a, b| version_cmp(&a.version, &b.version))
    }

    pub fn pairs(&self) -> Vec<LangPair> {
        let mut pairs: Vec<LangPair> = Vec::new();
        for pack in &self.packs {
            if !pairs.contains(&pack.pair) {
                pairs.push(pack.pair.clone());
            }
        }
        pairs.sort();
        pairs
    }
}

/// Dotted-version comparison: numeric segments compare
/// numerically (`1.10` > `1.9`), anything else lexically.
pub fn version_cmp(a: &str, b: &str) -> Ordering {
    let mut a_parts = a.split(['.', '-', '_']);
    let mut b_parts = b.split(['.', '-', '_']);
    loop {
        match (a_parts.next(), b_parts.next()) {
            (None, None) => return Ordering::Equal,
            (None, Some(_)) => return Ordering::Less,
            (Some(_), None) => return Ordering::Greater,
            (Some(x), Some(y)) => {
                let ord = match (x.parse::<u64>(), y.parse::<u64>()) {
                    (Ok(xn), Ok(yn)) => xn.cmp(&yn),
                    _ => x.cmp(y),
                };
                if ord != Ordering::Equal {
                    return ord;
                }
            }
        }
    }
}

// ------------------------------------------------------------------ hashing

/// Streaming SHA-256 of a file (models are never buffered whole).
pub fn sha256_file(path: &Path) -> Result<String> {
    let mut file = fs::File::open(path).map_err(|e| DataError::io(path, e))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf).map_err(|e| DataError::io(path, e))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(to_hex(&hasher.finalize()))
}

/// Verify one file against its manifest entry: regular file (not
/// a symlink), exact size, exact SHA-256. Returns a problem
/// description instead of an error so callers can collect all
/// problems in a pack at once.
fn file_problem(dir: &Path, file: &PackFile, full_hash: bool) -> Option<String> {
    let path = dir.join(&file.name);
    let meta = match fs::symlink_metadata(&path) {
        Ok(m) => m,
        Err(_) => return Some(format!("{} is missing", file.name)),
    };
    if meta.file_type().is_symlink() || !meta.is_file() {
        return Some(format!("{} is not a regular file", file.name));
    }
    if meta.len() != file.size {
        return Some(format!(
            "{} has size {} but the manifest says {}",
            file.name,
            meta.len(),
            file.size
        ));
    }
    if full_hash {
        match sha256_file(&path) {
            Ok(digest) => {
                let expected = from_hex(&file.sha256).unwrap_or_default();
                let actual = from_hex(&digest).unwrap_or_default();
                if !constant_time_eq(&expected, &actual) {
                    return Some(format!("{} fails SHA-256 verification", file.name));
                }
            }
            Err(e) => return Some(format!("{} cannot be hashed: {e}", file.name)),
        }
    }
    None
}

fn pack_problems(dir: &Path, manifest: &PackManifest, full_hash: bool) -> Vec<String> {
    manifest
        .files
        .iter()
        .filter_map(|f| file_problem(dir, f, full_hash))
        .collect()
}

// ------------------------------------------------------------------ manager

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InstalledPack {
    pub pair: LangPair,
    pub version: String,
    pub dir: PathBuf,
    pub manifest: PackManifest,
}

impl InstalledPack {
    pub fn file_path(&self, name: &str) -> Option<PathBuf> {
        self.manifest
            .files
            .iter()
            .find(|f| f.name == name)
            .map(|_| self.dir.join(name))
    }

    pub fn files_with_role(&self, role: FileRole) -> Vec<PathBuf> {
        self.manifest
            .files
            .iter()
            .filter(|f| f.role == role)
            .map(|f| self.dir.join(&f.name))
            .collect()
    }

    pub fn model_files(&self) -> Vec<PathBuf> {
        self.files_with_role(FileRole::Model)
    }

    pub fn vocab_files(&self) -> Vec<PathBuf> {
        self.files_with_role(FileRole::Vocab)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PackStatus {
    NotInstalled,
    /// Quick check passed (see module docs); hash-verify with
    /// [`BergamotPacks::verify_installed`] for certainty.
    Installed(InstalledPack),
    /// A pack directory exists but is unusable.
    Corrupt {
        pair: LangPair,
        version: Option<String>,
        problems: Vec<String>,
    },
}

/// How a translation direction can be served by installed packs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Route {
    Direct(InstalledPack),
    /// Two legs through English: `first` is `from->en`, `second`
    /// is `en->to`.
    Pivot {
        first: InstalledPack,
        second: InstalledPack,
    },
    Unavailable,
}

#[derive(Debug, Clone)]
pub struct BergamotPacks {
    root: PathBuf,
}

impl BergamotPacks {
    /// Manager over an install root (created lazily on install,
    /// e.g. `<profile>/bergamot`).
    pub fn new(root: impl Into<PathBuf>) -> Self {
        BergamotPacks { root: root.into() }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn pair_dir(&self, pair: &LangPair) -> PathBuf {
        self.root.join(pair.dir_name())
    }

    pub fn pack_dir(&self, pair: &LangPair, version: &str) -> PathBuf {
        self.pair_dir(pair).join(version)
    }

    /// Install a pack whose files the shell already downloaded
    /// into `staged_dir` (bare file names, as in the manifest).
    /// Files are hash-verified in staging, copied to a temp
    /// directory inside the pair dir, re-verified there, and
    /// renamed into place — an interrupted install leaves at most
    /// a dot-prefixed temp directory, never a usable-looking
    /// partial pack. Reinstalling the identical pack is a no-op;
    /// replacing a different/corrupt install of the same version
    /// requires `replace`.
    pub fn install_staged(
        &self,
        manifest: &PackManifest,
        staged_dir: &Path,
        replace: bool,
    ) -> Result<InstalledPack> {
        manifest.validate()?;
        let problems = pack_problems(staged_dir, manifest, true);
        if !problems.is_empty() {
            return Err(invalid(format!(
                "staged pack {} {} failed verification: {}",
                manifest.pair,
                manifest.version,
                problems.join("; ")
            )));
        }
        let pair_dir = self.pair_dir(&manifest.pair);
        fs::create_dir_all(&pair_dir).map_err(|e| DataError::io(&pair_dir, e))?;
        let dest = self.pack_dir(&manifest.pair, &manifest.version);
        if dest.exists() && !replace {
            // Idempotent reinstall of the same verified pack.
            if let Some(existing) = self.load_pack_dir(&dest, &manifest.pair, &manifest.version) {
                if existing.manifest == *manifest
                    && pack_problems(&dest, manifest, true).is_empty()
                {
                    return Ok(existing);
                }
            }
            return Err(invalid(format!(
                "pack {} {} is already installed (pass replace to overwrite)",
                manifest.pair, manifest.version
            )));
        }

        let suffix = format!("{}-{}", std::process::id(), to_hex(&random_bytes(6)));
        let tmp = pair_dir.join(format!(".install-{suffix}"));
        let install = (|| -> Result<InstalledPack> {
            fs::create_dir_all(&tmp).map_err(|e| DataError::io(&tmp, e))?;
            for file in &manifest.files {
                let from = staged_dir.join(&file.name);
                let to = tmp.join(&file.name);
                fs::copy(&from, &to).map_err(|e| DataError::io(&to, e))?;
                let copied = fs::File::open(&to).map_err(|e| DataError::io(&to, e))?;
                copied.sync_all().map_err(|e| DataError::io(&to, e))?;
            }
            let manifest_text = serde_json::to_string_pretty(&manifest.to_json())
                .map_err(|e| invalid(e.to_string()))?;
            let manifest_path = tmp.join(MANIFEST_FILE);
            fs::write(&manifest_path, manifest_text)
                .map_err(|e| DataError::io(&manifest_path, e))?;
            let problems = pack_problems(&tmp, manifest, true);
            if !problems.is_empty() {
                return Err(invalid(format!(
                    "installed pack failed verification: {}",
                    problems.join("; ")
                )));
            }
            if dest.exists() {
                // replace=true: swap via a holding name so the old
                // pack survives a failed rename.
                let holding = pair_dir.join(format!(".replaced-{suffix}"));
                fs::rename(&dest, &holding).map_err(|e| DataError::io(&dest, e))?;
                match fs::rename(&tmp, &dest) {
                    Ok(()) => {
                        let _ = fs::remove_dir_all(&holding);
                    }
                    Err(e) => {
                        let _ = fs::rename(&holding, &dest);
                        return Err(DataError::io(&dest, e));
                    }
                }
            } else {
                fs::rename(&tmp, &dest).map_err(|e| DataError::io(&dest, e))?;
            }
            Ok(InstalledPack {
                pair: manifest.pair.clone(),
                version: manifest.version.clone(),
                dir: dest.clone(),
                manifest: manifest.clone(),
            })
        })();
        if install.is_err() {
            let _ = fs::remove_dir_all(&tmp);
        }
        #[cfg(unix)]
        if install.is_ok() {
            if let Ok(dir) = fs::File::open(&pair_dir) {
                let _ = dir.sync_all();
            }
        }
        install
    }

    /// Read + quick-check one pack directory. `None` if the
    /// manifest is missing/mismatched or files are absent/wrong
    /// sized; use `status` for the problem list.
    fn load_pack_dir(&self, dir: &Path, pair: &LangPair, version: &str) -> Option<InstalledPack> {
        let text = fs::read_to_string(dir.join(MANIFEST_FILE)).ok()?;
        let manifest = PackManifest::from_json_str(&text).ok()?;
        if &manifest.pair != pair || manifest.version != version {
            return None;
        }
        if !pack_problems(dir, &manifest, false).is_empty() {
            return None;
        }
        Some(InstalledPack {
            pair: pair.clone(),
            version: version.to_string(),
            dir: dir.to_path_buf(),
            manifest,
        })
    }

    fn installed_versions(&self, pair: &LangPair) -> Vec<String> {
        let mut versions: Vec<String> = Vec::new();
        if let Ok(entries) = fs::read_dir(self.pair_dir(pair)) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().into_owned();
                if name.starts_with('.') || !valid_version(&name) {
                    continue;
                }
                if entry.file_type().map(|t| t.is_dir()).unwrap_or(false) {
                    versions.push(name);
                }
            }
        }
        versions.sort_by(|a, b| version_cmp(b, a)); // newest first
        versions
    }

    /// Quick status of a pair: newest usable version wins; if
    /// versions exist but none is usable, the newest one's
    /// problems are reported.
    pub fn status(&self, pair: &LangPair) -> PackStatus {
        let versions = self.installed_versions(pair);
        if versions.is_empty() {
            return PackStatus::NotInstalled;
        }
        for version in &versions {
            let dir = self.pack_dir(pair, version);
            if let Some(pack) = self.load_pack_dir(&dir, pair, version) {
                return PackStatus::Installed(pack);
            }
        }
        let version = versions[0].clone();
        let dir = self.pack_dir(pair, &version);
        let problems = match fs::read_to_string(dir.join(MANIFEST_FILE)) {
            Ok(text) => match PackManifest::from_json_str(&text) {
                Ok(manifest) if &manifest.pair == pair && manifest.version == version => {
                    pack_problems(&dir, &manifest, false)
                }
                Ok(_) => vec!["manifest does not match its directory".to_string()],
                Err(e) => vec![format!("manifest is invalid: {e}")],
            },
            Err(_) => vec!["manifest.json is missing".to_string()],
        };
        PackStatus::Corrupt {
            pair: pair.clone(),
            version: Some(version),
            problems,
        }
    }

    /// The usable installed pack for a pair, if any (quick check).
    pub fn resolve(&self, pair: &LangPair) -> Option<InstalledPack> {
        match self.status(pair) {
            PackStatus::Installed(pack) => Some(pack),
            _ => None,
        }
    }

    pub fn is_pair_available(&self, pair: &LangPair) -> bool {
        self.resolve(pair).is_some()
    }

    /// Full SHA-256 verification of an installed pack.
    pub fn verify_installed(&self, pack: &InstalledPack) -> Result<()> {
        let problems = pack_problems(&pack.dir, &pack.manifest, true);
        if problems.is_empty() {
            Ok(())
        } else {
            Err(invalid(format!(
                "pack {} {} failed verification: {}",
                pack.pair,
                pack.version,
                problems.join("; ")
            )))
        }
    }

    /// All pairs with a usable installed pack.
    pub fn available_pairs(&self) -> Vec<LangPair> {
        let mut pairs = Vec::new();
        if let Ok(entries) = fs::read_dir(&self.root) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().into_owned();
                if let Some(pair) = LangPair::from_dir_name(&name) {
                    if self.is_pair_available(&pair) {
                        pairs.push(pair);
                    }
                }
            }
        }
        pairs.sort();
        pairs
    }

    /// Route a translation direction: direct pack, else pivot
    /// through English, else unavailable (the shell then offers a
    /// pack download or the glossary/Google opt-in per policy).
    pub fn route(&self, from: &str, to: &str) -> Route {
        let Ok(pair) = LangPair::new(from, to) else {
            return Route::Unavailable;
        };
        if let Some(pack) = self.resolve(&pair) {
            return Route::Direct(pack);
        }
        if pair.from != PIVOT_LANG && pair.to != PIVOT_LANG {
            if let (Ok(first_pair), Ok(second_pair)) = (
                LangPair::new(&pair.from, PIVOT_LANG),
                LangPair::new(PIVOT_LANG, &pair.to),
            ) {
                if let (Some(first), Some(second)) =
                    (self.resolve(&first_pair), self.resolve(&second_pair))
                {
                    return Route::Pivot { first, second };
                }
            }
        }
        Route::Unavailable
    }

    /// Remove one version of a pair, or every version when
    /// `version` is `None`. Returns whether anything was removed.
    /// Paths are built only from validated components, so this
    /// cannot escape the manager root.
    pub fn remove(&self, pair: &LangPair, version: Option<&str>) -> Result<bool> {
        let targets: Vec<PathBuf> = match version {
            Some(version) => {
                if !valid_version(version) {
                    return Err(invalid(format!("invalid pack version {version:?}")));
                }
                vec![self.pack_dir(pair, version)]
            }
            None => self
                .installed_versions(pair)
                .iter()
                .map(|v| self.pack_dir(pair, v))
                .collect(),
        };
        let mut removed = false;
        for target in targets {
            if target.exists() {
                fs::remove_dir_all(&target).map_err(|e| DataError::io(&target, e))?;
                removed = true;
            }
        }
        if version.is_none() {
            let _ = fs::remove_dir(self.pair_dir(pair)); // only if now empty
        }
        Ok(removed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto::sha256;
    use std::sync::atomic::{AtomicU32, Ordering as AtomicOrdering};

    fn temp_dir(tag: &str) -> PathBuf {
        static COUNTER: AtomicU32 = AtomicU32::new(0);
        let dir = std::env::temp_dir().join(format!(
            "oxide-bergamot-test-{}-{tag}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, AtomicOrdering::SeqCst)
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// Build a staged pack (fake model bytes) + its manifest.
    fn stage(dir: &Path, pair: &LangPair, version: &str) -> PackManifest {
        fs::create_dir_all(dir).unwrap();
        let files = [
            ("model.bin", FileRole::Model, format!("fake-model-{pair}-{version}").into_bytes()),
            ("vocab.spm", FileRole::Vocab, b"fake-vocab".to_vec()),
            ("lex.bin", FileRole::Lexicon, b"fake-lexicon".to_vec()),
        ];
        let mut manifest_files = Vec::new();
        for (name, role, contents) in files {
            fs::write(dir.join(name), &contents).unwrap();
            manifest_files.push(PackFile {
                name: name.to_string(),
                role,
                sha256: to_hex(&sha256(&contents)),
                size: contents.len() as u64,
            });
        }
        PackManifest {
            pair: pair.clone(),
            version: version.to_string(),
            files: manifest_files,
            source_url: Some("https://example.invalid/packs/".into()),
            license: Some("MPL-2.0".into()),
        }
    }

    fn install(manager: &BergamotPacks, root: &Path, from: &str, to: &str, version: &str) -> InstalledPack {
        let pair = LangPair::new(from, to).unwrap();
        let staged = root.join(format!("staged-{}-{version}", pair.dir_name()));
        let manifest = stage(&staged, &pair, version);
        manager.install_staged(&manifest, &staged, false).unwrap()
    }

    #[test]
    fn lang_pairs() {
        assert_eq!(LangPair::new("ES", "en").unwrap().dir_name(), "es_en");
        let pair = LangPair::new("zh-Hans", "en").unwrap();
        assert_eq!(pair.dir_name(), "zh-hans_en");
        assert_eq!(LangPair::from_dir_name("zh-hans_en"), Some(pair));
        assert!(LangPair::new("en", "en").is_err());
        assert!(LangPair::new("e", "en").is_err());
        assert!(LangPair::new("../etc", "en").is_err());
        assert_eq!(
            LangPair::from_langs(Lang::Es, Lang::En).unwrap(),
            LangPair::new("es", "en").unwrap()
        );
        assert!(LangPair::from_langs(Lang::Unknown, Lang::En).is_err());
        assert_eq!(version_cmp("1.10.0", "1.9.0"), Ordering::Greater);
        assert_eq!(version_cmp("1.2", "1.2.0"), Ordering::Less);
        assert_eq!(version_cmp("2.0", "2.0"), Ordering::Equal);
    }

    #[test]
    fn manifest_validation() {
        let root = temp_dir("manifest");
        let pair = LangPair::new("es", "en").unwrap();
        let good = stage(&root.join("staged"), &pair, "1.0.0");
        good.validate().unwrap();
        // JSON roundtrip.
        let parsed = PackManifest::from_json_str(&good.to_json().to_string()).unwrap();
        assert_eq!(parsed, good);

        let mut bad = good.clone();
        bad.files[0].name = "../escape.bin".into();
        assert!(bad.validate().is_err(), "path traversal");
        let mut bad = good.clone();
        bad.files[0].name = "sub/model.bin".into();
        assert!(bad.validate().is_err(), "subdirectory");
        let mut bad = good.clone();
        bad.files[1].name = bad.files[0].name.clone();
        assert!(bad.validate().is_err(), "duplicate");
        let mut bad = good.clone();
        bad.files[0].sha256 = "xyz".into();
        assert!(bad.validate().is_err(), "bad hash");
        let mut bad = good.clone();
        bad.files.retain(|f| f.role != FileRole::Vocab);
        assert!(bad.validate().is_err(), "no vocab");
        let mut bad = good.clone();
        bad.source_url = Some("http://example.invalid/".into());
        assert!(bad.validate().is_err(), "http source");
        let mut bad = good.clone();
        bad.version = "..".into();
        assert!(bad.validate().is_err(), "version traversal");
        assert!(PackManifest::from_json_str("{}").is_err());
        assert!(PackManifest::from_json_str("not json").is_err());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn install_resolve_verify_remove() {
        let root = temp_dir("install");
        let manager = BergamotPacks::new(root.join("bergamot"));
        let pair = LangPair::new("es", "en").unwrap();
        assert_eq!(manager.status(&pair), PackStatus::NotInstalled);
        assert!(!manager.is_pair_available(&pair));

        let pack = install(&manager, &root, "es", "en", "1.0.0");
        assert_eq!(pack.dir, root.join("bergamot/es_en/1.0.0"));
        assert!(pack.dir.join(MANIFEST_FILE).exists());
        assert_eq!(pack.model_files(), vec![pack.dir.join("model.bin")]);
        assert_eq!(pack.vocab_files(), vec![pack.dir.join("vocab.spm")]);
        assert!(manager.is_pair_available(&pair));
        assert_eq!(manager.available_pairs(), vec![pair.clone()]);
        manager.verify_installed(&pack).unwrap();
        // Streaming hash agrees with the one-shot crypto hash.
        assert_eq!(
            sha256_file(&pack.dir.join("model.bin")).unwrap(),
            pack.manifest.files[0].sha256
        );

        // Idempotent reinstall; newer version becomes the resolve.
        let again = install(&manager, &root, "es", "en", "1.0.0");
        assert_eq!(again.version, "1.0.0");
        install(&manager, &root, "es", "en", "1.10.0");
        assert_eq!(manager.resolve(&pair).unwrap().version, "1.10.0");

        // Same-size corruption: quick status still resolves (by
        // design), full verification catches it.
        let model = manager.resolve(&pair).unwrap().dir.join("model.bin");
        let mut bytes = fs::read(&model).unwrap();
        bytes[0] ^= 1;
        fs::write(&model, &bytes).unwrap();
        let resolved = manager.resolve(&pair).unwrap();
        assert!(manager.verify_installed(&resolved).is_err());
        // Size-changing corruption: status reports Corrupt, but
        // falls back to the older usable version.
        fs::write(&model, b"short").unwrap();
        assert_eq!(manager.resolve(&pair).unwrap().version, "1.0.0");

        assert!(manager.remove(&pair, Some("1.10.0")).unwrap());
        assert!(!manager.remove(&pair, Some("9.9.9")).unwrap());
        assert!(manager.remove(&pair, None).unwrap());
        assert_eq!(manager.status(&pair), PackStatus::NotInstalled);
        assert!(manager.available_pairs().is_empty());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn bad_staged_pack_installs_nothing() {
        let root = temp_dir("badstage");
        let manager = BergamotPacks::new(root.join("bergamot"));
        let pair = LangPair::new("de", "en").unwrap();
        let staged = root.join("staged");
        let manifest = stage(&staged, &pair, "1.0.0");
        // Tamper after manifest creation (same size).
        let model = staged.join("model.bin");
        let mut bytes = fs::read(&model).unwrap();
        bytes[0] ^= 1;
        fs::write(&model, &bytes).unwrap();
        assert!(manager.install_staged(&manifest, &staged, false).is_err());
        assert_eq!(manager.status(&pair), PackStatus::NotInstalled);
        // No temp/install leftovers that could look like a pack.
        let pair_dir = manager.pair_dir(&pair);
        if pair_dir.exists() {
            assert_eq!(fs::read_dir(&pair_dir).unwrap().count(), 0);
        }
        // Missing staged file also rejected.
        fs::remove_file(staged.join("vocab.spm")).unwrap();
        assert!(manager.install_staged(&manifest, &staged, false).is_err());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn corrupt_status_reports_problems() {
        let root = temp_dir("corrupt");
        let manager = BergamotPacks::new(root.join("bergamot"));
        let pack = install(&manager, &root, "fr", "en", "1.0.0");
        fs::remove_file(pack.dir.join("vocab.spm")).unwrap();
        match manager.status(&pack.pair) {
            PackStatus::Corrupt { version, problems, .. } => {
                assert_eq!(version.as_deref(), Some("1.0.0"));
                assert!(problems.iter().any(|p| p.contains("vocab.spm")), "{problems:?}");
            }
            other => panic!("expected Corrupt, got {other:?}"),
        }
        assert!(!manager.is_pair_available(&pack.pair));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn routing_direct_pivot_unavailable() {
        let root = temp_dir("route");
        let manager = BergamotPacks::new(root.join("bergamot"));
        assert_eq!(manager.route("es", "de"), Route::Unavailable);
        install(&manager, &root, "es", "en", "1.0.0");
        assert_eq!(manager.route("es", "de"), Route::Unavailable, "one leg missing");
        install(&manager, &root, "en", "de", "1.0.0");
        match manager.route("es", "de") {
            Route::Pivot { first, second } => {
                assert_eq!(first.pair.label(), "es->en");
                assert_eq!(second.pair.label(), "en->de");
            }
            other => panic!("expected Pivot, got {other:?}"),
        }
        // Direct pack beats the pivot.
        install(&manager, &root, "es", "de", "1.0.0");
        assert!(matches!(manager.route("es", "de"), Route::Direct(_)));
        // Same language / unknown codes never route.
        assert_eq!(manager.route("en", "en"), Route::Unavailable);
        assert_eq!(manager.route("xx!", "en"), Route::Unavailable);
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn catalog_parsing() {
        let root = temp_dir("catalog");
        let pair = LangPair::new("es", "en").unwrap();
        let v1 = stage(&root.join("a"), &pair, "1.9.0");
        let v2 = stage(&root.join("b"), &pair, "1.10.0");
        let catalog_json = json!({
            "format": 1,
            "packs": [v1.to_json(), v2.to_json()],
        })
        .to_string();
        let catalog = PackCatalog::from_json_str(&catalog_json).unwrap();
        assert_eq!(catalog.latest(&pair).unwrap().version, "1.10.0");
        assert_eq!(catalog.pairs(), vec![pair]);
        // Duplicate pair+version rejected.
        let dup = json!({ "format": 1, "packs": [v1.to_json(), v1.to_json()] }).to_string();
        assert!(PackCatalog::from_json_str(&dup).is_err());
        assert_eq!(bundled_pack_count(), 0, "no models are bundled");
        let _ = fs::remove_dir_all(&root);
    }
}
