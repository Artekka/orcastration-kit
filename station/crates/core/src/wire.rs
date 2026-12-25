//! Wire form between the WSL bridge and the Windows app: one JSON object per line (JSON Lines) on
//! the bridge's stdout. Every frame is a [`Frame`], tagged by `"frame"`:
//!
//! ```json
//! {"frame":"hello","protocol":6,"distro":"Ubuntu","seats":["Orca"]}
//! {"frame":"session","project":"my-app","session":{"meta":{…},"status":{…},"items":[…],"stats":{…}}}
//! {"frame":"patch","session_id":"…","meta":{…},"status":{…},"stats":{…},"len":42,"items":[{"index":41,"item":{…}}]}
//! {"frame":"gone","session_id":"…"}
//! ```
//!
//! - `hello` comes first; the app refuses a `protocol` it does not know.
//! - `session` is a FULL snapshot of one session (meta, status, items). The bridge sends one when a
//!   session appears and again whenever it changes; the app replaces what it held for that
//!   `session_id` and regroups threads with [`crate::thread`] rules (same project + agent name).
//!   Items are already trimmed (see [`crate::session::MAX_TOOL_TEXT`]), so snapshots stay small.
//! - `patch` is an update to a session the app already holds from a `session` frame: new `meta`,
//!   `status` and `stats`, the session's item count `len`, and only the items that changed, by
//!   index. Apply it with [`apply_patch`]: set `items[index] = item` for each entry (an index at or
//!   past the end appends), then cut the list to `len`. So one new log line costs a few items, not
//!   the whole session. A `patch` for a session the app does not hold is ignored (a full `session`
//!   frame for it comes first).
//! - `gone` means the session's process is no longer running (the app dims it; never an error).
//! - `send_result` answers one [`Request::Send`] by its `id`: `sent` or `refused` with a reason.
//! - `answer_result` answers one [`Request::Answer`] by its `id`: `answered`, `refused` or
//!   `uncertain` (with the last screen).
//! - `perf` is what each running agent costs, sent only while the app asked (`perf` request).
//!
//! **The other direction:** the app writes [`Request`] lines (JSON Lines) on the bridge's
//! stdin. `send`: type `text` into the tmux pane of the live session `session_id`, as the
//! human's own message, with up to [`IMAGE_MAX_COUNT`] pasted PNG images (`images`, base64,
//! optional). `answer`: answer the open question of live session `session_id` (sent only on
//! the card's Submit; see [`crate::question`]). `perf`: start (`on: true`) or stop the `perf`
//! frames, sent when the Performance view opens or closes (see [`crate::perf`]). Nothing else
//! is ever accepted:
//!
//! ```json
//! {"cmd":"send","id":7,"session_id":"…","text":"hello\nsecond line"}
//! {"cmd":"send","id":8,"session_id":"…","text":"what is this?","images":["iVBORw0KGgo…"]}
//! {"cmd":"answer","id":9,"session_id":"…","answer":{"fingerprint":"…","picks":["Beta"]}}
//! ```
//!
//! Item kinds are tagged by `"kind"` (`user_text`, `slash_command`, `agent_message`, `notice`,
//! `assistant_text`, `thinking`, `tool_call`); see [`crate::session::ItemKind`].

use serde::{Deserialize, Serialize};

use crate::pages::Page;
use crate::question::{Answer, AnswerResult};
use crate::session::{ChatItem, ImageRef, ItemKind, LineStats, Session, SessionMeta, Status};

/// 2: images by reference (`ImageRef`), `log_path`, `Hello.distro`.
/// 3: published pages (`Session.pages`, `Patch.pages`). 4: `Gallery`.
/// 5: typing to an agent: [`Request`] on stdin, `SendResult` (sent/refused/uncertain),
/// `Status.tmux`. 6: `Hello.seats` and `Hello.note` (the bridge config).
/// 7: `Request::Send.images` (pasted PNG images).
/// 8: relaunching a gone agent (a separate change; app and bridge compare the number by equality).
/// 9: `Status.background` (registry `shell`: a background command is running).
/// 10: answering a question: `Status.question`, [`Request::Answer`], `AnswerResult`.
/// 11: question sets one tab at a time: `Question.review` / `unanswered` / `tabs_answered`,
/// `AnswerResult::TabDone`.
/// 12: answering a permission prompt (a separate change; app and bridge compare the number by equality).
/// 13: files an agent sent the human: `ToolCall.sent` (caption, non-image files).
/// 14: picture files a reply names: `AssistantText.images`.
/// 15: `.glb` 3D models ride in the same image lists (sent files, reply-text paths).
/// 16: `ImageRef::File.real` and `GalleryItem.real`: the path with symlinks resolved.
/// 17: what each agent costs: [`Request::Perf`] and `Frame::Perf` ([`crate::perf`]).
/// 18: the pictures behind a question: `ToolCall` fields `output_images` (paths a
/// command printed), `opened` (a folder opened for the human) and `folder_images` (its
/// pictures, listed by the bridge).
pub const PROTOCOL: u32 = 18;

/// Longest text one [`Request::Send`] may carry, in bytes.
pub const SEND_MAX_BYTES: usize = 32 * 1024;

/// Most images one [`Request::Send`] may carry.
pub const IMAGE_MAX_COUNT: usize = 4;

/// Largest image one [`Request::Send`] may carry: the PNG file's bytes (before base64).
pub const IMAGE_MAX_BYTES: usize = 5 * 1024 * 1024;

/// Length of the standard (padded) base64 text of `n` bytes.
pub const fn base64_len(n: usize) -> usize {
    n.div_ceil(3) * 4
}

/// Longest request line the bridge reads; a longer one is dropped unread. Text part: a JSON
/// string of [`SEND_MAX_BYTES`] can grow up to 4× when escaped, plus 1 KB for the other fields
/// (the text-only cap since protocol 5). Image part: per image its base64 text plus its two
/// quotes and a comma, plus the field itself (`,"images":[]`).
pub const REQUEST_LINE_MAX: usize = 4 * SEND_MAX_BYTES
    + 1024
    + IMAGE_MAX_COUNT * (base64_len(IMAGE_MAX_BYTES) + 3)
    + r#","images":[]"#.len();

/// The first bytes of every PNG file.
pub const PNG_MAGIC: &[u8] = b"\x89PNG\r\n\x1a\n";

/// At most this many gallery images go over the wire per project: the newest.
pub const GALLERY_MAX: usize = 2_000;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "frame", rename_all = "snake_case")]
pub enum Frame {
    Hello {
        protocol: u32,
        /// The bridge's WSL distro (`$WSL_DISTRO_NAME`): the app reads WSL paths through
        /// `\\wsl.localhost\<distro>\…`.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        distro: Option<String>,
        /// Agent names shown as seats, from the bridge config (the app's own flag/env win).
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        seats: Vec<String>,
        /// One line for the window when the config is missing or bad: where it goes, what failed.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        note: Option<String>,
    },
    Session {
        project: String,
        session: Box<Session>,
    },
    Patch {
        session_id: String,
        /// Boxed only to keep `Frame` small; on the wire it is the plain object.
        meta: Box<SessionMeta>,
        status: Status,
        stats: LineStats,
        /// The session's item count after this patch.
        len: usize,
        /// Changed or new items, by index, ascending.
        items: Vec<IndexedItem>,
        /// The session's whole page list (small records).
        #[serde(default)]
        pages: Vec<Page>,
    },
    Gone {
        session_id: String,
    },
    /// A project's gallery: the newest [`GALLERY_MAX`] images of its folders, newest first.
    /// Sent whole at startup and again whenever the list changes. Paths only, never bytes.
    Gallery {
        project: String,
        /// Images found in all its folders (may exceed `items.len()`).
        total: u32,
        items: Vec<GalleryItem>,
    },
    /// The answer to the [`Request::Send`] with this `id`.
    SendResult {
        id: u64,
        result: SendResult,
    },
    /// The answer to the [`Request::Answer`] with this `id`.
    AnswerResult {
        id: u64,
        result: AnswerResult,
    },
    /// What each running agent costs right now, heaviest first. Sent about once a second, only
    /// between the app's [`Request::Perf`] `on` and `off` ([`crate::perf`]).
    Perf {
        #[serde(default)]
        agents: Vec<AgentUsage>,
    },
}

/// One running agent's own process plus everything it started, at one sample.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AgentUsage {
    /// The agent's own process (its session-registry pid).
    pub pid: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    /// The registry's agent name, for an agent the app holds no session of.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// Share of the CPUs Linux can use (all of the machine's unless `.wslconfig` limits them)
    /// since the previous sample, 0–100; `None` on the first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cpu_pct: Option<f32>,
    /// Resident memory of all its processes (shared pages counted in each).
    #[serde(default)]
    pub memory_bytes: u64,
    /// Its processes, its own included.
    #[serde(default)]
    pub processes: u32,
}

/// What happened to one send.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum SendResult {
    /// Pasted into the agent's pane and submitted with one Enter.
    Sent,
    /// Nothing was typed anywhere; `reason` is one plain sentence for the human.
    Refused { reason: String },
    /// Something failed or changed AFTER the paste started: the text may be sitting in the
    /// agent's input box (not submitted). The human checks before sending again.
    Uncertain { reason: String },
}

/// One line the app writes on the bridge's stdin. `send` is the only request there is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case", deny_unknown_fields)]
pub enum Request {
    /// The human pressed Send: type `text` into the pane of live session `session_id`, after
    /// attaching `images` (PNG files, standard base64).
    Send {
        id: u64,
        session_id: String,
        text: String,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        images: Vec<String>,
    },
    /// The human pressed Submit on the question card of live session `session_id`: press the
    /// keys that give `answer` in its picker, re-checking the screen before every key
    /// ([`crate::question`]).
    Answer {
        id: u64,
        session_id: String,
        answer: Answer,
    },
    /// The Performance view opened (`on`) or closed: start or stop `perf` frames.
    Perf { on: bool },
}

impl Request {
    pub fn to_line(&self) -> String {
        serde_json::to_string(self).expect("request serialization cannot fail")
    }

    pub fn from_line(line: &str) -> Result<Self, serde_json::Error> {
        serde_json::from_str(line)
    }
}

/// Why `text` may not be typed into a terminal, or `None` when it may. Shared by the app (to
/// say so before sending) and the bridge (which checks again). Refused: empty or blank, longer
/// than [`SEND_MAX_BYTES`], or any control character other than newline and tab. An ESC could
/// end the bracketed paste early and turn the rest into keystrokes; a CR could submit early.
pub fn send_text_problem(text: &str) -> Option<String> {
    if text.trim().is_empty() {
        return Some("The message is empty.".into());
    }
    text_rule_problem(text)
}

/// The length and control-character rules of [`send_text_problem`], without the empty check.
fn text_rule_problem(text: &str) -> Option<String> {
    if text.len() > SEND_MAX_BYTES {
        return Some(format!(
            "The message is too long ({} KB; at most {} KB).",
            text.len().div_ceil(1024),
            SEND_MAX_BYTES / 1024
        ));
    }
    if let Some(c) = text
        .chars()
        .find(|&c| c.is_control() && c != '\n' && c != '\t')
    {
        return Some(format!(
            "The message holds a control character (U+{:04X}) that can't be typed safely.",
            c as u32
        ));
    }
    None
}

/// Why a send with `text` and `images` (PNG bytes, decoded) may not go out, or `None`. Without
/// images this is [`send_text_problem`]. With images the text may be empty (an image alone),
/// but a non-empty text follows the same rules; images: at most [`IMAGE_MAX_COUNT`], each a PNG
/// (by its first bytes) of at most [`IMAGE_MAX_BYTES`].
pub fn send_problem(text: &str, images: &[&[u8]]) -> Option<String> {
    if images.is_empty() {
        return send_text_problem(text);
    }
    if let Some(p) = text_rule_problem(text) {
        return Some(p);
    }
    if images.len() > IMAGE_MAX_COUNT {
        return Some(format!(
            "Too many images ({}; at most {IMAGE_MAX_COUNT} per message).",
            images.len()
        ));
    }
    for (i, img) in images.iter().enumerate() {
        if let Some(p) = image_problem(img) {
            return Some(format!("Image {} {p}", i + 1));
        }
    }
    None
}

/// Why one image (PNG file bytes) may not be sent, or `None`.
pub fn image_problem(png: &[u8]) -> Option<String> {
    if png.len() > IMAGE_MAX_BYTES {
        return Some(format!(
            "is too large ({:.1} MB; at most {} MB).",
            png.len() as f64 / (1024.0 * 1024.0),
            IMAGE_MAX_BYTES / (1024 * 1024)
        ));
    }
    if !png.starts_with(PNG_MAGIC) {
        return Some("is not a PNG image.".into());
    }
    None
}

/// One image file of a gallery.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GalleryItem {
    /// Absolute path as the bridge sees it (a WSL path), as the folder pattern names it.
    pub path: String,
    /// The same file with every symlink resolved, only when it differs from `path` (see
    /// `ImageRef::File.real`). The app reads this one and shows `path`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub real: Option<String>,
    /// Modified time, Unix milliseconds.
    pub mtime_ms: i64,
    pub size: u64,
}

/// One item of a [`Frame::Patch`] and its position in the session's item list.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct IndexedItem {
    pub index: usize,
    pub item: ChatItem,
}

impl Frame {
    /// One line of JSON (no newline).
    pub fn to_line(&self) -> String {
        serde_json::to_string(self).expect("frame serialization cannot fail")
    }

    pub fn from_line(line: &str) -> Result<Self, serde_json::Error> {
        serde_json::from_str(line)
    }

    /// Every tool call in this frame that opened something for the human
    /// ([`crate::session::MorePictures::opened`]), with its folder's picture list to fill.
    pub fn for_each_opened_mut(&mut self, f: &mut dyn FnMut(&str, &mut Vec<ImageRef>)) {
        fn item(it: &mut ChatItem, f: &mut dyn FnMut(&str, &mut Vec<ImageRef>)) {
            if let ItemKind::ToolCall(c) = &mut it.kind
                && let Some(dir) = &c.more.opened
            {
                f(dir, &mut c.more.folder_images);
            }
        }
        match self {
            Frame::Session { session, .. } => session.items.iter_mut().for_each(|it| item(it, f)),
            Frame::Patch { items, .. } => items.iter_mut().for_each(|it| item(&mut it.item, f)),
            _ => {}
        }
    }

    /// Every picture file this frame names (`ImageRef::File` in its items, gallery items), as
    /// written, with its `real` slot, in item order. Core never fills the slot itself.
    pub fn for_each_file_mut(&mut self, f: &mut dyn FnMut(&str, &mut Option<String>)) {
        fn refs(v: &mut [ImageRef], f: &mut dyn FnMut(&str, &mut Option<String>)) {
            for r in v {
                if let ImageRef::File { path, real } = r {
                    f(path, real);
                }
            }
        }
        fn item(it: &mut ChatItem, f: &mut dyn FnMut(&str, &mut Option<String>)) {
            match &mut it.kind {
                ItemKind::UserText { images, .. } | ItemKind::AssistantText { images, .. } => {
                    refs(images, f)
                }
                ItemKind::ToolCall(c) => {
                    refs(&mut c.images, f);
                    refs(&mut c.more.output_images, f);
                    refs(&mut c.more.folder_images, f);
                }
                _ => {}
            }
        }
        match self {
            Frame::Session { session, .. } => {
                for it in &mut session.items {
                    item(it, f);
                }
            }
            Frame::Patch { items, .. } => {
                for it in items {
                    item(&mut it.item, f);
                }
            }
            Frame::Gallery { items, .. } => {
                for it in items {
                    f(&it.path, &mut it.real);
                }
            }
            _ => {}
        }
    }

    /// A [`Frame::Patch`] carrying `session`'s header and the items at `changed` (indexes past
    /// the end are skipped; duplicates are sent once).
    pub fn patch(session: &Session, changed: impl IntoIterator<Item = usize>) -> Frame {
        let mut idx: Vec<usize> = changed
            .into_iter()
            .filter(|&i| i < session.items.len())
            .collect();
        idx.sort_unstable();
        idx.dedup();
        Frame::Patch {
            session_id: session.meta.session_id.clone(),
            meta: Box::new(session.meta.clone()),
            status: session.status.clone(),
            stats: session.stats,
            len: session.items.len(),
            items: idx
                .into_iter()
                .map(|index| IndexedItem {
                    index,
                    item: session.items[index].clone(),
                })
                .collect(),
            pages: session.pages.clone(),
        }
    }
}

/// Apply a [`Frame::Patch`]'s fields to the session the app holds (see the module doc). Returns
/// false, changing nothing, when `frame` is not a patch for `held`.
pub fn apply_patch(held: &mut Session, frame: &Frame) -> bool {
    let Frame::Patch {
        session_id,
        meta,
        status,
        stats,
        len,
        items,
        pages,
    } = frame
    else {
        return false;
    };
    if *session_id != held.meta.session_id {
        return false;
    }
    held.meta = (**meta).clone();
    held.status = status.clone();
    held.stats = *stats;
    for IndexedItem { index, item } in items {
        if *index < held.items.len() {
            held.items[*index] = item.clone();
        } else {
            held.items.push(item.clone());
        }
    }
    held.items.truncate(*len);
    held.pages = pages.clone();
    true
}
