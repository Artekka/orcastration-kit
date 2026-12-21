//! observatory-bridge: runs inside WSL, follows Claude Code session logs for the configured
//! projects and writes `observatory_core::wire::Frame` JSON lines on stdout for the Windows app.
//!
//! Read-only by construction, with two writers: all reading goes through [`fsro`]; [`paste_store`]
//! saves images the human pasted into its own folder `~/.cache/observatory/paste`, and
//! [`record_store`] saves relaunch records into `~/.cache/observatory/relaunch` (see their docs
//! and `tests/read_only.rs`). Parsing is all `observatory_core`; this crate only finds, tails and
//! sends. Startup and update rules: [`bridge`]. Config path and format: [`config`]. Liveness:
//! [`liveness`]. Project image galleries: [`gallery`].

pub mod bridge;
pub mod config;
pub mod discover;
pub mod fsro;
pub mod gallery;
pub mod liveness;
pub mod paste_store;
pub mod record_store;
pub mod run;
pub mod screen;
pub mod tail;
pub mod tmux;
