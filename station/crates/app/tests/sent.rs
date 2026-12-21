//! The side panel's Sent tab: the pictures an agent gave the human, newest first, the
//! newest large. Image files are generated into cargo's target tmp dir; the paths SHOWN are fixed
//! strings. Fixtures are invented (no log values).

use std::path::PathBuf;

use egui::{Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::images::ImageCache;
use observatory_app::model::{
    Agent, ChatItem, Image, ImageSrc, Project, Role, Sent, SentPicture, Status, ViewModel,
};
use observatory_app::pages::Tab;
use observatory_app::sent::{FULL_SIZE_LABEL, empty_text, newest_first, of_item, tab_label};
use observatory_app::view::row_label;
use observatory_app::{Clock, ObservatoryApp};

const NOW: i64 = 1_796_000_000;

fn dir() -> PathBuf {
    let d = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("tmp-sent");
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// A w×h gradient saved as `name` (written aside, then renamed: tests run in parallel).
fn picture(name: &str, w: u32, h: u32, tint: [u8; 3]) -> String {
    let p = dir().join(name);
    let img = image::RgbImage::from_fn(w, h, |x, y| {
        image::Rgb([
            (tint[0] as u32 * x / w.max(1)) as u8,
            (tint[1] as u32 * y / h.max(1)) as u8,
            tint[2],
        ])
    });
    let tmp = dir().join(format!("tmp-{:?}-{name}", std::thread::current().id()));
    img.save(&tmp).unwrap();
    std::fs::rename(&tmp, &p).unwrap();
    p.to_string_lossy().into_owned()
}

/// An image on disk at `real`, shown as `/home/user/proj/<name>`.
fn on_disk(real: &str, name: &str) -> Image {
    Image {
        src: ImageSrc::File(real.into()),
        name: name.into(),
        path: Some(format!("/home/user/proj/{name}")),
        hide_if_missing: false,
    }
}

/// A file that does not exist.
fn gone(name: &str) -> Image {
    let p = format!("/nonexistent/proj/{name}");
    Image {
        src: ImageSrc::File(p.clone()),
        name: name.into(),
        path: Some(p),
        hide_if_missing: false,
    }
}

/// Sent with `SendUserFile` `ago` seconds before NOW.
fn sent(image: Image, ago: i64, caption: Option<&str>) -> SentPicture {
    SentPicture {
        image,
        time: Some(NOW - ago),
        caption: caption.map(str::to_owned),
        sent_file: true,
    }
}

/// Named in a reply (hidden when missing, as the live mapping marks it).
fn named(image: Image, ago: i64, caption: &str) -> SentPicture {
    SentPicture {
        image: Image {
            hide_if_missing: true,
            ..image
        },
        time: Some(NOW - ago),
        caption: Some(caption.into()),
        sent_file: false,
    }
}

fn agent(name: &str, role: Role, sent: Vec<SentPicture>) -> Agent {
    Agent {
        name: name.into(),
        role,
        status: Status::Idle,
        last_activity: Some(NOW - 30),
        model: None,
        permission_mode: None,
        turn_started: None,
        items: vec![ChatItem::Assistant {
            markdown: format!("{name} here."),
            images: Vec::new(),
        }],
        pages: vec![],
        sent,
        target: Default::default(),
        question: None,
    }
}

/// Lead: c (sent, newest), b (in a reply), a (sent, oldest). Ada: one picture newer than all of
/// Lead's. Bo: none.
fn model() -> ViewModel {
    let a = picture("a.png", 300, 200, [255, 120, 40]);
    let b = picture("b.png", 200, 300, [40, 200, 255]);
    let c = picture("c.png", 400, 250, [200, 255, 60]);
    let ada = picture("ada.png", 240, 240, [255, 255, 255]);
    ViewModel {
        projects: vec![Project {
            name: "my-app".into(),
            agents: vec![
                agent(
                    "Lead",
                    Role::Seat,
                    vec![
                        sent(on_disk(&c, "c.png"), 60, Some("Third render, side view.")),
                        named(on_disk(&b, "b.png"), 600, "The second one is at b.png."),
                        sent(on_disk(&a, "a.png"), 3_600, None),
                    ],
                ),
                agent(
                    "Ada",
                    Role::Sibling,
                    vec![sent(on_disk(&ada, "ada.png"), 30, Some("From Ada."))],
                ),
                agent("Bo", Role::Sibling, vec![]),
            ],
            gallery: None,
        }],
        note: None,
    }
}

/// The app with the panel open on the Sent tab (inline image decoding: deterministic frames).
fn harness_for(vm: ViewModel) -> Harness<'static, ObservatoryApp> {
    let mut app = ObservatoryApp::new(vm, Clock::Fixed(NOW));
    app.images = ImageCache::inline();
    app.pages.open = true;
    app.pages.tab = Tab::Sent;
    let mut h = Harness::builder()
        .with_size(vec2(1280.0, 900.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    h
}

fn has(h: &Harness<'_, ObservatoryApp>, label: &str) -> bool {
    h.query_by_label(label).is_some()
}

fn top(h: &Harness<'_, ObservatoryApp>, label: &str) -> f32 {
    h.get_by_label(label).rect().top()
}

/// Puts `p` first (newest) in Lead's list, as a live update would.
fn arrive(h: &mut Harness<'_, ObservatoryApp>, p: SentPicture) {
    h.state_mut().vm.projects[0].agents[0].sent.insert(0, p);
    h.run();
}

#[test]
fn the_tab_counts_the_pictures_and_shows_the_newest_large_then_the_older_ones() {
    let h = harness_for(model());
    h.get_by_label(&tab_label(3));
    assert!(has(&h, "large c.png"), "the newest is the large one");
    h.get_by_label("Third render, side view.");
    assert!(
        top(&h, "large c.png") < top(&h, "image b.png"),
        "older pictures under the large one"
    );
    assert!(
        top(&h, "image b.png") < top(&h, "image a.png"),
        "newest first"
    );
    assert!(!has(&h, "image c.png"), "the large one is not listed again");
}

#[test]
fn a_click_on_an_older_picture_makes_it_the_large_one() {
    let mut h = harness_for(model());
    h.get_by_label("image a.png").click();
    h.run();
    assert!(has(&h, "large a.png"));
    assert!(!has(&h, "large c.png"));
    assert!(has(&h, "image c.png"), "the newest moves into the list");
    assert!(h.state().images.open.is_none(), "a pick is not the viewer");
}

#[test]
fn a_new_picture_takes_over_unless_the_human_picked_one() {
    let d = picture("d.png", 300, 300, [10, 10, 200]);
    let e = picture("e.png", 320, 180, [200, 10, 10]);
    let mut h = harness_for(model());
    arrive(&mut h, sent(on_disk(&d, "d.png"), 5, Some("Just now.")));
    assert!(
        has(&h, "large d.png"),
        "nothing picked: the newest is large"
    );
    h.get_by_label(&tab_label(4));
    h.get_by_label("image b.png").click();
    h.run();
    assert!(has(&h, "large b.png"));
    arrive(&mut h, named(on_disk(&e, "e.png"), 1, "And e.png."));
    assert!(
        has(&h, "large b.png"),
        "the pick is kept when a new picture arrives"
    );
    assert!(has(&h, "image e.png"), "the new one is listed");
    h.get_by_label(&tab_label(5));
}

#[test]
fn whole_project_lists_every_agent_with_its_name() {
    let mut h = harness_for(model());
    h.get_by_label("Whole project").click();
    h.run();
    h.get_by_label(&tab_label(4));
    assert!(has(&h, "large ada.png"), "the project's newest");
    let n = |t: &str| h.query_all_by_label_contains(t).count();
    assert_eq!(
        n("Ada  ·  sent"),
        1,
        "the large one, labeled with its agent"
    );
    assert_eq!(n("Lead  ·  sent"), 2, "c and a");
    assert_eq!(n("Lead  ·  in a reply"), 1, "b");
}

#[test]
fn an_agent_without_pictures_shows_the_empty_text() {
    let mut h = harness_for(model());
    let bo = model().projects[0].agents[2].clone();
    h.get_by_label(&row_label(&bo, NOW)).click();
    h.run();
    h.get_by_label(&tab_label(0));
    h.get_by_label(&empty_text("Bo", false));
}

#[test]
fn missing_files_follow_the_chat() {
    let a = picture("a.png", 300, 200, [255, 120, 40]);
    let mut vm = model();
    vm.projects[0].agents[0].sent = vec![
        named(gone("reply-gone.png"), 10, "It was at reply-gone.png."),
        sent(gone("sent-gone.png"), 20, Some("Sent, then deleted.")),
        sent(on_disk(&a, "a.png"), 30, None),
    ];
    let h = harness_for(vm);
    assert_eq!(
        h.query_all_by_label_contains("reply-gone.png").count(),
        0,
        "a reply's missing picture drops out"
    );
    assert!(
        has(&h, "image unavailable /nonexistent/proj/sent-gone.png"),
        "a sent picture that is gone shows as unavailable (here: the large one)"
    );
    h.get_by_label("image a.png");
    h.get_by_label(&tab_label(2));
}

#[test]
fn the_large_picture_opens_the_same_viewer() {
    let mut h = harness_for(model());
    h.get_by_label("large c.png").click();
    h.run();
    assert_eq!(
        h.state().images.open.as_ref().map(|i| i.name.clone()),
        Some("c.png".into()),
        "a click on the large picture opens the viewer"
    );
    h.state_mut().images.close();
    h.run();
    h.get_by_label(FULL_SIZE_LABEL).click();
    h.run();
    let open = h.state().images.open.clone().expect("viewer open");
    assert_eq!(open.name, "c.png", "so does View full size");
    assert!(
        h.state().images.resident().1,
        "the viewer's full-size image"
    );
}

#[test]
fn the_large_picture_and_an_open_viewer_do_not_reload_each_other() {
    let mut h = harness_for(model());
    // The viewer on another picture than the large one (as a chat thumbnail click would).
    let b = h.state().vm.projects[0].agents[0].sent[1].image.clone();
    h.state_mut().images.open = Some(b);
    h.run();
    let warm = h.state().images.big_loads();
    assert!(
        warm >= 2,
        "non-vacuity: the large and the full-size image loaded ({warm})"
    );
    for _ in 0..5 {
        h.step();
    }
    // The work counter first: a slot shared by the two reloads every frame, and the state at a
    // frame's end can still look settled (memory: count work, not state).
    assert_eq!(
        h.state().images.big_loads(),
        warm,
        "settled frames load nothing again"
    );
    assert!(h.state().images.large_resident() && h.state().images.resident().1);
    assert!(has(&h, "large c.png"));
}

/// (name, time, caption, sent with SendUserFile, hidden when missing).
type Row<'a> = (&'a str, Option<i64>, Option<&'a str>, bool, bool);

#[test]
fn one_entry_per_file_the_newest_time_and_the_sent_caption_kept() {
    let x = |hide| Image {
        src: ImageSrc::File("/home/user/proj/x.png".into()),
        name: "x.png".into(),
        path: Some("/home/user/proj/x.png".into()),
        hide_if_missing: hide,
    };
    let y = Image {
        src: ImageSrc::File("/home/user/proj/y.png".into()),
        name: "y.png".into(),
        path: Some("/home/user/proj/y.png".into()),
        hide_if_missing: true,
    };
    let call = ChatItem::ToolCall {
        summary: "Sent 1 file".into(),
        input: String::new(),
        output: None,
        is_error: false,
        images: vec![x(false)],
        sent: Some(Sent {
            caption: Some("The x render.".into()),
            others: vec![],
        }),
    };
    let reply = ChatItem::Assistant {
        markdown: "## Done\n\nHere is /home/user/proj/x.png and y.png.".into(),
        images: vec![x(true), y.clone()],
    };
    let other_tool = ChatItem::ToolCall {
        summary: "Read x.png".into(),
        input: String::new(),
        output: None,
        is_error: false,
        images: vec![x(false)],
        sent: None,
    };
    assert!(
        of_item(&other_tool, Some(1)).is_empty(),
        "only sent and named pictures"
    );
    let list = newest_first(vec![of_item(&call, Some(100)), of_item(&reply, Some(200))]);
    let got: Vec<Row> = list
        .iter()
        .map(|p| {
            (
                p.image.name.as_str(),
                p.time,
                p.caption.as_deref(),
                p.sent_file,
                p.image.hide_if_missing,
            )
        })
        .collect();
    assert_eq!(
        got,
        [
            ("x.png", Some(200), Some("The x render."), true, false),
            ("y.png", Some(200), Some("Done"), false, true),
        ]
    );
}

#[test]
fn the_large_picture_is_freed_when_the_tab_is_not_shown() {
    let mut h = harness_for(model());
    assert!(
        h.state().images.large_resident(),
        "non-vacuity: held while shown"
    );
    h.get_by_label("Pages tab").click();
    h.run();
    assert!(!h.state().images.large_resident(), "freed on another tab");
    h.get_by_label(&tab_label(3)).click();
    h.run();
    assert!(h.state().images.large_resident(), "loaded again when shown");
}

#[test]
fn whole_project_merges_one_file_across_agents_and_keeps_the_sent_rules() {
    // Lead sent shared.png (now gone); Ada later only named it in a reply.
    let mut vm = model();
    vm.projects[0].agents[0].sent = vec![sent(gone("shared.png"), 100, Some("Lead's caption."))];
    vm.projects[0].agents[1].sent = vec![named(gone("shared.png"), 50, "Ada mentions shared.png.")];
    let mut h = harness_for(vm);
    h.get_by_label("Whole project").click();
    h.run();
    h.get_by_label(&tab_label(1));
    assert!(
        has(&h, "image unavailable /nonexistent/proj/shared.png"),
        "a sent picture that is gone stays, as unavailable"
    );
    h.get_by_label("Lead's caption.");
    assert_eq!(
        h.query_all_by_label_contains("Lead  ·  sent").count(),
        1,
        "labeled with the agent that sent it"
    );
}

/// Lead as in [`model`]; Ada also named Lead's a.png in a reply, long ago.
fn shared_a() -> ViewModel {
    let a = picture("a.png", 300, 200, [255, 120, 40]);
    let mut vm = model();
    vm.projects[0].agents[1]
        .sent
        .push(named(on_disk(&a, "a.png"), 9_000, "Ada saw a.png."));
    vm
}

#[test]
fn the_pick_resets_on_another_agent() {
    let mut h = harness_for(shared_a());
    h.get_by_label("image a.png").click();
    h.run();
    assert!(has(&h, "large a.png"), "picked on Lead");
    let ada = h.state().vm.projects[0].agents[1].clone();
    h.get_by_label(&row_label(&ada, NOW)).click();
    h.run();
    assert!(
        has(&h, "large ada.png"),
        "Ada's newest, though Ada's list also holds the picked file"
    );
}

#[test]
fn the_pick_resets_when_whole_project_is_toggled() {
    let mut h = harness_for(shared_a());
    h.get_by_label("image a.png").click();
    h.run();
    assert!(has(&h, "large a.png"));
    h.get_by_label("Whole project").click();
    h.run();
    assert!(
        has(&h, "large ada.png"),
        "the project's newest, not the old pick"
    );
}
