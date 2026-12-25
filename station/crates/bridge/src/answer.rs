//! Answering an agent's question picker. See [`observatory_core::question`] for why
//! the screen is the only source and what "same question" means.
//!
//! **Reading** ([`Bridge::read_questions`], at each liveness check): for every followed session
//! whose live process is waiting on a question (`waitingFor` "input needed"), the pane is
//! resolved and its screen read (`capture-pane`, read-only). No key is ever pressed here.
//!
//! **Answering** ([`Bridge::answer`], only for a `Request::Answer`, i.e. the card's Submit):
//! 1. At Submit: the pane resolved again (the agent must still wait on a question), the screen
//!    read, and the question on it must be the card's (fingerprint) and take this answer.
//! 2. Before EVERY key: the same pane and process, the agent still waiting with the same
//!    registry stamp, and a fresh screen that is still that question AND plans the same next
//!    key. Any difference: stop, nothing more is sent.
//! 3. After every key: the next screen must show exactly the predicted change (cursor moved one
//!    row, mark flipped, typed text shown, review screen) within [`KEY_WAIT_POLLS`] reads.
//! 4. After the submitting key: the session log must show a new `AskUserQuestion` result, no
//!    error, for this same question ([`question::call_asks`]): `answered`; otherwise `uncertain` with the last screen. Never a retry.
//!
//! **Sets**: one request answers ONE tab and ends once the screen moved on to the next
//! tab or the review (`tab_done`, nothing submitted); the review screen is answered by its own
//! request (the card's "Submit answers"), whose only key is Enter on "Submit answers". A
//! registry entry without `statusUpdatedAt` is refused: a re-asked identical question couldn't
//! be told apart.

use std::collections::BTreeSet;
use std::io::Write;
use std::path::PathBuf;

use observatory_core::ItemKind;
use observatory_core::question::{
    self, Answer, AnswerResult, Expect, Question, Screen, Step, parse_screen,
};

use observatory_core::session::ToolCall;

use super::Bridge;
use crate::liveness::LiveProc;
use crate::tmux;

/// The tool whose picker is answered.
pub const ASK_TOOL: &str = "AskUserQuestion";
/// Screen reads after a key while waiting for its predicted change, each after
/// [`tmux::Terminal::settle`] (150 ms with real tmux: up to 3 s).
pub const KEY_WAIT_POLLS: usize = 20;
/// Log reads after the submitting key, waiting for the question's result (same pace).
pub const LOG_WAIT_POLLS: usize = 20;
/// Most steps one answer may take (a picker has a handful of rows).
pub const MAX_STEPS: usize = 64;

/// How an answer ended well.
enum Done {
    /// The submitting key went in and the log shows the result.
    Submitted,
    /// A set's tab is filled and the screen moved on; nothing submitted.
    Tab,
}

/// Why an answer stopped: before any key, or after one.
enum Stopped {
    Refused(String),
    Uncertain(String, String),
}

impl<W: Write> Bridge<W> {
    /// The question on screen for each waiting session among `procs` (session id → question).
    /// Read-only: panes are listed and screens captured, nothing is typed.
    pub(super) fn read_questions(
        &mut self,
        procs: &[LiveProc],
    ) -> std::collections::HashMap<String, Question> {
        let mut out = std::collections::HashMap::new();
        let followed: BTreeSet<String> = self
            .tails
            .values()
            .map(|t| t.session.meta.session_id.clone())
            .collect();
        let asking: Vec<String> = procs
            .iter()
            .filter(|p| p.is_asking())
            .filter_map(|p| p.session_id.clone())
            .filter(|id| followed.contains(id))
            .collect();
        if asking.is_empty() {
            return out;
        }
        let Ok(panes) = self.term.panes() else {
            return out;
        };
        for id in asking {
            let Ok((target, stamp)) = tmux::resolve_question(&id, procs, &panes, &*self.parent)
            else {
                continue;
            };
            let Ok(screen) = self.term.screen_styled(&target.pane) else {
                continue;
            };
            match parse_screen(&screen) {
                Some(Screen::Picker(p)) => {
                    out.insert(id, question::question_of(&p, stamp));
                }
                // A set's review is its own card ("Submit answers"); a single question's review
                // is only passed through inside one answer.
                Some(Screen::Review(r)) if r.tabs.len() > 1 => {
                    out.insert(id, question::question_of_review(&r, stamp));
                }
                _ => {}
            }
        }
        out
    }

    /// The pane and registry stamp for answering `session_id`, from data read NOW.
    fn resolve_question_now(
        &mut self,
        session_id: &str,
    ) -> Result<(tmux::Target, Option<u64>), String> {
        let procs = (self.scan)(&self.claude_dir)
            .ok_or("This machine gives no process data, so the agent can't be found.")?;
        let panes = self.term.panes()?;
        tmux::resolve_question(session_id, &procs, &panes, &*self.parent)
    }

    /// Answer the open question of `session_id` with `a` (module doc).
    pub(super) fn answer(&mut self, session_id: &str, a: Answer, id: u64) -> AnswerResult {
        match self.answer_steps(session_id, a, id) {
            Ok(Done::Submitted) => AnswerResult::Answered,
            Ok(Done::Tab) => AnswerResult::TabDone,
            Err(Stopped::Refused(reason)) => AnswerResult::Refused { reason },
            Err(Stopped::Uncertain(reason, screen)) => AnswerResult::Uncertain {
                reason,
                screen: question::picker_part(&screen),
            },
        }
    }

    fn answer_steps(&mut self, session_id: &str, mut a: Answer, id: u64) -> Result<Done, Stopped> {
        use Stopped::{Refused, Uncertain};
        // 1. At Submit.
        let (target, stamp) = self.resolve_question_now(session_id).map_err(Refused)?;
        if stamp.is_none() {
            return Err(Refused(
                "The agent's status has no timestamp, so a question asked again can't be told \
                 apart; answer in its terminal."
                    .into(),
            ));
        }
        let mut screen = self.term.screen_styled(&target.pane).map_err(Refused)?;
        let parsed = parse_screen(&screen);
        let (parsed, shown) = match parsed {
            Some(Screen::Picker(p)) => {
                let q = question::question_of(&p, stamp);
                (Screen::Picker(p), q)
            }
            Some(Screen::Review(r)) if r.tabs.len() > 1 => {
                let q = question::question_of_review(&r, stamp);
                (Screen::Review(r), q)
            }
            _ => {
                return Err(Refused(
                    "No question is showing in the agent's terminal (answered there already?)."
                        .into(),
                ));
            }
        };
        if !question::same_question(&parsed, &a.fingerprint, stamp) {
            return Err(Refused(
                "The question in the agent's terminal changed (answered there already?).".into(),
            ));
        }
        if let Some(why) = question::answer_problem(&shown, &a) {
            return Err(Refused(why));
        }
        // Picks in screen order (the review screen lists them so).
        if let Screen::Picker(p) = &parsed {
            let order = question::option_labels(p);
            a.picks
                .sort_by_key(|l| order.iter().position(|o| o == l).unwrap_or(usize::MAX));
        }
        let before: BTreeSet<String> = self
            .answered_calls(session_id)
            .into_iter()
            .map(|c| c.id)
            .collect();
        let asked = parsed.clone();
        let mut parsed = parsed;
        let mut sent = false;
        let mut pasted = false;
        let stop = |sent: bool, why: String, screen: &str| {
            if sent {
                Uncertain(why, screen.to_owned())
            } else {
                Refused(why)
            }
        };
        for _ in 0..MAX_STEPS {
            let step = question::plan(&parsed, &a, pasted);
            let expect = match &step {
                Step::Key(_, e) | Step::Paste(e) => e.clone(),
                Step::Done => break,
                Step::Stop(why) => return Err(stop(sent, why.clone(), &screen)),
            };
            // 2. Before this key: everything again, and the same plan from a fresh screen.
            let buffer = format!("observatory-{}-{id}-answer", std::process::id());
            if let Step::Paste(_) = step {
                let text = a.other.clone().unwrap_or_default();
                self.term
                    .load(&buffer, &text)
                    .map_err(|e| stop(sent, e, &screen))?;
            }
            if let Err(why) = self.recheck(session_id, &target, stamp, &a, pasted, &step) {
                if let Step::Paste(_) = step {
                    self.term.discard(&buffer);
                }
                return Err(stop(sent, why.0, why.1.as_deref().unwrap_or(&screen)));
            }
            let pressed = match step {
                Step::Key(k, _) => self.term.key(&target.pane, k),
                Step::Paste(_) => self.term.paste(&target.pane, &buffer),
                _ => unreachable!(),
            };
            if let Err(e) = pressed {
                // A failed key may still have reached the pane.
                return Err(Uncertain(e, screen));
            }
            sent = true;
            if let Step::Paste(_) = step {
                pasted = true;
            }
            if expect == Expect::Gone {
                // 4. The submitting key: the log decides.
                return self
                    .await_result(session_id, &before, &asked, &target)
                    .map(|()| Done::Submitted);
            }
            // 3. The predicted change, or stop.
            let mut seen = None;
            for _ in 0..KEY_WAIT_POLLS {
                std::thread::sleep(self.term.settle());
                screen = self
                    .term
                    .screen_styled(&target.pane)
                    .map_err(|e| Uncertain(e, screen.clone()))?;
                let now = parse_screen(&screen);
                if question::reached(now.as_ref(), &expect, &a) {
                    seen = now;
                    break;
                }
            }
            let Some(now) = seen else {
                return Err(Uncertain(
                    "The agent's screen didn't show the expected change, so nothing more was \
                     sent."
                        .into(),
                    screen,
                ));
            };
            if let Expect::Advanced { .. } = expect {
                // A set's tab is done: the next tab (or the review) is the next click's.
                return Ok(Done::Tab);
            }
            parsed = now;
        }
        Err(stop(
            sent,
            "Answering took more steps than any question needs; stopped.".into(),
            &screen,
        ))
    }

    /// Before a key (module doc, step 2). On failure: why, and the screen read (if any).
    fn recheck(
        &mut self,
        session_id: &str,
        target: &tmux::Target,
        stamp: Option<u64>,
        a: &Answer,
        pasted: bool,
        step: &Step,
    ) -> Result<(), (String, Option<String>)> {
        let (now, now_stamp) = self
            .resolve_question_now(session_id)
            .map_err(|e| (e, None))?;
        if now != *target {
            return Err((
                format!(
                    "The agent changed while answering (pane {} pid {} is now pane {} pid {}).",
                    target.pane, target.pid, now.pane, now.pid
                ),
                None,
            ));
        }
        if now_stamp != stamp {
            return Err((
                "The agent's question changed while answering (answered in the terminal?).".into(),
                None,
            ));
        }
        let screen = self
            .term
            .screen_styled(&target.pane)
            .map_err(|e| (e, None))?;
        let Some(s) = parse_screen(&screen) else {
            return Err((
                "The question left the agent's screen while answering (answered in the \
                 terminal?)."
                    .into(),
                Some(screen),
            ));
        };
        if !question::same_question(&s, &a.fingerprint, stamp) {
            return Err((
                "Another question is on the agent's screen now; stopped.".into(),
                Some(screen),
            ));
        }
        if question::plan(&s, a, pasted) != *step {
            return Err((
                "The agent's screen changed while answering (someone at the terminal?); \
                 stopped."
                    .into(),
                Some(screen),
            ));
        }
        Ok(())
    }

    /// After the submitting key: wait for the log to show that `asked` was answered. A declined
    /// question's result, or that of a call the tool refused, is an error: no answer.
    fn await_result(
        &mut self,
        session_id: &str,
        before: &BTreeSet<String>,
        asked: &Screen,
        target: &tmux::Target,
    ) -> Result<(), Stopped> {
        for _ in 0..LOG_WAIT_POLLS {
            std::thread::sleep(self.term.settle());
            if self.answered_calls(session_id).iter().any(|c| {
                !before.contains(&c.id)
                    && c.result.as_ref().is_some_and(|r| !r.is_error)
                    && question::call_asks(asked, &c.input, c.input_truncated)
            }) {
                return Ok(());
            }
        }
        let screen = self.term.screen_styled(&target.pane).unwrap_or_default();
        Err(Stopped::Uncertain(
            "The keys went in, but the agent's log doesn't show the answer.".into(),
            screen,
        ))
    }

    /// The `AskUserQuestion` calls with a result in `session_id`'s log, read to its end now
    /// (new lines also go out to the app as usual).
    fn answered_calls(&mut self, session_id: &str) -> Vec<ToolCall> {
        let path: Option<PathBuf> = self
            .tails
            .iter()
            .find(|(_, t)| t.session.meta.session_id == session_id)
            .map(|(p, _)| p.clone());
        let Some(path) = path else {
            return Vec::new();
        };
        if let Some(t) = self.tails.get_mut(&path)
            && let Ok(ch) = t.read_new()
        {
            self.mark(&path, ch, false);
        }
        self.tails[&path]
            .session
            .items
            .iter()
            .filter_map(|i| match &i.kind {
                ItemKind::ToolCall(c) if c.name == ASK_TOOL && c.result.is_some() => {
                    Some(c.clone())
                }
                _ => None,
            })
            .collect()
    }
}
