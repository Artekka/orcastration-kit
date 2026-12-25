//! Sessions → threads. One thread per (project, agent name): every session of that agent in that
//! project (main checkout and worktree slugs alike, see [`crate::project`]) in time order, with a
//! [`ThreadEntry::Restart`] divider before each session after the first.
//!
//! A session without an `agent-name` record is its own thread, keyed by its session id. Sessions
//! whose slug no [`ProjectSpec`] matches are left out.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::project::{ProjectSpec, project_for_slug};
use crate::session::{ChatItem, Liveness, Session, Status};

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct ThreadKey {
    pub project: String,
    /// Agent name, or `session:<id>` for a session that never named itself.
    pub agent: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "entry", rename_all = "snake_case")]
pub enum ThreadEntry {
    /// Divider: "<agent> restarted · <time>".
    Restart {
        session_id: String,
        at_ms: Option<i64>,
    },
    Item(ChatItem),
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Thread {
    /// Least recently active session first, so the thread ends with the newest items.
    pub sessions: Vec<Session>,
}

impl Thread {
    /// The most recently active session (the last one; see [`build_threads`]).
    pub fn latest(&self) -> Option<&Session> {
        self.sessions.last()
    }

    /// The session that speaks for the thread: its newest session that is not gone, else (every
    /// session gone) its newest. An older session can still be live after a newer one of the same
    /// name exited; "not gone" matches the prompt target.
    pub fn current(&self) -> Option<&Session> {
        self.sessions
            .iter()
            .rev()
            .find(|s| s.status.liveness != Liveness::Gone)
            .or_else(|| self.latest())
    }

    /// Status of [`Thread::current`]: gone only when every session is gone.
    pub fn status(&self) -> Status {
        self.current().map(|s| s.status.clone()).unwrap_or_default()
    }

    pub fn last_activity_ms(&self) -> Option<i64> {
        self.sessions
            .iter()
            .filter_map(|s| s.meta.last_activity_ms)
            .max()
    }

    /// Put the sessions in thread order ([`session_order`]). The app's live view calls this too.
    pub fn sort_sessions(&mut self) {
        self.sessions.sort_by(session_order);
    }

    /// All items of all sessions in order, with a restart divider between sessions.
    pub fn entries(&self) -> Vec<ThreadEntry> {
        let mut out = Vec::new();
        for (i, s) in self.sessions.iter().enumerate() {
            if i > 0 {
                out.push(ThreadEntry::Restart {
                    session_id: s.meta.session_id.clone(),
                    at_ms: s.meta.first_activity_ms,
                });
            }
            out.extend(s.items.iter().cloned().map(ThreadEntry::Item));
        }
        out
    }
}

/// Thread order of two sessions of one thread: by last activity, so the session that wrote most
/// recently is last and its newest items end the thread, even when a short session started and
/// ended inside a long one. Ties break on first activity, then session id
/// (deterministic); a session with no timestamps sorts first. The ONE ordering rule:
/// [`Thread::sort_sessions`] and the bridge's liveness fallback (its `max_by` = the thread's
/// last session) both use it.
pub fn session_order(a: &Session, b: &Session) -> std::cmp::Ordering {
    (
        a.meta.last_activity_ms,
        a.meta.first_activity_ms,
        &a.meta.session_id,
    )
        .cmp(&(
            b.meta.last_activity_ms,
            b.meta.first_activity_ms,
            &b.meta.session_id,
        ))
}

fn key_for(s: &Session, project: &str) -> ThreadKey {
    ThreadKey {
        project: project.to_owned(),
        agent: s
            .meta
            .agent_name
            .clone()
            .unwrap_or_else(|| format!("session:{}", s.meta.session_id)),
    }
}

/// Group sessions into threads, each in [`Thread::sort_sessions`] order.
pub fn build_threads(
    sessions: impl IntoIterator<Item = Session>,
    projects: &[ProjectSpec],
) -> BTreeMap<ThreadKey, Thread> {
    let mut map: BTreeMap<ThreadKey, Thread> = BTreeMap::new();
    for s in sessions {
        let Some(p) = project_for_slug(&s.meta.slug, projects) else {
            continue;
        };
        map.entry(key_for(&s, &p.name))
            .or_default()
            .sessions
            .push(s);
    }
    for t in map.values_mut() {
        t.sort_sessions();
    }
    map
}
