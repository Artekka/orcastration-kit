//! "Restart to update": a deploy may replace `observatory.exe` while the app is open
//! (`scripts/deploy.sh` renames the running exe aside). The open app then keeps its old build until
//! it restarts; this module notices and says so.
//!
//! - The app's own build is the commit `scripts/deploy.sh` compiles in (`OBSERVATORY_BUILD`). A
//!   build without one (dev, tests) never shows the update notice.
//! - The installed build is the `(sha)` on line 1 of `VERSION.txt` next to the exe. Windows keeps
//!   reporting the exe's original path after the rename, so that is the install root.
//! - The file is read at most once per [`CHECK_EVERY`] (the app's idle refresh), never per frame.
//! - Build ids match by prefix (one starts with the other): a longer `--short` sha is the same build.
//! - A bridge whose protocol this app does not speak shows a notice too ("different versions", never
//!   "updated": it may be either side that is newer).
//! - "Restart now" starts the new app first and closes this one only once that worked. It is
//!   offered only when a restart command exists (a release build) and no thread holds an unsent
//!   message (drafts live in memory only: the prompt box, a question's "Other" text); otherwise,
//!   or when the start fails, the notice asks the human to close and reopen.
//! - Leftover aside files (`observatory.old-*.exe`) are deleted at launch ([`clean_leftovers`]);
//!   one a still-running old app holds stays, silently, for the next try.

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use egui::{Label, RichText, Ui};

use crate::style::Palette;

/// The commit this exe was built from, when `scripts/deploy.sh` built it.
pub const BUILD: Option<&str> = option_env!("OBSERVATORY_BUILD");

/// How often `VERSION.txt` is read: the app's idle repaint (`model::repaint_after`).
pub const CHECK_EVERY: Duration = Duration::from_secs(60);

/// Name of the file `scripts/deploy.sh` writes next to the exe.
pub const VERSION_FILE: &str = "VERSION.txt";

/// Aside files: `observatory.old-<anything>.exe` (the deploy's own naming).
pub const ASIDE_PREFIX: &str = "observatory.old-";
pub const ASIDE_SUFFIX: &str = ".exe";

pub const UPDATED: &str = "Observatory was updated. Restart to use the new version.";
pub const RESTART: &str = "Restart now";
pub const HAS_DRAFT: &str = "Observatory was updated. Close and reopen it to use the new version (you have an unsent message).";
/// A bridge this app refused (another protocol).
pub const MISMATCH: &str =
    "Observatory and its background helper are different versions. Restart Observatory to fix it.";
pub const MISMATCH_DRAFT: &str = "Observatory and its background helper are different versions. Close and reopen Observatory to fix it (you have an unsent message).";

/// Starts the new app (the exe at the install path). Ok once the process exists.
pub type Restart = Box<dyn FnMut() -> std::io::Result<()>>;

pub struct UpdateState {
    /// This exe's build; `None` = never compare.
    pub build: Option<String>,
    /// The installed `VERSION.txt`; `None` = never read.
    pub version_file: Option<PathBuf>,
    pub every: Duration,
    last: Option<Instant>,
    /// The installed build, as last read (`None`: no file, or no build in it).
    installed: Option<String>,
    /// Reads of `VERSION.txt` so far (tests pin the cadence).
    pub checks: u64,
    restart: Option<Restart>,
    /// Why "Restart now" failed; the notice then asks to close and reopen.
    pub failed: Option<String>,
    /// The new app started; this one closes.
    pub closing: bool,
}

impl Default for UpdateState {
    fn default() -> Self {
        Self {
            build: None,
            version_file: None,
            every: CHECK_EVERY,
            last: None,
            installed: None,
            checks: 0,
            restart: None,
            failed: None,
            closing: false,
        }
    }
}

impl UpdateState {
    /// Compare `build` with the `VERSION.txt` in `install_dir`; `restart` starts the new app.
    pub fn new(build: Option<&str>, install_dir: Option<&Path>, restart: Option<Restart>) -> Self {
        Self {
            build: build.filter(|b| !b.is_empty()).map(str::to_owned),
            version_file: install_dir.map(|d| d.join(VERSION_FILE)),
            restart,
            ..Self::default()
        }
    }

    /// Read `VERSION.txt` if a check is due.
    pub fn poll(&mut self, now: Instant) {
        if self.build.is_none() || self.last.is_some_and(|t| now - t < self.every) {
            return;
        }
        let Some(f) = &self.version_file else { return };
        self.last = Some(now);
        self.checks += 1;
        self.installed = std::fs::read_to_string(f)
            .ok()
            .and_then(|t| installed_build(&t).map(str::to_owned));
    }

    /// The installed build differs from this one.
    /// Ids match by prefix: `git rev-parse --short` may print more digits on one side.
    pub fn outdated(&self) -> bool {
        matches!((&self.build, &self.installed),
            (Some(b), Some(i)) if !(b.starts_with(i.as_str()) || i.starts_with(b.as_str())))
    }

    /// "Restart now" can be offered: there is a command that starts the app again.
    pub fn can_restart(&self) -> bool {
        self.restart.is_some()
    }

    /// The human clicked "Restart now": start the new app, then close this one (only then).
    fn restart(&mut self, ctx: &egui::Context) {
        let started = match self.restart.as_mut() {
            Some(start) => start(),
            None => Err(std::io::Error::other("no restart command")),
        };
        match started {
            Ok(()) => {
                self.closing = true;
                ctx.send_viewport_cmd(egui::ViewportCommand::Close);
            }
            Err(e) => self.failed = Some(e.to_string()),
        }
    }
}

/// The build on line 1 of a `VERSION.txt`: `observatory <version> (<sha>)` → `<sha>`.
pub fn installed_build(text: &str) -> Option<&str> {
    let line = text.lines().next()?.trim_end();
    let inner = line.strip_suffix(')')?;
    let sha = &inner[inner.rfind('(')? + 1..];
    (!sha.is_empty() && !sha.contains(char::is_whitespace)).then_some(sha)
}

/// The notice's text when "Restart now" failed.
pub fn failed_text(why: &str) -> String {
    format!("Observatory could not restart itself ({why}). Close and reopen it.")
}

/// Delete aside files (`observatory.old-*.exe`) in `dir`. Returns how many went; one that cannot
/// be deleted (an old app still runs from it) is skipped without a word.
pub fn clean_leftovers(dir: &Path) -> usize {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return 0;
    };
    rd.flatten()
        .filter(|e| {
            let n = e.file_name();
            let n = n.to_string_lossy();
            n.len() > ASIDE_PREFIX.len() + ASIDE_SUFFIX.len()
                && n.starts_with(ASIDE_PREFIX)
                && n.ends_with(ASIDE_SUFFIX)
        })
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .filter(|e| std::fs::remove_file(e.path()).is_ok())
        .count()
}

/// The notice bar: shown when the installed build moved on (`refused` false) or the bridge speaks
/// another protocol (`refused` true). `unsent`: a thread holds a message not sent yet (no "Restart
/// now" then); nor without a restart command (a dev build).
pub fn notice(ui: &mut Ui, st: &mut UpdateState, refused: bool, unsent: bool, pal: Palette) {
    ui.add_space(6.0);
    let mut clicked = false;
    ui.horizontal(|ui| {
        let text = match (&st.failed, refused, unsent) {
            (Some(why), _, _) => failed_text(why),
            (None, true, true) => MISMATCH_DRAFT.to_owned(),
            (None, true, false) => MISMATCH.to_owned(),
            (None, false, true) => HAS_DRAFT.to_owned(),
            (None, false, false) => UPDATED.to_owned(),
        };
        if st.failed.is_none() && !unsent && st.can_restart() {
            clicked = ui.button(RESTART).clicked();
        }
        ui.add(Label::new(RichText::new(text).color(pal.text)).wrap());
    });
    ui.add_space(6.0);
    if clicked {
        st.restart(ui.ctx());
    }
}
