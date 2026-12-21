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

#[test]
fn a_two_question_set_is_shown_but_refused_with_no_key() {
    if skip() {
        return;
    }
    let qs = serde_json::json!([
        {"header": "Q1", "question": "First?", "options": [{"label": "One"}, {"label": "Two"}]},
        {"header": "Q2", "question": "Second?", "options": [{"label": "X"}, {"label": "Y"}]}
    ]);
    let mut rig = Rig::start("set", qs, serde_json::json!({}));
    let q = rig.question().clone();
    assert_eq!(q.tabs, ["Q1", "Q2"]);
    assert!(q.is_set());
    let r = rig.answer(&["One"], None);
    assert!(matches!(r, AnswerResult::Refused { .. }), "{r:?}");
    assert_eq!(rig.received(), b"");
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
