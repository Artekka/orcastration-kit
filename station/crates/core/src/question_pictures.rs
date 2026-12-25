//! The pictures a question is about: shown on the question card, above the choices,
//! so the human never has to hunt for what they are asked about.
//!
//! **The span.** While the picker is open the question is not in the log yet (see
//! [`crate::question`]), so the items after the last turn start ARE its turn: the human's last
//! message or slash command, or the last answered `AskUserQuestion`, whichever is later. A
//! message from another agent does not start one: only human input does.
//!
//! **The list** ([`question_pictures`]), in the order shown: every picture a reply names
//! ([`ItemKind::AssistantText`] `images`), and per tool call its `images` (what a Read showed,
//! what `SendUserFile` sent, files a command names) then `more.output_images` (paths a command
//! printed): these the agent showed EXPLICITLY. At a call that opened a folder, its pictures
//! (`more.folder_images`, newest first) that were not shown explicitly anywhere in the span. One
//! picture per file (its written or real path), at most [`SPAN_MAX`] (the newest kept).
//!
//! **The row** ([`visible`]): the last [`SHOWN`] explicit pictures, then folder
//! pictures fill any free places, newest first; the rest are behind "+N more", in list order.

use std::collections::HashSet;

use crate::session::{ChatItem, ImageRef, ItemKind};

/// Thumbnails the card shows before "+N more" (see [`visible`]).
pub const SHOWN: usize = 6;
/// Most pictures one question carries (the newest kept).
pub const SPAN_MAX: usize = 200;

/// The tool whose answered call ends a question's span.
pub const ASK_TOOL: &str = "AskUserQuestion";

/// One picture of a question.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QuestionPicture {
    pub image: ImageRef,
    /// The folder it came from: the index (in the span) of the call that opened it; `None` when
    /// the agent showed it explicitly.
    pub folder: Option<usize>,
}

/// The pictures the open question of a session with these `items` is about (see the module).
pub fn question_pictures(items: &[ChatItem]) -> Vec<QuestionPicture> {
    let start = items.iter().rposition(starts_span).map_or(0, |i| i + 1);
    let span = &items[start..];
    // In order: (picture, the folder call it came from).
    let mut all: Vec<(&ImageRef, Option<usize>)> = Vec::new();
    for (n, it) in span.iter().enumerate() {
        match &it.kind {
            ItemKind::AssistantText { images, .. } => all.extend(images.iter().map(|r| (r, None))),
            ItemKind::ToolCall(c) => {
                all.extend(
                    c.images
                        .iter()
                        .chain(&c.more.output_images)
                        .map(|r| (r, None)),
                );
                all.extend(c.more.folder_images.iter().map(|r| (r, Some(n))));
            }
            _ => {}
        }
    }
    let explicit: HashSet<&str> = all
        .iter()
        .filter(|(_, f)| f.is_none())
        .flat_map(|(r, _)| keys(r))
        .collect();
    let mut seen: HashSet<&str> = HashSet::new();
    let mut out: Vec<QuestionPicture> = Vec::new();
    for (r, folder) in all {
        let k = keys(r);
        if folder.is_some() && k.iter().any(|k| explicit.contains(k)) {
            continue; // shown explicitly too: it counts there
        }
        if k.iter().any(|k| seen.contains(k)) || (k.is_empty() && out.iter().any(|o| o.image == *r))
        {
            continue;
        }
        seen.extend(k);
        out.push(QuestionPicture {
            image: r.clone(),
            folder,
        });
    }
    out.drain(..out.len().saturating_sub(SPAN_MAX));
    out
}

/// The paths a picture is known by: as written, and its real path when the bridge set one.
fn keys(r: &ImageRef) -> Vec<&str> {
    let mut k: Vec<&str> = r.path().into_iter().collect();
    if let ImageRef::File {
        real: Some(real), ..
    } = r
    {
        k.push(real);
    }
    k
}

/// Which pictures the row shows when collapsed, ascending; `folder[i]` is the folder call picture
/// `i` came from (`None`: shown explicitly). The last [`SHOWN`] explicit ones, then
/// folder pictures fill free places: the last-opened folder first, each newest first.
pub fn visible(folder: &[Option<usize>]) -> Vec<usize> {
    let explicit: Vec<usize> = (0..folder.len()).filter(|&i| folder[i].is_none()).collect();
    let mut pick: Vec<usize> = explicit[explicit.len().saturating_sub(SHOWN)..].to_vec();
    let mut calls: Vec<usize> = folder.iter().flatten().copied().collect();
    calls.sort_unstable();
    calls.dedup();
    let free = SHOWN - pick.len();
    let fill = calls
        .iter()
        .rev()
        .flat_map(|c| (0..folder.len()).filter(move |&i| folder[i] == Some(*c)));
    pick.extend(fill.take(free));
    pick.sort_unstable();
    pick
}

fn starts_span(it: &ChatItem) -> bool {
    match &it.kind {
        ItemKind::UserText { .. } | ItemKind::SlashCommand { .. } => true,
        ItemKind::ToolCall(c) => c.name == ASK_TOOL,
        _ => false,
    }
}
