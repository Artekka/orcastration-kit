//! The layout: folded agent-message cards, the side panel's tabs, the resizable sidebar,
//! and reference snapshots of the whole window at 1920×1080 and 1280×800 in both themes
//! (demo data plus invented values).

use egui::{Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::{NodeT, Queryable};
use observatory_app::model::{ChatItem, Project, Role, Status};
use observatory_app::pages::Page;
use observatory_app::pages::{PANEL_DEFAULT, Tab};
use observatory_app::view::{self, SIDEBAR_DEFAULT};
use observatory_app::{ObservatoryApp, demo};

/// One paragraph long enough to wrap at any column width.
const LONG: &str = "While the gate ran I read the three verifier reports again and compared each verdict with the row it names, so nothing in train 3 rests on a report I have not checked myself; the only open item is the empty-list text Sib2 noticed, which I filed as its own small row so it can ship with the next train instead of holding this one back.";

fn app() -> ObservatoryApp {
    let mut app = ObservatoryApp::demo();
    let sel = app.selected.expect("demo selects Orca");
    let now = demo::DEMO_NOW;
    {
        let orca = &mut app.vm.projects[sel.project].agents[sel.agent];
        orca.pages = vec![
            Page {
                url: "https://example.com/p/1".into(),
                title: "Train 3 release notes".into(),
                time: Some(now - 600),
                versions: 2,
                deleted: false,
            },
            Page {
                url: "https://example.com/p/2".into(),
                title: "Replay seek: root cause and fix".into(),
                time: Some(now - 3 * 3600),
                versions: 1,
                deleted: false,
            },
            Page {
                url: "https://example.com/p/3".into(),
                title: "Old draft plan".into(),
                time: Some(now - 2 * 86400),
                versions: 1,
                deleted: true,
            },
        ];
        orca.items.insert(
            7,
            ChatItem::AgentMessage {
                from: "Sib2".into(),
                body: "READ S2-7: **PASS**, consistency-checked only. The stage list sorts by name in every view I opened; I did not re-derive the sort key.\n\nOne nit: the empty-list text still says \"No stages loaded\".".into(),
            },
        );
        orca.items.push(ChatItem::ToolCall {
            summary: "Ran cd ~/replay-viewer && bash scripts/gate.sh --release 2>&1 | tail -20"
                .into(),
            input: "cd ~/replay-viewer && bash scripts/gate.sh --release 2>&1 | tail -20".into(),
            output: Some((1..=20).map(|i| format!("line {i}\n")).collect()),
            is_error: false,
            images: Vec::new(),
            sent: None,
        });
        orca.items.push(ChatItem::ToolCall {
            summary: "Searched fn frame_at".into(),
            input: "{\"pattern\": \"fn frame_at\"}".into(),
            output: Some("src/replay.rs:41".into()),
            is_error: false,
            images: Vec::new(),
            sent: None,
        });
        orca.items.push(ChatItem::Assistant {
            markdown: "The release build passed too. Say **deploy** when you're ready and I'll install it.".into(), images: Vec::new()
        });
        orca.items.push(ChatItem::Assistant {
            markdown: LONG.into(),
            images: Vec::new(),
        });
    }
    let mut home = Project {
        name: "~ (home)".into(),
        agents: Vec::new(),
        gallery: None,
    };
    for (title, ago) in [
        (
            "I am trying to work out why the nightly export keeps timing out on large stages",
            3 * 86400,
        ),
        ("launch two helpers and sort the test files", 8 * 86400),
        ("plan the next round of status page polish", 9 * 86400),
    ] {
        let mut a = demo::orca();
        a.name = title.into();
        a.role = Role::Sibling;
        a.status = Status::Gone;
        a.last_activity = Some(now - ago);
        home.agents.push(a);
    }
    app.vm.projects.push(home);
    app
}

fn harness(size: [f32; 2], theme: Theme) -> Harness<'static, ObservatoryApp> {
    let mut h = Harness::builder()
        .with_size(vec2(size[0], size[1]))
        .with_theme(theme)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app());
    h.run();
    h
}

fn expand_sib3(h: &mut Harness<'_, ObservatoryApp>) {
    h.get_by_label("Message from Sib3").click();
    h.run();
}

// ------------------------------------------------------------------ behavior

#[test]
fn agent_messages_start_folded_and_a_click_unfolds_one() {
    let mut h = harness([1920.0, 1080.0], Theme::Dark);
    let sib3 = "re-ran the seek tests";
    let sib2 = "I did not re-derive the sort key";
    // Folded: only the sender and the first line, cut with "…", painted on the card.
    assert!(
        h.query_by_label_contains(sib3).is_none(),
        "Sib3 starts folded"
    );
    assert!(
        h.query_by_label_contains(sib2).is_none(),
        "Sib2 starts folded"
    );
    expand_sib3(&mut h);
    h.get_by_label_contains(sib3);
    assert!(
        h.query_by_label_contains(sib2).is_none(),
        "only the clicked card unfolds"
    );
    // The human's messages and the agent's replies are never folded.
    h.get_by_label("Assemble train 3 and tell me when it's ready to deploy.");
    h.get_by_label_contains("when you're ready and I'll install it.");
    // A second click folds it again.
    expand_sib3(&mut h);
    assert!(h.query_by_label_contains(sib3).is_none(), "folded again");
}

#[test]
fn the_side_panel_has_pages_and_visuals_tabs_and_closes() {
    let mut h = harness([1920.0, 1080.0], Theme::Dark);
    assert!(!h.state().pages.open);
    h.get_by_label("Pages 3").click();
    h.run();
    assert!(h.state().pages.open);
    assert_eq!(h.state().pages.tab, Tab::Pages);
    h.get_by_label("page Train 3 release notes");
    h.get_by_label("Visuals tab").click();
    h.run();
    assert_eq!(h.state().pages.tab, Tab::Visuals);
    assert!(h.query_by_label("page Train 3 release notes").is_none());
    assert!(
        h.query_all_by_label_contains("visual ").count() > 0,
        "the grid is in the panel"
    );
    // The header's Visuals button on its own tab closes the panel; the × closes it too.
    h.get_by_label("Visuals panel").click();
    h.run();
    assert!(!h.state().pages.open);
    h.get_by_label("Side panel").click();
    h.run();
    assert!(h.state().pages.open, "the toggle reopens it");
    h.get_by_label("Close panel").click();
    h.run();
    assert!(!h.state().pages.open);
}

// Wider by default than the old fixed 250.
const _: () = assert!(SIDEBAR_DEFAULT > 250.0);

/// The x of each "Resize panel" handle (the sidebar's and, when open, the side panel's).
fn handles(h: &Harness<'_, ObservatoryApp>) -> Vec<f32> {
    let mut xs: Vec<f32> = h
        .query_all_by_label("Resize panel")
        .map(|n| n.rect().center().x)
        .collect();
    xs.sort_by(f32::total_cmp);
    xs
}

#[test]
fn sidebar_and_side_panel_are_resizable_at_their_default_widths() {
    let mut h = harness([1920.0, 1080.0], Theme::Dark);
    let xs = handles(&h);
    assert_eq!(xs.len(), 1, "the sidebar's handle: {xs:?}");
    // Default width, give or take the panel's frame and handle.
    assert!(
        (xs[0] - SIDEBAR_DEFAULT).abs() < 16.0,
        "sidebar edge at {} for a default of {SIDEBAR_DEFAULT}",
        xs[0]
    );
    h.get_by_label("Pages 3").click();
    h.run();
    let xs = handles(&h);
    assert_eq!(xs.len(), 2, "plus the side panel's handle: {xs:?}");
    assert!(
        (1920.0 - xs[1] - PANEL_DEFAULT).abs() < 16.0,
        "side panel edge at {} for a default of {PANEL_DEFAULT}",
        xs[1]
    );
}

#[test]
fn the_chat_column_is_150_characters_capped_on_a_wide_pane() {
    assert_eq!(observatory_app::style::COLUMN_CHARS, 150.0);
    let h = harness([1920.0, 1080.0], Theme::Dark);
    let clip = h.state().chat_viewport.expect("chat drawn");
    let para = h.get_by_label(LONG).rect();
    // Wraps (several lines), inside the pane with its side margins, and as wide as the cap:
    // far past the old ~100-character column (about 730 points of 15 pt Inter).
    assert!(para.height() > 40.0, "the paragraph wraps: {para:?}");
    assert!(
        para.left() >= clip.left() + view::CHAT_SIDE_MARGIN - 0.5,
        "{para:?} in {clip:?}"
    );
    assert!(
        para.right() <= clip.right() - view::CHAT_SIDE_MARGIN + 0.5,
        "{para:?} in {clip:?}"
    );
    assert!(
        para.width() > 1000.0,
        "150 characters wide: {}",
        para.width()
    );
    assert!(
        para.width() < clip.width() - 2.0 * view::CHAT_SIDE_MARGIN - 100.0,
        "capped, not filling the {} pane: {}",
        clip.width(),
        para.width()
    );
}

// ------------------------------------------------------------------ snapshots

fn snap(name: &str, size: [f32; 2], theme: Theme, pages: bool) {
    let mut h = harness(size, theme);
    expand_sib3(&mut h);
    if pages {
        h.get_by_label("Pages 3").click();
        h.run();
    }
    h.snapshot(name);
}

#[test]
fn snapshot_layout_1920_dark_with_pages() {
    snap(
        "layout_1920_dark_pages",
        [1920.0, 1080.0],
        Theme::Dark,
        true,
    );
}

#[test]
fn snapshot_layout_1920_light() {
    snap("layout_1920_light", [1920.0, 1080.0], Theme::Light, false);
}

#[test]
fn snapshot_layout_1280_dark() {
    snap("layout_1280_dark", [1280.0, 800.0], Theme::Dark, false);
}

#[test]
fn snapshot_layout_1280_light_with_pages() {
    snap(
        "layout_1280_light_pages",
        [1280.0, 800.0],
        Theme::Light,
        true,
    );
}

// ------------------------------------------------------------------ review fixes

/// A harness that also collects the links the app asks the system to open: egui's `OpenUrl`
/// output commands, read at the end of each frame.
fn harness_with_links(
    app: ObservatoryApp,
    size: [f32; 2],
) -> (
    Harness<'static, ObservatoryApp>,
    std::rc::Rc<std::cell::RefCell<Vec<String>>>,
) {
    let urls = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
    let sink = urls.clone();
    let mut h = Harness::builder()
        .with_size(vec2(size[0], size[1]))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(
            move |ui, app: &mut ObservatoryApp| {
                app.ui(ui);
                ui.ctx().output(|o| {
                    sink.borrow_mut()
                        .extend(o.commands.iter().filter_map(|c| match c {
                            egui::OutputCommand::OpenUrl(u) => Some(u.url.clone()),
                            _ => None,
                        }))
                });
            },
            app,
        );
    h.run();
    (h, urls)
}

#[test]
fn a_link_inside_an_unfolded_card_opens_and_the_card_stays_open() {
    let mut app = app();
    let sel = app.selected.expect("demo selects Orca");
    let items = &mut app.vm.projects[sel.project].agents[sel.agent].items;
    items.push(ChatItem::AgentMessage {
        from: "Lyra".into(),
        // The link is a paragraph of its own, so a click at its center lands on the link.
        body: "Batch notes are ready.\n\n[the contact sheet](https://example.com/sheet)".into(),
    });
    let (mut h, urls) = harness_with_links(app, [1600.0, 900.0]);
    assert!(
        h.query_by_label("the contact sheet").is_none(),
        "folded: the link is not drawn"
    );
    h.get_by_label("Message from Lyra").click();
    h.run();
    h.get_by_label("the contact sheet").click();
    h.run();
    assert_eq!(*urls.borrow(), ["https://example.com/sheet"]);
    h.get_by_label("the contact sheet");
    assert!(
        h.query_by_label_contains("Batch notes").is_some(),
        "the card is still open after the link click"
    );
}

/// The left edges of the sidebar's and (when shown) the side panel's resize handles.
fn edges(h: &Harness<'_, ObservatoryApp>) -> (f32, Option<f32>) {
    let xs = handles(h);
    (xs[0], xs.get(1).copied())
}

/// Every widget lies inside its own pane, horizontally: the top bar between the sidebar and
/// the window's right edge, the side panel's widgets inside the panel, and everything else
/// inside the chat pane. Returns how many widgets were checked in the chat and the panel.
fn assert_panes(h: &Harness<'_, ObservatoryApp>, width: f32, tag: &str) -> (usize, usize) {
    let chat = h.state().chat_viewport.expect("chat drawn");
    let (side, panel) = edges(h);
    let (mut in_chat, mut in_panel) = (0, 0);
    for n in h.query_all_by(|n| n.bounding_box().is_some()) {
        let node = n.accesskit_node();
        let text = node.label().or_else(|| node.value()).unwrap_or_default();
        let r = n.rect();
        if text == "Resize panel" || r.right() <= side + 1.0 || r.width() <= 0.0 {
            continue;
        }
        assert!(
            r.left() >= side - 0.5,
            "{tag}: {text:?} {r:?} left of the sidebar edge {side}"
        );
        assert!(
            r.right() <= width + 0.5,
            "{tag}: {text:?} {r:?} past the window"
        );
        if r.top() < chat.top() - 0.5 {
            continue; // the top bar: checked above
        }
        match panel {
            Some(p) if r.left() >= p - 1.0 => in_panel += 1,
            _ => {
                in_chat += 1;
                assert!(
                    r.left() >= chat.left() - 0.5 && r.right() <= chat.right() + 0.5,
                    "{tag}: {text:?} {r:?} outside the chat pane {chat:?}"
                );
            }
        }
    }
    assert!(in_chat > 10, "{tag}: only {in_chat} chat widgets checked");
    (in_chat, in_panel)
}

#[test]
fn at_900_the_panel_opens_beside_a_chat_that_keeps_its_minimum() {
    let mut h = harness([900.0, 900.0], Theme::Dark);
    h.get_by_label("Pages 3").click();
    for _ in 0..3 {
        h.run();
    }
    let (_, panel) = edges(&h);
    let panel = panel.expect("the panel fits at 900");
    let chat = h.state().chat_viewport.expect("chat drawn");
    assert!(
        panel - chat.left() >= observatory_app::pages::CHAT_MIN - 40.0,
        "the chat keeps about {} beside the panel: {chat:?}, panel at {panel}",
        observatory_app::pages::CHAT_MIN
    );
    let (_, in_panel) = assert_panes(&h, 900.0, "900 + panel");
    assert!(in_panel > 3, "only {in_panel} panel widgets checked");
    h.get_by_label("Send to Orca");
}

#[test]
fn at_720_there_is_no_room_for_the_panel_and_nothing_breaks() {
    let mut h = harness([720.0, 900.0], Theme::Dark);
    h.get_by_label("Pages 3").click(); // disabled: no room, nothing happens
    h.get_by_label("Side panel").click();
    for _ in 0..3 {
        h.run();
    }
    assert_eq!(edges(&h).1, None, "no side panel at 720");
    for b in ["Pages 3", "Visuals panel", "Side panel"] {
        assert!(
            h.get_by_label(b).accesskit_node().is_disabled(),
            "{b} is off without room"
        );
    }
    assert_panes(&h, 720.0, "720");
    // Opened earlier at a wider size, the panel hides at 720 and comes back when widened.
    let mut h = harness([1280.0, 800.0], Theme::Dark);
    h.get_by_label("Pages 3").click();
    h.run();
    h.set_size(vec2(720.0, 800.0));
    for _ in 0..3 {
        h.run();
    }
    assert_eq!(edges(&h).1, None, "hidden at 720");
    assert_panes(&h, 720.0, "720 after 1280");
    h.set_size(vec2(1280.0, 800.0));
    for _ in 0..3 {
        h.run();
    }
    assert!(edges(&h).1.is_some(), "back at 1280");
}

fn thinking_width(h: &Harness<'_, ObservatoryApp>) -> f32 {
    h.get_by_label("Show thinking").rect().width()
}

#[test]
fn header_labels_show_whenever_they_fit_and_drop_just_below() {
    let mut h = harness([1600.0, 900.0], Theme::Dark);
    let need = h.state().header_full_width;
    let side = edges(&h).0;
    assert!(need > 500.0, "the measured need is real: {need}");
    // The top bar's own margins: 18 each side.
    let fits = (side + 36.0 + need + 12.0).ceil();
    let tight = (side + 36.0 + need - 12.0).floor();
    assert!(
        fits <= 1100.0,
        "labels show on a 1100 window (need {need}, side {side})"
    );
    for (w, labeled) in [(fits, true), (tight, false), (1100.0, true), (1600.0, true)] {
        h.set_size(vec2(w, 900.0));
        for _ in 0..3 {
            h.run();
        }
        let tw = thinking_width(&h);
        assert_eq!(tw > 60.0, labeled, "window {w}: Thinking button {tw} wide");
    }
}

#[test]
fn compact_header_buttons_say_their_label_as_a_tooltip() {
    let mut h = Harness::builder()
        .with_size(vec2(760.0, 900.0))
        .with_theme(Theme::Dark)
        .with_context_setup(|ctx| {
            ObservatoryApp::install(ctx);
            ctx.all_styles_mut(|s| s.interaction.tooltip_delay = 0.0);
        })
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app());
    h.run();
    assert!(thinking_width(&h) < 40.0, "compact at 760");
    assert!(
        h.query_by_label("Thinking").is_none(),
        "no tooltip before hovering"
    );
    h.get_by_label("Show thinking").hover();
    for _ in 0..3 {
        h.run();
    }
    h.get_by_label("Thinking");
}

/// Drag the handle at `from` to `to` (x only) and let the layout settle.
fn drag(h: &mut Harness<'_, ObservatoryApp>, from: f32, to: f32) {
    let y = 400.0;
    h.hover_at(egui::pos2(from, y));
    h.run();
    h.drag_at(egui::pos2(from, y));
    h.run();
    for x in [from + (to - from) / 2.0, to] {
        h.hover_at(egui::pos2(x, y));
        h.run();
    }
    h.drop_at(egui::pos2(to, y));
    for _ in 0..3 {
        h.run();
    }
}

#[test]
fn sidebar_and_panel_drags_stop_at_their_limits() {
    use observatory_app::pages::{PANEL_MAX, PANEL_MIN};
    use observatory_app::view::{SIDEBAR_MAX, SIDEBAR_MIN};
    let mut h = harness([1920.0, 1080.0], Theme::Dark);
    h.get_by_label("Pages 3").click();
    h.run();
    let near = |a: f32, b: f32| (a - b).abs() < 16.0;
    // Sidebar: far left, then far right.
    let side = edges(&h).0;
    drag(&mut h, side, 10.0);
    let side = edges(&h).0;
    assert!(near(side, SIDEBAR_MIN), "sidebar min: edge at {side}");
    drag(&mut h, side, 900.0);
    let side = edges(&h).0;
    assert!(near(side, SIDEBAR_MAX), "sidebar max: edge at {side}");
    // Side panel: far left (widest; the chat keeps far more than its minimum at 1920),
    // then far right.
    let p = edges(&h).1.expect("panel open");
    drag(&mut h, p, side + 20.0);
    let p = edges(&h).1.expect("panel open");
    assert!(
        near(1920.0 - p, PANEL_MAX),
        "panel max: width {}",
        1920.0 - p
    );
    drag(&mut h, p, 1915.0);
    let p = edges(&h).1.expect("panel open");
    assert!(
        near(1920.0 - p, PANEL_MIN),
        "panel min: width {}",
        1920.0 - p
    );
}

fn settle(h: &mut Harness<'_, ObservatoryApp>) {
    for _ in 0..3 {
        h.run();
    }
}

#[test]
fn a_narrow_window_squeezes_the_panel_and_widening_gives_back_the_users_width() {
    let mut h = harness([1920.0, 1080.0], Theme::Dark);
    h.get_by_label("Pages 3").click();
    settle(&mut h);
    let width = |h: &Harness<'_, ObservatoryApp>| 1920.0 - edges(h).1.expect("panel shown");
    // The user drags the panel to about 700.
    let p = edges(&h).1.expect("panel shown");
    drag(&mut h, p, 1920.0 - 700.0);
    let chosen = width(&h);
    assert!((chosen - 700.0).abs() < 16.0, "dragged to {chosen}");
    assert!(
        (h.state().pages.width - chosen).abs() < 16.0,
        "kept as the user's width"
    );
    // 1100 wide: room for 1100 − 290 − 320 = 490 at most, so it is drawn narrower...
    h.set_size(vec2(1100.0, 1080.0));
    settle(&mut h);
    let squeezed = 1100.0 - edges(&h).1.expect("panel shown at 1100");
    assert!(squeezed < chosen - 150.0, "squeezed to {squeezed}");
    // ...and back at 1920 it is the user's width again, not the squeezed one.
    h.set_size(vec2(1920.0, 1080.0));
    settle(&mut h);
    let back = width(&h);
    assert!(
        (back - chosen).abs() < 2.0,
        "restored {back}, chosen {chosen}"
    );
}
