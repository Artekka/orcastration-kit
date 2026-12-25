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
use observatory_app::question_card::{
    ANSWERED_NOTE, REVIEW_HEADING, SET_NOTE, TAB_DONE_NOTE, UNCERTAIN_NOTE,
};
use observatory_app::update::{self, UpdateState};
use observatory_app::{Clock, ObservatoryApp};
use observatory_core::question::{
    AnswerResult, OPEN_TAB_UNKNOWN, PREVIEW_LAYOUT_NOTE, QOption, Question, UNANSWERED_REASON,
};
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
        tabs_answered: Vec::new(),
        open_tab: None,
        review: None,
        unanswered: false,
    }
}

/// Open tab `open` of a two-question set; `answered` = tabs already `☒`.
fn set_tab(text: &str, fp: &str, answered: [bool; 2], open: Option<usize>) -> Question {
    let mut q = question(false);
    q.tabs = vec!["Q1".into(), "Q2".into()];
    q.tabs_answered = answered.to_vec();
    q.open_tab = open;
    q.text = text.into();
    q.fingerprint = fp.into();
    q
}

fn set_review(unanswered: bool) -> Question {
    let mut q = set_tab(
        "Review your answers",
        "fp-review",
        [true, !unanswered],
        None,
    );
    q.options.clear();
    q.other = false;
    let mut entries = vec![("First?".to_owned(), "Beta".to_owned())];
    if !unanswered {
        entries.push(("Second?".into(), "Alpha".into()));
    }
    q.review = Some(entries);
    q.unanswered = unanswered;
    q
}

fn answer_id(r: &Request) -> u64 {
    match r {
        Request::Answer { id, .. } => *id,
        r => panic!("{r:?}"),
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
fn a_set_is_answered_one_tab_per_next_click_then_one_submit_answers() {
    let (mut h, sink) = harness_with(Some(set_tab("Same?", "fp-t1", [false, false], Some(0))));
    assert!(shows(&h, SET_NOTE));
    assert!(shows(&h, "Q1 · Q2"));
    assert!(h.query_by_label("Submit answer to Ada").is_none());
    assert!(h.query_by_label("Submit answers to Ada").is_none());
    h.get_by_label("Beta").click();
    h.run();
    assert!(sink.requests().is_empty(), "choosing sends nothing");
    h.get_by_label("Next question for Ada").click();
    h.run();
    let reqs = sink.requests();
    let [Request::Answer { id, answer, .. }] = reqs.as_slice() else {
        panic!("{reqs:?}")
    };
    assert_eq!(
        (answer.fingerprint.as_str(), &answer.picks[..]),
        ("fp-t1", &["Beta".to_owned()][..])
    );
    let id = *id;
    feed(
        src(&h),
        &[Frame::AnswerResult {
            id,
            result: AnswerResult::TabDone,
        }
        .to_line()],
    );
    h.run();
    h.run();
    assert!(shows(&h, TAB_DONE_NOTE));
    // The same tab can't be sent twice while the screen catches up.
    h.get_by_label("Next question for Ada").click();
    h.run();
    assert_eq!(sink.requests().len(), 1);
    // The bridge reads the next tab off the screen: the same question text and options, but
    // another open tab, so another question: a fresh choice, and Next is on again once chosen.
    feed(
        src(&h),
        &[full(&session(Some(set_tab(
            "Same?",
            "fp-t2",
            [true, false],
            Some(1),
        ))))],
    );
    h.run();
    h.run();
    assert!(
        shows(&h, "Nothing is chosen yet."),
        "tab 1's choice is not kept"
    );
    assert!(shows(&h, "✓ Q1 · Q2"));
    h.get_by_label("Alpha").click();
    h.run();
    h.get_by_label("Next question for Ada").click();
    h.run();
    let reqs = sink.requests();
    assert_eq!(reqs.len(), 2, "{reqs:?}");
    let Request::Answer { answer, .. } = &reqs[1] else {
        panic!("{reqs:?}")
    };
    assert_eq!(
        (answer.fingerprint.as_str(), &answer.picks[..]),
        ("fp-t2", &["Alpha".to_owned()][..])
    );
    feed(
        src(&h),
        &[
            Frame::AnswerResult {
                id: answer_id(&reqs[1]),
                result: AnswerResult::TabDone,
            }
            .to_line(),
            full(&session(Some(set_review(false)))),
        ],
    );
    h.run();
    h.run();
    // The review: what the agent's screen shows, and only now the final button.
    assert!(shows(&h, REVIEW_HEADING));
    for t in ["First?", "→ Beta", "Second?", "→ Alpha"] {
        assert!(shows(&h, t), "{t}");
    }
    assert!(h.query_by_label("Next question for Ada").is_none());
    assert_eq!(
        sink.requests().len(),
        2,
        "nothing sent by showing the review"
    );
    h.get_by_label("Submit answers to Ada").click();
    h.run();
    let reqs = sink.requests();
    assert_eq!(reqs.len(), 3, "{reqs:?}");
    let Request::Answer { answer, .. } = &reqs[2] else {
        panic!("{reqs:?}")
    };
    assert_eq!(answer.fingerprint, "fp-review");
    assert!(answer.picks.is_empty() && answer.other.is_none());
}

#[test]
fn a_review_with_equal_headers_shows_every_answer_in_order() {
    // Claude Code 2.1.354's review names each question by its tab header; two can be equal.
    let mut q = set_review(false);
    q.tabs = vec!["Same".into(), "Same".into()];
    q.review = Some(vec![
        ("Same".into(), "Red".into()),
        ("Same".into(), "Blue".into()),
    ]);
    let (h, _sink) = harness_with(Some(q));
    assert_eq!(h.query_all_by_label("Same").count(), 2);
    let (red, blue) = (h.get_by_label("→ Red"), h.get_by_label("→ Blue"));
    assert!(red.rect().bottom() <= blue.rect().top());
}

#[test]
fn a_review_with_an_unanswered_question_cannot_be_submitted() {
    let (mut h, sink) = harness_with(Some(set_review(true)));
    assert!(shows(&h, REVIEW_HEADING));
    assert!(shows(&h, UNANSWERED_REASON));
    h.get_by_label("Submit answers to Ada").click();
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

#[test]
fn a_set_tab_whose_open_tab_is_unknown_cannot_be_sent() {
    let (mut h, sink) = harness_with(Some(set_tab("Same?", "fp-t1", [false, false], None)));
    h.get_by_label("Beta").click();
    h.run();
    assert!(shows(&h, OPEN_TAB_UNKNOWN));
    h.get_by_label("Next question for Ada").click();
    h.run();
    assert!(sink.requests().is_empty());
}

/// Make the app outdated (VERSION.txt names another build) with a restart command, so the
/// "Restart now" button shows unless something is unsent.
fn outdated(h: &mut Harness<'static, ObservatoryApp>, tag: &str) {
    let d = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("update-{tag}"));
    std::fs::create_dir_all(&d).unwrap();
    std::fs::write(
        d.join(update::VERSION_FILE),
        "observatory 0.0.1 (9f8e7d6)\n",
    )
    .unwrap();
    h.state_mut().update = UpdateState::new(Some("1a2b3c4"), Some(&d), Some(Box::new(|| Ok(()))));
    h.run();
}

fn restart_shown(h: &Harness<'static, ObservatoryApp>) -> bool {
    h.query_by_label(update::RESTART).is_some()
}

/// Type "Other" text into the card (not submitted).
fn type_other(h: &mut Harness<'static, ObservatoryApp>, text: &str) {
    h.get_by_label("Type something").click();
    h.run();
    h.get_by_role(egui::accesskit::Role::MultilineTextInput)
        .focus();
    h.run();
    h.get_by_role(egui::accesskit::Role::MultilineTextInput)
        .type_text(text);
    h.run();
}

#[test]
fn typed_other_text_hides_restart_now() {
    let (mut h, sink) = harness_with(Some(question(false)));
    outdated(&mut h, "q-typed");
    assert!(restart_shown(&h), "non-vacuity: nothing typed yet");
    type_other(&mut h, "my own");
    assert!(h.state().has_unsent());
    assert!(!restart_shown(&h), "a typed Other answer would be lost");
    assert!(shows(&h, update::HAS_DRAFT));
    assert!(sink.requests().is_empty());
}

#[test]
fn a_sent_other_answer_no_longer_counts_as_unsent() {
    let (mut h, sink) = harness_with(Some(question(false)));
    outdated(&mut h, "q-sent");
    type_other(&mut h, "my own");
    assert!(!restart_shown(&h), "non-vacuity: typed and not sent");
    h.get_by_label("Submit answer to Ada").click();
    h.run();
    assert_eq!(sink.requests().len(), 1, "the answer was sent");
    // The terminal still shows the question (it has not caught up): sent is sent.
    assert!(!h.state().has_unsent());
    assert!(restart_shown(&h));
    // The question goes; the draft stays in the card's memory and still does not count.
    feed(src(&h), &[full(&session(None))]);
    h.run();
    assert!(!h.state().has_unsent());
    assert!(restart_shown(&h));
}
