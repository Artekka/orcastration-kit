//! `observatory-bridge [--once] [--config <path>] [--claude-dir <dir>] [--cutoff-days <n>]`
//!
//! Writes wire frames (JSON lines) on stdout, diagnostics on stderr. `--once` prints the startup
//! frames and exits. `--claude-dir` defaults to `~/.claude`. Config: see `config` module doc.
//! At start, pasted images older than 30 days are pruned from `~/.cache/observatory/paste`.

use std::io::{self, BufWriter};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::SystemTime;

use observatory_bridge::bridge::Bridge;
use observatory_bridge::{config, paste_store, record_store, run};

const USAGE: &str =
    "usage: observatory-bridge [--once] [--config <path>] [--claude-dir <dir>] [--cutoff-days <n>]";

fn main() -> ExitCode {
    let mut once = false;
    let mut cfg_path: Option<PathBuf> = None;
    let mut claude_dir: Option<PathBuf> = None;
    let mut cutoff: Option<u64> = None;
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        let mut val = |name: &str| args.next().ok_or_else(|| format!("{name} needs a value"));
        let r: Result<(), String> = match a.as_str() {
            "--once" => {
                once = true;
                Ok(())
            }
            "--config" => val("--config").map(|v| cfg_path = Some(v.into())),
            "--claude-dir" => val("--claude-dir").map(|v| claude_dir = Some(v.into())),
            "--cutoff-days" => val("--cutoff-days").and_then(|v| {
                v.parse()
                    .map(|n| cutoff = Some(n))
                    .map_err(|_| format!("--cutoff-days: not a number: {v}"))
            }),
            "-h" | "--help" => {
                println!("{USAGE}");
                return ExitCode::SUCCESS;
            }
            other => Err(format!("unknown argument {other}")),
        };
        if let Err(e) = r {
            eprintln!("observatory-bridge: {e}\n{USAGE}");
            return ExitCode::from(2);
        }
    }
    let home = std::env::var("HOME").unwrap_or_default();
    let cfg_path = cfg_path.or_else(|| config::default_path(|k| std::env::var(k).ok()));
    let (mut cfg, warning) = config::load(cfg_path.as_deref(), &home);
    if let Some(w) = warning {
        eprintln!("observatory-bridge: {w}");
    }
    if let Some(n) = cutoff {
        cfg.cutoff_days = n;
    }
    let claude_dir = claude_dir.unwrap_or_else(|| PathBuf::from(&home).join(".claude"));
    let out = BufWriter::with_capacity(1 << 16, io::stdout().lock());
    let mut bridge = Bridge::new(cfg, claude_dir, out);
    // No absolute $HOME: no paste folder, so image sends are refused (text is unaffected).
    if let Some(paste_dir) = paste_store::PasteDir::for_home(Path::new(&home)) {
        let pruned = paste_store::prune(&paste_dir, SystemTime::now(), paste_store::PRUNE_AGE);
        if pruned > 0 {
            eprintln!("observatory-bridge: removed {pruned} pasted images older than 30 days");
        }
        bridge = bridge.with_paste_dir(paste_dir);
    } else {
        eprintln!("observatory-bridge: $HOME is not an absolute path, so pasted images are off");
    }
    // Relaunch records: same rule (no absolute $HOME, nothing recorded, nothing relaunchable).
    match record_store::RecordDir::under_home(Path::new(&home)) {
        Some(dir) => bridge = bridge.with_record_dir(dir),
        None => eprintln!("observatory-bridge: $HOME is not an absolute path, so Relaunch is off"),
    }
    match run::run(&mut bridge, once) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) if run::is_closed(&e) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("observatory-bridge: {e}");
            ExitCode::FAILURE
        }
    }
}
