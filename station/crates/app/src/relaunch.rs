//! Relaunch a gone agent: a button under the header of an agent shown as gone, a
//! confirm box, then ONE `relaunch` request to the bridge, which checks everything again and
//! opens one tmux window running `claude --resume <its conversation>` under its own name, model
//! and permission mode ([`observatory_core::relaunch`]).
//!
//! - **Shown** only for a gone agent from the live bridge ([`Offer`]): enabled when its newest
//!   session has a relaunch record with a tmux session; otherwise disabled with the reason (never
//!   seen live, not in tmux). Nothing for running agents or the demo.
//! - **Click** checks, from what the window shows: the bridge is connected, nothing is in flight,
//!   and NO agent of that name is running in any project. Then the confirm box opens: agent,
//!   project, model, tmux session, folder and the exact command.
//! - **Confirm** checks the same again and only then sends the request. Cancel, Esc or a click
//!   outside closes the box and sends nothing.
//! - The request needs a [`Confirmed`], which only the confirm button makes (its field is private
//!   to this module), so no other path can send a relaunch.
//! - **After a Launched answer** the button stays off for that agent until it shows as running,
//!   or [`RELAUNCH_HOLD_SECS`] pass (then it is on again, with a note): the new `claude` takes a
//!   while to start, and until it does nothing shows it running.
//! - Never automatic: no relaunch on startup, reconnect, gone frames, or a refused answer.

use std::collections::HashMap;

use egui::{Label, RichText, Ui};
use observatory_core::relaunch::{RELAUNCH_HOLD_SECS, Record};
use observatory_core::wire::RelaunchResult;
use observatory_core::{Liveness, Thread};

use crate::bridge::{Conn, LiveSource, Reply, Sent};
use crate::model::{Agent, Project, Status, ViewModel};
use crate::style::Palette;

/// Shown while a relaunch waits for the bridge's answer.
pub const RELAUNCHING_NOTE: &str = "Relaunching…";
/// Shown when the connection a relaunch went to ended before it answered.
pub const LOST_NOTE: &str =
    "The bridge restarted before it answered; check the tmux session before trying again.";

/// (project, agent).
type Key2 = (String, String);

/// What the header offers for an agent.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum Offer {
    /// Nothing (running, or no live bridge data).
    #[default]
    Hidden,
    /// Gone, but it can't be relaunched: the reason, shown with a disabled button.
    Off(String),
    /// Gone, with a usable record.
    Ready(Record),
}

/// The offer for a thread: from its newest session's record, only when every session is gone.
pub fn offer_of(t: &Thread, name: &str) -> Offer {
    if t.sessions.is_empty()
        || t.sessions
            .iter()
            .any(|s| s.status.liveness != Liveness::Gone)
    {
        return Offer::Hidden;
    }
    match t
        .latest()
        .and_then(|s| s.status.relaunch.as_deref().cloned())
    {
        None => Offer::Off(format!(
            "Observatory never saw {name} running, so it has nothing to relaunch it from."
        )),
        Some(r) if r.problem().is_some() => Offer::Off(format!(
            "{name}'s relaunch record can't be used: {}.",
            r.problem().unwrap_or_default()
        )),
        Some(r) if r.tmux_session.is_none() => Offer::Off(format!(
            "{name} wasn't running in tmux, so it can't be relaunched from here."
        )),
        Some(r) => Offer::Ready(r),
    }
}

/// Proof that the human confirmed this relaunch in the box. Only [`RelaunchState`]'s confirm
/// button makes one (the field is private to this module).
#[derive(Debug)]
pub struct Confirmed {
    session_id: String,
}

impl Confirmed {
    pub fn session_id(&self) -> &str {
        &self.session_id
    }
}

/// The open confirm box.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Ask {
    pub key: Key2,
    pub record: Record,
}

#[derive(Debug, Default)]
pub struct RelaunchState {
    /// The confirm box, while open.
    pub asking: Option<Ask>,
    /// The relaunch waiting for its answer.
    pub pending: Option<(Key2, Sent)>,
    /// The last outcome per agent.
    pub notes: HashMap<Key2, String>,
    /// Agents launched and not yet seen running: when the Launched answer came (app clock).
    pub starting: HashMap<Key2, i64>,
}

/// Why `name` may not be relaunched now, from what the window shows: an agent of that name that
/// is not gone, in any project.
pub fn running_twin(vm: &ViewModel, name: &str) -> Option<String> {
    vm.projects.iter().find_map(|p| {
        p.agents
            .iter()
            .find(|a| a.name == name && a.status != Status::Gone)
            .map(|_| {
                format!(
                    "An agent named {name} is running in {}. Two agents of one name are never \
                     started.",
                    p.name
                )
            })
    })
}

impl RelaunchState {
    /// Take the answer to the relaunch in flight, if it came.
    pub fn poll(&mut self, live: Option<&LiveSource>, now: i64) {
        let Some((key, sent)) = self.pending.clone() else {
            return;
        };
        let note = match live.map_or(Reply::Lost, |l| l.relaunch_reply(sent)) {
            Reply::Waiting => return,
            Reply::Answered(RelaunchResult::Launched { .. }) => {
                self.starting.insert(key.clone(), now);
                format!(
                    "Relaunched in a new tmux window named {}. It shows as running once it \
                     starts; Relaunch stays off until then.",
                    key.1
                )
            }
            Reply::Answered(RelaunchResult::Refused { reason }) => {
                format!("Not relaunched: {reason}")
            }
            Reply::Lost => LOST_NOTE.into(),
        };
        self.pending = None;
        self.notes.insert(key, note);
    }

    /// Forget launched agents that now show as running; after [`RELAUNCH_HOLD_SECS`] without
    /// that, turn Relaunch back on with a note.
    pub fn tick(&mut self, vm: &ViewModel, now: i64) {
        let mut timed_out = Vec::new();
        self.starting.retain(|key, since| {
            if running_twin(vm, &key.1).is_some() {
                return false;
            }
            if now.saturating_sub(*since) >= RELAUNCH_HOLD_SECS as i64 {
                timed_out.push(key.clone());
                return false;
            }
            true
        });
        for key in timed_out {
            let note = format!(
                "{} hasn't shown as running after {RELAUNCH_HOLD_SECS} seconds. Check its tmux \
                 window before relaunching again.",
                key.1
            );
            self.notes.insert(key, note);
        }
    }

    /// Once per frame, whatever is on screen: take the answer in flight, then end holds
    /// ([`Self::tick`]).
    pub fn update(
        &mut self,
        ctx: &egui::Context,
        live: Option<&LiveSource>,
        vm: &ViewModel,
        now: i64,
    ) {
        self.poll(live, now);
        self.tick(vm, now);
        if !self.starting.is_empty() {
            // The hold runs out by the clock alone: draw again to turn the button back on.
            ctx.request_repaint_after(std::time::Duration::from_secs(1));
        }
    }

    /// `name` was launched and hasn't shown as running yet.
    pub fn is_starting(&self, name: &str) -> bool {
        self.starting.keys().any(|(_, n)| n == name)
    }

    /// Why a relaunch can't start now, or `None`.
    fn blocked(&self, conn: Option<&Conn>, vm: &ViewModel, name: &str) -> Option<String> {
        if conn != Some(&Conn::Live) {
            return Some("Not connected to the bridge.".into());
        }
        if self.pending.is_some() {
            return Some("A relaunch is still waiting for its answer.".into());
        }
        if self.is_starting(name) {
            return Some(format!(
                "{name} was just relaunched and hasn't shown as running yet."
            ));
        }
        running_twin(vm, name)
    }

    /// The human clicked Relaunch: open the confirm box, or note why not.
    pub fn click(&mut self, conn: Option<&Conn>, vm: &ViewModel, project: &Project, agent: &Agent) {
        let key: Key2 = (project.name.clone(), agent.name.clone());
        let Offer::Ready(record) = &agent.relaunch else {
            return;
        };
        if let Some(why) = self.blocked(conn, vm, &agent.name) {
            self.notes.insert(key, format!("Not relaunched: {why}"));
            return;
        }
        self.notes.remove(&key);
        self.asking = Some(Ask {
            key,
            record: record.clone(),
        });
    }

    /// The human pressed Relaunch IN the confirm box: check again, then send the one request.
    fn confirm(&mut self, live: Option<&LiveSource>, vm: &ViewModel) {
        let Some(ask) = self.asking.take() else {
            return;
        };
        let conn = live.map(LiveSource::conn);
        if let Some(why) = self.blocked(conn.as_ref(), vm, &ask.record.name) {
            self.notes.insert(ask.key, format!("Not relaunched: {why}"));
            return;
        }
        let Some(live) = live else {
            return;
        };
        let proof = Confirmed {
            session_id: ask.record.session_id.clone(),
        };
        match live.relaunch(&proof) {
            Ok(sent) => {
                self.notes.insert(ask.key.clone(), RELAUNCHING_NOTE.into());
                self.pending = Some((ask.key, sent));
            }
            Err(e) => {
                self.notes.insert(ask.key, format!("Not relaunched: {e}"));
            }
        }
    }
}

/// The Relaunch row under the header (nothing unless the agent is gone with live data).
pub fn bar(
    ui: &mut Ui,
    project: &Project,
    agent: &Agent,
    st: &mut RelaunchState,
    live: Option<&LiveSource>,
    vm: &ViewModel,
    pal: Palette,
) {
    if agent.relaunch == Offer::Hidden {
        return;
    }
    let key: Key2 = (project.name.clone(), agent.name.clone());
    ui.horizontal(|ui| {
        let ready = matches!(agent.relaunch, Offer::Ready(_));
        let busy = st.pending.is_some() || st.is_starting(&agent.name);
        let label = format!("Relaunch {}", agent.name);
        let resp = ui.add_enabled(ready && !busy, egui::Button::new(label));
        if let Offer::Off(why) = &agent.relaunch {
            ui.add(Label::new(RichText::new(why).size(12.0).color(pal.weak)).wrap());
        }
        if resp.clicked() {
            let conn = live.map(LiveSource::conn);
            st.click(conn.as_ref(), vm, project, agent);
        }
    });
    if let Some(note) = st.notes.get(&key) {
        ui.add(Label::new(RichText::new(note).size(12.0).color(pal.weak)).wrap());
    }
    ui.add_space(4.0);
}

/// The confirm box text: (line label, value), in order.
pub fn confirm_lines(ask: &Ask) -> Vec<(&'static str, String)> {
    let r = &ask.record;
    vec![
        ("Agent", r.name.clone()),
        ("Project", ask.key.0.clone()),
        (
            "Model",
            r.model
                .clone()
                .unwrap_or_else(|| "(as Claude Code picks)".into()),
        ),
        (
            "Permission mode",
            r.permission_mode
                .clone()
                .unwrap_or_else(|| "(default)".into()),
        ),
        (
            "tmux session",
            format!(
                "{} — a new window \"{}\", in the background",
                r.tmux_session.as_deref().unwrap_or("?"),
                r.name
            ),
        ),
        ("Folder", r.cwd.clone()),
    ]
    .into_iter()
    .chain(r.remote_control.clone().map(|n| ("Remote control", n)))
    .collect()
}

/// The confirm box, over the window, while a relaunch waits for the human's yes.
pub fn confirm_box(
    ctx: &egui::Context,
    st: &mut RelaunchState,
    live: Option<&LiveSource>,
    vm: &ViewModel,
    pal: Palette,
) {
    let Some(ask) = st.asking.clone() else {
        return;
    };
    let mut yes = false;
    let mut no = false;
    let resp = egui::Modal::new(egui::Id::unique("relaunch-confirm")).show(ctx, |ui| {
        ui.set_max_width(560.0);
        ui.label(
            RichText::new(format!("Relaunch {}?", ask.record.name))
                .size(16.0)
                .strong(),
        );
        ui.label(
            RichText::new("Reopens its old conversation under its own name and model.")
                .color(pal.weak),
        );
        ui.add_space(6.0);
        egui::Grid::new("relaunch-lines")
            .num_columns(2)
            .show(ui, |ui| {
                for (k, v) in confirm_lines(&ask) {
                    ui.label(RichText::new(k).color(pal.weak));
                    ui.add(Label::new(v).wrap());
                    ui.end_row();
                }
            });
        ui.add_space(6.0);
        ui.label(RichText::new("Command").color(pal.weak));
        ui.add(
            Label::new(
                RichText::new(ask.record.command_line())
                    .monospace()
                    .size(12.0),
            )
            .wrap(),
        );
        ui.add_space(8.0);
        ui.horizontal(|ui| {
            if ui.button("Relaunch").clicked() {
                yes = true;
            }
            if ui.button("Cancel").clicked() {
                no = true;
            }
        });
    });
    if yes {
        st.confirm(live, vm);
    } else if no || resp.should_close() {
        st.asking = None;
    }
}
