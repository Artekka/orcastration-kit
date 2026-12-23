//! A 3D model in the chat and in the Sent tab: a "3D model" tile (name and size),
//! never an image thumbnail; a click opens the model viewer. A sent model that is missing keeps its
//! tile and opens the viewer's card; a model a reply only named is hidden when missing. The models
//! are written here as synthetic `.glb` files (one triangle).

use std::path::PathBuf;

use egui::{Theme, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::Queryable;
use observatory_app::images::ImageCache;
use observatory_app::model::{
    Agent, ChatItem, Image, Project, Role, SentPicture, Status, ViewModel,
};
use observatory_app::pages::Tab;
use observatory_app::sent::tab_label;
use observatory_app::{Clock, ObservatoryApp};
use serde_json::json;

const NOW: i64 = 1_796_000_000;

fn dir() -> PathBuf {
    let d = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("tmp-model-tiles");
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// A one-triangle `.glb` (positions only).
fn triangle_glb() -> Vec<u8> {
    let pos: [[f32; 3]; 3] = [[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]];
    let bin: Vec<u8> = pos.iter().flatten().flat_map(|x| x.to_le_bytes()).collect();
    let doc = json!({
        "asset": {"version": "2.0"},
        "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3",
                       "min": [0.0, 0.0, 0.0], "max": [1.0, 1.0, 0.0]}],
        "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": bin.len()}],
        "buffers": [{"byteLength": bin.len()}],
    });
    let mut js = serde_json::to_vec(&doc).unwrap();
    while !js.len().is_multiple_of(4) {
        js.push(b' ');
    }
    let total = 12 + 8 + js.len() + 8 + bin.len();
    let mut out = Vec::new();
    for v in [
        0x4654_6C67u32,
        2,
        total as u32,
        js.len() as u32,
        0x4E4F_534A,
    ] {
        out.extend_from_slice(&v.to_le_bytes());
    }
    out.extend_from_slice(&js);
    out.extend_from_slice(&(bin.len() as u32).to_le_bytes());
    out.extend_from_slice(&0x004E_4942u32.to_le_bytes());
    out.extend_from_slice(&bin);
    out
}

fn model_file(name: &str) -> String {
    let p = dir().join(name);
    std::fs::write(&p, triangle_glb()).unwrap();
    p.to_string_lossy().into_owned()
}

/// Built the way the app builds it (`Image::from_ref`), so a `.glb` is a model source.
fn image(path: &str, hide_if_missing: bool) -> Image {
    Image {
        hide_if_missing,
        ..Image::from_ref(&observatory_core::ImageRef::file(path), None, None, false)
    }
}

fn vm(items: Vec<ChatItem>, sent: Vec<SentPicture>) -> ViewModel {
    ViewModel {
        projects: vec![Project {
            name: "my-app".into(),
            agents: vec![Agent {
                name: "Ada".into(),
                role: Role::Seat,
                status: Status::Idle,
                last_activity: Some(NOW - 30),
                model: None,
                permission_mode: None,
                turn_started: None,
                items,
                pages: vec![],
                sent,
                target: Default::default(),
                question: None,
                question_pictures: Vec::new(),
            }],
            gallery: None,
        }],
        note: None,
    }
}

fn reply(images: Vec<Image>) -> ChatItem {
    ChatItem::Assistant {
        markdown: "Here it is.".into(),
        images,
    }
}

fn harness(vm: ViewModel, sent_tab: bool) -> Harness<'static, ObservatoryApp> {
    let mut app = ObservatoryApp::new(vm, Clock::Fixed(NOW));
    app.images = ImageCache::inline();
    if sent_tab {
        app.pages.open = true;
        app.pages.tab = Tab::Sent;
    }
    let mut h = Harness::builder()
        .with_size(vec2(1280.0, 900.0))
        .with_theme(Theme::Dark)
        .with_context_setup(ObservatoryApp::install)
        .build_ui_state(|ui, app: &mut ObservatoryApp| app.ui(ui), app);
    h.run();
    h
}

/// Frames until `label` shows (the viewer loads on its own thread).
fn wait_for(h: &mut Harness<'static, ObservatoryApp>, label: &str) {
    for _ in 0..200 {
        if h.query_by_label(label).is_some() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
        h.run_steps(1);
    }
    panic!("{label} never showed");
}

#[test]
fn a_model_in_the_chat_is_a_tile_with_its_size_and_a_click_opens_the_viewer() {
    let p = model_file("box.glb");
    let size = std::fs::metadata(&p).unwrap().len();
    let mut h = harness(vm(vec![reply(vec![image(&p, true)])], vec![]), false);
    assert!(h.query_by_label_contains("image unavailable").is_none());
    h.get_by_label(&format!("3D model box.glb, {size} B"))
        .click();
    h.run();
    wait_for(&mut h, "3D view of box.glb");
    h.get_by_label("Reset view");
}

#[test]
fn a_missing_sent_model_keeps_its_tile_and_opens_the_card() {
    let p = dir().join("gone.glb").to_string_lossy().into_owned();
    let _ = std::fs::remove_file(&p);
    let mut h = harness(vm(vec![reply(vec![image(&p, false)])], vec![]), false);
    h.get_by_label("3D model gone.glb, file not found").click();
    h.run();
    wait_for(&mut h, "File not found.");
}

#[test]
fn a_missing_model_a_reply_only_named_is_hidden() {
    let p = dir().join("never.glb").to_string_lossy().into_owned();
    let _ = std::fs::remove_file(&p);
    let mut h = harness(vm(vec![reply(vec![image(&p, true)])], vec![]), false);
    h.run();
    assert!(h.query_by_label_contains("3D model never.glb").is_none());
}

#[test]
fn the_sent_tab_shows_a_model_large_as_the_viewer() {
    let p = model_file("ship.glb");
    let sent = vec![SentPicture {
        image: image(&p, false),
        time: Some(NOW - 60),
        caption: Some("The ship, baked.".into()),
        sent_file: true,
    }];
    let mut h = harness(vm(vec![reply(vec![])], sent), true);
    h.get_by_label(&tab_label(1));
    wait_for(&mut h, "3D view of ship.glb");
    h.get_by_label("The ship, baked.");
}

/// The Sent tab's large model viewer is made once, kept while the tab draws it, and dropped
/// when the tab is not drawn (the same rule as the large picture).
#[test]
fn the_large_model_viewer_lives_only_while_the_sent_tab_draws_it() {
    let p = model_file("raft.glb");
    let sent = vec![SentPicture {
        image: image(&p, false),
        time: Some(NOW - 60),
        caption: None,
        sent_file: true,
    }];
    let mut h = harness(vm(vec![reply(vec![])], sent), true);
    wait_for(&mut h, "3D view of raft.glb");
    for _ in 0..5 {
        h.run_steps(1);
    }
    assert_eq!(
        h.state().images.large_model_held(),
        (true, 1),
        "made once, kept"
    );
    h.state_mut().pages.open = false;
    for _ in 0..3 {
        h.run_steps(1);
    }
    assert!(
        !h.state().images.large_model_held().0,
        "dropped with the tab"
    );
}

/// Picture or 3D model is decided by the WRITTEN path. A file link `x.glb` whose
/// target is named `blob`: the bridge sends `real` = the blob; it still shows as the model
/// `x.glb` (tile, viewer title) and the viewer loads the blob's bytes.
#[test]
fn a_linked_model_whose_target_has_another_name_still_opens_as_a_model() {
    let real = dir().join("blob");
    std::fs::write(&real, triangle_glb()).unwrap();
    let size = std::fs::metadata(&real).unwrap().len();
    let written = dir().join("link-dir/x.glb").to_string_lossy().into_owned();
    let img = Image {
        hide_if_missing: true,
        ..Image::from_ref(
            &observatory_core::ImageRef::File {
                path: written,
                real: Some(real.to_string_lossy().into_owned()),
            },
            None,
            None,
            false,
        )
    };
    assert_eq!(
        observatory_app::images::model_path(&img.src),
        Some(real.to_string_lossy().as_ref()),
        "a model source that reads the target"
    );
    let mut h = harness(vm(vec![reply(vec![img])], vec![]), false);
    assert!(h.query_by_label_contains("image unavailable").is_none());
    h.get_by_label(&format!("3D model x.glb, {size} B")).click();
    h.run();
    wait_for(&mut h, "3D view of x.glb");
    h.get_by_label("Reset view");
}
