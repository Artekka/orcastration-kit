//! Symlinks resolved for the Windows app. Windows reads a WSL picture through
//! `\\wsl.localhost\<distro>\…` and cannot follow an absolute Linux symlink there, so a picture
//! behind a linked folder shows as missing. The bridge resolves each picture path here, on the
//! Linux side, and sends the result as `real` beside the written `path` (the app reads `real`,
//! shows `path`).
//!
//! Rules: only `lstat` and `readlink` of the path's own components (via [`crate::fsro`]); no file
//! is opened or listed. Absolute and relative links, file or folder, chains: all followed, at most
//! [`MAX_HOPS`] links per path (a loop gives `None`). A component that does not exist ends the
//! walk: the rest is kept as written (the app then finds nothing, as before). Folders are cached
//! ([`CACHE_MAX`] entries, then cleared); a link retargeted later is seen at the next bridge start.

use std::collections::HashMap;
use std::path::Path;

use observatory_core::session::wsl_unc_parts;

use crate::fsro;

/// Most links followed for one path; more means a loop (Linux's own limit is 40 too).
pub const MAX_HOPS: usize = 40;
/// Folder cache bound: cleared when full.
pub const CACHE_MAX: usize = 4096;

/// `cur` (an absolute real path) joined with `c`.
fn join(cur: &str, c: &str) -> String {
    if cur == "/" {
        format!("/{c}")
    } else {
        format!("{cur}/{c}")
    }
}

/// Walk `rest` (components split on `/`) from the real folder `cur`. `Some((path, true))`: every
/// component exists and `path` has no link in it. `Some((path, false))`: a component is missing
/// and `path` is the real part plus the rest as written. `None`: too many links (a loop) or a
/// link that cannot be read.
fn walk(mut cur: String, rest: &str, hops: &mut usize) -> Option<(String, bool)> {
    // A stack: the next component is last.
    let mut todo: Vec<String> = rest
        .split('/')
        .rev()
        .filter(|c| !c.is_empty())
        .map(str::to_owned)
        .collect();
    while let Some(c) = todo.pop() {
        if c == "." {
            continue;
        }
        if c == ".." {
            // `cur` is real, so its parent is the physical parent (what the kernel does).
            if let Some(i) = cur.rfind('/') {
                cur.truncate(i.max(1));
            }
            continue;
        }
        let next = join(&cur, &c);
        match fsro::lstat(Path::new(&next)) {
            None => {
                let mut out = next;
                while let Some(c) = todo.pop() {
                    out.push('/');
                    out.push_str(&c);
                }
                return Some((out, false));
            }
            Some(m) if m.file_type().is_symlink() => {
                *hops += 1;
                if *hops > MAX_HOPS {
                    return None;
                }
                let target = fsro::read_link(Path::new(&next))?;
                let target = target.to_str()?;
                if target.starts_with('/') {
                    cur = "/".to_owned();
                }
                todo.extend(
                    target
                        .split('/')
                        .rev()
                        .filter(|c| !c.is_empty())
                        .map(str::to_owned),
                );
            }
            Some(_) => cur = next,
        }
    }
    Some((cur, true))
}

/// The path with every symlink resolved, or `None` when the walk fails (loop, hop cap,
/// unreadable link). No cache: see [`Resolver`].
pub fn resolve(linux: &str) -> Option<String> {
    if !linux.starts_with('/') {
        return None;
    }
    walk("/".to_owned(), linux, &mut 0).map(|(p, _)| p)
}

/// [`resolve`] with a folder cache, for every picture path the bridge sends.
#[derive(Debug, Default)]
pub struct Resolver {
    /// Written folder → its real path (`None`: a loop). Only fully existing folders are kept.
    dirs: HashMap<String, Option<String>>,
}

impl Resolver {
    pub fn new() -> Self {
        Self::default()
    }

    /// Cached folders (tests).
    pub fn cached(&self) -> usize {
        self.dirs.len()
    }

    /// The real path to read for a picture written as `written` (a WSL path, or a
    /// `\\wsl.localhost\<distro>\…` path), only when it differs from the written Linux path.
    /// `None`: nothing to change (no link, a Windows path, a loop: the written path is read).
    pub fn real(&mut self, written: &str) -> Option<String> {
        let linux = match wsl_unc_parts(written) {
            Some((_, l)) => l,
            None => written.to_owned(),
        };
        if !linux.starts_with('/') {
            return None;
        }
        let i = linux.rfind('/')?;
        let (dir, name) = (&linux[..i], &linux[i + 1..]);
        let real_dir = match self.dirs.get(dir) {
            Some(cached) => cached.clone()?,
            None => {
                let walked = walk("/".to_owned(), dir, &mut 0);
                if walked.as_ref().is_none_or(|(_, whole)| *whole) {
                    if self.dirs.len() >= CACHE_MAX {
                        self.dirs.clear();
                    }
                    self.dirs
                        .insert(dir.to_owned(), walked.as_ref().map(|(p, _)| p.clone()));
                }
                walked?.0
            }
        };
        let (real, _) = walk(real_dir, name, &mut 0)?;
        (real != linux).then_some(real)
    }
}
