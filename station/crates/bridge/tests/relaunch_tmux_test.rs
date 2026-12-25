//! Relaunch against REAL tmux: a throwaway server on its own socket (`-L obs-test-…`, never the
//! default server where the agents run). Never a real Claude agent:
//! - This process (the tmux client, standing in for the bridge) gets a minimal PATH: a folder of
//!   links to the few system tools needed, with NO `claude` in it. tmux gives the new window
//!   that PATH, as it gives the real bridge's.
//! - A test HOME whose `.profile` puts a fake `claude` (a link to `echo`, so nothing is written
//!   then executed) first on the PATH. Only a LOGIN shell reads it, so the fake runs only if the
//!   relaunch really goes through `bash -l`.
//! - `remain-on-exit` keeps each window after the fake prints, so the test reads back exactly
//!   which arguments arrived.
//!
//! Skipped (with a printed reason) when tmux or bash is missing.

mod common;

use std::fs;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use common::*;
use observatory_bridge::tmux::{Terminal, Tmux};
use observatory_core::relaunch::{LOGIN_SCRIPT, LOGIN_SHELL, Record};

struct Server(String, Option<String>);
impl Drop for Server {
    fn drop(&mut self) {
        let _ = Command::new("tmux")
            .args(["-L", &self.0, "kill-server"])
            .output();
        if let Some(p) = self.1.as_ref().filter(|p| p.contains("/obs-test-")) {
            let _ = fs::remove_file(p);
        }
    }
}

fn tmux_out(sock: &str, args: &[&str]) -> String {
    let o = Command::new("tmux")
        .args(["-L", sock])
        .args(args)
        .output()
        .unwrap();
    String::from_utf8_lossy(&o.stdout).trim().to_owned()
}

/// `name` found on the current PATH, as an absolute path.
fn which(name: &str) -> Option<String> {
    std::env::var("PATH")
        .ok()?
        .split(':')
        .map(|d| Path::new(d).join(name))
        .find(|p| p.is_file())
        .map(|p| p.display().to_string())
}

#[test]
fn a_login_shell_finds_claude_and_the_values_stay_arguments() {
    let (Some(tmux), Some(bash)) = (which("tmux"), which("bash")) else {
        eprintln!("SKIPPED: no tmux or bash");
        return;
    };
    let claude = claude_tree("rl-tmux");
    let base = claude.parent().unwrap().to_path_buf();
    let (sysbin, fakebin, home, work) = (
        base.join("sysbin"),
        base.join("fakebin"),
        base.join("home"),
        base.join("work"),
    );
    for d in [&sysbin, &fakebin, &home, &work] {
        fs::create_dir_all(d).unwrap();
    }
    let link = |src: &str, dst: &Path| std::os::unix::fs::symlink(src, dst).unwrap();
    link(&tmux, &sysbin.join("tmux"));
    link(&bash, &sysbin.join("bash"));
    for tool in ["sh", "sleep"] {
        if let Some(t) = which(tool) {
            link(&t, &sysbin.join(tool));
        }
    }
    link("/bin/echo", &fakebin.join("claude"));
    assert!(
        !sysbin.join("claude").exists(),
        "the client PATH has no claude"
    );
    write(
        &home.join(".profile"),
        &format!("PATH=\"{}:$PATH\"\nexport PATH\n", fakebin.display()),
    );
    let canary = base.join("canary");

    // This binary holds one test, so no other thread reads the environment meanwhile.
    unsafe {
        std::env::set_var("PATH", &sysbin);
        std::env::set_var("HOME", &home);
    }

    let sock = format!("obs-test-{}-relaunch", std::process::id());
    let session = format!("obs-test-rl-{}", std::process::id());
    let mut server = Server(sock.clone(), None);
    let st = Command::new("tmux")
        .args(["-L", &sock, "-f", "/dev/null", "new-session", "-d"])
        .args(["-s", &session, "-n", "base", "sleep 600"])
        .status()
        .unwrap();
    assert!(st.success(), "throwaway tmux session did not start");
    server.1 = Some(tmux_out(
        &sock,
        &["display-message", "-p", "#{socket_path}"],
    ));
    tmux_out(&sock, &["set-option", "-g", "remain-on-exit", "on"]);
    // A second session whose name the first one's is a prefix of: `=` must not pick it.
    let other = format!("{session}-x");
    tmux_out(&sock, &["new-session", "-d", "-s", &other, "sleep 600"]);

    let mut t = Tmux {
        socket: Some(sock.clone()),
        ..Tmux::default()
    };
    assert_eq!(t.has_session(&session), Ok(true));
    assert_eq!(
        t.has_session("obs-test-rl"),
        Ok(false),
        "a prefix is not a match"
    );
    assert_eq!(t.has_session("nope"), Ok(false));
    // ONE session whose name merely STARTS with the target (a unique prefix, so
    // tmux's own prefix match would pick it without `=`). Neither the check nor the window may
    // land there: Relaunch is refused, as for a missing session.
    let only_prefix = format!("obs-test-pfx-{}", std::process::id());
    let longer = format!("{only_prefix}-long");
    tmux_out(&sock, &["new-session", "-d", "-s", &longer, "sleep 600"]);
    assert_eq!(
        tmux_out(&sock, &["list-sessions", "-F", "#{session_name}"])
            .lines()
            .filter(|l| l.starts_with(&only_prefix))
            .collect::<Vec<_>>(),
        [longer.as_str()],
        "exactly one session starts with the target, and none is named it"
    );
    assert_eq!(
        t.has_session(&only_prefix),
        Ok(false),
        "a unique prefix is not a match"
    );
    let argv = ["sleep", "600"].map(str::to_owned);
    assert!(
        t.new_window(&only_prefix, "Pfx", "/", &argv).is_err(),
        "new-window must not land in a session the target only prefixes"
    );
    let longer_windows = tmux_out(
        &sock,
        &[
            "list-windows",
            "-t",
            &format!("={longer}"),
            "-F",
            "#{window_name}",
        ],
    );
    assert_eq!(longer_windows.lines().count(), 1, "{longer_windows}");

    let rec = Record {
        session_id: "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d".into(),
        name: "Ada".into(),
        model: Some("opus[1m]".into()),
        permission_mode: Some("auto".into()),
        remote_control: None,
        cwd: work.display().to_string(),
        tmux_session: Some(session.clone()),
    };
    t.new_window(&session, &rec.name, &rec.cwd, &rec.launch_argv())
        .unwrap();
    // Shell syntax in a VALUE stays text: values are positional parameters after the fixed
    // script, never part of it (validation also forbids these characters; this proves the layer
    // under it).
    let evil = format!(
        "$(touch {c}) ; touch {c} `touch {c}` \"$(touch {c})\"",
        c = canary.display()
    );
    let mut cmd: Vec<String> = [LOGIN_SHELL, "-l", "-c", LOGIN_SCRIPT, "claude", "--name"]
        .map(str::to_owned)
        .to_vec();
    cmd.push(evil.clone());
    t.new_window(&session, "Evil", &rec.cwd, &cmd).unwrap();

    let target = |name: &str| format!("={session}:{name}");
    let dead = |name: &str| {
        let t0 = Instant::now();
        while t0.elapsed() < Duration::from_secs(10) {
            if tmux_out(
                &sock,
                &["display-message", "-p", "-t", &target(name), "#{pane_dead}"],
            ) == "1"
            {
                return true;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        false
    };
    let shown = |name: &str| {
        tmux_out(&sock, &["capture-pane", "-p", "-J", "-t", &target(name)])
            .lines()
            // The fake claude's line (system login scripts may print noise of their own).
            .find(|l| l.starts_with("--"))
            .unwrap_or_default()
            .to_owned()
    };
    assert!(dead("Ada"), "Ada never finished: {:?}", shown("Ada"));
    assert!(dead("Evil"), "Evil never finished: {:?}", shown("Evil"));
    assert_eq!(
        shown("Ada"),
        "--resume 0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d --name Ada --model opus[1m] --permission-mode auto",
        "the login shell's claude got exactly the record's arguments"
    );
    assert_eq!(shown("Evil"), format!("--name {evil}"));
    assert!(!canary.exists(), "a shell ran part of a value");

    // Window names, folder, and focus: the base window is still the active one (-d).
    let list = tmux_out(
        &sock,
        &[
            "list-windows",
            "-t",
            &format!("={session}"),
            "-F",
            "#{window_name} #{window_active} #{pane_start_path}",
        ],
    );
    let lines: Vec<&str> = list.lines().collect();
    assert_eq!(lines.len(), 3, "{list}");
    assert!(lines[0].starts_with("base 1 "), "{list}");
    let w = work.display();
    assert_eq!(
        lines[1..],
        [format!("Ada 0 {w}"), format!("Evil 0 {w}")],
        "{list}"
    );
    // The prefix-named session got nothing.
    assert_eq!(
        tmux_out(
            &sock,
            &[
                "list-windows",
                "-t",
                &format!("={other}"),
                "-F",
                "#{window_name}"
            ]
        )
        .lines()
        .count(),
        1
    );
}
