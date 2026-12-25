//! The bridge's one writer: saving pasted images, removing its own, pruning old ones. Every test
//! works in its own temp folder; nothing here touches `$HOME`.

mod common;

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use common::claude_tree;
use observatory_bridge::paste_store::{self, PRUNE_AGE, PasteDir, is_saved_name};

/// A paste folder under a temp "home", and its path.
fn temp(name: &str) -> (PasteDir, PathBuf) {
    let home = claude_tree(name).parent().unwrap().to_path_buf();
    let pd = PasteDir::for_home(&home).unwrap();
    let p = pd.path().to_path_buf();
    (pd, p)
}

fn age(path: &Path, by: Duration) {
    let f = fs::File::options().write(true).open(path).unwrap();
    f.set_modified(SystemTime::now() - by).unwrap();
}

fn names(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = fs::read_dir(dir)
        .unwrap()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    v.sort();
    v
}

#[test]
fn save_makes_a_new_private_file_and_never_replaces() {
    let (pd, dir) = temp("save");
    let a = paste_store::save(&pd, b"one").unwrap();
    let b = paste_store::save(&pd, b"two").unwrap();
    assert_ne!(a, b, "a new name each time");
    for p in [&a, &b] {
        assert_eq!(p.parent(), Some(dir.as_path()));
        assert!(is_saved_name(p.file_name().unwrap().to_str().unwrap()));
    }
    assert_eq!(fs::read(&a).unwrap(), b"one");
    assert_eq!(fs::read(&b).unwrap(), b"two");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            fs::metadata(&dir).unwrap().permissions().mode() & 0o777,
            0o700
        );
        assert_eq!(
            fs::metadata(&a).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }
}

#[cfg(unix)]
#[test]
fn a_paste_folder_that_is_a_symlink_is_refused() {
    let (pd, dir) = temp("symdir");
    let real = dir.with_file_name("elsewhere");
    fs::create_dir_all(&real).unwrap(); // also makes the paste folder's parent
    std::os::unix::fs::symlink(&real, &dir).unwrap();
    let e = paste_store::save(&pd, b"x").unwrap_err();
    assert!(e.contains("symlink"), "{e}");
    assert!(names(&real).is_empty(), "nothing written through the link");
    // Prune leaves a symlinked folder alone too.
    let old = real.join("0123456789abcdef.png");
    fs::write(&old, b"x").unwrap();
    age(&old, PRUNE_AGE * 2);
    assert_eq!(paste_store::prune(&pd, SystemTime::now(), PRUNE_AGE), 0);
    assert!(old.exists());
}

#[test]
fn prune_removes_only_old_saved_images() {
    let (pd, dir) = temp("prune");
    fs::create_dir_all(&dir).unwrap();
    let old = dir.join("00000000000000aa.png");
    let fresh = dir.join("00000000000000bb.png");
    let other = dir.join("notes.txt");
    let near = dir.join("00000000000000cc.PNG"); // not the exact pattern
    let longer = dir.join("00000000000000ddd.png");
    for p in [&old, &fresh, &other, &near, &longer] {
        fs::write(p, b"x").unwrap();
    }
    for p in [&old, &other, &near, &longer] {
        age(p, PRUNE_AGE + Duration::from_secs(3600));
    }
    age(&fresh, PRUNE_AGE - Duration::from_secs(3600));
    let sub = dir.join("0123456789abcdef.png"); // a folder with a matching name
    fs::create_dir_all(&sub).unwrap();
    assert_eq!(paste_store::prune(&pd, SystemTime::now(), PRUNE_AGE), 1);
    assert_eq!(
        names(&dir),
        [
            "00000000000000bb.png",
            "00000000000000cc.PNG",
            "00000000000000ddd.png",
            "0123456789abcdef.png",
            "notes.txt"
        ]
    );
}

#[cfg(unix)]
#[test]
fn prune_never_follows_or_removes_a_symlink() {
    let (pd, dir) = temp("prunelink");
    fs::create_dir_all(&dir).unwrap();
    let target = dir.with_file_name("target.png");
    fs::write(&target, b"keep me").unwrap();
    age(&target, PRUNE_AGE * 3);
    let link = dir.join("00000000000000ee.png");
    std::os::unix::fs::symlink(&target, &link).unwrap();
    // Age the LINK itself (no-follow), so a prune that skipped the regular-file check would
    // take it: without this the link is fresh and the test could not fail.
    let st = std::process::Command::new("touch")
        .args(["-h", "-d", "40 days ago"])
        .arg(&link)
        .status()
        .unwrap();
    assert!(st.success());
    let link_age = SystemTime::now()
        .duration_since(fs::symlink_metadata(&link).unwrap().modified().unwrap())
        .unwrap();
    assert!(
        link_age > PRUNE_AGE,
        "non-vacuity: the link is old ({link_age:?})"
    );
    assert_eq!(paste_store::prune(&pd, SystemTime::now(), PRUNE_AGE), 0);
    assert!(
        fs::symlink_metadata(&link)
            .unwrap()
            .file_type()
            .is_symlink(),
        "link kept"
    );
    assert_eq!(fs::read(&target).unwrap(), b"keep me", "target untouched");
}

#[test]
fn prune_of_a_missing_folder_does_nothing() {
    let (pd, dir) = temp("missing");
    assert_eq!(paste_store::prune(&pd, SystemTime::now(), PRUNE_AGE), 0);
    assert!(!dir.exists(), "prune never creates the folder");
}

#[test]
fn remove_deletes_only_a_saved_file_in_the_folder() {
    let (pd, dir) = temp("remove");
    let saved = paste_store::save(&pd, b"x").unwrap();
    let other = dir.join("notes.txt");
    fs::write(&other, b"x").unwrap();
    let outside = dir.with_file_name("0123456789abcdef.png");
    fs::write(&outside, b"x").unwrap();
    paste_store::remove(&pd, &other);
    paste_store::remove(&pd, &outside);
    assert!(other.exists() && outside.exists());
    paste_store::remove(&pd, &saved);
    assert!(!saved.exists());
}

#[cfg(unix)]
#[test]
fn an_existing_wider_paste_folder_is_narrowed_to_0700() {
    use std::os::unix::fs::PermissionsExt;
    let (pd, dir) = temp("wide");
    fs::create_dir_all(&dir).unwrap();
    fs::set_permissions(&dir, fs::Permissions::from_mode(0o755)).unwrap();
    assert_eq!(
        fs::metadata(&dir).unwrap().permissions().mode() & 0o777,
        0o755
    );
    paste_store::save(&pd, b"x").unwrap();
    assert_eq!(
        fs::metadata(&dir).unwrap().permissions().mode() & 0o777,
        0o700
    );
}
