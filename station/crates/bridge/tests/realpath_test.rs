//! Picture paths behind symlinks. Windows cannot follow a Linux symlink through
//! `\\wsl.localhost`, so the bridge sends each picture's real path beside the written one.
//! Synthetic links in cargo's target tmp dir; the picture files are empty (never opened).
#![cfg(unix)]

mod common;

use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};

use common::*;
use observatory_bridge::bridge::Bridge;
use observatory_bridge::gallery::Scanner;
use observatory_bridge::realpath::{MAX_HOPS, Resolver, resolve};
use observatory_core::session::ItemKind;
use observatory_core::wire::Frame;
use observatory_core::{ImageRef, ProjectSpec};

fn root(name: &str) -> PathBuf {
    let d = Path::new(env!("CARGO_TARGET_TMPDIR"))
        .join("tmp-realpath")
        .join(format!("{name}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    // The tmp dir itself may sit behind a link: compare against its real form.
    fs::canonicalize(&d).unwrap()
}

fn s(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

fn pic(p: &Path) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, b"").unwrap();
}

#[test]
fn a_linked_folder_absolute_target_reads_the_real_path() {
    let r = root("dir");
    pic(&r.join("store/run-1/A.png"));
    symlink(r.join("store"), r.join("link")).unwrap();
    let written = s(&r.join("link/run-1/A.png"));
    assert!(
        !fs::symlink_metadata(r.join("link")).unwrap().is_dir(),
        "non-vacuity: a link"
    );
    assert_eq!(
        Resolver::new().real(&written),
        Some(s(&r.join("store/run-1/A.png")))
    );
    // Through `\\wsl.localhost\<any distro>\…` too: the Linux part is resolved.
    let unc = format!(r"\\wsl.localhost\Ubuntu{}", written.replace('/', r"\"));
    assert_eq!(
        Resolver::new().real(&unc),
        Some(s(&r.join("store/run-1/A.png")))
    );
}

#[test]
fn a_linked_file_relative_target_reads_the_real_path() {
    let r = root("file");
    pic(&r.join("store/B.glb"));
    fs::create_dir_all(r.join("shots")).unwrap();
    symlink("../store/B.glb", r.join("shots/B.glb")).unwrap();
    assert_eq!(
        Resolver::new().real(&s(&r.join("shots/B.glb"))),
        Some(s(&r.join("store/B.glb")))
    );
}

#[test]
fn a_chain_of_relative_and_absolute_links_is_followed_to_the_end() {
    let r = root("chain");
    pic(&r.join("c/deep/C.png"));
    symlink("b", r.join("a")).unwrap(); // relative, folder
    symlink(r.join("c"), r.join("b")).unwrap(); // absolute, folder
    fs::create_dir_all(r.join("x")).unwrap();
    symlink("../a/deep/C.png", r.join("x/C.png")).unwrap(); // relative, file, into the chain
    let want = Some(s(&r.join("c/deep/C.png")));
    assert_eq!(Resolver::new().real(&s(&r.join("a/deep/C.png"))), want);
    assert_eq!(Resolver::new().real(&s(&r.join("x/C.png"))), want);
    // `..` after a linked folder is the real folder's parent (as the kernel does it).
    pic(&r.join("D.png"));
    assert_eq!(
        Resolver::new().real(&s(&r.join("a/deep/../../D.png"))),
        Some(s(&r.join("D.png")))
    );
}

#[test]
fn plain_paths_windows_paths_and_relative_paths_are_left_alone() {
    let r = root("plain");
    pic(&r.join("E.png"));
    let mut res = Resolver::new();
    assert_eq!(
        res.real(&s(&r.join("E.png"))),
        None,
        "no link: nothing sent"
    );
    assert_eq!(res.real(&s(&r.join("missing/F.png"))), None);
    assert_eq!(res.real(r"D:\art\G.png"), None);
    assert_eq!(res.real("rel/H.png"), None);
}

#[test]
fn a_broken_link_stays_unreadable_and_never_panics() {
    let r = root("broken");
    symlink(r.join("nowhere"), r.join("gone")).unwrap();
    fs::create_dir_all(r.join("d")).unwrap();
    symlink(r.join("nowhere.png"), r.join("d/I.png")).unwrap();
    let mut res = Resolver::new();
    for written in [s(&r.join("gone/I.png")), s(&r.join("d/I.png"))] {
        let real = res.real(&written);
        // Either nothing (the written path) or a target that does not exist: both read as
        // "image unavailable" in the app.
        if let Some(p) = &real {
            assert!(!Path::new(p).exists(), "{p}");
        }
    }
    assert_eq!(
        res.real(&s(&r.join("gone/I.png"))),
        Some(s(&r.join("nowhere/I.png")))
    );
    assert_eq!(
        res.cached(),
        1,
        "only the fully existing folder `d` is cached"
    );
}

#[test]
fn a_link_loop_gives_none_quickly() {
    let r = root("loop");
    symlink(r.join("y"), r.join("x")).unwrap();
    symlink("x", r.join("y")).unwrap();
    symlink("self", r.join("self")).unwrap();
    let t = std::time::Instant::now();
    let mut res = Resolver::new();
    assert_eq!(res.real(&s(&r.join("x/J.png"))), None);
    assert_eq!(res.real(&s(&r.join("y/J.png"))), None);
    assert_eq!(res.real(&s(&r.join("self"))), None);
    assert_eq!(resolve(&s(&r.join("x/J.png"))), None);
    assert!(t.elapsed().as_secs() < 2, "bounded: {MAX_HOPS} hops");
    // The loop is cached as "no answer"; the next call is a hit.
    assert_eq!(res.real(&s(&r.join("x/K.png"))), None);
}

#[test]
fn a_chain_of_max_hops_resolves_and_one_more_is_refused() {
    let r = root("hops");
    pic(&r.join("end/L.png"));
    // l0 → end, l1 → l0, …: following l<n> takes n + 1 hops.
    symlink(r.join("end"), r.join("l0")).unwrap();
    for i in 1..=MAX_HOPS {
        symlink(format!("l{}", i - 1), r.join(format!("l{i}"))).unwrap();
    }
    let at = |i: usize| Resolver::new().real(&s(&r.join(format!("l{i}/L.png"))));
    assert_eq!(at(MAX_HOPS - 1), Some(s(&r.join("end/L.png"))));
    assert_eq!(at(MAX_HOPS), None);
}

#[test]
fn folders_are_cached_once() {
    let r = root("cache");
    pic(&r.join("store/M.png"));
    pic(&r.join("store/N.png"));
    symlink(r.join("store"), r.join("link")).unwrap();
    let mut res = Resolver::new();
    assert!(res.real(&s(&r.join("link/M.png"))).is_some());
    assert!(res.real(&s(&r.join("link/N.png"))).is_some());
    assert_eq!(res.cached(), 1);
}

/// The frame the app gets: written `path` kept (shown), `real` set (read), for a reply-text
/// picture, a tool call's picture and a plain picture (no `real`).
#[test]
fn session_frames_carry_the_written_path_and_the_real_one() {
    let r = root("frames");
    pic(&r.join("store/O.png"));
    pic(&r.join("plain/P.png"));
    symlink(r.join("store"), r.join("link")).unwrap();
    let linked = s(&r.join("link/O.png"));
    let plain = s(&r.join("plain/P.png"));
    let c = claude_tree("realpath-frames");
    let log = c.join("projects").join(OBS_SLUG).join("rp.jsonl");
    write(
        &log,
        &(text_line("u1", &format!("made {linked} and {plain}"))),
    );
    let mut b = Bridge::new(cfg(0), c, Vec::new()).with_scan(|_| Some(vec![]));
    b.startup().unwrap();
    let out = lines(&b.into_output());
    let images: Vec<ImageRef> = out
        .iter()
        .filter_map(|l| match Frame::from_line(l).unwrap() {
            Frame::Session { session, .. } => Some(session.items),
            _ => None,
        })
        .flatten()
        .flat_map(|i| match i.kind {
            ItemKind::AssistantText { images, .. } => images,
            _ => vec![],
        })
        .collect();
    assert_eq!(
        images,
        [
            ImageRef::File {
                path: linked,
                real: Some(s(&r.join("store/O.png")))
            },
            ImageRef::file(plain)
        ]
    );
}

#[test]
fn a_gallery_behind_a_linked_root_carries_real_paths() {
    let r = root("gallery");
    pic(&r.join("store/run/Q.png"));
    symlink(r.join("store"), r.join("visuals")).unwrap();
    let spec = ProjectSpec {
        name: "art".into(),
        root: "/nonexistent/root".into(),
        worktree_roots: vec![],
        gallery: vec![s(&r.join("visuals"))],
        exact: false,
    };
    let frames = Scanner::new(&[spec]).pass();
    assert_eq!(frames.len(), 1);
    let c = claude_tree("realpath-gallery");
    let mut b = Bridge::new(cfg(0), c, Vec::new());
    for f in frames {
        b.send(f).unwrap();
    }
    let out = lines(&b.into_output());
    let Frame::Gallery { items, .. } = Frame::from_line(&out[0]).unwrap() else {
        panic!("not a gallery: {}", out[0])
    };
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].path, s(&r.join("visuals/run/Q.png")));
    assert_eq!(
        items[0].real.as_deref(),
        Some(s(&r.join("store/run/Q.png")).as_str())
    );
}
