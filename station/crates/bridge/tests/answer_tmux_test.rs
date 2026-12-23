//! Answering a question against REAL tmux: a throwaway server on its own socket
//! (`-L obs-test-…`, never the default server where the agents run) running a fake picker
//! (`fake_picker.py`: draws Claude Code's picker, keeps its own registry entry and log, records
//! every byte it receives; never a Claude agent). The bridge reads the question from the screen
//! and answers it through the real `Tmux` terminal. Skipped (with a printed reason) when tmux or
//! python3 is missing.

mod common;

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use common::*;
use observatory_bridge::bridge::Bridge;
use observatory_bridge::liveness;
use observatory_bridge::tmux::Tmux;
use observatory_core::question::{Answer, AnswerResult, Question};
use observatory_core::wire::{Frame, Request};

const FAKE: &str = include_str!("fake_picker.py");
const SID: &str = "sid-q";

fn have(bin: &str) -> bool {
    Command::new(bin)
        .arg(if bin == "tmux" { "-V" } else { "--version" })
        .output()
        .is_ok_and(|o| o.status.success())
}

fn skip() -> bool {
    let missing = !have("tmux") || !have("python3");
    if missing {
        println!("SKIPPED real-tmux answer test: tmux or python3 not installed");
    }
    missing
}

/// Kills the throwaway server (only its own socket) and removes its socket file.
struct Server(String, Option<String>);
impl Drop for Server {
    fn drop(&mut self) {
        let _ = Command::new("tmux")
            .args(["-L", &self.0, "kill-server"])
            .output();
        if let Some(p) = self.1.as_ref().filter(|p| p.contains("/obs-test-")) {
            let _ = fs::remove_file(p);
        }
    }
}

fn wait_for(p: &Path, secs: u64) -> bool {
    let t = Instant::now();
    while t.elapsed() < Duration::from_secs(secs) {
        if p.exists() {
            return true;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    false
}

struct Rig {
    sock: String,
    _server: Server,
    bridge: Bridge<Vec<u8>>,
    record: PathBuf,
    registry: PathBuf,
    question: Option<Question>,
}

impl Rig {
    /// Start the fake picker with `questions` (+ `extra` config fields) and a bridge on it.
    fn start(name: &str, questions: serde_json::Value, extra: serde_json::Value) -> Rig {
        let claude = claude_tree(name);
        let dir = claude.parent().unwrap().to_path_buf();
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
        fs::create_dir_all(claude.join("sessions")).unwrap();
        let script = dir.join("fake_picker.py");
        fs::write(&script, FAKE).unwrap();
        let record = dir.join("received.bin");
        let ready = dir.join("ready");
        let registry = claude.join("sessions").join("fake.json");
        let mut conf = serde_json::json!({
            "session_id": SID,
            "questions": questions,
            "registry": registry,
            "log": log,
            "record": record,
            "ready": ready,
            "limit": 40,
        });
        for (k, v) in extra.as_object().unwrap() {
            conf[k] = v.clone();
        }
        let cfg_path = dir.join("picker.json");
        fs::write(&cfg_path, conf.to_string()).unwrap();
        let sock = format!("obs-test-{}-{name}", std::process::id());
        let mut server = Server(sock.clone(), None);
        let st = Command::new("tmux")
            .args(["-L", &sock, "-f", "/dev/null", "new-session", "-d"])
            .args(["-s", &format!("obs-test-{name}"), "-x", "120", "-y", "40"])
            .arg(format!(
                "python3 {} {}",
                script.display(),
                cfg_path.display()
            ))
            .status()
            .unwrap();
        assert!(st.success(), "throwaway tmux session did not start");
        server.1 = Command::new("tmux")
            .args(["-L", &sock, "display-message", "-p", "#{socket_path}"])
            .output()
            .ok()
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned());
        assert!(wait_for(&ready, 10), "fake picker never got ready");
        std::thread::sleep(Duration::from_millis(300)); // first draw + the 2004h mode switch
        let tmux = Tmux {
            socket: Some(sock.clone()),
            ..Tmux::default()
        };
        let mut bridge =
            Bridge::new(cfg(0), claude, Vec::new()).with_terminal(tmux, liveness::parent_of);
        bridge.startup().unwrap();
        let question =
            bridge
                .drain_output()
                .iter()
                .find_map(|l| match Frame::from_line(l).ok()? {
                    Frame::Session { session, .. } if session.meta.session_id == SID => {
                        session.status.question.map(|q| *q)
                    }
                    _ => None,
                });
        Rig {
            sock,
            _server: server,
            bridge,
            record,
            registry,
            question,
        }
    }

    fn question(&self) -> &Question {
        self.question.as_ref().expect("the card got the question")
    }

    /// The question as the bridge reads it now (the next liveness check), for the card.
    fn reread(&mut self) -> Option<Question> {
        self.bridge.refresh_liveness(true).unwrap();
        self.bridge.flush().unwrap();
        let q = self.bridge.drain_output().iter().rev().find_map(|l| {
            match Frame::from_line(l).ok()? {
                Frame::Session { session, .. } if session.meta.session_id == SID => {
                    Some(session.status.question.map(|q| *q))
                }
                Frame::Patch {
                    session_id, status, ..
                } if session_id == SID => Some(status.question.map(|q| *q)),
                _ => None,
            }
        });
        if let Some(q) = q {
            self.question = q;
        }
        self.question.clone()
    }

    fn log(&self) -> String {
        let p = self.registry.parent().unwrap().parent().unwrap();
        fs::read_to_string(
            p.join("projects")
                .join(OBS_SLUG)
                .join(format!("{SID}.jsonl")),
        )
        .unwrap()
    }

    /// Keys the picker received since the last call.
    fn received_since(&self, from: &mut usize) -> Vec<u8> {
        let all = self.received();
        let new = all[*from..].to_vec();
        *from = all.len();
        new
    }

    fn answer_with(
        &mut self,
        fingerprint: &str,
        picks: &[&str],
        other: Option<&str>,
    ) -> AnswerResult {
        let req = Request::Answer {
            id: 1,
            session_id: SID.into(),
            answer: Answer {
                fingerprint: fingerprint.into(),
                picks: picks.iter().map(|s| s.to_string()).collect(),
                other: other.map(str::to_owned),
            },
        };
        self.bridge.on_request_line(&req.to_line()).unwrap();
        let out: Vec<Frame> = self
            .bridge
            .drain_output()
            .iter()
            .filter_map(|l| Frame::from_line(l).ok())
            .collect();
        out.into_iter()
            .find_map(|f| match f {
                Frame::AnswerResult { id: 1, result } => Some(result),
                _ => None,
            })
            .expect("one answer_result")
    }

    fn answer(&mut self, picks: &[&str], other: Option<&str>) -> AnswerResult {
        let fp = self.question().fingerprint.clone();
        self.answer_with(&fp, picks, other)
    }

    /// Every byte the picker received (after a short quiet period, so late keys show up).
    fn received(&self) -> Vec<u8> {
        std::thread::sleep(Duration::from_millis(500));
        fs::read(&self.record).unwrap_or_default()
    }

    fn registry_status(&self) -> String {
        let v: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(&self.registry).unwrap()).unwrap();
        v["status"].as_str().unwrap_or_default().to_owned()
    }
}

fn pick_one() -> serde_json::Value {
    serde_json::json!([{
        "header": "One",
        "question": "Pick one",
        "options": [{"label": "Alpha", "description": "first"}, {"label": "Beta", "description": "second"}]
    }])
}

fn colors() -> serde_json::Value {
    serde_json::json!([{
        "header": "Colors",
        "question": "Which colors?",
        "multiSelect": true,
        "options": [
            {"label": "Red", "description": "warm"},
            {"label": "Green", "description": "cool"},
            {"label": "Blue", "description": "deep"}
        ]
    }])
}

/// No digit and no text was ever typed outside the one bracketed paste.
fn only_arrows_enter_and_pastes(b: &[u8]) -> bool {
    let mut rest = b;
    while !rest.is_empty() {
        if let Some(r) = rest.strip_prefix(b"\x1b[200~") {
            let end = r.windows(6).position(|w| w == b"\x1b[201~").unwrap();
            rest = &r[end + 6..];
        } else if rest.starts_with(b"\x1b[A") || rest.starts_with(b"\x1b[B") {
            rest = &rest[3..];
        } else if rest.starts_with(b"\r") {
            rest = &rest[1..];
        } else {
            return false;
        }
    }
    true
}

#[test]
fn single_select_answered_by_arrows_and_one_enter() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("single", pick_one(), serde_json::json!({}));
    let q = rig.question().clone();
    assert_eq!(q.tabs, ["One"]);
    assert_eq!(q.text, "Pick one");
    assert_eq!(q.options.len(), 2);
    assert_eq!(q.options[1].description.as_deref(), Some("second"));
    assert_eq!(rig.answer(&["Beta"], None), AnswerResult::Answered);
    let got = rig.received();
    println!("single: {}", got.escape_ascii());
    assert_eq!(got, b"\x1b[B\r");
    assert_eq!(rig.registry_status(), "busy");
}

#[test]
fn multi_select_marks_then_submit_then_review_submit() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("multi", colors(), serde_json::json!({}));
    assert!(rig.question().multi_select);
    // Picks out of screen order on purpose: the bridge sorts them for the review check.
    assert_eq!(rig.answer(&["Blue", "Red"], None), AnswerResult::Answered);
    let got = rig.received();
    println!("multi: {}", got.escape_ascii());
    // Enter (Red) ↓ ↓ Enter (Blue) ↓ (Type something) ↓ (Submit) Enter → review, Enter.
    assert_eq!(got, b"\r\x1b[B\x1b[B\r\x1b[B\x1b[B\r\r");
}

#[test]
fn other_text_is_one_literal_paste_byte_identical() {
    if skip() {
        return;
    }
    let text =
        "mine: \"quoted\" $(whoami) `id` $HOME; Enter C-c Escape 1 2\nsecond line #{pane_id} %1";
    let mut rig = Rig::start("other", pick_one(), serde_json::json!({}));
    assert!(rig.question().other);
    assert_eq!(rig.answer(&[], Some(text)), AnswerResult::Answered);
    let got = rig.received();
    println!("other: {}", got.escape_ascii());
    let mut want = b"\x1b[B\x1b[B\x1b[200~".to_vec();
    want.extend_from_slice(text.as_bytes());
    want.extend_from_slice(b"\x1b[201~\r");
    assert_eq!(got, want);
}

#[test]
fn multi_select_with_typed_text_goes_through_review() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("multi-other", colors(), serde_json::json!({}));
    assert_eq!(
        rig.answer(&["Green"], Some("teal, \"light\"")),
        AnswerResult::Answered
    );
    let got = rig.received();
    assert!(only_arrows_enter_and_pastes(&got), "{}", got.escape_ascii());
    assert!(
        got.ends_with(b"\x1b[201~\x1b[B\r\r"),
        "{}",
        got.escape_ascii()
    );
}

#[test]
fn hyperlinked_options_read_as_their_text_and_answer_the_same() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("links", pick_one(), serde_json::json!({"links": true}));
    // Non-vacuity: this tmux really keeps the hyperlinks in the styled capture.
    let raw = Command::new("tmux")
        .args([
            "-L",
            &rig.sock,
            "capture-pane",
            "-p",
            "-J",
            "-e",
            "-t",
            "obs-test-links",
        ])
        .output()
        .unwrap();
    let raw = String::from_utf8_lossy(&raw.stdout).into_owned();
    assert!(
        raw.contains("\u{1b}]8;;file:///tmp/Beta"),
        "{}",
        raw.escape_debug()
    );
    let q = rig.question().clone();
    let labels: Vec<&str> = q.options.iter().map(|o| o.label.as_str()).collect();
    assert_eq!(labels, ["Alpha", "Beta"]);
    assert_eq!(q.options[1].description.as_deref(), Some("second"));
    assert_eq!(rig.answer(&["Beta"], None), AnswerResult::Answered);
    assert_eq!(rig.received(), b"\x1b[B\r");
}

#[test]
fn starting_on_chat_about_this_only_moves_up() {
    if skip() {
        return;
    }
    // Rows: Alpha 0, Beta 1, Type something 2, Chat about this 3.
    let mut rig = Rig::start("chat", pick_one(), serde_json::json!({"cursor": 3}));
    assert_eq!(rig.answer(&["Alpha"], None), AnswerResult::Answered);
    let got = rig.received();
    println!("chat: {}", got.escape_ascii());
    assert_eq!(got, b"\x1b[A\x1b[A\x1b[A\r");
}

fn set2() -> serde_json::Value {
    serde_json::json!([
        {"header": "Q1", "question": "First?", "options": [{"label": "One"}, {"label": "Two"}]},
        {"header": "Q2", "question": "Second?", "options": [{"label": "X"}, {"label": "Y"}]}
    ])
}

/// Mixed: multi-select with typed text (its row reads "Next"), single-select with typed text,
/// then multi-select (its row reads "Submit").
fn set3() -> serde_json::Value {
    serde_json::json!([
        {"header": "Snacks", "question": "Which snacks?", "multiSelect": true,
         "options": [{"label": "Apple", "description": "sweet"}, {"label": "Nuts", "description": "salty"}]},
        {"header": "Pet", "question": "Which pet?",
         "options": [{"label": "Cat", "description": "quiet"}, {"label": "Dog", "description": "loud"}]},
        {"header": "Time", "question": "What time?", "multiSelect": true,
         "options": [{"label": "Morning"}, {"label": "Evening"}]}
    ])
}

/// Two tabs with the same header, question and options: only the highlight tells them apart.
fn same2() -> serde_json::Value {
    let q = serde_json::json!({"header": "Same", "question": "Pick one?",
        "options": [{"label": "Yes"}, {"label": "No"}]});
    serde_json::json!([q.clone(), q])
}

#[test]
fn two_identical_tabs_answered_end_to_end_and_a_stale_click_refused() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("same", same2(), serde_json::json!({}));
    let mut seen = 0;
    let tab1 = rig.question().clone();
    assert_eq!(tab1.open_tab, Some(0));
    assert_eq!(rig.answer(&["No"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\x1b[B\r");
    let tab2 = rig.reread().unwrap();
    assert_eq!((tab2.text.as_str(), tab2.open_tab), ("Pick one?", Some(1)));
    assert_ne!(tab2.fingerprint, tab1.fingerprint);
    // The card's old tab-1 click (e.g. tab 1 was answered at the terminal meanwhile) must not
    // fill tab 2.
    let r = rig.answer_with(&tab1.fingerprint, &["Yes"], None);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("changed")),
        "{r:?}"
    );
    assert_eq!(rig.received_since(&mut seen), b"");
    assert_eq!(rig.answer(&["Yes"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\r");
    let q = rig.reread().unwrap();
    assert_eq!(
        q.review.clone().unwrap(),
        [
            ("Pick one?".to_owned(), "No".to_owned()),
            ("Pick one?".into(), "Yes".into())
        ]
    );
    assert_eq!(rig.answer(&[], None), AnswerResult::Answered);
    assert!(rig.log().contains("answered: No; Yes"), "{}", rig.log());
}

#[test]
fn an_enter_that_does_not_move_on_is_not_tab_done() {
    if skip() {
        return;
    }
    // The terminal swallows the tab's Enter: the same (identical-looking) tab stays open, so
    // the step must end uncertain, never report the tab done.
    let mut rig = Rig::start("stall", same2(), serde_json::json!({"stall_enters": 1}));
    let r = rig.answer(&["Yes"], None);
    assert!(
        matches!(&r, AnswerResult::Uncertain { reason, .. } if reason.contains("expected change")),
        "{r:?}"
    );
    assert_eq!(rig.received(), b"\r", "one Enter, no retry");
    assert_eq!(rig.reread().unwrap().open_tab, Some(0));
}

#[test]
fn a_set_without_the_open_tab_highlight_is_refused_with_no_key() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("nohl", same2(), serde_json::json!({"no_highlight": true}));
    assert_eq!(rig.question().open_tab, None);
    let r = rig.answer(&["Yes"], None);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("which of the questions")),
        "{r:?}"
    );
    assert_eq!(rig.received(), b"");
}

#[test]
fn a_two_question_set_one_tab_per_click_then_submit_answers() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("set", set2(), serde_json::json!({}));
    let mut seen = 0;
    let q = rig.question().clone();
    assert_eq!(
        (q.tabs.clone(), q.text.as_str()),
        (vec!["Q1".to_owned(), "Q2".into()], "First?")
    );
    assert_eq!(rig.answer(&["Two"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\x1b[B\r");
    let q = rig.reread().expect("tab 2 on the card");
    assert_eq!(q.text, "Second?");
    assert_eq!(q.tabs_answered, [true, false]);
    assert_eq!(rig.answer(&["X"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\r");
    // Every tab filled, and still nothing submitted: the review waits for its own click.
    let q = rig.reread().expect("the review on the card");
    assert!(q.is_review() && !q.unanswered);
    assert_eq!(
        q.review.clone().unwrap(),
        [
            ("First?".to_owned(), "Two".to_owned()),
            ("Second?".into(), "X".into())
        ]
    );
    assert_eq!(rig.registry_status(), "waiting");
    assert!(
        !rig.log().contains("AskUserQuestion"),
        "nothing answered yet"
    );
    assert_eq!(rig.answer(&[], None), AnswerResult::Answered);
    assert_eq!(rig.received_since(&mut seen), b"\r");
    assert_eq!(rig.registry_status(), "busy");
    assert!(rig.log().contains("answered: Two; X"), "{}", rig.log());
}

#[test]
fn a_mixed_three_question_set_answered_end_to_end() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("set3", set3(), serde_json::json!({}));
    let mut seen = 0;
    assert!(rig.question().multi_select);
    assert_eq!(
        rig.answer(&["Nuts"], Some("crackers, \"salted\"")),
        AnswerResult::TabDone
    );
    let tab1 = rig.received_since(&mut seen);
    assert!(
        only_arrows_enter_and_pastes(&tab1),
        "{}",
        tab1.escape_ascii()
    );
    // ↓ Enter (Nuts) ↓ paste ↓ (Next) Enter.
    assert!(
        tab1.starts_with(b"\x1b[B\r\x1b[B\x1b[200~"),
        "{}",
        tab1.escape_ascii()
    );
    assert!(
        tab1.ends_with(b"\x1b[201~\x1b[B\r"),
        "{}",
        tab1.escape_ascii()
    );
    let q = rig.reread().unwrap();
    assert_eq!((q.text.as_str(), q.multi_select), ("Which pet?", false));
    assert_eq!(rig.answer(&[], Some("a fish")), AnswerResult::TabDone);
    let tab2 = rig.received_since(&mut seen);
    assert_eq!(tab2, b"\x1b[B\x1b[B\x1b[200~a fish\x1b[201~\r");
    let q = rig.reread().unwrap();
    assert_eq!(q.text, "What time?");
    assert_eq!(
        rig.answer(&["Evening", "Morning"], None),
        AnswerResult::TabDone
    );
    // Enter (Morning) ↓ Enter (Evening) ↓ ↓ (Submit) Enter → the review, not submitted.
    assert_eq!(rig.received_since(&mut seen), b"\r\x1b[B\r\x1b[B\x1b[B\r");
    let q = rig.reread().unwrap();
    assert_eq!(
        q.review.clone().unwrap(),
        [
            (
                "Which snacks?".to_owned(),
                "Nuts, \"crackers, \\\"salted\\\"\"".to_owned()
            ),
            ("Which pet?".into(), "a fish".into()),
            ("What time?".into(), "Morning, Evening".into()),
        ]
    );
    assert_eq!(rig.registry_status(), "waiting");
    assert_eq!(rig.answer(&[], None), AnswerResult::Answered);
    assert_eq!(rig.received_since(&mut seen), b"\r");
    assert!(
        rig.log().contains("answered: Nuts, \\\"crackers"),
        "{}",
        rig.log()
    );
}

#[test]
fn a_review_with_an_unanswered_question_is_refused_with_no_key() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("set-partial", set2(), serde_json::json!({}));
    let mut seen = 0;
    assert_eq!(rig.answer(&["One"], None), AnswerResult::TabDone);
    rig.received_since(&mut seen);
    // The human jumps to the review at the terminal, skipping Q2.
    let st = Command::new("tmux")
        .args([
            "-L",
            &rig.sock,
            "send-keys",
            "-t",
            "obs-test-set-partial",
            "Right",
        ])
        .status()
        .unwrap();
    assert!(st.success());
    std::thread::sleep(Duration::from_millis(400));
    rig.received_since(&mut seen);
    let q = rig.reread().unwrap();
    assert!(q.is_review() && q.unanswered, "{q:?}");
    let r = rig.answer(&[], None);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("unanswered")),
        "{r:?}"
    );
    assert_eq!(rig.received_since(&mut seen), b"");
    assert_eq!(rig.registry_status(), "waiting");
}

#[test]
fn the_same_set_asked_again_mid_tab_stops_before_the_next_key() {
    if skip() {
        return;
    }
    // F1. Key 3 is tab 2's ↓: then the agent asks the identical set again (the screen
    // looks exactly as predicted; only the registry stamp moved). The Enter must not go.
    let mut rig = Rig::start("reask", set2(), serde_json::json!({"reask_after": 3}));
    let mut seen = 0;
    assert_eq!(rig.answer(&["Two"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\x1b[B\r");
    rig.reread().unwrap();
    let r = rig.answer(&["Y"], None);
    assert!(
        matches!(&r, AnswerResult::Uncertain { reason, .. } if reason.contains("question changed")),
        "{r:?}"
    );
    assert_eq!(
        rig.received_since(&mut seen),
        b"\x1b[B",
        "nothing after the re-ask"
    );
    assert_eq!(rig.registry_status(), "waiting");
}

#[test]
fn the_same_set_asked_again_between_clicks_is_refused() {
    if skip() {
        return;
    }
    // Re-asked right after tab 1's Enter: the card's tab-2 click carries the old stamp.
    let mut rig = Rig::start("reask2", set2(), serde_json::json!({"reask_after": 2}));
    let mut seen = 0;
    assert_eq!(rig.answer(&["Two"], None), AnswerResult::TabDone);
    rig.received_since(&mut seen);
    let stale = rig.question().clone();
    let tab2_fp = {
        let q = rig.reread().unwrap();
        assert_ne!(q.fingerprint, stale.fingerprint);
        // What the card held before this read: tab 2 with the old stamp.
        q.fingerprint.replace("reg:1001", "reg:1000")
    };
    assert!(tab2_fp.ends_with("reg:1000"), "{tab2_fp}");
    let r = rig.answer_with(&tab2_fp, &["Y"], None);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("changed")),
        "{r:?}"
    );
    assert_eq!(rig.received_since(&mut seen), b"");
}

#[test]
fn a_tab_swapped_mid_sequence_stops_after_that_key() {
    if skip() {
        return;
    }
    // Per-tab re-check: tab 2's first key (↓) makes the agent show another question text with
    // the same labels; the Enter must not go.
    let mut rig = Rig::start("set-swap", set2(), serde_json::json!({"swap_after": 3}));
    let mut seen = 0;
    assert_eq!(rig.answer(&["Two"], None), AnswerResult::TabDone);
    rig.received_since(&mut seen);
    rig.reread().unwrap();
    let r = rig.answer(&["Y"], None);
    assert!(
        matches!(&r, AnswerResult::Uncertain { screen, .. } if screen.contains("A different question")),
        "{r:?}"
    );
    assert_eq!(rig.received_since(&mut seen), b"\x1b[B");
}

#[test]
fn a_question_answered_in_the_terminal_meanwhile_is_refused() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("stale", pick_one(), serde_json::json!({}));
    let fp = rig.question().fingerprint.clone();
    // The human answers it at the terminal first.
    let st = Command::new("tmux")
        .args([
            "-L",
            &rig.sock,
            "send-keys",
            "-t",
            "obs-test-stale",
            "Enter",
        ])
        .status()
        .unwrap();
    assert!(st.success());
    std::thread::sleep(Duration::from_millis(400));
    assert_eq!(rig.registry_status(), "busy");
    let r = rig.answer_with(&fp, &["Beta"], None);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("answered in the terminal")),
        "{r:?}"
    );
    assert_eq!(rig.received(), b"\r", "only the human's own Enter");
}

#[test]
fn a_replaced_question_is_refused_at_submit() {
    if skip() {
        return;
    }
    // One key from the human swaps in another question (same labels, still waiting).
    let mut rig = Rig::start("replaced", pick_one(), serde_json::json!({"swap_after": 1}));
    let fp = rig.question().fingerprint.clone();
    let st = Command::new("tmux")
        .args([
            "-L",
            &rig.sock,
            "send-keys",
            "-t",
            "obs-test-replaced",
            "Down",
        ])
        .status()
        .unwrap();
    assert!(st.success());
    std::thread::sleep(Duration::from_millis(400));
    let r = rig.answer_with(&fp, &["Beta"], None);
    assert!(
        matches!(&r, AnswerResult::Refused { reason } if reason.contains("changed")),
        "{r:?}"
    );
    assert_eq!(rig.received(), b"\x1b[B", "only the human's own key");
}

#[test]
fn a_question_swapped_mid_sequence_stops_after_that_key() {
    if skip() {
        return;
    }
    // The bridge's first key (↓ toward Beta) makes the agent show another question with the
    // same labels; the per-key re-check must stop before the Enter.
    let mut rig = Rig::start("swap", pick_one(), serde_json::json!({"swap_after": 1}));
    let r = rig.answer(&["Beta"], None);
    assert!(
        matches!(&r, AnswerResult::Uncertain { reason, screen } if reason.contains("changed") && screen.contains("A different question")),
        "{r:?}"
    );
    assert_eq!(rig.received(), b"\x1b[B", "nothing after the swap");
    assert_eq!(
        rig.registry_status(),
        "waiting",
        "the new question stays open"
    );
}

/// A person answering in the terminal: a 2-question set whose first question is long
/// and multi-line, so Claude Code 2.1.337 draws it with a dim `│` gutter, in the picker and in
/// the review. The last tab's Enter used to end "uncertain" (the review did not parse) and no
/// "Submit answers" card showed. Now: each tab is done, the review is a card, and its Submit
/// is one Enter. Exact bytes at every step.
#[test]
fn a_set_with_a_long_question_reaches_its_review_card_and_submits() {
    if skip() {
        return;
    }
    let long = "Tile badge on each list row: should it show just a dot, or a dot with a count?\n\
                (The old version had no badge here.)";
    let set = serde_json::json!([
        {"header": "Badge", "question": long, "bar": true,
         "options": [{"label": "Dot + count"}, {"label": "Dot only"}]},
        {"header": "Detail", "question": "Same badge on the detail tabs?",
         "options": [{"label": "Yes, both places"}, {"label": "List only"}]}
    ]);
    let mut rig = Rig::start("bar", set, serde_json::json!({}));
    let mut seen = 0;
    let q = rig.question().clone();
    assert_eq!(q.text, long, "the card's text has no gutter");
    assert_eq!(rig.answer(&["Dot only"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\x1b[B\r");
    let q = rig.reread().expect("tab 2 on the card");
    assert_eq!(q.text, "Same badge on the detail tabs?");
    // The step that failed: the last tab's Enter moves to the review with the bar entry.
    assert_eq!(
        rig.answer(&["Yes, both places"], None),
        AnswerResult::TabDone
    );
    assert_eq!(rig.received_since(&mut seen), b"\r");
    let q = rig.reread().expect("the review on the card");
    assert!(q.is_review() && !q.unanswered);
    assert_eq!(
        q.review.clone().unwrap(),
        [
            (long.to_owned(), "Dot only".to_owned()),
            (
                "Same badge on the detail tabs?".into(),
                "Yes, both places".into()
            )
        ]
    );
    assert!(
        !rig.log().contains("AskUserQuestion"),
        "nothing submitted yet"
    );
    assert_eq!(rig.answer(&[], None), AnswerResult::Answered);
    assert_eq!(
        rig.received_since(&mut seen),
        b"\r",
        "Submit: one Enter only"
    );
    assert_eq!(rig.received(), b"\x1b[B\r\r\r", "every byte, in order");
    assert_eq!(rig.registry_status(), "busy");
}

/// Claude Code 2.1.354's picker (the "Ask" shape), end to end.
fn ask() -> serde_json::Value {
    serde_json::json!({"ask": true})
}

#[test]
fn ask_shape_lone_questions_answered_end_to_end() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("ask-single", pick_one(), ask());
    assert_eq!(rig.question().options.len(), 2);
    assert_eq!(rig.answer(&["Beta"], None), AnswerResult::Answered);
    assert_eq!(rig.received(), b"\x1b[B\r");
    assert!(rig.log().contains("answered: Beta"), "{}", rig.log());

    let mut rig = Rig::start("ask-other", pick_one(), ask());
    assert_eq!(
        rig.answer(&[], Some("mine: $HOME\nline two")),
        AnswerResult::Answered
    );
    assert_eq!(
        rig.received(),
        b"\x1b[B\x1b[B\x1b[200~mine: $HOME\nline two\x1b[201~\r"
    );
}

#[test]
fn ask_shape_lone_multi_select_submits_at_once_and_is_answered() {
    if skip() {
        return;
    }
    let mut rig = Rig::start("ask-multi", colors(), ask());
    assert!(rig.question().multi_select);
    assert_eq!(
        rig.answer(&["Blue", "Red"], Some("teal")),
        AnswerResult::Answered
    );
    // Enter (Red) ↓ ↓ Enter (Blue) ↓ paste ↓ (Submit) Enter; no second Enter: no review.
    assert_eq!(
        rig.received(),
        b"\r\x1b[B\x1b[B\r\x1b[B\x1b[200~teal\x1b[201~\x1b[B\r"
    );
    assert!(
        rig.log().contains("answered: Red, Blue, teal"),
        "{}",
        rig.log()
    );
}

#[test]
fn ask_shape_set_with_equal_headers_answered_end_to_end() {
    if skip() {
        return;
    }
    // Two identical questions (same header, text and options), then a multi-select tab.
    let mut qs = same2();
    qs.as_array_mut()
        .unwrap()
        .push(colors().as_array().unwrap()[0].clone());
    let mut rig = Rig::start("ask-set", qs, ask());
    let mut seen = 0;
    let tab1 = rig.question().clone();
    assert_eq!(tab1.open_tab, Some(0));
    assert_eq!(rig.answer(&["No"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\x1b[B\r");
    assert_eq!(rig.reread().unwrap().open_tab, Some(1));
    // A stale click for tab 1 must not fill its twin.
    let r = rig.answer_with(&tab1.fingerprint, &["Yes"], None);
    assert!(matches!(&r, AnswerResult::Refused { .. }), "{r:?}");
    assert_eq!(rig.received_since(&mut seen), b"");
    assert_eq!(rig.answer(&["Yes"], None), AnswerResult::TabDone);
    assert_eq!(rig.received_since(&mut seen), b"\r");
    assert!(rig.reread().unwrap().multi_select);
    assert_eq!(rig.answer(&["Green"], None), AnswerResult::TabDone);
    // ↓ Enter (Green) ↓ ↓ ↓ ("Next", though it is the last tab) Enter → the review.
    assert_eq!(
        rig.received_since(&mut seen),
        b"\x1b[B\r\x1b[B\x1b[B\x1b[B\r"
    );
    let q = rig.reread().unwrap();
    let h = &tab1.tabs[0];
    assert_eq!(
        q.review.clone().unwrap(),
        [
            (h.clone(), "No".to_owned()),
            (h.clone(), "Yes".into()),
            ("Colors".into(), "Green".into())
        ]
    );
    assert_eq!(rig.registry_status(), "waiting");
    assert_eq!(rig.answer(&[], None), AnswerResult::Answered);
    assert_eq!(rig.received_since(&mut seen), b"\r");
    assert!(
        rig.log().contains("answered: No; Yes; Green"),
        "{}",
        rig.log()
    );
}
