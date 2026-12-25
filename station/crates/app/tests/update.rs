//! "Restart to update": the notice when the installed build moved on, the draft guard on
//! "Restart now", a restart that fails, the check cadence, leftover aside files, and an old app
//! meeting a newer bridge.

use std::cell::Cell;
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::time::{Duration, Instant};

use egui::{Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::bridge::{Conn, Launch, LiveSource, Repaint, pump};
use observatory_app::live::{Seats, utc_offset};
use observatory_app::update::{
    self, HAS_DRAFT, MISMATCH, RESTART, Restart, UPDATED, UpdateState, installed_build,
};
use observatory_app::{Clock, ObservatoryApp};
use observatory_core::wire::PROTOCOL;
use observatory_core::{Frame, Liveness, Session};

const THIS: &str = "1a2b3c4";
const OTHER: &str = "9f8e7d6";

/// A fresh dir under the test target dir holding a `VERSION.txt` for `build`.
fn install_dir(tag: &str, build: &str) -> PathBuf {
    let d = Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("update-{tag}"));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    write_version(&d, build);
    d
}

fn write_version(d: &Path, build: &str) {
    std::fs::write(
        d.join(update::VERSION_FILE),
        format!(
            "observatory 0.0.1 ({build})\ndeployed 2026-12-04T00:00:00Z\n\nabc  observatory.exe\n"
        ),
    )
    .unwrap();
}

/// A restart that counts its calls and answers `ok` (or a spawn error).
fn restart(ok: bool) -> (Restart, Rc<Cell<u32>>) {
    let n = Rc::new(Cell::new(0));
    let m = n.clone();
    let r: Restart = Box::new(move || {
        m.set(m.get() + 1);
        if ok {
            Ok(())
        } else {
            Err(std::io::Error::new(
                std::io::ErrorKind::NotFound,
                "no such file",
            ))
        }
    });
    (r, n)
}

fn harness(app: ObservatoryApp) -> Harness<'static, ObservatoryApp> {
    let mut h = Harness::builder()
        .with_size(vec2(1180.0, 800.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    h
}

/// The demo app whose own build is [`THIS`], installed next to a VERSION.txt naming `installed`.
fn app(tag: &str, installed: &str, ok: bool) -> (ObservatoryApp, Rc<Cell<u32>>) {
    let d = install_dir(tag, installed);
    let (r, n) = restart(ok);
    let mut a = ObservatoryApp::demo();
    a.update = UpdateState::new(Some(THIS), Some(&d), Some(r));
    (a, n)
}

#[test]
fn version_txt_line_one_names_the_build() {
    assert_eq!(
        installed_build("observatory 0.0.1 (1a2b3c4)\ndeployed x\n"),
        Some("1a2b3c4")
    );
    assert_eq!(
        installed_build("observatory 0.0.1 (1a2b3c4)\r\n"),
        Some("1a2b3c4")
    );
    assert_eq!(
        installed_build("observatory 0.0.1\n(1a2b3c4)\n"),
        None,
        "line 1 only"
    );
    assert_eq!(installed_build("observatory 0.0.1 ()\n"), None);
    assert_eq!(installed_build(""), None);
}

#[test]
fn no_notice_when_the_installed_build_is_this_one() {
    let (a, n) = app("same", THIS, true);
    let h = harness(a);
    assert_eq!(h.state().update.checks, 1, "the file was read");
    assert!(h.query_by_label(UPDATED).is_none());
    assert!(h.query_by_label(RESTART).is_none());
    assert!(h.query_by_label(HAS_DRAFT).is_none());
    assert_eq!(n.get(), 0);
}

#[test]
fn a_newer_install_offers_restart_now_which_starts_it_then_closes() {
    let (a, n) = app("newer", OTHER, true);
    let mut h = harness(a);
    h.get_by_label(UPDATED);
    assert!(!h.state().update.closing);
    h.get_by_label(RESTART).click();
    h.run();
    assert_eq!(n.get(), 1, "the new app was started once");
    assert!(
        h.state().update.closing,
        "and only then does this one close"
    );
    assert_eq!(h.state().update.failed, None);
}

#[test]
fn an_unsent_message_means_close_and_reopen_instead_of_a_button() {
    let (mut a, n) = app("draft", OTHER, true);
    let (p, ag) = {
        let r = a.vm.first().unwrap();
        let (p, ag) = a.vm.get(r).unwrap();
        (p.name.clone(), ag.name.clone())
    };
    a.prompt.set_draft(&p, &ag, "half a thought");
    let mut h = harness(a);
    h.get_by_label(HAS_DRAFT);
    assert!(
        h.query_by_label(RESTART).is_none(),
        "no Restart now with a draft"
    );
    // Cleared draft → the button comes back (the guard follows the drafts, frame by frame).
    h.state_mut().prompt.set_draft(&p, &ag, "  ");
    h.run();
    h.get_by_label(RESTART);
    assert_eq!(n.get(), 0);
}

/// The first agent's (project, agent) names: the key every per-thread draft uses.
fn first_thread(a: &ObservatoryApp) -> (String, String) {
    let r = a.vm.first().unwrap();
    let (p, ag) = a.vm.get(r).unwrap();
    (p.name.clone(), ag.name.clone())
}

// A question's "Other" text: tests/question_card.rs (it needs a live question).

#[test]
fn a_pasted_image_alone_counts_as_unsent() {
    let (mut a, n) = app("image", OTHER, true);
    let (p, ag) = first_thread(&a);
    let img = egui::ColorImage::new([4, 4], vec![egui::Color32::RED; 16]);
    a.prompt.add_image(&p, &ag, &img).unwrap();
    assert_eq!(a.prompt.draft(&p, &ag), "", "no text: only the image");
    let mut h = harness(a);
    h.get_by_label(HAS_DRAFT);
    assert!(h.query_by_label(RESTART).is_none());
    h.state_mut().prompt.remove_image(&p, &ag, 0);
    h.run();
    h.get_by_label(RESTART);
    assert_eq!(n.get(), 0);
}

#[test]
fn a_longer_short_sha_is_the_same_build() {
    for (tag, installed) in [("longer", "1a2b3c4d5"), ("shorter", "1a2b3c")] {
        let (a, _) = app(tag, installed, true);
        let h = harness(a);
        assert_eq!(h.state().update.checks, 1);
        assert!(h.query_by_label(UPDATED).is_none(), "{installed} vs {THIS}");
    }
    // Non-vacuity: same length, one digit off, is another build.
    let (a, _) = app("off-by-one", "1a2b3c5", true);
    harness(a).get_by_label(UPDATED);
}

#[test]
fn a_restart_that_fails_keeps_this_app_open_and_says_close_and_reopen() {
    let (a, n) = app("fails", OTHER, false);
    let mut h = harness(a);
    h.get_by_label(RESTART).click();
    h.run();
    assert_eq!(n.get(), 1);
    assert!(!h.state().update.closing, "the old app stays open");
    h.get_by_label(&update::failed_text("no such file"));
    assert!(h.query_by_label(RESTART).is_none());
}

#[test]
fn version_txt_is_read_once_per_refresh_not_per_frame() {
    let (a, _) = app("cadence", THIS, true);
    let mut h = harness(a);
    for _ in 0..20 {
        h.run();
    }
    assert_eq!(h.state().update.checks, 1, "20 more frames, no more reads");
    assert_eq!(update::CHECK_EVERY, Duration::from_secs(60));
    // Non-vacuity: once a check is due it reads again, and a deploy in between is seen.
    let d = Path::new(env!("CARGO_TARGET_TMPDIR")).join("update-cadence");
    write_version(&d, OTHER);
    h.state_mut().update.every = Duration::ZERO;
    h.run();
    assert!(h.state().update.checks > 1);
    h.get_by_label(UPDATED);
}

#[test]
fn a_build_without_a_commit_never_checks_or_shows_the_notice() {
    let d = install_dir("dev", OTHER);
    let mut a = ObservatoryApp::demo();
    a.update = UpdateState::new(None, Some(&d), None);
    let mut st = UpdateState::new(Some(""), Some(&d), None);
    st.poll(Instant::now());
    assert_eq!(st.checks, 0, "an empty build counts as none");
    let h = harness(a);
    assert_eq!(h.state().update.checks, 0);
    assert!(h.query_by_label(UPDATED).is_none());
    // No VERSION.txt at all: checked, no notice.
    std::fs::remove_file(d.join(update::VERSION_FILE)).unwrap();
    let mut st = UpdateState::new(Some(THIS), Some(&d), None);
    st.poll(Instant::now());
    assert_eq!((st.checks, st.outdated()), (1, false));
}

#[test]
fn leftover_aside_files_are_deleted_and_nothing_else() {
    let d = install_dir("leftovers", THIS);
    for f in [
        "observatory.old-1a2b3c4-1.exe",
        "observatory.old-unknown-2.exe",
        "observatory.exe",
        "observatory.exe.new",
        "observatory.old-.exe",
        "observatory.old-x.txt",
        "other.old-1.exe",
    ] {
        std::fs::write(d.join(f), b"x").unwrap();
    }
    std::fs::create_dir(d.join("observatory.old-dir.exe")).unwrap();
    assert_eq!(update::clean_leftovers(&d), 2);
    let mut left: Vec<String> = std::fs::read_dir(&d)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    left.sort();
    assert_eq!(
        left,
        [
            "VERSION.txt",
            "observatory.exe",
            "observatory.exe.new",
            "observatory.old-.exe",
            "observatory.old-dir.exe",
            "observatory.old-x.txt",
            "other.old-1.exe",
        ]
    );
    assert_eq!(
        update::clean_leftovers(&d.join("missing")),
        0,
        "no dir: no error"
    );
}

fn hello(protocol: u32) -> String {
    Frame::Hello {
        protocol,
        distro: None,
        note: None,
        seats: vec![],
    }
    .to_line()
}

fn session_line(id: &str, agent: &str) -> String {
    let mut s = Session::new("-home-u-proj", id);
    s.meta.agent_name = Some(agent.into());
    s.meta.last_activity_ms = Some(1_795_456_800_000);
    s.status.liveness = Liveness::Running;
    Frame::Session {
        project: "proj".into(),
        session: Box::new(s),
    }
    .to_line()
}

/// An old app (here a dev build) whose bridge was updated under it: the human's Retry starts the NEW bridge, which speaks
/// a protocol this app does not. The view stays, the notice says restart, nothing crashes.
#[cfg(unix)]
#[test]
fn a_newer_bridge_after_retry_keeps_the_view_and_shows_the_notice() {
    let dir = Path::new(env!("CARGO_TARGET_TMPDIR")).join("update-bridge");
    std::fs::create_dir_all(&dir).unwrap();
    let script = dir.join("newer-bridge.sh");
    std::fs::write(
        &script,
        format!("#!/bin/sh\necho '{}'\nexec sleep 30\n", hello(PROTOCOL + 1)),
    )
    .unwrap();
    let src = LiveSource::idle(
        Launch::Direct {
            program: "/bin/sh".into(),
            args: vec![script.to_string_lossy().into_owned()],
        },
        Arc::new(|| {}),
    );
    let lines = [hello(PROTOCOL), session_line("s-ada", "Ada")].join("\n") + "\n";
    let quiet: Repaint = Arc::new(|| {});
    pump(Cursor::new(lines), &src.shared, &quiet, 0);
    let mut a = ObservatoryApp::live(
        src,
        Seats::default(),
        utc_offset,
        Clock::Fixed(1_795_456_800),
    );
    a.update = UpdateState::default(); // a dev build: only the refusal can show the notice
    let mut h = harness(a);
    let names = |h: &Harness<'static, ObservatoryApp>| -> Vec<String> {
        h.state()
            .vm
            .projects
            .iter()
            .flat_map(|p| p.agents.iter().map(|a| a.name.clone()))
            .collect()
    };
    assert_eq!(names(&h), ["Ada"]);
    assert!(
        h.query_by_label(UPDATED).is_none(),
        "same protocol: no notice"
    );

    h.state_mut().live.as_mut().unwrap().source.retry();
    let t0 = Instant::now();
    while !matches!(
        h.state().live.as_ref().unwrap().source.conn(),
        Conn::Failed(_)
    ) {
        assert!(
            t0.elapsed() < Duration::from_secs(10),
            "the newer bridge was never refused"
        );
        std::thread::sleep(Duration::from_millis(5));
    }
    h.run();
    assert_eq!(names(&h), ["Ada"], "the last view stays");
    h.get_by_label(MISMATCH);
    assert!(
        h.query_by_label(UPDATED).is_none(),
        "a refused bridge never says updated"
    );
    assert!(
        h.query_by_label(RESTART).is_none(),
        "a dev build has no restart command: text only"
    );
    match h.state().live.as_ref().unwrap().source.conn() {
        Conn::Failed(why) => {
            assert!(why.contains(&format!("protocol {}", PROTOCOL + 1)), "{why}");
            assert!(!why.contains("Update both together"), "{why}");
        }
        c => panic!("{c:?}"),
    }
}
