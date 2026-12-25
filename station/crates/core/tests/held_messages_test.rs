//! Messages the human typed while the agent was busy ("held" messages). When the agent takes one
//! in the middle of a turn, Claude Code logs it ONLY as a `type:"attachment"` record whose
//! `attachment.type` is `queued_command`; it never becomes an ordinary `user` record. Only
//! `attachment.origin.kind == "human"` is the human's own words: cross-session messages, subagent
//! hand-backs, task notifications and coordinator text arrive the same way and stay hidden.
//! Every line here is invented (ids `h-…`, a 2030 date, made-up words).

use observatory_core::*;

fn session(lines: &[&str]) -> Session {
    Session::from_lines("-home-user-proj", "held-1", lines.iter().copied())
}

const HUMAN: &str = r#"{"type":"user","uuid":"h-u1","timestamp":"2030-03-14T09:00:00.000Z","origin":{"kind":"human"},"message":{"role":"user","content":"tidy the parser"}}"#;
const CALL: &str = r#"{"type":"assistant","uuid":"h-a1","timestamp":"2030-03-14T09:00:05.000Z","message":{"id":"h-m1","role":"assistant","content":[{"type":"tool_use","id":"h-t1","name":"Bash","input":{"command":"ls"}}]}}"#;
const HELD: &str = r#"{"type":"attachment","uuid":"h-q1","timestamp":"2030-03-14T09:00:10.000Z","attachment":{"type":"queued_command","prompt":"also keep the old names","commandMode":"prompt","origin":{"kind":"human"},"humanTurn":true}}"#;
const RESULT: &str = r#"{"type":"user","uuid":"h-u2","timestamp":"2030-03-14T09:00:11.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"h-t1","content":"a\nb"}]}}"#;
const REPLY: &str = r#"{"type":"assistant","uuid":"h-a2","timestamp":"2030-03-14T09:00:20.000Z","message":{"id":"h-m2","role":"assistant","content":[{"type":"text","text":"Done, old names kept."}]}}"#;

fn user_texts(s: &Session) -> Vec<String> {
    s.items
        .iter()
        .filter_map(|i| match &i.kind {
            ItemKind::UserText { text, .. } => Some(text.clone()),
            _ => None,
        })
        .collect()
}

#[test]
fn held_human_message_shows_as_the_humans_message_at_its_place() {
    let s = session(&[HUMAN, CALL, HELD, RESULT, REPLY]);
    let kinds: Vec<&str> = s
        .items
        .iter()
        .map(|i| match &i.kind {
            ItemKind::UserText { .. } => "user",
            ItemKind::ToolCall(_) => "tool",
            ItemKind::AssistantText { .. } => "assistant",
            _ => "other",
        })
        .collect();
    assert_eq!(
        kinds,
        ["user", "tool", "user", "assistant"],
        "{:?}",
        s.items
    );
    assert_eq!(
        user_texts(&s),
        ["tidy the parser", "also keep the old names"]
    );
    let held = &s.items[2];
    assert_eq!(held.uuid.as_deref(), Some("h-q1"));
    assert!(held.timestamp_ms.is_some());
    // Arriving mid-turn neither ends the turn nor hides the work in progress.
    assert_eq!(s.status.activity, Activity::Working);
}

#[test]
fn held_human_message_with_pasted_images_keeps_text_and_images() {
    let line = r#"{"type":"attachment","uuid":"h-q2","timestamp":"2030-03-14T09:01:00.000Z","attachment":{"type":"queued_command","prompt":[{"type":"text","text":"this one looks off"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}},{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"BBBB"}}],"commandMode":"prompt","origin":{"kind":"human"},"humanTurn":true,"imagePasteIds":[1,2]}}"#;
    let s = session(&[HUMAN, line]);
    let ItemKind::UserText { text, images } = &s.items[1].kind else {
        panic!("{:?}", s.items)
    };
    assert_eq!(text, "this one looks off");
    let blocks: Vec<(usize, Option<&str>)> = images
        .iter()
        .map(|r| match r {
            ImageRef::Embedded {
                block, media_type, ..
            } => (*block, media_type.as_deref()),
            ImageRef::File { .. } => panic!("embedded expected"),
        })
        .collect();
    assert_eq!(blocks, [(1, Some("image/png")), (2, Some("image/jpeg"))]);
}

/// An image-only held message (no text) still shows.
#[test]
fn held_image_only_message_shows() {
    let line = r#"{"type":"attachment","uuid":"h-q3","attachment":{"type":"queued_command","prompt":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAAA"}}],"origin":{"kind":"human"}}}"#;
    let s = session(&[line]);
    assert!(
        matches!(&s.items[..], [i] if matches!(&i.kind, ItemKind::UserText { text, images } if text.is_empty() && images.len() == 1)),
        "{:?}",
        s.items
    );
}

/// System-originated held items never show as the human's words. They stay hidden, as before
/// (the same items that later arrive as ordinary `user` records are shown by those records).
#[test]
fn held_system_items_stay_hidden() {
    let lines = [
        // a cross-session message
        r#"{"type":"attachment","uuid":"h-s1","attachment":{"type":"queued_command","prompt":"<cross-session-message from-name=\"Lead\">go on</cross-session-message>","commandMode":"prompt","isMeta":true,"origin":{"kind":"peer"}}}"#,
        // a cross-session message WITHOUT isMeta: only the origin keeps it from being the human's
        r#"{"type":"attachment","uuid":"h-s9","attachment":{"type":"queued_command","prompt":"<cross-session-message from-name=\"Lead\">go on</cross-session-message>","commandMode":"prompt","origin":{"kind":"peer"}}}"#,
        // a subagent hand-back
        r#"{"type":"attachment","uuid":"h-s2","attachment":{"type":"queued_command","prompt":"<agent-message from=\"Sib1\">done</agent-message>","commandMode":"prompt","isMeta":true,"origin":{"kind":"peer"}}}"#,
        // a background task notification
        r#"{"type":"attachment","uuid":"h-s3","attachment":{"type":"queued_command","prompt":"<task-notification><summary>build finished</summary></task-notification>","commandMode":"task-notification","origin":{"kind":"task-notification"}}}"#,
        // coordinator text inside a subagent
        r#"{"type":"attachment","uuid":"h-s4","attachment":{"type":"queued_command","prompt":"keep going","isMeta":true,"origin":{"kind":"coordinator"}}}"#,
        // plain words but NO origin: not provably the human's
        r#"{"type":"attachment","uuid":"h-s5","attachment":{"type":"queued_command","prompt":"plain words, no origin","commandMode":"prompt"}}"#,
        // an origin kind nobody knows yet
        r#"{"type":"attachment","uuid":"h-s6","attachment":{"type":"queued_command","prompt":"plain words, odd origin","origin":{"kind":"robot"}}}"#,
        // origin present but not an object
        r#"{"type":"attachment","uuid":"h-s7","attachment":{"type":"queued_command","prompt":"plain words","origin":"human"}}"#,
        // a human origin on some OTHER attachment type
        r#"{"type":"attachment","uuid":"h-s8","attachment":{"type":"command_permissions","prompt":"plain words","origin":{"kind":"human"}}}"#,
        // the queue's own bookkeeping
        r#"{"type":"queue-operation","operation":"enqueue","timestamp":"2030-03-14T09:02:00.000Z","sessionId":"held-1","content":"queued words"}"#,
        r#"{"type":"queue-operation","operation":"remove","timestamp":"2030-03-14T09:02:01.000Z","sessionId":"held-1","content":"queued words","reason":"absorbed_mid_turn"}"#,
    ];
    // Every line is checked (not stop-at-first), so a failure names each one that showed.
    let shown: Vec<String> = lines
        .iter()
        .filter_map(|l| {
            let s = session(&[l]);
            (!s.items.is_empty()).then(|| l[..l.find(",\"attachment\"").unwrap_or(40)].to_owned())
        })
        .collect();
    assert!(shown.is_empty(), "shown: {shown:#?}");
    assert_eq!(lines.len(), 11, "non-vacuity: every case ran");
}

#[test]
fn a_repeated_held_line_shows_once() {
    let s = session(&[HUMAN, HELD, HELD]);
    assert_eq!(
        user_texts(&s),
        ["tidy the parser", "also keep the old names"]
    );
}

/// The same words sent twice (once held mid-turn, once taken at the end of a turn as an ordinary
/// user record) are two sends with different uuids: both show.
#[test]
fn same_words_by_both_paths_show_twice() {
    let later = r#"{"type":"user","uuid":"h-u9","timestamp":"2030-03-14T09:05:00.000Z","origin":{"kind":"human"},"message":{"role":"user","content":"also keep the old names"}}"#;
    let s = session(&[HELD, later]);
    assert_eq!(
        user_texts(&s),
        ["also keep the old names", "also keep the old names"]
    );
}

/// Live: a held line appended to an open session adds the item without a reload.
#[test]
fn held_message_appears_live() {
    let mut s = session(&[HUMAN, CALL]);
    let before = s.items.len();
    s.push_line(HELD);
    assert_eq!(s.items.len(), before + 1);
    assert!(
        matches!(&s.items.last().unwrap().kind, ItemKind::UserText { text, .. } if text == "also keep the old names")
    );
}
