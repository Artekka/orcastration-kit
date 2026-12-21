//! Picture files an agent names in its reply text. Fixture: `synthetic_text_paths.jsonl`
//! (hand-written, invented paths; see `fixtures/README.md`). Expected paths are literals derived
//! by hand from the fixture lines.

use observatory_core::session::{ImageRef, wsl_unc_parts};
use observatory_core::{ItemKind, Session};

const TEXT: &str = include_str!("fixtures/synthetic_text_paths.jsonl");

fn parse() -> Session {
    let mut s = Session::new("-home-user-proj", "tp-1");
    s.home = Some("/home/user".into());
    for l in TEXT.lines() {
        s.push_line(l);
    }
    s
}

/// The image paths of the reply whose text starts with `start`.
fn paths(start: &str) -> Vec<String> {
    let s = parse();
    let hit = s.items.iter().find_map(|i| match &i.kind {
        ItemKind::AssistantText { text, images, .. } if text.starts_with(start) => Some(images),
        _ => None,
    });
    hit.unwrap_or_else(|| panic!("no reply starting {start:?}"))
        .iter()
        .map(|r| match r {
            ImageRef::File { path, .. } => path.clone(),
            other => panic!("not a named file: {other:?}"),
        })
        .collect()
}

#[test]
fn only_absolute_home_and_wsl_unc_paths_count() {
    assert_eq!(
        paths("Here are the renders"),
        [
            "/home/user/proj/out/a.png",
            "/home/user/pics/b.jpg",
            "/home/user/c.png",
            "/home/user/d.webp",
        ],
        "bare, relative, C:\\, URL, //host and non-image paths do not count"
    );
}

#[test]
fn fenced_blocks_and_glob_or_variable_tokens_are_skipped() {
    assert_eq!(
        paths("```bash"),
        [
            "/home/user/proj/tick.png",
            "/home/user/proj/bullet.png",
            "/home/user/proj/prose.png",
            "/home/user/proj/md.png",
            "/home/user/proj/bold.png",
        ]
    );
}

#[test]
fn one_thumbnail_per_file_within_a_reply() {
    assert_eq!(
        paths("First"),
        ["/home/user/x.png", "/home/user/y.png"],
        "`~/x.png` is the same file as /home/user/x.png"
    );
}

#[test]
fn wsl_unc_paths_name_their_distro_and_linux_path() {
    assert_eq!(
        wsl_unc_parts(r"\\wsl.localhost\Ubuntu\home\user\c.png"),
        Some(("Ubuntu", "/home/user/c.png".to_owned()))
    );
    assert_eq!(
        wsl_unc_parts(r"\\WSL$\Debian\srv\d.png"),
        Some(("Debian", "/srv/d.png".to_owned()))
    );
    assert_eq!(wsl_unc_parts(r"\\wsl$\a.png"), None, "no distro segment");
    assert_eq!(wsl_unc_parts(r"\\server\share\a.png"), None);
    assert_eq!(wsl_unc_parts("/home/user/a.png"), None);
}

#[test]
fn reply_images_cross_the_wire_and_a_plain_reply_writes_no_key() {
    let s = parse();
    for i in &s.items {
        let line = serde_json::to_string(&i.kind).unwrap();
        let back: ItemKind = serde_json::from_str(&line).unwrap();
        assert_eq!(back, i.kind);
    }
    let plain = ItemKind::AssistantText {
        message_id: None,
        text: "no pictures".into(),
        images: vec![],
    };
    let line = serde_json::to_string(&plain).unwrap();
    assert!(!line.contains("images"), "{line}");
    assert!(
        s.items.iter().all(
            |i| matches!(&i.kind, ItemKind::AssistantText { images, .. } if !images.is_empty())
        ),
        "non-vacuity: every fixture reply names pictures"
    );
}

#[test]
fn wsl_paths_of_any_distro_name_become_the_linux_path() {
    assert_eq!(paths("A:"), ["/srv/unc1.png", "/srv/unc1b.png"]);
}

#[test]
fn a_leading_glob_star_is_not_trimmed_away_but_emphasis_is() {
    assert_eq!(paths("B:"), ["/srv/bold2.png", "/srv/it.png"]);
}

#[test]
fn every_spelling_of_one_file_is_one_picture() {
    assert_eq!(paths("C:"), ["/home/user/same.png"]);
}

#[test]
fn fences_close_only_with_the_same_char_and_length_and_one_line_backticks_are_inline() {
    assert_eq!(paths("D:"), ["/srv/one-line.png", "/srv/after.png"]);
}
