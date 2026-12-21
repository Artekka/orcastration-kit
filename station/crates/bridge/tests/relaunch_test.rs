//! Relaunch, driven directly: injected process data, a fake terminal that records
//! every call, temp `.claude` trees and a temp record folder (never the live ones).

mod common;

use std::cell::{Cell, RefCell};
use std::fs;
use std::path::{Path, PathBuf};
use std::rc::Rc;

use common::*;
use observatory_bridge::bridge::Bridge;
use observatory_bridge::liveness::LiveProc;
use observatory_bridge::record_store::{self, RecordDir};
use observatory_bridge::tmux::{Pane, Terminal};
use observatory_core::relaunch::Record;
use observatory_core::wire::{Frame, RelaunchResult, Request};

/// The fixture's session id (a uuid) and agent name. Synthetic.
const SID: &str = "7a1e5c00-0b5e-4d1a-9f00-00000000ada1";
const CWD: &str = "/home/user/my-app";

/// Every terminal call, in order.
type Log = Rc<RefCell<Vec<String>>>;

struct FakeTerm {
    log: Log,
    sessions: Vec<String>,
}

impl Terminal for FakeTerm {
    fn panes(&mut self) -> Result<Vec<Pane>, String> {
        self.log.borrow_mut().push("panes".into());
        Ok(Vec::new())
    }
    fn load(&mut self, b: &str, _: &str) -> Result<(), String> {
        self.log.borrow_mut().push(format!("load {b}"));
        Ok(())
    }
    fn discard(&mut self, b: &str) {
        self.log.borrow_mut().push(format!("discard {b}"));
    }
    fn paste(&mut self, p: &str, _: &str) -> Result<(), String> {
        self.log.borrow_mut().push(format!("paste {p}"));
        Ok(())
    }
    fn enter(&mut self, p: &str) -> Result<(), String> {
        self.log.borrow_mut().push(format!("enter {p}"));
        Ok(())
    }
    fn screen(&mut self, _: &str) -> Result<String, String> {
        Ok(String::new())
    }
    fn has_session(&mut self, name: &str) -> Result<bool, String> {
        self.log.borrow_mut().push(format!("has-session {name}"));
        Ok(self.sessions.iter().any(|s| s == name))
    }
    fn new_window(
        &mut self,
        session: &str,
        name: &str,
        cwd: &str,
        command: &[String],
    ) -> Result<(), String> {
        self.log.borrow_mut().push(format!(
            "new-window {session} {name} {cwd} -- {}",
            command.join(" ")
        ));
        Ok(())
    }
}

fn argv(s: &str) -> Vec<String> {
    s.split(' ').map(str::to_owned).collect()
}

/// The live process of the fixture session, as the registry + /proc show it.
fn live_ada(tmux: Option<&str>) -> LiveProc {
    LiveProc {
        pid: 4242,
        session_id: Some(SID.into()),
        name: Some("Ada".into()),
        cwd: Some(CWD.into()),
        tmux: tmux.map(str::to_owned),
        argv: argv(&format!(
            "claude --resume {SID} --name Ada --permission-mode auto --model opus[1m] --verbose /start-work"
        )),
        ..Default::default()
    }
}

struct Rig {
    b: Bridge<Vec<u8>>,
    /// What each scan returns (shared with the bridge's scan closure).
    procs: Rc<RefCell<Vec<LiveProc>>>,
    /// Scans so far, and from which scan on a same-named twin appears (None: never).
    scans: Rc<Cell<usize>>,
    twin_from: Rc<Cell<Option<usize>>>,
    log: Log,
    home: PathBuf,
    log_file: PathBuf,
}

fn twin() -> LiveProc {
    // Another project's process, same agent name, found by its command line only.
    LiveProc {
        pid: 777,
        name: Some("Ada".into()),
        cwd: Some("/home/user/elsewhere".into()),
        argv: argv("claude --name Ada"),
        ..Default::default()
    }
}

fn rig(name: &str, tmux_sessions: &[&str]) -> Rig {
    let c = claude_tree(name);
    let log_file = c
        .join("projects")
        .join(OBS_SLUG)
        .join(format!("{SID}.jsonl"));
    write(&log_file, ADA);
    let home = c.parent().unwrap().join("home");
    fs::create_dir_all(&home).unwrap();
    let procs: Rc<RefCell<Vec<LiveProc>>> = Rc::default();
    let scans = Rc::new(Cell::new(0));
    let twin_from: Rc<Cell<Option<usize>>> = Rc::default();
    let log: Log = Rc::default();
    let (p, n, t) = (procs.clone(), scans.clone(), twin_from.clone());
    let b = Bridge::new(cfg(0), c, Vec::new())
        .with_scan(move |_| {
            n.set(n.get() + 1);
            let mut v = p.borrow().clone();
            if t.get().is_some_and(|from| n.get() >= from) {
                v.push(twin());
            }
            Some(v)
        })
        .with_terminal(
            FakeTerm {
                log: log.clone(),
                sessions: tmux_sessions.iter().map(|s| s.to_string()).collect(),
            },
            |_| None,
        )
        .with_record_dir(RecordDir::under_home(&home).unwrap());
    Rig {
        b,
        procs,
        scans,
        twin_from,
        log,
        home,
        log_file,
    }
}

impl Rig {
    /// Startup while Ada is live (records her), then her process ends (gone).
    fn seen_then_gone(&mut self, tmux: Option<&str>) {
        *self.procs.borrow_mut() = vec![live_ada(tmux)];
        self.b.startup().unwrap();
        self.procs.borrow_mut().clear();
        self.b.refresh_liveness(true).unwrap();
        self.b.flush().unwrap();
        self.b.drain_output();
    }

    fn relaunch(&mut self, id: u64) -> RelaunchResult {
        let line = Request::Relaunch {
            id,
            session_id: SID.into(),
        }
        .to_line();
        self.b.on_request_line(&line).unwrap();
        let out = self.b.drain_output();
        assert_eq!(out.len(), 1, "{out:?}");
        match Frame::from_line(&out[0]).unwrap() {
            Frame::RelaunchResult { id: got, result } => {
                assert_eq!(got, id);
                result
            }
            f => panic!("not a relaunch result: {f:?}"),
        }
    }

    fn windows(&self) -> Vec<String> {
        self.log
            .borrow()
            .iter()
            .filter(|l| l.starts_with("new-window"))
            .cloned()
            .collect()
    }

    fn record_file(&self) -> PathBuf {
        record_store::dir_for(&self.home).join(format!("{SID}.json"))
    }
}

fn refused(r: RelaunchResult) -> String {
    match r {
        RelaunchResult::Refused { reason } => reason,
        RelaunchResult::Launched { command } => panic!("launched: {command}"),
    }
}

#[test]
fn a_live_session_is_recorded_with_only_the_three_flags_and_kept_when_gone() {
    let mut r = rig("rl-record", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    let want = Record {
        session_id: SID.into(),
        name: "Ada".into(),
        model: Some("opus[1m]".into()),
        permission_mode: Some("auto".into()),
        remote_control: None,
        cwd: CWD.into(),
        tmux_session: Some("my-app".into()),
    };
    assert_eq!(r.b.record(SID), Some(&want));
    // On disk, in the record folder only, and nothing else from the command line.
    let text = fs::read_to_string(r.record_file()).unwrap();
    assert!(
        !text.contains("verbose") && !text.contains("start-work"),
        "{text}"
    );
    let names: Vec<String> = fs::read_dir(record_store::dir_for(&r.home))
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(names, [format!("{SID}.json")], "no temp file left");
    // A new bridge (an app restart) loads it back, and the gone session carries it.
    let mut again = rig("rl-record-2", &[]);
    let dir = RecordDir::under_home(&r.home).unwrap();
    assert_eq!(record_store::load(&dir), vec![want.clone()]);
    again.b = Bridge::new(
        cfg(0),
        again.log_file.ancestors().nth(3).unwrap().to_path_buf(),
        Vec::new(),
    )
    .with_scan(|_| Some(Vec::new()))
    .with_record_dir(dir);
    again.b.startup().unwrap();
    let out = again.b.drain_output();
    let held = out
        .iter()
        .filter_map(|l| match Frame::from_line(l).unwrap() {
            Frame::Session { session, .. } => Some(session),
            _ => None,
        })
        .find(|s| s.meta.session_id == SID)
        .expect("the session frame");
    assert_eq!(held.status.relaunch.as_deref(), Some(&want));
}

#[test]
fn a_crafted_command_line_or_tmux_string_makes_no_record() {
    for (args, tmux) in [
        (
            "claude --resume x --name Ada;touch$IFS/tmp/x",
            Some("my-app:@1.%1"),
        ),
        ("claude --name Ada --model opus$(id)", None),
        ("claude --name Ada", Some("my-app;kill-server:@1.%1")),
        ("claude --name Ada", Some("my-app:@1.%1 ; run-shell x")),
        ("sh -c claude --name Ada", None),
    ] {
        let mut r = rig("rl-crafted", &["my-app"]);
        let mut p = live_ada(tmux);
        p.argv = argv(args);
        *r.procs.borrow_mut() = vec![p];
        r.b.startup().unwrap();
        assert_eq!(r.b.record(SID), None, "{args} {tmux:?}");
        assert!(!r.record_file().exists());
        r.procs.borrow_mut().clear();
        r.b.refresh_liveness(true).unwrap();
        r.b.drain_output();
        let why = refused(r.relaunch(1));
        assert!(why.contains("never saw"), "{why}");
        assert!(r.windows().is_empty());
    }
    // A record file someone crafted by hand is not loaded at all.
    let r = rig("rl-crafted-file", &[]);
    let dir = record_store::dir_for(&r.home);
    let bad = format!(
        r#"{{"session_id":"{SID}","name":"Ada$(touch x)","cwd":"/w","tmux_session":"my-app"}}"#
    );
    write(&dir.join(format!("{SID}.json")), &bad);
    assert!(record_store::load(&RecordDir::under_home(&r.home).unwrap()).is_empty());
}

#[test]
fn a_gone_recorded_agent_relaunches_with_exactly_one_window() {
    let mut r = rig("rl-launch", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    r.log.borrow_mut().clear();
    let RelaunchResult::Launched { command } = r.relaunch(9) else {
        panic!("refused");
    };
    let claude =
        format!("claude --resume {SID} --name Ada --model opus[1m] --permission-mode auto");
    assert_eq!(
        command,
        format!(
            "tmux new-window -d -t =my-app: -n Ada -c {CWD} -- bash -l -c 'exec claude \"$@\"' {claude}"
        )
    );
    assert_eq!(
        *r.log.borrow(),
        [
            "has-session my-app".to_owned(),
            format!("new-window my-app Ada {CWD} -- bash -l -c exec claude \"$@\" {claude}")
        ],
        "nothing typed, one window"
    );
}

/// During the new `claude`'s startup gap no process shows it yet, so the
/// live checks alone would let a second request open a second window. The bridge holds the
/// conversation off after a launch.
#[test]
fn a_second_relaunch_during_the_startup_gap_is_refused() {
    let mut r = rig("rl-hold", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    assert!(matches!(r.relaunch(1), RelaunchResult::Launched { .. }));
    // Still no process for Ada (bash -l is starting): the second request is refused.
    let why = refused(r.relaunch(2));
    assert!(why.contains("Ada was just relaunched"), "{why}");
    assert_eq!(r.windows().len(), 1, "one window, not two");
}

/// Non-vacuity for the hold: once it has run out, the same request launches again (the hold is
/// what refused above, not some other check).
#[test]
fn after_the_hold_runs_out_a_relaunch_works_again() {
    let mut r = rig("rl-hold-out", &["my-app"]);
    r.b.set_relaunch_hold(std::time::Duration::ZERO);
    r.seen_then_gone(Some("my-app:@3.%7"));
    assert!(matches!(r.relaunch(1), RelaunchResult::Launched { .. }));
    assert!(matches!(r.relaunch(2), RelaunchResult::Launched { .. }));
    assert_eq!(r.windows().len(), 2);
}

/// A session that ran with `--remote-control <name>` gets it back.
#[test]
fn remote_control_rides_along_in_the_relaunch() {
    let mut r = rig("rl-rc", &["my-app"]);
    let mut ada = live_ada(Some("my-app:@3.%7"));
    ada.argv.extend(argv("--remote-control Ada"));
    *r.procs.borrow_mut() = vec![ada];
    r.b.startup().unwrap();
    r.procs.borrow_mut().clear();
    r.b.refresh_liveness(true).unwrap();
    r.b.flush().unwrap();
    r.b.drain_output();
    assert_eq!(
        r.b.record(SID).and_then(|x| x.remote_control.as_deref()),
        Some("Ada")
    );
    let RelaunchResult::Launched { command } = r.relaunch(1) else {
        panic!("refused");
    };
    assert!(
        command.ends_with("--permission-mode auto --remote-control Ada"),
        "{command}"
    );
    assert!(
        r.windows()[0].ends_with("--permission-mode auto --remote-control Ada"),
        "{:?}",
        r.windows()
    );
}

#[test]
fn a_live_agent_of_the_same_name_anywhere_refuses_at_both_checks() {
    // Already running when the request arrives (first check).
    let mut r = rig("rl-twin-1", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    r.twin_from.set(Some(0));
    let why = refused(r.relaunch(1));
    assert!(
        why.contains("named Ada is already running") && why.contains("elsewhere"),
        "{why}"
    );
    assert!(r.windows().is_empty());

    // Started between the first check and the launch: the check right before it refuses.
    let mut r = rig("rl-twin-2", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    r.twin_from.set(Some(r.scans.get() + 2));
    let why = refused(r.relaunch(2));
    assert!(why.contains("already running"), "{why}");
    assert!(
        r.log.borrow().iter().any(|l| l.starts_with("has-session")),
        "it got past the first check"
    );
    assert!(r.windows().is_empty(), "no window after a late twin");

    // The same conversation running again (by id) is refused too.
    let mut r = rig("rl-twin-3", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    let mut p = live_ada(None);
    p.name = Some("Renamed".into());
    p.argv = argv("claude --name Renamed");
    *r.procs.borrow_mut() = vec![p];
    let why = refused(r.relaunch(3));
    assert!(why.contains("running again"), "{why}");
    assert!(r.windows().is_empty());
}

#[test]
fn a_missing_tmux_session_is_refused_and_never_created() {
    let mut r = rig("rl-no-session", &["another"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    let why = refused(r.relaunch(1));
    assert!(why.contains("tmux session my-app doesn't exist"), "{why}");
    assert!(r.windows().is_empty());
    assert_eq!(
        r.log
            .borrow()
            .iter()
            .filter(|l| l.starts_with("has-session"))
            .count(),
        1
    );
}

#[test]
fn no_record_no_tmux_or_no_conversation_file_is_refused() {
    // Never seen live.
    let mut r = rig("rl-none", &["my-app"]);
    r.b.startup().unwrap();
    r.b.drain_output();
    assert!(refused(r.relaunch(1)).contains("never saw"));
    // Seen live, but not in tmux.
    let mut r = rig("rl-not-tmux", &["my-app"]);
    r.seen_then_gone(None);
    assert_eq!(r.b.record(SID).unwrap().tmux_session, None);
    assert!(refused(r.relaunch(2)).contains("wasn't running in tmux"));
    // The conversation file is gone (claude --resume would fail and the window would vanish).
    let mut r = rig("rl-no-file", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    fs::remove_file(&r.log_file).unwrap();
    assert!(refused(r.relaunch(3)).contains("conversation file is gone"));
    assert!(r.windows().is_empty());
}

#[test]
fn only_a_relaunch_request_launches() {
    let mut r = rig("rl-only-request", &["my-app"]);
    r.seen_then_gone(Some("my-app:@3.%7"));
    // Startup, liveness checks, flushes, a send, bad lines: never a window.
    for _ in 0..3 {
        r.b.refresh_liveness(true).unwrap();
        r.b.flush().unwrap();
    }
    for line in [
        format!(r#"{{"cmd":"relaunch","id":1,"session_id":"{SID}","confirmed":true}}"#),
        format!(r#"{{"cmd":"relaunch","session_id":"{SID}"}}"#),
        format!(r#"{{"cmd":"Relaunch","id":1,"session_id":"{SID}"}}"#),
        format!(r#"{{"cmd":"send","id":1,"session_id":"{SID}","text":"hi"}}"#),
    ] {
        r.b.on_request_line(&line).unwrap();
    }
    r.b.drain_output();
    assert!(r.windows().is_empty(), "{:?}", r.log.borrow());
    assert!(matches!(r.relaunch(5), RelaunchResult::Launched { .. }));
    assert_eq!(r.windows().len(), 1);
}

/// The rig's record folder is under cargo's temp dir, never the real `~/.cache` (Locked rule).
#[test]
fn the_test_record_folder_is_a_temp_one() {
    let r = rig("rl-where", &[]);
    assert!(r.record_file().starts_with(env!("CARGO_TARGET_TMPDIR")));
    assert!(Path::new(&r.home).is_absolute());
}
