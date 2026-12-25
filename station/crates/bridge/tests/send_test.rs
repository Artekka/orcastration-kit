//! Typing: target resolution (`tmux::resolve`) and the bridge's request handling, with a
//! fake terminal that records what would be typed. No tmux, no real agent.

mod common;

use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use common::*;
use observatory_bridge::bridge::Bridge;
use observatory_bridge::liveness::LiveProc;
use observatory_bridge::tmux::{self, Pane, Terminal};
use observatory_core::wire::{Frame, Request, SendResult};

/// A process tree: pid → parent.
fn tree(edges: &[(u32, u32)]) -> impl Fn(u32) -> Option<u32> + 'static {
    let m: HashMap<u32, u32> = edges.iter().copied().collect();
    move |p| m.get(&p).copied()
}

fn proc_(pid: u32, sid: &str, name: &str, tmux: Option<&str>) -> LiveProc {
    LiveProc {
        pid,
        session_id: Some(sid.into()),
        name: Some(name.into()),
        // A live, idle agent unless a test says otherwise: only a known status may be typed into.
        status: Some("idle".into()),
        tmux: tmux.map(str::to_owned),
        ..Default::default()
    }
}

fn pane(id: &str, pid: u32) -> Pane {
    Pane { id: id.into(), pid }
}

// Two panes: %1 (shell 100 → claude 101 "A"), %2 (shell 200 → claude 201 "B").
fn two_agents() -> (Vec<LiveProc>, Vec<Pane>, impl Fn(u32) -> Option<u32>) {
    (
        vec![
            proc_(101, "sid-a", "A", Some("s:@1.%1")),
            proc_(201, "sid-b", "B", Some("s:@2.%2")),
        ],
        vec![pane("%1", 100), pane("%2", 200)],
        tree(&[(101, 100), (100, 50), (201, 200), (200, 50), (50, 1)]),
    )
}

#[test]
fn one_match_resolves_by_process_tree() {
    let (procs, panes, parent) = two_agents();
    let t = tmux::resolve("sid-b", &procs, &panes, &parent).unwrap();
    assert_eq!((t.pane.as_str(), t.pid), ("%2", 201));
    let t = tmux::resolve("sid-a", &procs, &panes, &parent).unwrap();
    assert_eq!(t.pane, "%1");
}

#[test]
fn an_agent_waiting_on_a_question_is_refused() {
    let (mut procs, panes, parent) = two_agents();
    procs[1].status = Some("busy".into());
    assert!(
        tmux::resolve("sid-b", &procs, &panes, &parent).is_ok(),
        "busy is fine (queued)"
    );
    procs[1].status = Some("waiting".into());
    procs[1].waiting_for = Some("input needed".into());
    let why = tmux::resolve("sid-b", &procs, &panes, &parent).unwrap_err();
    assert!(
        why.contains("waiting for you") && why.contains("input needed"),
        "{why}"
    );
    procs[1].waiting_for = None; // waiting with no detail still refuses
    assert!(tmux::resolve("sid-b", &procs, &panes, &parent).is_err());
    // The other agent is unaffected.
    assert!(tmux::resolve("sid-a", &procs, &panes, &parent).is_ok());
}

#[test]
fn only_a_known_idle_busy_or_shell_status_may_be_typed_into() {
    let (mut procs, panes, parent) = two_agents();
    // `shell`: a shell command runs beside the open prompt (see liveness::SENDABLE).
    for ok in ["idle", "busy", "shell"] {
        procs[1].status = Some(ok.into());
        assert!(
            tmux::resolve("sid-b", &procs, &panes, &parent).is_ok(),
            "{ok}"
        );
    }
    procs[1].status = None;
    let why = tmux::resolve("sid-b", &procs, &panes, &parent).unwrap_err();
    assert!(why.contains("no status"), "{why}");
    for odd in ["frobnicate", "", "IDLE", "idle "] {
        procs[1].status = Some(odd.into());
        let why = tmux::resolve("sid-b", &procs, &panes, &parent).unwrap_err();
        assert!(why.contains("unknown status"), "{odd:?}: {why}");
    }
    // The other agent is unaffected.
    assert!(tmux::resolve("sid-a", &procs, &panes, &parent).is_ok());
}

#[test]
fn deeper_descendant_still_resolves() {
    // claude under a wrapper shell under the pane shell.
    let procs = vec![proc_(303, "sid", "A", None)];
    let panes = vec![pane("%7", 300)];
    let parent = tree(&[(303, 302), (302, 300), (300, 1)]);
    assert_eq!(
        tmux::resolve("sid", &procs, &panes, &parent).unwrap().pane,
        "%7"
    );
}

#[test]
fn zero_panes_is_refused() {
    let procs = vec![proc_(101, "sid-a", "A", None)];
    let panes = vec![pane("%1", 900)]; // another process tree
    let parent = tree(&[(101, 100), (100, 1)]);
    let e = tmux::resolve("sid-a", &procs, &panes, &parent).unwrap_err();
    assert!(e.contains("isn't running in a tmux pane"), "{e}");
}

#[test]
fn two_panes_is_refused() {
    // Nested tmux: both pane shells sit on the chain.
    let procs = vec![proc_(101, "sid-a", "A", None)];
    let panes = vec![pane("%1", 100), pane("%9", 90)];
    let parent = tree(&[(101, 100), (100, 95), (95, 90), (90, 1)]);
    let e = tmux::resolve("sid-a", &procs, &panes, &parent).unwrap_err();
    assert!(e.contains("2 tmux panes"), "{e}");
}

#[test]
fn no_live_session_is_refused_and_stale_pids_never_count() {
    let (procs, panes, parent) = two_agents();
    // A stale registry entry is dropped by `liveness::scan` (start-time check, read_only.rs);
    // what reaches resolve is only the live list, so a session absent from it is refused.
    let e = tmux::resolve("sid-gone", &procs, &panes, &parent).unwrap_err();
    assert!(e.contains("no live session"), "{e}");
    let e = tmux::resolve("sid-a", &[], &panes, &parent).unwrap_err();
    assert!(e.contains("no live session"), "{e}");
}

#[test]
fn two_live_processes_for_one_session_is_refused() {
    let (mut procs, panes, parent) = two_agents();
    procs.push(proc_(201, "sid-a", "A", None));
    let e = tmux::resolve("sid-a", &procs, &panes, &parent).unwrap_err();
    assert!(e.contains("2 live processes"), "{e}");
}

#[test]
fn never_by_name_a_same_named_agent_elsewhere_is_not_the_target() {
    // Two processes named "Sib1" (another project's, and ours): only the session id decides.
    let procs = vec![
        proc_(101, "theirs", "Sib1", Some("s:@1.%1")),
        proc_(201, "ours", "Sib1", Some("s:@2.%2")),
    ];
    let panes = vec![pane("%1", 100), pane("%2", 200)];
    let parent = tree(&[(101, 100), (201, 200)]);
    assert_eq!(
        tmux::resolve("ours", &procs, &panes, &parent).unwrap().pane,
        "%2"
    );
    // A name-only process (no registry) never resolves to a send target.
    let fallback = vec![LiveProc {
        pid: 201,
        name: Some("Sib1".into()),
        ..Default::default()
    }];
    assert!(tmux::resolve("Sib1", &fallback, &panes, &parent).is_err());
}

#[test]
fn pane_of_another_agent_is_refused() {
    // B runs under A's pane: typing into %1 could reach either.
    let procs = vec![
        proc_(101, "sid-a", "A", None),
        proc_(102, "sid-b", "B", None),
    ];
    let panes = vec![pane("%1", 100)];
    let parent = tree(&[(101, 100), (102, 101), (100, 1)]);
    let e = tmux::resolve("sid-a", &procs, &panes, &parent).unwrap_err();
    assert!(e.contains("also holds B"), "{e}");
    let e = tmux::resolve("sid-b", &procs, &panes, &parent).unwrap_err();
    assert!(e.contains("also holds A"), "{e}");
}

#[test]
fn registry_pane_disagreeing_with_the_tree_is_refused() {
    let (mut procs, panes, parent) = two_agents();
    procs[0].tmux = Some("s:@2.%2".into()); // claims B's pane
    let e = tmux::resolve("sid-a", &procs, &panes, &parent).unwrap_err();
    assert!(e.contains("but its process is in pane %1"), "{e}");
}

// ------------------------------------------------------------------ the bridge's requests

#[derive(Default)]
struct Log {
    /// Pane lists handed out (so a test can change them between sends).
    panes: Vec<Pane>,
    lists: usize,
    /// Buffers loaded: name → text.
    loaded: HashMap<String, String>,
    /// (pane, text, buffer) per paste.
    typed: Vec<(String, String, String)>,
    /// Panes that got an Enter.
    enters: Vec<String>,
    /// Every step, in order (`load`, `discard`, `paste`, `enter`).
    steps: Vec<&'static str>,
    /// This step fails (after being recorded).
    fail_at: Option<&'static str>,
    /// What the pane shows, and an error the screen read returns instead (if set). Reads are
    /// counted, not recorded in `steps`, so the step lists of the other tests stay as they were.
    /// A paste goes into the input box's prompt row when the box is on screen (else at the end);
    /// with `attach`, a paste that is only `.png` paths becomes one `[Image #N]` per path
    /// (what Claude Code does).
    screen: String,
    screen_error: Option<String>,
    screen_reads: usize,
    attach: bool,
}

/// Runs once, right AFTER the named step (to change the world between steps).
type Hook = Rc<RefCell<Option<(&'static str, Box<dyn FnMut()>)>>>;

#[derive(Clone, Default)]
struct Fake(Rc<RefCell<Log>>, Hook);

impl Fake {
    fn step(&mut self, name: &'static str) -> Result<(), String> {
        let fail = {
            let mut l = self.0.borrow_mut();
            l.steps.push(name);
            l.fail_at == Some(name)
        };
        self.run_hook(name);
        if fail {
            Err(format!("tmux refused: {name} failed"))
        } else {
            Ok(())
        }
    }
    /// Run the hook set for `name`, if any (screen reads run hooks without being a step).
    fn run_hook(&mut self, name: &'static str) {
        let due = self.1.borrow().as_ref().is_some_and(|(n, _)| *n == name);
        if due {
            let (_, mut f) = self.1.borrow_mut().take().unwrap();
            f();
        }
    }
    fn after(&self, name: &'static str, f: impl FnMut() + 'static) {
        *self.1.borrow_mut() = Some((name, Box::new(f)));
    }
}

impl Terminal for Fake {
    fn panes(&mut self) -> Result<Vec<Pane>, String> {
        let mut l = self.0.borrow_mut();
        l.lists += 1;
        Ok(l.panes.clone())
    }
    fn load(&mut self, buffer: &str, text: &str) -> Result<(), String> {
        self.0
            .borrow_mut()
            .loaded
            .insert(buffer.into(), text.into());
        self.step("load")
    }
    fn discard(&mut self, buffer: &str) {
        self.0.borrow_mut().loaded.remove(buffer);
        let _ = self.step("discard");
    }
    fn paste(&mut self, pane: &str, buffer: &str) -> Result<(), String> {
        {
            let mut l = self.0.borrow_mut();
            let text = l.loaded.remove(buffer).expect("paste of a loaded buffer");
            let shown = if l.attach
                && text
                    .lines()
                    .all(|p| p.starts_with('/') && p.ends_with(".png"))
            {
                let mut chips = String::new();
                for i in 0..text.lines().count() {
                    let n = l.screen.matches("[Image #").count() + i + 1;
                    chips.push_str(&format!("[Image #{n}] "));
                }
                chips
            } else {
                // Not taken as images: the pasted text sits in the box, on screen.
                text.replace('\n', "\n  ")
            };
            type_into_box(&mut l.screen, &shown);
            l.typed.push((pane.into(), text, buffer.into()));
        }
        self.step("paste")
    }
    fn enter(&mut self, pane: &str) -> Result<(), String> {
        self.0.borrow_mut().enters.push(pane.into());
        self.step("enter")
    }
    fn screen(&mut self, _pane: &str) -> Result<String, String> {
        let shown = {
            let mut l = self.0.borrow_mut();
            l.screen_reads += 1;
            match &l.screen_error {
                Some(e) => Err(e.clone()),
                None => Ok(l.screen.clone()),
            }
        };
        self.run_hook("screen");
        shown
    }
}

type Procs = Rc<RefCell<Vec<LiveProc>>>;
type Edges = Rc<RefCell<HashMap<u32, u32>>>;

fn setup() -> (Bridge<Vec<u8>>, Fake, Procs, Edges) {
    let c = claude_tree("send");
    let (procs, panes, _) = two_agents();
    let procs: Procs = Rc::new(RefCell::new(procs));
    let edges: Edges = Rc::new(RefCell::new(
        [(101, 100), (100, 50), (201, 200), (200, 50), (50, 1)]
            .into_iter()
            .collect(),
    ));
    let fake = Fake::default();
    fake.0.borrow_mut().panes = panes;
    // The agent's pane shows Claude Code's idle input box unless a test says otherwise.
    fake.0.borrow_mut().screen = idle_box();
    let p = procs.clone();
    let e = edges.clone();
    let b = Bridge::new(cfg(0), c, Vec::new())
        .with_scan(move |_| Some(p.borrow().clone()))
        .with_terminal(fake.clone(), move |pid| e.borrow().get(&pid).copied());
    (b, fake, procs, edges)
}

fn send_line(id: u64, sid: &str, text: &str) -> String {
    Request::Send {
        id,
        session_id: sid.into(),
        text: text.into(),
        images: Vec::new(),
    }
    .to_line()
}

fn replies(b: &mut Bridge<Vec<u8>>) -> Vec<Frame> {
    b.drain_output()
        .iter()
        .map(|l| Frame::from_line(l).unwrap())
        .collect()
}

#[test]
fn a_send_types_once_and_answers_sent_with_its_id() {
    let (mut b, fake, _, _) = setup();
    let text = "multi\nline \"quoted\" $(x) `y`; /slash ✓";
    b.on_request_line(&send_line(7, "sid-b", text)).unwrap();
    assert_eq!(
        replies(&mut b),
        vec![Frame::SendResult {
            id: 7,
            result: SendResult::Sent
        }]
    );
    let l = fake.0.borrow();
    assert_eq!(l.typed.len(), 1, "exactly one delivery");
    assert_eq!(l.typed[0].0, "%2");
    assert_eq!(l.typed[0].1, text, "text untouched");
    assert!(l.typed[0].2.ends_with("-7"), "buffer named per request");
    assert_eq!(l.enters, ["%2"], "exactly one Enter, same pane");
    assert_eq!(l.steps, ["load", "paste", "enter"]);
}

#[test]
fn a_refused_send_types_nothing_and_says_why() {
    let (mut b, fake, procs, _) = setup();
    procs.borrow_mut().clear(); // the agent stopped
    b.on_request_line(&send_line(3, "sid-a", "hi")).unwrap();
    let out = replies(&mut b);
    let [
        Frame::SendResult {
            id: 3,
            result: SendResult::Refused { reason },
        },
    ] = out.as_slice()
    else {
        panic!("{out:?}")
    };
    assert!(reason.contains("no live session"), "{reason}");
    assert!(fake.0.borrow().typed.is_empty());
}

#[test]
fn bad_text_is_refused_before_tmux_is_asked() {
    let (mut b, fake, _, _) = setup();
    for (id, text) in [
        (1, ""),
        (2, "  \n "),
        (3, "end paste \u{1b}[201~ then keys"),
        (4, "early\rsubmit"),
    ] {
        b.on_request_line(&send_line(id, "sid-a", text)).unwrap();
    }
    let out = replies(&mut b);
    assert_eq!(out.len(), 4);
    assert!(out.iter().all(|f| matches!(
        f,
        Frame::SendResult {
            result: SendResult::Refused { .. },
            ..
        }
    )));
    let l = fake.0.borrow();
    assert!(l.typed.is_empty());
    assert_eq!(l.lists, 0, "rejected before any tmux call");
}

#[test]
fn the_pane_is_resolved_at_every_send_never_cached() {
    let (mut b, fake, procs, edges) = setup();
    b.on_request_line(&send_line(1, "sid-a", "one")).unwrap();
    // A restarts: new pid 401 in a new pane %4 (shell 400); %1 now holds only a shell.
    {
        let mut p = procs.borrow_mut();
        p[0].pid = 401;
        p[0].tmux = Some("s:@4.%4".into());
        edges.borrow_mut().extend([(401, 400), (400, 50)]);
        fake.0.borrow_mut().panes.push(pane("%4", 400));
    }
    b.on_request_line(&send_line(2, "sid-a", "two")).unwrap();
    let l = fake.0.borrow();
    let panes: Vec<&str> = l.typed.iter().map(|t| t.0.as_str()).collect();
    assert_eq!(panes, ["%1", "%4"]);
    assert_eq!(
        l.lists, 6,
        "pane list read 3 times per send (resolve, pre-paste, pre-Enter)"
    );
    assert_eq!(replies(&mut b).len(), 2);
}

#[test]
fn malformed_and_unknown_requests_are_ignored() {
    let (mut b, fake, _, _) = setup();
    for line in [
        "",
        "not json",
        "{}",
        r#"{"cmd":"kill","id":1}"#,
        r#"{"cmd":"send","id":1,"session_id":"sid-a"}"#,
        r#"{"cmd":"send","id":1,"session_id":"sid-a","text":"x","pane":"%2"}"#,
        r#"{"cmd":"exec","id":1,"session_id":"sid-a","text":"rm -rf /"}"#,
        r#"{"frame":"hello","protocol":5}"#,
    ] {
        b.on_request_line(line).unwrap();
    }
    assert!(replies(&mut b).is_empty(), "no answer, no action");
    let l = fake.0.borrow();
    assert!(l.typed.is_empty());
    assert_eq!(l.lists, 0);
}

#[test]
fn nothing_is_typed_without_a_request() {
    // Startup, liveness checks and flushes never type.
    let (mut b, fake, _, _) = setup();
    b.startup().unwrap();
    b.refresh_liveness(true).unwrap();
    b.flush().unwrap();
    let l = fake.0.borrow();
    assert!(l.typed.is_empty());
    assert_eq!(l.lists, 0);
}

#[test]
fn request_wire_form() {
    let r = Request::Send {
        id: 9,
        session_id: "s".into(),
        text: "a\nb".into(),
        images: Vec::new(),
    };
    assert_eq!(
        r.to_line(),
        r#"{"cmd":"send","id":9,"session_id":"s","text":"a\nb"}"#
    );
    assert_eq!(Request::from_line(&r.to_line()).unwrap(), r);
    let f = Frame::SendResult {
        id: 9,
        result: SendResult::Refused {
            reason: "no".into(),
        },
    };
    assert_eq!(
        f.to_line(),
        r#"{"frame":"send_result","id":9,"result":{"status":"refused","reason":"no"}}"#
    );
    assert_eq!(Frame::from_line(&f.to_line()).unwrap(), f);
}

// ------------------------------------------------------------------ between steps

fn result_of(b: &mut Bridge<Vec<u8>>) -> SendResult {
    let out = replies(b);
    let [Frame::SendResult { result, .. }] = out.as_slice() else {
        panic!("{out:?}")
    };
    result.clone()
}

/// A recycle in place: same pane %1, the old claude (101) replaced by a new one (102,
/// another session). `old_alive` keeps sid-a registered (a different pid then).
fn recycle_a(procs: &Procs, edges: &Edges, same_session: bool) {
    let mut p = procs.borrow_mut();
    p[0].pid = 102;
    if !same_session {
        p[0].session_id = Some("sid-new".into());
    }
    edges.borrow_mut().insert(102, 100);
}

#[test]
fn a_change_before_the_paste_is_refused_and_nothing_is_typed() {
    for same_session in [false, true] {
        let (mut b, fake, procs, edges) = setup();
        let (p, e) = (procs.clone(), edges.clone());
        fake.after("load", move || recycle_a(&p, &e, same_session));
        b.on_request_line(&send_line(1, "sid-a", "for the old one"))
            .unwrap();
        let r = result_of(&mut b);
        assert!(
            matches!(&r, SendResult::Refused { reason } if reason.contains("changed while sending")),
            "{r:?}"
        );
        let l = fake.0.borrow();
        assert!(l.typed.is_empty() && l.enters.is_empty(), "{:?}", l.steps);
        assert_eq!(l.steps, ["load", "discard"], "the buffer is dropped");
        assert!(l.loaded.is_empty());
    }
}

#[test]
fn a_change_between_paste_and_enter_is_uncertain_with_no_enter() {
    for same_session in [false, true] {
        let (mut b, fake, procs, edges) = setup();
        let (p, e) = (procs.clone(), edges.clone());
        fake.after("paste", move || recycle_a(&p, &e, same_session));
        b.on_request_line(&send_line(1, "sid-a", "pasted then swapped"))
            .unwrap();
        let r = result_of(&mut b);
        assert!(
            matches!(&r, SendResult::Uncertain { reason } if reason.contains("changed while sending")),
            "{r:?}"
        );
        let l = fake.0.borrow();
        assert_eq!(l.typed.len(), 1);
        assert!(
            l.enters.is_empty(),
            "no Enter after a change: {:?}",
            l.steps
        );
    }
}

#[test]
fn a_pane_move_between_paste_and_enter_is_uncertain() {
    // Same pid, but its process now sits under another pane.
    let (mut b, fake, _, edges) = setup();
    let e = edges.clone();
    fake.after("paste", move || {
        e.borrow_mut().insert(101, 200);
    });
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Uncertain { .. }));
    assert!(fake.0.borrow().enters.is_empty());
}

#[test]
fn failures_before_the_paste_are_refused_after_it_uncertain() {
    for (at, uncertain) in [("load", false), ("paste", true), ("enter", true)] {
        let (mut b, fake, _, _) = setup();
        fake.0.borrow_mut().fail_at = Some(at);
        b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
        let r = result_of(&mut b);
        match (&r, uncertain) {
            (SendResult::Uncertain { reason }, true) | (SendResult::Refused { reason }, false) => {
                assert!(reason.contains(&format!("{at} failed")), "{reason}")
            }
            _ => panic!("{at}: {r:?}"),
        }
        let l = fake.0.borrow();
        if at == "paste" {
            assert!(l.enters.is_empty(), "no Enter after a failed paste");
        }
    }
}

/// Claude Code opens a question in sid-a's terminal.
fn question_opens(procs: &Procs) {
    let mut p = procs.borrow_mut();
    p[0].status = Some("waiting".into());
    p[0].waiting_for = Some("input needed".into());
}

#[test]
fn a_send_to_an_agent_waiting_on_a_question_types_nothing() {
    let (mut b, fake, procs, _) = setup();
    question_opens(&procs);
    b.on_request_line(&send_line(1, "sid-a", "1")).unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Refused { reason } if reason.contains("waiting for you")),
        "{r:?}"
    );
    assert!(fake.0.borrow().steps.is_empty(), "nothing loaded or typed");
}

#[test]
fn a_question_opening_mid_send_stops_before_the_paste_or_the_enter() {
    let (mut b, fake, procs, _) = setup();
    let p = procs.clone();
    fake.after("load", move || question_opens(&p));
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Refused { .. }));
    assert_eq!(fake.0.borrow().steps, ["load", "discard"]);

    let (mut b, fake, procs, _) = setup();
    let p = procs.clone();
    fake.after("paste", move || question_opens(&p));
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Uncertain { .. }));
    let l = fake.0.borrow();
    assert!(
        l.enters.is_empty(),
        "no Enter into an open question: {:?}",
        l.steps
    );
}

/// After a step, sid-a's registry status becomes `s`.
fn status_becomes(procs: &Procs, s: Option<&'static str>) -> impl FnMut() + 'static {
    let p = procs.clone();
    move || p.borrow_mut()[0].status = s.map(str::to_owned)
}

#[test]
fn a_send_to_an_agent_with_no_or_an_unknown_status_types_nothing() {
    for status in [None, Some("frobnicate")] {
        let (mut b, fake, procs, _) = setup();
        procs.borrow_mut()[0].status = status.map(str::to_owned);
        b.on_request_line(&send_line(1, "sid-a", "1")).unwrap();
        let r = result_of(&mut b);
        assert!(matches!(&r, SendResult::Refused { .. }), "{r:?}");
        assert!(fake.0.borrow().steps.is_empty(), "nothing loaded or typed");
    }
}

#[test]
fn a_status_lost_mid_send_stops_before_the_paste_or_the_enter() {
    let (mut b, fake, procs, _) = setup();
    fake.after("load", status_becomes(&procs, None));
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Refused { .. }));
    assert_eq!(fake.0.borrow().steps, ["load", "discard"]);

    let (mut b, fake, procs, _) = setup();
    fake.after("paste", status_becomes(&procs, Some("frobnicate")));
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Uncertain { .. }));
    assert!(fake.0.borrow().enters.is_empty(), "no Enter");
}

/// A Claude Code permission dialog: no input box under its menu.
const MENU: &str = "\
  Done reading the build log.

────────────────────────────────────────────────────────────
 Bash command

   rm -rf build

 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for rm commands in /work
   3. No, and tell Claude what to do differently (esc)
";

/// What a pane shows (`Ok`), or the error its screen read returns (`Err`).
type Shown = Result<&'static str, &'static str>;

/// After a step, sid-a's pane shows `s`.
fn screen_becomes(fake: &Fake, s: Shown) -> impl FnMut() + 'static {
    let f = fake.clone();
    move || {
        let mut l = f.0.borrow_mut();
        match s {
            Ok(t) => l.screen = t.into(),
            Err(e) => l.screen_error = Some(e.into()),
        }
    }
}

#[test]
fn a_send_reads_the_screen_before_the_paste_and_before_the_enter() {
    let (mut b, fake, _, _) = setup();
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Sent));
    assert_eq!(fake.0.borrow().screen_reads, 2);
}

#[test]
fn a_menu_on_screen_before_the_paste_types_nothing() {
    let (mut b, fake, _, _) = setup();
    fake.0.borrow_mut().screen = MENU.into();
    b.on_request_line(&send_line(1, "sid-a", "1")).unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Refused { reason } if reason.contains("input box")),
        "{r:?}"
    );
    let l = fake.0.borrow();
    assert!(l.typed.is_empty(), "nothing typed");
    assert!(l.enters.is_empty(), "no Enter");
    assert_eq!(l.steps, ["load", "discard"]);
}

#[test]
fn a_menu_that_opens_after_the_paste_gets_no_enter() {
    let (mut b, fake, _, _) = setup();
    fake.after("paste", screen_becomes(&fake, Ok(MENU)));
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Uncertain { .. }));
    let l = fake.0.borrow();
    assert!(
        l.enters.is_empty(),
        "no Enter into an open menu: {:?}",
        l.steps
    );
}

#[test]
fn menu_text_inside_the_typed_message_is_not_a_menu() {
    // The message itself quotes a menu; it sits in the input box, between its two rules.
    let typed = "\
  Done reading the build log.

────────────────────────────────────────────────────────────
❯ The dialog said:
  ❯ 1. Yes
    2. No
────────────────────────────────────────────────────────────
  ? for shortcuts
";
    let (mut b, fake, _, _) = setup();
    fake.after("paste", screen_becomes(&fake, Ok(typed)));
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Sent));
    assert_eq!(fake.0.borrow().enters, ["%1"]);
}

#[test]
fn a_screen_that_cannot_be_read_refuses_fail_closed() {
    let (mut b, fake, _, _) = setup();
    fake.0.borrow_mut().screen_error = Some("tmux did not answer within 2000 ms".into());
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Refused { reason } if reason.contains("did not answer")),
        "{r:?}"
    );
    assert!(fake.0.borrow().typed.is_empty());

    let (mut b, fake, _, _) = setup();
    fake.after("paste", screen_becomes(&fake, Err("no pane")));
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Uncertain { .. }));
    assert!(fake.0.borrow().enters.is_empty(), "no Enter");
}

/// Put `shown` at the end of the input box's prompt row (`❯`) when the box is on `screen`, as
/// typing into Claude Code does; anywhere else (no box: a menu, a shell), at the end.
fn type_into_box(screen: &mut String, shown: &str) {
    let rows: Vec<&str> = screen.split('\n').collect();
    match rows.iter().rposition(|r| r.starts_with('❯')) {
        Some(i) => {
            let mut rows: Vec<String> = rows.iter().map(|r| r.to_string()).collect();
            rows[i].push_str(shown);
            *screen = rows.join("\n");
        }
        None => screen.push_str(shown),
    }
}

/// Claude Code's idle input box: a rule, the prompt row, a rule, a hint row.
fn idle_box() -> String {
    format!("{r}\n❯\u{a0}\n{r}\n  ? for shortcuts\n", r = "─".repeat(80))
}

#[test]
fn a_screen_without_the_input_box_types_nothing() {
    let (mut b, fake, _, _) = setup();
    fake.0.borrow_mut().screen = "u@host:~$\n".into();
    b.on_request_line(&send_line(1, "sid-a", "x")).unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Refused { reason } if reason.contains("input box")),
        "{r:?}"
    );
    assert!(fake.0.borrow().typed.is_empty(), "nothing typed");
}

// ------------------------------------------------------------------ images

use base64::Engine as _;
use observatory_bridge::bridge::{IMAGE_NOT_ATTACHED, IMAGE_WAIT_POLLS};
use observatory_core::wire::{IMAGE_MAX_BYTES, IMAGE_MAX_COUNT, PNG_MAGIC};

/// A small "PNG" (the magic bytes are what the bridge checks; the rest is opaque to it).
fn png(tag: u8) -> Vec<u8> {
    let mut v = PNG_MAGIC.to_vec();
    v.extend_from_slice(&[tag; 24]);
    v
}

fn b64(bytes: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

fn image_line(id: u64, sid: &str, text: &str, images: &[Vec<u8>]) -> String {
    Request::Send {
        id,
        session_id: sid.into(),
        text: text.into(),
        images: images.iter().map(|i| b64(i)).collect(),
    }
    .to_line()
}

/// `setup()` with a paste folder (in the test's temp tree) and Claude Code's image behavior.
fn setup_images(attach: bool) -> (Bridge<Vec<u8>>, Fake, Procs, Edges, std::path::PathBuf) {
    let (b, fake, procs, edges) = setup();
    let home = claude_tree("paste").parent().unwrap().to_path_buf();
    let pd = observatory_bridge::paste_store::PasteDir::for_home(&home).unwrap();
    let dir = pd.path().to_path_buf();
    fake.0.borrow_mut().attach = attach;
    (b.with_paste_dir(pd), fake, procs, edges, dir)
}

fn files_in(dir: &std::path::Path) -> Vec<std::path::PathBuf> {
    let mut v: Vec<_> = std::fs::read_dir(dir)
        .map(|r| r.flatten().map(|e| e.path()).collect())
        .unwrap_or_default();
    v.sort();
    v
}

#[test]
fn an_image_send_pastes_the_paths_then_the_text_then_one_enter() {
    let (mut b, fake, _, _, dir) = setup_images(true);
    let imgs = [png(1), png(2)];
    b.on_request_line(&image_line(4, "sid-b", "what is this?", &imgs))
        .unwrap();
    assert_eq!(result_of(&mut b), SendResult::Sent);
    let saved = files_in(&dir);
    assert_eq!(saved.len(), 2, "one file per image");
    let l = fake.0.borrow();
    assert_eq!(l.typed.len(), 2, "two pastes: the paths, then the text");
    let paths: Vec<&str> = l.typed[0].1.lines().collect();
    assert_eq!(paths.len(), 2);
    for (p, img) in paths.iter().zip(&imgs) {
        let p = std::path::Path::new(p);
        assert_eq!(p.parent(), Some(dir.as_path()), "saved in the paste folder");
        let name = p.file_name().unwrap().to_str().unwrap();
        assert!(
            observatory_bridge::paste_store::is_saved_name(name),
            "{name}"
        );
        assert_eq!(&std::fs::read(p).unwrap(), img, "bytes as sent");
    }
    assert_eq!(l.typed[1].1, "what is this?");
    assert!(l.typed.iter().all(|t| t.0 == "%2"), "same pane");
    assert_eq!(l.enters, ["%2"], "exactly one Enter");
    assert_eq!(
        l.steps,
        ["load", "paste", "load", "paste", "enter"],
        "the paths, then the text, then Enter"
    );
    // Reads: chips before the path paste, the input box before it, the chips after it, the
    // input box before the text paste and before the Enter.
    assert_eq!(l.screen_reads, 5);
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = |p: &std::path::Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(&dir), 0o700);
        assert_eq!(mode(&saved[0]), 0o600);
    }
}

#[test]
fn an_image_alone_needs_no_text() {
    let (mut b, fake, _, _, _) = setup_images(true);
    b.on_request_line(&image_line(1, "sid-a", "", &[png(3)]))
        .unwrap();
    assert_eq!(result_of(&mut b), SendResult::Sent);
    let l = fake.0.borrow();
    assert_eq!(l.typed.len(), 1, "only the path paste");
    assert_eq!(l.enters, ["%1"]);
    // Text alone, empty, is still refused (unchanged rule).
    drop(l);
    b.on_request_line(&send_line(2, "sid-a", "  ")).unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Refused { .. }));
}

/// The guard: no new `[Image #` on the screen after the path paste → stop there. No text, no
/// Enter, the outcome says so, and the saved file stays (its path is in the agent's box).
#[test]
fn paths_that_do_not_become_images_stop_the_send_before_the_text() {
    let (mut b, fake, _, _, dir) = setup_images(false);
    b.on_request_line(&image_line(5, "sid-b", "describe it", &[png(4)]))
        .unwrap();
    assert_eq!(
        result_of(&mut b),
        SendResult::Uncertain {
            reason: IMAGE_NOT_ATTACHED.into()
        }
    );
    let l = fake.0.borrow();
    assert_eq!(l.typed.len(), 1, "only the paths went in: {:?}", l.steps);
    assert!(l.typed[0].1.ends_with(".png"));
    assert!(l.enters.is_empty(), "no Enter");
    assert_eq!(
        l.screen_reads,
        2 + IMAGE_WAIT_POLLS,
        "chips and input box read before, then every poll"
    );
    assert_eq!(files_in(&dir).len(), 1);
}

/// Old chips on the screen (an earlier message) don't count: the count must GROW by one per image.
#[test]
fn chips_already_on_screen_do_not_count() {
    let (mut b, fake, _, _, _) = setup_images(false);
    fake.0.borrow_mut().screen = format!("  ⎿  [Image #1] [Image #2]\n{}", idle_box());
    b.on_request_line(&image_line(1, "sid-b", "x", &[png(5)]))
        .unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Uncertain { .. }));
    assert!(fake.0.borrow().enters.is_empty());
    // Two images, only one chip appears → still not attached.
    let (mut b, fake, _, _, _) = setup_images(true);
    fake.after("paste", {
        let f = fake.clone();
        move || {
            // Claude Code took only the first path.
            let mut l = f.0.borrow_mut();
            let at = l.screen.find("[Image #2] ").expect("two chips typed");
            l.screen.replace_range(at..at + "[Image #2] ".len(), "");
        }
    });
    b.on_request_line(&image_line(2, "sid-b", "x", &[png(6), png(7)]))
        .unwrap();
    assert!(matches!(result_of(&mut b), SendResult::Uncertain { .. }));
    assert!(fake.0.borrow().enters.is_empty());
}

#[test]
fn bad_images_are_refused_before_anything_is_written_or_typed() {
    let big = {
        let mut v = PNG_MAGIC.to_vec();
        v.resize(IMAGE_MAX_BYTES + 1, 0);
        v
    };
    let at_cap = {
        let mut v = PNG_MAGIC.to_vec();
        v.resize(IMAGE_MAX_BYTES, 0);
        v
    };
    let jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0, 0, 0];
    let five: Vec<Vec<u8>> = (0..=IMAGE_MAX_COUNT as u8).map(png).collect();
    let cases: Vec<(&str, String)> = vec![
        ("too large", image_line(1, "sid-b", "x", &[big])),
        ("not a PNG", image_line(2, "sid-b", "x", &[jpeg])),
        ("Too many", image_line(3, "sid-b", "x", &five)),
        (
            "could not be read",
            r#"{"cmd":"send","id":4,"session_id":"sid-b","text":"x","images":["%%%not base64"]}"#
                .into(),
        ),
        (
            "control character",
            image_line(5, "sid-b", "a\u{1b}[2J", &[png(1)]),
        ),
    ];
    for (want, line) in cases {
        let (mut b, fake, _, _, dir) = setup_images(true);
        b.on_request_line(&line).unwrap();
        let r = result_of(&mut b);
        assert!(
            matches!(&r, SendResult::Refused { reason } if reason.contains(want)),
            "{want}: {r:?}"
        );
        let l = fake.0.borrow();
        assert!(
            l.steps.is_empty() && l.lists == 0,
            "{want}: tmux untouched {:?}",
            l.steps
        );
        assert!(files_in(&dir).is_empty(), "{want}: no file written");
    }
    // Non-vacuity: exactly at the cap is accepted.
    let (mut b, _, _, _, dir) = setup_images(true);
    b.on_request_line(&image_line(6, "sid-b", "x", &[at_cap]))
        .unwrap();
    assert_eq!(result_of(&mut b), SendResult::Sent);
    assert_eq!(files_in(&dir).len(), 1);
}

#[test]
fn a_refused_target_leaves_no_saved_file() {
    // Waiting on a question: refused at resolve, before the save.
    let (mut b, fake, procs, _, dir) = setup_images(true);
    question_opens(&procs); // agent A (sid-a)
    b.on_request_line(&image_line(1, "sid-a", "x", &[png(1)]))
        .unwrap();
    assert!(
        matches!(result_of(&mut b), SendResult::Refused { reason } if reason.contains("waiting for you"))
    );
    assert!(files_in(&dir).is_empty());
    assert!(fake.0.borrow().typed.is_empty());
    // A change after the save, before the first paste: refused, and the file is removed.
    let (mut b, fake, procs, edges, dir) = setup_images(true);
    let (p, e) = (procs.clone(), edges.clone());
    fake.after("screen", move || recycle_a(&p, &e, false));
    b.on_request_line(&image_line(2, "sid-a", "x", &[png(2)]))
        .unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Refused { reason } if reason.contains("changed while sending")),
        "{r:?}"
    );
    let l = fake.0.borrow();
    assert!(l.typed.is_empty(), "{:?}", l.steps);
    assert!(l.loaded.is_empty(), "buffer discarded");
    assert!(files_in(&dir).is_empty(), "the saved file is removed again");
}

#[test]
fn a_change_after_the_path_paste_types_no_text_and_no_enter() {
    let (mut b, fake, procs, edges, _) = setup_images(true);
    let (p, e) = (procs.clone(), edges.clone());
    fake.after("paste", move || recycle_a(&p, &e, true));
    b.on_request_line(&image_line(1, "sid-a", "after the image", &[png(1)]))
        .unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Uncertain { reason } if reason.contains("changed while sending")),
        "{r:?}"
    );
    let l = fake.0.borrow();
    assert_eq!(l.typed.len(), 1, "only the paths: {:?}", l.steps);
    assert!(l.enters.is_empty());
}

#[test]
fn no_paste_folder_refuses_images_but_not_text() {
    let (mut b, fake, _, _) = setup();
    b.on_request_line(&image_line(1, "sid-b", "x", &[png(1)]))
        .unwrap();
    assert!(
        matches!(result_of(&mut b), SendResult::Refused { reason } if reason.contains("no folder for pasted images"))
    );
    assert!(fake.0.borrow().typed.is_empty());
    b.on_request_line(&send_line(2, "sid-b", "text still works"))
        .unwrap();
    assert_eq!(result_of(&mut b), SendResult::Sent);
}

#[test]
fn the_request_line_cap_fits_the_largest_valid_send() {
    use observatory_core::wire::{REQUEST_LINE_MAX, SEND_MAX_BYTES, send_problem};
    let img = {
        let mut v = PNG_MAGIC.to_vec();
        v.resize(IMAGE_MAX_BYTES, 0);
        v
    };
    let imgs = vec![img; IMAGE_MAX_COUNT];
    // The text that grows most when escaped and is still valid: all quotes.
    let text = "\"".repeat(SEND_MAX_BYTES);
    let refs: Vec<&[u8]> = imgs.iter().map(Vec::as_slice).collect();
    assert_eq!(send_problem(&text, &refs), None, "a valid send");
    let line = image_line(u64::MAX, &"s".repeat(200), &text, &imgs);
    assert!(
        line.len() < REQUEST_LINE_MAX,
        "{} >= cap {REQUEST_LINE_MAX}",
        line.len()
    );
    // And the cap is not a loose round number: within the text part's slack of the real maximum.
    assert!(
        REQUEST_LINE_MAX - line.len() < 4 * SEND_MAX_BYTES,
        "{}",
        REQUEST_LINE_MAX - line.len()
    );
}

#[test]
fn image_request_wire_form() {
    let r = Request::Send {
        id: 3,
        session_id: "s".into(),
        text: "t".into(),
        images: vec!["iVBORw0KGgo=".into()],
    };
    assert_eq!(
        r.to_line(),
        r#"{"cmd":"send","id":3,"session_id":"s","text":"t","images":["iVBORw0KGgo="]}"#
    );
    assert_eq!(Request::from_line(&r.to_line()).unwrap(), r);
}

/// The agent itself prints `[Image #1]` while the bridge waits, but the path stayed text in the
/// box: that is NOT an attached image. No text, no Enter, Uncertain.
#[test]
fn an_image_chip_printed_by_the_agent_does_not_count_while_the_path_is_on_screen() {
    let (mut b, fake, _, _, _) = setup_images(false);
    fake.after("paste", {
        let f = fake.clone();
        move || {
            f.0.borrow_mut()
                .screen
                .push_str("\n● Here is [Image #1] from earlier\n")
        }
    });
    b.on_request_line(&image_line(1, "sid-b", "then this text", &[png(9)]))
        .unwrap();
    assert_eq!(
        result_of(&mut b),
        SendResult::Uncertain {
            reason: IMAGE_NOT_ATTACHED.into()
        }
    );
    let l = fake.0.borrow();
    assert_eq!(l.typed.len(), 1, "only the paths: {:?}", l.steps);
    assert!(l.enters.is_empty(), "no Enter");
    assert!(
        l.screen.contains("[Image #1]"),
        "non-vacuity: a chip WAS on screen"
    );
}

/// The input-box check guards the image paste too: a menu on screen before it types nothing
/// and keeps no saved file; a menu that opens after it gets no text and no Enter.
#[test]
fn a_menu_stops_an_image_send_before_the_paths_or_after_them() {
    let (mut b, fake, _, _, dir) = setup_images(true);
    fake.0.borrow_mut().screen = MENU.into();
    b.on_request_line(&image_line(1, "sid-a", "x", &[png(1)]))
        .unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Refused { reason } if reason.contains("input box")),
        "{r:?}"
    );
    let l = fake.0.borrow();
    assert!(l.typed.is_empty(), "nothing typed: {:?}", l.steps);
    assert!(l.loaded.is_empty(), "buffer discarded");
    assert!(files_in(&dir).is_empty(), "the saved file is removed again");
    drop(l);

    let (mut b, fake, _, _, _) = setup_images(true);
    // The chips show, then a menu replaces the screen before the text paste.
    let f = fake.clone();
    fake.after("paste", move || {
        let mut l = f.0.borrow_mut();
        l.screen.push_str(MENU);
    });
    b.on_request_line(&image_line(2, "sid-a", "after the image", &[png(2)]))
        .unwrap();
    let r = result_of(&mut b);
    assert!(
        matches!(&r, SendResult::Uncertain { reason } if reason.contains("input box")),
        "{r:?}"
    );
    let l = fake.0.borrow();
    assert_eq!(l.typed.len(), 1, "only the paths: {:?}", l.steps);
    assert!(l.enters.is_empty(), "no Enter");
}
