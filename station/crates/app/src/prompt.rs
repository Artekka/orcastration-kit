//! The prompt box under the chat: the human types to the selected agent.
//!
//! - Enter sends, Shift+Enter is a new line; the button says "Send to <Agent>".
//! - Disabled, with a one-line reason, when there is nothing safe to send to: the demo, no
//!   bridge connection, no live session, not in tmux ([`availability`]).
//! - A send goes out ONLY from the human's Enter or click, at most one per frame and none while
//!   an earlier one waits for its answer. Nothing sends on startup, reconnect, replay or focus.
//! - The draft clears only on "sent"; "refused" keeps it and shows the reason; "uncertain"
//!   (something changed after the paste began) keeps it and says to check the agent first. A busy agent
//!   shows "working — your message will be queued" before sending.
//!
//! - **Images**: Ctrl+V of an image (a screenshot on the Windows clipboard) while the box has
//!   focus adds it to the draft as a PNG, read at that moment (a later clipboard change does not
//!   matter). Each shows as a thumbnail with a × to remove it before sending. At most
//!   [`IMAGE_MAX_COUNT`], each at most [`IMAGE_MAX_BYTES`] as PNG; past that the paste is refused
//!   with a note and nothing is added. Text paste is unchanged. Images go ONLY with a Send, under
//!   the same checks as text; "sent" clears them with the text, anything else keeps them.
//!
//! Drafts live in memory only (per project + agent), so an app restart starts empty.

use std::collections::HashMap;
use std::sync::Arc;

use egui::{
    Event, Frame, Key, KeyboardShortcut, Margin, Modifiers, RichText, Stroke, TextEdit, Ui,
};
use observatory_core::wire::{IMAGE_MAX_BYTES, IMAGE_MAX_COUNT, SendResult, send_problem};

use crate::bridge::{Conn, LiveSource, Reply, Sent};
use crate::model::{Agent, Project, Status, Target};
use crate::style::{Palette, icons};

/// Why the box is off with no bridge at all (the demo, fixed test models).
pub const DEMO_NOTE: &str = "Demo data: typing is off.";
/// Shown under the box while the agent is mid-turn.
pub const BUSY_NOTE: &str = "working — your message will be queued";
/// Shown while a send waits for the bridge's answer.
pub const SENDING_NOTE: &str = "Sending…";
/// Shown when the text may already sit, unsent, in the agent's input box.
pub const UNCERTAIN_NOTE: &str =
    "Uncertain: the text may be in the agent's box. Check it before sending again.";
/// Shown when the connection a send went to ended before it answered.
pub const LOST_NOTE: &str =
    "The bridge restarted before it answered; check the agent before sending again.";

/// (project, agent): whose draft.
type Key2 = (String, String);

/// Height of a pending image's thumbnail in the box.
const THUMB_H: f32 = 56.0;

/// One image waiting in a draft: its PNG bytes and, once drawn, its thumbnail texture.
#[derive(Clone)]
pub struct Pending {
    pub png: Arc<Vec<u8>>,
    pub size: [usize; 2],
    tex: Option<egui::TextureHandle>,
}

impl std::fmt::Debug for Pending {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "Pending({}x{}, {} bytes)",
            self.size[0],
            self.size[1],
            self.png.len()
        )
    }
}

/// `img` as PNG bytes.
pub fn encode_png(img: &egui::ColorImage) -> Result<Vec<u8>, String> {
    let [w, h] = img.size;
    let rgba: Vec<u8> = img
        .pixels
        .iter()
        .flat_map(|c| c.to_srgba_unmultiplied())
        .collect();
    let mut out = Vec::new();
    image::write_buffer_with_format(
        &mut std::io::Cursor::new(&mut out),
        &rgba,
        w as u32,
        h as u32,
        image::ExtendedColorType::Rgba8,
        image::ImageFormat::Png,
    )
    .map_err(|e| format!("The image could not be prepared: {e}"))?;
    Ok(out)
}

/// What the box remembers between frames.
#[derive(Debug, Default)]
pub struct PromptState {
    drafts: HashMap<Key2, String>,
    /// Images waiting in each draft, in paste order.
    images: HashMap<Key2, Vec<Pending>>,
    /// The one send waiting for its answer.
    pending: Option<(Key2, Sent)>,
    /// Last outcome to show under a box (a refusal or a lost answer).
    notes: HashMap<Key2, String>,
    /// Sends written so far (tests pin "at most one").
    pub sends: u64,
    /// The note drawn last frame: a different one changes the footer's height.
    shown: Option<String>,
}

impl PromptState {
    pub fn draft(&self, project: &str, agent: &str) -> &str {
        self.drafts
            .get(&(project.to_owned(), agent.to_owned()))
            .map_or("", String::as_str)
    }

    /// Some thread holds a message not sent yet: text, or a pasted image.
    pub fn has_unsent(&self) -> bool {
        self.drafts.values().any(|d| !d.trim().is_empty())
            || self.images.values().any(|v| !v.is_empty())
    }

    pub fn set_draft(&mut self, project: &str, agent: &str, text: &str) {
        self.drafts
            .insert((project.to_owned(), agent.to_owned()), text.to_owned());
    }

    /// The images waiting in a draft.
    pub fn images(&self, project: &str, agent: &str) -> &[Pending] {
        self.images
            .get(&(project.to_owned(), agent.to_owned()))
            .map_or(&[], Vec::as_slice)
    }

    /// Add a pasted image to a draft, or say why not (nothing is added then).
    pub fn add_image(
        &mut self,
        project: &str,
        agent: &str,
        img: &egui::ColorImage,
    ) -> Result<(), String> {
        let key = (project.to_owned(), agent.to_owned());
        let have = self.images.get(&key).map_or(0, Vec::len);
        if have >= IMAGE_MAX_COUNT {
            return Err(format!("At most {IMAGE_MAX_COUNT} images per message."));
        }
        let png = encode_png(img)?;
        if png.len() > IMAGE_MAX_BYTES {
            return Err(format!(
                "That image is too large ({:.1} MB as PNG; at most {} MB).",
                png.len() as f64 / (1024.0 * 1024.0),
                IMAGE_MAX_BYTES / (1024 * 1024)
            ));
        }
        self.images.entry(key).or_default().push(Pending {
            png: Arc::new(png),
            size: img.size,
            tex: None,
        });
        Ok(())
    }

    /// Remove image `i` from a draft (the × on its thumbnail).
    pub fn remove_image(&mut self, project: &str, agent: &str, i: usize) {
        if let Some(v) = self.images.get_mut(&(project.to_owned(), agent.to_owned()))
            && i < v.len()
        {
            v.remove(i);
        }
    }

    pub fn note(&self, project: &str, agent: &str) -> Option<&str> {
        self.notes
            .get(&(project.to_owned(), agent.to_owned()))
            .map(String::as_str)
    }

    pub fn is_pending(&self) -> bool {
        self.pending.is_some()
    }

    /// Take the pending send's answer, if it came.
    fn poll(&mut self, live: Option<&LiveSource>) {
        let Some((key, sent)) = self.pending.clone() else {
            return;
        };
        let reply = live.map_or(Reply::Lost, |l| l.reply(sent));
        match reply {
            Reply::Waiting => {}
            Reply::Answered(SendResult::Sent) => {
                self.pending = None;
                self.drafts.remove(&key);
                self.images.remove(&key);
                self.notes.remove(&key);
            }
            Reply::Answered(SendResult::Refused { reason }) => {
                self.pending = None;
                self.notes.insert(key, reason);
            }
            Reply::Answered(SendResult::Uncertain { reason }) => {
                self.pending = None;
                self.notes
                    .insert(key, format!("{UNCERTAIN_NOTE} ({reason})"));
            }
            Reply::Lost => {
                self.pending = None;
                self.notes.insert(key, LOST_NOTE.into());
            }
        }
    }
}

/// The live session to send to, or why the box is off.
pub fn availability(conn: Option<&Conn>, agent: &Agent) -> Result<String, String> {
    let Some(conn) = conn else {
        return Err(DEMO_NOTE.into());
    };
    if *conn != Conn::Live {
        return Err("Not connected to the bridge.".into());
    }
    match (&agent.target, agent.status) {
        (_, Status::Gone) | (Target::NoLiveSession, _) => {
            Err(format!("{} has no live session.", agent.name))
        }
        (_, Status::NeedsYou) => Err(format!(
            "{} is waiting for you in its terminal. Answer it there; typing here would answer it.",
            agent.name
        )),
        (Target::NotInTmux, _) => Err(format!(
            "{} isn't running in tmux, so it can't be typed to from here.",
            agent.name
        )),
        (Target::Tmux { session_id }, _) => Ok(session_id.clone()),
    }
}

pub fn send_label(agent: &Agent) -> String {
    format!("Send to {}", agent.name)
}

/// The round Send button (an up arrow); its accessible name is [`send_label`]. True if clicked.
fn send_button(ui: &mut Ui, agent: &Agent, enabled: bool, pal: Palette) -> bool {
    let size = egui::vec2(32.0, 32.0);
    let sense = if enabled {
        egui::Sense::click()
    } else {
        egui::Sense::hover()
    };
    let (rect, resp) = ui.allocate_exact_size(size, sense);
    let label = send_label(agent);
    resp.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, enabled, label.clone()));
    let (fill, fg) = match (enabled, resp.hovered()) {
        (true, true) => (pal.link, pal.card),
        (true, false) => (pal.link.gamma_multiply(0.85), pal.card),
        (false, _) => (pal.card_stroke, pal.weak),
    };
    ui.painter().circle_filled(rect.center(), 15.0, fill);
    ui.painter().text(
        rect.center(),
        egui::Align2::CENTER_CENTER,
        icons::ARROW_UP,
        crate::style::icon_font(16.0),
        fg,
    );
    let resp = resp.on_hover_text(label);
    enabled && resp.clicked()
}

/// Remove plain Enter presses (no modifiers at all) from this frame's input; true if any.
/// Shift+Enter stays for the text box, which inserts the new line.
fn take_plain_enter(ui: &Ui) -> bool {
    ui.input_mut(|i| {
        let before = i.events.len();
        i.events.retain(|e| {
            !matches!(
                e,
                Event::Key {
                    key: Key::Enter,
                    pressed: true,
                    modifiers,
                    ..
                } if modifiers.is_none()
            )
        });
        i.events.len() != before
    })
}

/// Take this frame's image pastes out of the input (text pastes stay for the text box).
fn take_image_pastes(ui: &Ui) -> Vec<Arc<egui::ColorImage>> {
    ui.input_mut(|i| {
        let mut got = Vec::new();
        i.events.retain(|e| match e {
            Event::PasteImage(img) => {
                got.push(img.clone());
                false
            }
            _ => true,
        });
        got
    })
}

/// "1 image · 340 KB" for the box.
pub fn images_label(imgs: &[Pending]) -> String {
    let bytes: usize = imgs.iter().map(|p| p.png.len()).sum();
    let n = imgs.len();
    let size = if bytes >= 1024 * 1024 {
        format!("{:.1} MB", bytes as f64 / (1024.0 * 1024.0))
    } else {
        format!("{} KB", bytes.div_ceil(1024))
    };
    format!("{n} image{} · {size}", if n == 1 { "" } else { "s" })
}

/// The box, its button and its one-line note.
pub fn prompt_box(
    ui: &mut Ui,
    project: &Project,
    agent: &Agent,
    st: &mut PromptState,
    live: Option<&LiveSource>,
    pal: Palette,
) {
    st.poll(live);
    let key: Key2 = (project.name.clone(), agent.name.clone());
    let avail = availability(live.map(LiveSource::conn).as_ref(), agent);
    let pending_here = st.pending.as_ref().is_some_and(|(k, _)| *k == key);
    let can_send = avail.is_ok() && st.pending.is_none();
    let edit_id = egui::Id::unique(("prompt", &key));
    // Enter is taken BEFORE the text box runs, and only while it has focus.
    let focused = ui.memory(|m| m.has_focus(edit_id));
    let enter = can_send && focused && take_plain_enter(ui);
    // Image pastes too, and only into an enabled box with focus (like typing).
    if focused && avail.is_ok() && !pending_here {
        for img in take_image_pastes(ui) {
            match st.add_image(&key.0, &key.1, &img) {
                Ok(()) => {
                    st.notes.remove(&key);
                }
                Err(why) => {
                    st.notes.insert(key.clone(), why);
                }
            }
        }
    }

    ui.add_space(6.0);
    let mut clicked = false;
    let theme = ui.ctx().theme();
    let stroke = if focused {
        pal.link.gamma_multiply(0.8)
    } else {
        pal.card_stroke
    };
    Frame::new()
        .fill(pal.card)
        .stroke(Stroke::new(1.0, stroke))
        .corner_radius(12.0)
        .inner_margin(Margin {
            left: 14,
            right: 10,
            top: 10,
            bottom: 8,
        })
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            let mut remove = None;
            if let Some(imgs) = st.images.get_mut(&key).filter(|v| !v.is_empty()) {
                ui.horizontal_wrapped(|ui| {
                    for (i, p) in imgs.iter_mut().enumerate() {
                        let tex = p.tex.get_or_insert_with(|| {
                            let img = crate::images::decode(&p.png, Some((256, 256)))
                                .unwrap_or_else(|_| egui::ColorImage::filled([1, 1], pal.weak));
                            ui.ctx().load_texture(
                                format!("prompt-image-{}-{i}-{}", key.1, p.png.len()),
                                img,
                                egui::TextureOptions::LINEAR,
                            )
                        });
                        let [w, h] = p.size;
                        let tw = (THUMB_H * w as f32 / h.max(1) as f32).clamp(16.0, THUMB_H * 3.0);
                        ui.add(
                            egui::Image::new((tex.id(), egui::vec2(tw, THUMB_H)))
                                .corner_radius(4.0),
                        );
                        let x = ui.add_enabled(!pending_here, egui::Button::new("×").small());
                        if x.clicked() {
                            remove = Some(i);
                        }
                        x.widget_info(|| {
                            egui::WidgetInfo::labeled(
                                egui::Role::Button,
                                !pending_here,
                                format!("Remove image {}", i + 1),
                            )
                        });
                    }
                    ui.label(RichText::new(images_label(imgs)).size(12.0).color(pal.weak));
                });
                ui.add_space(4.0);
            }
            if let Some(i) = remove {
                st.remove_image(&key.0, &key.1, i);
            }
            let draft = st.drafts.entry(key.clone()).or_default();
            ui.add_enabled_ui(avail.is_ok() && !pending_here, |ui| {
                ui.add(
                    TextEdit::multiline(draft)
                        .id(edit_id)
                        .frame(Frame::NONE)
                        .desired_rows(2)
                        .desired_width(f32::INFINITY)
                        .hint_text(format!(
                            "Message {}…   Enter sends · Shift+Enter for a new line",
                            agent.name
                        ))
                        .return_key(KeyboardShortcut::new(Modifiers::SHIFT, Key::Enter)),
                );
            });
            ui.add_space(4.0);
            // The inner bottom row: who it goes to, the note, and the round Send.
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 6.0;
                // The target agent, as a quiet chip: dot + name (cut with "…" past a third of
                // the row, so a long session title never pushes Send off the pane).
                let chip_max = (ui.available_width() / 3.0).max(40.0);
                Frame::new()
                    .fill(pal.code_bg)
                    .corner_radius(8.0)
                    .inner_margin(Margin::symmetric(8, 3))
                    .show(ui, |ui| {
                        ui.set_max_width(chip_max);
                        ui.spacing_mut().item_spacing.x = 6.0;
                        let (r, _) =
                            ui.allocate_exact_size(egui::vec2(8.0, 16.0), egui::Sense::hover());
                        ui.painter().circle_filled(
                            r.center(),
                            4.0,
                            crate::style::status_color(agent.status, theme),
                        );
                        ui.add(
                            egui::Label::new(RichText::new(&agent.name).size(13.0).color(pal.text))
                                .truncate(),
                        );
                    });
                let note = match &avail {
                    Err(why) => Some((why.clone(), pal.weak)),
                    Ok(_) if st.pending.is_some() => Some((SENDING_NOTE.into(), pal.weak)),
                    Ok(_) => match st.notes.get(&key) {
                        Some(n) => Some((n.clone(), pal.error)),
                        None => {
                            (agent.status == Status::Working).then(|| (BUSY_NOTE.into(), pal.weak))
                        }
                    },
                };
                let now_shown = note.as_ref().map(|(t, _)| t.clone());
                if now_shown != st.shown {
                    // The footer panel sizes itself from the previous frame; redo this frame's
                    // layout now, or a wrapped note stays clipped until the next repaint.
                    st.shown = now_shown;
                    ui.ctx().request_discard("prompt note changed");
                }
                // Room for the round Send button on the right; never more than the row has.
                // One line of note is centered on the chip's line (taller notes grow down).
                let w = (ui.available_width() - 44.0).max(0.0);
                let col =
                    egui::Layout::top_down(egui::Align::Min).with_main_align(egui::Align::Center);
                ui.allocate_ui_with_layout(egui::vec2(w, 24.0), col, |ui| {
                    ui.set_max_width(w);
                    if let Some((text, color)) = note {
                        // Wraps within its room; a plain label in a horizontal row never wraps
                        // and would push Send off the pane.
                        ui.add(
                            egui::Label::new(RichText::new(text).size(13.0).color(color)).wrap(),
                        );
                    }
                });
                let layout = egui::Layout::right_to_left(egui::Align::Center);
                ui.allocate_ui_with_layout(egui::vec2(ui.available_width(), 32.0), layout, |ui| {
                    clicked = send_button(ui, agent, can_send, pal);
                });
            });
        });
    ui.add_space(10.0);

    // One submit per frame at most, whatever arrived (a click and an Enter together count once).
    if !(enter || clicked) || !can_send {
        return;
    }
    let Ok(session_id) = avail else { return };
    let text = st.draft(&key.0, &key.1).to_owned();
    let pngs: Vec<Arc<Vec<u8>>> = st
        .images(&key.0, &key.1)
        .iter()
        .map(|p| p.png.clone())
        .collect();
    let refs: Vec<&[u8]> = pngs.iter().map(|p| p.as_slice()).collect();
    if let Some(why) = send_problem(&text, &refs) {
        st.notes.insert(key, why);
        return;
    }
    let Some(live) = live else { return };
    match live.send(&session_id, &text, &refs) {
        Ok(sent) => {
            st.sends += 1;
            st.notes.remove(&key);
            st.pending = Some((key, sent));
        }
        Err(why) => {
            st.notes.insert(key, why);
        }
    }
}
