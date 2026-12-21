//! The side panel's Sent tab: the pictures an agent gave the human — sent with
//! `SendUserFile`, or named by full path in a reply — newest first, one per file. The newest (or
//! the one the human picked) is shown large at the panel's width with its caption and time; the
//! older ones are listed under it, and a click on one makes it the large one. A click on the large
//! picture, or "View full size", opens the same enlarged view as the chat. Read-only.
//!
//! Missing files follow the chat: a sent picture shows "image unavailable"; a picture a reply only
//! named drops out once the loader finds it missing. The large picture has its own cache slot
//! (see [`ImageCache::large`]), so it and an open enlarged view never evict each other.

use egui::{Button, Label, RichText, ScrollArea, Sense, Ui, WidgetInfo, vec2};

use crate::images::{ImageCache, Slot};
use crate::model::{Agent, ChatItem, Image, Project, SentPicture, format_age};
use crate::style::Palette;

/// Longest caption taken from a reply's first line, in characters.
const CAPTION_MAX: usize = 160;
/// The large picture is never taller than this share of the window.
const LARGE_MAX_H: f32 = 0.6;

/// The pictures one chat item gave the human, in the order it names them (`time`: unix seconds).
pub fn of_item(item: &ChatItem, time: Option<i64>) -> Vec<SentPicture> {
    let pictures = |images: &[Image], caption: Option<String>, sent_file: bool| {
        images
            .iter()
            .map(|image| SentPicture {
                image: image.clone(),
                time,
                caption: caption.clone(),
                sent_file,
            })
            .collect()
    };
    match item {
        ChatItem::ToolCall {
            images,
            sent: Some(s),
            ..
        } => pictures(images, s.caption.clone(), true),
        ChatItem::Assistant { markdown, images } if !images.is_empty() => {
            pictures(images, first_line(markdown), false)
        }
        _ => Vec::new(),
    }
}

/// A reply's first line with text, without heading or list marks, cut to [`CAPTION_MAX`].
fn first_line(markdown: &str) -> Option<String> {
    let line = markdown
        .lines()
        .map(|l| {
            l.trim()
                .trim_start_matches(['#', '-', '*', '>', ' '])
                .trim()
        })
        .find(|l| !l.is_empty())?;
    let mut out: String = line.chars().take(CAPTION_MAX).collect();
    if line.chars().count() > CAPTION_MAX {
        out.push('…');
    }
    Some(out)
}

/// The file a picture shows: one entry per file.
pub fn key(image: &Image) -> &str {
    image.path.as_deref().unwrap_or(&image.name)
}

/// An agent's list from its chat items' pictures (`groups`, oldest item first): newest first,
/// one per file. The newest mention wins (its time); a `SendUserFile` mention of the same file
/// keeps its caption, and the picture then shows "image unavailable" when missing.
pub fn newest_first(groups: Vec<Vec<SentPicture>>) -> Vec<SentPicture> {
    // Newest item first, each item's pictures in the order it named them.
    let mut all: Vec<SentPicture> = groups.into_iter().rev().flatten().collect();
    // Times from several sessions can interleave; unknown times go last; ties keep their order.
    all.sort_by_key(|p| std::cmp::Reverse(p.time));
    let mut out: Vec<SentPicture> = Vec::new();
    for p in all {
        match out.iter_mut().find(|o| key(&o.image) == key(&p.image)) {
            Some(o) => {
                merge(o, p);
            }
            None => out.push(p),
        }
    }
    out
}

/// An older mention `p` of the file `o` (the newer one) shows: a `SendUserFile` mention makes
/// the entry a sent one (its caption kept, "image unavailable" when missing). True when it did.
fn merge(o: &mut SentPicture, p: SentPicture) -> bool {
    if !p.sent_file || o.sent_file {
        return false;
    }
    o.sent_file = true;
    o.image.hide_if_missing = false;
    if p.caption.is_some() {
        o.caption = p.caption;
    }
    true
}

/// The panel's pick, kept while the agent and scope stay the same.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SentState {
    /// The file the human picked to see large; `None`: the newest.
    pub picked: Option<String>,
    /// The project, agent and whole-project flag the pick belongs to.
    scope: Option<(String, String, bool)>,
}

/// The pictures the tab lists: the agent's, or (whole project) every agent's with its name,
/// newest first, one per file. Across agents the same file merges as within one (see
/// [`newest_first`]): the newest mention's time, and a `SendUserFile` mention's caption, rule
/// and agent (the entry reads "<sender> · sent").
pub fn scope_list<'a>(
    project: &'a Project,
    agent: &'a Agent,
    whole: bool,
) -> Vec<(&'a str, SentPicture)> {
    if !whole {
        return agent
            .sent
            .iter()
            .map(|p| (agent.name.as_str(), p.clone()))
            .collect();
    }
    let mut all: Vec<(&str, &SentPicture)> = project
        .agents
        .iter()
        .flat_map(|a| a.sent.iter().map(move |p| (a.name.as_str(), p)))
        .collect();
    all.sort_by_key(|(_, p)| std::cmp::Reverse(p.time));
    let mut out: Vec<(&str, SentPicture)> = Vec::new();
    for (who, p) in all {
        match out.iter_mut().find(|o| key(&o.1.image) == key(&p.image)) {
            Some(o) => {
                if merge(&mut o.1, p.clone()) {
                    o.0 = who;
                }
            }
            None => out.push((who, p.clone())),
        }
    }
    out
}

/// A reply's picture the loader found missing: it drops out of the list (as in the chat).
fn known_missing(imgs: &ImageCache, p: &SentPicture) -> bool {
    p.image.hide_if_missing && matches!(imgs.peek(&p.image.src), Some(Slot::Failed(_)))
}

/// The tab's count: the pictures listed for this scope.
pub fn count(project: &Project, agent: &Agent, whole: bool, imgs: &ImageCache) -> usize {
    scope_list(project, agent, whole)
        .into_iter()
        .filter(|(_, p)| !known_missing(imgs, p))
        .count()
}

/// Accessible name of the Sent tab, with its count ("Sent tab, 3"); tests read the count here.
pub fn tab_label(n: usize) -> String {
    format!("Sent tab, {n}")
}

/// The tab's text when nothing is listed.
pub fn empty_text(agent: &str, whole_project: bool) -> String {
    if whole_project {
        "No pictures in this project yet".into()
    } else {
        format!("No pictures from {agent} yet")
    }
}

/// Accessible name of the large picture; tests find it by this.
pub fn large_label(image: &Image) -> String {
    format!("large {}", image.name)
}

/// Accessible name of the "View full size" button.
pub const FULL_SIZE_LABEL: &str = "View full size";

/// The Sent tab's body.
#[allow(clippy::too_many_arguments)]
pub fn tab(
    ui: &mut Ui,
    project: &Project,
    agent: &Agent,
    whole: &mut bool,
    state: &mut SentState,
    now: i64,
    imgs: &mut ImageCache,
    pal: Palette,
) {
    ui.checkbox(whole, "Whole project");
    ui.add_space(6.0);
    let scope = (project.name.clone(), agent.name.clone(), *whole);
    if state.scope.as_ref() != Some(&scope) {
        state.picked = None;
        state.scope = Some(scope);
    }
    let all = scope_list(project, agent, *whole);
    if state
        .picked
        .as_deref()
        .is_some_and(|k| !all.iter().any(|(_, p)| key(&p.image) == k))
    {
        state.picked = None;
    }
    // The large one: the pick, else the newest. A reply's picture is looked up first (its
    // thumbnail, cached and rechecked like the chat's), so a missing one is passed over.
    let ctx = ui.ctx().clone();
    let mut large: Option<usize> = None;
    let order = state
        .picked
        .as_deref()
        .and_then(|k| all.iter().position(|(_, p)| key(&p.image) == k))
        .into_iter()
        .chain(0..all.len());
    for i in order {
        let p = &all[i].1;
        if p.image.hide_if_missing && matches!(imgs.thumb(&ctx, &p.image.src), Slot::Failed(_)) {
            continue;
        }
        large = Some(i);
        break;
    }
    let Some(large) = large else {
        ui.label(RichText::new(empty_text(&agent.name, *whole)).color(pal.weak));
        return;
    };
    let mut open: Option<Image> = None;
    let mut pick: Option<String> = None;
    ScrollArea::vertical()
        .id_salt("sent-tab")
        .auto_shrink(false)
        .show(ui, |ui| {
            let (who, p) = (all[large].0, &all[large].1);
            if large_view(ui, p, imgs, pal) {
                open = Some(p.image.clone());
            }
            if let Some(c) = &p.caption {
                ui.add(Label::new(RichText::new(c).size(14.0).color(pal.text)).wrap());
            }
            ui.horizontal(|ui| {
                ui.label(
                    RichText::new(meta(who, p, now, *whole))
                        .size(12.5)
                        .color(pal.weak),
                );
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let b = ui.add(Button::new(RichText::new(FULL_SIZE_LABEL).size(12.5)));
                    b.widget_info(|| {
                        WidgetInfo::labeled(egui::Role::Button, true, FULL_SIZE_LABEL)
                    });
                    if b.clicked() {
                        open = Some(p.image.clone());
                    }
                });
            });
            let older: Vec<&(&str, SentPicture)> = all
                .iter()
                .enumerate()
                .filter(|(i, (_, p))| *i != large && !known_missing(imgs, p))
                .map(|(_, e)| e)
                .collect();
            if older.is_empty() {
                return;
            }
            ui.add_space(8.0);
            ui.separator();
            for (who, p) in older {
                ui.add_space(6.0);
                ui.horizontal_top(|ui| {
                    if crate::view::thumb(ui, &p.image, imgs, pal) {
                        pick = Some(key(&p.image).to_owned());
                    }
                    ui.vertical(|ui| {
                        ui.label(
                            RichText::new(meta(who, p, now, *whole))
                                .size(12.5)
                                .color(pal.weak),
                        );
                        if let Some(c) = &p.caption {
                            ui.add(Label::new(RichText::new(c).size(13.0).color(pal.text)).wrap());
                        }
                    });
                });
            }
        });
    if let Some(k) = pick {
        state.picked = Some(k);
    }
    if open.is_some() {
        imgs.open = open;
    }
}

/// "Lead · sent · 5m" (the agent's name only for the whole project).
fn meta(who: &str, p: &SentPicture, now: i64, whole: bool) -> String {
    let how = if p.sent_file { "sent" } else { "in a reply" };
    let age = p.time.map(|t| format_age(now, t));
    let mut parts: Vec<String> = Vec::new();
    if whole {
        parts.push(who.to_owned());
    }
    parts.push(how.to_owned());
    parts.extend(age);
    parts.join("  ·  ")
}

/// The large picture, fit to the panel's width (and at most [`LARGE_MAX_H`] of the window tall).
/// True when it was clicked (it opens the enlarged view, as a chat thumbnail does).
fn large_view(ui: &mut Ui, p: &SentPicture, imgs: &mut ImageCache, pal: Palette) -> bool {
    let img = &p.image;
    let label = large_label(img);
    let width = ui.available_width().max(32.0);
    let max_h = ui.ctx().content_rect().height() * LARGE_MAX_H;
    match imgs.large(ui.ctx(), &img.src) {
        Slot::Ready(tex) => {
            let s = tex.size_vec2();
            let k = (width / s.x).min(max_h / s.y);
            let resp = ui
                .add(egui::Image::new((tex.id(), s * k)).sense(Sense::click()))
                .on_hover_text(img.path.as_deref().unwrap_or(&img.name));
            resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.clone()));
            resp.clicked()
        }
        Slot::Pending => {
            let (rect, resp) = ui.allocate_exact_size(vec2(width, width * 0.6), Sense::hover());
            ui.painter().rect_filled(rect, 6.0, pal.code_bg);
            resp.widget_info(|| {
                WidgetInfo::labeled(egui::Role::Label, true, format!("{label} loading"))
            });
            false
        }
        // A reply's picture found missing here first: nothing (it drops out next frame).
        Slot::Failed(_) if img.hide_if_missing => false,
        Slot::Failed(why) => {
            let shown = img.path.as_deref().unwrap_or(&img.name);
            let resp = crate::view::unavailable_box(ui, shown, pal).on_hover_text(why);
            resp.widget_info(|| {
                WidgetInfo::labeled(
                    egui::Role::Label,
                    true,
                    format!("image unavailable {shown}"),
                )
            });
            false
        }
    }
}
