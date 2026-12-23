//! Atomic JSON file persistence. Local-only: nothing here touches a network.
//!
//! Every file is an envelope `{"version":1,"data":...}`. Writes go to a
//! sibling temp file, are fsynced, then renamed over the target (atomic on
//! POSIX and Windows via MoveFileEx semantics of std::fs::rename), and the
//! parent directory is fsynced on Unix so the rename itself is durable.
//! A corrupt file is never silently destroyed: it is moved aside to
//! `<name>.corrupt` (then `.corrupt.1`, ...) and defaults are returned.

use crate::error::{DataError, Result};
use serde_json::{json, Value};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub const FORMAT_VERSION: u64 = 1;

pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn atomic_write(path: &Path, contents: &str) -> Result<()> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| DataError::io(parent, e))?;
        }
    }
    let tmp = tmp_path(path);
    {
        let mut f = fs::File::create(&tmp).map_err(|e| DataError::io(&tmp, e))?;
        f.write_all(contents.as_bytes()).map_err(|e| DataError::io(&tmp, e))?;
        f.sync_all().map_err(|e| DataError::io(&tmp, e))?;
    }
    fs::rename(&tmp, path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        DataError::io(path, e)
    })?;
    #[cfg(unix)]
    if let Some(parent) = path.parent() {
        if let Ok(dir) = fs::File::open(if parent.as_os_str().is_empty() { Path::new(".") } else { parent }) {
            let _ = dir.sync_all();
        }
    }
    Ok(())
}

fn tmp_path(path: &Path) -> PathBuf {
    let mut s = path.as_os_str().to_owned();
    s.push(format!(".tmp-{}", std::process::id()));
    PathBuf::from(s)
}

pub fn save_json(path: &Path, data: &Value) -> Result<()> {
    let envelope = json!({ "version": FORMAT_VERSION, "data": data });
    let text = serde_json::to_string_pretty(&envelope)
        .map_err(|e| DataError::parse(e.to_string()))?;
    atomic_write(path, &text)
}

/// Outcome of a load: the data (Null if absent/corrupt) plus whether a
/// corrupt file was quarantined, so the shell can tell the user honestly.
#[derive(Debug, Clone, PartialEq)]
pub struct Loaded {
    pub data: Value,
    pub quarantined: Option<PathBuf>,
}

pub fn load_json(path: &Path) -> Result<Loaded> {
    let text = match fs::read_to_string(path) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return Ok(Loaded { data: Value::Null, quarantined: None })
        }
        Err(e) => return Err(DataError::io(path, e)),
    };
    match parse_envelope(&text) {
        Some(data) => Ok(Loaded { data, quarantined: None }),
        None => {
            let dest = quarantine(path);
            Ok(Loaded { data: Value::Null, quarantined: dest })
        }
    }
}

fn parse_envelope(text: &str) -> Option<Value> {
    let v: Value = serde_json::from_str(text).ok()?;
    // Tolerate a bare payload (hand-edited / future migration) as well as
    // the versioned envelope. A version newer than we understand is still
    // read field-by-field; unknown fields are ignored by every loader.
    if let Some(data) = v.get("data") {
        if v.get("version").is_some() {
            return Some(data.clone());
        }
    }
    Some(v)
}

fn quarantine(path: &Path) -> Option<PathBuf> {
    for n in 0..100 {
        let mut s = path.as_os_str().to_owned();
        s.push(if n == 0 { ".corrupt".to_string() } else { format!(".corrupt.{n}") });
        let dest = PathBuf::from(s);
        if !dest.exists() && fs::rename(path, &dest).is_ok() {
            return Some(dest);
        }
    }
    None
}

// ---- tolerant Value accessors (wrong type => None => caller default) ----
pub(crate) fn get_str<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v.get(key).and_then(Value::as_str)
}
pub(crate) fn get_i64(v: &Value, key: &str) -> Option<i64> {
    v.get(key).and_then(Value::as_i64)
}
pub(crate) fn get_u64(v: &Value, key: &str) -> Option<u64> {
    v.get(key).and_then(Value::as_u64)
}
pub(crate) fn get_bool(v: &Value, key: &str) -> Option<bool> {
    v.get(key).and_then(Value::as_bool)
}
pub(crate) fn get_f64(v: &Value, key: &str) -> Option<f64> {
    v.get(key).and_then(Value::as_f64)
}
pub(crate) fn get_arr<'a>(v: &'a Value, key: &str) -> &'a [Value] {
    v.get(key).and_then(Value::as_array).map(Vec::as_slice).unwrap_or(&[])
}

#[cfg(test)]
mod tests {
    use super::*;
    fn dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("oxide-core-test-{}-{tag}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }
    #[test]
    fn roundtrip_and_missing() {
        let d = dir("rt");
        let p = d.join("x.json");
        assert_eq!(load_json(&p).unwrap().data, Value::Null);
        save_json(&p, &json!({"a": 1})).unwrap();
        assert_eq!(load_json(&p).unwrap().data, json!({"a": 1}));
        // no temp file left behind
        assert_eq!(fs::read_dir(&d).unwrap().count(), 1);
        let _ = fs::remove_dir_all(&d);
    }
    #[test]
    fn overwrite_is_complete() {
        let d = dir("ow");
        let p = d.join("x.json");
        save_json(&p, &json!({"a": "aaaaaaaaaaaaaaaaaaaaaaaa"})).unwrap();
        save_json(&p, &json!({"a": 1})).unwrap();
        assert_eq!(load_json(&p).unwrap().data, json!({"a": 1}));
        let _ = fs::remove_dir_all(&d);
    }
    #[test]
    fn corrupt_is_quarantined_not_destroyed() {
        let d = dir("corrupt");
        let p = d.join("x.json");
        fs::write(&p, "{not json").unwrap();
        let loaded = load_json(&p).unwrap();
        assert_eq!(loaded.data, Value::Null);
        let q = loaded.quarantined.expect("quarantined");
        assert_eq!(fs::read_to_string(&q).unwrap(), "{not json");
        assert!(!p.exists());
        // second corruption does not clobber the first quarantine
        fs::write(&p, "also bad").unwrap();
        let q2 = load_json(&p).unwrap().quarantined.unwrap();
        assert_ne!(q, q2);
        assert_eq!(fs::read_to_string(&q).unwrap(), "{not json");
        let _ = fs::remove_dir_all(&d);
    }
    #[test]
    fn creates_parent_dirs_and_tolerates_bare_payload() {
        let d = dir("nested");
        let p = d.join("a/b/c.json");
        save_json(&p, &json!([1, 2])).unwrap();
        assert_eq!(load_json(&p).unwrap().data, json!([1, 2]));
        fs::write(&p, "{\"bare\":true}").unwrap();
        assert_eq!(load_json(&p).unwrap().data, json!({"bare": true}));
        let _ = fs::remove_dir_all(&d);
    }
}
