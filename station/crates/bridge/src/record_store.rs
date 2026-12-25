//! The bridge's second writer: relaunch records ([`observatory_core::relaunch::Record`]), one
//! small JSON file per session it saw live, so a gone agent can be relaunched later.
//!
//! It writes in exactly one folder, [`dir_for`] (`~/.cache/observatory/relaunch`), never inside a
//! project or `~/.claude`:
//! - [`save`]: creates the folder (`0700`) if missing (a folder that is a symlink is refused),
//!   writes the record to a NEW temp file (`create_new`, `0600`), then renames it onto
//!   `<session id>.json`. The name comes from the record's session id, which must be a uuid, and
//!   only a record that passes every allow-pattern is written.
//! - [`load`]: reads back every `<uuid>.json` that is a regular file (never a symlink), at most
//!   [`RECORD_MAX`] bytes, whose record passes the allow-patterns and names its own file.
//!
//! `tests/read_only.rs` allows this file (and `fsro.rs`, `paste_store.rs`) to name the
//! filesystem, each with its own call allow-list.

use std::collections::hash_map::RandomState;
use std::fs::{self, OpenOptions};
use std::hash::{BuildHasher, Hasher};
use std::io::Write;
use std::path::{Path, PathBuf};

use observatory_core::relaunch::{Record, is_uuid};

/// The folder under `$HOME`.
pub const DIR_UNDER_HOME: &str = ".cache/observatory/relaunch";

/// Largest record file read back.
pub const RECORD_MAX: u64 = 4096;

/// The record folder: `<home>/.cache/observatory/relaunch` for an ABSOLUTE home, and nothing
/// else. [`RecordDir::under_home`] is its only constructor (`tests/read_only.rs` checks it).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecordDir(PathBuf);

impl RecordDir {
    /// `None` for an empty or relative home, or one with `.` / `..` parts (no records then:
    /// nothing is relaunchable). Only `main.rs` calls this (`tests/read_only.rs`).
    pub fn under_home(home: &Path) -> Option<RecordDir> {
        let plain = home
            .as_os_str()
            .as_encoded_bytes()
            .split(|b| *b == b'/')
            .all(|seg| seg != b"." && seg != b"..");
        (home.is_absolute() && plain).then(|| RecordDir(home.join(DIR_UNDER_HOME)))
    }

    pub fn path(&self) -> &Path {
        &self.0
    }
}

/// The record folder for home directory `home` (see [`RecordDir::under_home`]).
pub fn dir_for(home: &Path) -> PathBuf {
    home.join(DIR_UNDER_HOME)
}

/// 16 hex characters for a temp file name (OS-seeded hasher keys).
fn random_stem() -> String {
    let mut h = RandomState::new().build_hasher();
    h.write_u64(std::process::id().into());
    format!("{:016x}", h.finish())
}

/// The folder, created if missing and set to `0700`; an existing symlink or non-folder is refused.
fn ensure_dir(dir: &Path) -> Result<(), String> {
    match fs::symlink_metadata(dir) {
        Ok(m) if m.file_type().is_symlink() => {
            return Err(format!("{} is a symlink, not a folder.", dir.display()));
        }
        Ok(m) if !m.is_dir() => return Err(format!("{} is not a folder.", dir.display())),
        Ok(_) => {}
        Err(_) => {
            fs::create_dir_all(dir)
                .map_err(|e| format!("Could not create {}: {e}", dir.display()))?;
        }
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(dir, fs::Permissions::from_mode(0o700))
            .map_err(|e| format!("Could not protect {}: {e}", dir.display()))?;
    }
    Ok(())
}

/// Write `rec` as `<session id>.json` in `dir` (replacing an older record of that session).
pub fn save(dir: &RecordDir, rec: &Record) -> Result<(), String> {
    if let Some(p) = rec.problem() {
        return Err(format!("Not recorded: {p}."));
    }
    let dir = dir.path();
    ensure_dir(dir)?;
    let text = serde_json::to_string(rec).map_err(|e| format!("Not recorded: {e}"))?;
    let path = dir.join(format!("{}.json", rec.session_id));
    for _ in 0..8 {
        let tmp = dir.join(format!("{}.{}.tmp", rec.session_id, random_stem()));
        let mut opts = OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        match opts.open(&tmp) {
            Ok(mut f) => {
                let wrote = f.write_all(text.as_bytes()).and_then(|()| f.flush());
                drop(f);
                if let Err(e) = wrote.and_then(|()| fs::rename(&tmp, &path)) {
                    let _ = fs::remove_file(&tmp);
                    return Err(format!("Could not save the relaunch record: {e}"));
                }
                return Ok(());
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(format!("Could not save the relaunch record: {e}")),
        }
    }
    Err("Could not find a free temp name for the relaunch record.".into())
}

/// Every valid record in `dir` (a missing folder, or one that is a symlink, has none).
pub fn load(dir: &RecordDir) -> Vec<Record> {
    let dir = dir.path();
    let Ok(m) = fs::symlink_metadata(dir) else {
        return Vec::new();
    };
    if !m.is_dir() {
        return Vec::new();
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for e in entries.flatten() {
        let name = e.file_name();
        let Some(id) = name.to_str().and_then(|n| n.strip_suffix(".json")) else {
            continue;
        };
        if !is_uuid(id) {
            continue;
        }
        let path = e.path();
        let regular = fs::symlink_metadata(&path)
            .is_ok_and(|m| m.file_type().is_file() && m.len() <= RECORD_MAX);
        if !regular {
            continue;
        }
        let Some(rec) = fs::read_to_string(&path)
            .ok()
            .and_then(|t| serde_json::from_str::<Record>(&t).ok())
        else {
            continue;
        };
        if rec.session_id == id && rec.problem().is_none() {
            out.push(rec);
        }
    }
    out.sort_by(|a, b| a.session_id.cmp(&b.session_id));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_an_absolute_home_has_a_record_dir() {
        assert_eq!(
            RecordDir::under_home(Path::new("/home/u")).map(|d| d.path().to_path_buf()),
            Some(PathBuf::from("/home/u/.cache/observatory/relaunch"))
        );
        assert_eq!(RecordDir::under_home(Path::new("")), None);
        assert_eq!(RecordDir::under_home(Path::new("home/u")), None);
        for bad in ["/home/u/../x", "/home/./u", "/home/u/..", "/.."] {
            assert_eq!(RecordDir::under_home(Path::new(bad)), None, "{bad}");
        }
        assert_eq!(
            dir_for(Path::new("/home/u")),
            PathBuf::from("/home/u/.cache/observatory/relaunch")
        );
    }
}
