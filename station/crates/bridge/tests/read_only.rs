//! Hard read-only guard, with one pinned writer.
//! 1. Source scan: only `src/fsro.rs`, `src/paste_store.rs` and `src/record_store.rs` may name the
//!    filesystem. fsro has no write-capable call; paste_store (pasted images,
//!    `~/.cache/observatory/paste` only) and record_store (relaunch records,
//!    `~/.cache/observatory/relaunch` only) each have exactly their own short allow-list of calls.
//! 2. Registry: only `*.json` is selected; a `*.key` beside it never is.
//! 3. Live (Linux): every fd the running bridge holds under the tree is O_RDONLY, and the
//!    tree is byte-identical before and after it runs (see `live_test.rs` for the run itself).
//! 4. Processes: only `src/tmux.rs` may start one, the program is `tmux`, and its
//!    literals are allow-listed (the subcommands of a send and of a relaunch, their flags, the
//!    pane format). A relaunch's `new-window` runs only `claude` with the record's arguments.

mod common;

use std::collections::BTreeSet;
use std::fs;
use std::path::Path;

use common::*;
use observatory_bridge::liveness;

/// Code with `//` comments removed (doc text may say "write"; code may not).
fn code_of(path: &Path) -> String {
    fs::read_to_string(path)
        .unwrap()
        .lines()
        .map(|l| l.split("//").next().unwrap_or(""))
        .collect::<Vec<_>>()
        .join("\n")
}

/// `word` as a whole identifier (not inside `FileConfig` or `fsro`).
fn has_word(code: &str, word: &str) -> bool {
    let ident = |c: char| c.is_ascii_alphanumeric() || c == '_';
    code.match_indices(word).any(|(i, _)| {
        let before = code[..i].chars().next_back();
        let after = code[i + word.len()..].chars().next();
        !before.is_some_and(ident) && !after.is_some_and(ident)
    })
}

#[test]
fn has_word_matches_identifiers_only() {
    assert!(has_word("use std::fs::File;", "File"));
    assert!(has_word("std::fs::read(p)", "fs"));
    assert!(!has_word(
        "let f: FileConfig = x; fsro::read_text(p)",
        "File"
    ));
    assert!(!has_word("fsro::read_text(p)", "fs"));
}

const SRC: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/src");

#[test]
fn only_fsro_touches_the_filesystem() {
    let mut scanned = 0;
    for e in fs::read_dir(SRC).unwrap() {
        let p = e.unwrap().path();
        if p.extension().is_none_or(|x| x != "rs")
            || p.ends_with("fsro.rs")
            || p.ends_with("paste_store.rs")
            || p.ends_with("record_store.rs")
        {
            continue;
        }
        scanned += 1;
        let code = code_of(&p);
        for bad in ["fs", "File", "OpenOptions"] {
            assert!(
                !has_word(&code, bad),
                "{} names `{bad}`: filesystem access belongs in fsro.rs",
                p.display()
            );
        }
    }
    assert!(
        scanned >= 6,
        "scanned only {scanned} files: the scan is vacuous"
    );
}

/// Rust-ish tokens of `code`: identifiers and single punctuation characters.
fn tokens(code: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    for c in code.chars() {
        if c.is_ascii_alphanumeric() || c == '_' {
            cur.push(c);
            continue;
        }
        if !cur.is_empty() {
            out.push(std::mem::take(&mut cur));
        }
        if !c.is_whitespace() {
            out.push(c.to_string());
        }
    }
    if !cur.is_empty() {
        out.push(cur);
    }
    out
}

fn is_ident(t: &str) -> bool {
    t.chars()
        .next()
        .is_some_and(|c| c.is_ascii_alphabetic() || c == '_')
}

/// (paths `a::b::c`, method calls `.m(`, bare calls `f(`) used in `code`.
fn calls(code: &str) -> (BTreeSet<String>, BTreeSet<String>, BTreeSet<String>) {
    let t = tokens(code);
    let (mut paths, mut methods, mut bare) = (BTreeSet::new(), BTreeSet::new(), BTreeSet::new());
    let mut i = 0;
    while i < t.len() {
        if !is_ident(&t[i]) {
            i += 1;
            continue;
        }
        let start = i;
        let mut path = t[i].clone();
        while i + 3 < t.len() && t[i + 1] == ":" && t[i + 2] == ":" && is_ident(&t[i + 3]) {
            path = format!("{path}::{}", t[i + 3]);
            i += 3;
        }
        let after_colons = start >= 2 && t[start - 1] == ":" && t[start - 2] == ":";
        let next_is_call = t.get(i + 1).is_some_and(|n| n == "(");
        if path.contains("::") {
            paths.insert(path);
        } else if start >= 1 && t[start - 1] == "." && next_is_call {
            methods.insert(path);
        } else if next_is_call && !after_colons {
            bare.insert(path);
        }
        i += 1;
    }
    (paths, methods, bare)
}

const FSRO_PATHS: &[&str] = &[
    "File::open",
    "SeekFrom::Start",
    "String::new",
    "Vec::new",
    "fs::metadata",
    "fs::read_dir",
    "fs::read_link",
    // Gallery: stat a file itself, never following a symlink.
    "fs::symlink_metadata",
    "io::Result",
    "std::fs",
    "std::io",
    "std::os::unix::fs::MetadataExt",
    "std::path",
    "std::time::SystemTime",
];
const FSRO_METHODS: &[&str] = &[
    "and_then",
    "collect",
    "dev",
    "file_type", // An entry's type, from the directory listing (no symlink followed)
    "filter_map",
    "ino",
    "is_dir",
    "is_file",
    "is_some_and",
    "len",
    "map",
    "metadata",
    "modified",
    "ok",
    "path",
    "push", // Collecting entries into a Vec
    "read",
    "read_to_end",
    "read_to_string",
    "seek",
    "sort",
    "unwrap_or_default",
];
const FSRO_BARE: &[&str] = &[
    "Ok",
    "RoFile",
    "Some",
    "cfg",
    "derive",
    "entries",    // List a directory with entry types
    "file_stamp", // mtime + size of a file itself
    "is_dir",
    "is_still",
    "list_dir",
    "match",
    "metadata",
    "modified",
    "not",
    "open",
    "read_at",
    "read_bytes",
    "read_link",
    "read_text",
    "size",
];
const FSRO_USES: &[&str] = &[
    "use std::fs::{self, File, Metadata};",
    "use std::io::{self, Read, Seek, SeekFrom};",
    "use std::path::{Path, PathBuf};",
    "use std::time::SystemTime;",
    "use std::os::unix::fs::MetadataExt;",
];

/// ALLOW-LIST: fsro.rs may use exactly these paths, methods, calls and imports. Anything new (a
/// write, a process, another fs function) fails here until a reviewer adds it on purpose.
#[test]
fn fsro_uses_only_allow_listed_calls() {
    let code = code_of(&Path::new(SRC).join("fsro.rs"));
    let (paths, methods, bare) = calls(&code);
    let check = |kind: &str, got: &BTreeSet<String>, allowed: &[&str]| {
        let extra: Vec<&String> = got
            .iter()
            .filter(|g| !allowed.contains(&g.as_str()))
            .collect();
        assert!(
            extra.is_empty(),
            "fsro.rs uses {kind} not on the allow-list: {extra:?}"
        );
        assert!(!got.is_empty(), "non-vacuity: no {kind} found");
    };
    check("paths", &paths, FSRO_PATHS);
    check("methods", &methods, FSRO_METHODS);
    check("bare calls", &bare, FSRO_BARE);
    for l in code
        .lines()
        .map(str::trim)
        .filter(|l| l.starts_with("use "))
    {
        assert!(
            FSRO_USES.contains(&l),
            "fsro.rs import not on the allow-list: {l}"
        );
    }
    assert!(
        paths.contains("File::open"),
        "non-vacuity: fsro opens files"
    );
}

/// ALLOW-LIST for the one writer. Write-capable entries, each on purpose: `fs::create_dir_all`
/// and `fs::set_permissions` (the folder, 0700); `OpenOptions` with `write`, `create_new` and
/// `mode` (a NEW file, 0600, never a replace); `write_all` and `flush` (its bytes);
/// `fs::remove_file` (prune and cleanup of its own `<16 hex>.png` files). Nothing renames,
/// truncates, appends, follows a symlink to write, or names any other folder.
const PASTE_PATHS: &[&str] = &[
    "Duration::from_secs",
    "OpenOptions::new",
    "RandomState::new",
    "fs::Permissions::from_mode",
    "fs::create_dir_all",
    "fs::read_dir",
    "fs::remove_file",
    "fs::set_permissions",
    "fs::symlink_metadata",
    "std::collections::hash_map::RandomState",
    "std::fs",
    "std::hash",
    "std::io::ErrorKind::AlreadyExists",
    "std::io::Write",
    "std::os::unix::fs::OpenOptionsExt",
    "std::os::unix::fs::PermissionsExt",
    "std::path",
    "std::process::id",
    "std::time",
];
const PASTE_METHODS: &[&str] = &[
    "all",
    "and_then",
    "as_encoded_bytes", // for_home: read the raw path text for `.` / `..` parts
    "as_os_str",
    "build_hasher",
    "bytes",
    "contains",
    "create_new", // The file must not exist yet: never a replace
    "display",
    "duration_since",
    "file_name",
    "file_type",
    "finish",
    "flatten",
    "flush", // ...and flushed
    "into",
    "is_ascii_digit",
    "is_dir",
    "is_absolute", // PasteDir::for_home refuses a relative home
    "is_file",
    "is_ok",
    "is_ok_and",
    "is_some_and",
    "is_symlink",
    "join",
    "kind",
    "len",
    "map_err",
    "mode", // 0600 on the new file
    "modified",
    "ok",
    "open", // OpenOptions::open (write + create_new)
    "parent",
    "path",
    "split",
    "strip_suffix",
    "then", // bool::then in PasteDir::for_home
    "to_str",
    "write",     // OpenOptions::write (with create_new)
    "write_all", // The image bytes into the NEW file
    "write_u64", // The hasher, not a file
];
const PASTE_BARE: &[&str] = &[
    "Err",
    "Ok",
    "PasteDir", // its one constructor (checked below)
    "Some",
    "cfg",
    "derive",
    "dir_for",
    "for_home",
    "path", // PasteDir::path (a getter)
    "drop", // Close the file before removing it after a failed write
    "ensure_dir",
    "is_saved_name",
    "prune",
    "random_stem",
    "remove", // paste_store's own remove (a saved file only), not fs::remove_*
    "save",
];
const PASTE_USES: &[&str] = &[
    "use std::collections::hash_map::RandomState;",
    "use std::fs::{self, OpenOptions};",
    "use std::hash::{BuildHasher, Hasher};",
    "use std::io::Write;",
    "use std::path::{Path, PathBuf};",
    "use std::time::{Duration, SystemTime};",
    "use std::os::unix::fs::PermissionsExt;",
    "use std::os::unix::fs::OpenOptionsExt;",
    "use super::*;",
];

#[test]
fn paste_store_uses_only_allow_listed_calls() {
    let full = code_of(&Path::new(SRC).join("paste_store.rs"));
    let code = full.split("#[cfg(test)]\nmod tests").next().unwrap();
    let (paths, methods, bare) = calls(code);
    let check = |kind: &str, got: &BTreeSet<String>, allowed: &[&str]| {
        let extra: Vec<&String> = got
            .iter()
            .filter(|g| !allowed.contains(&g.as_str()))
            .collect();
        assert!(
            extra.is_empty(),
            "paste_store.rs uses {kind} not on the allow-list: {extra:?}"
        );
        assert!(!got.is_empty(), "non-vacuity: no {kind} found");
    };
    check("paths", &paths, PASTE_PATHS);
    check("methods", &methods, PASTE_METHODS);
    check("bare calls", &bare, PASTE_BARE);
    for l in code.lines().map(str::trim).filter(|l| is_use_line(l)) {
        assert!(
            !l.starts_with("pub"),
            "paste_store.rs re-exports something: {l}"
        );
        assert!(
            PASTE_USES.contains(&l),
            "paste_store.rs import not on the allow-list: {l}"
        );
    }
    // PasteDir: a private field and ONE constructor, from an absolute home only.
    assert!(
        code.contains("pub struct PasteDir(PathBuf);"),
        "the field stays private"
    );
    assert_eq!(
        code.matches("PasteDir(").count(),
        2,
        "the struct and its one constructor"
    );
    assert_eq!(
        code.matches("PasteDir(home.join(DIR_UNDER_HOME))").count(),
        1,
        "built only from home + the pinned folder"
    );
    assert!(
        code.contains("(home.is_absolute() && plain).then("),
        "only for an absolute home"
    );
    for must in ["create_new", "OpenOptions::new", "fs::remove_file"] {
        assert!(full.contains(must), "non-vacuity: {must}");
    }
    // Never a replace, truncate or append; never a rename or hard link.
    for bad in [
        "truncate",
        "append",
        "rename",
        "hard_link",
        "fs::write",
        "File::create",
    ] {
        assert!(!code.contains(bad), "paste_store.rs names `{bad}`");
    }
}

/// `use`, `pub use`, `pub(crate) use` … lines (a re-export is an import too).
fn is_use_line(l: &str) -> bool {
    let rest = l
        .strip_prefix("pub(crate) ")
        .or_else(|| l.strip_prefix("pub(super) "))
        .or_else(|| l.strip_prefix("pub "))
        .unwrap_or(l);
    rest.starts_with("use ")
}

#[test]
fn use_scanner_sees_reexports() {
    assert!(is_use_line("pub use std::fs as store;"));
    assert!(is_use_line("pub(crate) use std::fs;"));
    assert!(is_use_line("use std::fs;"));
    assert!(!is_use_line("let user = 1;"));
}

/// Other modules may reach the writer only through its named items, by the module path.
const PASTE_ITEMS: &[&str] = &["PasteDir", "save", "remove", "prune", "PRUNE_AGE"];

#[test]
fn paste_store_is_reached_only_by_its_named_items() {
    let mut seen = 0;
    for e in fs::read_dir(SRC).unwrap() {
        let p = e.unwrap().path();
        if p.ends_with("paste_store.rs") {
            continue;
        }
        let code = code_of(&p);
        for (i, _) in code.match_indices("paste_store::") {
            let rest = &code[i + "paste_store::".len()..];
            let item: String = rest
                .chars()
                .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
                .collect();
            assert!(
                PASTE_ITEMS.contains(&item.as_str()),
                "{} reaches paste_store::{item} (allowed: {PASTE_ITEMS:?})",
                p.display()
            );
            seen += 1;
        }
        for bad in ["paste_store as", "paste_store::{", "paste_store::*"] {
            assert!(!code.contains(bad), "{} uses `{bad}`", p.display());
        }
    }
    assert!(seen >= 5, "non-vacuity: only {seen} uses found");
}

/// Only the binary's start-up names the paste folder (from `$HOME`); no other module can point
/// the writer somewhere else with `PasteDir::for_home(<any path>)`.
#[test]
fn only_main_builds_the_paste_dir() {
    let mut in_main = 0;
    for e in fs::read_dir(SRC).unwrap() {
        let p = e.unwrap().path();
        let full = code_of(&p);
        let code = full.split("#[cfg(test)]").next().unwrap();
        let n = code.matches("for_home").count();
        if p.ends_with("main.rs") {
            in_main = n;
        } else if p.ends_with("paste_store.rs") {
            assert_eq!(n, 1, "paste_store.rs: only the definition");
        } else {
            assert_eq!(n, 0, "{} calls for_home", p.display());
        }
    }
    assert_eq!(in_main, 1, "non-vacuity: main.rs builds it once");
}

/// The one folder the bridge writes in.
#[test]
fn paste_dir_is_pinned() {
    use observatory_bridge::paste_store;
    assert_eq!(paste_store::DIR_UNDER_HOME, ".cache/observatory/paste");
    assert_eq!(
        paste_store::dir_for(Path::new("/home/u")),
        Path::new("/home/u/.cache/observatory/paste")
    );
    let main = code_of(&Path::new(SRC).join("main.rs"));
    assert!(
        main.contains("paste_store::PasteDir::for_home(Path::new(&home))"),
        "the binary uses the pinned folder"
    );
    // The writer is reached only from these two files.
    for e in fs::read_dir(SRC).unwrap() {
        let p = e.unwrap().path();
        let code = code_of(&p);
        let named = has_word(&code, "paste_store");
        let may = p.ends_with("bridge.rs") || p.ends_with("main.rs") || p.ends_with("lib.rs");
        assert!(!named || may, "{} reaches paste_store", p.display());
    }
}

#[test]
fn allow_list_scanner_sees_writes() {
    let (p, m, b) =
        calls("fn f() { std::fs::write(p, x); fs::write(p, x); h.write_all(b); remove_file(p); }");
    assert!(
        p.contains("std::fs::write") && p.contains("fs::write"),
        "{p:?}"
    );
    assert!(m.contains("write_all"), "{m:?}");
    assert!(b.contains("remove_file"), "{b:?}");
}

/// No module may start processes or step outside safe Rust (fsro included). The one
/// exception: `tmux.rs` may name `Command`, under the checks of `tmux_runs_only_tmux_sends`.
#[test]
fn no_process_or_unsafe_anywhere() {
    for e in fs::read_dir(SRC).unwrap() {
        let p = e.unwrap().path();
        let code = code_of(&p);
        for bad in ["Command", "unsafe", "libc", "nix", "OpenOptions", "Stdio"] {
            if p.ends_with("tmux.rs") && (bad == "Command" || bad == "Stdio") {
                continue;
            }
            if (p.ends_with("paste_store.rs") || p.ends_with("record_store.rs"))
                && bad == "OpenOptions"
            {
                continue;
            }
            assert!(!has_word(&code, bad), "{} names `{bad}`", p.display());
        }
        if !p.ends_with("fsro.rs")
            && !p.ends_with("paste_store.rs")
            && !p.ends_with("record_store.rs")
        {
            assert!(
                !has_word(&code, "os"),
                "{}: std::os belongs in fsro.rs",
                p.display()
            );
        }
    }
}

#[test]
fn registry_reads_json_only_never_key_files() {
    let c = claude_tree("registry-select");
    let s = c.join("sessions");
    for n in [
        "123.json",
        "123.5f97aa.key",
        "456.json.bak",
        "789.JSONX",
        "key.json.key",
    ] {
        write(&s.join(n), "{}");
    }
    let names: Vec<String> = liveness::registry_files(&s)
        .iter()
        .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
        .collect();
    assert_eq!(names, ["123.json"]);
}

/// The registry entry for a live pid counts only when its start time matches.
#[cfg(target_os = "linux")]
#[test]
fn registry_entry_needs_live_pid_and_matching_start_time() {
    let me = std::process::id();
    let stat = fs::read_to_string("/proc/self/stat").unwrap();
    let start = liveness::stat_start_time(&stat).unwrap();
    let c = claude_tree("registry-live");
    let s = c.join("sessions");
    let entry = |pid: u32, start: u64, sid: &str| {
        format!(
            r#"{{"pid":{pid},"sessionId":"{sid}","cwd":"/x","procStart":"{start}","status":"busy","name":"T","extra":1}}"#
        )
    };
    write(&s.join(format!("{me}.json")), &entry(me, start, "good"));
    // A key file holding a VALID live entry: if scan ever reads a .key, "from-key" shows up.
    write(
        &s.join(format!("{me}.abc.key")),
        &entry(me, start, "from-key"),
    );

    let found = liveness::scan(&c).unwrap();
    let mine: Vec<_> = found.iter().filter(|p| p.pid == me).collect();
    assert_eq!(mine.len(), 1, "{found:?}");
    assert_eq!(mine[0].session_id.as_deref(), Some("good"));
    assert_eq!(mine[0].status.as_deref(), Some("busy"));
    assert!(
        found
            .iter()
            .all(|p| p.session_id.as_deref() != Some("from-key")),
        "a .key file was read: {found:?}"
    );

    // Same pid, wrong start time (pid reused): not counted from the registry.
    let tree2 = claude_tree("registry-reused");
    write(
        &tree2.join("sessions").join(format!("{me}.json")),
        &entry(me, start + 1, "stale"),
    );
    let found = liveness::scan(&tree2).unwrap();
    assert!(
        found
            .iter()
            .all(|p| p.session_id.as_deref() != Some("stale")),
        "{found:?}"
    );
}

/// String literals in `code` (escapes kept as written).
fn literals(code: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut it = code.chars().peekable();
    let mut prev = ' ';
    while let Some(c) = it.next() {
        // A char literal like '"' is not a string start.
        if c == '"' && prev != '\'' {
            let mut lit = String::new();
            while let Some(d) = it.next() {
                if d == '\\' {
                    lit.push(d);
                    if let Some(e) = it.next() {
                        lit.push(e);
                    }
                    continue;
                }
                if d == '"' {
                    break;
                }
                lit.push(d);
            }
            out.push(lit);
            prev = '"';
            continue;
        }
        prev = c;
    }
    out
}

#[test]
fn literal_scanner_sees_strings() {
    assert_eq!(
        literals(r#"c.args(["-L", s]); let q = '"'; x("a b\"c")"#),
        ["-L", r#"a b\"c"#]
    );
}

/// Every whitespace-free literal tmux.rs (outside its unit tests) may contain: the program,
/// the six subcommands, their flags, the key `Enter`, stdin `-`, the buffer prefix. A new
/// subcommand (`kill-server`, `run-shell`…) or another program fails here. `capture-pane`
/// was added on purpose: it only reads the pane's visible text (`-p` prints it to stdout
/// instead of a buffer), so a send can refuse when a menu is open there.
const TMUX_LITERALS: &[&str] = &[
    "tmux",
    "list-panes",
    "load-buffer",
    "paste-buffer",
    "delete-buffer",
    "send-keys",
    "capture-pane",
    "has-session",
    "new-window",
    "={name}",
    "={session}:",
    "-n",
    "-c",
    "--",
    "-L",
    "-a",
    "-F",
    "-b",
    "-",
    "-p",
    "-r",
    "-d",
    "-J",
    "-t",
    "Enter",
    "observatory-{tag}",
    "{sub}",
    "%",
];

#[test]
fn tmux_runs_only_tmux_sends() {
    let full = code_of(&Path::new(SRC).join("tmux.rs"));
    let code = full.split("#[cfg(test)]").next().unwrap();
    assert!(
        code.contains(r#"const TMUX_BIN: &str = "tmux";"#),
        "the program is tmux"
    );
    let news: Vec<_> = code.match_indices("Command::new(").collect();
    assert_eq!(news.len(), 1, "one place starts a process");
    assert!(
        code[news[0].0..].starts_with("Command::new(TMUX_BIN)"),
        "and it starts TMUX_BIN"
    );
    let lits = literals(code);
    let bare: Vec<&String> = lits.iter().filter(|l| !l.contains(' ')).collect();
    for l in &bare {
        assert!(
            TMUX_LITERALS.contains(&l.as_str()),
            "tmux.rs literal not on the allow-list: {l:?}"
        );
    }
    // The only spaced literal that reaches tmux's argv is the pane format.
    assert!(lits.iter().any(|l| l == "#{pane_id} #{pane_pid}"));
    for sub in [
        "list-panes",
        "load-buffer",
        "paste-buffer",
        "send-keys",
        "capture-pane",
    ] {
        assert!(bare.iter().any(|l| *l == sub), "non-vacuity: {sub}");
    }
    // The subcommand list is exactly these eight: capture-pane (read the screen) is the only one
    // added for images and the input-box check, and it only ever runs as
    // `capture-pane -p -J -t <pane>`; has-session and new-window are relaunch's.
    assert_eq!(
        observatory_bridge::tmux::SUBCOMMANDS,
        [
            "list-panes",
            "load-buffer",
            "paste-buffer",
            "delete-buffer",
            "send-keys",
            "capture-pane",
            "has-session",
            "new-window"
        ]
    );
    // has-session only asks (exact name); new-window opens ONE background window in an EXISTING
    // session (exact name), then `--` and the command as separate arguments (tmux passes them
    // on as they are; the command is the record's login-shell launch, pinned below). Compared
    // without whitespace or trailing commas, so formatting can't hide or fake a match.
    let flat: String = code.chars().filter(|c| !c.is_whitespace()).collect();
    let flat = flat.replace(",]", "]");
    assert!(flat.contains(r#"has.args(["-t",&format!("={name}")]);"#));
    assert!(
        flat.contains(r#"win.args(["-d","-t",&format!("={session}:"),"-n",name,"-c",cwd,"--"]);"#)
    );
    assert_eq!(
        flat.matches("win.args(").count(),
        2,
        "the flags, then the command"
    );
    assert!(flat.contains("win.args(command);"));
    assert_eq!(code.matches("self.cmd(\"new-window\")").count(), 1);
    // capture-pane only prints the visible pane (`-p`, `-J` joins wrapped lines), never into a
    // buffer or another pane.
    assert!(
        code.contains(r#"cap.args(["-p", "-J", "-t", pane]);"#),
        "capture-pane carries only -p, -J and the pane"
    );
    // `send-keys` only ever presses Enter: its argv is [-t, pane, Enter].
    assert!(
        code.contains(r#"enter.args(["-t", pane, "Enter"]);"#),
        "send-keys carries only Enter"
    );
    // The text goes in on stdin only (load-buffer `-`), never as an argument.
    assert!(code.contains(r#"load.args(["-b", buffer, "-"]);"#));
}

/// ALLOW-LIST for the second writer (relaunch records). Write-capable entries, each on purpose:
/// `fs::create_dir_all` and `fs::set_permissions` (the folder, 0700); `OpenOptions` with `write`,
/// `create_new` and `mode` (a NEW temp file, 0600); `write_all` and `flush` (its bytes);
/// `fs::rename` (the temp file onto `<session id>.json`, in the same folder); `fs::remove_file`
/// (the temp file after a failed write). Nothing truncates, appends, or names another folder.
const RECORD_PATHS: &[&str] = &[
    "OpenOptions::new",
    "RandomState::new",
    "Vec::new",
    "fs::Permissions::from_mode",
    "fs::create_dir_all",
    "fs::read_dir",
    "fs::read_to_string",
    "fs::remove_file",
    "fs::rename",
    "fs::set_permissions",
    "fs::symlink_metadata",
    "observatory_core::relaunch",
    "serde_json::from_str",
    "serde_json::to_string",
    "std::collections::hash_map::RandomState",
    "std::fs",
    "std::hash",
    "std::io::ErrorKind::AlreadyExists",
    "std::io::Write",
    "std::os::unix::fs::OpenOptionsExt",
    "std::os::unix::fs::PermissionsExt",
    "std::path",
    "std::process::id",
];
const RECORD_METHODS: &[&str] = &[
    "all",
    "and_then",
    "as_bytes",
    "as_encoded_bytes",
    "as_os_str",
    "build_hasher",
    "cmp",
    "create_new",
    "display",
    "file_name",
    "file_type",
    "finish",
    "flatten",
    "flush",
    "is_absolute",
    "is_dir",
    "into",
    "is_file",
    "is_none",
    "is_ok_and",
    "is_symlink",
    "join",
    "kind",
    "len",
    "map_err",
    "mode",
    "ok",
    "open",
    "path",
    "problem",
    "push",
    "sort_by",
    "split",
    "strip_suffix",
    "then",
    "to_str",
    "write",
    "write_all",
    "write_u64",
];
const RECORD_BARE: &[&str] = &[
    "Err",
    "Ok",
    "RecordDir",
    "Some",
    "cfg",
    "derive",
    "dir_for",
    "drop",
    "ensure_dir",
    "is_uuid",
    "load",
    "path",
    "random_stem",
    "save",
    "under_home",
];
const RECORD_USES: &[&str] = &[
    "use std::collections::hash_map::RandomState;",
    "use std::fs::{self, OpenOptions};",
    "use std::hash::{BuildHasher, Hasher};",
    "use std::io::Write;",
    "use std::path::{Path, PathBuf};",
    "use observatory_core::relaunch::{Record, is_uuid};",
    "use std::os::unix::fs::PermissionsExt;",
    "use std::os::unix::fs::OpenOptionsExt;",
    "use super::*;",
];

#[test]
fn record_store_uses_only_allow_listed_calls() {
    let full = code_of(&Path::new(SRC).join("record_store.rs"));
    let code = full.split("#[cfg(test)]\nmod tests").next().unwrap();
    let (paths, methods, bare) = calls(code);
    let check = |kind: &str, got: &BTreeSet<String>, allowed: &[&str]| {
        let extra: Vec<&String> = got
            .iter()
            .filter(|g| !allowed.contains(&g.as_str()))
            .collect();
        assert!(
            extra.is_empty(),
            "record_store.rs uses {kind} not on the allow-list: {extra:?}"
        );
        assert!(!got.is_empty(), "non-vacuity: no {kind} found");
    };
    check("paths", &paths, RECORD_PATHS);
    check("methods", &methods, RECORD_METHODS);
    check("bare calls", &bare, RECORD_BARE);
    for l in code.lines().map(str::trim).filter(|l| is_use_line(l)) {
        assert!(!l.starts_with("pub"), "record_store.rs re-exports: {l}");
        assert!(
            RECORD_USES.contains(&l),
            "record_store.rs import not on the allow-list: {l}"
        );
    }
    assert!(
        code.contains("pub struct RecordDir(PathBuf);"),
        "the field stays private"
    );
    assert_eq!(
        code.matches("RecordDir(").count(),
        2,
        "the struct and its one constructor"
    );
    assert_eq!(
        code.matches("RecordDir(home.join(DIR_UNDER_HOME))").count(),
        1,
        "built only from home + the pinned folder"
    );
    // The two names it writes: `<uuid>.json` and a temp `<uuid>.<16 hex>.tmp`, both in `dir`,
    // and only after the record passed every allow-pattern.
    assert_eq!(code.matches("dir.join(").count(), 2);
    assert!(code.contains(r#"dir.join(format!("{}.json", rec.session_id))"#));
    assert!(code.contains(r#"dir.join(format!("{}.{}.tmp", rec.session_id, random_stem()))"#));
    assert_eq!(code.matches("fs::rename(").count(), 1);
    assert!(code.contains("fs::rename(&tmp, &path)"));
    assert!(code.contains("if let Some(p) = rec.problem() {"));
    for bad in [
        "truncate",
        "append",
        "hard_link",
        "fs::write",
        "File::create",
        "copy",
    ] {
        assert!(!code.contains(bad), "record_store.rs names `{bad}`");
    }
}

/// Only the binary's start-up names the record folder (from `$HOME`), once; the writer is reached
/// only from bridge.rs, main.rs and lib.rs.
#[test]
fn record_dir_is_pinned_and_built_only_by_main() {
    use observatory_bridge::record_store;
    assert_eq!(record_store::DIR_UNDER_HOME, ".cache/observatory/relaunch");
    let mut in_main = 0;
    for e in fs::read_dir(SRC).unwrap() {
        let p = e.unwrap().path();
        let full = code_of(&p);
        let code = full.split("#[cfg(test)]").next().unwrap();
        let n = code.matches("under_home").count();
        if p.ends_with("main.rs") {
            in_main = n;
        } else if p.ends_with("record_store.rs") {
            assert_eq!(n, 1, "record_store.rs: only the definition");
        } else {
            assert_eq!(n, 0, "{} calls under_home", p.display());
        }
        let may = p.ends_with("bridge.rs") || p.ends_with("main.rs") || p.ends_with("lib.rs");
        assert!(
            !has_word(&full, "record_store") || may || p.ends_with("record_store.rs"),
            "{} reaches record_store",
            p.display()
        );
    }
    assert_eq!(in_main, 1, "non-vacuity: main.rs builds it once");
    let main = code_of(&Path::new(SRC).join("main.rs"));
    assert!(main.contains("record_store::RecordDir::under_home(Path::new(&home))"));
}

/// A relaunch starts only `bash -l -c 'exec claude "$@"' claude --resume <id> --name <name>
/// [--model m] [--permission-mode p]`,
/// from ONE place in the bridge, which is reached only from a `relaunch` request.
#[test]
fn new_window_runs_only_the_records_claude_command() {
    use observatory_core::relaunch::{CLAUDE_BIN, Record};
    assert_eq!(CLAUDE_BIN, "claude");
    let r = Record {
        session_id: "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d".into(),
        name: "Ada".into(),
        model: Some("opus[1m]".into()),
        permission_mode: Some("auto".into()),
        remote_control: None,
        cwd: "/w".into(),
        tmux_session: Some("s".into()),
    };
    assert_eq!(
        r.claude_argv(),
        [
            "claude",
            "--resume",
            "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d",
            "--name",
            "Ada",
            "--model",
            "opus[1m]",
            "--permission-mode",
            "auto"
        ]
    );
    // Through a login shell with a FIXED script; the values are positional arguments after it.
    use observatory_core::relaunch::{LOGIN_SCRIPT, LOGIN_SHELL};
    assert_eq!((LOGIN_SHELL, LOGIN_SCRIPT), ("bash", r#"exec claude "$@""#));
    let la = r.launch_argv();
    assert_eq!(la[..4], ["bash", "-l", "-c", r#"exec claude "$@""#]);
    assert_eq!(la[4..], r.claude_argv()[..]);
    let mut calls = 0;
    for e in fs::read_dir(SRC).unwrap() {
        let p = e.unwrap().path();
        let code = code_of(&p);
        let n = code.matches(".new_window(").count();
        if p.ends_with("bridge.rs") {
            calls = n;
            assert!(
                code.contains(".new_window(&session, &rec.name, &rec.cwd, &rec.launch_argv())?;")
            );
            // `relaunch` is called only from the `Request::Relaunch` arm.
            assert_eq!(code.matches("self.relaunch(").count(), 1);
            assert!(code.contains("Ok(Request::Relaunch { id, session_id }) => {\n                let result = match self.relaunch(&session_id) {"));
        } else {
            assert_eq!(n, 0, "{} opens a window", p.display());
        }
    }
    assert_eq!(calls, 1, "non-vacuity: one launch site");
}
