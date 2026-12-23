//! State and the update rule.
//!
//! **Startup:** `hello`, then one full `session` frame per discovered session (oldest first
//! activity first), each with its liveness already set in `status`.
//!
//! **Update rule** (what goes out when the logs change):
//! - New complete lines in a known session → one `patch` with the session's header (meta, status,
//!   stats, item count) and ONLY the items those lines appended or completed in place. Never the
//!   rest of the session, never other sessions of its thread.
//! - Updates to one session are coalesced: the first change starts a `coalesce_ms` window, and
//!   everything that arrives in it goes out as one frame.
//! - A new session file (or a known one that shrank, i.e. was rewritten) → one full `session` frame.
//! - Liveness re-check every `liveness_secs`: a session that became `Gone` → a `gone` frame (its
//!   held status is updated too, so its next patch says `gone`); one that became `Running` → a
//!   header-only `patch`.
//! - A partial last line sends nothing until its newline arrives.
//! - A session's `status.tmux` hint (its live process runs in tmux, per the registry) is set at
//!   each liveness check; a change goes out as a header-only `patch`. So is `status.background`
//!   (registry status `shell` on a `Running` session: a background command outlives the turn).
//!
//! **Requests**: each stdin line goes to [`Bridge::on_request_line`]. A `send` is resolved
//! and typed by [`crate::tmux`] and answered with one `send_result`; anything else is logged on
//! stderr and ignored. Nothing is ever typed except in answer to a `send` line. A send's images
//! are checked (base64, PNG, size, count) before anything else, saved by [`crate::paste_store`]
//! only after the pane is resolved, and removed again if the send is then refused.
//!
//! **Questions**: at each liveness check, a session waiting on a question picker
//! gets the question its screen shows in `status.question` (a change goes out as a header-only
//! patch). An `answer` request (the card's Submit) is answered with one `answer_result`; keys
//! are pressed only there ([`answer`]).

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use base64::Engine as _;

use observatory_core::question::AnswerResult;
use observatory_core::wire::{self, Frame, PROTOCOL, Request, SendResult};
use observatory_core::{ImageRef, Liveness, ProjectSpec};

use crate::config::Config;
use crate::discover::{self, Found};
use crate::liveness::{self, LiveProc};
use crate::paste_store;
use crate::perf::{self, PerfWatch};
use crate::realpath::Resolver;
use crate::screen;
use crate::tail::{Changes, Tail};
use crate::tmux::{self, Terminal, Tmux};

/// Most opened folders whose listing the bridge keeps (the oldest cached goes first).
pub const FOLDER_CACHE_MAX: usize = 64;

/// One cached folder listing.
struct FolderEntry {
    stamp: Option<SystemTime>,
    /// Each picture with its modified time when listed.
    pictures: Vec<(String, Option<SystemTime>)>,
    /// When it was cached (for eviction).
    tick: u64,
}

/// The refusal when the agent's idle input box is not on its screen.
const NO_INPUT_BOX: &str = "This agent's input box isn't on its screen (a question or a dialog \
                            may be open), so nothing more is typed. Check its terminal.";

// A child module (it reads the bridge's private state), kept flat in src/ so the read-only
// scan (tests/read_only.rs) covers it like every other source file.
#[path = "answer.rs"]
mod answer;
pub use answer::{ASK_TOOL, KEY_WAIT_POLLS, LOG_WAIT_POLLS, MAX_STEPS};

/// Re-reads of the screen while waiting for pasted image paths to become `[Image #N]`, each
/// after [`Terminal::settle`] (150 ms with real tmux: up to 3 s in all).
pub const IMAGE_WAIT_POLLS: usize = 20;

/// The send's outcome when the pasted paths did not become images.
pub const IMAGE_NOT_ATTACHED: &str =
    "Image not attached — nothing sent after the path. The path may sit in the agent's box.";

/// Why a send did not complete: before anything was typed, or after the paste began.
enum Failed {
    Refused(String),
    Uncertain(String),
}

/// Counters for the startup report on stderr.
#[derive(Debug, Default, Clone, Copy)]
pub struct Volume {
    pub frames: u64,
    pub bytes: u64,
}

/// Process data source: `None` = not available on this platform.
pub type ScanFn = dyn FnMut(&Path) -> Option<Vec<LiveProc>>;

#[derive(Debug, Default)]
struct Pending {
    full: bool,
    items: BTreeSet<usize>,
}

pub struct Bridge<W: Write> {
    pub cfg: Config,
    pub claude_dir: PathBuf,
    tails: BTreeMap<PathBuf, Tail>,
    dirty: BTreeMap<PathBuf, Pending>,
    dirty_since: Option<Instant>,
    out: W,
    pub volume: Volume,
    /// Process data source; replaceable in tests.
    scan: Box<ScanFn>,
    /// Where sends go (real tmux; a fake in tests).
    term: Box<dyn Terminal>,
    /// A pid's parent, read now (from `/proc`; a fake in tests).
    parent: Box<dyn Fn(u32) -> Option<u32>>,
    /// Where pasted images are saved; `None` refuses image sends.
    paste_dir: Option<paste_store::PasteDir>,
    /// Picture paths behind symlinks → their real paths (see [`crate::realpath`]).
    real: Resolver,
    /// Folders agents opened: dir → (its modified time, its pictures with theirs, when
    /// it was cached). Listed again when the folder or one of its pictures changed (a picture
    /// rewritten in place changes no folder time). At most [`FOLDER_CACHE_MAX`] folders.
    folders: HashMap<String, FolderEntry>,
    folder_tick: u64,
    /// How many times a folder was actually listed (tests: the cache works).
    folder_reads: u64,
    /// What each agent costs, sampled only while the app asks.
    pub perf: PerfWatch,
}

impl<W: Write> Bridge<W> {
    pub fn new(cfg: Config, claude_dir: PathBuf, out: W) -> Self {
        Bridge {
            cfg,
            claude_dir,
            tails: BTreeMap::new(),
            dirty: BTreeMap::new(),
            dirty_since: None,
            out,
            volume: Volume::default(),
            scan: Box::new(liveness::scan),
            term: Box::new(Tmux::default()),
            parent: Box::new(liveness::parent_of),
            paste_dir: None,
            real: Resolver::new(),
            folders: HashMap::new(),
            folder_tick: 0,
            folder_reads: 0,
            perf: PerfWatch::default(),
        }
    }

    /// Start or stop the `perf` frames. Starting takes the agents from a fresh liveness scan, so
    /// the first sample does not wait for the next periodic one.
    pub fn set_perf(&mut self, on: bool) {
        if on
            && !self.perf.is_on()
            && let Some(procs) = (self.scan)(&self.claude_dir)
        {
            self.perf.roots = perf::roots_of(&procs);
        }
        self.perf.set(on, Instant::now());
    }

    /// The app's requests ended (its stdin closed): nobody is looking, so stop sampling.
    pub fn on_requests_closed(&mut self) {
        self.perf.set(false, Instant::now());
    }

    /// When the next `perf` frame is due (`None` while off).
    pub fn perf_due(&self) -> Option<Instant> {
        self.perf.due()
    }

    /// Send a `perf` frame if one is due at `now`.
    pub fn perf_tick(&mut self, now: Instant) -> io::Result<()> {
        match self.perf.tick(now) {
            Some(agents) => self.send(Frame::Perf { agents }),
            None => Ok(()),
        }
    }

    /// Where pasted images go (the real binary: `~/.cache/observatory/paste`; tests: a temp dir).
    pub fn with_paste_dir(mut self, dir: paste_store::PasteDir) -> Self {
        self.paste_dir = Some(dir);
        self
    }

    /// Replace the terminal side and the parent lookup (tests).
    pub fn with_terminal(
        mut self,
        term: impl Terminal + 'static,
        parent: impl Fn(u32) -> Option<u32> + 'static,
    ) -> Self {
        self.term = Box::new(term);
        self.parent = Box::new(parent);
        self
    }

    /// One line from stdin. A `send` is answered with one `send_result` frame; a line that is
    /// not a request (bad JSON, an unknown command, extra fields) is logged and ignored.
    pub fn on_request_line(&mut self, line: &str) -> io::Result<()> {
        let line = line.trim();
        if line.is_empty() {
            return Ok(());
        }
        let (id, session_id, text, images) = match Request::from_line(line) {
            Ok(Request::Send {
                id,
                session_id,
                text,
                images,
            }) => (id, session_id, text, images),
            Ok(Request::Answer {
                id,
                session_id,
                answer,
            }) => {
                let result = self.answer(&session_id, answer, id);
                match &result {
                    AnswerResult::Answered => eprintln!(
                        "observatory-bridge: answer {id} (session {session_id}): answered"
                    ),
                    AnswerResult::TabDone => eprintln!(
                        "observatory-bridge: answer {id} (session {session_id}): one tab filled"
                    ),
                    AnswerResult::Refused { reason } => {
                        eprintln!("observatory-bridge: answer {id} refused: {reason}")
                    }
                    AnswerResult::Uncertain { reason, .. } => eprintln!(
                        "observatory-bridge: answer {id} UNCERTAIN (after a key): {reason}"
                    ),
                }
                return self.send(Frame::AnswerResult { id, result });
            }
            Ok(Request::Perf { on }) => {
                eprintln!(
                    "observatory-bridge: performance numbers {}",
                    if on { "on" } else { "off" }
                );
                self.set_perf(on);
                return Ok(());
            }
            Err(e) => {
                let head: String = line.chars().take(80).collect();
                eprintln!("observatory-bridge: ignored a request that is not a send ({e}): {head}");
                return Ok(());
            }
        };
        let result = match self.type_into(&session_id, &text, &images, id) {
            Ok(t) => {
                eprintln!(
                    "observatory-bridge: send {id}: {} bytes and {} images typed into pane {} (pid {}, session {session_id})",
                    text.len(),
                    images.len(),
                    t.pane,
                    t.pid
                );
                SendResult::Sent
            }
            Err(Failed::Refused(reason)) => {
                eprintln!("observatory-bridge: send {id} refused: {reason}");
                SendResult::Refused { reason }
            }
            Err(Failed::Uncertain(reason)) => {
                eprintln!(
                    "observatory-bridge: send {id} UNCERTAIN (after the paste began): {reason}"
                );
                SendResult::Uncertain { reason }
            }
        };
        self.send(Frame::SendResult { id, result })
    }

    /// The pane to type into for `session_id`, resolved from data read NOW.
    fn resolve_now(&mut self, session_id: &str) -> Result<tmux::Target, String> {
        let procs = (self.scan)(&self.claude_dir)
            .ok_or("This machine gives no process data, so the agent can't be found.")?;
        let panes = self.term.panes()?;
        tmux::resolve(session_id, &procs, &panes, &*self.parent)
    }

    /// Re-resolve now and demand the SAME pane and the SAME live process as `target`.
    fn still(&mut self, session_id: &str, target: &tmux::Target) -> Result<(), String> {
        match self.resolve_now(session_id) {
            Ok(t) if t == *target => Ok(()),
            Ok(t) => Err(format!(
                "The agent changed while sending (pane {} pid {} is now pane {} pid {}).",
                target.pane, target.pid, t.pane, t.pid
            )),
            Err(e) => Err(format!("The agent changed while sending: {e}")),
        }
    }

    /// Resolve the pane NOW and type `text` into it, after attaching `images` (base64 PNG). Up
    /// to the first paste, a failure is `Refused` (nothing typed, no saved file left); from the
    /// first paste on, any failure or change is `Uncertain` (something may sit unsent in the
    /// agent's box), and nothing more is typed after a change.
    fn type_into(
        &mut self,
        session_id: &str,
        text: &str,
        images: &[String],
        id: u64,
    ) -> Result<tmux::Target, Failed> {
        use Failed::{Refused, Uncertain};
        let mut pngs = Vec::with_capacity(images.len());
        for (i, b) in images.iter().enumerate() {
            match base64::engine::general_purpose::STANDARD.decode(b) {
                Ok(png) => pngs.push(png),
                Err(_) => return Err(Refused(format!("Image {} could not be read.", i + 1))),
            }
        }
        let refs: Vec<&[u8]> = pngs.iter().map(Vec::as_slice).collect();
        if let Some(why) = wire::send_problem(text, &refs) {
            return Err(Refused(why));
        }
        let target = self.resolve_now(session_id).map_err(Refused)?;
        let mut typed = false;
        if !pngs.is_empty() {
            let dir = self
                .paste_dir
                .clone()
                .ok_or_else(|| Refused("This bridge has no folder for pasted images.".into()))?;
            let mut saved = Vec::with_capacity(pngs.len());
            for png in &pngs {
                match paste_store::save(&dir, png) {
                    Ok(p) => saved.push(p),
                    Err(e) => {
                        saved.iter().for_each(|p| paste_store::remove(&dir, p));
                        return Err(Refused(e));
                    }
                }
            }
            let forget =
                |saved: &[PathBuf]| saved.iter().for_each(|p| paste_store::remove(&dir, p));
            let paths: Vec<String> = saved.iter().map(|p| p.display().to_string()).collect();
            let buffer = format!("observatory-{}-{id}-images", std::process::id());
            if let Err(e) = self.term.load(&buffer, &paths.join("\n")) {
                forget(&saved);
                return Err(Refused(e));
            }
            let before = match self.term.screen(&target.pane) {
                Ok(s) => tmux::image_chips(&s),
                Err(e) => {
                    self.term.discard(&buffer);
                    forget(&saved);
                    return Err(Refused(e));
                }
            };
            // Right before the first paste: still the same pane and process, and no menu on screen?
            if let Err(e) = self
                .still(session_id, &target)
                .and_then(|()| self.no_menu(&target.pane))
            {
                self.term.discard(&buffer);
                forget(&saved);
                return Err(Refused(e));
            }
            self.term.paste(&target.pane, &buffer).map_err(Uncertain)?;
            typed = true;
            let want = before + saved.len();
            let names: Vec<String> = saved
                .iter()
                .filter_map(|p| p.file_name()?.to_str().map(str::to_owned))
                .collect();
            let mut attached = false;
            for _ in 0..IMAGE_WAIT_POLLS {
                std::thread::sleep(self.term.settle());
                let now = self.term.screen(&target.pane).map_err(Uncertain)?;
                let paths_gone = names.iter().all(|n| !now.contains(n.as_str()));
                if paths_gone && tmux::image_chips(&now) >= want {
                    attached = true;
                    break;
                }
            }
            if !attached {
                return Err(Uncertain(IMAGE_NOT_ATTACHED.into()));
            }
        }
        if !text.trim().is_empty() {
            let fail = |e: String| if typed { Uncertain(e) } else { Refused(e) };
            let buffer = format!("observatory-{}-{id}", std::process::id());
            self.term.load(&buffer, text).map_err(fail)?;
            // Right before the paste: still the same pane and process, and no menu on screen?
            if let Err(e) = self
                .still(session_id, &target)
                .and_then(|()| self.no_menu(&target.pane))
            {
                self.term.discard(&buffer);
                return Err(fail(e));
            }
            self.term.paste(&target.pane, &buffer).map_err(Uncertain)?;
            std::thread::sleep(self.term.settle());
        }
        // Right before the Enter: the same checks again. Else no Enter.
        self.still(session_id, &target).map_err(Uncertain)?;
        self.no_menu(&target.pane).map_err(Uncertain)?;
        self.term.enter(&target.pane).map_err(Uncertain)?;
        Ok(target)
    }

    /// Read `pane` now: refuse unless Claude Code's idle input box is on screen, and when the
    /// screen can't be read (fail closed). Claude Code marks a dialog `waiting` only after
    /// drawing it, so the registry alone can miss one.
    fn no_menu(&mut self, pane: &str) -> Result<(), String> {
        let shown = match self.term.screen(pane) {
            Ok(s) => s,
            Err(e) => {
                return Err(format!(
                    "The agent's screen could not be read ({e}), so an open menu can't be \
                     ruled out."
                ));
            }
        };
        if !screen::input_box_ready(&shown) {
            return Err(NO_INPUT_BOX.into());
        }
        Ok(())
    }

    pub fn with_scan(mut self, f: impl FnMut(&Path) -> Option<Vec<LiveProc>> + 'static) -> Self {
        self.scan = Box::new(f);
        self
    }

    pub fn projects_dir(&self) -> PathBuf {
        self.claude_dir.join("projects")
    }

    pub fn specs(&self) -> &[ProjectSpec] {
        &self.cfg.projects
    }

    /// How many times an opened folder was listed (not answered from the cache).
    pub fn folder_reads(&self) -> u64 {
        self.folder_reads
    }

    pub fn session_count(&self) -> usize {
        self.tails.len()
    }

    pub fn into_output(self) -> W {
        self.out
    }

    /// Write a frame built elsewhere (a gallery from the scanner thread).
    pub fn send(&mut self, f: Frame) -> io::Result<()> {
        self.emit(f)?;
        self.out.flush()
    }

    /// Every frame goes out here: each picture path it names gets its `real` path first.
    fn emit(&mut self, mut f: Frame) -> io::Result<()> {
        // A folder opened for the human is listed as its call goes out, then its
        // pictures get their `real` paths like every other.
        let (cache, reads, tick) = (
            &mut self.folders,
            &mut self.folder_reads,
            &mut self.folder_tick,
        );
        f.for_each_opened_mut(&mut |dir, slot| {
            let stamp = crate::fsro::modified(Path::new(dir));
            let fresh = cache.get(dir).is_some_and(|e| {
                stamp.is_some()
                    && e.stamp == stamp
                    && e.pictures
                        .iter()
                        .all(|(p, at)| crate::fsro::modified(Path::new(p)) == *at)
            });
            if !fresh {
                *reads += 1;
                *tick += 1;
                let pictures = crate::gallery::folder_pictures(dir)
                    .into_iter()
                    .map(|p| {
                        let at = crate::fsro::modified(Path::new(&p));
                        (p, at)
                    })
                    .collect();
                cache.insert(
                    dir.to_owned(),
                    FolderEntry {
                        stamp,
                        pictures,
                        tick: *tick,
                    },
                );
                if cache.len() > FOLDER_CACHE_MAX
                    && let Some(old) = cache
                        .iter()
                        .min_by_key(|(_, e)| e.tick)
                        .map(|(k, _)| k.clone())
                {
                    cache.remove(&old);
                }
            }
            *slot = cache[dir]
                .pictures
                .iter()
                .map(|(p, _)| ImageRef::file(p.clone()))
                .collect();
        });
        let real = &mut self.real;
        f.for_each_file_mut(&mut |path, slot| *slot = real.real(path));
        let line = f.to_line();
        self.out.write_all(line.as_bytes())?;
        self.out.write_all(b"\n")?;
        self.volume.frames += 1;
        self.volume.bytes += line.len() as u64 + 1;
        Ok(())
    }

    pub fn hello(&mut self) -> io::Result<()> {
        self.emit(Frame::Hello {
            protocol: PROTOCOL,
            distro: std::env::var("WSL_DISTRO_NAME")
                .ok()
                .filter(|d| !d.is_empty()),
            seats: self.cfg.seats.clone(),
            note: self.cfg.note.clone(),
        })?;
        self.out.flush()
    }

    /// Read every session file modified since the cutoff and send them whole.
    pub fn startup(&mut self) -> io::Result<()> {
        let since = (self.cfg.cutoff_days > 0)
            .then(|| SystemTime::now() - Duration::from_secs(self.cfg.cutoff_days * 86_400));
        for f in discover::discover(&self.projects_dir(), &self.cfg.projects, since) {
            self.add(&f);
        }
        self.refresh_liveness(false)?;
        let mut order: Vec<&PathBuf> = self.tails.keys().collect();
        order.sort_by_key(|p| {
            let s = &self.tails[*p].session;
            (s.meta.first_activity_ms, s.meta.session_id.clone())
        });
        let order: Vec<PathBuf> = order.into_iter().cloned().collect();
        for p in order {
            self.send_full(&p)?;
        }
        self.dirty.clear();
        self.dirty_since = None;
        self.out.flush()
    }

    /// Start following a file (reads it to the end). Unreadable files are skipped.
    fn add(&mut self, f: &Found) -> bool {
        let Ok(mut t) = Tail::open(f) else {
            return false;
        };
        if t.read_new().is_err() {
            return false;
        }
        self.tails.insert(f.path.clone(), t);
        true
    }

    fn send_full(&mut self, path: &Path) -> io::Result<()> {
        let t = &self.tails[path];
        let f = Frame::Session {
            project: t.project.clone(),
            session: Box::new(t.session.clone()),
        };
        self.emit(f)
    }

    fn mark(&mut self, path: &Path, ch: Changes, full: bool) {
        if !full && !ch.reset && ch.lines == 0 {
            return;
        }
        let p = self.dirty.entry(path.to_path_buf()).or_default();
        p.full |= full || ch.reset;
        p.items.extend(ch.items);
        self.dirty_since.get_or_insert_with(Instant::now);
    }

    /// A filesystem event for `path` (a session file, or a slug dir that just appeared).
    pub fn on_path(&mut self, path: &Path) -> io::Result<()> {
        if let Some(t) = self.tails.get_mut(path) {
            if let Ok(ch) = t.read_new() {
                self.mark(path, ch, false);
            }
            return Ok(());
        }
        let pd = self.projects_dir();
        let mut added = false;
        if let Some(f) = discover::session_file(path, &pd, &self.cfg.projects) {
            if crate::fsro::metadata(path).is_some_and(|m| m.is_file()) && self.add(&f) {
                self.mark(path, Changes::default(), true);
                added = true;
            }
        } else if discover::project_of_dir(path, &pd, &self.cfg.projects).is_some() {
            for f in discover::files_in(path, &pd, &self.cfg.projects, None) {
                if !self.tails.contains_key(&f.path) && self.add(&f) {
                    self.mark(&f.path, Changes::default(), true);
                    added = true;
                }
            }
        }
        if added {
            // The new session's liveness rides in its pending full frame; changes to the
            // others go out as usual.
            self.refresh_liveness(true)?;
        }
        Ok(())
    }

    /// Re-check process data. With `emit`, changes go out (see the module rule).
    pub fn refresh_liveness(&mut self, emit: bool) -> io::Result<()> {
        let Some(procs) = (self.scan)(&self.claude_dir) else {
            return Ok(()); // no process data on this platform: stays Unknown
        };
        self.perf.roots = perf::roots_of(&procs);
        let mut questions = self.read_questions(&procs);
        let now = liveness::assign(
            self.tails
                .values()
                .map(|t| (t.project.as_str(), &t.session)),
            &procs,
            &self.cfg.projects,
        );
        let in_tmux: BTreeSet<&str> = procs
            .iter()
            .filter(|p| p.tmux.is_some())
            .filter_map(|p| p.session_id.as_deref())
            .collect();
        let in_shell: BTreeSet<&str> = procs
            .iter()
            .filter(|p| p.is_background())
            .filter_map(|p| p.session_id.as_deref())
            .collect();
        let mut gone = Vec::new();
        let mut revived = Vec::new();
        for (path, t) in self.tails.iter_mut() {
            let new = now
                .get(&t.session.meta.session_id)
                .copied()
                .unwrap_or(Liveness::Gone);
            let old = t.session.status.liveness;
            let tmux =
                new != Liveness::Gone && in_tmux.contains(t.session.meta.session_id.as_str());
            let background =
                new == Liveness::Running && in_shell.contains(t.session.meta.session_id.as_str());
            let mut hint_changed = false;
            let q = if new == Liveness::NeedsYou {
                questions.remove(&t.session.meta.session_id).map(Box::new)
            } else {
                None
            };
            if t.session.status.question != q {
                t.session.status.question = q;
                hint_changed = true;
            }
            if tmux != t.session.status.tmux {
                t.session.status.tmux = tmux;
                hint_changed = true;
            }
            if background != t.session.status.background {
                t.session.status.background = background;
                hint_changed = true;
            }
            if hint_changed && new == old {
                revived.push(path.clone()); // header-only patch with the new hints
                continue;
            }
            if new == old {
                continue;
            }
            t.session.status.liveness = new;
            if new == Liveness::Gone {
                gone.push((path.clone(), t.session.meta.session_id.clone(), old));
            } else {
                revived.push(path.clone());
            }
        }
        if !emit {
            return Ok(());
        }
        for (path, id, old) in gone {
            // A session whose full frame is still pending needs no `gone` frame of its own:
            // the full frame carries the status.
            if old == Liveness::Unknown && self.dirty.get(&path).is_some_and(|p| p.full) {
                continue;
            }
            self.emit(Frame::Gone { session_id: id })?;
        }
        for p in revived {
            self.dirty.entry(p).or_default();
            self.dirty_since.get_or_insert_with(Instant::now);
        }
        self.out.flush()
    }

    /// When the pending window closes (None = nothing pending).
    pub fn flush_due(&self) -> Option<Instant> {
        self.dirty_since
            .map(|t| t + Duration::from_millis(self.cfg.coalesce_ms))
    }

    /// Send everything pending: a full frame or one patch per dirty session.
    pub fn flush(&mut self) -> io::Result<()> {
        let dirty = std::mem::take(&mut self.dirty);
        self.dirty_since = None;
        for (path, p) in dirty {
            if !self.tails.contains_key(&path) {
                continue;
            }
            if p.full {
                self.send_full(&path)?;
            } else {
                let f = Frame::patch(&self.tails[&path].session, p.items);
                self.emit(f)?;
            }
        }
        self.out.flush()
    }

    /// Bytes read so far per session file (diagnostics, tests).
    pub fn offsets(&self) -> HashMap<PathBuf, u64> {
        self.tails
            .iter()
            .map(|(p, t)| (p.clone(), t.offset()))
            .collect()
    }
}

impl Bridge<Vec<u8>> {
    /// Lines written so far, removing them from the buffer (tests).
    pub fn drain_output(&mut self) -> Vec<String> {
        let out = std::mem::take(&mut self.out);
        String::from_utf8_lossy(&out)
            .lines()
            .map(str::to_owned)
            .collect()
    }
}
