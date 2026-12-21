//! Files an agent sends the human (`SendUserFile`). Fixture: `synthetic_sent_files.jsonl`,
//! written from invented values (see `fixtures/README.md`). Expected paths are literals derived
//! by hand from the fixture lines.

use observatory_core::session::{ImageRef, ToolCall};
use observatory_core::{ItemKind, SentFiles, Session};

const SENT: &str = include_str!("fixtures/synthetic_sent_files.jsonl");

fn parse() -> Session {
    let mut s = Session::new("-home-user-proj", "sent-1");
    s.home = Some("/home/user".into());
    for l in SENT.lines() {
        s.push_line(l);
    }
    s
}

fn call<'a>(s: &'a Session, id: &str) -> &'a ToolCall {
    s.items
        .iter()
        .find_map(|i| match &i.kind {
            ItemKind::ToolCall(c) if c.id == id => Some(c),
            _ => None,
        })
        .unwrap_or_else(|| panic!("no call {id}"))
}

fn files(c: &ToolCall) -> Vec<&str> {
    c.images
        .iter()
        .map(|r| match r {
            ImageRef::File { path } => path.as_str(),
            other => panic!("not a named file: {other:?}"),
        })
        .collect()
}

#[test]
fn one_picture_with_its_caption_survives_the_text_only_result() {
    let s = parse();
    let c = call(&s, "su1");
    assert!(c.result.is_some(), "the result was attached");
    assert_eq!(
        files(c),
        ["/home/user/proj/out/one.png"],
        "the text-only result does not replace the named picture"
    );
    assert_eq!(
        c.sent,
        Some(Box::new(SentFiles {
            caption: Some("The first render, front view.".into()),
            others: vec![],
        }))
    );
    assert_eq!(c.summary, "Sent 1 file");
}

#[test]
fn two_pictures_keep_their_order_and_resolve_relative_and_home_paths() {
    let s = parse();
    let c = call(&s, "su2");
    assert_eq!(
        files(c),
        [
            "/home/user/proj/shots/two-a.jpg",
            "/home/user/pics/two-b.png"
        ]
    );
    assert_eq!(
        c.sent.as_ref().and_then(|x| x.caption.as_deref()),
        Some("Two angles side by side.")
    );
    assert_eq!(c.summary, "Sent 2 files");
}

#[test]
fn caption_absent_is_none_and_the_picture_still_shows() {
    let s = parse();
    let c = call(&s, "su3");
    assert_eq!(files(c), ["/home/user/proj/three.png"]);
    assert_eq!(c.sent, Some(Box::default()));
}

#[test]
fn non_image_files_are_names_not_thumbnails() {
    let s = parse();
    let c = call(&s, "su4");
    assert_eq!(files(c), ["/home/user/proj/four.webp"]);
    assert_eq!(
        c.sent.as_ref().map(|x| x.others.clone()),
        Some(vec![
            "/home/user/proj/notes.md".to_owned(),
            "/home/user/proj/clip.mp4".to_owned(),
        ]),
        "in the order sent"
    );
}

#[test]
fn sent_files_cross_the_wire_and_older_frames_still_parse() {
    let s = parse();
    let c = call(&s, "su4").clone();
    let line = serde_json::to_string(&c).unwrap();
    let back: ToolCall = serde_json::from_str(&line).unwrap();
    assert_eq!(back, c);
    // A call of another tool has no `sent` and does not write the key.
    let mut other = c.clone();
    other.sent = None;
    let line = serde_json::to_string(&other).unwrap();
    assert!(!line.contains("\"sent\""), "{line}");
    let back: ToolCall = serde_json::from_str(&line).unwrap();
    assert_eq!(back.sent, None);
}
