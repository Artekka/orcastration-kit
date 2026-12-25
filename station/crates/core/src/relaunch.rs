//! Relaunch: what Observatory saw of a session while it was live, and the one command that
//! reopens it after it is gone.
//!
//! The bridge builds a [`Record`] from a LIVE process: its registry entry (session id, cwd, tmux
//! target) and its command line (`--name`, `--model`, `--permission-mode`, and
//! `--remote-control <name>` in its named form). Every other argument is
//! dropped, a bare `--remote-control` too. Every value must pass its allow-pattern below, both when it is recorded and again
//! when it is used; a value that fails makes no record (or refuses the relaunch).
//!
//! The command is what a human would type in a terminal they open, as an argument LIST:
//!
//! ```text
//! tmux new-window -d -t =<tmux session>: -n <name> -c <cwd> -- bash -l -c 'exec claude "$@"' claude --resume <id> --name <name> [--model <m>] [--permission-mode <p>] [--remote-control <rc>]
//! ```
//!
//! - `bash -l` (a login shell, as the kit's own launches use) so `claude` resolves on the
//!   human's login PATH, not the bridge's: tmux gives a new window the PATH of the client that
//!   asked for it, and the bridge's PATH can find an older install (a measured finding).
//! - The script is the constant [`LOGIN_SCRIPT`]; every recorded value is a POSITIONAL argument
//!   after it (`"$@"`), never part of the script text.
//! - `=<session>:` is tmux's exact-match form (a bare name would prefix-match another session).
//! - tmux runs a command given as several arguments directly; and no allowed value holds `#`
//!   (tmux expands `#{…}` formats in `-c`), a quote, a `$`, a `;`, a space or a control
//!   character, so nothing recorded can become a command or an option.

use serde::{Deserialize, Serialize};

/// The program a relaunch starts (resolved by the login shell, as when typed).
pub const CLAUDE_BIN: &str = "claude";

/// The shell a relaunch runs `claude` through, and its fixed script: the arguments come after
/// it as `$0` (`claude`) and `$@`.
pub const LOGIN_SHELL: &str = "bash";
pub const LOGIN_SCRIPT: &str = r#"exec claude "$@""#;

/// Permission modes a relaunch passes on (Claude Code's `--permission-mode` choices).
pub const PERMISSION_MODES: &[&str] = &[
    "default",
    "acceptEdits",
    "plan",
    "auto",
    "dontAsk",
    "bypassPermissions",
];

/// After a launch, how long a second relaunch of the same agent is held off while the new
/// `claude` starts (its `bash -l` startup gap): the app keeps the button off until the agent
/// shows as running or this runs out; the bridge refuses the same conversation or name until
/// then.
pub const RELAUNCH_HOLD_SECS: u64 = 120;

/// Longest agent name, model, tmux session name.
pub const NAME_MAX: usize = 64;
/// Longest launch folder.
pub const CWD_MAX: usize = 1024;

/// What a relaunch needs, as seen while the session was live.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Record {
    /// The conversation to resume (a uuid).
    pub session_id: String,
    /// `--name` (the agent's name).
    pub name: String,
    /// `--model` as given, e.g. `opus[1m]`; `None` when it was not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    /// `--permission-mode` as given; `None` when it was not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub permission_mode: Option<String>,
    /// `--remote-control <name>` as given; `None` when it was not given with a name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub remote_control: Option<String>,
    /// The launch folder (the process's working directory).
    pub cwd: String,
    /// The tmux session it ran in; `None` when it was not running in tmux (no relaunch then).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tmux_session: Option<String>,
}

/// True for a lowercase uuid `8-4-4-4-12`.
pub fn is_uuid(s: &str) -> bool {
    let parts: Vec<&str> = s.split('-').collect();
    parts.len() == 5
        && parts
            .iter()
            .zip([8, 4, 4, 4, 12])
            .all(|(p, n)| p.len() == n && p.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')))
}

/// `[A-Za-z0-9][A-Za-z0-9_-]*`, at most [`NAME_MAX`]: agent names and tmux session names.
pub fn is_plain_name(s: &str) -> bool {
    let b = s.as_bytes();
    !b.is_empty()
        && b.len() <= NAME_MAX
        && b[0].is_ascii_alphanumeric()
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
}

/// A model id or alias: `[A-Za-z0-9][A-Za-z0-9._-]*` with an optional `[1m]` window suffix.
pub fn is_model(s: &str) -> bool {
    let base = s.strip_suffix("[1m]").unwrap_or(s);
    let b = base.as_bytes();
    !b.is_empty()
        && s.len() <= NAME_MAX
        && b[0].is_ascii_alphanumeric()
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}

pub fn is_permission_mode(s: &str) -> bool {
    PERMISSION_MODES.contains(&s)
}

/// An absolute folder of `[A-Za-z0-9/._+-]` with no `.` or `..` part, at most [`CWD_MAX`].
pub fn is_cwd(s: &str) -> bool {
    s.starts_with('/')
        && s.len() <= CWD_MAX
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'/' | b'.' | b'_' | b'+' | b'-'))
        && s.split('/').all(|seg| seg != "." && seg != "..")
}

/// The tmux session of a registry `tmux` value `<session>:@<window>.%<pane>`, when the value has
/// exactly that form and the session is a plain name.
pub fn tmux_session_of(registry: &str) -> Option<&str> {
    let (session, rest) = registry.split_once(":@")?;
    let (window, pane) = rest.split_once(".%")?;
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    (is_plain_name(session) && digits(window) && digits(pane)).then_some(session)
}

/// `--flag value` or `--flag=value` from `args` (the LAST one wins, as for Claude Code).
fn flag<'a>(args: &'a [String], name: &str) -> Option<&'a str> {
    let eq = format!("{name}=");
    let mut found = None;
    let mut it = args.iter();
    while let Some(a) = it.next() {
        if a == name {
            found = it.next().map(String::as_str);
        } else if let Some(v) = a.strip_prefix(&eq) {
            found = Some(v);
        }
    }
    found
}

/// `--remote-control <name>` or `--remote-control=<name>` (the LAST one wins). Its value is
/// optional in Claude Code: a bare flag (nothing after it, or another `-…` argument next) gives
/// `None` and takes nothing from the next argument.
fn remote_control(args: &[String]) -> Option<&str> {
    const RC: &str = "--remote-control";
    let mut found = None;
    for (i, a) in args.iter().enumerate() {
        if a == RC {
            found = args
                .get(i + 1)
                .map(String::as_str)
                .filter(|v| !v.starts_with('-'));
        } else if let Some(v) = a.strip_prefix("--remote-control=") {
            found = Some(v);
        }
    }
    found
}

impl Record {
    /// Build a record from a live process: `argv` its command line (argv[0] must be `claude`),
    /// the rest from its registry entry. `Err` says which value failed (nothing is recorded).
    pub fn from_live(
        session_id: &str,
        argv: &[String],
        cwd: &str,
        registry_tmux: Option<&str>,
    ) -> Result<Record, String> {
        let argv0 = argv.first().map(String::as_str).unwrap_or("");
        if argv0.rsplit('/').next() != Some(CLAUDE_BIN) {
            return Err("its process is not `claude`".into());
        }
        let args = &argv[1..];
        let name = flag(args, "--name").ok_or("it was started without --name")?;
        let tmux_session = match registry_tmux {
            None => None,
            Some(t) => Some(
                tmux_session_of(t)
                    .ok_or("its tmux target is not in the registry format")?
                    .to_owned(),
            ),
        };
        let r = Record {
            session_id: session_id.to_owned(),
            name: name.to_owned(),
            model: flag(args, "--model").map(str::to_owned),
            permission_mode: flag(args, "--permission-mode").map(str::to_owned),
            remote_control: remote_control(args).map(str::to_owned),
            cwd: cwd.to_owned(),
            tmux_session,
        };
        r.problem().map_or(Ok(r), Err)
    }

    /// Which value fails its allow-pattern, or `None` when every one passes.
    pub fn problem(&self) -> Option<String> {
        if !is_uuid(&self.session_id) {
            return Some("its conversation id is not a uuid".into());
        }
        if !is_plain_name(&self.name) {
            return Some("its name has characters Relaunch won't pass".into());
        }
        if self.model.as_deref().is_some_and(|m| !is_model(m)) {
            return Some("its model has characters Relaunch won't pass".into());
        }
        if self
            .permission_mode
            .as_deref()
            .is_some_and(|m| !is_permission_mode(m))
        {
            return Some("its permission mode is not one Relaunch knows".into());
        }
        if self
            .remote_control
            .as_deref()
            .is_some_and(|n| !is_plain_name(n))
        {
            return Some("its remote-control name has characters Relaunch won't pass".into());
        }
        if !is_cwd(&self.cwd) {
            return Some("its folder has characters Relaunch won't pass".into());
        }
        if self
            .tmux_session
            .as_deref()
            .is_some_and(|s| !is_plain_name(s))
        {
            return Some("its tmux session name has characters Relaunch won't pass".into());
        }
        None
    }

    /// The `claude …` part of the command (argv[0] first).
    pub fn claude_argv(&self) -> Vec<String> {
        let mut v = vec![
            CLAUDE_BIN.to_owned(),
            "--resume".to_owned(),
            self.session_id.clone(),
            "--name".to_owned(),
            self.name.clone(),
        ];
        if let Some(m) = &self.model {
            v.extend(["--model".to_owned(), m.clone()]);
        }
        if let Some(p) = &self.permission_mode {
            v.extend(["--permission-mode".to_owned(), p.clone()]);
        }
        if let Some(n) = &self.remote_control {
            v.extend(["--remote-control".to_owned(), n.clone()]);
        }
        v
    }

    /// What the tmux window runs: the login shell, its fixed script, then `claude` and its
    /// arguments as positional parameters.
    pub fn launch_argv(&self) -> Vec<String> {
        let mut v = vec![
            LOGIN_SHELL.to_owned(),
            "-l".to_owned(),
            "-c".to_owned(),
            LOGIN_SCRIPT.to_owned(),
        ];
        v.extend(self.claude_argv());
        v
    }

    /// The whole command, as the confirm box shows it (the script quoted as typed; every value
    /// is allow-listed, so nothing else needs quoting).
    pub fn command_line(&self) -> String {
        let session = self.tmux_session.as_deref().unwrap_or("?");
        format!(
            "tmux new-window -d -t ={session}: -n {} -c {} -- {LOGIN_SHELL} -l -c '{LOGIN_SCRIPT}' {}",
            self.name,
            self.cwd,
            self.claude_argv().join(" ")
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d";

    fn argv(s: &str) -> Vec<String> {
        s.split(' ').map(str::to_owned).collect()
    }

    #[test]
    fn record_keeps_only_the_three_flags() {
        let r = Record::from_live(
            ID,
            &argv("/usr/bin/claude --resume 11111111-2222-4333-8444-555555555555 --name Ada --permission-mode auto --model opus[1m] --verbose /start-work"),
            "/home/user/my-app",
            Some("my-app:@4.%9"),
        )
        .unwrap();
        assert_eq!(
            r,
            Record {
                session_id: ID.into(),
                name: "Ada".into(),
                model: Some("opus[1m]".into()),
                permission_mode: Some("auto".into()),
                remote_control: None,
                cwd: "/home/user/my-app".into(),
                tmux_session: Some("my-app".into()),
            }
        );
        assert_eq!(
            r.claude_argv(),
            argv(
                "claude --resume 0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d --name Ada --model opus[1m] --permission-mode auto"
            )
        );
        // `=` forms, no model or mode, no tmux.
        let r = Record::from_live(ID, &argv("claude --name=Zed"), "/w", None).unwrap();
        assert_eq!(
            (r.model, r.permission_mode, r.tmux_session),
            (None, None, None)
        );
    }

    #[test]
    fn every_value_is_allow_listed() {
        assert!(is_uuid(ID));
        for bad in [
            "",
            "0A1B2C3D-4e5f-4a6b-8c7d-9e0f1a2b3c4d",
            "x",
            "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d-1",
        ] {
            assert!(!is_uuid(bad), "{bad}");
        }
        for ok in ["Ada", "ab-1", "a_b", "Z9"] {
            assert!(is_plain_name(ok), "{ok}");
        }
        for bad in [
            "", "-x", "a b", "a;b", "a$(x)", "a#{b}", "a:b", "a.b", "a\n", "é",
        ] {
            assert!(!is_plain_name(bad), "{bad:?}");
        }
        for ok in ["opus", "opus[1m]", "claude-opus-5-5", "claude-sonnet-5.5"] {
            assert!(is_model(ok), "{ok}");
        }
        for bad in [
            "",
            "[1m]",
            "opus[2m]",
            "op us",
            "opus;x",
            "-opus",
            "opus[1m][1m]",
        ] {
            assert!(!is_model(bad), "{bad}");
        }
        for ok in ["/", "/home/user/my-app", "/a/b.c/d_e+f-g"] {
            assert!(is_cwd(ok), "{ok}");
        }
        for bad in [
            "", "rel", "/a/../b", "/a/./b", "/a b", "/a#{x}", "/a;b", "/a$b", "/a\nb",
        ] {
            assert!(!is_cwd(bad), "{bad:?}");
        }
        assert!(is_permission_mode("auto") && !is_permission_mode("auto;x"));
        assert_eq!(tmux_session_of("my-app:@11.%11"), Some("my-app"));
        for bad in [
            "my-app",
            "my-app:@1",
            "a;b:@1.%1",
            "=x:@1.%1",
            "s:@x.%1",
            "s:@1.%",
            "s:@1.%1 x",
        ] {
            assert_eq!(tmux_session_of(bad), None, "{bad}");
        }
    }

    #[test]
    fn crafted_values_make_no_record() {
        let ok = |a: &str, cwd: &str, t: Option<&str>| Record::from_live(ID, &argv(a), cwd, t);
        assert!(ok("claude --name Ada", "/w", Some("s:@1.%1")).is_ok());
        for (a, cwd, t) in [
            ("claude --name Ada;touch", "/w", None),
            ("claude --name Ada --model opus$(id)", "/w", None),
            ("claude --name Ada --permission-mode auto;x", "/w", None),
            ("claude --name Ada", "/w;x", None),
            ("claude --name Ada", "/w", Some("s;x:@1.%1")),
            ("claude --name Ada", "/w", Some("s:@1.%1;x")),
            ("claude", "/w", None),
            ("bash --name Ada", "/w", None),
        ] {
            assert!(ok(a, cwd, t).is_err(), "{a} {cwd} {t:?}");
        }
        assert!(Record::from_live("not-a-uuid", &argv("claude --name Ada"), "/w", None).is_err());
    }

    /// `--remote-control <name>` is kept and passed back; a bare flag is
    /// dropped without taking the next flag as its value; a crafted value makes no record.
    #[test]
    fn remote_control_name_is_kept_bare_is_dropped_crafted_is_refused() {
        let rec = |a: &str| Record::from_live(ID, &argv(a), "/w", Some("s:@1.%1"));
        let r = rec("claude --name Zed --remote-control Zed --model opus[1m]").unwrap();
        assert_eq!(r.remote_control.as_deref(), Some("Zed"));
        assert_eq!(
            r.claude_argv(),
            argv(&format!(
                "claude --resume {ID} --name Zed --model opus[1m] --remote-control Zed"
            ))
        );
        assert!(r.command_line().ends_with("--remote-control Zed"));
        let r = rec("claude --remote-control=Orca --name Orca").unwrap();
        assert_eq!(r.remote_control.as_deref(), Some("Orca"));
        // Bare: at the end, or followed by another flag (which stays that flag's own).
        for a in [
            "claude --name Ada --remote-control",
            "claude --remote-control --name Ada",
        ] {
            let r = rec(a).unwrap();
            assert_eq!(
                (r.name.as_str(), r.remote_control.as_deref()),
                ("Ada", None),
                "{a}"
            );
            assert!(!r.claude_argv().contains(&"--remote-control".to_owned()));
        }
        for bad in [
            "claude --name Ada --remote-control Ada;id",
            "claude --name Ada --remote-control=$(id)",
            "claude --name Ada --remote-control a#{b}",
        ] {
            assert!(rec(bad).is_err(), "{bad}");
        }
        // An old record (no field) still loads.
        let old =
            r#"{"session_id":"0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d","name":"Ada","cwd":"/w"}"#;
        let r: Record = serde_json::from_str(old).unwrap();
        assert_eq!(r.remote_control, None);
    }
}
