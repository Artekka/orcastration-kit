# Getting started — a seat + siblings

For someone who today opens a terminal and runs `claude` in one repo — on **Windows (WSL),
macOS or Linux**. One **seat** (an orchestrator session you talk to) plans, assigns,
verifies and merges for two or more **siblings** (builders), each in its own window. ([§3](#3-who-does-what-the-seat-and-the-siblings))

New words (seat, sibling, row, fence, gate …) are defined in [`GLOSSARY.md`](GLOSSARY.md).
Want the big picture first? [`HOW-IT-WORKS.md`](../HOW-IT-WORKS.md) explains the whole loop in one diagram (`kit-init` offers it at the end of setup).

## 0. What you need

- **Windows (WSL), macOS or Linux**, with Claude Code installed (`claude --version` works in
  your terminal; on Windows, inside WSL).
- A git repo (e.g. `~/projects/myapp`) with a remote you can push to.
- The launch script picks how to open windows on your machine — see the per-OS notes below.
- **A recent Claude Code** — run `claude update` first. The seat and siblings talk to each other
  with Claude Code's **built-in** SendMessage / ListAgents tools (nothing to install); they are
  newer features, so an old version may not have them. **Tested on Claude Code 2.1.322.** The kit
  relies on: cross-session SendMessage / ListAgents, plugin skills that run a command before the
  skill text loads (`/orcastration-kit:orient-brief`), and hooks that add context
  (PostToolUse / UserPromptSubmit, for the context guard).
- **python3** (context measurement and the context guard) and **flock** (the gate throttle; on
  macOS `brew install flock`; without it the throttle warns and runs your gate unthrottled).

### Windows (WSL)

You open **CMD**, type `wsl`, and run `claude` inside WSL. Claude Code must be installed
**inside WSL** (`claude --version` works after `wsl`). Keep the repo in the Linux filesystem
(`~/…`), not under `/mnt/c/…`, and with no spaces in its path — git and worktrees are much
faster there, and the Windows launcher requires it. **With tmux installed (recommended:
`sudo apt install -y tmux`), the team opens in one tmux session named after the repo**: run
`tmux attach -t <repo>` to see it. A session in tmux is recycled in place, in its own window. Without
tmux, windows open as **Windows Terminal** tabs if you have it, else as plain console windows; each
recycle then opens a new tab. `terminal: wsl-wt` in the team block keeps tabs even with tmux. To
start the seat in tmux by hand (after a reboot, for example):
`bash scripts/tmux-session.sh --seat Orca --model 'opus[1m]' --prompt '/orcastration-kit:orchestrate'`.

**Optional, for a host that runs many sessions (WSL):** Windows can kill the whole WSL VM when it runs out of commit memory,
and nothing is logged inside Linux when it does. Two optional pieces help:
- `bash scripts/mem-logger.sh start` takes one memory sample a minute (Linux numbers, Docker, and the Windows commit numbers
  through `powershell.exe`) into `~/.orcastration-kit/mem-log/`, kept 14 days. After a crash, the last samples show what held
  the memory. `bash scripts/mem-logger.sh --unit-command` prints one command that runs it as a systemd user unit, so it also
  starts after a reboot (WSL needs `systemd=true` under `[boot]` in `/etc/wsl.conf`).
- Linux keeps freed file data as page cache, and WSL hands that memory back to Windows slowly. A root cron line can drop the
  page cache when it grows past a limit. Install it yourself, as root (the example drops it every 15 minutes when the cache
  is over 16 GB; pick a limit that suits your machine):
  ```
  echo '*/15 * * * * root c=$(awk '"'"'/^Cached:/{print int($2/1048576)}'"'"' /proc/meminfo); [ "$c" -gt 16 ] && sync && echo 1 > /proc/sys/vm/drop_caches' | sudo tee /etc/cron.d/wsl-drop-cache
  ```
  The cron service must run (`sudo service cron start`, or systemd). The trade: file reads after a drop are slower for a
  short while. Remove the file to stop it.

Git Bash without WSL also works, less well: windows open as `cmd.exe` consoles, but Git Bash
has no `pgrep`, so the scripts can't see which sessions are running — recycling opens the fresh
window and asks you to close the old one yourself.

### macOS

Use Terminal or iTerm2. Windows open in **iTerm2** when you run the setup from iTerm2 (or it's
running), else in **Terminal**. The first time, macOS asks whether your terminal may control
Terminal/iTerm2 ("automation" permission) — allow it, or no windows appear.

**Two safety checks need Linux or WSL and do nothing on macOS:** the `clock-time-guard` hook
(it reads the seat name from `/proc`) and the recycle's unsent-text check (it reads the old
session's pane from `/proc/<pid>/environ`; on macOS `recycle-sibling.sh` prints a warning that
the input box was not read and recycles anyway).

### Linux

On a desktop session, windows open in your terminal emulator: `$TERMINAL` if you set it, else
the first one found of x-terminal-emulator, gnome-terminal, konsole, xfce4-terminal, kitty,
alacritty, wezterm, foot, xterm.

### Over SSH, headless, or already in tmux

If you run the setup **inside tmux**, each session opens as a new tmux window (on any OS). Over
**SSH** or on a machine with no desktop, the sessions open in a detached tmux session named
after the repo — attach with `tmux attach -t <repo-name>` (the script prints the exact
command). No tmux installed → the script prints one command per window for you to run.

**Want tmux to be the way you work?** Run `bash scripts/tmux-session.sh --seat Orca --model 'opus[1m]'`. It creates the tmux session for this repo (named after the repo, or `RECYCLE_TMUX_SESSION`), opens the seat in its own window and attaches. Add `--install-command orca` once and `orca` starts or reaches the same session from any directory. Every later `start-team.sh` or `recycle-sibling.sh` window joins that session. After a reboot, run the command again; tmux does not survive one. If you also launch from outside tmux, use RECYCLE_TMUX_SESSION, not --session, to rename the session: only the variable reaches `start-team.sh` and `recycle-sibling.sh`. Full options: the header of `scripts/tmux-session.sh` and "If you use tmux" in the README.

To see what your machine supports: `bash scripts/start-team.sh --terminal list`. To pick one
yourself, ask Claude ("open the team in tmux"), set `terminal:` in the `team:` block of
`docs/orchestration/ORCHESTRATION.md`, or pass `--terminal <backend>`.

## 1. Install the plugin (once)

In a terminal (on Windows: a WSL terminal), **from inside the repo you want to use it in**
(type these at the normal `$` prompt, not inside Claude):

```bash
cd ~/projects/myapp
claude plugin marketplace add Artekka/orcastration-kit
claude plugin install orcastration-kit@artekka-kits --scope project
```

`--scope project` turns the kit on for **this repo only** — your other projects are
untouched. (Use `--scope local` instead if you don't want the setting committed for
collaborators.) Repeat the `install` line inside any other repo you want it in.
Already inside Claude? The same commands work as `/plugin marketplace add …` and
`/plugin install …`; restart Claude afterwards.

## 2. Set up your repo (once per repo)

Open **one** terminal in the repo and start Claude. On Windows, that's one CMD window:

```
wsl
cd ~/projects/myapp
claude
```

On macOS or Linux: `cd ~/projects/myapp && claude`.

In that Claude session run:

```
/orcastration-kit:kit-init
```

It creates the board, your project settings, the status doc and log, and the launch scripts,
and asks you a few questions:

| It asks | Example answer |
|---|---|
| Gate command + the line that proves it passed | `npm test` → `Tests: 42 passed, 0 failed` |
| Deploy command (or "none") | `npm run deploy` |
| A validator (optional) | "none" for now |
| Locked files (optional) | `src/pricing.ts` |

Last, it asks **three questions** — whether to start the team now (and how many siblings),
which permission mode the sessions should use, and whether separate worktrees per session are
advised or enforced. The git guard (below) follows your first answer: **on** if you start a
team.

**Starting the team:** answer with a team size ("Seat + 2 siblings"), approve the one command it runs,
and the windows open: **Orca** (the seat) and **Sib1**, **Sib2** (siblings). The setup summary
says how they open on your machine ("Windows will open via: …"). You can close the setup session; continue at [§3](#3-who-does-what-the-seat-and-the-siblings).

**Start with 1 seat + 2 siblings.** You can change the team size, names, permission mode or worktree setting at
any time — just ask Claude to change it.

**Permission modes** (saved in `docs/orchestration/ORCHESTRATION.md`, so recycled sessions reopen the same way):

- **Normal** (recommended) — each session asks you before risky actions, in its own window.
  Safest while you learn the workflow.
- **Auto** (`--permission-mode auto`) — Claude Code's automatic permission checks decide most
  actions instead of prompting you, so the team runs with fewer interruptions.
- **Accept edits** (`--permission-mode acceptEdits`) — file edits are approved automatically;
  commands still ask.

Change it later by asking Claude ("switch the team to normal permissions"), by editing
`permission_mode:` in the `team:` block, or with `bash scripts/start-team.sh --mode auto`.
It applies to sessions opened from then on.

**Worktrees: advised vs enforced** (saved as `worktrees:` in the same `team:` block). Either way,
every session is instructed to work in its own git worktree, so two sessions never edit the same
checkout at once.

- **Advised** (recommended) — the instruction only; nothing blocks an edit. Pick this if your
  workflow deliberately shares one tree or file between agents (pairing two sessions on one
  branch, a helper agent writing into the tree another session owns, one-person repos), or while
  you learn the workflow.
- **Enforced** — a hook blocks file edits in the main checkout, so a session that forgot to
  create its worktree is stopped and told how. The board, the log and the status doc stay
  editable in place (they are committed within seconds by design), as does anything outside the
  repo. Pick this once several sessions run at the same time and a stray edit on main has cost
  you work.

Switch any time by asking Claude ("enforce worktrees", "make worktrees advised again"), or by
editing `worktrees:` in `docs/orchestration/ORCHESTRATION.md`. It takes effect on the next edit.

**Work folder: `.work/` (optional)** (saved as `work_layout: enforced` in the same `team:` block; default off). By default every
session picks its own place for a work tree, an evidence folder and a log. With the key on, a project keeps all of it in ONE
git-ignored folder, `.work/` in the main checkout: `trees/rows/<row>/<session>` for work trees, `rows/<row>/` for evidence and
verdicts, `seat/`, `logs/` and `archive/`. Every script and skill asks `bash scripts/work-path.sh` where a place is. Adopt it with
`bash <kit>/scripts/work-init.sh` run in the main checkout (a dry run first; `--apply` writes). It prints the key line, and no step
writes the key: turning it on is yours. With the key off nothing changes. The team block and its keys: `templates/ORCHESTRATION.md`.

**Git guard: on** (saved as `git_guard:` in the same `team:`
block; kit-init sets it when it starts the team). Four git habits that
are harmless alone damage other sessions' work in a shared repo:

| Blocked when on | Why | Claude is told to use |
|---|---|---|
| `git stash` (except `list` / `show`), `--autostash`, an autostash setting | Stashes are shared by every worktree; a pop can take another session's work | commit WIP on its branch, or copy to a scratch dir |
| `git add -A` / `--all` / `.` / `*` / `..` / `-u` with no paths | Stages other sessions' uncommitted files | `git add <explicit paths>` |
| `git commit -a` / `--all` | Same, at commit time | `git add <paths> && git commit` |
| `git pull --rebase` | Races on the shared `.git/FETCH_HEAD` | `git fetch origin && git rebase origin/main` |
| `git push -f` / `--force` / `--force-with-lease` / `--mirror` / `+branch` | Rewrites a branch other sessions pulled, reviewed or built on | add commits on top or `git merge origin/main`, so the push stays a fast-forward |
| `<cmd>; git commit` | `;` commits even when the gate before it failed | `<cmd> && git commit` |
| `git reset --soft origin/<branch>` | Once that branch moved, the next commit silently reverts its newer commits | `git reset --soft $(git merge-base HEAD origin/main)`, then read `git show --stat` |

It only reads Claude's Bash commands (quoted text and commit messages that merely *mention* these
are fine); you can still run anything yourself in your own terminal. Change it with "turn on the
git guard" / "turn off the git guard", or `git_guard: on|off`.

Want to reopen missing windows? Run `bash scripts/start-team.sh` (or ask
Claude to). Sessions already running are skipped; `--dry-run` previews without opening anything.

## 3. Who does what: the seat and the siblings

| Seat (Orca) | Siblings (Sib1, Sib2, …) |
|---|---|
| Talks to **you**. Give it tasks in plain language | Talk to the seat, not to you |
| Turns tasks into board rows, each with a file "fence" | Build one row at a time in their **own git worktree** (`.work/trees/rows/<row>/<session>` when the work folder is on) |
| Assigns rows so fences never overlap | Report at milestones: claimed → failing test → passing → done |
| Picks a **different** sibling to verify each finished row | Verify each other's rows when asked (never their own) |
| Merges rows onto main **one at a time**, runs the gate | Never merge to main, never deploy |
| Deploys in batches ("wave trains"; `assemble-train` builds one, a validator runs `audit-train` on it), keeps the log | Send any question or permission prompt to the seat |
| Asks you for decisions and approvals — all in its window | — |

Your job: talk to the seat window. You can ignore the sibling windows — if a sibling needs
you, the seat says so.

**Deploys:** by default (`deploy_policy: ask` in the Deploy block of `ORCHESTRATION.md`) the seat asks you before
every deploy. Say "deploy on your own when green" to switch to `auto-when-green`: a train whose rows all passed
their independent check and whose gate is green ships without a question, and the seat tells you what shipped.
**Questions:** with `questions: non-blocking` the seat asks in plain text, keeps everything else moving and
re-asks when you next type; the default `blocking` waits at the prompt. **No session cap:** `scripts/where-to-run.sh` places a launch by CPU load and refuses it under a memory floor, on one machine or two (README, "A second machine"). Before v0.21.0: `max_sessions` in the
team block warns before a launch would pass the number of sessions your machine can carry.

**Check the sessions can hear each other** (once, after the windows open): in the seat window ask
*"list the other Claude sessions"*. If it names Sib1, Sib2 … messaging works. If it doesn't,
run `claude update` in each window and restart the team. Even without messaging the workflow
still runs — the board file (`docs/orchestration/AGENT_BOARD.md`) is the guaranteed channel:
siblings post `AVAILABLE` / status lines there and the seat reads it. It's just slower, because
nobody gets pinged.

## 4. What you get

| Piece | What it is |
|---|---|
| `/orcastration-kit:orchestrate` | The seat's loop — plans, assigns, verifies, merges, deploys, recycles |
| `/orcastration-kit:orient` | A fresh session catches up and tells the seat it's READY |
| `/orcastration-kit:board` | Claiming, updating and archiving board rows |
| `/orcastration-kit:orient-brief` | Lean start for a builder: the row's brief and the seat banner arrive already loaded (`/orcastration-kit:orient-brief <ROW>`) |
| `/orcastration-kit:assemble-train` · `/orcastration-kit:audit-train` | Land approved rows onto a train branch one merge at a time with a dry run · a validator checks the finished train before it ships |
| Status HUD (optional plugin) | A band above the prompt showing every session's context fill, model and activity. `kit-init` asks once (default: no); `/hud band`, `/hud pane`, `/hud off`, `/hud quiet` switch it. Host load meters work on Linux and WSL only |
| `/orcastration-kit:falsify` | Prove a new test or guard can actually fail (mutation check) before trusting it |
| `/orcastration-kit:reconcile` | Merging one finished worktree onto main and re-running the gate |
| `/orcastration-kit:retro` | Closing a session: lessons saved, board updated, work committed |
| `/orcastration-kit:verify-feature` | Subagent verification — fallback when no sibling is free to verify |
| `/orcastration-kit:post-feature` · `/orcastration-kit:kit-init` · `/orcastration-kit:bootstrap-project` | Per-feature checklist · repo setup · new-project setup |
| SessionStart hook (automatic) | Every fresh session in a repo with a board is told to orient and report to the seat. Silent in other repos |
| Worktree guard (PreToolUse hook) | Only with `worktrees: enforced`: blocks edits in the main checkout except board/log/status files. Silent otherwise |
| Git guard (PreToolUse hook on Bash) | Only with `git_guard: on`: refuses `git stash`, `git add -A` / `.`, `git commit -a`, `git pull --rebase`, a force-push, `<cmd>; git commit`, `git reset --soft origin/…` and tells Claude the safe command. Silent otherwise |
| `docs/orchestration/AGENT_BOARD.md` | The shared board: who is doing what, and which files they own |
| `docs/orchestration/ORCHESTRATION.md` | Your project's settings: gate, deploy, team names, doc paths |
| `docs/AI_CONTEXT.md` · `docs/timeline/build-log.md` | Status doc (read first by every session) · append-only history |
| `scripts/start-team.sh` · `scripts/recycle-sibling.sh` · `scripts/ctx-fill.py` | Open the team · replace a full session · measure a session's context |
| Memory | Automatic: Claude Code keeps per-project memory under `~/.claude/projects/…/memory/`; `retro` saves lessons there |

**What the WORK/QUIET chip does and when you'll see it:** The chip is a switch for the kit's quiet mode. QUIET holds every NEW test/gate run started through `scripts/gate-throttle.sh` while you use the machine yourself; runs already going finish, and WORK lets new ones start normally. It only helps if your team runs its gate through that throttle, so the chip appears only when `scripts/quiet-mode.sh` exists in the session's directory (or quiet mode is already on). No throttle, no chip. If a press fails, the chip turns red and says `failed` for a minute, and the toast says why. `/hud help` repeats this, and `quietModeRequiresFile` changes the file it looks for (empty always shows the chip).

## 5. Recycling when a session fills up

Long sessions degrade as their context fills. The kit replaces them cleanly instead of `/compact`.

1. Each session measures itself with `python3 scripts/ctx-fill.py`. On a 1M-token model it
   self-reports around **350K** and hands over by **400K** (200K model: ~120K / ~150K; tell it which with `--window 1m|200k`).
   Optional: show it permanently in the status bar — add
   `"statusLine": { "type": "command", "command": "bash scripts/statusline-ctx.sh" }` to
   `.claude/settings.json` (or ask Claude: "add the context statusline"). It turns yellow at the
   self-report mark and red at handover.
2. The seat tells that sibling to retro. The sibling saves lessons, updates the board,
   commits, and replies **"retro complete"**.
3. The seat runs `bash scripts/recycle-sibling.sh Sib1 --model 'sonnet[1m]'` (the model for
   that lane; see "Model per lane" below): the fresh session starts **in the same tab**, because every
   tab the kit opens runs a small respawn wrapper (`scripts/sibling-shell.sh`). A session you
   started by hand has no wrapper, so its first recycle opens a **new window** (the way
   `start-team.sh` does on your machine: Windows Terminal, Terminal/iTerm2, your Linux emulator or a
   tmux window) running one, and closes the old one only after the fresh one is up. `--dry-run`
   prints `mode: in-place` or `mode: new-tab`; `--new-tab` forces the new window.
4. The seat recycles itself the same way after writing a handover note on the board. If the
   script can't run, the seat asks you to close that window and relaunch it with
   `claude --name <Name> --model <model> /orcastration-kit:orient` (siblings) or
   `claude --name <SeatName> --model 'opus[1m]' /orcastration-kit:orchestrate` (seat). A bare `/clear`
   keeps the terminal's OLD model; if you do `/clear`, run `/model <model>` first.

### Model per lane

Not every row needs your strongest model, and a fresh session must never start on whatever model the
old terminal happened to have. The seat picks a model **by work type** when it launches a session:

| Work | Model |
|---|---|
| Heavy reasoning and verification (core logic, migrations, security, money, every READ of those), the seat, the validator | `opus[1m]` |
| Routine features, UI, plumbing, test-only fixes | `sonnet[1m]` |
| Board and log entries, write-ups, anything stating SHAs, counts or verdicts | `sonnet[1m]` (facts need a model that doesn't fabricate) |
| Copy changes, mechanical sweeps, searches that only locate code | `haiku` (the small model never writes facts) |

`scripts/recycle-sibling.sh <Name> --model <m> [--effort <e>]` and `scripts/start-team.sh --model <m>`
always pass the model explicitly. Change the default for every launch with `model:` in the team block
of `docs/orchestration/ORCHESTRATION.md`. A bad value exits 64 before anything launches; `--dry-run`
prints the model and effort. Bounded one-off jobs (a search, a mechanical sweep) can be subagents; long
builds and every verification are sessions. Details: the orchestrate skill, "Model per lane".

### Lean start for a builder

The seat writes a **brief file** per row (`docs/orchestration/briefs/<ROW>.md`, from
`templates/briefs/_TEMPLATE.md`) and the builder starts with `/orcastration-kit:orient-brief <ROW>`
(the brief and the board banner arrive already injected into the skill text, so there is nothing to read first):
the brief + the board banner, then READY. A full orient reads a whole project to learn one row; the
brief is the row. Keep `CLAUDE.md` slim too (`docs/orchestration/CLAUDE-slimness.md`): it is re-read on every
turn of every session.

## 6. Common failure modes

| Symptom | Cause → fix |
|---|---|
| Siblings sit idle; the seat says nobody is ready | Siblings end orientation with a READY message. Tell the sibling: "send READY to the seat" |
| No new windows appear | Run `bash scripts/start-team.sh --dry-run` to see which terminal it picked and why; `--terminal list` shows the alternatives. On macOS, allow the "automation" prompt. Over SSH / tmux-detached: `tmux attach -t <repo-name>`. Still nothing → see Advanced, open them by hand |
| Sessions keep asking for permission | That's Normal mode. Ask Claude to "switch the team to auto permissions", or say yes in each window |
| `start-team.sh` exits 2 | It found no terminal it can open windows in (no WSL, tmux, macOS, desktop emulator). It prints the `claude --name …` command for each window — run them by hand, or install tmux |
| `Cannot rebase onto multiple branches` | Someone used `git pull --rebase`. Use `git fetch origin && git rebase origin/main` |
| `cannot lock ref 'refs/remotes/origin/main'` | Two sessions fetched at once. Harmless — run it again |
| Your edit shows up inside someone else's commit | Someone ran `git add -A` or edited outside a worktree. Stage explicit paths only |
| Work disappeared after `git stash pop` | Stashes are shared between worktrees. Never stash; commit instead |
| Tests green in a sibling, red on main | The gate ran from the wrong folder. Run it from inside your own worktree |
| A session gets vague or repeats itself | Context is full. Measure with `ctx-fill.py`; retro and recycle. Turn on the context guard (`ctx_guard: on`) so sessions are told for you |
| "SendMessage / ListAgents is not available" | They are deferred tools: load them first with ToolSearch (`select:ListAgents,SendMessage`). Still missing → `claude update` |
| A message fails with "N agents are named X" | `ListAgents` shows several sessions with that name (old ones linger in the list). Resend to `X [ref]`, the ref from the listing |
| `orient-brief` prints `NO BANNER` | No live `ORCHESTRATOR ACTIVE` section on the pushed board (only superseded ones, or the seat never pushed). Ask the seat to push its banner |
| `orient-brief` prints `NO BRIEF` | The brief is neither on origin nor in this checkout. The seat must commit + push `docs/orchestration/briefs/<ROW>.md` before assigning |
| `recycle-sibling.sh` exits 3 | The old session still has live shells (a background gate, a loop); a recycle would kill or orphan them. Wait, or have that session stop them; `--force` only if they are disposable. An idle session refused over a shell that is gone a moment later: set `LAUNCH_LIVE_RECHECK=3` (the guide's "If a recycle is refused" explains the two-look check) |
| A recycle opened a new tab instead of reusing the old one | The old session was started by hand (not under `sibling-shell.sh`), or no `setsid` (macOS) for a seat self-recycle, or Git Bash. It moves over at its next recycle |
| Gates never start | Quiet mode is on (`bash scripts/quiet-mode.sh status`), the load is above `GATE_MAX_LOAD`, available memory is below `GATE_MIN_FREE_MB` while one gate already runs, or all `gate_slots` are busy (status lists who) |
| The hooks do nothing | They are opt-in: the repo needs `docs/orchestration/.kit-hooks`, plus `git_guard: on` / `ctx_guard: on` / `safety_guards: on` / `worktrees: enforced` for each guard |

## 7. Changing things later

Nothing here is fixed. Ask Claude — in the seat's window, or any Claude session in the repo —
and it will make the change for you. For example:

| You say | What changes |
|---|---|
| "make it 3 siblings" | `siblings:` in the `team:` block; `start-team.sh` opens Sib3 |
| "switch the team to normal permissions" | `permission_mode:` in the `team:` block; applies to sessions opened from then on |
| "open the team in tmux" / "use iTerm" | `terminal:` in the `team:` block (`tmux`, `tmux-detached`, `macos-iterm`, … or `auto`) |
| "enforce worktrees" / "make worktrees advised" | `worktrees:` in the `team:` block; takes effect on the next edit |
| "turn on the git guard" / "turn off the git guard" | `git_guard:` in the `team:` block; takes effect on the next command |
| "rename the siblings to Worker1…" | `prefix:` in the `team:` block (then recycle the old windows) |
| "deploy on your own when the train is green" / "ask me before deploying" | `deploy_policy: auto-when-green` / `ask` in the Deploy section of `ORCHESTRATION.md` |
| "ask me questions without blocking" / "go back to blocking questions" | `questions: non-blocking` / `blocking` in `ORCHESTRATION.md` |
| "add my second machine" | `bash scripts/where-to-run.sh --set-second you@address`, then `--check-second` |
| "install the status HUD" / "turn the HUD off" | `claude plugin install status-hud@artekka-kits`, then `/hud off` to hide it |
| "our tests run with `make check` now" | the Gate section of `docs/orchestration/ORCHESTRATION.md` |
| "deploy with `npm run release`" | the Deploy section of `ORCHESTRATION.md` |
| "add a column for reviewer to the board" | `docs/orchestration/AGENT_BOARD.md` layout |
| "make orient also read docs/ARCHITECTURE.md" | a project-level copy of the skill in `.claude/skills/` |

## 8. Advanced / customize

- **Other names, sizes or modes:** `bash scripts/start-team.sh --seat Lead --prefix Dev --siblings 3 --mode auto`,
  or set them once in the `team:` block of `docs/orchestration/ORCHESTRATION.md`.
- **Opening a session by hand** (no automatic windows, e.g. native Windows without WSL): one terminal per session,
  in the repo:
  ```
  claude --name Orca --model 'opus[1m]' /orcastration-kit:orchestrate    # add --permission-mode auto etc. after the name
  claude --name Sib1 --model 'sonnet[1m]' /orcastration-kit:orient
  claude --name Sib2 --model 'sonnet[1m]' /orcastration-kit:orient
  ```
  Always pass `--model` (the lane's model, "Model per lane" above): a session started without it runs on
  whatever the account default is, and a bare `/clear` in an old terminal keeps that terminal's model, so relaunch with `--model`.
  `--name` (long form, first) is required: sessions message each other by that name, and the
  scripts find a running session by matching `claude --name <Name>`. Keep names one word.
- **A dedicated validator:** add a sibling that only verifies and never builds, and name it
  in ORCHESTRATION.md → Validator seat. It is independent of every row by construction.
- **Upgrading the plugin:** `claude plugin marketplace update artekka-kits`, then
  `claude plugin update orcastration-kit@artekka-kits`, restart sessions, and re-run
  `/orcastration-kit:kit-init` (it only adds what's missing). Coming from 0.16 (the old plugin id): follow
  "Upgrading from 0.16" in the README first; it is one install step.
- Further reading: `skills/orchestrate/SKILL.md` (the seat's loop) and `docs/LESSONS.md`
  (why each rule exists).
