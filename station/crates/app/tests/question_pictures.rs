//! The pictures behind a question: the card shows them above the choices, the last
//! six with "+N more", a click opens the viewer, and a question without pictures looks exactly as
//! before. The session arrives as real bridge frames (no bridge, no tmux, no agent); picture
//! files are generated into cargo's target tmp dir, and log values are invented.

use std::io::Cursor;
use std::path::PathBuf;
use std::sync::Arc;

use egui::{Rect, Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::bridge::{Launch, LiveSource, Repaint, pump};
use observatory_app::images::ImageCache;
use observatory_app::live::{Seats, utc_offset};
use observatory_app::{Clock, ObservatoryApp};
use observatory_core::question::{QOption, Question};
use observatory_core::session::{
    ChatItem, ImageRef, ItemKind, MorePictures, SessionMeta, ToolCall,
};
use observatory_core::wire::PROTOCOL;
use observatory_core::{Frame, Liveness, Session};

/// 2026-11-23 18:00:00 UTC.
const NOW: i64 = 1_795_456_800;
const SIZE: [f32; 2] = [900.0, 640.0];

fn dir() -> PathBuf {
    let d = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("tmp-question-pictures");
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// A small generated PNG named `name`; its path.
fn picture(name: &str) -> String {
    let p = dir().join(name);
    let img = image::RgbImage::from_fn(60, 40, |x, y| image::Rgb([x as u8 * 4, y as u8 * 6, 90]));
    // Tests run in parallel and share these files: write aside, then rename into place.
    let tmp = dir().join(format!("tmp-{:?}-{name}", std::thread::current().id()));
    img.save(&tmp).unwrap();
    std::fs::rename(&tmp, &p).unwrap();
    p.to_string_lossy().into_owned()
}

fn question() -> Question {
    Question {
        tabs: vec!["Sign".into()],
        text: "Which sign do you want?".into(),
        multi_select: false,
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
        fingerprint: "fp-pictures".into(),
        tabs_answered: Vec::new(),
        open_tab: None,
        review: None,
        unanswered: false,
    }
}

fn item(kind: ItemKind) -> ChatItem {
    ChatItem {
        uuid: None,
        timestamp_ms: Some((NOW - 30) * 1000),
        kind,
    }
}

fn human(text: &str) -> ChatItem {
    item(ItemKind::UserText {
        text: text.into(),
        images: Vec::new(),
    })
}

fn reply(text: &str, pictures: &[String]) -> ChatItem {
    item(ItemKind::AssistantText {
        message_id: None,
        text: text.into(),
        images: pictures.iter().map(ImageRef::file).collect(),
    })
}

/// A Bash call that opened a folder, with the pictures the bridge listed in it.
fn opened(folder: &str, listed: &[String]) -> ChatItem {
    item(ItemKind::ToolCall(ToolCall {
        id: "ex1".into(),
        name: "Bash".into(),
        message_id: None,
        summary: "Ran explorer.exe".into(),
        input: "{}".into(),
        input_truncated: false,
        result: None,
        images: vec![],
        more: Box::new(MorePictures {
            opened: Some(folder.into()),
            folder_images: listed.iter().map(ImageRef::file).collect(),
            ..MorePictures::default()
        }),
        sent: None,
    }))
}

/// Ada's session, waiting on `question` (when given), with these chat items.
fn session(q: Option<Question>, items: Vec<ChatItem>) -> Session {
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
    s.items = items;
    s
}

fn noop() -> Repaint {
    Arc::new(|| {})
}

fn harness(s: Session) -> Harness<'static, ObservatoryApp> {
    harness_at(s, SIZE)
}

fn harness_at(s: Session, size: [f32; 2]) -> Harness<'static, ObservatoryApp> {
    let src = LiveSource::idle(Launch::for_platform(None), noop());
    let lines = [
        Frame::Hello {
            protocol: PROTOCOL,
            distro: None,
            note: None,
            seats: Vec::new(),
        }
        .to_line(),
        Frame::Session {
            project: "my-app".into(),
            session: Box::new(s),
        }
        .to_line(),
    ];
    let epoch = src.shared.lock().unwrap().epoch;
    pump(
        Cursor::new(lines.join("\n") + "\n"),
        &src.shared,
        &noop(),
        epoch,
    );
    let mut app = ObservatoryApp::live(src, Seats::parse(""), utc_offset, Clock::Fixed(NOW));
    app.images = ImageCache::inline();
    let mut h = Harness::builder()
        .with_size(vec2(size[0], size[1]))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    h
}

/// The lowest widget with this label: the card's (it sits in the footer, below the chat, which
/// shows the same reply's thumbnails).
fn lowest<'a>(h: &'a Harness<'_, ObservatoryApp>, label: &'a str) -> egui_kittest::Node<'a> {
    h.query_all_by_label(label)
        .max_by(|x, y| x.rect().top().total_cmp(&y.rect().top()))
        .unwrap_or_else(|| panic!("no {label}"))
}

fn rect(h: &Harness<'_, ObservatoryApp>, label: &str) -> Rect {
    lowest(h, label).rect()
}

/// The card's own widgets, by label: where each one is drawn.
const CARD: &[&str] = &[
    "Ada is asking",
    "Which sign do you want?",
    "Alpha",
    "first option",
    "Beta",
    "second option",
    "Type something",
    "Submit answer to Ada",
];

fn card_rects(h: &Harness<'_, ObservatoryApp>) -> Vec<Rect> {
    CARD.iter().map(|l| rect(h, l)).collect()
}

/// A card shows the pictures of its turn, in order, between the question and the choices.
#[test]
fn pictures_show_in_order_above_the_choices_and_a_click_opens_the_viewer() {
    let a = picture("sign-a.png");
    let b = picture("sign-b.png");
    let mut h = harness(session(
        Some(question()),
        vec![
            human("make signs"),
            reply("Two signs:", &[a.clone(), b.clone()]),
        ],
    ));
    let (ra, rb) = (rect(&h, "image sign-a.png"), rect(&h, "image sign-b.png"));
    let card_q = rect(&h, "Which sign do you want?");
    let alpha = rect(&h, "Alpha");
    assert!(ra.left() < rb.left(), "in the order shown: {ra:?} {rb:?}");
    assert!(
        card_q.bottom() <= ra.top() && ra.bottom() <= alpha.top(),
        "between the question and the choices: q {card_q:?} pic {ra:?} choice {alpha:?}"
    );
    assert!(h.state().images.open.is_none());
    assert_eq!(
        h.query_all_by_label("image sign-b.png").count(),
        2,
        "chat + card"
    );
    lowest(&h, "image sign-b.png").click();
    h.run();
    let open = h.state().images.open.clone().expect("the viewer opened");
    assert_eq!(open.path.as_deref(), Some(b.as_str()));
}

/// No pictures: the card is drawn exactly as without them, at every widget. The same card WITH
/// pictures moves the choices (non-vacuity: the comparison can see a change).
#[test]
fn a_question_with_no_pictures_looks_exactly_as_before() {
    let old = picture("from-before.png");
    // Pictures from an EARLIER turn (before the human's last message) are not this question's.
    let earlier = vec![
        reply("Old render:", std::slice::from_ref(&old)),
        human("now pick a color"),
    ];
    let none = harness(session(Some(question()), vec![human("now pick a color")]));
    let before_turn = harness(session(Some(question()), earlier));
    // The card without its picture row, measured in this harness at 900×640.
    let today: Vec<Rect> = [
        [331.0, 426.0, 406.4, 441.0],
        [331.0, 447.0, 508.5, 465.0],
        [331.0, 475.0, 389.5, 495.0],
        [349.0, 501.0, 410.2, 516.0],
        [331.0, 522.0, 381.0, 542.0],
        [349.0, 548.0, 429.8, 563.0],
        [331.0, 569.0, 462.6, 589.0],
        [331.0, 599.0, 396.3, 621.0],
    ]
    .iter()
    .map(|[a, b, c, d]| Rect::from_min_max(egui::pos2(*a, *b), egui::pos2(*c, *d)))
    .collect();
    let near = |got: &[Rect]| {
        got.len() == today.len()
            && got
                .iter()
                .zip(&today)
                .all(|(g, t)| (g.min - t.min).length() < 0.11 && (g.max - t.max).length() < 0.11)
    };
    assert!(near(&card_rects(&none)), "{:?}", card_rects(&none));
    assert!(
        near(&card_rects(&before_turn)),
        "{:?}",
        card_rects(&before_turn)
    );
    assert_eq!(
        before_turn
            .query_all_by_label("image from-before.png")
            .count(),
        1,
        "only the chat's thumbnail, none on the card"
    );
    let with = harness(session(
        Some(question()),
        vec![human("now pick a color"), reply("This one:", &[old])],
    ));
    assert_ne!(
        card_rects(&none),
        card_rects(&with),
        "non-vacuity: a picture row changes the card"
    );
}

/// How many times a picture is drawn: 2 = in the chat and on the card.
fn drawn(h: &Harness<'_, ObservatoryApp>, name: &str) -> usize {
    h.query_all_by_label(&format!("image {name}")).count()
}

/// More than six shown explicitly → the LAST six (closest to the question), "+N more" before
/// them; expanded, all of them in order. (Two replies of four: the chat shows all eight.)
#[test]
fn more_than_six_show_the_last_six_and_more_expands_them_all_in_order() {
    let a: Vec<String> = (0..4).map(|i| picture(&format!("e-{i}.png"))).collect();
    let b: Vec<String> = (4..8).map(|i| picture(&format!("e-{i}.png"))).collect();
    let mut h = harness(session(
        Some(question()),
        vec![human("go"), reply("First:", &a), reply("Then:", &b)],
    ));
    for hidden in ["e-0.png", "e-1.png"] {
        assert_eq!(drawn(&h, hidden), 1, "{hidden}: only in the chat");
    }
    for shown in ["e-2.png", "e-5.png", "e-7.png"] {
        assert_eq!(drawn(&h, shown), 2, "{shown}: chat and card");
    }
    let row: Vec<Rect> = ["e-2.png", "e-5.png", "e-7.png"]
        .iter()
        .map(|n| rect(&h, &format!("image {n}")))
        .collect();
    assert!(row.windows(2).all(|w| w[0].left() < w[1].left()), "{row:?}");
    assert!(
        rect(&h, "+2 more").left() < row[0].left(),
        "+N more comes before the row"
    );
    lowest(&h, "+2 more").click();
    h.run();
    assert_eq!(drawn(&h, "e-0.png"), 2, "expanded: all of them");
    let all: Vec<Rect> = (0..8)
        .map(|i| rect(&h, &format!("image e-{i}.png")))
        .collect();
    assert!(
        all.windows(2)
            .all(|w| w[0].top() < w[1].top()
                || (w[0].top() == w[1].top() && w[0].left() < w[1].left())),
        "expanded: in order: {all:?}"
    );
    assert_eq!(h.query_all_by_label("+2 more").count(), 0);
}

/// 2 pictures read, then a folder of 12 opened (listed newest first) → the row is the 2
/// read ones and the 4 newest others; "+6 more" opens all 12. Folder pictures are not in the
/// chat, so a card one is drawn once.
#[test]
fn two_reads_and_a_folder_of_twelve_on_the_card() {
    let read: Vec<String> = (0..2).map(|i| picture(&format!("rd-{i}.png"))).collect();
    let mut listed: Vec<String> = (0..10)
        .rev()
        .map(|i| picture(&format!("nw-{i}.png")))
        .collect();
    listed.extend(read.iter().rev().cloned());
    let mut h = harness(session(
        Some(question()),
        vec![
            human("design the signs"),
            reply("These two:", &read),
            opened(&dir().to_string_lossy(), &listed),
        ],
    ));
    for (n, want) in [
        ("rd-0.png", 2),
        ("rd-1.png", 2),
        ("nw-9.png", 1),
        ("nw-6.png", 1),
        ("nw-5.png", 0),
        ("nw-0.png", 0),
    ] {
        assert_eq!(drawn(&h, n), want, "{n}");
    }
    lowest(&h, "+6 more").click();
    h.run();
    assert_eq!(drawn(&h, "nw-0.png"), 1, "expanded: all 12");
}

/// A question with a preview, three lines of text, four options, and 30 pictures
/// expanded, at 900×640: the row takes only the room left, so the question, every choice and
/// Submit stay on screen.
#[test]
fn an_expanded_row_never_pushes_submit_off_the_window() {
    let many: Vec<String> = (0..30)
        .map(|i| picture(&format!("many-{i:02}.png")))
        .collect();
    let mut preview = question();
    preview.text =
        "Which sign do you want?\nThe left one is closed.\nThe right one is open.".into();
    preview.options = ["Alpha", "Beta", "Gamma", "Delta"]
        .iter()
        .map(|l| QOption {
            label: (*l).into(),
            description: None,
        })
        .collect();
    preview.other = false;
    preview.preview_layout = true;
    preview.preview = Some(("Alpha".into(), "┌──┐\n│A │\n└──┘".into()));
    let mut described = question();
    described.options = (1..=6)
        .map(|i| QOption {
            label: format!("Choice {i}"),
            description: Some(format!("what choice {i} means")),
        })
        .collect();
    for (q, labels) in [
        (preview, vec!["Alpha", "Beta", "Gamma", "Delta"]),
        (described, vec!["Choice 1", "Choice 6"]),
    ] {
        let mut h = harness(session(
            Some(q),
            vec![human("lots"), reply("All of them:", &many)],
        ));
        assert_eq!(
            h.query_all_by_label("+24 more").count(),
            2,
            "the chat's row and the card's row"
        );
        lowest(&h, "+24 more").click();
        h.run();
        assert_eq!(
            h.query_all_by_label("+24 more").count(),
            1,
            "the card's row expanded"
        );
        let screen = Rect::from_min_size(egui::Pos2::ZERO, vec2(SIZE[0], SIZE[1]));
        for l in labels.iter().copied().chain(["Submit answer to Ada"]) {
            let r = rect(&h, l);
            assert!(screen.contains_rect(r), "{l} is on screen: {r:?}");
        }
    }
}

/// A missing file renders nothing on the card (no thumbnail, no "unavailable" box).
#[test]
fn a_missing_picture_renders_nothing() {
    let here = picture("here.png");
    let gone = dir().join("never-made.png").to_string_lossy().into_owned();
    let h = harness(session(
        Some(question()),
        vec![human("x"), reply("See:", &[gone, here])],
    ));
    assert!(h.query_by_label_contains("never-made").is_none());
    assert_eq!(
        h.query_all_by_label("image here.png").count(),
        2,
        "chat + card"
    );
}

/// The preview-layout question of the smaller-window cases: three lines, four options.
fn preview_question() -> Question {
    let mut q = question();
    q.text = "Which sign do you want?\nThe left one is closed.\nThe right one is open.".into();
    q.options = ["Alpha", "Beta", "Gamma", "Delta"]
        .iter()
        .map(|l| QOption {
            label: (*l).into(),
            description: None,
        })
        .collect();
    q.other = false;
    q.preview_layout = true;
    q.preview = Some(("Alpha".into(), "┌──┐\n│A │\n└──┘".into()));
    q
}

fn on_screen(h: &Harness<'_, ObservatoryApp>, size: [f32; 2], labels: &[&str]) {
    let screen = Rect::from_min_size(egui::Pos2::ZERO, vec2(size[0], size[1]));
    for l in labels {
        let r = rect(h, l);
        assert!(
            screen.contains_rect(r),
            "{l} is on screen at {size:?}: {r:?}"
        );
    }
}

/// Small windows: the picture row takes only the room left (none when there is none), so it
/// never pushes the choices or Submit further down than the same card without pictures, at
/// any window height, collapsed (620 wide) and expanded (900 wide). The sweep crosses the
/// heights where the room is under the scroll area's own 64 px minimum.
#[test]
fn small_windows_keep_submit_on_screen_collapsed_and_expanded() {
    let many: Vec<String> = (0..30)
        .map(|i| picture(&format!("small-{i:02}.png")))
        .collect();
    let with = || vec![human("lots"), reply("All of them:", &many)];
    let mut rows_seen = 0;
    for (width, expand) in [(620.0, false), (900.0, true)] {
        for height in (400..=640).step_by(16) {
            let size = [width, height as f32];
            let none = harness_at(session(Some(preview_question()), vec![human("lots")]), size);
            let mut h = harness_at(session(Some(preview_question()), with()), size);
            if h.query_all_by_label("+24 more").count() == 2 {
                rows_seen += 1;
                if expand {
                    lowest(&h, "+24 more").click();
                    h.run();
                }
            }
            for l in ["Alpha", "Delta", "Submit answer to Ada"] {
                let limit = rect(&none, l).bottom().max(size[1]);
                let got = rect(&h, l);
                assert!(
                    got.bottom() <= limit + 0.5,
                    "{l} at {size:?} (expand {expand}): {got:?}, limit {limit}"
                );
            }
        }
    }
    assert!(
        rows_seen > 0,
        "non-vacuity: the card showed its row somewhere"
    );
    // One fixed small window: these are on screen.
    let collapsed = harness_at(session(Some(preview_question()), with()), [620.0, 520.0]);
    on_screen(
        &collapsed,
        [620.0, 520.0],
        &["Alpha", "Delta", "Submit answer to Ada"],
    );
}
