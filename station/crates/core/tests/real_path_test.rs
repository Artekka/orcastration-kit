//! `real` (a picture's path with symlinks resolved, set by the bridge) rides beside
//! the written `path` on `ImageRef::File` and `GalleryItem`; serde-default, sent only when set.
//! Core never fills it. Synthetic lines and paths.

use observatory_core::ImageRef;
use observatory_core::session::{ItemKind, Session};
use observatory_core::wire::{Frame, GalleryItem};

fn reply_line(uuid: &str, text: &str) -> String {
    format!(
        r#"{{"type":"assistant","uuid":"{uuid}","timestamp":"2026-11-23T20:00:02.000Z","message":{{"id":"m-{uuid}","content":[{{"type":"text","text":"{text}"}}]}}}}"#
    )
}

fn reply_images(s: &Session) -> Vec<ImageRef> {
    s.items
        .iter()
        .flat_map(|i| match &i.kind {
            ItemKind::AssistantText { images, .. } => images.clone(),
            _ => vec![],
        })
        .collect()
}

#[test]
fn frames_without_real_still_parse_and_core_never_sets_it() {
    let g = r#"{"frame":"gallery","project":"p","total":1,"items":[{"path":"/a/b.png","mtime_ms":1,"size":2}]}"#;
    let Frame::Gallery { items, .. } = Frame::from_line(g).unwrap() else {
        panic!("not a gallery")
    };
    assert_eq!(items[0].real, None);
    let r: ImageRef = serde_json::from_str(r#"{"source":"file","path":"/a/b.png"}"#).unwrap();
    assert_eq!(r, ImageRef::file("/a/b.png"));
    let s = Session::from_lines(
        "-home-user-my-app",
        "rp-1",
        [reply_line("u1", "see /home/user/shots/a.png")]
            .iter()
            .map(String::as_str),
    );
    let imgs = reply_images(&s);
    assert_eq!(imgs.len(), 1, "non-vacuity: the reply names one picture");
    assert!(matches!(&imgs[0], ImageRef::File { real: None, .. }));
}

#[test]
fn real_goes_on_the_wire_only_when_set_and_round_trips() {
    let plain = serde_json::to_string(&ImageRef::file("/a/b.png")).unwrap();
    assert!(!plain.contains("real"), "{plain}");
    let linked = ImageRef::File {
        path: "/home/u/link/b.png".into(),
        real: Some("/data/real/b.png".into()),
    };
    let line = serde_json::to_string(&linked).unwrap();
    assert!(line.contains(r#""real":"/data/real/b.png""#), "{line}");
    assert_eq!(serde_json::from_str::<ImageRef>(&line).unwrap(), linked);
    assert_eq!(
        linked.path(),
        Some("/home/u/link/b.png"),
        "the shown path stays the written one"
    );

    let item = |real: Option<&str>| GalleryItem {
        path: "/home/u/link/c.png".into(),
        real: real.map(str::to_owned),
        mtime_ms: 1,
        size: 2,
    };
    let g = |real| Frame::Gallery {
        project: "p".into(),
        total: 1,
        items: vec![item(real)],
    };
    assert!(!g(None).to_line().contains("real"));
    let f = g(Some("/data/real/c.png"));
    assert_eq!(Frame::from_line(&f.to_line()).unwrap(), f);
}

#[test]
fn for_each_file_mut_visits_every_named_file_in_sessions_patches_and_galleries() {
    let s = Session::from_lines(
        "-home-user-my-app",
        "rp-2",
        [
            reply_line("u1", "see /home/user/a.png and /home/user/b.glb"),
            reply_line("u2", "no pictures here"),
        ]
        .iter()
        .map(String::as_str),
    );
    let mut seen = Vec::new();
    let mut full = Frame::Session {
        project: "my-app".into(),
        session: Box::new(s.clone()),
    };
    full.for_each_file_mut(&mut |p, real| {
        seen.push(p.to_owned());
        *real = Some(format!("/real{p}"));
    });
    assert_eq!(seen, ["/home/user/a.png", "/home/user/b.glb"]);
    let Frame::Session { session, .. } = &full else {
        unreachable!()
    };
    assert_eq!(
        reply_images(session)[1],
        ImageRef::File {
            path: "/home/user/b.glb".into(),
            real: Some("/real/home/user/b.glb".into())
        }
    );
    let mut patch = Frame::patch(&s, 0..s.items.len());
    let mut n = 0;
    patch.for_each_file_mut(&mut |_, _| n += 1);
    assert_eq!(n, 2);
    let mut g = Frame::Gallery {
        project: "p".into(),
        total: 1,
        items: vec![GalleryItem {
            path: "/g/x.png".into(),
            real: None,
            mtime_ms: 1,
            size: 1,
        }],
    };
    g.for_each_file_mut(&mut |_, real| *real = Some("/r/x.png".into()));
    let Frame::Gallery { items, .. } = g else {
        unreachable!()
    };
    assert_eq!(items[0].real.as_deref(), Some("/r/x.png"));
}
