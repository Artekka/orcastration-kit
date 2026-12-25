//! observatory-bridge: runs inside WSL, follows Claude Code session logs for the configured
//! projects and writes `observatory_core::wire::Frame` JSON lines on stdout for the Windows app.
//!
//! Read-only by construction, with one write: all reading goes through [`fsro`], and the only
//! writer is [`paste_store`], which saves images the human pasted into its own folder
//! `~/.cache/observatory/paste` (see their docs and `tests/read_only.rs`). Parsing is all `observatory_core`; this crate only finds, tails and
//! sends. Startup and update rules: [`bridge`]. Config path and format: [`config`]. Liveness:
//! [`liveness`]. Project image galleries: [`gallery`]. Picture paths behind symlinks:
//! [`realpath`].

pub mod bridge;
pub mod config;
pub mod discover;
pub mod fsro;
pub mod gallery;
pub mod liveness;
pub mod paste_store;
pub mod perf;
pub mod realpath;
pub mod run;
pub mod screen;
pub mod tail;
pub mod tmux;
