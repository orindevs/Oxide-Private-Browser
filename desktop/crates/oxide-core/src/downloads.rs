//! Download records (not the files themselves). Private/Tor downloads are
//! kept in a separate in-memory list that `to_json` never emits, so they
//! cannot reach disk even if the shell saves unconditionally.

use crate::persist::{get_arr, get_i64, get_str, get_u64};
use crate::url_util::is_persistable_url;
use crate::ProfileKind;
use serde_json::{json, Value};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DownloadState {
    InProgress,
    Paused,
    Complete,
    Failed,
    Cancelled,
    /// Was in progress when the browser last exited.
    Interrupted,
}
impl DownloadState {
    pub fn as_str(self) -> &'static str {
        match self {
            DownloadState::InProgress => "in_progress",
            DownloadState::Paused => "paused",
            DownloadState::Complete => "complete",
            DownloadState::Failed => "failed",
            DownloadState::Cancelled => "cancelled",
            DownloadState::Interrupted => "interrupted",
        }
    }
    fn from_str(s: &str) -> Option<Self> {
        Some(match s {
            "in_progress" => DownloadState::InProgress,
            "paused" => DownloadState::Paused,
            "complete" => DownloadState::Complete,
            "failed" => DownloadState::Failed,
            "cancelled" => DownloadState::Cancelled,
            "interrupted" => DownloadState::Interrupted,
            _ => return None,
        })
    }
    pub fn is_finished(self) -> bool {
        matches!(self, DownloadState::Complete | DownloadState::Failed | DownloadState::Cancelled)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DownloadRecord {
    pub id: u64,
    pub url: String,
    pub filename: String,
    pub target_path: String,
    pub mime_type: String,
    pub total_bytes: Option<u64>, // None = server did not say
    pub received_bytes: u64,
    pub state: DownloadState,
    pub started_ms: i64,
    pub finished_ms: Option<i64>,
    pub error: Option<String>,
    /// True for private/Tor: memory-only, excluded from persistence.
    pub ephemeral: bool,
}
impl DownloadRecord {
    pub fn progress(&self) -> Option<f64> {
        match self.total_bytes {
            Some(0) | None => None,
            Some(total) => Some((self.received_bytes as f64 / total as f64).clamp(0.0, 1.0)),
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct Downloads {
    records: Vec<DownloadRecord>, // persisted + ephemeral, newest last
    next_id: u64,
}

impl Downloads {
    pub fn new() -> Self { Self::default() }
    pub fn records(&self) -> &[DownloadRecord] { &self.records }
    pub fn get(&self, id: u64) -> Option<&DownloadRecord> {
        self.records.iter().find(|r| r.id == id)
    }
    pub fn active_count(&self) -> usize {
        self.records.iter().filter(|r| r.state == DownloadState::InProgress).count()
    }

    pub fn start(
        &mut self, profile: ProfileKind, url: &str, filename: &str,
        target_path: &str, mime_type: &str, total_bytes: Option<u64>, now_ms: i64,
    ) -> u64 {
        self.next_id += 1;
        let id = self.next_id;
        self.records.push(DownloadRecord {
            id,
            url: url.to_string(),
            filename: if filename.trim().is_empty() {
                filename_from_url(url)
            } else {
                filename.trim().to_string()
            },
            target_path: target_path.to_string(),
            mime_type: mime_type.to_string(),
            total_bytes,
            received_bytes: 0,
            state: DownloadState::InProgress,
            started_ms: now_ms,
            finished_ms: None,
            error: None,
            // Non-persistable schemes (blob:/data:) are ephemeral too:
            // the URL is meaningless after restart and may embed content.
            ephemeral: !profile.persists_to_disk() || !is_persistable_url(url),
        });
        id
    }

    fn get_mut(&mut self, id: u64) -> Option<&mut DownloadRecord> {
        self.records.iter_mut().find(|r| r.id == id)
    }
    pub fn update_progress(&mut self, id: u64, received_bytes: u64, total_bytes: Option<u64>) -> bool {
        match self.get_mut(id) {
            Some(r) if r.state == DownloadState::InProgress || r.state == DownloadState::Paused => {
                r.received_bytes = received_bytes;
                if total_bytes.is_some() { r.total_bytes = total_bytes; }
                true
            }
            _ => false,
        }
    }
    pub fn pause(&mut self, id: u64) -> bool {
        match self.get_mut(id) {
            Some(r) if r.state == DownloadState::InProgress => { r.state = DownloadState::Paused; true }
            _ => false,
        }
    }
    pub fn resume(&mut self, id: u64) -> bool {
        match self.get_mut(id) {
            Some(r) if matches!(r.state, DownloadState::Paused | DownloadState::Interrupted) => {
                r.state = DownloadState::InProgress; r.error = None; true
            }
            _ => false,
        }
    }
    pub fn complete(&mut self, id: u64, now_ms: i64) -> bool {
        match self.get_mut(id) {
            Some(r) if !r.state.is_finished() => {
                r.state = DownloadState::Complete;
                r.finished_ms = Some(now_ms);
                if let Some(total) = r.total_bytes { r.received_bytes = total.max(r.received_bytes); }
                true
            }
            _ => false,
        }
    }
    pub fn fail(&mut self, id: u64, error: &str, now_ms: i64) -> bool {
        match self.get_mut(id) {
            Some(r) if !r.state.is_finished() => {
                r.state = DownloadState::Failed;
                r.error = Some(error.to_string());
                r.finished_ms = Some(now_ms);
                true
            }
            _ => false,
        }
    }
    pub fn cancel(&mut self, id: u64, now_ms: i64) -> bool {
        match self.get_mut(id) {
            Some(r) if !r.state.is_finished() => {
                r.state = DownloadState::Cancelled;
                r.finished_ms = Some(now_ms);
                true
            }
            _ => false,
        }
    }
    /// On startup: anything left InProgress/Paused from a previous run was
    /// interrupted (crash or quit mid-download). Returns affected count.
    pub fn mark_interrupted_on_load(&mut self) -> usize {
        let mut n = 0;
        for r in &mut self.records {
            if matches!(r.state, DownloadState::InProgress | DownloadState::Paused) {
                r.state = DownloadState::Interrupted;
                n += 1;
            }
        }
        n
    }
    /// Remove the record only; deleting the file is the shell's job.
    pub fn remove(&mut self, id: u64) -> bool {
        let before = self.records.len();
        self.records.retain(|r| r.id != id);
        self.records.len() != before
    }
    pub fn clear_finished(&mut self) -> usize {
        let before = self.records.len();
        self.records.retain(|r| !r.state.is_finished());
        before - self.records.len()
    }
    pub fn clear_all(&mut self) { self.records.clear(); }
    /// Drop ephemeral (private/Tor) records, e.g. when the private window closes.
    pub fn clear_ephemeral(&mut self) -> usize {
        let before = self.records.len();
        self.records.retain(|r| !r.ephemeral);
        before - self.records.len()
    }
    pub fn search(&self, query: &str, limit: usize) -> Vec<&DownloadRecord> {
        let q = query.trim().to_ascii_lowercase();
        self.records.iter().rev()
            .filter(|r| q.is_empty()
                || r.filename.to_ascii_lowercase().contains(&q)
                || r.url.to_ascii_lowercase().contains(&q))
            .take(limit)
            .collect()
    }

    pub(crate) fn to_json(&self) -> Value {
        json!({
            "next_id": self.next_id,
            "records": self.records.iter().filter(|r| !r.ephemeral).map(|r| json!({
                "id": r.id, "url": r.url, "filename": r.filename,
                "target_path": r.target_path, "mime_type": r.mime_type,
                "total_bytes": r.total_bytes, "received_bytes": r.received_bytes,
                "state": r.state.as_str(), "started_ms": r.started_ms,
                "finished_ms": r.finished_ms, "error": r.error,
            })).collect::<Vec<_>>(),
        })
    }
    pub(crate) fn from_json(v: &Value) -> Self {
        let mut d = Downloads::new();
        for item in get_arr(v, "records") {
            let (Some(id), Some(url)) = (get_u64(item, "id"), get_str(item, "url")) else { continue };
            d.next_id = d.next_id.max(id);
            d.records.push(DownloadRecord {
                id,
                url: url.to_string(),
                filename: get_str(item, "filename").unwrap_or("download").to_string(),
                target_path: get_str(item, "target_path").unwrap_or("").to_string(),
                mime_type: get_str(item, "mime_type").unwrap_or("").to_string(),
                total_bytes: get_u64(item, "total_bytes"),
                received_bytes: get_u64(item, "received_bytes").unwrap_or(0),
                state: get_str(item, "state")
                    .and_then(DownloadState::from_str)
                    .unwrap_or(DownloadState::Interrupted),
                started_ms: get_i64(item, "started_ms").unwrap_or(0),
                finished_ms: get_i64(item, "finished_ms"),
                error: get_str(item, "error").map(str::to_string),
                ephemeral: false,
            });
        }
        d.next_id = d.next_id.max(get_u64(v, "next_id").unwrap_or(0));
        d
    }
}

pub fn filename_from_url(url: &str) -> String {
    let path = url.split(['?', '#']).next().unwrap_or(url);
    let name = path.rsplit('/').next().unwrap_or("").trim();
    if name.is_empty() || !name.contains('.') {
        "download".to_string()
    } else {
        // strip characters that are illegal in filenames on Windows too
        name.chars().filter(|c| !"<>:\"/\\|?*".contains(*c)).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const T: i64 = 1_700_000_000_000;
    #[test]
    fn lifecycle() {
        let mut d = Downloads::new();
        let id = d.start(ProfileKind::Standard, "https://a.com/f.zip", "", "/dl/f.zip", "application/zip", Some(100), T);
        assert_eq!(d.get(id).unwrap().filename, "f.zip");
        assert!(d.update_progress(id, 40, None));
        assert_eq!(d.get(id).unwrap().progress(), Some(0.4));
        assert!(d.pause(id) && !d.pause(id));
        assert!(d.resume(id));
        assert!(d.complete(id, T + 1));
        assert_eq!(d.get(id).unwrap().received_bytes, 100);
        assert!(!d.complete(id, T + 2)); // already finished
        assert!(!d.cancel(id, T + 2));
        assert_eq!(d.clear_finished(), 1);
    }
    #[test]
    fn private_and_blob_never_persisted() {
        let mut d = Downloads::new();
        d.start(ProfileKind::Private, "https://secret.com/f.pdf", "f.pdf", "/dl/f.pdf", "", Some(1), T);
        d.start(ProfileKind::Tor, "https://x.onion/f.pdf", "f.pdf", "/dl/f.pdf", "", Some(1), T);
        d.start(ProfileKind::Standard, "blob:https://a.com/123", "f.pdf", "/dl/f.pdf", "", Some(1), T);
        let keep = d.start(ProfileKind::Standard, "https://a.com/f.pdf", "f.pdf", "/dl/f.pdf", "", Some(1), T);
        let text = d.to_json().to_string();
        assert!(!text.contains("secret.com") && !text.contains("onion") && !text.contains("blob:"));
        let back = Downloads::from_json(&d.to_json());
        assert_eq!(back.records().len(), 1);
        assert_eq!(back.records()[0].id, keep);
        assert_eq!(d.clear_ephemeral(), 3);
    }
    #[test]
    fn interrupted_on_load_and_fail() {
        let mut d = Downloads::new();
        let a = d.start(ProfileKind::Standard, "https://a.com/f", "f", "/f", "", None, T);
        let b = d.start(ProfileKind::Standard, "https://b.com/f", "f", "/f", "", None, T);
        assert!(d.fail(b, "network", T + 1));
        let mut back = Downloads::from_json(&d.to_json());
        assert_eq!(back.mark_interrupted_on_load(), 1);
        assert_eq!(back.get(a).unwrap().state, DownloadState::Interrupted);
        assert!(back.resume(a));
        assert_eq!(back.get(b).unwrap().error.as_deref(), Some("network"));
        assert_eq!(back.search("A.COM", 10).len(), 1);
    }
    #[test]
    fn pause_resume_cancel_transitions() {
        // Phase 2 shell wiring drives exactly these transitions from
        // CEF DownloadItemCallback pause/resume/cancel.
        let mut d = Downloads::new();
        let id = d.start(ProfileKind::Standard, "https://a.com/big.iso", "", "/dl/big.iso", "", Some(1000), T);
        assert!(!d.resume(id), "cannot resume what is not paused");
        assert!(d.pause(id));
        assert!(d.update_progress(id, 250, None), "late progress while paused is kept");
        assert!(d.resume(id));
        assert!(d.pause(id));
        assert!(d.cancel(id, T + 1), "cancel from paused");
        assert_eq!(d.get(id).unwrap().state, DownloadState::Cancelled);
        assert!(!d.resume(id), "cancelled cannot resume (retry = new download)");
        assert!(!d.pause(id));
        assert!(!d.update_progress(id, 500, None), "no progress after finish");
        assert_eq!(d.get(id).unwrap().received_bytes, 250);
        assert_eq!(d.active_count(), 0);
    }
    #[test]
    fn filename_fallbacks() {
        assert_eq!(filename_from_url("https://a.com/path/report.pdf?x=1"), "report.pdf");
        assert_eq!(filename_from_url("https://a.com/"), "download");
        assert_eq!(filename_from_url("https://a.com/noext"), "download");
    }
}
