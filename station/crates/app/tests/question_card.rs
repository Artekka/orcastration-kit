//! The question card: what it shows, that nothing is sent until Submit, and what a
//! result does. Requests go to an in-memory pipe (`LiveSource::attach_input`); no bridge, no
//! tmux, no agent.

use std::io::{Cursor, Write};
use std::sync::{Arc, Mutex};

use egui::{Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::bridge::{Launch, LiveSource, Repaint, pump};
use observatory_app::live::{Seats, utc_offset};
use observatory_app::question_card::{ANSWERED_NOTE, SET_NOTE, UNCERTAIN_NOTE};
use observatory_app::{Clock, ObservatoryApp};
use observatory_core::question::{AnswerResult, PREVIEW_LAYOUT_NOTE, QOption, Question};
use observatory_core::session::SessionMeta;
use observatory_core::wire::{PROTOCOL, Request};
use observatory_core::{Frame, Liveness, Session};

/// 2026-11-23 18:00:00 UTC.
const NOW: i64 = 1_795_456_800;
const PROJECT: &str = "my-app";

fn question(multi: bool) -> Question {
    Question {
        tabs: vec!["One".into()],
        text: "Pick one".into(),
        multi_select: multi,
        options: vec![
            QOption {
                label: "Alpha".into(),
                description: Some("first option".into()),
            },
            QOption {
                label: "Beta".into(),
                description: Some("second option".into()),
            },
        ],
        other: true,
        preview_layout: false,
        preview: None,
        fingerprint: "fp-1".into(),
    }
}

fn session(q: Option<Question>) -> Session {
    let mut s = Session::new("-home-u-proj", "sid-ada");
    s.meta = SessionMeta {
        session_id: "sid-ada".into(),
        slug: "-home-u-proj".into(),
        agent_name: Some("Ada".into()),
        first_activity_ms: Some((NOW - 60) * 1000),
        last_activity_ms: Some((NOW - 60) * 1000),
        ..Default::default()
    };
    s.status.liveness = if q.is_some() {
        Liveness::NeedsYou
    } else {
        Liveness::Running
    };
    s.status.tmux = true;
    s.status.question = q.map(Box::new);
    s
}

fn full(s: &Session) -> String {
    Frame::Session {
        project: PROJECT.into(),
        session: Box::new(s.clone()),
    }
    .to_line()
}

fn hello() -> String {
    Frame::Hello {
        protocol: PROTOCOL,
        distro: None,
        note: None,
        seats: Vec::new(),
    }
    .to_line()
}

#[derive(Clone, Default)]
struct Sink(Arc<Mutex<Vec<u8>>>);

impl Write for Sink {
    fn write(&mut self, b: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(b);
        Ok(b.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Sink {
    fn requests(&self) -> Vec<Request> {
        String::from_utf8(self.0.lock().unwrap().clone())
            .unwrap()
            .lines()
            .map(|l| Request::from_line(l).unwrap())
            .collect()
    }
}

fn noop() -> Repaint {
    Arc::new(|| {})
}

fn feed(src: &LiveSource, lines: &[String]) {
    let epoch = src.shared.lock().unwrap().epoch;
    pump(
        Cursor::new(lines.join("\n") + "\n"),
        &src.shared,
        &noop(),
        epoch,
    );
}

fn harness_with(q: Option<Question>) -> (Harness<'static, ObservatoryApp>, Sink) {
    let src = LiveSource::idle(Launch::for_platform(None), noop());
    feed(&src, &[hello(), full(&session(q))]);
    let sink = Sink::default();
    src.attach_input(sink.clone());
    let app = ObservatoryApp::live(src, Seats::parse(""), utc_offset, Clock::Fixed(NOW));
    let mut h = Harness::builder()
        .with_size(vec2(900.0, 640.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    (h, sink)
}

fn src<'a>(h: &'a Harness<'static, ObservatoryApp>) -> &'a LiveSource {
    &h.state().live.as_ref().unwrap().source
}

fn shows(h: &Harness<'static, ObservatoryApp>, text: &str) -> bool {
    h.query_by_label_contains(text).is_some()
}

#[test]
fn the_card_takes_the_prompt_box_place_and_shows_the_question() {
    let (h, _) = harness_with(Some(question(false)));
    assert!(shows(&h, "Ada is asking"));
    assert!(shows(&h, "Pick one"));
    for t in [
        "Alpha",
        "Beta",
        "first option",
        "second option",
        "Type something",
    ] {
        assert!(shows(&h, t), "{t}");
    }
    assert!(h.query_by_label("Send to Ada").is_none(), "no prompt box");
    assert!(shows(&h, "Nothing is chosen yet."), "why Submit is off");
}

#[test]
fn nothing_is_sent_until_submit_then_exactly_one_answer() {
    let (mut h, sink) = harness_with(Some(question(false)));
    // Submit while incomplete: nothing.
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    h.get_by_label("Beta").click();
    h.run();
    h.get_by_label("Alpha").click();
    h.run();
    h.get_by_label("Beta").click();
    h.run();
    assert!(sink.requests().is_empty(), "choosing sends nothing");
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    let reqs = sink.requests();
    assert_eq!(reqs.len(), 1, "{reqs:?}");
    let Request::Answer {
        id,
        session_id,
        answer,
    } = &reqs[0]
    else {
        panic!("{reqs:?}")
    };
    assert_eq!(session_id, "sid-ada");
    assert_eq!(answer.picks, ["Beta"]);
    assert_eq!(answer.other, None);
    assert_eq!(answer.fingerprint, "fp-1");
    // A second click while in flight, and after the result: still one request (no retries).
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    feed(
        src(&h),
        &[Frame::AnswerResult {
            id: *id,
            result: AnswerResult::Answered,
        }
        .to_line()],
    );
    h.run();
    h.run();
    assert!(shows(&h, ANSWERED_NOTE));
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    assert_eq!(sink.requests().len(), 1);
}

#[test]
fn typed_text_goes_as_typed() {
    let (mut h, sink) = harness_with(Some(question(false)));
    h.get_by_label("Type something").click();
    h.run();
    h.get_by_role(egui::accesskit::Role::MultilineTextInput)
        .focus();
    h.run();
    h.get_by_role(egui::accesskit::Role::MultilineTextInput)
        .type_text("my $HOME \"own\"");
    h.run();
    assert!(sink.requests().is_empty());
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    let reqs = sink.requests();
    let [Request::Answer { answer, .. }] = reqs.as_slice() else {
        panic!("{reqs:?}")
    };
    assert_eq!(answer.other.as_deref(), Some("my $HOME \"own\""));
    assert!(answer.picks.is_empty());
}

#[test]
fn multi_select_sends_every_checked_option() {
    let (mut h, sink) = harness_with(Some(question(true)));
    h.get_by_label("Alpha").click();
    h.run();
    h.get_by_label("Beta").click();
    h.run();
    h.get_by_label("Alpha").click(); // unchecked again
    h.run();
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    let reqs = sink.requests();
    let [Request::Answer { answer, .. }] = reqs.as_slice() else {
        panic!("{reqs:?}")
    };
    assert_eq!(answer.picks, ["Beta"]);
}

#[test]
fn a_set_of_questions_is_read_only() {
    let mut q = question(false);
    q.tabs = vec!["Q1".into(), "Q2".into()];
    let (mut h, sink) = harness_with(Some(q));
    assert!(shows(&h, SET_NOTE));
    assert!(shows(&h, "Q1 · Q2"));
    assert!(h.query_by_label("Submit answer to Ada").is_none());
    h.get_by_label("Beta").click();
    h.run();
    assert!(sink.requests().is_empty());
}

#[test]
fn preview_layout_shows_the_focused_preview_and_says_the_rest_is_hidden() {
    let mut q = question(false);
    q.preview_layout = true;
    q.other = false;
    q.options.iter_mut().for_each(|o| o.description = None);
    q.preview = Some(("Beta".into(), "BETA PREVIEW\nline two".into()));
    let (h, _) = harness_with(Some(q));
    assert!(shows(&h, "Preview of Beta:"));
    assert!(shows(&h, "BETA PREVIEW"));
    assert!(shows(&h, PREVIEW_LAYOUT_NOTE));
    assert!(!shows(&h, "Type something"));
}

#[test]
fn an_uncertain_result_shows_what_the_terminal_showed() {
    let (mut h, sink) = harness_with(Some(question(false)));
    h.get_by_label("Alpha").click();
    h.run();
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    let id = match &sink.requests()[0] {
        Request::Answer { id, .. } => *id,
        r => panic!("{r:?}"),
    };
    feed(
        src(&h),
        &[Frame::AnswerResult {
            id,
            result: AnswerResult::Uncertain {
                reason: "stopped".into(),
                screen: "A different question?".into(),
            },
        }
        .to_line()],
    );
    h.run();
    h.run();
    assert!(shows(&h, UNCERTAIN_NOTE));
    assert!(shows(&h, "A different question?"));
}

#[test]
fn a_waiting_agent_without_a_readable_question_keeps_the_terminal_notice() {
    let mut s = session(None);
    s.status.liveness = Liveness::NeedsYou;
    let src = LiveSource::idle(Launch::for_platform(None), noop());
    feed(&src, &[hello(), full(&s)]);
    src.attach_input(Sink::default());
    let app = ObservatoryApp::live(src, Seats::parse(""), utc_offset, Clock::Fixed(NOW));
    let mut h = Harness::builder()
        .with_size(vec2(900.0, 640.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    assert!(shows(&h, "is waiting for you in its terminal"));
    assert!(h.query_by_label("Submit answer to Ada").is_none());
}
