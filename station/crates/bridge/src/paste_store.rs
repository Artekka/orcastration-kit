//! The bridge's ONLY writer: images the human pasted into the app's message box, saved so the
//! agent can attach them (Claude Code turns a pasted image file path into an image).
//!
//! It writes in exactly one folder, [`dir_for`] (`~/.cache/observatory/paste`), never inside a
//! project or `~/.claude`:
//! - [`save`]: creates the folder (`0700`) if missing, then ONE new file in it, named
//!   `<16 hex>.png` (random, no personal data), opened with `create_new` (never replaces a file),
//!   mode `0600`. A folder that is a symlink is refused.
//! - [`remove`]: deletes a file [`save`] made (a send that was refused after the save).
//! - [`prune`]: at bridge start, deletes files older than [`PRUNE_AGE`] whose names are exactly
//!   `<16 hex>.png` and that are regular files themselves (a symlink is never followed or
//!   removed; anything else in the folder is left alone).
//!
//! `tests/read_only.rs` allows this file (and `fsro.rs`, which only reads) to name the filesystem,
//! each with its own call allow-list.

use std::collections::hash_map::RandomState;
use std::fs::{self, OpenOptions};
use std::hash::{BuildHasher, Hasher};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

/// The folder under `$HOME`.
pub const DIR_UNDER_HOME: &str = ".cache/observatory/paste";

/// Saved images older than this are pruned at bridge start.
pub const PRUNE_AGE: Duration = Duration::from_secs(30 * 86_400);

/// The paste folder: `<home>/.cache/observatory/paste` for an ABSOLUTE home, and nothing else.
/// [`PasteDir::for_home`] is its only constructor, so no caller can hand [`save`], [`remove`]
/// or [`prune`] another folder (`tests/read_only.rs` checks there is no other).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PasteDir(PathBuf);

impl PasteDir {
    /// `None` for an empty or relative home, or one with `.` / `..` parts (no paste folder
    /// then: image sends are refused). Only `main.rs` calls this (`tests/read_only.rs`).
    pub fn for_home(home: &Path) -> Option<PasteDir> {
        // Read the raw text: `components()` quietly drops a `.` in the middle.
        let plain = home
            .as_os_str()
            .as_encoded_bytes()
            .split(|b| *b == b'/')
            .all(|seg| seg != b"." && seg != b"..");
        (home.is_absolute() && plain).then(|| PasteDir(home.join(DIR_UNDER_HOME)))
    }

    pub fn path(&self) -> &Path {
        &self.0
    }
}

/// The paste folder for home directory `home` (see [`PasteDir::for_home`]).
pub fn dir_for(home: &Path) -> PathBuf {
    home.join(DIR_UNDER_HOME)
}

/// True for exactly `<16 lowercase hex>.png`.
pub fn is_saved_name(name: &str) -> bool {
    name.strip_suffix(".png").is_some_and(|stem| {
        stem.len() == 16
            && stem
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    })
}

/// 16 hex characters from the OS-seeded hasher keys (no crate, no clock-only guess).
fn random_stem() -> String {
    let mut h = RandomState::new().build_hasher();
    h.write_u64(std::process::id().into());
    format!("{:016x}", h.finish())
}

/// The folder, created if missing and set to `0700` (an existing wider one is narrowed); an
/// existing symlink or non-folder is refused.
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

/// Save `png` as a NEW file in `dir`; its absolute path.
pub fn save(dir: &PasteDir, png: &[u8]) -> Result<PathBuf, String> {
    let dir = dir.path();
    ensure_dir(dir)?;
    for _ in 0..8 {
        let path = dir.join(format!("{}.png", random_stem()));
        let mut opts = OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        match opts.open(&path) {
            Ok(mut f) => {
                if let Err(e) = f.write_all(png).and_then(|()| f.flush()) {
                    drop(f);
                    let _ = fs::remove_file(&path);
                    return Err(format!("Could not save the image: {e}"));
                }
                return Ok(path);
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(format!("Could not save the image: {e}")),
        }
    }
    Err("Could not find a free name for the image.".into())
}

/// Delete `path` if it is a saved image directly inside `dir` (a regular file, not a symlink).
pub fn remove(dir: &PasteDir, path: &Path) {
    let dir = dir.path();
    let inside = path.parent() == Some(dir);
    let named = path
        .file_name()
        .and_then(|n| n.to_str())
        .is_some_and(is_saved_name);
    let regular = fs::symlink_metadata(path).is_ok_and(|m| m.file_type().is_file());
    if inside && named && regular {
        let _ = fs::remove_file(path);
    }
}

/// Delete saved images in `dir` older than `max_age` at `now`; how many were deleted. A missing
/// folder, or one that is a symlink, is left alone.
pub fn prune(dir: &PasteDir, now: SystemTime, max_age: Duration) -> usize {
    let dir = dir.path();
    let Ok(m) = fs::symlink_metadata(dir) else {
        return 0;
    };
    if !m.is_dir() {
        return 0;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return 0;
    };
    let mut n = 0;
    for e in entries.flatten() {
        let name = e.file_name();
        if !name.to_str().is_some_and(is_saved_name) {
            continue;
        }
        let path = e.path();
        let Ok(m) = fs::symlink_metadata(&path) else {
            continue;
        };
        if !m.file_type().is_file() {
            continue;
        }
        let old = m
            .modified()
            .ok()
            .and_then(|t| now.duration_since(t).ok())
            .is_some_and(|age| age > max_age);
        if old && fs::remove_file(&path).is_ok() {
            n += 1;
        }
    }
    n
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saved_names() {
        assert!(is_saved_name("0123456789abcdef.png"));
        for bad in [
            "0123456789abcde.png",
            "0123456789abcdef0.png",
            "0123456789ABCDEF.png",
            "0123456789abcdeg.png",
            "0123456789abcdef.jpg",
            "0123456789abcdef.png.bak",
            "notes.txt",
            ".png",
        ] {
            assert!(!is_saved_name(bad), "{bad}");
        }
    }

    #[test]
    fn stems_are_hex_and_vary() {
        let a = random_stem();
        assert!(is_saved_name(&format!("{a}.png")), "{a}");
        let distinct: std::collections::BTreeSet<String> = (0..50).map(|_| random_stem()).collect();
        assert!(distinct.len() > 45, "{}", distinct.len());
    }

    #[test]
    fn only_an_absolute_home_has_a_paste_dir() {
        assert_eq!(
            PasteDir::for_home(Path::new("/home/u")).map(|d| d.path().to_path_buf()),
            Some(PathBuf::from("/home/u/.cache/observatory/paste"))
        );
        assert_eq!(PasteDir::for_home(Path::new("")), None);
        assert_eq!(PasteDir::for_home(Path::new("home/u")), None);
        for bad in ["/home/u/../x", "/home/./u", "/home/u/..", "/.."] {
            assert_eq!(PasteDir::for_home(Path::new(bad)), None, "{bad}");
        }
    }

    #[test]
    fn dir_is_pinned_under_home() {
        assert_eq!(
            dir_for(Path::new("/home/u")),
            PathBuf::from("/home/u/.cache/observatory/paste")
        );
    }
}
