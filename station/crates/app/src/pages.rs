//! Pages: the claude.ai pages agents published, listed in the right-hand panel beside the
//! chat (tabs: Pages, Visuals, Sent — the last in `sent.rs`). A "Pages N" button in the top bar opens and closes it. A click on an entry asks the system
//! to open the page in the normal browser (`ctx.open_url`; eframe's `links` feature hands it to
//! the OS); nothing is ever shown inside the app.

use egui::{
    Align, Button, Frame, Layout, Margin, Panel, RichText, ScrollArea, Sense, Stroke, Ui,
    WidgetInfo, vec2,
};
use observatory_core::Session;

use crate::images::ImageCache;
use crate::model::{Agent, Project, format_age};
use crate::style::{Palette, bold_family, icon_font, icon_text, icons};

/// One page in the view model.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Page {
    pub url: String,
    pub title: String,
    /// Unix seconds it was last published, if known.
    pub time: Option<i64>,
    pub versions: u32,
    pub deleted: bool,
}

/// An agent's pages from all its sessions (a thread), one per URL: the latest publish wins
/// (title, time, deleted), the highest version count is kept. Newest first.
pub fn from_sessions<'a>(sessions: impl IntoIterator<Item = &'a Session>) -> Vec<Page> {
    let mut out: Vec<Page> = Vec::new();
    for s in sessions {
        for p in &s.pages {
            let page = Page {
                url: p.url.clone(),
                title: p.title.clone(),
                time: p.time_ms.map(|ms| ms.div_euclid(1000)),
                versions: p.versions,
                deleted: p.deleted,
            };
            match out.iter_mut().find(|o| o.url == page.url) {
                Some(o) => {
                    let versions = o.versions.max(page.versions);
                    if page.time >= o.time {
                        *o = page;
                    }
                    o.versions = versions;
                }
                None => out.push(page),
            }
        }
    }
    newest_first(&mut out);
    out
}

fn newest_first(pages: &mut [Page]) {
    // `None` (time unknown) sorts last; ties keep their order.
    pages.sort_by_key(|p| std::cmp::Reverse(p.time));
}

/// The right panel's tabs.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Tab {
    #[default]
    Pages,
    Visuals,
    /// The pictures the agent gave the human.
    Sent,
}

/// Whether the panel is open, what it lists, and how wide the user made it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PanelState {
    pub open: bool,
    /// List every agent's pages in the project, not just the selected agent's.
    pub whole_project: bool,
    pub tab: Tab,
    /// The width the user chose (by dragging), kept even while a narrow window draws the
    /// panel narrower, so widening the window gives it back.
    pub width: f32,
    /// The width drawn last frame; a stored size that differs from it was a drag.
    drawn: Option<f32>,
}

impl Default for PanelState {
    fn default() -> Self {
        Self {
            open: false,
            whole_project: false,
            tab: Tab::default(),
            width: PANEL_DEFAULT,
            drawn: None,
        }
    }
}

impl PanelState {
    /// A top-bar button: open the panel on `tab`, or close it if it already shows `tab`.
    pub fn toggle(&mut self, tab: Tab) {
        if self.open && self.tab == tab {
            self.open = false;
        } else {
            self.open = true;
            self.tab = tab;
        }
    }
}

/// The right panel's default width and range (it is resizable).
pub const PANEL_DEFAULT: f32 = 420.0;
pub const PANEL_MIN: f32 = 260.0;
pub const PANEL_MAX: f32 = 900.0;
/// The side panel's id salt (its stored size is keyed by it).
const PANEL_ID: &str = "side-panel";
/// The chat keeps at least this much width beside the panel (room for the composer's row).
pub const CHAT_MIN: f32 = 320.0;
/// Narrower than this the panel is not shown at all (a Visuals tile still fits in it).
pub const PANEL_FLOOR: f32 = 200.0;
/// Below this panel width the tabs show their icon and count only.
const TABS_COMPACT_BELOW: f32 = 330.0;

/// The panel's width range when `beside` points (the chat plus the panel) are free, or `None`
/// when the chat could not keep [`CHAT_MIN`] beside even a [`PANEL_FLOOR`] panel.
pub fn panel_range(beside: f32) -> Option<std::ops::RangeInclusive<f32>> {
    let cap = (beside - CHAT_MIN).min(PANEL_MAX);
    (cap >= PANEL_FLOOR).then(|| PANEL_MIN.min(cap)..=cap)
}

/// Shown on the top bar's panel buttons when there is no room for the panel.
pub const NO_ROOM: &str = "Widen the window or narrow the sidebar to open the side panel";

/// Label of the top bar's Pages button; tests click it by this.
pub fn chip_label(n: usize) -> String {
    format!("Pages {n}")
}

/// Accessible name of a page entry; tests click it by this.
pub fn entry_label(p: &Page) -> String {
    format!("page {}", p.title)
}

/// The panel's text when the list is empty.
pub fn empty_text(agent: &str, whole_project: bool) -> String {
    if whole_project {
        "No pages published in this project yet".into()
    } else {
        format!("No pages published by {agent} yet")
    }
}

/// A tab in the panel's tab strip; `label` is its accessible name ("<name> tab").
fn tab(
    ui: &mut Ui,
    (icon, name, count): (&str, &str, String),
    label: String,
    on: bool,
    compact: bool,
    pal: Palette,
) -> bool {
    let color = if on { pal.text } else { pal.weak };
    let shown = if compact {
        count
    } else {
        format!("{name}  {count}")
    };
    let text = icon_text(icon, &shown, 13.5, color);
    let resp = ui.add(
        Button::selectable(on, text)
            .corner_radius(6.0)
            .min_size(vec2(0.0, 28.0)),
    );
    resp.widget_info(|| WidgetInfo::selected(egui::Role::Tab, true, on, label.clone()));
    resp.clicked()
}

/// Accessible name of the Visuals tab's "open full size" button.
pub const FULL_VISUALS_LABEL: &str = "Open Visuals full size";

/// The right-hand panel. Call before the chat's `CentralPanel` so it takes its side first.
/// Returns true when the Visuals tab asked to show the gallery full-pane.
#[allow(clippy::too_many_arguments)]
pub fn panel(
    ui: &mut Ui,
    project: &Project,
    agent: &Agent,
    state: &mut PanelState,
    sent: &mut crate::sent::SentState,
    now: i64,
    imgs: &mut ImageCache,
    pal: Palette,
) -> bool {
    let mut full = false;
    if !state.open {
        return full;
    }
    let Some(range) = panel_range(ui.available_width()) else {
        return full;
    };
    if state.tab == Tab::Visuals && project.gallery.is_none() {
        state.tab = Tab::Pages;
    }
    // egui keeps one stored size per panel and clamps it to the range, which would forget the
    // user's width the first time a narrow window squeezed it. So the user's width lives in
    // `state.width`: a stored size that moved away from what was drawn last frame is a drag;
    // otherwise the stored size is set to the user's width clamped to this frame's room.
    let id = ui.scope_id().with_salt(egui::IdSalt::new(PANEL_ID));
    let stored = egui::PanelState::load(ui.ctx(), id);
    if let (Some(s), Some(drawn)) = (stored, state.drawn)
        && (s.outer_rect.width() - drawn).abs() > 0.5
    {
        state.width = s.outer_rect.width();
    }
    let draw = state.width.clamp(*range.start(), *range.end());
    let rect = stored.map_or(
        egui::Rect::from_min_size(egui::Pos2::ZERO, vec2(draw, 1.0)),
        |s| egui::Rect::from_min_size(s.outer_rect.min, vec2(draw, s.outer_rect.height())),
    );
    ui.ctx()
        .data_mut(|d| d.insert_persisted(id, egui::PanelState { outer_rect: rect }));
    state.drawn = Some(draw);
    Panel::right(PANEL_ID)
        .resizable(true)
        .default_size(PANEL_DEFAULT)
        .size_range(range)
        .frame(Frame::side_top_panel(ui.style()).inner_margin(Margin::symmetric(12, 0)))
        .show(ui, |ui| {
            let compact = ui.available_width() < TABS_COMPACT_BELOW;
            ui.allocate_ui_with_layout(
                vec2(ui.available_width(), crate::view::HEADER_H),
                Layout::left_to_right(Align::Center),
                |ui| {
                    ui.spacing_mut().item_spacing.x = 4.0;
                    let n = agent.pages.len().to_string();
                    let on = state.tab == Tab::Pages;
                    let label = "Pages tab".to_owned();
                    if tab(ui, (icons::FILE_TEXT, "Pages", n), label, on, compact, pal) {
                        state.tab = Tab::Pages;
                    }
                    if let Some(g) = &project.gallery {
                        let n = crate::view::count_label(g.total as u64);
                        let on = state.tab == Tab::Visuals;
                        let label = "Visuals tab".to_owned();
                        if tab(ui, (icons::IMAGES, "Visuals", n), label, on, compact, pal) {
                            state.tab = Tab::Visuals;
                        }
                    }
                    let n = crate::sent::count(project, agent, state.whole_project, imgs);
                    let on = state.tab == Tab::Sent;
                    let label = crate::sent::tab_label(n);
                    if tab(
                        ui,
                        (icons::IMAGES, "Sent", n.to_string()),
                        label,
                        on,
                        compact,
                        pal,
                    ) {
                        state.tab = Tab::Sent;
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        let x = ui
                            .add(
                                Button::new(RichText::new(icons::X).font(icon_font(15.0)))
                                    .frame(false),
                            )
                            .on_hover_text("Close");
                        x.widget_info(|| {
                            WidgetInfo::labeled(egui::Role::Button, true, "Close panel")
                        });
                        if x.clicked() {
                            state.open = false;
                        }
                        if state.tab == Tab::Visuals && project.gallery.is_some() {
                            let b = ui
                                .add(
                                    Button::new(
                                        RichText::new(icons::ARROWS_OUT_SIMPLE)
                                            .font(icon_font(15.0)),
                                    )
                                    .frame(false),
                                )
                                .on_hover_text("Full size");
                            b.widget_info(|| {
                                WidgetInfo::labeled(egui::Role::Button, true, FULL_VISUALS_LABEL)
                            });
                            full = b.clicked();
                        }
                    });
                },
            );
            ui.separator();
            ui.add_space(4.0);
            match state.tab {
                Tab::Pages => pages_tab(ui, project, agent, state, now, pal),
                Tab::Sent => crate::sent::tab(
                    ui,
                    project,
                    agent,
                    &mut state.whole_project,
                    sent,
                    now,
                    imgs,
                    pal,
                ),
                Tab::Visuals => {
                    if let Some(g) = &project.gallery {
                        ui.label(
                            RichText::new(format!(
                                "{}  ·  {} images  ·  newest first",
                                project.name,
                                crate::view::count_label(g.total as u64)
                            ))
                            .size(12.5)
                            .color(pal.weak),
                        );
                        ui.add_space(6.0);
                        crate::view::visuals(ui, project, g, now, imgs, pal);
                    }
                }
            }
        });
    full
}

fn pages_tab(
    ui: &mut Ui,
    project: &Project,
    agent: &Agent,
    state: &mut PanelState,
    now: i64,
    pal: Palette,
) {
    ui.checkbox(&mut state.whole_project, "Whole project");
    ui.add_space(6.0);
    let list: Vec<(Option<&str>, &Page)> = if state.whole_project {
        let mut all: Vec<(Option<&str>, &Page)> = project
            .agents
            .iter()
            .flat_map(|a| a.pages.iter().map(move |p| (Some(a.name.as_str()), p)))
            .collect();
        all.sort_by_key(|(_, p)| std::cmp::Reverse(p.time));
        all
    } else {
        agent.pages.iter().map(|p| (None, p)).collect()
    };
    if list.is_empty() {
        ui.label(RichText::new(empty_text(&agent.name, state.whole_project)).color(pal.weak));
        return;
    }
    ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
        for (who, p) in list {
            entry(ui, who.unwrap_or(&agent.name), p, now, pal);
            ui.add_space(6.0);
        }
    });
}

fn entry(ui: &mut Ui, who: &str, p: &Page, now: i64, pal: Palette) {
    let mut title = RichText::new(&p.title)
        .size(13.5)
        .family(bold_family())
        .color(if p.deleted { pal.weak } else { pal.text });
    if p.deleted {
        title = title.strikethrough();
    }
    let mut meta = vec![who.to_owned()];
    if let Some(t) = p.time {
        meta.push(format_age(now, t));
    }
    if p.versions > 1 {
        meta.push(format!("v{}", p.versions));
    }
    if p.deleted {
        meta.push("deleted".into());
    }
    let resp = Frame::new()
        .fill(pal.code_bg)
        .stroke(Stroke::new(1.0, pal.card_stroke))
        .corner_radius(6.0)
        .inner_margin(Margin::symmetric(10, 7))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.spacing_mut().item_spacing = vec2(0.0, 2.0);
            ui.add(egui::Label::new(title).wrap().selectable(false));
            ui.add(
                egui::Label::new(RichText::new(meta.join(" · ")).size(11.5).color(pal.weak))
                    .selectable(false),
            );
        })
        .response
        .interact(Sense::click())
        .on_hover_text(&p.url)
        .on_hover_cursor(egui::CursorIcon::PointingHand);
    let label = entry_label(p);
    resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.clone()));
    if resp.clicked() {
        ui.ctx().open_url(egui::OpenUrl::new_tab(&p.url));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sess(id: &str, pages: Vec<(&str, &str, i64, u32, bool)>) -> Session {
        let mut s = Session::new("slug", id);
        s.pages = pages
            .into_iter()
            .map(|(u, t, ms, v, d)| observatory_core::Page {
                url: u.into(),
                title: t.into(),
                time_ms: Some(ms),
                versions: v,
                deleted: d,
            })
            .collect();
        s
    }

    #[test]
    fn a_thread_merges_its_sessions_pages_by_url_newest_first() {
        let old = sess(
            "a",
            vec![
                ("u/1", "first", 1_000_000, 3, false),
                ("u/2", "two", 2_000_000, 1, false),
                // The older session republished u/4 AFTER the newer one published it.
                ("u/4", "late in old", 9_000_000, 2, false),
            ],
        );
        let new = sess(
            "b",
            vec![
                ("u/1", "renamed", 5_000_000, 1, true),
                ("u/3", "three", 3_000_000, 1, false),
                ("u/4", "early in new", 4_000_000, 1, false),
            ],
        );
        let got = from_sessions([&old, &new]);
        let short: Vec<(&str, &str, Option<i64>, u32, bool)> = got
            .iter()
            .map(|p| {
                (
                    p.url.as_str(),
                    p.title.as_str(),
                    p.time,
                    p.versions,
                    p.deleted,
                )
            })
            .collect();
        assert_eq!(
            short,
            [
                // latest publish's title/time/deleted (by time, not by session order),
                // highest version count
                ("u/4", "late in old", Some(9_000), 2, false),
                ("u/1", "renamed", Some(5_000), 3, true),
                ("u/3", "three", Some(3_000), 1, false),
                ("u/2", "two", Some(2_000), 1, false),
            ]
        );
    }
}
