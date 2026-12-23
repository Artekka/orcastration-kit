//! The chat comes to rest at the true bottom after the human scrolls away and back, with the
//! last line fully visible, and stays still while the wheel keeps turning there. The bounce came
//! from a thumbnail that was laid out smaller off screen than on screen: with the chat pinned to
//! the bottom and the image across the viewport's top edge, its size flipped every frame. These
//! tests record plain geometry per frame (the chat viewport, the last line, the thumbnail).
//! Every value is invented; the image is generated into cargo's target tmp dir.

use std::path::PathBuf;

use egui::{
    Event, Modifiers, MouseWheelSource, MouseWheelUnit, Rect, Theme, TouchPhase, pos2, vec2,
};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::images::ImageCache;
use observatory_app::model::{Agent, ChatItem, Image, ImageSrc, Project, Role, Status, ViewModel};
use observatory_app::{Clock, ObservatoryApp};

const NOW: i64 = 1_795_000_000;
const END: &str = "zz-last-line-marker";
const SHOT: &str = "image sweep.png";
/// The window sizes the UI snapshots use.
const SIZES: [[f32; 2]; 2] = [[1180.0, 900.0], [1180.0, 1500.0]];

fn dir() -> PathBuf {
    let d = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("tmp-scroll-bounce");
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// Written once per test binary (encoding a 1600x900 PNG per call made the scan slow).
fn picture(name: &'static str, w: u32, h: u32) -> String {
    static DONE: std::sync::Mutex<Vec<(&str, String)>> = std::sync::Mutex::new(Vec::new());
    let mut done = DONE.lock().unwrap();
    if let Some((_, p)) = done.iter().find(|(n, _)| *n == name) {
        return p.clone();
    }
    let p = write_picture(name, w, h);
    done.push((name, p.clone()));
    p
}

fn write_picture(name: &str, w: u32, h: u32) -> String {
    let p = dir().join(name);
    let img = image::RgbImage::from_fn(w, h, |x, y| {
        image::Rgb([(x % 256) as u8, (y % 256) as u8, 90])
    });
    // Tests run in parallel and share these files: write aside, then rename into place.
    let tmp = dir().join(format!("tmp-{:?}-{name}", std::thread::current().id()));
    img.save(&tmp).unwrap();
    std::fs::rename(&tmp, &p).unwrap();
    p.to_string_lossy().into_owned()
}

fn file(real: &str, shown: &str) -> Image {
    Image {
        src: ImageSrc::File(real.into()),
        name: shown.rsplit('/').next().unwrap().into(),
        path: Some(shown.into()),
        hide_if_missing: false,
    }
}

fn agent(items: Vec<ChatItem>) -> ViewModel {
    ViewModel {
        projects: vec![Project {
            name: "my-app".into(),
            agents: vec![Agent {
                name: "Pix".into(),
                role: Role::Sibling,
                status: Status::Idle,
                last_activity: Some(NOW - 60),
                model: None,
                permission_mode: None,
                turn_started: None,
                items,
                pages: vec![],
                sent: vec![],
                target: Default::default(),
                question: None,
                question_pictures: Vec::new(),
            }],
            gallery: None,
        }],
        note: None,
    }
}

/// `count` rounds of question, folded tool row and wrapped Markdown, with screenshots spread out.
fn long_chat(count: usize) -> Vec<ChatItem> {
    let shot = picture("shot.png", 1600, 900);
    let para = "Wrapped paragraph text that runs long enough to wrap across several lines of the \
                chat column, with `code`, **bold** and a [link](https://example.invalid). ";
    let mut items = Vec::new();
    for i in 0..count {
        items.push(ChatItem::User {
            text: format!("question {i}"),
            images: if i % 7 == 3 {
                vec![file(&shot, &format!("/home/user/shots/s{i}.png"))]
            } else {
                vec![]
            },
        });
        items.push(ChatItem::ToolCall {
            summary: format!("Ran step {i}"),
            input: "{}".into(),
            output: Some("ok".into()),
            is_error: false,
            images: if i % 9 == 5 {
                vec![file(&shot, &format!("/home/user/shots/t{i}.png"))]
            } else {
                vec![]
            },
            sent: None,
        });
        items.push(ChatItem::Assistant {
            markdown: format!("## Part {i}\n\n{}\n\n- one\n- two\n", para.repeat(3)),
            images: Vec::new(),
        });
    }
    items
}

/// The report's chat: long, screenshots, folded tool rows, wrapped Markdown, then the last line.
fn report_chat() -> ViewModel {
    let mut items = long_chat(60);
    items.push(ChatItem::Assistant {
        markdown: format!("Final paragraph.\n\n{END}"),
        images: Vec::new(),
    });
    agent(items)
}

/// Four rounds, one screenshot, then `lines` lines of code-block text and the last line: varying
/// `lines` slides the screenshot through every height relative to the viewport's top edge.
/// `hidden`: the screenshot is a file named in a shell command (drawn only once found, nothing
/// while unresolved), not a pasted image.
fn sweep_items(lines: usize, hidden: bool) -> Vec<ChatItem> {
    let shot = picture("sweep.png", 1600, 900);
    let mut items = long_chat(4);
    if hidden {
        items.push(ChatItem::ToolCall {
            summary: "Ran make-shot".into(),
            input: "{}".into(),
            output: None,
            is_error: false,
            images: vec![Image {
                hide_if_missing: true,
                ..file(&shot, "/home/user/shots/sweep.png")
            }],
            sent: None,
        });
    } else {
        items.push(ChatItem::User {
            text: "look at this".into(),
            images: vec![file(&shot, "/home/user/shots/sweep.png")],
        });
    }
    let body: String = (0..lines).map(|i| format!("line {i}\n")).collect();
    items.push(ChatItem::Assistant {
        markdown: format!("```\n{body}```\n\n{END}"),
        images: Vec::new(),
    });
    items
}

fn harness(vm: ViewModel, size: [f32; 2]) -> Harness<'static, ObservatoryApp> {
    let mut app = ObservatoryApp::new(vm, Clock::Fixed(NOW));
    app.images = ImageCache::inline();
    Harness::builder()
        .with_size(vec2(size[0], size[1]))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app)
}

#[derive(Debug, Clone, Copy, PartialEq)]
struct Frame {
    view: Rect,
    /// The last line's bottom edge.
    end: f32,
    /// The screenshot's rect, when it is in the tree.
    shot: Option<Rect>,
    /// The screenshot itself is drawn (not a blank spot held for it).
    drawn: bool,
}

/// Run one frame and record it.
fn frame(h: &mut Harness<'_, ObservatoryApp>, marker: &str) -> Frame {
    h.step();
    Frame {
        view: h.state().chat_viewport.expect("chat drawn"),
        end: h.get_by_label_contains(marker).rect().bottom(),
        shot: h.query_by_label_contains(SHOT).map(|n| n.rect()),
        drawn: h.query_by_label(SHOT).is_some(),
    }
}

fn wheel(h: &mut Harness<'_, ObservatoryApp>, dy: f32) {
    let c = h.state().chat_viewport.unwrap().center();
    h.event(Event::PointerMoved(pos2(c.x, c.y)));
    h.event(Event::MouseWheel {
        unit: MouseWheelUnit::Point,
        delta: vec2(0.0, dy),
        phase: TouchPhase::Move,
        source: MouseWheelSource::Wheel,
        modifiers: Modifiers::NONE,
    });
}

/// The human's sequence: at the bottom → wheel up → wheel back down past the end → keep turning
/// the wheel at the bottom → hands off. Returns the frames at the bottom (30 turning + 10 still).
fn away_and_back(h: &mut Harness<'_, ObservatoryApp>) -> Vec<Frame> {
    for _ in 0..4 {
        frame(h, END);
    }
    for _ in 0..8 {
        wheel(h, 120.0); // the content moves down: scroll up
        frame(h, END);
        frame(h, END);
    }
    for _ in 0..16 {
        wheel(h, -120.0);
        frame(h, END);
        frame(h, END);
    }
    let mut at_bottom = Vec::new();
    for _ in 0..30 {
        wheel(h, -120.0);
        at_bottom.push(frame(h, END));
    }
    for _ in 0..10 {
        at_bottom.push(frame(h, END));
    }
    at_bottom
}

/// ≥ 30 frames at the bottom: nothing moves, and the last line is fully inside the viewport.
fn assert_still_and_visible(frames: &[Frame], tag: &str) {
    assert!(
        frames.len() >= 30,
        "{tag}: non-vacuity: {} frames",
        frames.len()
    );
    let first = frames[0];
    for (i, f) in frames.iter().enumerate() {
        assert_eq!(f.end, first.end, "{tag}: frame {i} moved: {frames:#?}");
        assert_eq!(
            f.shot, first.shot,
            "{tag}: frame {i}: the screenshot changed: {frames:#?}"
        );
    }
    assert!(
        first.end <= first.view.bottom() && first.end > first.view.top(),
        "{tag}: the last line is cut off: end {} view {:?}",
        first.end,
        first.view
    );
}

fn straddles_top(f: &Frame) -> bool {
    f.shot
        .is_some_and(|s| s.top() < f.view.top() && f.view.top() < s.bottom())
}

/// The `lines` values that put the screenshot across the viewport's top edge when the chat is at
/// the bottom. Found by scanning, not hard-coded, so a layout change cannot make the tests
/// vacuous; asserted non-empty.
fn top_edge_band(size: [f32; 2], hidden: bool) -> Vec<usize> {
    let mut h = harness(agent(sweep_items(0, hidden)), size);
    let mut band = Vec::new();
    for lines in 0..100 {
        h.state_mut().vm.projects[0].agents[0].items = sweep_items(lines, hidden);
        // Before the fix the size flips every frame here; any frame across the edge counts.
        let frames: Vec<Frame> = (0..4).map(|_| frame(&mut h, END)).collect();
        if frames.iter().any(straddles_top) {
            band.push(lines);
        }
    }
    assert!(
        band.len() >= 3,
        "{size:?} hidden {hidden}: non-vacuity: the scan found the band {band:?}"
    );
    band
}

fn band_rests_at_the_true_bottom(size: [f32; 2], hidden: bool) {
    let band = top_edge_band(size, hidden);
    let mut across = 0;
    for &lines in &band {
        let mut h = harness(agent(sweep_items(lines, hidden)), size);
        let frames = away_and_back(&mut h);
        assert_still_and_visible(&frames, &format!("{size:?} hidden {hidden} lines {lines}"));
        if straddles_top(&frames[0]) {
            across += 1;
            assert!(
                frames[0].drawn,
                "{size:?} hidden {hidden} lines {lines}: partly on screen but not drawn"
            );
        }
    }
    // The scan's edges may be off by a line; most of the band must rest across the edge.
    assert!(
        across >= 3,
        "{size:?} hidden {hidden}: non-vacuity: only {across} of {band:?} rest across the top edge"
    );
}

#[test]
fn top_edge_band_rests_at_the_true_bottom_900() {
    band_rests_at_the_true_bottom(SIZES[0], false);
}

#[test]
fn top_edge_band_rests_at_the_true_bottom_1500() {
    band_rests_at_the_true_bottom(SIZES[1], false);
}

/// The same for a file named in a shell command: before the fix it was drawn at full size on
/// screen and as nothing off screen, the biggest bounce of all.
#[test]
fn top_edge_band_hidden_if_missing_rests_at_the_true_bottom_900() {
    band_rests_at_the_true_bottom(SIZES[0], true);
}

#[test]
fn top_edge_band_hidden_if_missing_rests_at_the_true_bottom_1500() {
    band_rests_at_the_true_bottom(SIZES[1], true);
}

/// A regression check, not the bounce guard: this chat passes on the unfixed code too (no image
/// happens to rest across the top edge).

#[test]
fn report_like_chat_rests_at_the_true_bottom() {
    for size in SIZES {
        let mut h = harness(report_chat(), size);
        let frames = away_and_back(&mut h);
        assert_still_and_visible(&frames, &format!("report chat {size:?}"));
    }
}

/// A screenshot never drawn before, across the top edge while the chat is pinned to the bottom
/// (the chat opens there): it changes size once at most (when it first loads), never again.
#[test]
fn never_seen_image_at_the_top_edge_changes_size_once() {
    let size = SIZES[0];
    let band = top_edge_band(size, false);
    let lines = band[band.len() / 2];
    let mut h = harness(agent(sweep_items(lines, false)), size);
    let frames: Vec<Frame> = (0..40).map(|_| frame(&mut h, END)).collect();
    let heights: Vec<Option<i32>> = frames
        .iter()
        .map(|f| f.shot.map(|s| s.height().round() as i32))
        .collect();
    let mut changes = heights.clone();
    changes.dedup();
    assert!(changes.len() <= 2, "more than one size change: {heights:?}");
    assert_still_and_visible(&frames[frames.len() - 30..], "never-seen image");
}

/// Follow-the-bottom: at the bottom, a new message is followed into view; after scrolling up, a
/// new message does not pull the view down.
#[test]
fn follows_the_bottom_until_the_human_scrolls_up() {
    let mut h = harness(report_chat(), SIZES[0]);
    for _ in 0..6 {
        frame(&mut h, END);
    }
    h.state_mut().vm.projects[0].agents[0]
        .items
        .push(ChatItem::Assistant {
            markdown: "zz-new-one".into(),
            images: Vec::new(),
        });
    let mut f = frame(&mut h, "zz-new-one");
    for _ in 0..5 {
        f = frame(&mut h, "zz-new-one");
    }
    assert!(
        f.end <= f.view.bottom() && f.end > f.view.top(),
        "a new message at the bottom is followed into view: {f:?}"
    );

    for _ in 0..6 {
        wheel(&mut h, 120.0);
        frame(&mut h, "zz-new-one");
        frame(&mut h, "zz-new-one");
    }
    h.state_mut().vm.projects[0].agents[0]
        .items
        .push(ChatItem::Assistant {
            markdown: "zz-new-two".into(),
            images: Vec::new(),
        });
    for _ in 0..5 {
        f = frame(&mut h, "zz-new-two");
    }
    assert!(
        f.end > f.view.bottom(),
        "scrolled up: a new message does not pull the view down: {f:?}"
    );
}

/// An image the cache dropped and is loading again keeps its size meanwhile: no frame shows the
/// 120x90 stand-in. A fresh background cache stands in for the drop; its first frame is always
/// still loading (decodes are only taken at the start of the next frame).
#[test]
fn reloading_image_keeps_its_size() {
    let size = SIZES[0];
    let band = top_edge_band(size, false);
    let lines = band[band.len() / 2];
    let mut h = harness(agent(sweep_items(lines, false)), size);
    for _ in 0..6 {
        frame(&mut h, END);
    }
    let shown = frame(&mut h, END).shot.expect("screenshot drawn").size();
    assert_eq!(
        shown.y.round(),
        160.0,
        "non-vacuity: the real size is on screen"
    );
    h.state_mut().images = ImageCache::background();
    let mut sizes = Vec::new();
    let start = std::time::Instant::now();
    while start.elapsed() < std::time::Duration::from_secs(10) {
        sizes.push(frame(&mut h, END).shot.map(|s| s.size()));
        if h.state().images.resident().0 > 0 && sizes.len() >= 3 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert!(
        h.state().images.resident().0 > 0,
        "non-vacuity: the image loaded again: {} frames in {:?}, sizes {sizes:?}",
        sizes.len(),
        start.elapsed()
    );
    assert!(
        sizes.iter().all(|s| *s == Some(shown)),
        "the size changed while reloading: {sizes:?}"
    );
}

/// A wrapping row of five wide screenshots (two per line) in a pasted message (right-to-left), a
/// tool card, or a shell command's files, then `lines` code lines and the last line.
fn wrapped_row(kind: &str, lines: usize) -> Vec<ChatItem> {
    let shot = picture("shot.png", 1600, 900);
    let images: Vec<Image> = (0..5)
        .map(|i| Image {
            hide_if_missing: kind == "hidden",
            ..file(&shot, &format!("/home/user/shots/row{i}.png"))
        })
        .collect();
    let mut items = long_chat(8);
    items.push(match kind {
        "user" => ChatItem::User {
            text: "five shots".into(),
            images,
        },
        _ => ChatItem::ToolCall {
            summary: "Ran make-shots".into(),
            input: "{}".into(),
            output: None,
            is_error: false,
            images,
            sent: None,
        },
    });
    let body: String = (0..lines).map(|i| format!("line {i}\n")).collect();
    items.push(ChatItem::Assistant {
        markdown: format!("```\n{body}```\n\n{END}"),
        images: Vec::new(),
    });
    items
}

/// Wheel through the whole chat in small steps, up then down, so every image of the row crosses
/// both edges of the view: every image that overlaps the view is drawn, never a held blank spot.
#[test]
fn every_image_of_a_wrapping_row_that_shows_is_drawn() {
    // Every kind and size is checked (not stop-at-first): a failure names each one.
    let mut not_drawn = Vec::new();
    for kind in ["user", "tool", "hidden"] {
        for size in SIZES {
            // Enough text after the row that the view can carry it past the TOP edge, where a wrong
            // probe misses it (at the bottom edge a wrong probe only loads early).
            let lines = if size[1] > 1000.0 { 80 } else { 20 };
            let mut h = harness(agent(wrapped_row(kind, lines)), size);
            for _ in 0..6 {
                frame(&mut h, END);
            }
            let mut checked = 0;
            for dy in [37.0, -37.0] {
                for step in 0..140 {
                    wheel(&mut h, dy);
                    let f = frame(&mut h, END);
                    for i in 0..5 {
                        let name = format!("image row{i}.png");
                        let Some(r) = h.query_by_label_contains(&name).map(|n| n.rect()) else {
                            continue;
                        };
                        if r.bottom().min(f.view.bottom()) - r.top().max(f.view.top()) > 1.0 {
                            checked += 1;
                            if h.query_by_label(&name).is_none()
                                && !not_drawn.iter().any(|(k, s, _)| *k == kind && *s == size)
                            {
                                not_drawn.push((
                                    kind,
                                    size,
                                    format!(
                                        "dy {dy} step {step}: {name} at {r:?}, view {:?}",
                                        f.view
                                    ),
                                ));
                            }
                        }
                    }
                }
            }
            // Non-vacuity: images were on screen, and the row really wraps (more than one line).
            assert!(
                checked > 100,
                "{kind} {size:?}: only {checked} on-screen checks"
            );
            let row_tops: std::collections::BTreeSet<i32> = (0..5)
                .filter_map(|i| {
                    h.query_by_label_contains(&format!("image row{i}.png"))
                        .map(|n| n.rect().top().round() as i32)
                })
                .collect();
            assert!(
                row_tops.len() >= 3,
                "{kind} {size:?}: the row does not wrap: {row_tops:?}"
            );
        }
    }
    assert!(
        not_drawn.is_empty(),
        "on screen but not drawn: {not_drawn:#?}"
    );
}
