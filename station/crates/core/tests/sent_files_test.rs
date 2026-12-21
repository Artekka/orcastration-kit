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

/// A `.glb` an agent sends, or names by full path in a reply, rides in the same image
/// lists as pictures (the app shows it as a 3D model tile); it is not a "file name" line, and a
/// `.glb` in a tool call's own fields (a Read) is not collected.
#[test]
fn sent_and_named_models_ride_in_the_image_lists() {
    let lines = [
        r#"{"type": "assistant", "uuid": "g-01", "timestamp": "2030-01-01T11:00:01.000Z", "cwd": "/home/user/proj", "sessionId": "sent-1", "message": {"id": "m-g-01", "role": "assistant", "content": [{"type": "tool_use", "id": "sg1", "name": "SendUserFile", "input": {"files": ["out/ship.glb", "/home/user/proj/out/ship.png", "/home/user/proj/notes.md"], "caption": "The ship, baked.", "status": "normal", "display": "render"}}]}}"#,
        r#"{"type": "assistant", "uuid": "g-02", "timestamp": "2030-01-01T11:00:02.000Z", "cwd": "/home/user/proj", "sessionId": "sent-1", "message": {"id": "m-g-02", "role": "assistant", "content": [{"type": "text", "text": "The model is at ~/models/Ship.GLB and a draft at drafts/x.glb."}]}}"#,
        r#"{"type": "assistant", "uuid": "g-03", "timestamp": "2030-01-01T11:00:03.000Z", "cwd": "/home/user/proj", "sessionId": "sent-1", "message": {"id": "m-g-03", "role": "assistant", "content": [{"type": "tool_use", "id": "rd1", "name": "Read", "input": {"file_path": "/home/user/proj/out/ship.glb"}}]}}"#,
    ];
    let mut s = Session::new("-home-user-proj", "sent-1");
    s.home = Some("/home/user".into());
    for l in lines {
        s.push_line(l);
    }
    let c = call(&s, "sg1");
    assert_eq!(
        files(c),
        [
            "/home/user/proj/out/ship.glb",
            "/home/user/proj/out/ship.png"
        ]
    );
    assert_eq!(
        c.sent.as_ref().map(|x| x.others.clone()),
        Some(vec!["/home/user/proj/notes.md".to_owned()])
    );
    let reply: Vec<&ImageRef> = s
        .items
        .iter()
        .filter_map(|i| match &i.kind {
            ItemKind::AssistantText { images, .. } => Some(images.iter()),
            _ => None,
        })
        .flatten()
        .collect();
    // Only the full path counts (the reply-path rules); the relative draft does not.
    assert_eq!(
        reply,
        [&ImageRef::File {
            path: "/home/user/models/Ship.GLB".into()
        }]
    );
    assert!(
        files(call(&s, "rd1")).is_empty(),
        "a Read's .glb is no picture"
    );
}
