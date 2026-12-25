//! The Relaunch row and its confirm box: when it shows, what the box names, that
//! Cancel / Esc send nothing, and that a request goes out ONLY after the click AND the confirm.
//! Requests go to an in-memory pipe (`LiveSource::attach_input`); no bridge, no tmux, no agent.

use std::io::{Cursor, Write};
use std::sync::{Arc, Mutex};

use egui::{Key, Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::bridge::{Launch, LiveSource, Repaint, pump};
use observatory_app::live::{Seats, utc_offset};
use observatory_app::relaunch::{LOST_NOTE, RELAUNCHING_NOTE};
use observatory_app::{Clock, ObservatoryApp};
use observatory_core::relaunch::{RELAUNCH_HOLD_SECS, Record};
use observatory_core::session::SessionMeta;
use observatory_core::wire::{PROTOCOL, RelaunchResult, Request};
use observatory_core::{Frame, Liveness, Session};

/// 2026-11-23 18:00:00 UTC.
const NOW: i64 = 1_795_456_800;
const PROJECT: &str = "my-app";
/// Invented conversation ids.
const ADA_ID: &str = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d";
const CY_ID: &str = "1b2c3d4e-5f6a-4b7c-8d9e-0f1a2b3c4d5e";

fn record(id: &str, name: &str, tmux: Option<&str>) -> Record {
    Record {
        session_id: id.into(),
        name: name.into(),
        model: Some("opus[1m]".into()),
        permission_mode: Some("auto".into()),
        remote_control: None,
        cwd: "/home/user/my-app".into(),
        tmux_session: tmux.map(str::to_owned),
    }
}

fn session(id: &str, agent: &str, live: Liveness, rec: Option<Record>) -> Session {
    let mut s = Session::new("-home-u-proj", id);
    s.meta = SessionMeta {
        session_id: id.into(),
        slug: "-home-u-proj".into(),
        agent_name: Some(agent.into()),
        model: Some("claude-opus-5-5".into()),
        first_activity_ms: Some((NOW - 600) * 1000),
        last_activity_ms: Some((NOW - 600) * 1000),
        ..Default::default()
    };
    s.status.liveness = live;
    s.status.relaunch = rec.map(Box::new);
    s
}

fn full_in(project: &str, s: &Session) -> String {
    Frame::Session {
        project: project.into(),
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

/// Ada: gone, recorded in tmux. Bob: gone, never recorded. Cy: gone, recorded outside tmux.
/// Dee: running.
fn scenario() -> Vec<String> {
    vec![
        hello(),
        full_in(
            PROJECT,
            &session(
                ADA_ID,
                "Ada",
                Liveness::Gone,
                Some(record(ADA_ID, "Ada", Some("my-app"))),
            ),
        ),
        full_in(PROJECT, &session("sid-bob", "Bob", Liveness::Gone, None)),
        full_in(
            PROJECT,
            &session(CY_ID, "Cy", Liveness::Gone, Some(record(CY_ID, "Cy", None))),
        ),
        full_in(PROJECT, &session("sid-dee", "Dee", Liveness::Running, None)),
    ]
}

type H = Harness<'static, ObservatoryApp>;

fn live_harness(lines: &[String]) -> (H, Sink) {
    let src = LiveSource::idle(Launch::for_platform(None), noop());
    feed(&src, lines);
    let sink = Sink::default();
    src.attach_input(sink.clone());
    let app = ObservatoryApp::live(src, Seats::parse(""), utc_offset, Clock::Fixed(NOW));
    let mut h = Harness::builder()
        .with_size(vec2(1000.0, 700.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    (h, sink)
}

fn src(h: &H) -> &LiveSource {
    &h.state().live.as_ref().unwrap().source
}

fn select(h: &mut H, name: &str) {
    h.get_by_label_contains(&format!("{name}, sibling")).click();
    h.run();
}

fn has_label(h: &H, text: &str) -> bool {
    h.query_by_label(text).is_some()
}

#[test]
fn a_gone_recorded_agent_offers_relaunch_and_the_box_names_everything() {
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    let project_labels = h.query_all_by_label(PROJECT).count();
    h.get_by_label("Relaunch Ada").click();
    h.run();
    assert!(has_label(&h, "Relaunch Ada?"), "the confirm box is open");
    assert_eq!(
        h.query_all_by_label(PROJECT).count(),
        project_labels + 1,
        "box names the project"
    );
    for want in ["opus[1m]", "auto", "/home/user/my-app"] {
        assert!(h.query_by_label(want).is_some(), "box names {want}");
    }
    h.get_by_label_contains("my-app — a new window \"Ada\", in the background");
    h.get_by_label_contains(&format!(
        "claude --resume {ADA_ID} --name Ada --model opus[1m]"
    ));
    assert!(sink.requests().is_empty(), "the click alone sends nothing");
}

#[test]
fn cancel_and_escape_send_nothing() {
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    h.get_by_label("Relaunch Ada").click();
    h.run();
    h.get_by_label("Cancel").click();
    h.run();
    assert!(!has_label(&h, "Relaunch Ada?"), "closed");
    assert!(h.state().relaunch.asking.is_none());
    h.get_by_label("Relaunch Ada").click();
    h.run();
    h.key_press(Key::Escape);
    h.run();
    assert!(h.state().relaunch.asking.is_none(), "Esc closes it");
    for _ in 0..5 {
        h.run();
    }
    assert!(sink.requests().is_empty());
}

#[test]
fn confirm_sends_exactly_one_relaunch_and_shows_the_answer() {
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    h.get_by_label("Relaunch Ada").click();
    h.run();
    h.get_by_label("Relaunch").click();
    h.run();
    assert_eq!(
        sink.requests(),
        [Request::Relaunch {
            id: 1,
            session_id: ADA_ID.into()
        }]
    );
    assert!(has_label(&h, RELAUNCHING_NOTE));
    // While it waits, the button does nothing.
    h.get_by_label("Relaunch Ada").click();
    h.run();
    assert!(h.state().relaunch.asking.is_none());
    feed(
        src(&h),
        &[Frame::RelaunchResult {
            id: 1,
            result: RelaunchResult::Refused {
                reason: "The tmux session my-app doesn't exist.".into(),
            },
        }
        .to_line()],
    );
    h.run();
    assert!(has_label(
        &h,
        "Not relaunched: The tmux session my-app doesn't exist."
    ));
    // A refusal never retries on its own.
    for _ in 0..5 {
        h.run();
    }
    assert_eq!(sink.requests().len(), 1);
    // A second click + confirm is a second request; its answer says launched.
    h.get_by_label("Relaunch Ada").click();
    h.run();
    h.get_by_label("Relaunch").click();
    h.run();
    assert_eq!(sink.requests().len(), 2);
    feed(
        src(&h),
        &[Frame::RelaunchResult {
            id: 2,
            result: RelaunchResult::Launched {
                command: "tmux …".into(),
            },
        }
        .to_line()],
    );
    h.run();
    h.get_by_label_contains("Relaunched in a new tmux window named Ada");
}

/// Click + confirm Ada, then the bridge answers Launched.
fn launch_ada(h: &mut H, sink: &Sink) {
    let n = sink.requests().len() as u64;
    h.get_by_label("Relaunch Ada").click();
    h.run();
    h.get_by_label("Relaunch").click();
    h.run();
    assert_eq!(sink.requests().len() as u64, n + 1);
    feed(
        src(h),
        &[Frame::RelaunchResult {
            id: n + 1,
            result: RelaunchResult::Launched {
                command: "tmux …".into(),
            },
        }
        .to_line()],
    );
    h.run();
}

fn set_now(h: &mut H, t: i64) {
    h.state_mut().clock = Clock::Fixed(t);
    h.run();
}

/// After a Launched answer the agent still shows as gone while its new
/// `claude` starts. Relaunch stays off until it shows as running, or the hold runs out.
#[test]
fn after_launched_relaunch_stays_off_until_the_hold_runs_out() {
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    launch_ada(&mut h, &sink);
    h.get_by_label_contains("Relaunch stays off until then");
    let hold = RELAUNCH_HOLD_SECS as i64;
    for t in [NOW, NOW + 1, NOW + hold - 1] {
        set_now(&mut h, t);
        h.get_by_label("Relaunch Ada").click();
        h.run();
        assert!(h.state().relaunch.asking.is_none(), "off at +{}s", t - NOW);
    }
    assert_eq!(sink.requests().len(), 1, "no second request");
    // The hold ran out with no sign of Ada: on again, with a note.
    set_now(&mut h, NOW + hold);
    h.get_by_label_contains("Ada hasn't shown as running after");
    h.get_by_label("Relaunch Ada").click();
    h.run();
    assert!(h.state().relaunch.asking.is_some(), "on again");
}

/// The other end of the hold: Ada shows as running (button gone), then gone again; Relaunch is
/// on at once, without waiting out the hold.
#[test]
fn after_launched_the_agent_showing_running_ends_the_hold() {
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    launch_ada(&mut h, &sink);
    assert!(h.state().relaunch.is_starting("Ada"));
    let ada = |l| {
        full_in(
            PROJECT,
            &session(
                ADA_ID,
                "Ada",
                l,
                Some(record(ADA_ID, "Ada", Some("my-app"))),
            ),
        )
    };
    feed(src(&h), &[ada(Liveness::Running)]);
    h.run();
    assert!(
        h.query_by_label("Relaunch Ada").is_none(),
        "running: no button"
    );
    assert!(!h.state().relaunch.is_starting("Ada"), "hold ended");
    feed(src(&h), &[ada(Liveness::Gone)]);
    h.run();
    h.get_by_label("Relaunch Ada").click();
    h.run();
    assert!(
        h.state().relaunch.asking.is_some(),
        "on at once (clock unchanged)"
    );
}

#[test]
fn off_reasons_and_no_button_for_running_agents() {
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Bob");
    h.get_by_label_contains("Observatory never saw Bob running");
    h.get_by_label("Relaunch Bob").click();
    h.run();
    assert!(h.state().relaunch.asking.is_none(), "disabled");
    select(&mut h, "Cy");
    h.get_by_label("Cy wasn't running in tmux, so it can't be relaunched from here.");
    h.get_by_label("Relaunch Cy").click();
    h.run();
    assert!(h.state().relaunch.asking.is_none(), "disabled");
    select(&mut h, "Dee");
    assert!(
        h.query_by_label("Relaunch Dee").is_none(),
        "a running agent has no Relaunch"
    );
    assert!(sink.requests().is_empty());
}

#[test]
fn a_running_agent_of_the_same_name_in_any_project_refuses_at_click_and_at_confirm() {
    // At click: another project's Ada is running.
    let mut lines = scenario();
    lines.push(full_in(
        "other-app",
        &session("sid-ada2", "Ada", Liveness::Running, None),
    ));
    let (mut h, sink) = live_harness(&lines);
    // The first Ada row: my-app's (projects are listed in the order they arrived).
    h.query_all_by_label_contains("Ada, sibling")
        .next()
        .unwrap()
        .click();
    h.run();
    assert_eq!(
        h.state()
            .vm
            .get(h.state().selected.unwrap())
            .unwrap()
            .0
            .name,
        PROJECT
    );
    h.get_by_label("Relaunch Ada").click();
    h.run();
    assert!(h.state().relaunch.asking.is_none());
    h.get_by_label_contains("An agent named Ada is running in other-app");
    assert!(sink.requests().is_empty());

    // At confirm: it started while the box was open.
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    h.get_by_label("Relaunch Ada").click();
    h.run();
    feed(
        src(&h),
        &[full_in(
            "other-app",
            &session("sid-ada2", "Ada", Liveness::Running, None),
        )],
    );
    h.run();
    h.get_by_label("Relaunch").click();
    h.run();
    assert!(sink.requests().is_empty(), "the confirm-time check refused");
    h.get_by_label_contains("An agent named Ada is running in other-app");
}

#[test]
fn a_lost_connection_says_so_and_never_resends() {
    let (mut h, sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    h.get_by_label("Relaunch Ada").click();
    h.run();
    h.get_by_label("Relaunch").click();
    h.run();
    feed(src(&h), &[hello()]); // a reconnect: new hello, the answer never comes
    feed(src(&h), &scenario()[1..]);
    src(&h).shared.lock().unwrap().epoch += 1;
    h.run();
    h.get_by_label(LOST_NOTE);
    for _ in 0..5 {
        h.run();
    }
    assert_eq!(sink.requests().len(), 1);
}

#[test]
fn the_demo_has_no_relaunch() {
    let mut h = Harness::builder()
        .with_size(vec2(1000.0, 700.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(
            |ui, app: &mut ObservatoryApp| app.ui(ui),
            ObservatoryApp::demo(),
        );
    h.run();
    assert!(h.query_by_label_contains("Relaunch").is_none());
}

/// Source pins for "click AND confirm" (acceptance #6): the only request writer for a relaunch
/// needs a `Confirmed`, which only the confirm handler builds, which only the box's own
/// Relaunch button calls.
#[test]
fn only_the_confirm_button_can_make_a_relaunch_request() {
    let src_dir = concat!(env!("CARGO_MANIFEST_DIR"), "/src");
    let read = |f: &str| std::fs::read_to_string(format!("{src_dir}/{f}")).unwrap();
    let relaunch = read("relaunch.rs");
    let bridge = read("bridge.rs");
    // `Confirmed` is built in ONE place, inside `fn confirm`, and its field is private.
    assert!(relaunch.contains("pub struct Confirmed {\n    session_id: String,\n}"));
    assert_eq!(
        relaunch.matches("Confirmed {").count(),
        3,
        "the struct, its impl, one literal"
    );
    assert_eq!(relaunch.matches("= Confirmed {").count(), 1, "one literal");
    let confirm_fn = relaunch
        .split("fn confirm(")
        .nth(1)
        .unwrap()
        .split("\n    }\n")
        .next()
        .unwrap();
    assert!(confirm_fn.contains("let proof = Confirmed {"));
    assert!(confirm_fn.contains("live.relaunch(&proof)"));
    // `confirm` is called only from the box's Relaunch button; nothing else writes the request.
    assert_eq!(relaunch.matches(".confirm(").count(), 1);
    assert!(relaunch.contains("if yes {\n        st.confirm(live, vm);"));
    assert!(
        relaunch.contains("if ui.button(\"Relaunch\").clicked() {\n                yes = true;")
    );
    assert_eq!(relaunch.matches(".relaunch(&").count(), 1);
    assert_eq!(bridge.matches("Request::Relaunch {").count(), 1);
    assert!(bridge.contains("pub fn relaunch(&self, confirmed: &crate::relaunch::Confirmed)"));
    for f in [
        "lib.rs",
        "view.rs",
        "prompt.rs",
        "live.rs",
        "model.rs",
        "demo.rs",
        "pages.rs",
    ] {
        let code = read(f);
        assert!(
            !code.contains("Request::Relaunch"),
            "{f} builds a relaunch request"
        );
        assert!(!code.contains(".relaunch(&"), "{f} calls relaunch");
    }
}

#[test]
fn snapshot_confirm_box() {
    let (mut h, _sink) = live_harness(&scenario());
    select(&mut h, "Ada");
    h.get_by_label("Relaunch Ada").click();
    h.run();
    h.snapshot("relaunch_confirm_dark");
}
