//! The pictures a question is about: the rule over synthetic turns, and the folder a
//! command opens for the human. Every record is built here from invented values (paths under
//! `/home/user`, ids `q-…`, times on a 2030 date); no line comes from a real log.

use observatory_core::question_pictures::{SHOWN, SPAN_MAX, question_pictures, visible};
use observatory_core::session::{ImageRef, ToolCall, opened_target};
use observatory_core::{ItemKind, Session};
use serde_json::{Value, json};

const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR4nGM4oaEBRwzIHAB22gjB9Lr9UAAAAABJRU5ErkJggg==";

/// A session fed record by record (`cwd` /home/user/proj, home /home/user).
struct Log {
    s: Session,
    n: u32,
}

impl Log {
    fn new() -> Self {
        let mut s = Session::new("-home-user-proj", "q-session");
        s.home = Some("/home/user".into());
        Log { s, n: 0 }
    }

    fn push(&mut self, kind: &str, content: Value) -> &mut Self {
        self.n += 1;
        let line = json!({
            "type": kind,
            "uuid": format!("q-{:03}", self.n),
            "timestamp": format!("2030-01-01T10:{:02}:{:02}.000Z", self.n / 60, self.n % 60),
            "cwd": "/home/user/proj",
            "sessionId": "q-session",
            "isSidechain": false,
            "message": {"id": format!("m-q-{:03}", self.n), "role": kind, "content": content},
        });
        self.s.push_line(&line.to_string());
        self
    }

    fn human(&mut self, text: &str) -> &mut Self {
        self.push("user", json!(text))
    }

    fn say(&mut self, text: &str) -> &mut Self {
        self.push("assistant", json!([{"type": "text", "text": text}]))
    }

    fn call(&mut self, id: &str, name: &str, input: Value) -> &mut Self {
        self.push(
            "assistant",
            json!([{"type": "tool_use", "id": id, "name": name, "input": input}]),
        )
    }

    fn result(&mut self, id: &str, content: Value) -> &mut Self {
        self.push(
            "user",
            json!([{"type": "tool_result", "tool_use_id": id, "content": content}]),
        )
    }

    /// A Read of a picture whose result shows it (one image part).
    fn read_picture(&mut self, id: &str, path: &str) -> &mut Self {
        self.call(id, "Read", json!({"file_path": path})).result(
            id,
            json!([{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": PNG}}]),
        )
    }

    fn bash(&mut self, id: &str, command: &str, output: &str) -> &mut Self {
        self.call(id, "Bash", json!({"command": command}))
            .result(id, json!(output))
    }

    /// A question asked and answered (its call and result are in the log only after the answer).
    fn answered_question(&mut self, id: &str) -> &mut Self {
        self.call(
            id,
            "AskUserQuestion",
            json!({"questions": [{"question": "Which one?", "options": [{"label": "A"}]}]}),
        )
        .result(id, json!("User has answered: A"))
    }

    fn tool(&mut self, id: &str) -> &mut ToolCall {
        self.s
            .items
            .iter_mut()
            .find_map(|i| match &mut i.kind {
                ItemKind::ToolCall(c) if c.id == id => Some(c),
                _ => None,
            })
            .unwrap_or_else(|| panic!("no call {id}"))
    }

    fn pictures(&self) -> Vec<String> {
        paths(&refs(&self.s.items))
    }

    /// The collapsed row: the paths it shows.
    fn row(&self) -> Vec<String> {
        let q = question_pictures(&self.s.items);
        let flags: Vec<Option<usize>> = q.iter().map(|p| p.folder).collect();
        visible(&flags)
            .into_iter()
            .map(|i| q[i].image.path().unwrap_or("").to_owned())
            .collect()
    }
}

fn refs(items: &[observatory_core::ChatItem]) -> Vec<ImageRef> {
    question_pictures(items)
        .into_iter()
        .map(|p| p.image)
        .collect()
}

fn paths(v: &[ImageRef]) -> Vec<String> {
    v.iter()
        .map(|r| r.path().unwrap_or("<no path>").to_owned())
        .collect()
}

fn home() -> Option<&'static str> {
    Some("/home/user")
}

#[test]
fn read_pictures_count_in_the_order_they_were_shown() {
    let mut l = Log::new();
    l.human("make two signs")
        .read_picture("r1", "/home/user/proj/mock/sign-b.png")
        .say("Here is the first.")
        .read_picture("r2", "/home/user/proj/mock/sign-a.png");
    let got = refs(&l.s.items);
    assert_eq!(
        paths(&got),
        [
            "/home/user/proj/mock/sign-b.png",
            "/home/user/proj/mock/sign-a.png"
        ]
    );
    assert!(
        got.iter().all(|r| matches!(r, ImageRef::Embedded { .. })),
        "a Read shows what the agent saw (the image part), as the chat does: {got:?}"
    );
}

#[test]
fn sent_files_reply_paths_and_printed_paths_all_count() {
    let mut l = Log::new();
    l.human("render it")
        .call(
            "s1",
            "SendUserFile",
            json!({"files": ["/home/user/proj/out/front.png"], "caption": "front"}),
        )
        .result("s1", json!("1 file(s) delivered to user."))
        .say("The side view is at /home/user/proj/out/side.webp too.")
        .bash(
            "b1",
            "python3 render.py",
            "saved /home/user/proj/out/top.jpg\nsaved relative.png\ndone",
        );
    assert_eq!(
        l.pictures(),
        [
            "/home/user/proj/out/front.png",
            "/home/user/proj/out/side.webp",
            "/home/user/proj/out/top.jpg"
        ],
        "a bare name in the output is not placeable and does not count"
    );
}

#[test]
fn printed_paths_count_only_for_bash() {
    let mut l = Log::new();
    l.human("look")
        .call("g1", "Grep", json!({"pattern": "png"}))
        .result(
            "g1",
            json!("/home/user/proj/notes.md: see /home/user/proj/old.png"),
        );
    assert!(l.tool("g1").more.output_images.is_empty());
    assert!(l.pictures().is_empty());
}

#[test]
fn a_result_before_its_call_still_keeps_the_printed_paths() {
    let mut l = Log::new();
    l.human("go")
        .result("b9", json!("wrote /home/user/proj/out/early.png"))
        .call("b9", "Bash", json!({"command": "make render"}));
    assert_eq!(
        paths(&l.tool("b9").more.output_images),
        ["/home/user/proj/out/early.png"]
    );
}

#[test]
fn a_folder_opened_with_explorer_counts_even_with_a_wrong_distro_name() {
    let mut l = Log::new();
    l.human("design the signs")
        .read_picture("r1", "/home/user/proj/mock/qsign-lo-1.png")
        .read_picture("r2", "/home/user/proj/mock/qsign-lo-2.png")
        .bash(
            "e1",
            r"cd /tmp && explorer.exe '\\wsl.localhost\Ubuntu\home\user\proj\mock'",
            "",
        );
    assert_eq!(
        l.tool("e1").more.opened.as_deref(),
        Some("/home/user/proj/mock"),
        "the UNC folder maps to its Linux path whatever the distro name"
    );
    // The bridge lists the folder (newest first); core only reads what it filled in.
    l.tool("e1").more.folder_images = vec![
        ImageRef::file("/home/user/proj/mock/qsign-lo-3.png"),
        ImageRef::file("/home/user/proj/mock/qsign-lo-2.png"),
        ImageRef::file("/home/user/proj/mock/qsign-lo-1.png"),
    ];
    assert_eq!(
        l.pictures(),
        [
            "/home/user/proj/mock/qsign-lo-1.png",
            "/home/user/proj/mock/qsign-lo-2.png",
            "/home/user/proj/mock/qsign-lo-3.png"
        ],
        "shown pictures first, in order; then the folder's others, newest first, once each"
    );
}

#[test]
fn a_question_with_no_pictures_has_none() {
    let mut l = Log::new();
    l.read_picture("r0", "/home/user/proj/old.png")
        .human("which database?")
        .bash("b1", "ls src", "main.rs\nlib.rs")
        .say("Two options.");
    assert!(
        l.pictures().is_empty(),
        "pictures before the human's message are another turn's: {:?}",
        l.pictures()
    );
}

#[test]
fn an_answered_question_ends_the_span() {
    let mut l = Log::new();
    l.human("logos")
        .read_picture("r1", "/home/user/proj/logo-1.png")
        .answered_question("q1")
        .read_picture("r2", "/home/user/proj/logo-2.png");
    assert_eq!(l.pictures(), ["/home/user/proj/logo-2.png"]);
}

/// Only human input starts a span; a message from another agent does not.
#[test]
fn a_message_from_another_agent_does_not_start_a_span() {
    let mut l = Log::new();
    l.human("earlier")
        .read_picture("r1", "/home/user/proj/before.png")
        .push(
            "user",
            json!("<cross-session-message from=\"x\" from-name=\"Lead\">pick one</cross-session-message>"),
        )
        .read_picture("r2", "/home/user/proj/after.png");
    assert_eq!(
        l.pictures(),
        ["/home/user/proj/before.png", "/home/user/proj/after.png"]
    );
}

#[test]
fn with_more_than_six_the_row_is_the_last_six() {
    let mut l = Log::new();
    l.human("go");
    for i in 0..9 {
        l.read_picture(&format!("r{i}"), &format!("/home/user/proj/early-{i}.png"));
    }
    l.call(
        "s1",
        "SendUserFile",
        json!({"files": ["/home/user/proj/pick-1.png", "/home/user/proj/pick-2.png"]}),
    )
    .result("s1", json!("2 file(s) delivered to user."));
    assert_eq!(l.pictures().len(), 11);
    assert_eq!(
        l.row(),
        [
            "/home/user/proj/early-5.png",
            "/home/user/proj/early-6.png",
            "/home/user/proj/early-7.png",
            "/home/user/proj/early-8.png",
            "/home/user/proj/pick-1.png",
            "/home/user/proj/pick-2.png"
        ],
        "the ones closest to the question, still in order"
    );
    assert_eq!(SHOWN, 6);
}

/// Reads, then a folder opened (listed by the bridge newest first; filled in here): the unread
/// ones newest, then the read ones.
fn reads_then_folder(reads: usize, folder: usize) -> Log {
    let mut l = Log::new();
    l.human("design the signs");
    for i in 0..reads {
        l.read_picture(
            &format!("r{i}"),
            &format!("/home/user/proj/mock/qsign-read-{i}.png"),
        );
    }
    l.bash("e1", "explorer.exe /home/user/proj/mock", "");
    let mut listed: Vec<ImageRef> = (0..folder - reads)
        .rev()
        .map(|i| ImageRef::file(format!("/home/user/proj/mock/qsign-new-{i}.png")))
        .collect();
    listed.extend(
        (0..reads)
            .rev()
            .map(|i| ImageRef::file(format!("/home/user/proj/mock/qsign-read-{i}.png"))),
    );
    l.tool("e1").more.folder_images = listed;
    l
}

/// The simplest case: 3 reads and a folder of 4 → the 3 reads and the newest unread one.
#[test]
fn three_reads_and_a_folder_of_four() {
    let l = reads_then_folder(3, 4);
    assert_eq!(
        l.row(),
        [
            "/home/user/proj/mock/qsign-read-0.png",
            "/home/user/proj/mock/qsign-read-1.png",
            "/home/user/proj/mock/qsign-read-2.png",
            "/home/user/proj/mock/qsign-new-0.png"
        ]
    );
}

/// 2 reads and a folder of 12 → the 2 reads and the 4 newest of the other 10; the other 6
/// are behind "+N more".
#[test]
fn two_reads_and_a_folder_of_twelve() {
    let l = reads_then_folder(2, 12);
    assert_eq!(l.pictures().len(), 12);
    assert_eq!(
        l.row(),
        [
            "/home/user/proj/mock/qsign-read-0.png",
            "/home/user/proj/mock/qsign-read-1.png",
            "/home/user/proj/mock/qsign-new-9.png",
            "/home/user/proj/mock/qsign-new-8.png",
            "/home/user/proj/mock/qsign-new-7.png",
            "/home/user/proj/mock/qsign-new-6.png"
        ]
    );
}

/// A folder opened BEFORE one of its pictures was read: the read still counts as shown.
#[test]
fn a_read_after_the_folder_counts_as_shown() {
    let mut l = Log::new();
    l.human("x")
        .bash("e1", "explorer.exe /home/user/proj/mock", "");
    l.tool("e1").more.folder_images = (0..8)
        .rev()
        .map(|i| ImageRef::file(format!("/home/user/proj/mock/f-{i}.png")))
        .collect();
    l.read_picture("r1", "/home/user/proj/mock/f-0.png");
    let q = question_pictures(&l.s.items);
    let read = q
        .iter()
        .find(|p| p.image.path() == Some("/home/user/proj/mock/f-0.png"))
        .unwrap();
    assert!(
        read.folder.is_none(),
        "the oldest folder picture was read: explicit"
    );
    assert_eq!(q.len(), 8, "once each");
    assert_eq!(l.row().len(), 6);
    assert!(l.row().contains(&"/home/user/proj/mock/f-0.png".to_owned()));
}

/// With two folders opened back to back: the last-opened one fills first, newest first.
#[test]
fn two_folders_back_to_back_the_last_opened_fills_first() {
    let mut l = Log::new();
    l.human("x")
        .bash("ea", "explorer.exe /home/user/proj/a", "")
        .bash("eb", "explorer.exe /home/user/proj/b", "");
    for (id, d) in [("ea", "a"), ("eb", "b")] {
        l.tool(id).more.folder_images = (1..=4)
            .map(|i| ImageRef::file(format!("/home/user/proj/{d}/{d}{i}.png")))
            .collect();
    }
    let row: Vec<String> = l
        .row()
        .iter()
        .map(|p| p.rsplit('/').next().unwrap().to_owned())
        .collect();
    assert_eq!(
        row,
        ["a1.png", "a2.png", "b1.png", "b2.png", "b3.png", "b4.png"]
    );
}

/// A link and its real file are one picture (the bridge set `real`).
#[test]
fn a_link_and_its_real_path_are_one_picture() {
    let mut l = Log::new();
    l.human("x")
        .say("see")
        .bash("e1", "explorer.exe /home/user/proj/store", "");
    if let ItemKind::AssistantText { images, .. } = &mut l.s.items[1].kind {
        images.push(ImageRef::File {
            path: "/home/user/proj/link/a.png".into(),
            real: Some("/home/user/proj/store/a.png".into()),
        });
    } else {
        panic!("not the reply");
    }
    l.tool("e1").more.folder_images = vec![
        ImageRef::file("/home/user/proj/store/b.png"),
        ImageRef::file("/home/user/proj/store/a.png"),
    ];
    assert_eq!(
        l.pictures(),
        ["/home/user/proj/link/a.png", "/home/user/proj/store/b.png"]
    );
}

#[test]
fn a_span_keeps_at_most_the_newest_200() {
    let mut l = Log::new();
    l.human("x");
    let names: Vec<String> = (0..SPAN_MAX + 5)
        .map(|i| format!("/home/user/proj/many/p{i:03}.png"))
        .collect();
    l.say(&names.join("\n"));
    let got = l.pictures();
    assert_eq!(got.len(), SPAN_MAX);
    assert_eq!(got[0], "/home/user/proj/many/p005.png");
}

#[test]
fn opened_target_reads_each_opener() {
    let cwd = Some("/home/user/proj");
    let cases: &[(&str, Option<&str>)] = &[
        (
            r"explorer.exe '\\wsl$\Other\home\user\a'",
            Some("/home/user/a"),
        ),
        (
            r#"explorer.exe "\\\\wsl.localhost\\Debian-12\\home\\user\\b""#,
            Some("/home/user/b"),
        ),
        ("explorer.exe .", Some("/home/user/proj")),
        ("explorer.exe out/shots", Some("/home/user/proj/out/shots")),
        (
            r"/mnt/c/Windows/explorer.exe 'C:\Users\me\Pictures'",
            Some("/mnt/c/Users/me/Pictures"),
        ),
        (
            "explorer.exe \"$(wslpath -w /home/user/proj/mock)\"",
            Some("/home/user/proj/mock"),
        ),
        (
            "explorer.exe `wslpath -w ~/renders`",
            Some("/home/user/renders"),
        ),
        ("wslview /home/user/proj/out", Some("/home/user/proj/out")),
        ("xdg-open ~/proj/shot.png", Some("/home/user/proj/shot.png")),
        (
            r#"cmd.exe /c start "" 'D:\art\final'"#,
            Some("/mnt/d/art/final"),
        ),
        (
            r#"powershell.exe -NoProfile -Command "Start-Process '/home/user/proj/gallery'""#,
            Some("/home/user/proj/gallery"),
        ),
        (
            r#"powershell.exe -c "Invoke-Item C:\pics""#,
            Some("/mnt/c/pics"),
        ),
        (
            "explorer.exe /home/user/a; wslview /home/user/b",
            Some("/home/user/b"),
        ),
        ("sudo -u user xdg-open /home/user/s", Some("/home/user/s")),
        ("timeout 5 explorer.exe /home/user/t", Some("/home/user/t")),
        ("DISPLAY=:0 wslview /home/user/v", Some("/home/user/v")),
        (
            "env A=b nohup xdg-open /home/user/w &",
            Some("/home/user/w"),
        ),
        (
            "cd ~/proj/mock && explorer.exe .",
            Some("/home/user/proj/mock"),
        ),
        ("cd ~ && explorer.exe pics", Some("/home/user/pics")),
        ("cd && explorer.exe pics", Some("/home/user/pics")),
        (
            "explorer.exe //wsl.localhost/Ubuntu/home/user/f1",
            Some("/home/user/f1"),
        ),
        (
            "explorer.exe '//wsl$/Other/home/user/f2'",
            Some("/home/user/f2"),
        ),
        (r#"cmd.exe /c "start D:\art""#, Some("/mnt/d/art")),
        ("echo explorer.exe /p/mock", None),
        (r#"grep -rn "explorer.exe" /p/mock"#, None),
        ("rg 'xdg-open' ~/p", None),
        ("git log --grep explorer -- crates/core", None),
        ("ls /mnt/c/Windows/explorer.exe /p/mock", None),
        (r#"powershell.exe -c "echo Start-Process /p/mock""#, None),
        ("xdg-open https://example.com/x.png", None),
        ("explorer.exe \"$DIR\"", None),
        ("explorer.exe *.png", None),
        (
            "cd elsewhere && explorer.exe out",
            Some("/home/user/proj/elsewhere/out"),
        ),
        ("cd \"$X\" && explorer.exe out", None),
        ("ls /home/user/proj/mock", None),
        ("npm start /home/user/proj", None),
    ];
    for (cmd, want) in cases {
        assert_eq!(
            opened_target(cmd, cwd, home()).as_deref(),
            *want,
            "command: {cmd}"
        );
    }
}

#[test]
fn explorer_on_one_picture_names_that_picture() {
    let mut l = Log::new();
    l.human("show me")
        .bash("e1", "explorer.exe /home/user/proj/one.png", "");
    let c = l.tool("e1");
    assert_eq!(
        c.more.opened, None,
        "a picture file is not a folder to list"
    );
    assert_eq!(paths(&c.images), ["/home/user/proj/one.png"]);
}

/// The wire: a call without the new fields (an older bridge) reads as none; a call with them
/// round-trips; and a call with a field this build does not know (a newer bridge) still reads.
#[test]
fn tool_call_fields_are_serde_default_both_ways() {
    let old = json!({"id": "t1", "name": "Bash", "message_id": null, "summary": "Ran ls",
        "input": "{}", "input_truncated": false, "result": null, "images": []});
    let c: ToolCall = serde_json::from_value(old.clone()).unwrap();
    assert!(
        c.more.output_images.is_empty()
            && c.more.opened.is_none()
            && c.more.folder_images.is_empty()
    );
    assert_eq!(
        serde_json::to_value(&c).unwrap(),
        old,
        "none of the new fields go out when empty"
    );
    let mut new = c.clone();
    new.more.opened = Some("/home/user/proj/mock".into());
    new.more.folder_images = vec![ImageRef::file("/home/user/proj/mock/a.png")];
    new.more.output_images = vec![ImageRef::file("/home/user/proj/out/b.png")];
    let back: ToolCall = serde_json::from_str(&serde_json::to_string(&new).unwrap()).unwrap();
    assert_eq!(back, new);
    let mut future = old;
    future["a_field_from_a_later_bridge"] = json!([1, 2]);
    assert!(serde_json::from_value::<ToolCall>(future).is_ok());
}
