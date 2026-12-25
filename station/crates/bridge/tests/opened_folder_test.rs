//! A folder an agent opened for the human (`explorer.exe '\\wsl.localhost\…'`) is listed
//! by the bridge as its call goes out: pictures directly in it, newest first, capped, links
//! followed for type and time, `real` filled. Synthetic folders in cargo's target tmp dir; the
//! picture files are empty (never opened); log lines are built here from invented values.
#![cfg(unix)]

mod common;

use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use common::*;
use observatory_bridge::bridge::Bridge;
use observatory_bridge::gallery::folder_pictures;
use observatory_core::ImageRef;
use observatory_core::session::{ItemKind, PICTURES_MAX, ToolCall};
use observatory_core::wire::Frame;

fn root(name: &str) -> PathBuf {
    let d = Path::new(env!("CARGO_TARGET_TMPDIR"))
        .join("tmp-opened-folder")
        .join(format!("{name}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    fs::canonicalize(&d).unwrap()
}

fn s(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

/// An empty file at `p` modified `t` seconds after an arbitrary epoch.
fn file(p: &Path, t: u64) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    let f = fs::File::create(p).unwrap();
    f.set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(1_700_000_000 + t))
        .unwrap();
}

fn names(v: &[String]) -> Vec<&str> {
    v.iter().map(|p| p.rsplit('/').next().unwrap()).collect()
}

#[test]
fn a_folders_pictures_newest_first_not_recursive_links_followed() {
    let r = root("list");
    let d = r.join("mock");
    file(&d.join("old.png"), 10);
    file(&d.join("new.JPG"), 30);
    file(&d.join("mid.glb"), 20);
    file(&d.join("notes.txt"), 40);
    file(&d.join(".hidden.png"), 50);
    file(&d.join("sub/deep.png"), 60);
    file(&r.join("store/linked.webp"), 25);
    symlink(r.join("store/linked.webp"), d.join("linked.webp")).unwrap();
    symlink(r.join("store/gone.png"), d.join("dangling.png")).unwrap();
    assert_eq!(
        names(&folder_pictures(&s(&d))),
        ["new.JPG", "linked.webp", "mid.glb", "old.png"]
    );
}

#[test]
fn a_big_folder_keeps_the_newest_up_to_the_cap() {
    let r = root("cap");
    for i in 0..PICTURES_MAX + 5 {
        file(&r.join(format!("p{i:04}.png")), i as u64);
    }
    let got = folder_pictures(&s(&r));
    assert_eq!(got.len(), PICTURES_MAX);
    assert_eq!(names(&got)[0], format!("p{:04}.png", PICTURES_MAX + 4));
    assert_eq!(names(&got)[PICTURES_MAX - 1], "p0005.png");
}

#[test]
fn a_missing_folder_or_a_file_lists_nothing() {
    let r = root("missing");
    file(&r.join("a.png"), 1);
    assert!(folder_pictures(&s(&r.join("gone"))).is_empty());
    assert!(folder_pictures(&s(&r.join("a.png"))).is_empty());
}

/// A Bash call opening `dir` with explorer.exe through a UNC path whose distro name is not the
/// real one (agents often write it that way), and its empty result.
fn explorer_lines(dir: &str) -> String {
    let unc = format!(r"\\wsl.localhost\Ubuntu{}", dir.replace('/', r"\"));
    let call = serde_json::json!({
        "type": "assistant", "uuid": "e-1", "timestamp": "2030-01-01T10:00:00.000Z",
        "message": {"id": "m-e-1", "content": [{"type": "tool_use", "id": "ex1", "name": "Bash",
            "input": {"command": format!("cd /tmp && explorer.exe '{unc}'")}}]}
    });
    let result = serde_json::json!({
        "type": "user", "uuid": "e-2", "timestamp": "2030-01-01T10:00:01.000Z",
        "message": {"content": [{"type": "tool_result", "tool_use_id": "ex1", "content": ""}]}
    });
    format!("{call}\n{result}\n")
}

fn sent_call(c: &Path) -> ToolCall {
    let mut b = Bridge::new(cfg(0), c.to_path_buf(), Vec::new()).with_scan(|_| Some(vec![]));
    b.startup().unwrap();
    let out = lines(&b.into_output());
    out.iter()
        .filter_map(|l| match Frame::from_line(l).unwrap() {
            Frame::Session { session, .. } => Some(session.items),
            _ => None,
        })
        .flatten()
        .find_map(|i| match i.kind {
            ItemKind::ToolCall(c) if c.id == "ex1" => Some(c),
            _ => None,
        })
        .expect("the explorer call went out")
}

#[test]
fn the_opened_folder_goes_out_listed_with_real_paths() {
    let r = root("frame");
    file(&r.join("store/b.png"), 20);
    symlink(r.join("store"), r.join("link")).unwrap();
    let dir = s(&r.join("link"));
    let c = claude_tree("opened-frame");
    write(
        &c.join("projects").join(OBS_SLUG).join("ex.jsonl"),
        &explorer_lines(&dir),
    );
    let call = sent_call(&c);
    assert_eq!(call.more.opened.as_deref(), Some(dir.as_str()));
    assert_eq!(
        call.more.folder_images,
        [ImageRef::File {
            path: s(&r.join("link/b.png")),
            real: Some(s(&r.join("store/b.png")))
        }],
        "a folder behind a link: listed through the link, read through the real path"
    );
}

#[test]
fn a_folder_gone_since_goes_out_with_no_pictures() {
    let r = root("gone");
    let c = claude_tree("opened-gone");
    write(
        &c.join("projects").join(OBS_SLUG).join("ex.jsonl"),
        &explorer_lines(&s(&r.join("deleted"))),
    );
    let call = sent_call(&c);
    assert_eq!(call.more.opened, Some(s(&r.join("deleted"))));
    assert!(call.more.folder_images.is_empty());
}

/// The listing is cached per (folder, its modified time): frames that name the same opened
/// folder read it once; a folder that changed is read again. Counts READS, not frames.
#[test]
fn a_folder_is_listed_again_only_when_it_changed() {
    let r = root("cache");
    let d = r.join("mock");
    file(&d.join("a.png"), 10);
    let stamp = |t: u64| {
        fs::File::open(&d)
            .unwrap()
            .set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(1_700_000_000 + t))
            .unwrap()
    };
    stamp(100);
    let mut sess = observatory_core::Session::new(OBS_SLUG, "cache-1");
    for l in explorer_lines(&s(&d)).lines() {
        sess.push_line(l);
    }
    let frame = Frame::Session {
        project: "my-app".into(),
        session: Box::new(sess),
    };
    let c = claude_tree("opened-cache");
    let mut b = Bridge::new(cfg(0), c, Vec::new()).with_scan(|_| Some(vec![]));
    assert_eq!(b.folder_reads(), 0);
    b.send(frame.clone()).unwrap();
    b.send(frame.clone()).unwrap();
    assert_eq!(b.folder_reads(), 1, "the second frame used the cached list");
    file(&d.join("b.png"), 20);
    stamp(200);
    b.send(frame).unwrap();
    assert_eq!(b.folder_reads(), 2, "the folder changed: read again");
    let out = lines(&b.into_output());
    let last: Vec<String> = match Frame::from_line(out.last().unwrap()).unwrap() {
        Frame::Session { session, .. } => session
            .items
            .into_iter()
            .find_map(|i| match i.kind {
                ItemKind::ToolCall(c) => Some(c.more.folder_images),
                _ => None,
            })
            .unwrap()
            .iter()
            .map(|r| r.path().unwrap().to_owned())
            .collect(),
        f => panic!("{f:?}"),
    };
    assert_eq!(last, [s(&d.join("b.png")), s(&d.join("a.png"))]);
}

/// A picture rewritten in place changes no folder time: the cache still sees it (each listed
/// picture's time is checked) and the order is the new one. Counts READS.
#[test]
fn a_picture_rewritten_in_place_reorders_the_list() {
    let r = root("rewrite");
    let d = r.join("mock");
    file(&d.join("a.png"), 10);
    file(&d.join("b.png"), 20);
    let dir_at = SystemTime::UNIX_EPOCH + Duration::from_secs(1_700_000_500);
    fs::File::open(&d).unwrap().set_modified(dir_at).unwrap();
    let mut sess = observatory_core::Session::new(OBS_SLUG, "rewrite-1");
    for l in explorer_lines(&s(&d)).lines() {
        sess.push_line(l);
    }
    let frame = Frame::Session {
        project: "my-app".into(),
        session: Box::new(sess),
    };
    let c = claude_tree("opened-rewrite");
    let mut b = Bridge::new(cfg(0), c, Vec::new()).with_scan(|_| Some(vec![]));
    b.send(frame.clone()).unwrap();
    b.send(frame.clone()).unwrap();
    assert_eq!(b.folder_reads(), 1, "nothing changed: cached");
    file(&d.join("a.png"), 30); // rewritten in place, now the newest
    fs::File::open(&d).unwrap().set_modified(dir_at).unwrap();
    assert_eq!(
        fs::metadata(&d).unwrap().modified().unwrap(),
        dir_at,
        "non-vacuity: the folder's own time did not change"
    );
    b.send(frame).unwrap();
    assert_eq!(b.folder_reads(), 2, "a listed picture changed: read again");
    let out = lines(&b.into_output());
    let order: Vec<String> = match Frame::from_line(out.last().unwrap()).unwrap() {
        Frame::Session { session, .. } => session
            .items
            .into_iter()
            .find_map(|i| match i.kind {
                ItemKind::ToolCall(c) => Some(c.more.folder_images),
                _ => None,
            })
            .unwrap()
            .iter()
            .map(|r| r.path().unwrap().rsplit('/').next().unwrap().to_owned())
            .collect(),
        f => panic!("{f:?}"),
    };
    assert_eq!(order, ["a.png", "b.png"]);
}
