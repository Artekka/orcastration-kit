//! Answering a question with a fake terminal: what the bridge reads, and that it
//! presses nothing unless the card's Submit (an `answer` request) asks. No tmux, no agent.

mod common;

use std::cell::RefCell;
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

/// Shows `screen`; records every call that could type.
#[derive(Clone, Default)]
struct Fake {
    screen: Rc<RefCell<String>>,
    typed: Rc<RefCell<Vec<String>>>,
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
        self.typed.borrow_mut().push(format!("paste {p}"));
        Ok(())
    }
    fn enter(&mut self, p: &str) -> Result<(), String> {
        self.typed.borrow_mut().push(format!("enter {p}"));
        Ok(())
    }
    fn key(&mut self, p: &str, k: Key) -> Result<(), String> {
        self.typed.borrow_mut().push(format!("key {p} {k:?}"));
        Ok(())
    }
    fn screen(&mut self, _p: &str) -> Result<String, String> {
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
        })))
    }
}

fn rig(screen: &str, reg: &Reg) -> (Bridge<Vec<u8>>, Fake, Option<Question>) {
    let claude = claude_tree("answer-unit");
    write(
        &claude
            .join("projects")
            .join(OBS_SLUG)
            .join(format!("{SID}.jsonl")),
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
    (b, fake, q)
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
