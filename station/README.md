# Orcastration Station

Orcastration Station, adapted from Omar's Observatory.

A desktop window for watching, and typing to, several orcastration-kit teams at once.

When a kit team runs, every agent has its own terminal: a seat plus its siblings, often in more
than one project. Orcastration Station puts them all in one place. The sidebar lists every agent in every
project you configure, and the main pane shows the selected agent's chat rendered like the Claude
Code chat panel (Markdown, folded tool calls, live updates as the agent works).

It is offered as a starting point. Adapt it, restructure it, or take only the parts you want.

![An agent's chat, dark theme](crates/app/tests/snapshots/window_dark.png)

| | |
|---|---|
| ![Live updates](crates/app/tests/snapshots/live_ada_dark.png) | ![Images in the chat](crates/app/tests/snapshots/images_chat_dark.png) |
| ![The prompt box](crates/app/tests/snapshots/prompt_enabled_dark.png) | ![Visuals gallery](crates/app/tests/snapshots/visuals_grid_dark.png) |

(These are the UI tests' snapshot images, rendered from synthetic sessions.)

## What it is

Two programs:

- **`observatory.exe`**: a native Rust window (eframe/egui, no web view) for Windows.
- **`observatory-bridge`**: a small program inside WSL. The app starts it over `wsl.exe` and the two
  talk in JSON lines on stdin/stdout, with no network port. The bridge reads Claude Code's session logs
  (`~/.claude/projects/**.jsonl`) and its session registry (`~/.claude/sessions/*.json`) locally, follows
  them with inotify, and sends parsed messages to the app.

What you get:

- One sidebar group per project, in a sidebar you can resize. Seats come first, then siblings, each
  on one line with a status dot (working / idle / background task / needs you / gone) and the time since its last
  activity. A top bar over the chat shows the selected agent and the Thinking, theme, Pages and
  Visuals toggles; pages and visuals open in a resizable side panel.
- The selected agent's chat. Your messages show as bubbles (also the ones you typed while the agent
  was busy, which Claude Code logs differently), the agent's replies as Markdown, each tool
  call folded into one line you can expand, and thinking hidden behind a toggle. When an agent restarts
  under the same name, its new session continues the same thread after a divider.
- Images the agents save or open appear as thumbnails in the chat, and so do the files an agent sends
  you (with its caption) and the pictures a reply names by full path. A **Sent** tab in the side panel
  lists every picture an agent gave you, newest first and the newest large; a click opens it full size.
  A `.glb` 3D model sent or named the same way shows as a "3D model" tile and opens in a built-in
  viewer (drag to orbit, wheel to zoom), drawn on the CPU on its own thread.
  Pictures and models behind a Linux symlink show too: the bridge sends the real path beside the
  written one, since Windows cannot follow a Linux symlink through `\\wsl.localhost`.
  Each project can also have a **Visuals** view: a live gallery of image folders you list in the config.
- A list of the claude.ai pages the agents published. A click opens each one in your normal browser.
- A **Performance** view under the project list: the whole machine (CPU, memory, each disk, network,
  GPU; a 60-second graph and the current value) and each running agent's CPU and memory, its child
  processes included, grouped by project. Numbers are sampled only while the view is open.
- Typing to an agent that runs in tmux, with images pasted into the message box (see below).
- Answering an agent's question (Claude Code's question picker, also a set of several questions)
  from a card in the chat (see below). The pictures the question is about show on the card.

Out of scope on purpose: approve/deny buttons, reviewing diffs, editing code, and starting or stopping
sessions. The kit's own scripts keep doing that.

`docs/BRIEF.md` is the product spec. `crates/bridge/README.md` documents the bridge and its config.

## Layout

| path | what |
|---|---|
| `crates/core` | the log parser and the app/bridge wire format; no UI, no I/O beyond what it is handed |
| `crates/bridge` | the WSL bridge: config, file watching, process liveness, the tmux send |
| `crates/app` | the egui app; `tests/` has UI tests with snapshot images |
| `scripts/gate.sh` | the full check: privacy checks, fmt, clippy, tests, Windows cross-build check |
| `scripts/deploy.sh` | release build + install of both programs |
| `scripts/install-prebuilt.sh` | download, verify and install the prebuilt programs (no Rust) |
| `scripts/env.sh` | points cargo at the Station's own toolchain and a target dir per checkout |

## Requirements

- Windows 10/11 with WSL2 (developed on Ubuntu). The app runs on Windows. The bridge and every build step
  run in WSL.
- In WSL: `python3` and `git`; `tmux` is needed only for typing. The prebuilt install also uses `curl`, and `gh` (the GitHub CLI)
  for the provenance check. A Rust toolchain via rustup with the `x86_64-pc-windows-gnu` target and the MinGW cross compiler
  (`gcc-mingw-w64-x86-64` on Ubuntu) are needed only to build from source.
- Claude Code sessions started the kit's way (`claude --name <Name>`), in tmux if you want to type to them.

## Install without Rust (prebuilt, the default)

```bash
bash scripts/install-prebuilt.sh --dry-run --install-root /mnt/<drive>/Apps/OrcastrationStation   # every step, nothing downloaded
bash scripts/install-prebuilt.sh --install-root /mnt/<drive>/Apps/OrcastrationStation
```

Downloads `observatory.exe`, the bridge (`observatory-bridge-linux-x86_64`) and `SHA256SUMS` from the kit's GitHub release for the
same version, verifies both programs **before** installing, then installs them like `deploy.sh` (copy to `.new`, prove by sha256,
rename) and makes the shortcut. With no `--install-root` it asks in a terminal; it never assumes a drive. `--version X.Y.Z` picks
another release, `--from DIR|https://URL` reads the files from a folder or a mirror. Prebuilt files exist for a Windows x86_64 window
and a Linux x86_64 bridge only. The release is built by `.github/workflows/station-release.yml` (a version tag publishes; a manual
run only keeps the files as a workflow artifact).

**Trust.** `SHA256SUMS` comes from the same release as the programs, so it catches a damaged download but **not** a tampered
release: whoever could swap a program could swap its checksum too. The check that holds is the build provenance: the release
workflow signs a record of which repository, workflow and commit built each program, and
`gh attestation verify <file> --repo Artekka/orcastration-kit` checks it. The installer runs that for both programs when `gh` is
installed and refuses to install if it fails. The bridge start check runs the downloaded bridge from a temporary folder, so a `/tmp` mounted `noexec` makes it fail; set `TMPDIR` to a folder that allows running programs and run the installer again. With no `gh` it installs on the checksums alone and prints one `WARNING` line;
install `gh` and run it again for the full check. Building from source needs no trust in a release.

## Build and run (from source, an equal option)

All commands run in WSL, from this folder (`station/` in the kit repository). The programs,
the config folders and the environment variables keep the working name `observatory`; the commands below
use those names as they are.

The rustup line downloads an installer script from sh.rustup.rs and runs it (`curl | sh`). To avoid that, install rustup by hand ([the manual install page](https://rust-lang.github.io/rustup/installation/other.html)) with `RUSTUP_HOME` and `CARGO_HOME` set to the same two folders, then continue at the `rustup target add` line.

```bash
# Toolchain: env.sh uses $OBSERVATORY_RUST_DIR (default ~/observatory-rust) for rustup, cargo and the
# target dirs, kept apart from any other Rust setup. Install into it once:
export OBSERVATORY_RUST_DIR=~/observatory-rust
RUSTUP_HOME=$OBSERVATORY_RUST_DIR/rustup CARGO_HOME=$OBSERVATORY_RUST_DIR/cargo \
  sh -c 'curl -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path'
. scripts/env.sh && rustup target add x86_64-pc-windows-gnu

bash scripts/gate.sh             # last line: GATE PASS (<N> tests)

# Try the UI with built-in sample sessions, no bridge needed (on the Linux side, with WSLg):
. scripts/env.sh && cargo run -p observatory-app -- --demo

# Install: builds both programs in release mode, runs the gate first, then copies
#   observatory.exe + VERSION.txt into the folder you choose, and the bridge into
#   ~/.local/share/observatory/bin (the app looks for it there), plus a desktop shortcut.
bash scripts/deploy.sh --dry-run --install-root /mnt/<drive>/Apps/OrcastrationStation   # see every step first
bash scripts/deploy.sh --install-root /mnt/<drive>/Apps/OrcastrationStation
```

`deploy.sh` has no default install folder: pass `--install-root`, set `OBSERVATORY_INSTALL_ROOT`, put
`install_root=<dir>` in `~/.config/observatory/deploy.conf`, or let it ask in a terminal. It refuses a dirty `station/` folder (the rest of the repository is not checked), a commit whose `station/` folder isn't
on `origin/main` (`--allow-unlanded` overrides), and any gate run whose last line isn't
`GATE PASS (<N> tests)`.

`deploy.sh` also works with the Station open. Windows will not replace a running `observatory.exe`, so
it moves the running one aside (`observatory.old-<build>-<n>.exe`) and installs the new one next to it.
The open app then shows a "restart to update" notice, with a **Restart now** button when nothing you
typed is still unsent. The next deploy or launch deletes leftover aside files. The prebuilt releases
carry no commit, so they never show this update notice. Any build shows a "different versions" notice,
with the same button, when the bridge speaks another protocol.

Builds are bounded for a machine several sessions share. `gate.sh` and `scripts/cargo-q.sh <cargo
args>` (one cargo command) wait for a host-wide slot of the kit's `gate-throttle.sh` (`$OBS_THROTTLE`,
this folder's `scripts/`, or the repository root's `scripts/`; with none they run unthrottled and say
so). Each cargo run uses at most 6 parallel jobs (`OBSERVATORY_BUILD_JOBS`; a `CARGO_BUILD_JOBS` you
set wins). If sccache is installed under the Rust dir
(`cargo install sccache --locked --no-default-features --root $OBSERVATORY_RUST_DIR/sccache`), trees
share compiled third-party crates; `OBSERVATORY_SCCACHE=0` turns it off.

App options: `observatory [--demo] [--bridge <path>] [--seats <A,B,…>]`. `OBSERVATORY_SEATS` does the same
as `--seats`.

## Config

The bridge reads one JSON file: `--config <path>`, else `$OBSERVATORY_BRIDGE_CONFIG`, else
`$XDG_CONFIG_HOME/observatory/bridge.json`, else `~/.config/observatory/bridge.json`. It lives outside
the repository. Every field is optional. Unknown fields are an error, which the bridge reports and then
starts with defaults, so a typo shows up instead of being silently ignored. Without a file, only sessions
started in the home folder appear, with a sidebar note saying where the file goes.

A full example with two kit teams, one with a screenshot gallery, plus the home folder:

```json
{
  "projects": [
    {
      "name": "web-shop",
      "root": "~/web-shop",
      "worktree_roots": ["~/web-shop-worktrees"],
      "gallery": ["~/web-shop/e2e/*/screenshots"]
    },
    {
      "name": "data-pipeline",
      "root": "~/code/data-pipeline",
      "worktree_roots": ["~/code/data-pipeline-worktrees"],
      "gallery": []
    },
    {"name": "~ (home)", "root": "~", "exact": true}
  ],
  "seats": ["Orca", "Atlas"],
  "cutoff_days": 7,
  "liveness_secs": 5,
  "coalesce_ms": 250
}
```

| key | default | meaning |
|---|---|---|
| `projects[].name` | required | the project's heading in the sidebar |
| `projects[].root` | required | the project's folder; a session belongs to the project whose `root` or `worktree_roots` contains its launch folder (longest match wins) |
| `projects[].worktree_roots` | `[]` | folders holding the project's kit worktrees; each subfolder counts as the project |
| `projects[].gallery` | `[]` | image folders for the Visuals view, scanned recursively; `*` / `?` in a path segment match any folder name |
| `projects[].exact` | `false` | claim only `root` itself, not its subfolders (use it for the home folder) |
| `seats` | `[]` | agent names shown as seats; with none set anywhere, the kit's default seat name `Orca` |
| `cutoff_days` | `7` | at startup, read only session files changed in the last N days (`0` = all) |
| `liveness_secs` | `5` | how often running processes are re-checked |
| `coalesce_ms` | `250` | updates to one session within this window go out together |

A leading `~/` means `$HOME`. The app reads this config once at startup, so restart it after changes.

## Typing to an agent: the safety rules

Typing is the only thing the Station does besides reading (plus saving the images you paste, and
answering a question, both below), so it is narrow on purpose:

- **Only on an explicit Send.** Nothing is typed until you click Send or press Enter (Shift+Enter is a
  new line). Nothing sends on startup, reconnect or focus, and a draft is never resent on its own.
- **Only to the selected agent's own live tmux pane.** At send time the bridge finds the pane from the
  running process tree (that agent's `claude` process and the tmux pane it is in), never by name. It
  refuses when the agent isn't running, isn't in tmux, or the process or pane is ambiguous.
- **Sent only when the agent's status is known to be safe.** Claude Code's session registry must say
  `idle` (the prompt is open), `busy` (a turn runs; the message queues) or `shell` (a shell command
  runs beside the open prompt). If it says `waiting` (a question or permission dialog is open), gives
  no status, or gives any other value, nothing is sent and the app says why.
- **Sent only while the idle input box is on screen.** Right before the paste and right before the
  Enter, the bridge reads the pane's visible text (`tmux capture-pane -p`, read only). It types only
  when Claude Code's idle input box is at the bottom of the screen; any other screen (a question, a
  permission dialog, a shell, an empty or unknown screen) refuses, and the app says why. If the screen
  can't be read, or the read takes over two seconds, the send is refused too. This catches a dialog
  that opened before Claude Code wrote "waiting" to its registry.
- The text is pasted as one block (`tmux load-buffer` + a bracketed `paste-buffer`, so newlines stay
  inside the message), the pane is checked again, then Enter is pressed once. If a re-check finds that
  something changed after the paste began, the app says the result is uncertain and keeps your draft.
  A change in the moment between the last check and the Enter isn't detected (see Known limits).
- **Pasted images go under the same checks.** Ctrl+V of an image into the message box adds it as a
  thumbnail (up to 4 per message, 5 MB each, PNG). On Send, the bridge saves each one as a new file in
  `~/.cache/observatory/paste/` (random name, readable only by you), checks the pane as above, pastes
  the file paths, and waits until Claude Code shows one more `[Image #N]` per image and none of the
  paths is left as text. Only then does it check the pane again and paste the text and press Enter.
  If the images don't attach, it stops: no text, no Enter, and the app keeps your draft. Saved images
  older than 30 days are deleted when the bridge starts.

## Answering a question: the safety rules

When an agent's terminal shows a question picker, the chat's message box is replaced by a card with
the question, its options and their descriptions, and "Type something" when the picker offers it. The
card is read from the agent's screen (`tmux capture-pane`, read only); it never presses a key to read.

- **Nothing is pressed until Submit.** Picking, typing or switching agents sends nothing. Submit is on
  only when the answer is complete, the bridge is connected, the agent runs in tmux and no answer is
  in flight. To leave a question unanswered, just leave the card: the Station never presses Cancel,
  Esc or the tab keys.
- **Only the question the card shows.** At Submit the bridge finds the pane as for a send (the agent
  must still be waiting on a question), reads the screen and checks that it is the same question
  and that it takes this answer.
- **Checked before every key.** Before each key: the same pane and process, the agent still waiting
  on the same question, and a fresh screen that plans the same next key. After each key the screen
  must show exactly the expected change (cursor moved, option marked, text typed). Any difference
  stops the answer; nothing more is pressed and nothing is retried.
- **A set, one tab at a time.** "Next" answers the tab on screen and stops once the terminal moves on;
  the review screen's answers are shown on the card and only "Submit answers" sends them.
- **The result is shown.** After the last key the bridge waits for the agent's log to record the
  answer: the card then says answered, refused (nothing was pressed) or uncertain (with what the
  terminal showed).

## Privacy checks in the gate

`scripts/gate.sh` runs two checks over this folder's tracked files before building:

- `scripts/clean-tree.py`: no term from a private denylist (`~/.config/observatory/denylist.txt`, one term
  per line: your name, email, machine and project names). The denylist itself is never committed.
  Matching ignores case and the joiners `_ - . / \ : = @` (so `Some_Name` and `some-name` match the
  same term, also split across two lines); a term written `=term` matches only as a whole word. Hits
  print as the term's line number, never the term. It also always fails on internal tracking-id
  shapes (a `V` or `O` in either case and a digit 1-9, or `DOC` in upper case only; then a dash, an
  optional `R` in either case, a number and at most one letter, as in `V<d>-<n>`, `V<d>-R<n>`,
  `V<d>-<n>b` and `DOC-<n>`), with or without a denylist.
- `scripts/real-data-check.py`: no fixture or source file carries a value copied from your real Claude
  logs (session ids, message ids, timestamps) or a real commit id. Test fixtures are synthetic and
  labeled as such.

Each check skips when its input is missing. Create `~/.config/observatory/strict-checks` (or set
`OBSERVATORY_STRICT_CHECKS=1`) to make a missing denylist or log folder fail instead.

## Known limits

- **A question that opens at the wrong moment.** The status and screen checks happen just before the
  paste. If the agent opens a question in the instant between those checks and the paste, the pasted
  text lands in the question, though the bridge doesn't press Enter on it (the checks before the Enter
  see the menu). Whether stray keys can pick an option in a real dialog hasn't been tested.
- **A change right before the Enter.** The last checks (status, pane, screen) run just before Enter is
  pressed. If a question opens in the few milliseconds between them and the Enter, it isn't detected,
  and the Enter goes to whatever is on screen then. Nothing checks the pane after the Enter.
- **The screen check depends on how Claude Code draws its input box.** A send types only when the
  bottom of the pane shows the input box as Claude Code 2.1.322 draws it: a rule of `─` (it may
  carry the session name), the `❯` prompt row and any typed rows, a second rule, then up to six
  status or hint rows that start with two spaces. That shape comes from real `tmux capture-pane`
  captures. If a future Claude Code draws the box differently, every send is refused until the
  check is updated: an unknown screen refuses, it never sends. The refusal tests for the question
  menu and the permission dialog use shapes derived from Claude Code's code, not captured from a
  live dialog.
- **The question card depends on how Claude Code draws its picker.** The tests use screens captured
  from Claude Code 2.1.334, 2.1.337 and 2.1.354. A picker drawn differently is not read: no card
  appears and nothing is pressed.
- **What `shell` means is inferred, not documented.** Claude Code's registry reports `shell` for some
  live sessions. On one machine with ten live sessions (each registry file checked against its
  process's start time in `/proc`), every `shell` entry had a running shell child process and no idle
  entry did, so `shell` reads as "a shell command runs beside the open prompt". Sending is allowed
  for it. If a future Claude Code uses `shell` for something else, this rule needs checking again. Any
  status the bridge doesn't know is refused.
- **The privacy checks are heuristics.** `real-data-check.py` doesn't yet catch timestamps rounded to the
  second or with zeroed milliseconds, epoch-millisecond numbers, or ids with changed case or dashes.
  `clean-tree.py` doesn't catch a term inside base64 / `%xx` / HTML entities, or a term spelled only
  with hex letters inside a long hex run.
- **The log format is undocumented.** The parser follows Claude Code's local files as they are today and
  skips unknown record types. A new Claude Code version can still change what shows.
- Windows + WSL only. The app expects the bridge at `~/.local/share/observatory/bin/observatory-bridge`
  in the default WSL distro.
- Pages older than `cutoff_days` don't appear in the pages list. Raise it to see older ones, at some cost
  in startup time.

## License

Offered under the repository's license, for the kit's author to adapt. The bundled fonts keep their
own licenses (`crates/app/assets/fonts/*-LICENSE.txt`, `*-OFL.txt`).
