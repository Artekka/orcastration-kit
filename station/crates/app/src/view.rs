//! The window's pieces: sidebar, header, chat thread (the prompt box is in `prompt`).

use std::sync::Arc;

use egui::text::{LayoutJob, TextFormat, TextWrapping};
use egui::{
    Align, Align2, CollapsingHeader, FontFamily, FontId, FontSelection, Frame, Galley, Label,
    Layout, Margin, RichText, Sense, Stroke, TextStyle, Theme, Ui, WidgetInfo, WidgetText, pos2,
    vec2,
};

use crate::images::{ImageCache, Slot, THUMB_MAX_H, file_name, model_path};
use crate::markdown;
use crate::model::{
    Agent, AgentRef, ChatItem, Gallery, GalleryImage, Image, Project, Role, Sent, Status,
    ViewModel, format_age, format_working, sidebar_order, truncate,
};
use crate::style::{
    BODY_SIZE, COLUMN_CHARS, LINE_HEIGHT, Palette, bold_family, icon_font, icon_text, icons,
    status_color,
};

const TOOL_MAX_LINES: usize = 14;
const TOOL_MAX_CHARS: usize = 2000;
/// Thumbnails shown before "+N more".
pub const THUMBS_SHOWN: usize = 6;
/// A thumbnail's spot before it has loaded (and while off screen).
const THUMB_PLACEHOLDER: egui::Vec2 = egui::vec2(120.0, 90.0);

/// Accessible name of a sidebar row; tests click rows by it.
pub fn row_label(a: &Agent, now: i64) -> String {
    let age = a.last_activity.map(|t| format_age(now, t));
    match age {
        Some(age) => format!(
            "{}, {}, {}, {age}",
            a.name,
            a.role.label(),
            a.status.label()
        ),
        None => format!("{}, {}, {}", a.name, a.role.label(), a.status.label()),
    }
}

fn body_job(text: &str, color: egui::Color32, italics: bool, width: f32) -> LayoutJob {
    let mut job = LayoutJob::default();
    job.append(
        text,
        0.0,
        TextFormat {
            font_id: FontId::proportional(BODY_SIZE),
            color,
            italics,
            line_height: Some(BODY_SIZE * LINE_HEIGHT),
            ..Default::default()
        },
    );
    job.wrap.max_width = width;
    job
}

fn dot(ui: &Ui, center: egui::Pos2, status: Status, theme: Theme) {
    let c = status_color(status, theme);
    if status == Status::Gone {
        ui.painter().circle_stroke(center, 4.0, Stroke::new(1.5, c));
    } else {
        ui.painter().circle_filled(center, 4.5, c);
    }
}

// ---------------------------------------------------------------- sidebar

/// The sidebar's default, smallest and largest width (it is resizable).
pub const SIDEBAR_DEFAULT: f32 = 290.0;
pub const SIDEBAR_MIN: f32 = 220.0;
pub const SIDEBAR_MAX: f32 = 460.0;
/// Height of one sidebar row (folder, Visuals, agent).
const ROW_H: f32 = 30.0;
/// Indent of a project's rows under its folder, and of siblings under their seat.
const GROUP_INDENT: f32 = 16.0;
const SIBLING_INDENT: f32 = 14.0;

/// What the main pane shows: an agent's chat, or a project's Visuals full-pane (`visuals`
/// wins); and the side panel, which a sidebar Visuals row opens on its Visuals tab.
pub struct Selection<'a> {
    pub agent: &'a mut Option<AgentRef>,
    /// Index of the project whose Visuals fill the main pane.
    pub visuals: &'a mut Option<usize>,
    pub panel: &'a mut crate::pages::PanelState,
    /// The Performance view fills the main pane.
    pub performance: &'a mut bool,
}

/// Accessible name of a project's folder row; a click folds or unfolds the group.
pub fn folder_label(p: &Project) -> String {
    format!("project {}", p.name)
}

fn folder_open_id(p: &Project) -> egui::Id {
    egui::Id::unique(("sidebar-folder", &p.name))
}

/// The home folder's group (sessions started outside any project) has a person-folder icon.
fn is_home(p: &Project) -> bool {
    p.name.starts_with('~')
}

pub fn sidebar(ui: &mut Ui, vm: &ViewModel, sel: Selection<'_>, now: i64, pal: Palette) {
    let Selection {
        agent: selected,
        visuals,
        panel,
        performance,
    } = sel;
    let theme = ui.ctx().theme();
    ui.add_space(8.0);
    ui.horizontal(|ui| {
        ui.add_space(6.0);
        ui.label(
            RichText::new("Observatory")
                .size(16.0)
                .family(bold_family()),
        );
    });
    ui.add_space(8.0);
    if let Some(note) = &vm.note {
        // The bridge has no usable config: say where it goes (wraps within the sidebar).
        ui.add(egui::Label::new(RichText::new(note).color(pal.weak).size(12.0)).wrap());
        ui.add_space(6.0);
    }
    if vm.projects.iter().all(|p| p.agents.is_empty()) {
        ui.label(RichText::new("No agents yet.").color(pal.weak));
    }
    ui.horizontal(|ui| {
        ui.add_space(6.0);
        ui.label(RichText::new("Projects").size(12.5).color(pal.weak));
    });
    ui.spacing_mut().item_spacing.y = 2.0;
    for (pi, p) in vm.projects.iter().enumerate() {
        let open_id = folder_open_id(p);
        let open = ui.data(|d| d.get_temp::<bool>(open_id)).unwrap_or(true);
        if folder_row(ui, p, open, pal).clicked() {
            ui.data_mut(|d| d.insert_temp(open_id, !open));
        }
        if !open {
            continue;
        }
        if let Some(g) = &p.gallery {
            let in_project = selected.is_some_and(|r| r.project == pi);
            let on = *visuals == Some(pi)
                || (visuals.is_none()
                    && in_project
                    && panel.open
                    && panel.tab == crate::pages::Tab::Visuals);
            let on = on && !*performance;
            if visuals_row(ui, p, g, on, pal).clicked() {
                *performance = false;
                // The side panel's Visuals tab shows the selected agent's project: stay on an
                // agent of this project (its seat first), or show the gallery full-pane when
                // the project has no agents to stand on.
                let first = sidebar_order(p).into_iter().next();
                if in_project || first.is_some() {
                    if !in_project {
                        *selected = first.map(|ai| AgentRef {
                            project: pi,
                            agent: ai,
                        });
                    }
                    *visuals = None;
                    panel.open = true;
                    panel.tab = crate::pages::Tab::Visuals;
                } else {
                    *visuals = Some(pi);
                }
            }
        }
        for ai in sidebar_order(p) {
            let r = AgentRef {
                project: pi,
                agent: ai,
            };
            let a = &p.agents[ai];
            let indent = GROUP_INDENT
                + if a.role == Role::Seat {
                    0.0
                } else {
                    SIBLING_INDENT
                };
            let is_selected = visuals.is_none() && !*performance && *selected == Some(r);
            if agent_row(ui, a, is_selected, indent, now, pal, theme).clicked() {
                *selected = Some(r);
                *visuals = None;
                *performance = false;
            }
        }
        ui.add_space(4.0);
    }
    ui.add_space(6.0);
    if performance_row(ui, *performance, pal).clicked() {
        *performance = true;
        *visuals = None;
    }
}

/// The "Performance" row under the project list.
fn performance_row(ui: &mut Ui, is_selected: bool, pal: Palette) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), ROW_H), Sense::click());
    resp.widget_info(|| {
        WidgetInfo::selected(
            egui::Role::Button,
            true,
            is_selected,
            crate::perf::ROW_LABEL,
        )
    });
    row_bg(ui, rect, is_selected, resp.hovered(), pal);
    let painter = ui.painter();
    let x = rect.left() + 6.0;
    let cy = rect.center().y;
    painter.text(
        pos2(x, cy),
        Align2::LEFT_CENTER,
        icons::GAUGE,
        icon_font(16.0),
        pal.weak,
    );
    painter.text(
        pos2(x + 24.0, cy),
        Align2::LEFT_CENTER,
        "Performance",
        FontId::new(14.0, bold_family()),
        pal.text,
    );
    resp
}

/// The strip at the bottom of the sidebar: where the data comes from.
pub fn sidebar_footer(ui: &mut Ui, conn: &str, live: bool, pal: Palette) {
    ui.add_space(6.0);
    ui.horizontal(|ui| {
        ui.add_space(6.0);
        let (icon, color) = if live {
            (
                icons::PLUGS_CONNECTED,
                status_color(Status::Working, ui.ctx().theme()),
            )
        } else {
            (icons::PLUG, pal.weak)
        };
        ui.label(RichText::new(icon).font(icon_font(15.0)).color(color));
        ui.label(RichText::new(conn).size(12.5).color(pal.weak));
        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
            ui.add_space(6.0);
            ui.label(
                RichText::new(concat!("v", env!("CARGO_PKG_VERSION")))
                    .size(12.0)
                    .color(pal.weak),
            );
        });
    });
    ui.add_space(4.0);
}

/// Text cut to one line of `width` with "…".
fn one_line(ui: &Ui, text: &str, font: FontId, color: egui::Color32, width: f32) -> Arc<Galley> {
    let mut job = LayoutJob::single_section(text.to_owned(), TextFormat::simple(font, color));
    job.wrap = TextWrapping::truncate_at_width(width.max(0.0));
    ui.painter().layout_job(job)
}

fn row_bg(ui: &Ui, rect: egui::Rect, selected: bool, hovered: bool, pal: Palette) {
    if selected {
        ui.painter().rect_filled(rect, 6.0, pal.sidebar_selected);
    } else if hovered {
        ui.painter().rect_filled(rect, 6.0, pal.sidebar_hover);
    }
}

fn folder_row(ui: &mut Ui, p: &Project, open: bool, pal: Palette) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), ROW_H), Sense::click());
    let label = folder_label(p);
    resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.clone()));
    row_bg(ui, rect, false, resp.hovered(), pal);
    let painter = ui.painter();
    let cy = rect.center().y;
    let x = rect.left() + 6.0;
    let icon = match (is_home(p), open) {
        (true, _) => icons::FOLDER_SIMPLE_USER,
        (false, true) => icons::FOLDER_OPEN,
        (false, false) => icons::FOLDER_SIMPLE,
    };
    painter.text(
        pos2(x, cy),
        Align2::LEFT_CENTER,
        icon,
        icon_font(16.0),
        pal.weak,
    );
    let right = rect.right() - 8.0;
    let caret = if open {
        icons::CARET_DOWN
    } else {
        icons::CARET_RIGHT
    };
    let hover_caret = if resp.hovered() { pal.text } else { pal.weak };
    painter.text(
        pos2(right, cy),
        Align2::RIGHT_CENTER,
        caret,
        icon_font(12.0),
        hover_caret,
    );
    let name = one_line(
        ui,
        &p.name,
        FontId::new(14.0, bold_family()),
        pal.text,
        right - 18.0 - (x + 24.0),
    );
    painter.galley(pos2(x + 24.0, cy - name.size().y / 2.0), name, pal.text);
    resp
}

/// "10,909": thousands separated, as the sidebar and the Visuals header show counts.
pub fn count_label(n: u64) -> String {
    let digits = n.to_string();
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    out
}

/// Accessible name of a project's "Visuals (N)" sidebar row; tests click rows by it.
pub fn visuals_row_label(p: &Project, g: &Gallery) -> String {
    format!("Visuals ({}), {}", count_label(g.total as u64), p.name)
}

fn visuals_row(
    ui: &mut Ui,
    p: &Project,
    g: &Gallery,
    is_selected: bool,
    pal: Palette,
) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), ROW_H), Sense::click());
    let label = visuals_row_label(p, g);
    resp.widget_info(|| WidgetInfo::selected(egui::Role::Button, true, is_selected, label.clone()));
    row_bg(ui, rect, is_selected, resp.hovered(), pal);
    let painter = ui.painter();
    let x = rect.left() + 6.0 + GROUP_INDENT;
    let cy = rect.center().y;
    painter.text(
        pos2(x, cy),
        Align2::LEFT_CENTER,
        icons::IMAGES,
        icon_font(15.0),
        pal.weak,
    );
    painter.text(
        pos2(x + 22.0, cy),
        Align2::LEFT_CENTER,
        "Visuals",
        FontId::proportional(14.0),
        pal.text,
    );
    painter.text(
        pos2(rect.right() - 10.0, cy),
        Align2::RIGHT_CENTER,
        count_label(g.total as u64),
        FontId::proportional(12.0),
        pal.weak,
    );
    resp
}

fn agent_row(
    ui: &mut Ui,
    a: &Agent,
    is_selected: bool,
    indent: f32,
    now: i64,
    pal: Palette,
    theme: Theme,
) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), ROW_H), Sense::click());
    let label = row_label(a, now);
    resp.widget_info(|| WidgetInfo::selected(egui::Role::Button, true, is_selected, label.clone()));
    row_bg(ui, rect, is_selected, resp.hovered(), pal);
    let gone = a.status == Status::Gone;
    let dim = |c: egui::Color32| if gone { c.gamma_multiply(0.55) } else { c };
    let x = rect.left() + 6.0 + indent;
    let cy = rect.center().y;
    dot(ui, pos2(x + 5.0, cy), a.status, theme);
    // Right to left: the age, then the status word, then the name gets what is left, cut with
    // "…" so a long title never runs into the age column.
    let mut right = rect.right() - 10.0;
    if let Some(t) = a.last_activity {
        let age = ui.painter().layout_no_wrap(
            format_age(now, t),
            FontId::proportional(12.0),
            dim(pal.weak),
        );
        right -= age.size().x;
        ui.painter()
            .galley(pos2(right, cy - age.size().y / 2.0), age, pal.weak);
        right -= 10.0;
    }
    let left = x + 18.0;
    let status = match (a.role, a.status) {
        (Role::Seat, s) => format!("seat · {}", s.label()),
        (_, s) => s.label().to_owned(),
    };
    let status_color = if a.status == Status::NeedsYou {
        status_color(Status::NeedsYou, theme)
    } else {
        dim(pal.weak)
    };
    let name_font = if a.role == Role::Seat {
        FontId::new(14.0, bold_family())
    } else {
        FontId::proportional(14.0)
    };
    let name_w = ui
        .painter()
        .layout_no_wrap(a.name.clone(), name_font.clone(), pal.text)
        .size()
        .x;
    let status_w = ui
        .painter()
        .layout_no_wrap(status.clone(), FontId::proportional(12.0), status_color)
        .size()
        .x;
    let room = (right - left).max(0.0);
    // The name keeps its room first; the status word shows only if it fits whole.
    let name = one_line(ui, &a.name, name_font, dim(pal.text), room);
    let shown_name_w = name.size().x;
    ui.painter()
        .galley(pos2(left, cy - name.size().y / 2.0), name, pal.text);
    if name_w + 8.0 + status_w <= room {
        ui.painter().text(
            pos2(left + shown_name_w + 8.0, cy + 0.5),
            Align2::LEFT_CENTER,
            status,
            FontId::proportional(12.0),
            status_color,
        );
    }
    resp
}

// ---------------------------------------------------------------- header

/// Height of the top bar over the chat and the side panel.
pub const HEADER_H: f32 = 46.0;

pub struct HeaderState<'a> {
    pub show_thinking: &'a mut bool,
    pub panel: &'a mut crate::pages::PanelState,
    /// Whether the side panel fits beside the chat (see [`crate::pages::panel_range`]).
    pub panel_room: bool,
    /// Set to the width the header needs to show every button's label (read by tests).
    pub full_width: &'a mut f32,
}

/// The least of the agent's subtitle kept visible before the buttons drop their labels.
pub const SUBTITLE_MIN: f32 = 120.0;
/// The least of a long agent name kept before the buttons drop their labels.
const NAME_MIN: f32 = 160.0;

/// What a top-bar button does.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Act {
    Panel,
    Visuals,
    Pages,
    Theme,
    Thinking,
}

/// One top-bar button: icon + label, or the icon alone when `compact` (label as tooltip).
struct Bar<'s> {
    act: Act,
    icon: &'s str,
    text: &'s str,
    /// Accessible name.
    name: &'s str,
    selected: bool,
    compact: bool,
    enabled: bool,
}

impl Bar<'_> {
    fn job(&self, color: egui::Color32) -> LayoutJob {
        icon_text(
            self.icon,
            if self.compact { "" } else { self.text },
            13.5,
            color,
        )
    }

    /// Its width when laid out with its label.
    fn full_width(&self, ui: &Ui) -> f32 {
        let job = Bar {
            compact: false,
            ..*self
        }
        .job(egui::Color32::WHITE);
        let w = ui.painter().layout_job(job).size().x + 2.0 * ui.spacing().button_padding.x;
        w.max(30.0)
    }

    fn show(self, ui: &mut Ui, pal: Palette) -> egui::Response {
        let color = if self.selected { pal.text } else { pal.weak };
        let b = egui::Button::selectable(self.selected, self.job(color))
            .corner_radius(6.0)
            .min_size(vec2(30.0, 28.0));
        let mut resp = ui.add_enabled(self.enabled, b);
        if self.compact {
            resp = resp.on_hover_text(self.text);
        }
        if !self.enabled {
            resp = resp.on_disabled_hover_text(crate::pages::NO_ROOM);
        }
        let (name, sel, en) = (self.name.to_owned(), self.selected, self.enabled);
        resp.widget_info(|| WidgetInfo::selected(egui::Role::Button, en, sel, name.clone()));
        resp
    }
}

pub fn header(ui: &mut Ui, p: &Project, a: &Agent, st: HeaderState<'_>, pal: Palette) {
    use crate::pages::{Tab, chip_label};
    let theme = ui.ctx().theme();
    let panel = st.panel;
    let room = st.panel_room;
    let pages = chip_label(a.pages.len());
    let visuals = p
        .gallery
        .as_ref()
        .map(|g| format!("Visuals {}", count_label(g.total as u64)));
    let (next, theme_icon, theme_text, theme_name) = match theme {
        Theme::Dark => (Theme::Light, icons::SUN, "Light", "Light theme"),
        Theme::Light => (Theme::Dark, icons::MOON, "Dark", "Dark theme"),
    };
    // Right to left, as drawn. The panel toggle is always icon-only.
    let mut bars = vec![Bar {
        act: Act::Panel,
        icon: icons::SIDEBAR_SIMPLE,
        text: "Panel",
        name: "Side panel",
        selected: panel.open && room,
        compact: true,
        enabled: room,
    }];
    if let Some(v) = &visuals {
        bars.push(Bar {
            act: Act::Visuals,
            icon: icons::IMAGES,
            text: v,
            name: "Visuals panel",
            selected: room && panel.open && panel.tab == Tab::Visuals,
            compact: false,
            enabled: room,
        });
    }
    bars.push(Bar {
        act: Act::Pages,
        icon: icons::FILE_TEXT,
        text: &pages,
        name: &pages,
        selected: room && panel.open && panel.tab == Tab::Pages,
        compact: false,
        enabled: room,
    });
    bars.push(Bar {
        act: Act::Theme,
        icon: theme_icon,
        text: theme_text,
        name: theme_name,
        selected: false,
        compact: false,
        enabled: true,
    });
    bars.push(Bar {
        act: Act::Thinking,
        icon: icons::BRAIN,
        text: "Thinking",
        name: "Show thinking",
        selected: *st.show_thinking,
        compact: false,
        enabled: true,
    });

    // Labels show whenever the whole header fits with them: every labeled button, the
    // separator, the name (up to NAME_MIN), the status and SUBTITLE_MIN of the subtitle.
    let gap = 4.0;
    let buttons: f32 = bars.iter().map(|b| b.full_width(ui) + gap).sum();
    let text_w = |t: &str, f: FontId| {
        ui.painter()
            .layout_no_wrap(t.to_owned(), f, pal.text)
            .size()
            .x
    };
    let name_w = text_w(&a.name, FontId::new(17.0, bold_family())).min(NAME_MIN);
    let status_w = text_w(a.status.label(), FontId::proportional(13.5));
    let dot_w = text_w("·", FontId::proportional(BODY_SIZE));
    let title = name_w + 8.0 + 10.0 + 8.0 + status_w + 8.0 + dot_w + 8.0 + SUBTITLE_MIN;
    let separator = 6.0 + ui.spacing().item_spacing.x + 2.0 + 2.0;
    let need = buttons + separator + title;
    *st.full_width = need;
    let compact = ui.available_width() < need;
    for b in bars.iter_mut().skip(1) {
        b.compact = compact;
    }

    let row = vec2(ui.available_width(), HEADER_H);
    ui.allocate_ui_with_layout(row, Layout::right_to_left(Align::Center), |ui| {
        ui.spacing_mut().item_spacing.x = gap;
        for b in bars {
            if b.act == Act::Theme {
                // Between the panel's buttons and the view toggles.
                ui.add_space(6.0);
                ui.separator();
                ui.add_space(2.0);
            }
            let act = b.act;
            if !b.show(ui, pal).clicked() {
                continue;
            }
            match act {
                Act::Panel => panel.open = !panel.open,
                Act::Visuals => panel.toggle(Tab::Visuals),
                Act::Pages => panel.toggle(Tab::Pages),
                Act::Theme => ui.ctx().set_theme(next),
                Act::Thinking => *st.show_thinking = !*st.show_thinking,
            }
        }
        // The title takes what the buttons leave, cut with "…".
        ui.with_layout(Layout::left_to_right(Align::Center), |ui| {
            ui.spacing_mut().item_spacing.x = 8.0;
            ui.add(Label::new(RichText::new(&a.name).size(17.0).family(bold_family())).truncate());
            let (r, _) = ui.allocate_exact_size(vec2(10.0, 20.0), Sense::hover());
            dot(ui, r.center(), a.status, theme);
            ui.label(RichText::new(a.status.label()).size(13.5).color(pal.weak));
            let mut meta = vec![p.name.clone(), a.role.label().to_owned()];
            meta.extend(a.model.clone());
            meta.extend(a.permission_mode.as_ref().map(|m| format!("mode: {m}")));
            ui.label(RichText::new("·").color(pal.weak));
            ui.add(
                Label::new(
                    RichText::new(meta.join(" · "))
                        .monospace()
                        .size(12.5)
                        .color(pal.weak),
                )
                .truncate(),
            );
        });
    });
}

// ---------------------------------------------------------------- chat

/// Width of the `COLUMN_CHARS` (~150-character) text column for the body font.
pub fn column_width(ui: &Ui) -> f32 {
    const SAMPLE: &str = "the quick brown fox jumps over the lazy dog, Then Writes 42 Tests.";
    let w = ui
        .painter()
        .layout_no_wrap(
            SAMPLE.into(),
            FontId::new(BODY_SIZE, FontFamily::Proportional),
            egui::Color32::WHITE,
        )
        .size()
        .x;
    w / SAMPLE.chars().count() as f32 * COLUMN_CHARS
}

pub struct ChatOpts {
    pub show_thinking: bool,
    pub now: i64,
    pub key: AgentRef,
}

/// Space kept on each side of the chat column when the pane is narrower than the column.
pub const CHAT_SIDE_MARGIN: f32 = 32.0;

/// The chat column's width and left pad for a pane `available` points wide: the
/// `COLUMN_CHARS` column, capped so it fits the pane minus a side margin, centered.
/// Never wider than `available`, so nothing is clipped at any window size.
pub fn chat_column(column: f32, available: f32) -> (f32, f32) {
    let available = available.max(0.0);
    let col = column
        .min(available - 2.0 * CHAT_SIDE_MARGIN)
        .max(available.min(200.0));
    (col, ((available - col) / 2.0).max(0.0))
}

pub fn chat(ui: &mut Ui, a: &Agent, opts: &ChatOpts, imgs: &mut ImageCache, pal: Palette) {
    let (col, pad) = chat_column(column_width(ui), ui.available_width());
    ui.horizontal_top(|ui| {
        ui.add_space(pad);
        ui.vertical(|ui| {
            ui.set_width(col);
            ui.spacing_mut().item_spacing.y = 10.0;
            ui.add_space(12.0);
            if a.items.is_empty() {
                ui.label(RichText::new("No messages yet.").color(pal.weak));
            }
            for (i, item) in a.items.iter().enumerate() {
                chat_item(ui, a, item, i, opts, col, imgs, pal);
            }
            if let Some(started) = a.turn_started {
                ui.label(
                    RichText::new(format_working(opts.now, started))
                        .italics()
                        .color(pal.weak),
                );
            }
            ui.add_space(16.0);
        });
    });
}

#[allow(clippy::too_many_arguments)]
fn chat_item(
    ui: &mut Ui,
    a: &Agent,
    item: &ChatItem,
    i: usize,
    opts: &ChatOpts,
    col: f32,
    imgs: &mut ImageCache,
    pal: Palette,
) {
    let salt = (opts.key.project, opts.key.agent, i);
    match item {
        ChatItem::User { text, images } => {
            if text.trim().is_empty() {
                thumb_row(ui, images, true, salt, None, imgs, pal);
                return;
            }
            ui.with_layout(Layout::right_to_left(Align::TOP), |ui| {
                Frame::new()
                    .fill(pal.bubble)
                    .corner_radius(14.0)
                    .inner_margin(Margin::symmetric(14, 9))
                    .show(ui, |ui| {
                        // A pre-laid-out galley: inside right_to_left (a non-wrapping layout) a
                        // Label given a LayoutJob switches to TextWrapMode::Extend and drops the
                        // wrap width, so a long message grew leftward past the column.
                        let job = body_job(text, pal.text, false, col * 0.78);
                        let galley = ui.painter().layout_job(job);
                        ui.add(Label::new(galley));
                    });
            });
            thumb_row(ui, images, true, salt, None, imgs, pal);
        }
        ChatItem::AgentMessage { from, body } => {
            agent_message(ui, from, body, salt, col, pal);
        }
        ChatItem::Assistant {
            markdown: md,
            images,
        } => {
            markdown::render(ui, md, ("md", salt), pal, col);
            thumb_row(ui, images, false, salt, None, imgs, pal);
        }
        ChatItem::Thinking { text } => {
            if opts.show_thinking {
                Frame::new()
                    .inner_margin(Margin {
                        left: 12,
                        ..Default::default()
                    })
                    .stroke(Stroke::NONE)
                    .show(ui, |ui| {
                        ui.label(RichText::new("Thinking").size(12.5).color(pal.weak));
                        ui.add(Label::new(body_job(
                            text,
                            pal.weak,
                            true,
                            (col - 12.0).max(0.0),
                        )));
                    });
            }
        }
        ChatItem::ToolCall {
            summary,
            input,
            output,
            is_error,
            images,
            sent,
        } => {
            tool_call(ui, summary, input, output.as_deref(), *is_error, salt, pal);
            if let Some(Sent {
                caption: Some(c), ..
            }) = sent
            {
                sent_caption(ui, c, col, pal);
            }
            thumb_row(ui, images, false, salt, None, imgs, pal);
            if let Some(s) = sent {
                sent_others(ui, &s.others, pal);
            }
        }
        ChatItem::Restart { at_label } => restart_divider(ui, &a.name, at_label, pal),
        ChatItem::Notice { summary, body } => notice(ui, summary, body, salt, pal),
    }
}

/// The caption of files an agent sent: plain text under the call, always shown.
fn sent_caption(ui: &mut Ui, caption: &str, col: f32, pal: Palette) {
    Frame::new()
        .inner_margin(Margin {
            top: 2,
            bottom: 4,
            ..Default::default()
        })
        .show(ui, |ui| {
            ui.add(Label::new(body_job(caption, pal.text, false, col)));
        });
}

/// Accessible name of a sent file that is not a picture; tests find it by this.
pub fn sent_file_label(path: &str) -> String {
    format!("file {}", file_name(path))
}

/// Sent files that are not pictures: one line each, icon and file name (the path on hover).
fn sent_others(ui: &mut Ui, others: &[String], pal: Palette) {
    for p in others {
        let name = file_name(p);
        let resp = ui
            .add(Label::new(icon_text(
                icons::FILE_TEXT,
                &name,
                13.5,
                pal.text,
            )))
            .on_hover_text(p);
        resp.widget_info(|| WidgetInfo::labeled(egui::Role::Label, true, sent_file_label(p)));
    }
}

/// Accessible name of a thumbnail; tests click it by this.
pub fn thumb_label(img: &Image) -> String {
    format!("image {}", img.name)
}

/// The images under a chat item: a wrapping row of thumbnails, the first [`THUMBS_SHOWN`] and a
/// "+N more" button that shows the rest. `right`: aligned under a right-hand bubble.
/// `from_folder` (the question card): per image, whether it came from a folder the agent
/// opened; the collapsed row is then [`observatory_core::question_pictures::visible`]
/// with "+N more" before it. Expanded, all of them, in order.
pub(crate) fn thumb_row(
    ui: &mut Ui,
    images: &[Image],
    right: bool,
    salt: (usize, usize, usize),
    from_folder: Option<&[Option<usize>]>,
    imgs: &mut ImageCache,
    pal: Palette,
) {
    if images.is_empty() {
        return;
    }
    // Hide-if-missing images (files named only in a shell command) are resolved as soon as the
    // row is on screen, so a missing one drops out before "first 6 / +N more" is counted.
    let row = ui.max_rect();
    let probe = egui::Rect::from_min_size(
        egui::pos2(row.left(), ui.cursor().top()),
        vec2(row.width(), THUMB_PLACEHOLDER.y),
    );
    if ui.is_rect_visible(probe) {
        for img in images.iter().filter(|i| i.hide_if_missing) {
            imgs.thumb(ui.ctx(), &img.src);
        }
    }
    let present: Vec<usize> = (0..images.len())
        .filter(|&k| {
            let i = &images[k];
            !(i.hide_if_missing && matches!(imgs.peek(&i.src), Some(Slot::Failed(_))))
        })
        .collect();
    let keep_last = from_folder.is_some();
    // The collapsed question row: which of the present images, counted after the missing
    // ones dropped out.
    let picked: Option<Vec<usize>> = from_folder.map(|f| {
        let flags: Vec<Option<usize>> = present
            .iter()
            .map(|&k| f.get(k).copied().flatten())
            .collect();
        observatory_core::question_pictures::visible(&flags)
    });
    let images: Vec<&Image> = present.iter().map(|&k| &images[k]).collect();
    if images.is_empty() {
        return;
    }
    let id = ui.scope_id().with(("thumbs-more", salt));
    let expanded = ui.data(|d| d.get_temp::<bool>(id)).unwrap_or(false);
    let shown = match (&picked, expanded) {
        (_, true) => images.len(),
        (Some(p), false) => p.len(),
        (None, false) => images.len().min(THUMBS_SHOWN),
    };
    let layout = if right {
        Layout::right_to_left(Align::TOP)
    } else {
        Layout::left_to_right(Align::TOP)
    };
    ui.with_layout(layout.with_main_wrap(true), |ui| {
        ui.spacing_mut().item_spacing = vec2(8.0, 8.0);
        let rest = images.len() - shown;
        let more = |ui: &mut Ui| {
            if rest > 0 && ui.button(format!("+{rest} more")).clicked() {
                ui.data_mut(|d| d.insert_temp(id, true));
            }
        };
        let row: Vec<&Image> = match (&picked, expanded) {
            (Some(p), false) => p.iter().map(|&k| images[k]).collect(),
            _ => images[..shown].to_vec(),
        };
        // A right-to-left row places its first widget rightmost: add them in reverse so the
        // images still read left to right, with "+N more" last (first when `keep_last`).
        if right {
            if !keep_last {
                more(ui);
            }
            for img in row.iter().rev() {
                if thumb(ui, img, imgs, pal) {
                    imgs.open = Some((*img).clone());
                }
            }
            if keep_last {
                more(ui);
            }
        } else {
            if keep_last {
                more(ui);
            }
            for img in &row {
                if thumb(ui, img, imgs, pal) {
                    imgs.open = Some((*img).clone());
                }
            }
            if !keep_last {
                more(ui);
            }
        }
    });
}

/// One thumbnail (the chat's, also the Sent tab's older pictures). True when it was clicked; the
/// caller decides what a click does (the chat opens the enlarged view).
pub(crate) fn thumb(ui: &mut Ui, img: &Image, imgs: &mut ImageCache, pal: Palette) -> bool {
    // Off screen or reloading, an image keeps the size it last had on screen. A stand-in of another
    // size would change the chat's height whenever the image crossed the viewport edge; pinned to
    // the bottom, that moved the image back across the edge, every frame (the bounce at the
    // bottom). The key is effectively the image source alone (sibling rows share a scope id), so
    // one image has one remembered size wherever it appears.
    let seen_id = ui.scope_id().with(("thumb-seen-size", &img.src));
    let seen = ui.data(|d| d.get_temp::<egui::Vec2>(seen_id));
    let remember = |ui: &Ui, size: egui::Vec2| {
        ui.data_mut(|d| d.insert_temp(seen_id, size));
    };
    let label = thumb_label(img);
    // The spot to hold: the remembered size, else the stand-in. A hide-if-missing image of unknown
    // size holds none (it never shows a stand-in, even for one frame).
    let hold = match seen {
        Some(size) if size != egui::Vec2::ZERO => Some(size),
        Some(_) => None,
        None if img.hide_if_missing => None,
        None => Some(THUMB_PLACEHOLDER),
    };
    let Some(hold) = hold else {
        return found_late(ui, img, imgs, &label, remember, pal);
    };
    let mut clicked = false;
    // Allocate first, then ask whether that spot is on screen: in a wrapping row the image may land
    // on the next line, so only the allocated rect says where it really is. Off screen, nothing
    // loads.
    let (rect, resp) = ui.allocate_exact_size(hold, Sense::click());
    let slot = ui
        .is_rect_visible(rect)
        .then(|| imgs.thumb(ui.ctx(), &img.src));
    match slot {
        Some(Slot::Ready(tex)) => {
            let size = thumb_size(&tex);
            // A first load (or a changed file) lands in the held spot for one frame; from the next
            // frame on the spot is the image's own size.
            remember(ui, size);
            let fit = (rect.width() / size.x).min(rect.height() / size.y).min(1.0);
            egui::Image::new((tex.id(), size))
                .paint_at(ui, egui::Rect::from_center_size(rect.center(), size * fit));
            let resp = resp.on_hover_text(img.path.as_deref().unwrap_or(&img.name));
            resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.clone()));
            clicked = resp.clicked();
        }
        Some(Slot::Model(bytes)) => {
            remember(ui, MODEL_TILE);
            clicked = model_tile(ui, rect, resp, img, Some(bytes), pal);
        }
        // Gone since it was drawn: hidden from the next frame on (see `thumb_row`).
        Some(Slot::Failed(_)) if img.hide_if_missing => {
            remember(ui, egui::Vec2::ZERO);
        }
        // A sent model that is missing: its tile says so, and a click opens the viewer's card.
        Some(Slot::Failed(_)) if model_path(&img.src).is_some() => {
            remember(ui, MODEL_TILE);
            clicked = model_tile(ui, rect, resp, img, None, pal);
        }
        Some(Slot::Failed(why)) => {
            let shown = img.path.as_deref().unwrap_or(&img.name);
            // Laid out in the held spot with the row's own layout (so a right-to-left row keeps
            // it right-aligned, as before); remembered, so the next frame holds exactly its size.
            let mut child = ui.new_child(egui::UiBuilder::new().max_rect(
                egui::Rect::from_min_size(rect.min, vec2(rect.width(), f32::INFINITY)),
            ));
            let resp = unavailable_box(&mut child, shown, pal).on_hover_text(why);
            resp.widget_info(|| {
                WidgetInfo::labeled(
                    egui::Role::Label,
                    true,
                    format!("image unavailable {shown}"),
                )
            });
            remember(ui, resp.rect.size());
        }
        Some(Slot::Pending) | None => {
            if !img.hide_if_missing {
                ui.painter().rect_filled(rect, 6.0, pal.code_bg);
            }
            resp.widget_info(|| {
                WidgetInfo::labeled(egui::Role::Label, true, format!("{label} loading"))
            });
        }
    }
    clicked
}

/// A thumbnail's on-screen size: the texture, at most [`THUMB_MAX_H`] tall.
fn thumb_size(tex: &egui::TextureHandle) -> egui::Vec2 {
    let mut size = tex.size_vec2();
    if size.y > THUMB_MAX_H as f32 {
        size *= THUMB_MAX_H as f32 / size.y;
    }
    size
}

/// A hide-if-missing image of unknown size (not found yet, or missing): nothing is drawn until it
/// is found, then it takes its own size. It holds no spot, so it is tested at the cursor; and an
/// image already found (`thumb_row` resolves the row's files) is drawn wherever it lands.
fn found_late(
    ui: &mut Ui,
    img: &Image,
    imgs: &mut ImageCache,
    label: &str,
    remember: impl Fn(&Ui, egui::Vec2),
    pal: Palette,
) -> bool {
    let row = ui.max_rect();
    let probe = egui::Rect::from_min_size(
        egui::pos2(row.left(), ui.cursor().top()),
        vec2(row.width(), THUMB_PLACEHOLDER.y),
    );
    let slot = if ui.is_rect_visible(probe) {
        Some(imgs.thumb(ui.ctx(), &img.src))
    } else {
        imgs.peek(&img.src)
    };
    match slot {
        Some(Slot::Ready(tex)) => {
            let resp = ui
                .add(egui::Image::new((tex.id(), thumb_size(&tex))).sense(Sense::click()))
                .on_hover_text(img.path.as_deref().unwrap_or(&img.name));
            resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.to_owned()));
            remember(ui, resp.rect.size());
            resp.clicked()
        }
        Some(Slot::Model(bytes)) => {
            let (rect, resp) = ui.allocate_exact_size(MODEL_TILE, Sense::click());
            remember(ui, MODEL_TILE);
            model_tile(ui, rect, resp, img, Some(bytes), pal)
        }
        Some(Slot::Failed(_)) => {
            remember(ui, egui::Vec2::ZERO);
            false
        }
        Some(Slot::Pending) | None => false,
    }
}

/// A 3D model's tile in a row of thumbnails: "3D model", the name and the size, never a
/// picture. A click opens the model viewer in the enlarged view.
pub const MODEL_TILE: egui::Vec2 = vec2(200.0, 58.0);

/// The accessible name of a model tile: "3D model <name>, <size>" (or ", file not found").
pub fn model_tile_label(img: &Image, bytes: Option<u64>) -> String {
    format!("3D model {}, {}", img.name, model_size_text(bytes))
}

fn model_size_text(bytes: Option<u64>) -> String {
    bytes.map_or_else(
        || "file not found".to_owned(),
        crate::model3d::load::human_size,
    )
}

fn model_tile(
    ui: &mut Ui,
    rect: egui::Rect,
    resp: egui::Response,
    img: &Image,
    bytes: Option<u64>,
    pal: Palette,
) -> bool {
    let painter = ui.painter_at(rect);
    painter.rect_filled(rect, 6.0, pal.code_bg);
    let stroke = if resp.hovered() {
        pal.link
    } else {
        pal.card_stroke
    };
    painter.rect_stroke(
        rect,
        6.0,
        Stroke::new(1.0, stroke),
        egui::StrokeKind::Inside,
    );
    let left = rect.left() + 10.0;
    painter.text(
        pos2(left, rect.top() + 8.0),
        Align2::LEFT_TOP,
        "3D model",
        FontId::proportional(11.5),
        pal.weak,
    );
    let name = ui.painter().layout(
        img.name.clone(),
        FontId::proportional(13.0),
        pal.text,
        rect.width() - 20.0,
    );
    painter.galley(pos2(left, rect.top() + 22.0), name, pal.text);
    painter.text(
        pos2(rect.right() - 10.0, rect.top() + 8.0),
        Align2::RIGHT_TOP,
        model_size_text(bytes),
        FontId::proportional(11.5),
        pal.weak,
    );
    let label = model_tile_label(img, bytes);
    let resp = resp.on_hover_text(img.path.as_deref().unwrap_or(&img.name));
    resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.clone()));
    resp.clicked()
}

pub(crate) fn unavailable_box(ui: &mut Ui, shown: &str, pal: Palette) -> egui::Response {
    Frame::new()
        .fill(pal.code_bg)
        .stroke(Stroke::new(1.0, pal.card_stroke))
        .corner_radius(6.0)
        .inner_margin(8.0)
        .show(ui, |ui| {
            ui.set_max_width(260.0);
            ui.vertical(|ui| {
                ui.label(
                    RichText::new("image unavailable")
                        .size(12.5)
                        .color(pal.weak),
                );
                ui.add(
                    Label::new(RichText::new(shown).size(11.5).monospace().color(pal.weak)).wrap(),
                );
            });
        })
        .response
}

/// The enlarged image, over the window: fits the window, keeps its aspect ratio, shows its name
/// and (for a file) its full path. Esc or a click outside closes it and frees its pixels.
pub fn image_viewer(ctx: &egui::Context, imgs: &mut ImageCache, pal: Palette) {
    let Some(img) = imgs.open.clone() else {
        return;
    };
    let screen = ctx.content_rect();
    let slot = imgs.full(ctx, &img.src);
    let resp = egui::Modal::new(egui::Id::unique("image-viewer")).show(ctx, |ui| {
        ui.label(
            RichText::new(&img.name)
                .size(14.0)
                .family(bold_family())
                .color(pal.text),
        );
        if let Some(p) = &img.path {
            ui.add(Label::new(RichText::new(p).size(12.0).monospace().color(pal.weak)).wrap());
        }
        ui.add_space(6.0);
        let max =
            vec2(screen.width() * 0.9 - 32.0, screen.height() * 0.9 - 80.0).max(vec2(32.0, 32.0));
        // A 3D model: the model viewer (its card when the file can't be drawn), whatever the slot.
        if let Some(path) = model_path(&img.src) {
            ui.set_width(max.x.min(960.0));
            crate::model3d::view::spot(&mut imgs.open_model, path, &img.name).ui(ui);
            return;
        }
        match slot {
            Slot::Ready(tex) => {
                let s = tex.size_vec2();
                let k = (max.x / s.x).min(max.y / s.y);
                ui.add(egui::Image::new((tex.id(), s * k)));
            }
            Slot::Pending => {
                ui.add_sized(vec2(240.0, 160.0), egui::Spinner::new());
            }
            Slot::Failed(why) => {
                ui.label(RichText::new(format!("image unavailable: {why}")).color(pal.weak));
            }
            Slot::Model(_) => {}
        }
    });
    if resp.should_close() {
        imgs.close();
    }
}

fn notice(ui: &mut Ui, summary: &str, body: &str, salt: (usize, usize, usize), pal: Palette) {
    let title = RichText::new(summary).size(13.0).italics().color(pal.weak);
    if body.trim().is_empty() || body.trim() == summary.trim() {
        ui.label(title);
        return;
    }
    CollapsingHeader::new(header_title(ui, title))
        .id_salt(("notice", salt))
        .default_open(false)
        .show(ui, |ui| mono_box(ui, "Details", body, pal.text, pal));
}

/// A collapsing row's title, cut to one line ending in "…" so it fits the column: egui lays
/// header text out unwrapped, so a long title ran past the pane's right edge. The
/// full text stays the row's accessible name and is shown when the row is expanded.
fn header_title(ui: &Ui, title: RichText) -> Arc<Galley> {
    let width = ui.available_width() - ui.spacing().indent - ui.spacing().button_padding.x;
    let mut job = Arc::unwrap_or_clone(WidgetText::from(title).into_layout_job(
        ui.style(),
        FontSelection::Style(TextStyle::Button),
        Align::Center,
    ));
    job.wrap = TextWrapping::truncate_at_width(width.max(0.0));
    ui.painter().layout_job(job)
}

/// A strip at the top of the window saying why there is no live data, with a Retry button
/// when `retry` (a failure). Returns true when Retry was clicked.
pub fn bridge_banner(ui: &mut Ui, text: &str, retry: bool, pal: Palette) -> bool {
    let mut clicked = false;
    ui.add_space(6.0);
    ui.horizontal(|ui| {
        let color = if retry { pal.error } else { pal.weak };
        if retry && ui.button("Retry").clicked() {
            clicked = true;
        }
        ui.add(Label::new(RichText::new(text).color(color)).wrap());
    });
    ui.add_space(6.0);
    clicked
}

/// Accessible name of a folded "Message from" card; tests click it by this.
pub fn agent_message_label(from: &str) -> String {
    format!("Message from {from}")
}

/// The first non-empty line of `body`, plain (Markdown marks dropped), for a folded card.
pub fn first_line(body: &str) -> String {
    let line = body
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or("");
    line.trim_start_matches(['#', '>', '-', '*', ' '])
        .replace("**", "")
        .replace('`', "")
}

/// A message another agent sent (a cross-session message, a subagent's report, a task
/// notification): folded to one line (sender + its first line + "…"), a click unfolds it.
fn agent_message(
    ui: &mut Ui,
    from: &str,
    body: &str,
    salt: (usize, usize, usize),
    col: f32,
    pal: Palette,
) {
    let id = ui.scope_id().with(("agent-msg-open", salt));
    let open = ui.data(|d| d.get_temp::<bool>(id)).unwrap_or(false);
    let inner = (col - 26.0).max(0.0);
    let mut toggle = false;
    Frame::new()
        .fill(pal.card)
        .stroke(Stroke::new(1.0, pal.card_stroke))
        .corner_radius(8.0)
        .inner_margin(Margin::symmetric(12, 8))
        .show(ui, |ui| {
            ui.set_width(inner);
            // Only this header row folds and unfolds the card: the body below stays the
            // Markdown's own (links open, text selects).
            let head = vec2(ui.available_width(), 20.0);
            let (rect, resp) = ui.allocate_exact_size(head, Sense::click());
            let label = agent_message_label(from);
            resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.clone()));
            toggle = resp
                .on_hover_cursor(egui::CursorIcon::PointingHand)
                .clicked();
            let p = ui.painter();
            let cy = rect.center().y;
            p.text(
                pos2(rect.left(), cy),
                Align2::LEFT_CENTER,
                icons::CHAT_TEXT,
                icon_font(15.0),
                pal.weak,
            );
            let caret = if open {
                icons::CARET_DOWN
            } else {
                icons::CARET_RIGHT
            };
            p.text(
                pos2(rect.right(), cy),
                Align2::RIGHT_CENTER,
                caret,
                icon_font(12.0),
                pal.weak,
            );
            let who = p.layout_no_wrap(
                agent_message_label(from),
                FontId::new(13.0, bold_family()),
                pal.text,
            );
            let wx = rect.left() + 22.0;
            let ww = who.size().x;
            p.galley(pos2(wx, cy - who.size().y / 2.0), who, pal.text);
            if !open {
                let x = wx + ww + 10.0;
                let w = rect.right() - 20.0 - x;
                // Always ends in "…": even a one-line body has the card's full view behind it.
                let text = format!("{} …", first_line(body));
                let line = one_line(ui, &text, FontId::proportional(13.5), pal.weak, w);
                ui.painter()
                    .galley(pos2(x, cy - line.size().y / 2.0), line, pal.weak);
            }
            if open {
                ui.add_space(4.0);
                markdown::render(ui, body, ("agent-msg", salt), pal, inner);
            }
        });
    if toggle {
        ui.data_mut(|d| d.insert_temp(id, !open));
    }
}

/// A tool summary split into its verb ("Ran", "Read", …) and the rest, with the verb's icon.
pub fn tool_parts(summary: &str) -> (&'static str, &str, &str) {
    const KINDS: [(&str, &str); 14] = [
        ("Searched the web:", icons::GLOBE_SIMPLE),
        ("Agent:", icons::ROBOT),
        ("Ran", icons::TERMINAL_WINDOW),
        ("Read", icons::FILE_TEXT),
        ("Edited", icons::PENCIL_SIMPLE),
        ("Wrote", icons::PENCIL_SIMPLE),
        ("Searched", icons::MAGNIFYING_GLASS),
        ("Listed", icons::TREE_STRUCTURE),
        ("Fetched", icons::GLOBE_SIMPLE),
        ("Messaged", icons::CHAT_TEXT),
        ("Skill", icons::LIST_CHECKS),
        ("TodoWrite", icons::LIST_CHECKS),
        ("ToolSearch", icons::MAGNIFYING_GLASS),
        ("Sent", icons::IMAGES),
    ];
    for (verb, icon) in KINDS {
        if let Some(rest) = summary.strip_prefix(verb)
            && (rest.is_empty() || rest.starts_with(' '))
        {
            return (icon, &summary[..verb.len()], rest.trim_start());
        }
    }
    (icons::WRENCH, summary, "")
}

/// " · 12 lines" for a tool's output.
pub fn lines_label(output: Option<&str>) -> Option<String> {
    let n = output?.lines().count();
    (n > 0).then(|| format!("{n} line{}", if n == 1 { "" } else { "s" }))
}

/// One tool call: icon, verb, dim monospace preview and "· N lines" on one line, folded; a
/// click unfolds its input and output.
fn tool_call(
    ui: &mut Ui,
    summary: &str,
    input: &str,
    output: Option<&str>,
    is_error: bool,
    salt: (usize, usize, usize),
    pal: Palette,
) {
    let id = ui.scope_id().with(("tool-open", salt));
    let open = ui.data(|d| d.get_temp::<bool>(id)).unwrap_or(false);
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 24.0), Sense::click());
    let name = if is_error {
        format!("{summary} — failed")
    } else {
        summary.to_owned()
    };
    resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, name.clone()));
    let resp = resp.on_hover_cursor(egui::CursorIcon::PointingHand);
    if resp.hovered() {
        ui.painter()
            .rect_filled(rect.expand2(vec2(6.0, 0.0)), 6.0, pal.sidebar_hover);
    }
    let (icon, verb, preview) = tool_parts(summary);
    let p = ui.painter();
    let cy = rect.center().y;
    let main = if is_error { pal.error } else { pal.text };
    p.text(
        pos2(rect.left(), cy),
        Align2::LEFT_CENTER,
        icon,
        icon_font(15.0),
        if is_error { pal.error } else { pal.weak },
    );
    let mut x = rect.left() + 22.0;
    let verb = p.layout_no_wrap(verb.to_owned(), FontId::proportional(14.0), main);
    let vw = verb.size().x;
    p.galley(pos2(x, cy - verb.size().y / 2.0), verb, main);
    x += vw + 8.0;
    let mut tail = lines_label(output).map(|l| format!("·  {l}"));
    if is_error {
        tail = Some(match tail {
            Some(t) => format!("{t}  ·  failed"),
            None => "·  failed".into(),
        });
    }
    let tail_g = tail.map(|t| {
        p.layout_no_wrap(
            t,
            FontId::proportional(12.5),
            if is_error { pal.error } else { pal.weak },
        )
    });
    let tail_w = tail_g.as_ref().map_or(0.0, |g| g.size().x + 10.0);
    if !preview.is_empty() {
        let w = (rect.right() - tail_w - x).max(0.0);
        let g = one_line(ui, preview, FontId::monospace(12.5), pal.weak, w);
        let gw = g.size().x;
        ui.painter()
            .galley(pos2(x, cy - g.size().y / 2.0), g, pal.weak);
        x += gw + 10.0;
    }
    if let Some(g) = tail_g {
        ui.painter()
            .galley(pos2(x, cy - g.size().y / 2.0), g, pal.weak);
    }
    if resp.clicked() {
        ui.data_mut(|d| d.insert_temp(id, !open));
    }
    if open {
        Frame::new()
            .inner_margin(Margin {
                left: 22,
                ..Default::default()
            })
            .show(ui, |ui| {
                mono_box(ui, "Input", input, pal.text, pal);
                if let Some(out) = output {
                    mono_box(
                        ui,
                        "Output",
                        out,
                        if is_error { pal.error } else { pal.text },
                        pal,
                    );
                }
            });
    }
}

fn mono_box(ui: &mut Ui, title: &str, text: &str, color: egui::Color32, pal: Palette) {
    ui.label(RichText::new(title).size(12.0).color(pal.weak));
    Frame::new()
        .fill(pal.code_bg)
        .corner_radius(6.0)
        .inner_margin(8.0)
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.label(
                RichText::new(truncate(text, TOOL_MAX_LINES, TOOL_MAX_CHARS))
                    .monospace()
                    .color(color),
            );
        });
}

fn restart_divider(ui: &mut Ui, name: &str, at: &str, pal: Palette) {
    let text = format!("{name} restarted · {at}");
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 26.0), Sense::hover());
    resp.widget_info(|| WidgetInfo::labeled(egui::Role::Label, true, text.clone()));
    let p = ui.painter();
    let galley = p.layout_no_wrap(text, FontId::proportional(12.5), pal.weak);
    let tw = galley.size().x + 20.0;
    let c = rect.center();
    let stroke = Stroke::new(1.0, pal.card_stroke);
    p.hline(rect.left()..=c.x - tw / 2.0, c.y, stroke);
    p.hline(c.x + tw / 2.0..=rect.right(), c.y, stroke);
    p.galley(c - galley.size() / 2.0, galley, pal.weak);
}

// ---------------------------------------------------------------- visuals

/// Tiles listed at first, and how many more each "Show older" adds (up to what the bridge sent).
pub const VISUALS_PAGE: usize = 400;
/// One tile: the thumbnail box plus a two-line caption.
pub const TILE: egui::Vec2 = egui::vec2(168.0, 152.0);
const TILE_IMAGE: egui::Vec2 = egui::vec2(168.0, 112.0);
const TILE_GAP: f32 = 10.0;

/// Accessible name of a gallery tile; tests find tiles by it.
pub fn tile_label(g: &GalleryImage) -> String {
    format!("visual {}", g.image.name)
}

/// "5m ago" / "just now", for tile captions.
pub fn age_caption(now: i64, then: i64) -> String {
    match format_age(now, then).as_str() {
        "now" => "just now".into(),
        a => format!("{a} ago"),
    }
}

/// How many tiles are listed for this project right now (the "Show older" state).
fn listed_id(project: &str) -> egui::Id {
    egui::Id::unique(("visuals-listed", project))
}

/// Tiles per row for a pane `width` points wide (at least one).
pub fn tile_columns(width: f32) -> usize {
    (((width + TILE_GAP) / (TILE.x + TILE_GAP)).floor() as usize).max(1)
}

pub fn visuals_header(ui: &mut Ui, p: &Project, g: &Gallery, pal: Palette) {
    ui.add_space(8.0);
    ui.label(RichText::new("Visuals").size(20.0).family(bold_family()));
    let count = match g.total {
        1 => "1 image".to_owned(),
        n => format!("{} images", count_label(n as u64)),
    };
    ui.label(
        RichText::new(format!("{}  ·  {count}  ·  newest first", p.name))
            .size(13.0)
            .color(pal.weak),
    );
    ui.add_space(8.0);
}

/// The project's images as a newest-first grid. Only the rows on screen are laid out, so only
/// their thumbnails load; [`VISUALS_PAGE`] tiles are listed, "Show older" adds more.
pub fn visuals(
    ui: &mut Ui,
    p: &Project,
    g: &Gallery,
    now: i64,
    imgs: &mut ImageCache,
    pal: Palette,
) {
    if g.items.is_empty() {
        ui.add_space(20.0);
        ui.label(RichText::new("No images in this project's folders yet.").color(pal.weak));
        return;
    }
    let id = listed_id(&p.name);
    let listed = ui
        .data(|d| d.get_temp::<usize>(id))
        .unwrap_or(VISUALS_PAGE)
        .min(g.items.len());
    let older_here = g.items.len() - listed;
    let not_listed = g.not_listed();
    let cols = tile_columns(ui.available_width());
    let rows = listed.div_ceil(cols);
    let footer = usize::from(older_here > 0 || not_listed > 0);
    let mut more = false;
    ui.spacing_mut().item_spacing.y = TILE_GAP;
    egui::ScrollArea::vertical()
        .id_salt(("visuals", &p.name))
        .auto_shrink(false)
        .show_rows(ui, TILE.y, rows + footer, |ui, range| {
            for row in range {
                if row == rows {
                    ui.horizontal(|ui| {
                        if older_here > 0
                            && ui
                                .button(format!(
                                    "Show older ({} more)",
                                    count_label(older_here as u64)
                                ))
                                .clicked()
                        {
                            more = true;
                        }
                        if older_here == 0 && not_listed > 0 {
                            ui.label(
                                RichText::new(format!(
                                    "{} older images not listed (newest {} only)",
                                    count_label(not_listed),
                                    count_label(g.items.len() as u64)
                                ))
                                .color(pal.weak),
                            );
                        }
                    });
                    continue;
                }
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = TILE_GAP;
                    let start = row * cols;
                    for item in &g.items[start..(start + cols).min(listed)] {
                        tile(ui, item, now, imgs, pal);
                    }
                });
            }
        });
    if more {
        ui.data_mut(|d| d.insert_temp(id, (listed + VISUALS_PAGE).min(g.items.len())));
    }
}

fn tile(ui: &mut Ui, g: &GalleryImage, now: i64, imgs: &mut ImageCache, pal: Palette) {
    let (rect, resp) = ui.allocate_exact_size(TILE, Sense::click());
    // Only rows on screen are laid out (`show_rows`), so drawing a tile is what loads it.
    let slot = imgs.thumb(ui.ctx(), &g.image.src);
    let label = match &slot {
        Slot::Ready(_) => tile_label(g),
        Slot::Pending => format!("{} loading", tile_label(g)),
        Slot::Failed(_) | Slot::Model(_) => format!("{} unavailable", tile_label(g)),
    };
    resp.widget_info(|| WidgetInfo::labeled(egui::Role::Button, true, label.clone()));
    let painter = ui.painter_at(rect);
    let image_rect = egui::Rect::from_min_size(rect.min, TILE_IMAGE);
    painter.rect_filled(image_rect, 6.0, pal.code_bg);
    match &slot {
        Slot::Ready(tex) => {
            let s = tex.size_vec2();
            let k = (TILE_IMAGE.x / s.x).min(TILE_IMAGE.y / s.y);
            let r = egui::Rect::from_center_size(image_rect.center(), s * k);
            painter.image(
                tex.id(),
                r,
                egui::Rect::from_min_max(pos2(0.0, 0.0), pos2(1.0, 1.0)),
                egui::Color32::WHITE,
            );
        }
        Slot::Pending => {}
        Slot::Failed(_) | Slot::Model(_) => {
            painter.text(
                image_rect.center(),
                Align2::CENTER_CENTER,
                "image unavailable",
                FontId::proportional(12.0),
                pal.weak,
            );
        }
    }
    if resp.hovered() {
        painter.rect_stroke(
            image_rect,
            6.0,
            Stroke::new(1.5, pal.weak),
            egui::StrokeKind::Inside,
        );
    }
    let caption = |text: &str, y: f32, color: egui::Color32| {
        let mut job = LayoutJob::single_section(
            text.to_owned(),
            TextFormat::simple(FontId::proportional(12.0), color),
        );
        job.wrap = TextWrapping::truncate_at_width(TILE.x);
        let galley = ui.painter().layout_job(job);
        painter.galley(pos2(rect.left(), y), galley, color);
    };
    caption(&g.image.name, image_rect.bottom() + 5.0, pal.text);
    caption(
        &age_caption(now, g.modified),
        image_rect.bottom() + 22.0,
        pal.weak,
    );
    let why = match &slot {
        Slot::Failed(why) => format!("\nimage unavailable: {why}"),
        _ => String::new(),
    };
    let resp = resp.on_hover_text(format!(
        "{}\n{}\n{}{why}",
        g.image.name,
        g.folder,
        age_caption(now, g.modified)
    ));
    if resp.clicked() {
        imgs.open = Some(g.image.clone());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tool_summaries_split_into_icon_verb_and_preview() {
        assert_eq!(
            tool_parts("Ran git log --oneline -5"),
            (icons::TERMINAL_WINDOW, "Ran", "git log --oneline -5")
        );
        assert_eq!(
            tool_parts("Read docs/a.md"),
            (icons::FILE_TEXT, "Read", "docs/a.md")
        );
        assert_eq!(
            tool_parts("Searched the web: egui panels"),
            (icons::GLOBE_SIMPLE, "Searched the web:", "egui panels")
        );
        assert_eq!(
            tool_parts("Searched fn frame_at"),
            (icons::MAGNIFYING_GLASS, "Searched", "fn frame_at")
        );
        assert_eq!(
            tool_parts("Messaged Orca"),
            (icons::CHAT_TEXT, "Messaged", "Orca")
        );
        // A verb only counts as a whole word; anything else is the tool's own name.
        assert_eq!(tool_parts("Ranger"), (icons::WRENCH, "Ranger", ""));
        assert_eq!(
            tool_parts("TodoWrite"),
            (icons::LIST_CHECKS, "TodoWrite", "")
        );
    }

    #[test]
    fn lines_label_counts_output_lines() {
        assert_eq!(lines_label(None), None);
        assert_eq!(lines_label(Some("")), None);
        assert_eq!(lines_label(Some("one")).as_deref(), Some("1 line"));
        assert_eq!(lines_label(Some("a\nb\nc\n")).as_deref(), Some("3 lines"));
    }

    #[test]
    fn first_line_is_the_first_non_empty_line_without_markdown_marks() {
        assert_eq!(
            first_line("\n\n## READ **PASS** for `S1-4`\nmore"),
            "READ PASS for S1-4"
        );
        assert_eq!(first_line("> quoted"), "quoted");
        assert_eq!(first_line(""), "");
    }
}
