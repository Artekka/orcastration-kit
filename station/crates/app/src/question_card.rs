//! The question card: when an agent's terminal shows a question picker, the chat's
//! footer shows that question instead of the prompt box, and the human answers it here.
//!
//! - **Shown** from what the bridge read off the agent's screen (`Agent::question`): the
//!   question, every option with its description, and "Type something" when the picker offers
//!   it. In the preview layout only the focused option's preview is readable, with a note.
//! - **A set of several questions** is answered one tab at a time: the card shows the tab
//!   on the agent's screen; "Next" fills that tab and the terminal moves on; then the review
//!   screen's answers are shown and only "Submit answers" sends them. To stop, the human just
//!   leaves it: nothing is pressed until that click (never Cancel, Esc or tab keys).
//! - **Nothing is sent until Submit.** Picking, typing or changing agents writes nothing. Submit
//!   is on only when the answer is complete ([`answer_problem`]), the bridge is connected, the
//!   agent runs in tmux and no answer is in flight. The request needs a [`Submitted`], which only
//!   the Submit button makes (its fields are private to this module).
//! - **After Submit** the card says what happened: answered, refused (nothing was pressed) or
//!   uncertain (with what the terminal showed). No retries: the same question can't be submitted
//!   twice from here.

use std::collections::HashMap;

use egui::{Frame, Margin, RichText, Stroke, TextEdit, Ui};
use observatory_core::question::{
    Answer, AnswerResult, PREVIEW_LAYOUT_NOTE, Question, answer_problem,
};

use std::hash::{Hash, Hasher};

use crate::bridge::{Conn, LiveSource, Reply, Sent};
use crate::images::{Image, ImageCache, THUMB_MAX_H};
use crate::model::{Agent, Project, QuestionPicture, Target};
use crate::style::Palette;
use crate::view::{THUMBS_SHOWN, thumb_row};

/// Shown while an answer waits for the bridge.
pub const ANSWERING_NOTE: &str = "Answering in the agent's terminal…";
/// Shown after the log confirmed the answer.
pub const ANSWERED_NOTE: &str = "Answered.";
/// Shown when the connection ended before the bridge answered.
pub const LOST_NOTE: &str = "The bridge restarted before it answered; check the agent's terminal before doing anything else.";
/// Shown on every card of a set of several questions.
pub const SET_NOTE: &str = "Nothing is sent until you click Submit answers on the review. To stop, \
     just leave it: the agent's terminal keeps what is filled in.";
/// Shown after one tab of a set was filled in.
pub const TAB_DONE_NOTE: &str = "Filled in; the agent's terminal moved to the next question.";
/// The review screen's heading on the card.
pub const REVIEW_HEADING: &str = "The agent's screen shows these answers:";
/// Shown after an uncertain result.
pub const UNCERTAIN_NOTE: &str = "Not sure it was answered — check the agent's terminal.";
/// The "Type something" choice.
pub const OTHER_LABEL: &str = "Type something";

pub fn submit_label(agent: &Agent) -> String {
    format!("Submit answer to {}", agent.name)
}

/// A set's tab button.
pub fn next_label(agent: &Agent) -> String {
    format!("Next question for {}", agent.name)
}

/// A set's review button.
pub fn submit_all_label(agent: &Agent) -> String {
    format!("Submit answers to {}", agent.name)
}

/// (project, agent).
type Key2 = (String, String);

/// Proof that the human pressed Submit on this answer. Only [`card`]'s Submit button makes one.
#[derive(Debug)]
pub struct Submitted {
    session_id: String,
    answer: Answer,
}

impl Submitted {
    pub fn session_id(&self) -> &str {
        &self.session_id
    }
    pub fn answer(&self) -> &Answer {
        &self.answer
    }
}

/// The human's choices for one question (reset when the question changes).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Draft {
    pub fingerprint: String,
    pub picks: Vec<String>,
    pub other_on: bool,
    pub other: String,
}

impl Draft {
    pub fn answer(&self) -> Answer {
        Answer {
            fingerprint: self.fingerprint.clone(),
            picks: self.picks.clone(),
            other: self.other_on.then(|| self.other.clone()),
        }
    }
}

/// An outcome to show under the card (or in place of it, once the question is gone).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Note {
    pub text: String,
    /// What the agent's terminal showed (uncertain results).
    pub screen: Option<String>,
}

#[derive(Debug, Default)]
pub struct QuestionState {
    pub drafts: HashMap<Key2, Draft>,
    /// The answer waiting for the bridge.
    pub pending: Option<(Key2, Sent)>,
    pub notes: HashMap<Key2, Note>,
    /// Questions already submitted (by fingerprint): never submitted again.
    pub submitted: HashMap<Key2, String>,
}

impl QuestionState {
    /// Some thread holds typed "Other" text not sent yet: its question is still `asked` (by
    /// thread key and fingerprint) and was not submitted from here. A draft outlives its
    /// question (the card keeps it until the next one), so neither alone is enough.
    pub fn has_unsent(&self, asked: impl Fn(&(String, String), &str) -> bool) -> bool {
        self.drafts.iter().any(|(k, d)| {
            d.other_on
                && !d.other.trim().is_empty()
                && self.submitted.get(k) != Some(&d.fingerprint)
                && asked(k, &d.fingerprint)
        })
    }

    /// Take the pending answer's result, if it came.
    fn poll(&mut self, live: Option<&LiveSource>) {
        let Some((key, sent)) = self.pending.clone() else {
            return;
        };
        let reply = live.map_or(Reply::Lost, |l| l.answer_reply(sent));
        let note = match reply {
            Reply::Waiting => return,
            Reply::Answered(AnswerResult::Answered) => Note {
                text: ANSWERED_NOTE.into(),
                screen: None,
            },
            Reply::Answered(AnswerResult::TabDone) => Note {
                text: TAB_DONE_NOTE.into(),
                screen: None,
            },
            Reply::Answered(AnswerResult::Refused { reason }) => {
                // Nothing was pressed: the same question may be tried again.
                self.submitted.remove(&key);
                Note {
                    text: reason,
                    screen: None,
                }
            }
            Reply::Answered(AnswerResult::Uncertain { reason, screen }) => Note {
                text: format!("{UNCERTAIN_NOTE} ({reason})"),
                screen: Some(screen),
            },
            Reply::Lost => Note {
                text: LOST_NOTE.into(),
                screen: None,
            },
        };
        self.pending = None;
        self.notes.insert(key, note);
    }

    /// The Submit button's action: the ONLY place a [`Submitted`] is made.
    fn submit(&mut self, key: Key2, session_id: &str, answer: Answer, live: &LiveSource) {
        let fp = answer.fingerprint.clone();
        let proof = Submitted {
            session_id: session_id.to_owned(),
            answer,
        };
        match live.answer(&proof) {
            Ok(sent) => {
                self.notes.remove(&key);
                self.submitted.insert(key.clone(), fp);
                self.pending = Some((key, sent));
            }
            Err(why) => {
                self.notes.insert(
                    key,
                    Note {
                        text: why,
                        screen: None,
                    },
                );
            }
        }
    }
}

/// Why Submit is off for `agent`'s question `q` with answer `a`, or the session to send to.
pub fn submit_state(
    conn: Option<&Conn>,
    agent: &Agent,
    q: &Question,
    a: &Answer,
    in_flight: bool,
    already: bool,
) -> Result<String, String> {
    if conn != Some(&Conn::Live) {
        return Err("Not connected to the bridge.".into());
    }
    let Target::Tmux { session_id } = &agent.target else {
        return Err(format!(
            "{} isn't running in tmux, so it can't be answered from here.",
            agent.name
        ));
    };
    if in_flight {
        return Err(ANSWERING_NOTE.into());
    }
    if already {
        return Err("Already submitted; check the agent's terminal.".into());
    }
    if let Some(p) = answer_problem(q, a) {
        return Err(p);
    }
    Ok(session_id.clone())
}

/// Tallest the card's picture row grows when expanded ("+N more"): it scrolls past this. About
/// one and a half rows of thumbnails. Less when the footer has less room (see [`card`]).
pub const PICTURES_MAX_H: f32 = (THUMB_MAX_H as f32 + 8.0) * 1.5;
/// Less room than this: the row is not drawn at all (a sliver of thumbnails helps nobody).
const PICTURES_MIN_ROOM: f32 = 24.0;
/// Room the footer keeps free besides the card when the picture row is sized.
const PICTURES_SLACK: f32 = 8.0;

/// The card in the chat's footer. True when it took the footer (the prompt box is not shown).
/// `footer_max`: the most height the footer may take (the picture row gets what the rest of the
/// card leaves of it).
#[allow(clippy::too_many_arguments)]
pub fn card(
    ui: &mut Ui,
    project: &Project,
    agent: &Agent,
    st: &mut QuestionState,
    live: Option<&LiveSource>,
    footer_max: f32,
    imgs: &mut ImageCache,
    pal: Palette,
) -> bool {
    st.poll(live);
    let key: Key2 = (project.name.clone(), agent.name.clone());
    let Some(q) = agent.question.as_ref() else {
        // The question is gone: its outcome stays above the prompt box.
        if let Some(n) = st.notes.get(&key) {
            note_view(ui, n, pal);
        }
        return false;
    };
    let mut draft = st.drafts.remove(&key).unwrap_or_default();
    if draft.fingerprint != q.fingerprint {
        draft = Draft {
            fingerprint: q.fingerprint.clone(),
            ..Draft::default()
        };
    }
    let pending_here = st.pending.as_ref().is_some_and(|(k, _)| *k == key);
    // The picture row gets the height the footer has left once the rest of the card (and its
    // note) is drawn, measured on the previous frame; so choices and Submit stay on screen.
    let mut h = std::collections::hash_map::DefaultHasher::new();
    (&key, &q.fingerprint).hash(&mut h);
    // One "+N more" state per agent and question: a new question starts collapsed.
    let salt = (usize::MAX, h.finish() as usize, 0);
    let rest_id = ui.scope_id().with(("question-card-rest", salt));
    let footer_top = ui.cursor().top();
    // The footer's own height follows its content; the room is what the window gives it.
    let avail = footer_max;
    let rest = ui.data(|d| d.get_temp::<f32>(rest_id));
    if rest.is_none() && !agent.question_pictures.is_empty() {
        ui.ctx().request_repaint(); // measured on this frame, used from the next
    }
    let room = rest
        .map_or(0.0, |r| (avail - r - PICTURES_SLACK).max(0.0))
        .min(PICTURES_MAX_H);
    let mut row_h = 0.0;
    let mut clicked = false;
    ui.add_space(6.0);
    Frame::new()
        .fill(pal.card)
        .stroke(Stroke::new(1.0, pal.link.gamma_multiply(0.8)))
        .corner_radius(12.0)
        .inner_margin(Margin::symmetric(14, 10))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.label(
                RichText::new(format!("{} is asking", agent.name))
                    .size(12.0)
                    .color(pal.weak),
            );
            if q.is_set() {
                ui.label(
                    RichText::new(format!("Questions: {}", tab_list(q)))
                        .size(12.0)
                        .color(pal.weak),
                );
            }
            if let Some(entries) = &q.review {
                row_h = pictures(ui, &agent.question_pictures, salt, room, imgs, pal);
                review_view(ui, entries, pal);
            } else {
                ui.label(RichText::new(&q.text).strong());
                row_h = pictures(ui, &agent.question_pictures, salt, room, imgs, pal);
                ui.add_space(4.0);
                ui.add_enabled_ui(!pending_here, |ui| options(ui, q, &mut draft, pal));
            }
            if q.preview_layout {
                if let Some((label, text)) = &q.preview {
                    ui.label(
                        RichText::new(format!("Preview of {label}:"))
                            .size(12.0)
                            .color(pal.weak),
                    );
                    ui.label(RichText::new(text).monospace());
                }
                ui.label(
                    RichText::new(PREVIEW_LAYOUT_NOTE)
                        .size(12.0)
                        .color(pal.weak),
                );
            }
            if q.is_set() {
                ui.label(RichText::new(SET_NOTE).size(12.0).color(pal.weak));
            }
            ui.add_space(4.0);
            let answer = draft.answer();
            let already = st.submitted.get(&key) == Some(&q.fingerprint);
            let state = submit_state(
                live.map(LiveSource::conn).as_ref(),
                agent,
                q,
                &answer,
                st.pending.is_some(),
                already,
            );
            let (text, label) = if q.is_review() {
                ("Submit answers", submit_all_label(agent))
            } else if q.is_set() {
                ("Next", next_label(agent))
            } else {
                ("Submit", submit_label(agent))
            };
            ui.horizontal(|ui| {
                let b = ui.add_enabled(state.is_ok(), egui::Button::new(text));
                b.widget_info(|| {
                    egui::WidgetInfo::labeled(egui::Role::Button, state.is_ok(), label.clone())
                });
                clicked = b.clicked();
                let hint = if pending_here {
                    Some(ANSWERING_NOTE.to_owned())
                } else {
                    state.as_ref().err().cloned()
                };
                if let Some(h) = hint {
                    ui.label(RichText::new(h).size(12.0).color(pal.weak));
                }
            });
            if clicked && let (Ok(session_id), Some(live)) = (&state, live) {
                st.submit(key.clone(), session_id, answer, live);
            }
        });
    st.drafts.insert(key.clone(), draft);
    if let Some(n) = st.notes.get(&key) {
        note_view(ui, n, pal);
    }
    let used = ui.cursor().top() - footer_top;
    ui.data_mut(|d| d.insert_temp(rest_id, used - row_h));
    true
}

/// The pictures the question is about, above the choices: the collapsed row of
/// [`observatory_core::question_pictures::visible`], "+N more" for the rest; a click opens the
/// viewer. Nothing at all (not even space) when there are none. The row scrolls within `room`
/// (the height the card has left for it). Returns the height it took.
fn pictures(
    ui: &mut Ui,
    pics: &[QuestionPicture],
    salt: (usize, usize, usize),
    room: f32,
    imgs: &mut ImageCache,
    pal: Palette,
) -> f32 {
    if pics.is_empty() {
        return 0.0;
    }
    let top = ui.cursor().top();
    let images: Vec<Image> = pics.iter().map(|p| p.image.clone()).collect();
    let folder: Vec<Option<usize>> = pics.iter().map(|p| p.folder).collect();
    if room < PICTURES_MIN_ROOM {
        return 0.0; // no room this frame: the choices and Submit come first
    }
    ui.add_space(4.0);
    egui::ScrollArea::vertical()
        .id_salt(("question-pictures", salt))
        .max_height(room)
        // Never taller than the room (its own minimum is 64 px).
        .min_scrolled_height(room)
        .auto_shrink([false, true])
        .show(ui, |ui| {
            thumb_row(ui, &images, false, salt, Some(&folder), imgs, pal)
        });
    ui.cursor().top() - top
}

// The card keeps the same number of pictures as the rule says it shows.
const _: () = assert!(THUMBS_SHOWN == observatory_core::question_pictures::SHOWN);

/// The set's tabs, answered ones ticked (`✓ Pet · Snacks · Time`).
fn tab_list(q: &Question) -> String {
    q.tabs
        .iter()
        .enumerate()
        .map(|(i, t)| {
            if q.tabs_answered.get(i) == Some(&true) {
                format!("✓ {t}")
            } else {
                t.clone()
            }
        })
        .collect::<Vec<_>>()
        .join(" · ")
}

/// A set's review screen: each question and the answer the agent's screen shows for it.
fn review_view(ui: &mut Ui, entries: &[(String, String)], pal: Palette) {
    ui.label(RichText::new(REVIEW_HEADING).strong());
    // Keyed by position: two entries may read the same (the Ask shape shows only tab headers).
    for (i, (question, answer)) in entries.iter().enumerate() {
        ui.label(RichText::new(question).size(12.0).color(pal.weak));
        ui.indent(("review", i), |ui| ui.label(format!("→ {answer}")));
    }
    // A warning on the screen shows as the reason "Submit answers" is off.
}

/// The option rows: radio buttons (one answer) or checkboxes, then "Type something".
fn options(ui: &mut Ui, q: &Question, d: &mut Draft, pal: Palette) {
    for o in &q.options {
        let on = d.picks.contains(&o.label);
        let changed = if q.multi_select {
            let mut v = on;
            ui.checkbox(&mut v, &o.label).changed()
        } else {
            ui.radio(on, &o.label).clicked()
        };
        if changed {
            if q.multi_select {
                if on {
                    d.picks.retain(|p| p != &o.label);
                } else {
                    d.picks.push(o.label.clone());
                }
            } else {
                d.picks = vec![o.label.clone()];
                d.other_on = false;
            }
        }
        if let Some(desc) = &o.description {
            ui.indent(("desc", &o.label), |ui| {
                ui.label(RichText::new(desc).size(12.0).color(pal.weak));
            });
        }
    }
    if q.other {
        let changed = if q.multi_select {
            ui.checkbox(&mut d.other_on, OTHER_LABEL).changed()
        } else {
            ui.radio(d.other_on, OTHER_LABEL).clicked()
        };
        if changed && !q.multi_select {
            d.other_on = true;
            d.picks.clear();
        }
        if d.other_on {
            ui.indent("other", |ui| {
                ui.add(
                    TextEdit::multiline(&mut d.other)
                        .desired_rows(1)
                        .desired_width(f32::INFINITY)
                        .hint_text("Your answer…"),
                );
            });
        }
    }
}

fn note_view(ui: &mut Ui, n: &Note, pal: Palette) {
    ui.add_space(4.0);
    ui.label(RichText::new(&n.text).size(12.0).color(pal.weak));
    if let Some(s) = &n.screen {
        ui.label(RichText::new(s).monospace().size(11.0).color(pal.weak));
    }
}
