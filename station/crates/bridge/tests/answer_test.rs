//! Answering a question with a fake terminal: what the bridge reads, and that it
//! presses nothing unless the card's Submit (an `answer` request) asks. No tmux, no agent.

mod common;

use std::cell::RefCell;
use std::path::PathBuf;
use std::rc::Rc;

use common::*;
use observatory_bridge::bridge::Bridge;
use observatory_bridge::liveness::LiveProc;
use observatory_bridge::tmux::{self, Key, Pane, Terminal};
use observatory_core::question::{Answer, AnswerResult, Question};
use observatory_core::wire::{Frame, Request};

const SID: &str = "sid-q";

fn screen_fx(name: &str) -> String {
    std::fs::read_to_string(format!(
        "{}/../core/tests/fixtures/question/{name}.txt",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap()
}

/// Picks the screen from (keys pressed so far, reads since the last key, counting from 1).
type Script = Rc<dyn Fn(usize, usize) -> String>;

/// Shows `screen` (or what `script` picks); records every call that could type.
#[derive(Clone, Default)]
struct Fake {
    screen: Rc<RefCell<String>>,
    script: Rc<RefCell<Option<Script>>>,
    reads_since_key: Rc<RefCell<usize>>,
    /// (log file, line): the agent's side once Enter is pressed.
    on_enter: Rc<RefCell<Option<(PathBuf, String)>>>,
    typed: Rc<RefCell<Vec<String>>>,
}

impl Fake {
    fn pressed(&self, what: String) {
        self.typed.borrow_mut().push(what);
        *self.reads_since_key.borrow_mut() = 0;
    }
}

impl Terminal for Fake {
    fn panes(&mut self) -> Result<Vec<Pane>, String> {
        Ok(vec![Pane {
            id: "%1".into(),
            pid: 100,
        }])
    }
    fn load(&mut self, b: &str, _t: &str) -> Result<(), String> {
        self.typed.borrow_mut().push(format!("load {b}"));
        Ok(())
    }
    fn discard(&mut self, _b: &str) {}
    fn paste(&mut self, p: &str, _b: &str) -> Result<(), String> {
        self.pressed(format!("paste {p}"));
        Ok(())
    }
    fn enter(&mut self, p: &str) -> Result<(), String> {
        self.pressed(format!("enter {p}"));
        Ok(())
    }
    fn key(&mut self, p: &str, k: Key) -> Result<(), String> {
        self.pressed(format!("key {p} {k:?}"));
        if k == Key::Enter
            && let Some((log, line)) = self.on_enter.borrow().as_ref()
        {
            append(log, line);
        }
        Ok(())
    }
    fn screen(&mut self, _p: &str) -> Result<String, String> {
        *self.reads_since_key.borrow_mut() += 1;
        if let Some(script) = self.script.borrow().as_ref() {
            return Ok(script(
                self.typed.borrow().len(),
                *self.reads_since_key.borrow(),
            ));
        }
        Ok(self.screen.borrow().clone())
    }
}

/// The agent's registry state, changeable mid-test.
#[derive(Clone)]
struct Reg(Rc<RefCell<LiveProc>>);

impl Reg {
    fn new(status: &str, waiting_for: Option<&str>, stamp: u64) -> Reg {
        Reg(Rc::new(RefCell::new(LiveProc {
            pid: 101,
            session_id: Some(SID.into()),
            name: Some("Fake".into()),
            cwd: Some("/home/user/my-app".into()),
            status: Some(status.into()),
            tmux: Some("s:@1.%1".into()),
            waiting_for: waiting_for.map(str::to_owned),
            status_updated_at: Some(stamp),
            ..Default::default()
        })))
    }
}

fn rig(screen: &str, reg: &Reg) -> (Bridge<Vec<u8>>, Fake, Option<Question>) {
    let (b, fake, q, _) = rig_log(screen, reg);
    (b, fake, q)
}

/// [`rig`], and the agent's log file.
fn rig_log(screen: &str, reg: &Reg) -> (Bridge<Vec<u8>>, Fake, Option<Question>, PathBuf) {
    let claude = claude_tree("answer-unit");
    let log = claude
        .join("projects")
        .join(OBS_SLUG)
        .join(format!("{SID}.jsonl"));
    write(
        &log,
        &format!(
            "{{\"type\":\"user\",\"uuid\":\"u0\",\"sessionId\":\"{SID}\",\"message\":{{\"role\":\"user\",\"content\":\"ask me\"}}}}\n"
        ),
    );
    let fake = Fake::default();
    *fake.screen.borrow_mut() = screen_fx(screen);
    let r = reg.clone();
    let mut b = Bridge::new(cfg(0), claude, Vec::new())
        .with_terminal(fake.clone(), |p| match p {
            101 => Some(100),
            100 => Some(1),
            _ => None,
        })
        .with_scan(move |_| Some(vec![r.0.borrow().clone()]));
    b.startup().unwrap();
    let q = question_in(&b.drain_output());
    (b, fake, q, log)
}

fn question_in(lines: &[String]) -> Option<Question> {
    lines
        .iter()
        .rev()
        .find_map(|l| match Frame::from_line(l).ok()? {
            Frame::Session { session, .. } if session.meta.session_id == SID => {
                Some(session.status.question.map(|q| *q))
            }
            Frame::Patch {
                session_id, status, ..
            } if session_id == SID => Some(status.question.map(|q| *q)),
            _ => None,
        })?
}

fn answer(b: &mut Bridge<Vec<u8>>, fp: &str, picks: &[&str]) -> AnswerResult {
    let req = Request::Answer {
        id: 3,
        session_id: SID.into(),
        answer: Answer {
            fingerprint: fp.into(),
            picks: picks.iter().map(|s| s.to_string()).collect(),
            other: None,
        },
    };
    b.on_request_line(&req.to_line()).unwrap();
    b.drain_output()
        .iter()
        .find_map(|l| match Frame::from_line(l).ok()? {
            Frame::AnswerResult { id: 3, result } => Some(result),
            _ => None,
        })
        .expect("one answer_result")
}

#[test]
fn reading_the_question_presses_nothing() {
    let reg = Reg::new("waiting", Some("input needed"), 77);
    let (mut b, fake, q) = rig("list-open", &reg);
    let q = q.expect("the question rides in the session's status");
    assert_eq!(q.text, "Pick one");
    assert!(q.fingerprint.ends_with("reg:77"), "{}", q.fingerprint);
    for _ in 0..3 {
        b.refresh_liveness(true).unwrap();
        b.flush().unwrap();
    }
    // A plain send to the waiting agent is still refused, and types nothing either.
    let send = Request::Send {
        id: 9,
        session_id: SID.into(),
        text: "2".into(),
        images: vec![],
    };
    b.on_request_line(&send.to_line()).unwrap();
    assert!(
        fake.typed.borrow().is_empty(),
        "typed without Submit: {:?}",
        fake.typed.borrow()
    );
}

#[test]
fn the_question_goes_away_when_the_agent_stops_waiting() {
    let reg = Reg::new("waiting", Some("input needed"), 77);
    let (mut b, _fake, q) = rig("list-open", &reg);
    assert!(q.is_some());
    {
        let mut p = reg.0.borrow_mut();
        p.status = Some("busy".into());
        p.waiting_for = None;
    }
    b.refresh_liveness(true).unwrap();
    b.flush().unwrap();
    assert_eq!(question_in(&b.drain_output()), None);
}

#[test]
fn a_dialog_is_not_a_question_and_is_never_answered() {
    let reg = Reg::new("waiting", Some("dialog open"), 5);
    let (mut b, fake, q) = rig("list-open", &reg);
    assert_eq!(q, None, "dialogs keep the terminal notice");
    let r = answer(
        &mut b,
        "tabs:One\nq:Pick one\nopts:Alpha\u{1f}Beta\nreg:5",
        &["Beta"],
    );
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("dialog open")),
        "{r:?}"
    );
    assert!(fake.typed.borrow().is_empty());
}

#[test]
fn a_stale_fingerprint_is_refused_before_any_key() {
    let reg = Reg::new("waiting", Some("input needed"), 77);
    let (mut b, fake, q) = rig("list-open", &reg);
    let fp = q.unwrap().fingerprint;
    reg.0.borrow_mut().status_updated_at = Some(78); // asked again since the card was built
    let r = answer(&mut b, &fp, &["Beta"]);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("changed")),
        "{r:?}"
    );
    assert!(fake.typed.borrow().is_empty());
}

#[test]
fn resolve_question_needs_a_waiting_picker() {
    let procs = |status: &str, wf: Option<&str>| {
        vec![LiveProc {
            pid: 101,
            session_id: Some(SID.into()),
            status: Some(status.into()),
            waiting_for: wf.map(str::to_owned),
            status_updated_at: Some(9),
            ..Default::default()
        }]
    };
    let panes = [Pane {
        id: "%1".into(),
        pid: 100,
    }];
    let parent = |p: u32| (p == 101).then_some(100);
    let (t, stamp) = tmux::resolve_question(
        SID,
        &procs("waiting", Some("input needed")),
        &panes,
        &parent,
    )
    .unwrap();
    assert_eq!((t.pane.as_str(), stamp), ("%1", Some(9)));
    for (s, wf) in [
        ("busy", None),
        ("idle", None),
        ("waiting", Some("dialog open")),
        ("waiting", None),
    ] {
        assert!(
            tmux::resolve_question(SID, &procs(s, wf), &panes, &parent).is_err(),
            "{s} {wf:?}"
        );
    }
}

#[test]
fn a_missing_registry_stamp_is_refused_before_any_key() {
    // Without statusUpdatedAt, a re-asked identical question looks the same.
    let reg = Reg::new("waiting", Some("input needed"), 77);
    reg.0.borrow_mut().status_updated_at = None;
    let (mut b, fake, q) = rig("list-open", &reg);
    let fp = q.expect("still shown on the card").fingerprint;
    let r = answer(&mut b, &fp, &["Beta"]);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("no timestamp")),
        "{r:?}"
    );
    assert!(fake.typed.borrow().is_empty());
}

#[test]
fn a_sets_review_screen_is_read_as_its_own_card() {
    let reg = Reg::new("waiting", Some("input needed"), 77);
    let (mut b, fake, q) = rig("set3-review", &reg);
    let q = q.expect("the review rides in the status");
    assert!(q.is_review() && !q.unanswered);
    assert_eq!(
        q.review.as_ref().unwrap()[0],
        ("Which pet?".into(), "Dog".into())
    );
    // An answer carrying choices is refused at Submit: the review takes only the bare click.
    let r = answer(&mut b, &q.fingerprint, &["Dog"]);
    assert!(matches!(&r, AnswerResult::Refused { .. }), "{r:?}");
    assert!(fake.typed.borrow().is_empty());
    // A single question's review (passed through inside one answer) is not a card.
    let (_b, _f, single) = rig("multi-review", &reg);
    assert_eq!(single, None);
}

/// Both picker shapes: (fixture, first option, second option, question text).
const SHAPES: [(&str, &str, &str, &str); 2] = [
    ("list-open", "Alpha", "Beta", "Pick one"),
    (
        "ask-single-open",
        "Apple",
        "Banana",
        "Which fruit goes in the picnic basket?",
    ),
];

/// `open` with the cursor on its second option, as after one Down (the capture, unstyled, with
/// the cursor mark moved).
fn on_second(open: &str, first: &str, second: &str) -> String {
    let plain = strip_colors(open);
    let moved = plain
        .replacen(&format!("❯ 1. {first}"), &format!("  1. {first}"), 1)
        .replacen(&format!("  2. {second}"), &format!("❯ 2. {second}"), 1);
    assert_eq!(moved.matches(&format!("❯ 2. {second}")).count(), 1);
    assert_eq!(moved.matches(&format!("❯ 1. {first}")).count(), 0);
    moved
}

fn strip_colors(s: &str) -> String {
    let mut out = String::new();
    let mut it = s.chars();
    while let Some(c) = it.next() {
        if c == '\u{1b}' {
            it.by_ref().find(char::is_ascii_alphabetic);
        } else {
            out.push(c);
        }
    }
    out
}

/// Answers the second option (Down, then Enter). After the Down the screen shows the expected
/// change; on the read right before the Enter it shows `before_enter` of that screen instead.
fn change_before_enter(
    (fx, first, second, _): (&str, &str, &str, &str),
    before_enter: impl Fn(&str) -> String,
) -> (AnswerResult, Vec<String>) {
    let reg = Reg::new("waiting", Some("input needed"), 77);
    let (mut b, fake, q) = rig(fx, &reg);
    let fp = q.expect("the question rides in the status").fingerprint;
    let open = screen_fx(fx);
    let moved = on_second(&open, first, second);
    let changed = before_enter(&moved);
    *fake.script.borrow_mut() = Some(Rc::new(move |keys, read| match (keys, read) {
        (0, _) => open.clone(),
        // The after-key check reads first and sees the predicted change ...
        (1, 1) => moved.clone(),
        // ... then, before the Enter, the screen is no longer what the plan was made from.
        _ => changed.clone(),
    }));
    let r = answer(&mut b, &fp, &[second]);
    let typed = fake.typed.borrow().clone();
    (r, typed)
}

#[test]
fn an_unchanged_screen_gets_the_next_key() {
    // Non-vacuity for the two tests below: with no change the Enter does go in.
    for shape in SHAPES {
        let (_, typed) = change_before_enter(shape, str::to_owned);
        assert_eq!(typed, ["key %1 Down", "key %1 Enter"], "{}", shape.0);
    }
}

#[test]
fn a_cursor_moved_at_the_terminal_between_keys_stops_before_the_next_key() {
    // Someone pressed Up at the terminal: the same question, but its next key would differ.
    for shape in SHAPES {
        let (r, typed) = change_before_enter(shape, |_| screen_fx(shape.0));
        assert_eq!(
            typed,
            ["key %1 Down"],
            "{}: nothing after the first key",
            shape.0
        );
        assert!(
            matches!(&r, AnswerResult::Uncertain { reason, .. } if reason.contains("screen changed")),
            "{r:?}"
        );
    }
}

#[test]
fn another_question_between_keys_stops_before_the_next_key() {
    // A different question whose next key would be the same Enter: only the question check
    // stops it.
    for shape in SHAPES {
        let (r, typed) = change_before_enter(shape, |s| {
            let other = s.replacen(shape.3, "Something else entirely?", 1);
            assert_ne!(other, s);
            other
        });
        assert_eq!(
            typed,
            ["key %1 Down"],
            "{}: nothing after the first key",
            shape.0
        );
        assert!(
            matches!(&r, AnswerResult::Uncertain { reason, .. } if reason.contains("Another question")),
            "{r:?}"
        );
    }
}

/// The agent's log once a question closes: the call and its result.
fn closed(header: &str, question: &str, result: &str, is_error: bool) -> String {
    let use_ = serde_json::json!({"type": "assistant", "uuid": "a1", "sessionId": SID,
        "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "toolu_1",
            "name": "AskUserQuestion",
            "input": {"questions": [{"header": header, "question": question, "options": []}]}}]}});
    let res = serde_json::json!({"type": "user", "uuid": "u1", "sessionId": SID,
        "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_1",
            "content": result, "is_error": is_error}]}});
    format!("{use_}\n{res}\n")
}

/// Submits a lone multi-select question of the Ask shape (its marks already as chosen, the
/// cursor on Submit): one Enter, after which the picker is gone and `log_line` is in the log.
fn submit_lone_multi(log_line: &str) -> (AnswerResult, Vec<String>) {
    submit_lone_multi_after("", log_line)
}

/// [`submit_lone_multi`] with `earlier` in the log already before the click.
fn submit_lone_multi_after(earlier: &str, log_line: &str) -> (AnswerResult, Vec<String>) {
    let reg = Reg::new("waiting", Some("input needed"), 77);
    let (mut b, fake, q, log) = rig_log("ask-multi-submitrow", &reg);
    let fp = q.expect("the question rides in the status").fingerprint;
    // Its own-text box emptied: the choice is just "Red".
    let open = strip_colors(&screen_fx("ask-multi-submitrow"));
    let ready = open.replacen("4. [✔] teal", "4. [ ] Type something else", 1);
    assert_ne!(ready, open);
    let gone = screen_fx("ask-after-answer");
    *fake.script.borrow_mut() = Some(Rc::new(move |keys, _| match keys {
        0 => ready.clone(),
        _ => gone.clone(),
    }));
    append(&log, earlier);
    *fake.on_enter.borrow_mut() = Some((log, log_line.to_owned()));
    let r = answer(&mut b, &fp, &["Red"]);
    let typed = fake.typed.borrow().clone();
    (r, typed)
}

#[test]
fn a_lone_multi_select_is_answered_only_when_the_log_shows_this_question_closed() {
    const Q: &str = "Which colors should the kite have?";
    let (r, typed) = submit_lone_multi(&closed("Colors", Q, "answered", false));
    assert_eq!(typed, ["key %1 Enter"], "one Enter, no review step");
    assert_eq!(r, AnswerResult::Answered);
    for (why, log) in [
        (
            "the picker is gone, but the log says nothing",
            String::new(),
        ),
        (
            "declined at the terminal",
            closed("Colors", Q, "rejected", true),
        ),
        (
            "another question's result",
            closed("Colors", "Which kites?", "answered", false),
        ),
    ] {
        let (r, typed) = submit_lone_multi(&log);
        assert_eq!(typed, ["key %1 Enter"], "{why}");
        assert!(matches!(&r, AnswerResult::Uncertain { .. }), "{why}: {r:?}");
    }
}

#[test]
fn an_earlier_answer_to_the_identical_question_is_not_this_one() {
    const Q: &str = "Which colors should the kite have?";
    let earlier = closed("Colors", Q, "answered", false);
    let (r, typed) = submit_lone_multi_after(&earlier, "");
    assert_eq!(typed, ["key %1 Enter"]);
    assert!(matches!(&r, AnswerResult::Uncertain { .. }), "{r:?}");
    // Its own answer, logged after the click, does count.
    let now = earlier
        .replace("toolu_1", "toolu_2")
        .replace("\"a1\"", "\"a2\"")
        .replace("\"u1\"", "\"u2\"");
    assert_ne!(now, earlier);
    let (r, _) = submit_lone_multi_after(&earlier, &now);
    assert_eq!(r, AnswerResult::Answered);
}
