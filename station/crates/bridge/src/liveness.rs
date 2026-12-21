//! Running vs Gone, from process data (the log alone cannot know it).
//!
//! **Sources** (Linux; elsewhere every session stays `Unknown`):
//! 1. Claude Code's session registry `<claude>/sessions/<pid>.json` (`pid`, `sessionId`, `name`,
//!    `cwd`, `procStart`, `status`). An entry counts only while `/proc/<pid>` exists AND its start
//!    time (field 22 of `/proc/<pid>/stat`) equals `procStart`, so a stale file whose pid was
//!    reused is ignored. Only `*.json` is read; the `*.key` files beside them are never opened.
//! 2. Fallback for a `claude` process with no live registry entry: `--name <Name>` from its
//!    command line plus its cwd (`/proc/<pid>/cwd`, the launch dir) → project. The newest
//!    session of thread (project, Name) counts as running: the most recently active one, the
//!    one the thread order puts last (`observatory_core::thread::session_order`).
//!    Two clock-free refinements: a process started with `--resume <id>` (`--resume=<id>`,
//!    `-r <id>`, as `claude --resume` starts it) marks exactly that session when it is one of the
//!    project's, with no guess; and a session source 1 already marks is never the guess.
//!    Known limit: a fallback process with no resume id guesses the most recently active session
//!    of its name that no registry entry marks; if that session's process has exited, or another
//!    fallback process runs it, the process's own (less recently active) session reads Gone.
//!    Start TIMES cannot tell them apart here: the tick clock trails wall time by 5–9 % of a
//!    process's age on WSL (measured).
//!
//! **Rule.** A session is `Running` when source 1 names its id or source 2 picks it; every other
//! session is `Gone`. A registry entry whose `status` is `waiting` makes its session `NeedsYou`
//! instead of `Running`: Claude Code sets it while a question or a dialog is open on screen
//! (`waitingFor`: "input needed", "dialog open"). Its log shows nothing then (the question is
//! written only once answered), so the log alone reads as an unfinished turn.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use crate::fsro;
use observatory_core::thread::session_order;
use observatory_core::{Liveness, ProjectSpec, Session, project_for_slug, slugify};

/// One running Claude Code process, as far as we can tell.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct LiveProc {
    pub pid: u32,
    /// From the registry; `None` for a fallback (process-list) entry.
    pub session_id: Option<String>,
    pub name: Option<String>,
    pub cwd: Option<String>,
    /// Registry `status` (`idle`, `busy`, `shell`, `waiting` seen so far).
    pub status: Option<String>,
    /// Registry `tmux` (`<session>:@<window>.%<pane>`) when Claude Code runs in tmux. A hint and
    /// a cross-check only: sends resolve the pane from the process tree ([`crate::tmux`]).
    pub tmux: Option<String>,
    /// Registry `waitingFor` (what the open question or dialog is) while `status` is `waiting`.
    pub waiting_for: Option<String>,
    /// The command line (`/proc/<pid>/cmdline`) of a process-list entry, to see which session it
    /// resumes ([`LiveProc::resume_id`]); empty for a registry entry.
    pub argv: Vec<String>,
    /// Registry `statusUpdatedAt` (Unix ms): changes at every status flip, so it tells one open
    /// question from the next ([`observatory_core::question::fingerprint`]).
    pub status_updated_at: Option<u64>,
}

impl LiveProc {
    /// A question or dialog is open in this session's terminal: keys typed there answer it.
    pub fn is_waiting(&self) -> bool {
        self.status.as_deref() == Some("waiting")
    }

    /// Why a send must not type into this process now, or `None` when it may. Fails closed:
    /// only a status in [`SENDABLE`] may be typed into. `waiting`, no status (a process-list
    /// fallback entry, or a registry file without one) and any other value refuse, because
    /// none of them rules out a question or a permission dialog on screen, where the Enter
    /// would answer it.
    pub fn send_refusal(&self) -> Option<String> {
        match self.status.as_deref() {
            Some(s) if SENDABLE.contains(&s) => None,
            Some("waiting") => {
                let what = self
                    .waiting_for
                    .as_deref()
                    .unwrap_or("a question or a dialog");
                Some(format!(
                    "This agent is waiting for you in its terminal ({what}). Typing now would \
                     answer it, so answer it there first."
                ))
            }
            None => Some(NO_STATUS.to_owned()),
            Some(other) => Some(format!(
                "Claude Code gives an unknown status ({other:?}) for this agent, so a question \
                 or a dialog may be open in its terminal. Check it there first."
            )),
        }
    }

    /// The turn is over but a background command it started still runs (registry `shell`; the
    /// pane footer says "1 shell").
    pub fn is_background(&self) -> bool {
        self.status.as_deref() == Some("shell")
    }

    /// Waiting on a question (Claude Code's picker), not a dialog or permission prompt.
    pub fn is_asking(&self) -> bool {
        self.is_waiting() && self.waiting_for.as_deref() == Some(INPUT_NEEDED)
    }

    /// The session id it was started to resume: `--resume <id>`, `--resume=<id>` or `-r <id>`
    /// (`None` for `--resume` with no id, which opens a picker, and for `--continue`).
    pub fn resume_id(&self) -> Option<&str> {
        let mut it = self.argv.iter().skip(1);
        while let Some(a) = it.next() {
            if a == "--resume" || a == "-r" {
                return it
                    .next()
                    .map(String::as_str)
                    .filter(|v| !v.starts_with('-'));
            }
            if let Some(v) = a.strip_prefix("--resume=") {
                return Some(v).filter(|v| !v.is_empty());
            }
        }
        None
    }
}

/// Registry statuses a send may type into. `idle`: the prompt is open. `busy`: a turn runs and
/// the message queues. `shell`: a shell command (a background task, a long run) runs beside
/// the open prompt; every live `shell` entry checked had a running shell child, and a question
/// or dialog still turns it into `waiting`. Exact, case-sensitive matches only.
pub const SENDABLE: &[&str] = &["idle", "busy", "shell"];

const NO_STATUS: &str = "Claude Code gives no status for this agent, so a question or a dialog \
                         may be open in its terminal. Check it there first.";

/// Registry `waitingFor` while a question picker is open (dialogs say "dialog open").
pub const INPUT_NEEDED: &str = "input needed";

#[cfg(target_os = "linux")]
#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct RegEntry {
    pid: u32,
    session_id: Option<String>,
    name: Option<String>,
    cwd: Option<String>,
    proc_start: Option<String>,
    status: Option<String>,
    tmux: Option<String>,
    waiting_for: Option<String>,
    status_updated_at: Option<u64>,
}

/// Registry files to read: `*.json` directly in `dir`. Never a `*.key` (or anything else).
pub fn registry_files(dir: &Path) -> Vec<PathBuf> {
    fsro::list_dir(dir)
        .into_iter()
        .filter(|p| p.extension().is_some_and(|e| e == "json"))
        .collect()
}

/// The arguments of a NUL-separated `/proc/<pid>/cmdline`.
pub fn split_cmdline(cmdline: &[u8]) -> Vec<String> {
    cmdline
        .split(|&b| b == 0)
        .filter(|a| !a.is_empty())
        .map(|a| String::from_utf8_lossy(a).into_owned())
        .collect()
}

/// `--name X` / `--name=X` from a `claude` argv (NUL-separated `/proc/<pid>/cmdline`).
/// `None` when argv[0] is not a `claude` binary.
pub fn claude_name(cmdline: &[u8]) -> Option<Option<String>> {
    let args: Vec<String> = cmdline
        .split(|&b| b == 0)
        .filter(|a| !a.is_empty())
        .map(|a| String::from_utf8_lossy(a).into_owned())
        .collect();
    let argv0 = args.first()?;
    if Path::new(argv0).file_name()? != "claude" {
        return None;
    }
    let mut it = args.iter().skip(1);
    while let Some(a) = it.next() {
        if a == "--name" {
            return Some(it.next().cloned());
        }
        if let Some(v) = a.strip_prefix("--name=") {
            return Some(Some(v.to_owned()));
        }
    }
    Some(None)
}

/// Field 22 (`starttime`) of `/proc/<pid>/stat`. The command name (field 2) may contain spaces
/// and parentheses, so fields are counted after the LAST `)`.
pub fn stat_start_time(stat: &str) -> Option<u64> {
    let rest = &stat[stat.rfind(')')? + 1..];
    // After `)`: field 3 is the first token, so field 22 is token index 19.
    rest.split_whitespace().nth(19)?.parse().ok()
}

/// Field 4 (`ppid`) of `/proc/<pid>/stat`, counted after the last `)` like [`stat_start_time`].
pub fn stat_ppid(stat: &str) -> Option<u32> {
    let rest = &stat[stat.rfind(')')? + 1..];
    rest.split_whitespace().nth(1)?.parse().ok()
}

/// The parent of `pid`, read from `/proc` now (`None` when it is gone or unreadable).
#[cfg(target_os = "linux")]
pub fn parent_of(pid: u32) -> Option<u32> {
    let b = fsro::read_bytes(&Path::new("/proc").join(pid.to_string()).join("stat"))?;
    stat_ppid(&String::from_utf8_lossy(&b))
}

#[cfg(not(target_os = "linux"))]
pub fn parent_of(_pid: u32) -> Option<u32> {
    None
}

/// Live Claude Code processes (registry first, then the process-list fallback).
#[cfg(target_os = "linux")]
pub fn scan(claude_dir: &Path) -> Option<Vec<LiveProc>> {
    let proc_dir = Path::new("/proc");
    let start_of = |pid: u32| {
        fsro::read_bytes(&proc_dir.join(pid.to_string()).join("stat"))
            .and_then(|b| stat_start_time(&String::from_utf8_lossy(&b)))
    };
    let mut out = Vec::new();
    let mut covered = HashSet::new();
    for f in registry_files(&claude_dir.join("sessions")) {
        let Some(e) = fsro::read_text(&f)
            .ok()
            .and_then(|t| serde_json::from_str::<RegEntry>(&t).ok())
        else {
            continue;
        };
        let Some(start) = start_of(e.pid) else {
            continue; // not running
        };
        if e.proc_start.as_deref().and_then(|s| s.parse().ok()) != Some(start) {
            continue; // pid reused by another process
        }
        covered.insert(e.pid);
        out.push(LiveProc {
            pid: e.pid,
            session_id: e.session_id,
            name: e.name,
            cwd: e.cwd,
            status: e.status,
            tmux: e.tmux,
            waiting_for: e.waiting_for,
            argv: Vec::new(),
            status_updated_at: e.status_updated_at,
        });
    }
    for p in fsro::list_dir(proc_dir) {
        let Some(pid) = p.file_name().and_then(|n| n.to_str()?.parse::<u32>().ok()) else {
            continue;
        };
        if covered.contains(&pid) {
            continue;
        }
        let Some(cmdline) = fsro::read_bytes(&p.join("cmdline")) else {
            continue;
        };
        let Some(Some(name)) = claude_name(&cmdline) else {
            continue;
        };
        out.push(LiveProc {
            pid,
            session_id: None,
            name: Some(name),
            cwd: fsro::read_link(&p.join("cwd")).map(|c| c.to_string_lossy().into_owned()),
            status: None,
            tmux: None,
            waiting_for: None,
            argv: split_cmdline(&cmdline),
            status_updated_at: None,
        });
    }
    Some(out)
}

/// Process data is Linux-only; elsewhere liveness stays `Unknown`.
#[cfg(not(target_os = "linux"))]
pub fn scan(_claude_dir: &Path) -> Option<Vec<LiveProc>> {
    None
}

/// Liveness of each session, by session id (see the module rule). `sessions` are
/// (project, session) pairs.
pub fn assign<'a>(
    sessions: impl IntoIterator<Item = (&'a str, &'a Session)>,
    procs: &[LiveProc],
    specs: &[ProjectSpec],
) -> HashMap<String, Liveness> {
    let sessions: Vec<(&str, &Session)> = sessions.into_iter().collect();
    let registry: HashSet<&str> = procs
        .iter()
        .filter_map(|p| p.session_id.as_deref())
        .collect();
    let mut running = registry.clone();
    let waiting: HashSet<&str> = procs
        .iter()
        .filter(|p| p.is_waiting())
        .filter_map(|p| p.session_id.as_deref())
        .collect();
    for p in procs.iter().filter(|p| p.session_id.is_none()) {
        let (Some(name), Some(cwd)) = (&p.name, &p.cwd) else {
            continue;
        };
        let Some(project) = project_for_slug(&slugify(cwd), specs) else {
            continue;
        };
        // Resumed by id: exactly that session, when it is one of this project's.
        if let Some(id) = p.resume_id()
            && let Some((_, s)) = sessions
                .iter()
                .find(|(pr, s)| *pr == project.name && s.meta.session_id == id)
        {
            running.insert(&s.meta.session_id);
            continue;
        }
        // Else the session the thread order puts last (the most recently active one),
        // never one a registry entry already marks.
        let newest = sessions
            .iter()
            .filter(|(pr, s)| {
                *pr == project.name
                    && s.meta.agent_name.as_deref() == Some(name.as_str())
                    && !registry.contains(s.meta.session_id.as_str())
            })
            .max_by(|a, b| session_order(a.1, b.1));
        if let Some((_, s)) = newest {
            running.insert(&s.meta.session_id);
        }
    }
    sessions
        .iter()
        .map(|(_, s)| {
            let id = s.meta.session_id.clone();
            let l = if waiting.contains(id.as_str()) {
                Liveness::NeedsYou
            } else if running.contains(id.as_str()) {
                Liveness::Running
            } else {
                Liveness::Gone
            };
            (id, l)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stat_field_22_survives_odd_command_names() {
        let mut fields = vec!["S".to_string()];
        fields.extend((4..=21).map(|i| i.to_string()));
        fields.push("777".into()); // field 22
        fields.push("23".into());
        let stat = format!("42 (we ird) name)) {}", fields.join(" "));
        assert_eq!(stat_start_time(&stat), Some(777));
        assert_eq!(stat_ppid(&stat), Some(4), "field 4 is the parent pid");
        assert_eq!(stat_ppid("1 (x) S 99 1 1"), Some(99));
        assert_eq!(stat_ppid("garbage"), None);
    }

    fn session(id: &str, name: &str, first_min: i64, last_min: i64) -> Session {
        let mut s = Session::default();
        s.meta.session_id = id.into();
        s.meta.agent_name = Some(name.into());
        s.meta.first_activity_ms = Some(first_min * 60_000);
        s.meta.last_activity_ms = Some(last_min * 60_000);
        s
    }

    /// A process with no registry entry (fallback by `--name` + cwd) marks the session the
    /// thread order puts last: the most recently ACTIVE one, not the one that started last.
    /// Case: a short stray started and ended inside a long session.
    #[test]
    fn fallback_marks_the_most_recently_active_session() {
        let specs = vec![ProjectSpec {
            name: "proj".into(),
            root: "/home/u/proj".into(),
            worktree_roots: vec![],
            gallery: vec![],
            exact: false,
        }];
        let long = session("long", "Ada", 0, 120);
        let stray = session("stray", "Ada", 30, 35);
        let other = session("other", "Bob", 200, 300); // another name: never picked
        let procs = vec![LiveProc {
            pid: 7,
            name: Some("Ada".into()),
            cwd: Some("/home/u/proj".into()),
            ..Default::default()
        }];
        let sessions = [("proj", &stray), ("proj", &long), ("proj", &other)];
        let got = assign(sessions.iter().copied(), &procs, &specs);
        assert_eq!(got["long"], Liveness::Running, "{got:?}");
        assert_eq!(got["stray"], Liveness::Gone, "{got:?}");
        assert_eq!(got["other"], Liveness::Gone, "{got:?}");

        // The pick agrees with the thread order (core's one rule) for the same sessions.
        let mut t = observatory_core::Thread {
            sessions: vec![long.clone(), stray.clone()],
        };
        t.sort_sessions();
        assert_eq!(t.latest().map(|s| s.meta.session_id.as_str()), Some("long"));
    }

    fn specs() -> Vec<ProjectSpec> {
        vec![ProjectSpec {
            name: "proj".into(),
            root: "/home/u/proj".into(),
            worktree_roots: vec![],
            gallery: vec![],
            exact: false,
        }]
    }

    /// A fallback process (no registry entry) named Ada in proj, with this command line.
    fn fallback(pid: u32, argv: &[&str]) -> LiveProc {
        LiveProc {
            pid,
            name: Some("Ada".into()),
            cwd: Some("/home/u/proj".into()),
            argv: argv.iter().map(|a| a.to_string()).collect(),
            ..Default::default()
        }
    }

    const ADA: &[&str] = &["claude", "--name", "Ada"];

    /// An older session outlives a newer one whose process has a registry entry. The
    /// fallback process must not pick the session the registry already marks (it would leave its
    /// own older session Gone).
    #[test]
    fn fallback_skips_a_session_the_registry_marks_running() {
        let old = session("old", "Ada", 0, 100);
        let new = session("new", "Ada", 50, 200);
        let procs = vec![
            fallback(1, ADA),
            LiveProc {
                pid: 2,
                session_id: Some("new".into()),
                name: Some("Ada".into()),
                ..Default::default()
            },
        ];
        let got = assign([("proj", &old), ("proj", &new)], &procs, &specs());
        assert_eq!(got["new"], Liveness::Running, "{got:?}");
        assert_eq!(got["old"], Liveness::Running, "{got:?}");
    }

    /// A process resumed by id marks exactly that session, not the guess (here the guess
    /// would be the more recently active "new").
    #[test]
    fn a_process_resumed_by_id_marks_that_session() {
        let old = session("old", "Ada", 0, 100);
        let new = session("new", "Ada", 50, 200);
        for argv in [
            &["claude", "--resume", "old", "--name", "Ada"][..],
            &["claude", "--resume=old", "--name", "Ada"],
            &["claude", "-r", "old", "--name", "Ada"],
        ] {
            let got = assign(
                [("proj", &old), ("proj", &new)],
                &[fallback(1, argv)],
                &specs(),
            );
            assert_eq!(got["old"], Liveness::Running, "{argv:?} {got:?}");
            assert_eq!(got["new"], Liveness::Gone, "{argv:?} {got:?}");
        }
    }

    /// No usable id (none given, a flag after it, `--continue`, an id not in the project): the
    /// guess as before.
    #[test]
    fn without_a_known_resume_id_the_fallback_guesses() {
        let old = session("old", "Ada", 0, 100);
        let new = session("new", "Ada", 50, 200);
        let elsewhere = session("elsewhere", "Ada", 0, 10); // another project's
        for argv in [
            &["claude", "--resume", "--name", "Ada"][..],
            &["claude", "-r", "--name", "Ada"],
            &["claude", "--resume="],
            &["claude", "--continue", "--name", "Ada"],
            &["claude", "--resume", "elsewhere"],
            &["claude", "--resume", "no-such-session"],
        ] {
            let got = assign(
                [("proj", &old), ("proj", &new), ("other", &elsewhere)],
                &[fallback(1, argv)],
                &specs(),
            );
            assert_eq!(got["new"], Liveness::Running, "{argv:?} {got:?}");
            assert_eq!(got["old"], Liveness::Gone, "{argv:?} {got:?}");
            assert_eq!(got["elsewhere"], Liveness::Gone, "{argv:?} {got:?}");
        }
    }

    /// KNOWN LIMIT (not a decision to keep; see the module doc): a fallback process
    /// with no resume id guesses the most recently active unmarked session of its name.
    /// If that session's process exited, or another fallback process runs it, the process's own
    /// less recently active session reads Gone. If this test starts failing because the own
    /// session reads Running, the limit was lifted: update it.
    #[test]
    fn known_limit_an_unresumed_fallback_can_guess_another_session() {
        // Two fallback processes: the second's own session ("less") reads Gone.
        let more = session("more", "Ada", 1, 300); // the first process's, the most active
        let less = session("less", "Ada", 101, 200); // the second process's
        let procs = vec![fallback(1, ADA), fallback(2, ADA)];
        let got = assign([("proj", &more), ("proj", &less)], &procs, &specs());
        assert_eq!(got["more"], Liveness::Running, "{got:?}");
        assert_eq!(got["less"], Liveness::Gone, "the known limit: {got:?}");

        // One fallback process whose name's more recently active session has EXITED: the dead
        // session reads Running, the process's own reads Gone.
        let exited = session("exited", "Ada", 150, 300);
        let own = session("own", "Ada", 0, 200);
        let got = assign(
            [("proj", &exited), ("proj", &own)],
            &[fallback(1, ADA)],
            &specs(),
        );
        assert_eq!(got["exited"], Liveness::Running, "the known limit: {got:?}");
        assert_eq!(got["own"], Liveness::Gone, "the known limit: {got:?}");
    }

    /// Rule order: a resume id the registry ALSO names still settles the fallback process (no
    /// guess), so its other same-name session stays Gone.
    #[test]
    fn a_resume_id_the_registry_names_is_not_a_guess() {
        let x = session("x", "Ada", 0, 100);
        let other = session("other", "Ada", 50, 200);
        let procs = vec![
            fallback(1, &["claude", "--resume", "x", "--name", "Ada"]),
            LiveProc {
                pid: 2,
                session_id: Some("x".into()),
                name: Some("Ada".into()),
                ..Default::default()
            },
        ];
        let got = assign([("proj", &x), ("proj", &other)], &procs, &specs());
        assert_eq!(got["x"], Liveness::Running, "{got:?}");
        assert_eq!(got["other"], Liveness::Gone, "not guessed: {got:?}");
    }

    #[test]
    fn resume_id_parsing() {
        let id = |argv: &[&str]| fallback(1, argv).resume_id().map(str::to_owned);
        assert_eq!(id(&["claude", "--resume", "abc"]), Some("abc".into()));
        assert_eq!(id(&["claude", "--resume=abc"]), Some("abc".into()));
        assert_eq!(
            id(&["claude", "-r", "abc", "--name", "Ada"]),
            Some("abc".into())
        );
        assert_eq!(
            id(&["claude", "-r", "--name", "Ada"]),
            None,
            "a flag is not an id"
        );
        assert_eq!(id(&["claude", "--resume", "--name", "Ada"]), None);
        assert_eq!(id(&["claude", "--resume"]), None, "bare: the picker");
        assert_eq!(id(&["claude", "--resume="]), None);
        assert_eq!(id(&["claude", "--continue"]), None);
        assert_eq!(id(&["--resume", "abc"]), None, "argv[0] is the program");
    }

    #[test]
    fn claude_name_parsing() {
        assert_eq!(
            claude_name(b"claude\0--name\0Ada\0--model\0opus\0"),
            Some(Some("Ada".into()))
        );
        assert_eq!(
            claude_name(b"/usr/bin/claude\0--name=Lead\0"),
            Some(Some("Lead".into()))
        );
        assert_eq!(claude_name(b"claude\0"), Some(None));
        assert_eq!(claude_name(b"bash\0--name\0X\0"), None);
        assert_eq!(claude_name(b"claude-helper\0--name\0X\0"), None);
    }
}
