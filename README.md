<p align="center"><img src="assets/orcastration-kit-logo.png" alt="Orcastration Kit logo: an orca leaping from a wave beside a gear" width="520"></p>

# Orcastration Kit

<p align="center"><img src="assets/orcastration-kit-banner.jpg" alt="An orca developer at a desk directing four agents on a screen under the Orcastration Kit logo" width="820"></p>

Run **several Claude Code sessions on one repo at the same time** without file collisions,
lost work, or confabulated green: a shared claimable board, one git worktree per session,
and every piece of work verified by a session that didn't build it. Proven on the origin
project: three concurrent sessions, ~15 workstreams, one evening, zero collisions.

## Quickstart — a seat and two siblings (5 minutes)

```bash
# 1. Install into your repo (normal shell, not inside Claude; on Windows run `wsl` first)
cd ~/projects/myapp
claude plugin marketplace add Artekka/orcastration-kit
claude plugin install orcastration-kit@artekka-kits --scope project

# 2. Set up the repo and start the team — inside Claude; tell it your test command,
#    then accept "Seat + 2 siblings" and approve the one command it runs
claude
/orcastration-kit:kit-init
```

Three windows open: **Orca** (the seat) and **Sib1**, **Sib2** (siblings). Talk only to the seat:

```text
You> add rows for: <task A>; <task B>, and get them built
Orca> filed rows, assigned A to Sib1 and B to Sib2 (disjoint file fences)
      ... Sib1 and Sib2 each build in their own worktree and report ...
Orca> Sib2 reads Sib1's row (contract only); B goes to a fresh verifier agent, because the seat never makes a mutual pair; both PASS; merged one at a time, gate green
```

That's the whole loop: the seat plans, assigns, routes verification and merges; the siblings build.
Walkthrough, Windows/macOS/Linux notes and failure modes: **[`docs/GETTING-STARTED.md`](docs/GETTING-STARTED.md)**.
How the whole loop fits together: **[`HOW-IT-WORKS.md`](HOW-IT-WORKS.md)**. Terms:
[`docs/GLOSSARY.md`](docs/GLOSSARY.md).

## One way to run it

A **seat** session plans, assigns, routes verification, merges one row at a time, deploys in trains and recycles full
sessions. You talk only to the seat; the siblings build. Start with the Quickstart above; reopen the windows later with
`bash scripts/start-team.sh` (opens the seat + 2 siblings), see [GETTING-STARTED §3](docs/GETTING-STARTED.md#3-who-does-what-the-seat-and-the-siblings).

This repo is a Claude Code **plugin** and its own **marketplace** (`artekka-kits`).
A project "depends" on the kit the way it depends on a package: install it, get the
workflow; upgrade it, get the newly distilled lessons.

## What's inside

| Piece | What it does |
|---|---|
| `skills/kit-init` | `/orcastration-kit:kit-init` — scaffold a project (board + overlay + scripts + CLAUDE.md section), idempotent |
| `skills/orchestrate` | the seat loop: banner, single-allocator, briefed rows, DAG + disjoint fences, sibling-session verification, one-at-a-time reconcile, wave-train deploys, LOG slot, sibling + seat recycling, approvals through the seat |
| `skills/orient` | session orientation: multi-session non-negotiables, five-bullet state, READY signal to the seat |
| `skills/board` | claim/update/close rows, per-session prefixes, the shared-checkout write recipe, status-not-narrative + archiving |
| `skills/verify-feature` | subagent verification — the fallback when no independent sibling session is free |
| `skills/orient-brief` | `/orcastration-kit:orient-brief <ROW>`: the lean start for a builder: the row's brief and the live seat banner arrive already loaded, then one READY line to the seat |
| `skills/orient-read` | `/orcastration-kit:orient-read <ROW>`: the reader's start (a READ session): the same loaded brief and banner, then a `READY-READ` line with an independence disclosure; contract only, never edits, reports to the seat |
| `skills/assemble-train` · `skills/audit-train` | release trains: the seat lands approved rows one merge at a time with a dry run (`trial.sh`, `cptrial.sh`, `gsum.sh`) · a validator sweeps the finished train (`audit.sh` exits 0 when every merge is clean, 1 when a line needs explaining, 2 on a usage error) |
| `deploy_policy: ask \| auto-when-green` | the Deploy block of `ORCHESTRATION.md`: whether the seat asks you before every deploy (default) or deploys a green, audited train on its own and tells you after |
| `scripts/read-handoff.sh` | the seat's READ hand-off check as one command: gate evidence names the sha (`--log`, or the project's `receipt check:` key), origin's branch is at it, the brief holds no result line, no verdict exists yet; one line, an exit code a step; read only |
| `scripts/job-run.sh` | run a proof, sim or probe longer than a minute that is not a gate: its own job slots (`job_slots`), the throttle's load and memory rule, hold files read before each start, start order, a time limit that counts running time only, `--pause`/`--resume`/`--stop`/`--status`, the `capped-run.sh` cap |
| `scripts/gate-throttle.sh` · `scripts/quiet-mode.sh` | run heavy commands through N machine-wide slots plus a priority slot (`gate_slots`); a second slot only while 3 GB of memory is available (`GATE_MIN_FREE_MB`); `--log <file>` writes the gate's log with the tested commit first and its exit code last; first come, first served, load-aware (tasks stuck in D state are not load), ONE slot per worktree (exit 3; `GATE_ALLOW_SECOND_SLOT=1` is the seat's escape), the priority list re-read on every poll, a TERM/HUP stops the command's whole process tree, and the command gets `GATE_WORKERS` (CPUs / slots, at least 2); **deploy mode**: while a priority gate runs, new normal gates wait and every other running gate's process tree is confined (taskset, reversible, nothing signaled) to the first 25% of the CPUs (`GATE_DEPLOY_OTHERS_PCT`, at least 2), each process getting its own mask back on exit, on a dead owner and at the next start; `gate_reuse_check:` / `GATE_REUSE_CHECK` asks first whether the tree already has a green record (a hit exits 0 without queueing) · quiet mode holds every new run while you use the machine (`status` also says whether deploy mode is on) |
| `station/` | **optional** Orcastration Station, adapted from Omar's Observatory: a Windows window (plus a WSL bridge) that watches every agent of several teams and can type to one in tmux; see the README section "Orcastration Station"; `kit-init` asks (default: CLI) |
| `plugins/status-hud` | **optional** second plugin (`status-hud@artekka-kits`): a band or pane that shows every session's context fill, model and activity; `kit-init` asks (default: no), `/hud band\|pane\|off\|quiet` switches it. Host meters work on Linux and WSL only |
| `HOW-IT-WORKS.md` · `docs/how-it-works.html` | the guide to the whole loop: one diagram, one short section per system (what it does, why it exists, which setting changes it), and how to make it your own |
| `skills/falsify` | mutation-prove a guard/test can fail: commit GREEN first, diff-verified mutant, prediction written before the run, red observed unfiltered, byte-clean restore, re-green |
| `skills/reconcile` | land one worktree at a time onto main, push merges immediately, re-prove the gate there |
| `skills/retro` | session close-out; in orchestrator mode skips deploy and replies "retro complete" to the seat |
| `skills/post-feature` · `skills/bootstrap-project` | per-feature close-out checklist · bare directory → kit-adopted project |
| `agents/verifier.md` | the read-only verifier subagent (contract-only, four checks, structured verdict) |
| `hooks/` | SessionStart hook: fresh sessions in a repo with a board are told to orient and send READY to the seat; silent no-op elsewhere · `worktree-guard.sh` (PreToolUse on Edit/Write/MultiEdit/NotebookEdit): with `worktrees: enforced` in ORCHESTRATION.md, blocks edits in the main checkout except `docs/orchestration/**`, the log and the status doc; no-op otherwise (the default is `advised`) · `git-guard.sh` (PreToolUse on Bash): with `git_guard: on`, blocks `git stash` (except list/show; also `--autostash` and the autostash setting), `git add -A`/`.`/`--all` (and root pathspecs such as `*`, `..`, `/`, `$PWD`), `git commit -a`, `git pull --rebase` with the safe alternative; no-op otherwise (default `off`) · `discard-guard.py`, `pkill-full-guard.py`, `prettier-dir-guard.py`, `conflict-marker-guard.py`, `bash-rules-guard.py` (PreToolUse on Bash) `sendmessage-sha-guard.py` (PreToolUse on SendMessage), `write-rules-guard.py` (PreToolUse on Write/Edit) and `ask-seat-only.py` (PreToolUse on AskUserQuestion): with `safety_guards: on`, refuse a discard of uncommitted edits (also a raw restore inside an untracked script the command runs), `pkill -f` (also a `kill` fed from `pgrep -f` or `ps | grep`), `prettier --write` on a directory, a commit that would carry a conflict marker, three command habits (a background run that commits before its gate, an edit and its commit joined by `;`, a status read after `<tool> | tail`; each with an escape variable), a message that names a sha git cannot resolve, a Write or a rewriting Edit of the append-only log, a haiku writer of the log, board or status doc, and a question dialog for the human from any session but the seat or a hand-started unnamed one (python3; they fail open, except `ask-seat-only`, which fails closed: a wrong allow reaches the human's phone) · `secrets-guard.sh` (PreToolUse on Read/Grep and Bash): with a `never_read:` list in ORCHESTRATION.md → Secrets, refuses reading, searching or naming a listed path (key stores); no list, no guard · every blocking hook appends one line per block to `~/.orcastration-kit/hook-blocks.log` (time, hook, kind, session, folder, reason; `KIT_HOOK_BLOCK_LOG` overrides the path), so `cut -f2 ~/.orcastration-kit/hook-blocks.log | sort | uniq -c` counts which rules are hit. Tests: `bash tests/run.sh` |
| `hooks/rule-needs-check-guard.py` · `scripts/rule_census.py` · `scripts/rule_enforce.py` | **on by default** in a repo with the `.kit-hooks` marker (`rule_checks: off` turns it off): a Write or Edit that ADDS an order (must, never, always, only, do not, no X without) to CLAUDE.md, a rules folder, a skill, a handover or take file or a feedback memory is refused unless the same write holds `enforced by: <a hook, test or script file that exists>` or `enforcement row: <a row id>`. `python3 scripts/rule_census.py check` is the gate command (first run writes the census, every rule `text`; later runs fail on a rule with no row and on an unenforced rule with no build row), `count` prints the one-line count that `orient` and the seat's take step show. One optional config, `docs/orchestration/rule-checks.config.json`; see `docs/RULE-CHECKS.md`. python3; fails open (PreToolUse) |
| `hooks/launch-load-guard.py` | with `safety_guards: on`: a `recycle-sibling.sh --here` or `--host <target>` launch asks `scripts/where-to-run.sh` first; one that names the busier machine is refused unless the command states `WHERE_REASON="<why>"`, one that names a machine under its memory floor is refused (a `--here` recycle of a session that runs here passes). With neither flag the launcher picks the machine itself. Fails open (PreToolUse) |
| `hooks/recycle-after-write-guard.py` · `hooks/clock-time-guard.py` | with `safety_guards: on`: one Bash command that writes a file (a redirect, `tee`, `cp`, `git commit` or `push` ...) and then calls `recycle-sibling.sh` is refused, so a failed write is not lost with the session that ends (PreToolUse) · a seat reply that states a clock time with no `date` run in the same turn is blocked (Stop; the seat is `seat:` in the team block, or `CLOCK_GUARD_SEAT`). **Linux or WSL only:** `clock-time-guard` reads the seat name from `/proc`, so on macOS it does nothing |
| `scripts/start-team.sh` | open the seat + N siblings, each in its own window (terminal auto-detected), default names, skips any already running; `--dry-run`, `--terminal <backend>` / `--terminal list`, `--model` / `--effort` (always passed explicitly) |
| unsent input | `recycle-sibling.sh` reads the old session's tmux input box first (`scripts/input_box.py`) and REFUSES (exit 74) while text is typed and not sent, so a recycle never eats it; `--discard-input` recycles anyway; a box it cannot read (no tmux pane, a dialog on screen) warns and goes on. **Linux or WSL only:** the pane comes from `/proc/<pid>/environ`, so on macOS the box is never read and the recycle prints a warning and goes on. In a self-recycle the second read runs in the detached copy, so a refusal (exit 74) there reaches only the detach log |
| `scripts/recycle-sibling.sh` | replace a session with a fresh `claude --name X`: **in the same tab** when it runs under `sibling-shell.sh`, else a new window first and then SIGTERM the old one (`--new-tab` forces that); `--dry-run` (prints `mode:`), `--terminal`, `--account` (keeps each session on its own Claude Code account), `--model` / `--effort` (always passed, never inherited: the lane picks the model), `--brief-current` (restart on the same row although its brief has no commit since the old session started) |
| `scripts/sibling-shell.sh` | the respawn loop every tab the kit opens runs: starts `claude` as a child and, when `recycle-sibling.sh` leaves it a hand-off file, starts the next one in the same tab (crash-loop guard: two instant exits in a row stop it) |
| `scripts/tmux-session.sh` | one command to start (or reach) the tmux session that holds the team: `--seat Orca --model 'opus[1m]'` opens the seat as the session's first window under `sibling-shell.sh`, then attaches; `--install-command orca` writes a launcher so a reboot costs one word (`--install-windows` adds a Windows `orca.cmd` and a Windows Terminal profile on WSL). Loads `scripts/tmux/agents.tmux.conf` (mouse, extended keys so Shift+Enter works, stable window names). No tmux installed: the seat runs in the current terminal. |
| `scripts/seat-merge.sh` | the seat's merge path: `seat-merge.sh <branch> <READ-sha> "<message>"` merges **origin/<branch>** (never a local branch of that name) onto a fresh origin/main with `--no-ff`, runs your format check and checks on the MERGED tree, and pushes the checked sha only when all are green. Refuses a moved branch tip, a dirty tree, the shared checkout, a missing formatter, a second run in the same worktree; yields (bounded) to a waiting pusher's ticket; redoes the merge when only board/log commits landed meanwhile; removes the builder's worktree when provably idle. Config: a `seat_merge:` block in `docs/orchestration/ORCHESTRATION.md` (`format_cmd`, `install_cmd`, repeatable `check: name \| globs \| command`, `allowed_paths`, repeatable `generated: path \| command`: a conflict only on listed generated files is rebuilt instead of refused) or `SEAT_MERGE_*` env vars; see the script header. Needs `scripts/lib-builder-worktree.sh` and `scripts/lib-waiting-tickets.sh` beside it; `bootstrap.sh` and kit-init copy all three. |
| `scripts/where-to-run.sh` | which machine takes the next session or job: the lower CPU busy share (percent of total compute) wins, a memory floor refuses, there is no session cap; `--status`, `--set-second <ssh target>`, `--check-second` |
| `scripts/fast-path.sh` · `nightly-main.sh` · `nightly-schedule.sh` · `release-check.sh` · `gate-priority.sh` | the fast path (on by default; `[slow]` checks run at night instead of before each merge), the nightly full run on main and its cron entry, the release check, and the priority-list writer: see "Fast path and the nightly full run" below. Need `lib-fast-path.sh` and `lib-kit-home.sh` beside them. |
| `scripts/pending-work.sh` | the seat's poll for built work that never reached main (`bash scripts/pending-work.sh [--json]`, exit 0 clean / 3 listed): rows whose board text says READ PASS / GREEN-FINAL (or your approval word) but whose branch is not on origin/main (cherry-picked and superseded branches are skipped), stalled branches, a GREEN-FINAL commit that is on no remote, and recent branches cut from a stale main. Read-only. Hooks (`pending_work:` block in ORCHESTRATION.md, or `PENDING_*` env): board and archive paths, the row-id regex, which commit prefixes are docs-only |
| `scripts/lib-launch.sh` | the shared launcher both scripts source: detects the terminal backend — `tmux` (already inside tmux), `tmux-detached` on WSL when tmux is installed (a tmux pane is recycled in place, a tab is not), `wsl-wt` / `wsl-conhost` (Windows + WSL without tmux), `macos-iterm` / `macos-terminal`, `gitbash-cmd`, `linux-<emulator>` (gnome-terminal, konsole, xfce4-terminal, kitty, alacritty, wezterm, foot, xterm, `$TERMINAL`, x-terminal-emulator), `tmux-detached` (SSH / headless), else `manual` (prints the commands, exits 2). Override: `--terminal` flag > `terminal:` in the team block > auto |
| `scripts/ctx-fill.py` | measure a session's REAL context fill from its transcript; `--window 1m\|200k` picks the marks (350K/400K on 1M, 120K/150K on 200K); a Haiku transcript implies 200K. `--line` prints one measured paste line for a report; `--check "<line>"` verifies it (exact fill at the claimed time, zone-aware, 30-minute limit, any account); `--host <ssh-target>` runs it on another machine (`KIT_REMOTE_REPO` names the checkout there) |
| `scripts/skill-usage.py` | which kit skills your sessions actually ran: `python3 scripts/skill-usage.py ~/.claude/projects/<project> [--days N]` counts each skill started as a slash command or through the Skill tool, per skill in the kit's `skills/` folder, and lists the ones no session ran |
| `scripts/statusline-ctx.sh` | optional statusline: live context fill vs the 350K/400K marks (120K/150K on a 200K window) (yellow = self-report, red = hand over); enable via `templates/settings-snippets.md` |
| `scripts/bootstrap.sh` | the mechanical half of `bootstrap-project` (idempotent, `--dry-run`) |
| `templates/` | `AGENT_BOARD.md` (banner/handover/READY/archive shapes), `ORCHESTRATION.md` (gate, deploy, team, validator, doc paths), `AI_CONTEXT.md` + `build-log.md` (institutional memory), `CLAUDE-section.md`, `CLAUDE-slimness.md` (keep the always-loaded file slim), `briefs/` (row brief template + README), settings snippet, optional agents + memory starter |
| `docs/GETTING-STARTED.md` | first-timer walkthrough: install → kit-init → seat + siblings → recycling → failure modes |
| `docs/MULTI-ACCOUNT.md` | **optional:** run one team across several Claude Code accounts — `CLAUDE_CONFIG_DIR` per account, the shared session registry that makes cross-account messaging work, `--account` on both launch scripts |
| `docs/GLOSSARY.md` | the kit's vocabulary (seat, sibling, row, fence, gate, READ, wave train …) |
| `tests/` | `bash tests/run.sh` — git guard (every awk found), statusline, bootstrap idempotency + dry-run, multi-account launch, model/effort launch flags, ctx-fill marks and `--line`/`--check`/`--host` |
| `docs/LESSONS.md` | the distilled incident-backed lessons — the upgrade payload |
| `docs/EXAMPLE-SESSION.md` | **a real annotated 12-hour session** — one seat, three sibling builders, two deploy trains, and the six things the seat got wrong |

**What the WORK/QUIET chip does and when you'll see it:** The chip is a switch for the kit's quiet mode. QUIET holds every NEW test/gate run started through `scripts/gate-throttle.sh` while you use the machine yourself; runs already going finish, and WORK lets new ones start normally. It only helps if your team runs its gate through that throttle, so the chip appears only when `scripts/quiet-mode.sh` exists in the session's directory (or quiet mode is already on). No throttle, no chip. If a press fails, the chip turns red and says `failed` for a minute, and the toast says why. `/hud help` repeats this, and `quietModeRequiresFile` changes the file it looks for (empty always shows the chip).

**Generic vs project-specific:** the kit never hardcodes a gate or deploy command.
Project specifics live in the consuming repo's `docs/orchestration/ORCHESTRATION.md`
(created by kit-init); every kit skill reads it first. That split is what makes lessons
portable: they land here once and every project pulls them on upgrade.

## Install

Per repo (recommended — the kit is active only in the repos you install it into).
Run from inside the repo:

```bash
claude plugin marketplace add Artekka/orcastration-kit   # or a local path
claude plugin install orcastration-kit@artekka-kits --scope project   # or --scope local
```

Even when installed more widely, its hooks stay silent unless the repo carries
the opt-in marker `docs/orchestration/.kit-hooks` (created by `kit-init`); the worktree guard
additionally needs `worktrees: enforced`.

Then, in each project: run `/orcastration-kit:kit-init` once (it copies the scripts into
`scripts/`), then `bash scripts/start-team.sh`. Step by step: [`docs/GETTING-STARTED.md`](docs/GETTING-STARTED.md).

Per-project (self-describing repo — teammates/machines get the plugin offered
automatically) — add to the project's `.claude/settings.json`:

```json
{
  "extraKnownMarketplaces": {
    "artekka-kits": {
      "source": { "source": "github", "repo": "Artekka/orcastration-kit" }
    }
  },
  "enabledPlugins": { "orcastration-kit@artekka-kits": true }
}
```

## Upgrade

```bash
claude plugin marketplace update artekka-kits
claude plugin update orcastration-kit
```

Read `CHANGELOG.md` for what changed. New lessons/hardenings = minor bump. A breaking
board-format/protocol change = major bump with a migration note. After upgrading, re-run
`/orcastration-kit:kit-init` in a project to be offered the template deltas (managed
markers keep your customizations safe).

## Upgrading from 0.16

0.17.0 renames the plugin id from `orchestration-kit` to `orcastration-kit`, so the product, the repo and the id
are spelled the same way. The marketplace carries a `renames` map: when Claude Code cannot find the old id, it follows
the map and migrates the `enabledPlugins` key in your user settings to the new id.
Project and local settings (`.claude/settings.json`, `.claude/settings.local.json`) may keep the old key; change it there
by hand as shown below. Because the marketplace is a git repo, the new id needs one install, once:

```bash
claude plugin marketplace update artekka-kits
/plugin install orcastration-kit@artekka-kits      # in a session; or: claude plugin install orcastration-kit@artekka-kits --scope project
```

Then restart the sessions and type `/orcastration-kit:<skill>` from then on (the old `/orchestration-kit:` prefix stops working).

If a project or local settings file still names the old id, or your Claude Code is too old to know the `renames` map
(the old id reports "not found in marketplace"), do it by hand:

```bash
claude plugin uninstall orchestration-kit --scope project
claude plugin install orcastration-kit@artekka-kits --scope project
```

and in `.claude/settings.json` and `.claude/settings.local.json` change the key `"orchestration-kit@artekka-kits"` under
`enabledPlugins` to `"orcastration-kit@artekka-kits"`.
Settings an admin manages are not rewritten for you; ask the admin to change that key.

The state folder moves with the id: the scripts now use `~/.orcastration-kit/`. When only the 0.16 folder `~/.orchestration-kit/` exists,
the first script to run makes the new name a link to it and says so in one line, so tabs that started on 0.16 keep their
recycle hand-offs. On a fresh install the new folder is the real one and the 0.16 name links to it, so a 0.16 copy of a
script in some project still lands in the same folder. The rule is: one folder unless the 0.16 name's link is deleted while a 0.16 copy runs first, or HOME cannot hold links; kit-init's refresh closes it
(it replaces the copied scripts that still use the 0.16 folder). Project CLAUDE.md sections that carry the 0.16 marker are still recognized by `kit-init`, which offers the
new marker in its delta.

In each project adopted on 0.16, run `/orcastration-kit:kit-init` once more: the launch scripts it copied into `scripts/`
still start sessions with the old command prefix, and kit-init offers to refresh them (it asks first, because they may carry
local edits). The refresh works on the `scripts/` folder of the folder you run it from, writes nowhere else, replaces only
exact kit 0.16 copies that git tracks unchanged, and changes nothing without `--apply`. Its limits:

- kit-refresh limit: a bind mount at or above scripts/ is not seen (it compares paths only).
- kit-refresh limit: do not edit scripts/ while it runs; an edit made between its check and its write is lost, and a folder or link put at a name between its check and its move is LEFT (a folder, or a link to one) or replaced (any other link).
- kit-refresh limit: on a case-folding file system (macOS, Windows) it knows only the exact file names; rename a copy whose name differs in case first.
- kit-refresh limit: a read-only copy in a writable scripts/ is LEFT by the shell's `-w` test, which root always passes.

## The workflow in one paragraph

The seat takes the board with an `ORCHESTRATOR ACTIVE` banner; siblings `/orcastration-kit:orient` and send
READY. `git fetch origin && git rebase origin/main` → read `docs/orchestration/AGENT_BOARD.md`
→ the seat assigns a row (message + board, disjoint file fences) → the sibling builds in its
**own worktree** (never `git add -A`, never `git stash`) → a **different sibling session**
verifies it against the contract only (PASS required) → the seat reconciles
**one worktree at a time** onto main, re-proving the overlay's gate with the literal
pass line → update the board, release the fence → deploy only via the exclusive DEPLOY
row claim, in wave trains. Full sessions retro, reply "retro complete", and are recycled.
Every rule traces to a paid-for incident — see `docs/LESSONS.md`.

## A second machine

The kit can run sessions on two machines. There is no session cap: the CPU load decides where a launch goes, and
available memory decides whether it may start.

- **The rule.** `bash scripts/where-to-run.sh session` prints `here` or `second`: the machine with the lower CPU
  busy share (the percent of its total compute that is busy, read from /proc/stat; a machine that gives no such reading
  is judged by its 1-minute load average a core). A machine with less available memory than the larger of 15% of
  its memory and 3072 MB takes nothing new, and nothing overrides that. `bash scripts/where-to-run.sh --status` shows
  both machines.
- **The launch.** `bash scripts/recycle-sibling.sh <Name>` asks that rule for a name that does not run yet.
  `--host <ssh target>` names the second machine yourself; `--here` keeps the session on this one. A session that
  already runs is recycled where it is: on this machine in place, and a name that runs on the second machine is
  recycled there (the script asks that machine first, so one name never runs twice).
- **Setup.** Run `/orcastration-kit:kit-init` again and answer "an additional server", or do it by hand:
  1. On the second machine: `sudo apt install -y openssh-server && sudo systemctl enable --now ssh` (a fresh desktop
     install has no ssh server), then install `tmux`, `python3` and Claude Code, run `claude` once and sign in, and
     clone the project to the same place under your home folder. `hostname -I` shows its address.
  2. On this machine: `ssh-keygen -t ed25519` (only if you have no key), then `ssh-copy-id you@address`.
  3. On this machine: `bash scripts/where-to-run.sh --set-second you@address`, then
     `bash scripts/where-to-run.sh --check-second`. It names every step that is still missing, and tells "cannot
     reach the machine" apart from "no key".
- **What works today.** Both machines must be Linux or WSL: the load reading comes from `/proc`. On another system
  the script says so in one line and every session starts on this machine, as before. A Windows machine joins through
  WSL, and needs WSL's mirrored networking (Windows 11) or a port forward plus a firewall rule first: `kit-init` prints both. A Mac as the second machine is not supported yet. Checks (gates) still run on the machine that starts them.
- **Attach to a session on the second machine:** `ssh you@address`, then `tmux attach`.

## The work folder (`.work/`, optional)

By default a session picks its own place for a work tree, an evidence folder and a log. With the team key `work_layout: enforced`
(`docs/orchestration/ORCHESTRATION.md`) a project keeps all of it in one git-ignored folder, `.work/` in the main checkout:
`trees/rows/<row>/<session>`, `rows/<row>/` (evidence and verdicts), `seat/`, `logs/` and `archive/`; `work_root:` moves it.
Scripts and skills ask `bash scripts/work-path.sh` for a place, and two hooks hold it (both need the `.kit-hooks` marker and the key): with `safety_guards: on` the tree guard refuses a `git worktree add` outside `trees/`, and the file guard refuses a new file or folder directly in the folder that holds the project; `ALLOW_WORK_LAYOUT=1` is the escape for both.
`bash <kit>/scripts/work-init.sh` adopts it in one step (a dry run unless `--apply`); it prints the key line and never writes the key.
The key is a team key, default `off`: every place is where it was, byte for byte. The keys: `templates/ORCHESTRATION.md`; the steps: `docs/GETTING-STARTED.md`.

## What's new

v0.26.0: a rule needs its check, on by default: `hooks/rule-needs-check-guard.py` refuses a Write or Edit that adds an order to CLAUDE.md, a rules folder, a skill, a handover or take file or a feedback memory unless the write names `enforced by: <file>` or `enforcement row: <id>`; `scripts/rule_census.py` (`check`, `count`, `add --row`) is the gate command and the one-line count of `orient`. Off: `rule_checks: off`. See `docs/RULE-CHECKS.md`. Also the status HUD shows every account.

v0.25.28: `recycle-sibling.sh` prints the `ssh` command that works when it finds no project folder and the team block names a second machine (printed, never run; exit 64 as before); its `--here`, memory-floor and live-shells refusals each add an `Allowed form:` line; `read-handoff.sh` adds one stderr note when its checkout is over 20 commits behind its upstream; `kit-init` and the brief template say a kit row builds in a fresh worktree off the kit origin.

v0.25.27: the deploy monitor no longer waits for a dead owner when its state folder is gone before it first looks (new test seam `KIT_DM_PAUSE_START`, inert unless set); `release-bump.sh` says `kit-copy-hashes.sh --generate` runs after the release commit and the manifest is its own commit; `brief.sh --check` refuses a verdict whose text goes on after its last result word (one trailing period, colon or semicolon is allowed; the text inside a remark is still not read).

v0.25.26: hand-off scripts, part 2: `scripts/release-bump.sh <version> [--dry-run]` makes the string edits of a release (both manifests, the bug-report placeholder, the version pin, the CHANGELOG heading) and names the `kit-copy-hashes.sh --generate` step last; `brief.sh --check` passes a verdict format line (two or more whole result words joined only by "or", "/" or a comma) and still refuses a verdict; `retro-worktrees.sh --branch <whole name>`; `read-handoff.sh` runs its receipt check without GNU `timeout` and takes `--brief <file>` for a brief in another repo; `run-all-suites.sh` reds a suite whose log holds "command not found"; the `KIT_TEST_ONLY` path refusal names the bare file name; the READ message for a kit row names `read-handoff.sh <branch> <sha> <ROW>`.

v0.25.25: the third batch of lessons, as text and no code: falsify lines (a zero needs a counter or a control, a meter run against itself, one mutant per caller, a replay of the met cases, a guard on a git subcommand starts from its table of spellings), reader checks in `orient-read` (the read worktree is kept until the seat says the row is on main, a brief that points at another brief, a delta read asks "rule or case", `git show --remerge-diff` for a join), drafter and builder lines in the brief template, seat lines in the orchestrate skill (the READ message names branch and tip, riders trial-merged against each other and against main), and lessons 76 to 90.

v0.25.24: the kit's test suites run from a path that holds a space, tests only: nine suites no longer print SKIP and exit 0 there, command strings quote the kit path, the tests that read a printed helper command expect the `printf %q` form, the WSL cases use a sandbox repo and pin the by-design refusal of a spaced repo path, `no-real-tmux` runs its dynamic half, and `tests/space-path.test.sh` pins it by running `work-makers` from a spaced copy of the kit.

v0.25.23: the second batch of lessons, as text and no code: a "Hook forms" block in the two orient skills (a refusal cancels the whole call; edit then stage as one `&&` chain; no pipe before a status read; no background write before its gate; no restore of a file with uncommitted changes), more train, falsify and reader lines, brief template and orchestrate lines, and lessons 70 to 75.

v0.25.22: the seat's READ hand-off check is one command, `scripts/read-handoff.sh` (it reads the gate log's SHA line and exit line, the origin branch, the contract and any verdict; the project's own receipt check is called through the `receipt check:` key, under a time limit); `brief.sh --evidence-dir` and `--verdict` print their refusals on stderr; `brief.sh` lists the remote branches that hold a commit the brief names; `bootstrap.sh` and `kit-init` install `job-run.sh`, `capped-run.sh` and `lib-load-check.sh`; two text fixes from the 0.25.20 read.

v0.25.21: a recycle no longer waits on a dead process, starts in the right folder on the second machine, and judges a brief against a fresh origin (a process that ended and is not yet reaped counts as dead in the two wrapper waits and in the live-shell look; the far command of `--host` begins with a `cd` into the project folder; one fetch runs before the brief-age check, and a failed fetch keeps the old judgment; the launch-load refusal of a `--here` recycle of a running name says to leave out `--here`).

v0.25.20: the lessons of a train, a falsify battery, a READ and a brief, as text (no code change): `assemble-train` and `audit-train` (the next train's first trial starts on the prior train's tip; a merge message draws every fact from the rider's whole chain; a rider that waits for a pick goes last; a union is proved against the right merge base; "not wired" needs two searches), `falsify` (a mutant that did not start is NOT STARTED, not red; reds per case; a fix that loosens a check gets its own mutant; and five more), `orient-read` (a reader-checks block), the brief template (a retold card keeps its literal words; a fact names its grep; the population is what the row touches), `orchestrate` (the READ waiver, a hook's text, a hand-over's approvals and spend) and `docs/LESSONS.md` 64 to 69. 41 new pins in `tests/docs-pins.test.sh`.

v0.25.19: four small faults of a project's first READs (the hand-off check in `orchestrate` and the brief README names the path a project has; the brief template tells a reader where to write the verdict so `brief.sh --verdict` finds it, and how to read a tip in a fresh clone; the "its directory is gone" text in `disk-sweep.sh` and `lib-builder-worktree.sh` says the entry is stale and that the seat or Art runs `git worktree prune`).

v0.25.18: one command runs every kit suite for a merge (`scripts/run-all-suites.sh <logdir>`: one log and one rc line a suite, a last line `ALL SUITES GREEN n of n` or `SUITES RED k of n: names`, and a list of any process a suite left alive, found by an environment marker and never killed). The suites no longer leave processes behind: the deploy-mode monitor of a priority gate ends when its state folder is gone or its gate is signaled in its exit path, four suites end their own children, and `seat-merge.sh` ends a check's job before its children.

v0.25.17: nine tests that held a wall-clock bound prove the order of events instead (tests only: no script or hook changes; a fake child logs start, term and done, so a script that lost its limit goes red instead of a busy machine turning a seconds bound red; the limit values stay pinned without a clock; the `disk-sweep` hook case now uses the real launch path).

v0.25.16: detached trees leave and closed rows are archived (piece 6 part A of the work folder; under `work_layout: enforced`, key off = as before): the poll and `work-tree-remove.sh` judge a detached tree by its HEAD and every commit of its own HEAD reflog (the nightly tree is refused by name); `scripts/work-archive.sh [--apply] [--month YYYY-MM] <row>` moves a closed row's folder to `archive/<yyyy-mm>/<row>/` (a dry run by default); `work_find`, its Python twin and `brief.sh --verdict` follow the move; `disk-sweep.sh` reports `archive/` and removes nothing; `seat-merge.sh` prints one hint line; the tree guard refuses a loose tree inside `trees/`.

v0.25.15: the `.work/` layout texts (R6 B of the work folder row; text only, no script or hook changes): the team key `work_layout` / `work_root` is documented in `templates/ORCHESTRATION.md`, GETTING-STARTED and a README section; the evidence default and every "own worktree" text name the new places with the key on (key off: unchanged); each layout hook's own keys and scope are stated; lesson 42.

v0.25.14: a project adopts the work folder in one step (R5 of the work folder row): `bash <kit>/scripts/work-init.sh` run in the project's main checkout is a dry run; `--apply` writes. It refuses anything that is not a git main checkout and a `.work` that holds files it did not make (the way out is `work_root: <other folder>`). It makes `.work/` with its folders and a marker, adds the engine ignore (a Godot project gets `.work/.gdignore`; the team key `work_engine_ignore: <file>, <file>` names more), adds `/.work/` to `.git/info/exclude` and `.gitignore` (it says each line), copies the scripts the layout needs, prints a report of the tool configs (from the tools' docs, not measured), and prints the team key line `work_layout: enforced` for the owner (it never writes the key and never commits). A project's own copy of a script is never overwritten; `--refresh-old` replaces only a copy that is tracked and clean in git and equals a released kit version byte for byte (`scripts/kit-copy-hashes.txt`, kept by `scripts/kit-copy-hashes.sh`; `release-check.sh` runs `--check` in the kit). Every other differing copy is named with its reason, and the key reads as off for that script until it is updated. A second run changes nothing.
**`git clean` in a main checkout that holds `.work`:** `git clean -fdx` removes row files (the rows, seat, logs and archive folders), and `git clean -ffdx` removes trees. Without the ignore line even `git clean -fd` removes the row files. The step's ignore line (in `.git/info/exclude`, at once) keeps plain `-fd` and `-ffd` away from `.work`; never run `-x` or a double `-f` there.
v0.25.13: a test fix, no change to a script: the disk sweep's hung-docker case (`tests/disk-sweep.test.sh`, r1 F2) no longer fails on a loaded machine. It bounded the whole sweep at 15 s; it now proves the order of events instead (every hung docker call is killed by the sweep's timeout, none ends by itself, each had the `KIT_SWEEP_DOCKER_TIMEOUT` limit, no sleep is left behind).
v0.25.12: the seat sees every landed work tree and removes it on purpose (R4 of the work folder row): `scripts/work-trees-poll.sh` (read-only, no key needed) lists every linked tree whose tip is on origin's default branch with CLEAN, DIRTY or GONE, LIVE and the command that removes it; `scripts/work-tree-remove.sh <tree>` removes ONE tree through the same check (never `--force`; it refuses a dirty, live, empty-new, detached or unlanded tree) and writes one line to `work-tree-removals.log` in the kit state home. With the team key `work_layout: enforced`, `retro-worktrees.sh` removes nothing (it names each tree for the seat) and `seat-merge.sh` names the row's other trees; key off, both behave as before. The removal check now compares against origin's default branch and reads with `GIT_OPTIONAL_LOCKS=0`. Install lists carry the new scripts in the next piece.
v0.25.11: the makers and readers of the project work folder follow the team key `work_layout: enforced` (default off, so a project that does nothing sees no change): `scripts/nightly-main.sh` makes its tree at `<work root>/trees/nightly`, `brief.sh --evidence-dir` and `--verdict` use the project's `rows/<row>` folder (an `evidence dir:` equal to the kit default counts as unset only with the key on; `--verdict` still finds the old folders), and the order text of `falsify`, `audit-train`, `assemble-train`, `orient-read` and the `seat-merge.sh` refusal name the helper, stopping with a named line when it cannot be found. New: `work-path.sh tree nightly`.
v0.25.10: kit main's two CI checks are green again: the test suite runs as two parallel jobs (`KIT_TEST_SKIP` and `KIT_TEST_ONLY` in `tests/run.sh`, which refuses a selection that would run nothing), the Station gate fetches the locked crates before its tests, and `aside_name` keeps odd build ids out of file names; pinned in `tests/run-select.test.sh`, `station-guards` and `station-scripts`.
v0.25.9: the work-tree hook (`hooks/worktree-guard.sh`) now lets a file under the project's work folder (`.work/rows`, `seat`, `logs`, `archive`) pass in the main checkout when git ignores it, and its refusal text names the kit's own `work-path.sh` by absolute path; new optional key `work_layout: enforced` (default off): a new file or new top-level folder directly in the folder that holds the project is refused, and `git worktree add` or `move` outside `<work root>/trees` is refused. A project that sets nothing sees only the wider pass and the new text.
v0.25.8: `tests/job-run.test.sh` no longer fails now and then at case 16b: every case now drains its stand-in jobs (a poll with a deadline, a leak fails naming the pids) instead of a fixed half-second wait; test only, no script change.
v0.25.7: `scripts/work-path.sh` (with `scripts/lib-work.sh` and `hooks/lib/work_paths.py`), one helper that says where a project keeps its own work under `<main checkout>/.work/` (trees, row, seat, log and archive folders); names are printable ASCII only, the 200-byte cap holds, `--find` falls back to the old scratch path. No caller uses it yet; no key, no new setting. Checked in `tests/work-paths.test.sh`.
v0.25.6: the recycle live-shell check (`launch_live_shells`) no longer reads a live shell as none: identity from `/proc` start time, a second look that always waits, a shell missed by one look is rescued by age or by the same pid and start, and a failing `ps` is refused (exit 3, `--force` overrides). Checked in `tests/recycle-safety.test.sh`; no key, no new setting.
v0.25.5: five lines of skill and template text from the lessons triage (delta 4), each pinned by its operative words in `tests/docs-pins.test.sh`: every all/none/never/only/every/always names its count or its source and "not shown" is never written as "no" (`verify-feature`, the verifier, `orient-read`, the brief template); `assemble-train`'s pre-landing probe is REQUIRED and re-runs recorded-value tests and shows a rider with its own new value failing beside its sibling; `falsify` replays the old and the new guard over the recorded real calls in both directions; a live-page READ starts from a page pin (bytes, sha256, time); the brief template gains "Data and size" (who may read raw data, which question cards read it, size the row again after the first count).
v0.25.4: `scripts/job-run.sh`, one load-checked, hold-aware runner for any proof, sim or probe longer than a minute that is not a gate: its own job slots, the throttle's load and memory rule, a hold list read before each start, rows that share the slots, a time limit that counts running time only (a paused job keeps its limit), `--pause`/`--resume`/`--stop`/`--status`, the `capped-run.sh` cap; `orchestrate` and `orient-read` say a machine hold stops your own jobs first (LESSON 63).
v0.25.3: a train merge takes the priority slot (`assemble-train` sets and drops the train worktree on the gate priority list; `orchestrate` names it); a brief's gate line names what it waits on (`Waits on:`); the deploy-mode state is guarded by one lock, so a dead priority gate's monitor can no longer delete its successor's state (a stuck lock holder is named in a note, never killed); new `scripts/capped-run.sh` runs a fork-prone probe in its own process group with a per-group task cap and a group-killing timeout (LESSON 62); the `orient-brief` READY table reads the project's context marks.
v0.25.2: a reader never sees a builder's results: `brief.sh --read` (the reader start) refuses a brief that holds a result line and names only the file, line and kind; `brief.sh --check <ROW>` is the seat's hand-off check; a verdict is written and found under one path rule (`--evidence-dir`, `--verdict`); a feature-switch test and a "not found names its search" rule join the verifier and falsify skills (see CHANGELOG).
v0.25.1: the disk sweep reads a project's own board and briefs: `sweep_keep_sources:` lists board files and brief folders (a worktree is kept while an open line, or a brief whose row is open, names it), `sweep_idle_days:` sets the idle age (default 14), and every report says how many worktrees it removed. Both keys are optional and take effect only where a project sets them.
v0.25.0: rebuildable cache folders: `rebuildable_dirs: .godot, .import` in the team block tells `retro-worktrees.sh` and `disk-sweep.sh` that a project's own caches (a Godot import cache, say) are rebuildable output like `node_modules`, so a merged, clean, idle worktree that holds only them is removed. No key keeps today's behavior; a bad value is ignored with one warning. See CHANGELOG.
v0.24.0: per-project context marks: `context_marks: 500k/600k` in the team block moves the 1M report / hand-over marks of one project (the guard and `ctx-fill.py` read it; no key keeps 350K / 400K; a bad value is ignored with one warning). See CHANGELOG.
v0.23.0: cleanup and sweeps: `branch-ledger.sh` (every unmerged pushed branch has a state, or it shows in the seat's poll; `drop` is the logged way out), a test temp class in the disk sweep, empty worktrees kept for 24 h, the optional `mem-logger.sh` and WSL memory notes; on WSL with tmux the team opens in tmux; four new safety hooks (bash rules, ask-seat-only, write rules, launch load); stricter discard, pkill and git guards; nightly reports for stopped and died runs; seat-merge regenerates listed generated files. See CHANGELOG.
v0.22.0: the secrets guard (a project lists key files; sessions cannot read, search or name them), a recycle that refuses while you have typed text in the old session's input box, two more safety hooks (a write chained before a recycle; a clock time with no `date` run), the reader's start `orient-read`, and nine contributor fixes (see CHANGELOG).
v0.21.0: two machines and no session cap. `scripts/where-to-run.sh` sends the next session or job to the machine with the lower CPU load a core, and a memory floor refuses a launch a machine cannot carry; `recycle-sibling.sh --host <ssh target>` starts a session on the second machine; `kit-init` walks you through adding it. `max_sessions` no longer limits anything. See "A second machine" below.
v0.20.0: the Orcastration Station installs without Rust: a release workflow builds `observatory.exe` and the Linux bridge, and `station/scripts/install-prebuilt.sh` downloads, verifies and installs them; both installers ask for the install folder; build from source stays an equal option. See Orcastration Station below.

v0.19.0: the kit runs in fast path mode by default (a check marked `[slow]` waits for the nightly full run); see Fast path below, and `bash scripts/fast-path.sh off` for strict mode.

v0.18.0: the kit now removes idle merged worktrees and old build output by itself, dry run first; see Disk sweep below to turn it off.

v0.17.0: the plugin id is `orcastration-kit`, spelled like the product; see Upgrading from 0.16 above for the one install step.

v0.16.3: the title reads Orcastration Kit and the README carries the banner; the plugin id is unchanged.

v0.16.2: the Orcastration Kit logo at the top of this README.

v0.16.1: the merge script and the throttle take the fixes of the project they came from: committed conflict markers are refused, a signal ends a merge run at once, fetches and pushes retry transient denials, an orphan holding the lock is named, and a priority line ending in `/` matches its own tree.

v0.16.0: the Orcastration Station (`station/`, adapted from Omar's Observatory): an optional Windows window plus a WSL bridge that watches every agent of several teams and can type to one in tmux. Built from source for now (prebuilt binaries arrive in 0.17.0); `kit-init` asks which interface you want, CLI or the Station, and CLI stays as it was; CI builds and tests it on every push.

v0.15.0: recycling checks the model before it touches anything: one shared guard (`lib-model-tag.sh`) refuses a model name the CLI would only reject at the first prompt, and a recycle signals only a process that is still the session it named.

v0.14.0: three seat-poll tools: `bottleneck-watch.sh` (flags a merge, gate or idle main past its time budget, and a session stuck on a permission prompt), `main-checkout-sync.sh` (fast-forwards the shared checkout; a dirty file the incoming commits do not touch never stops it, one they touch does and the skip line names it) and a context window read from the session's own launch (`ctx-fill.py` needs no `--window` for your own session).

v0.13.0: five safety hooks, off until you turn them on (`safety_guards: on`): they refuse a discard of uncommitted edits, `pkill -f`, `prettier --write` on a directory, a commit that carries a conflict marker, and a message that cites a sha git cannot resolve.

v0.11.0: the guarded seat merge (`seat-merge.sh`), `pending-work.sh`, the tmux entry point (`tmux-session.sh`), a hardened `gate-throttle.sh` (deploy mode, one slot per worktree, a reuse-check hook), a measured, checkable context fill (`ctx-fill.py --line`), and disk cleanup (`retro-worktrees.sh`, `docker-cache-cap.sh`, a low-disk guard).

v0.10.0: the kit has one way to run, a seat plus siblings; the two-terminal practice setup is gone. The CHANGELOG says what to do if you used it.

v0.9.0: Team mode (a seat + siblings) is the default start; Solo is now Practice mode, where you play the orchestrator by hand with two sibling terminals to learn the loop.

v0.8.2: the status HUD's WORK/QUIET chip shows only where the quiet-mode script exists, explains itself, and shows a failed press in red.
v0.8.1: the guide's loop diagram fits phones, and the guide explains `LAUNCH_LIVE_RECHECK` (a refused recycle).
v0.8.0: release trains (`assemble-train`, `audit-train`) and a `deploy_policy` setting (ask or auto-when-green),
the gate throttle and quiet mode, a session cap (`max_sessions`; replaced in v0.21.0 by placement by load), non-blocking questions, the lean
`orient-brief` start, a recycle that refuses while the old session still has live shells, the optional
status HUD plugin, and a guide to the whole loop: [`HOW-IT-WORKS.md`](HOW-IT-WORKS.md). Details in `CHANGELOG.md`.
v0.7.0: recycling in place. A recycled session now restarts in the SAME terminal tab (a respawn wrapper, `scripts/sibling-shell.sh`, runs
every tab the kit opens), with a fresh context, an explicit model and its own account. A session started by hand moves over at
its next recycle. See "Recycling in place" below.
v0.6.0: a model per lane (`--model` / `--effort` on both launch scripts, always passed, never inherited),
lean builder starts (`/orcastration-kit:orient --brief <ROW>` from a brief file), per-window context marks
(120K/150K on a 200K window), optional multi-account teams, and a note on keeping `CLAUDE.md` slim.
v0.5.0: solo mode as the starting path, a git guard hook (on in team mode, off solo), the `falsify` skill, a
context-fill statusline, MIT LICENSE, tests (`bash tests/run.sh`), a glossary, and the worked
example session. Full history: [`CHANGELOG.md`](CHANGELOG.md).

## Disk cleanup

A team that builds, tests and deploys all day fills a disk: worktrees nobody removed, Docker build layers from every deploy, test containers left running. One project lost 170 GB this way. The kit now carries three small guards. Each is plain bash, and each can be dry-run.

| Script | What it removes or refuses | What it always keeps |
|---|---|---|
| `scripts/retro-worktrees.sh --prefix <branch-prefix> [--dry-run]` (the `/retro` skill runs it as Step 4b) | worktrees of YOUR session whose branch is already on `origin/main` | an unmerged branch; a tree with uncommitted or untracked files, an unusual ignored file, a commit `origin/main` lacks, a file changed in the last 30 minutes, or a process running inside it; an EMPTY tree (its branch has no commit of its own, made ahead for the next builder) younger than 24 hours (`RETRO_EMPTY_KEEP_HOURS`); the worktree it runs in; every branch ref, so no commit is lost. It never uses `--force`, and an empty prefix is refused. |
| `scripts/docker-cache-cap.sh [--dry-run]` | the OLDEST Docker build-cache layers, down to `KIT_BUILD_CACHE_KEEP` (default `40GB`) | the most recently used layers; images and containers (it prunes the build cache only). Call it after a deploy that passed its health check, never before. A failure only warns. |
| `scripts/gate-disk-guard.sh` (`gate-throttle.sh` runs it before it queues) | nothing: it REFUSES to start a gate when free space is under the minimum | the disk as it was. The minimum is `KIT_GATE_MIN_FREE_GB`, or `gate_min_free_gb:` in the team block, default 20 GB; `0` turns it off; `KIT_GATE_DISK_PATH` picks the disk (default `/`). |

A project whose tools leave a cache in every worktree (a Godot project's `.godot/` import folder) lists it once in the team block, `rebuildable_dirs: .godot, .import`, and both `retro-worktrees.sh` and `disk-sweep.sh` then count an ignored file under that folder as rebuildable output, like `node_modules`. Names only: one folder each, no path, glob or `..`. A bad value is ignored with one warning and the trees stay. Tracked changes, untracked files, any other ignored file and unmerged commits still keep a tree. No key = no change.

Try them without changing anything: `bash scripts/retro-worktrees.sh --prefix s5e307/ --dry-run` prints `would remove N, kept M` with the reason for every tree it keeps, and `bash scripts/docker-cache-cap.sh --dry-run` prints the command it would run. `bootstrap.sh` and the `kit-init` skill copy all three scripts (and the worktree safety check that `retro-worktrees.sh` and `seat-merge.sh` share).

## Fast path and the nightly full run

From 0.19.0 on the kit works in **fast path** mode by default. It is a trade, stated plainly:

- **What you get:** a branch merges after the checks you marked fast (guards, the files it touched), not after your slowest
  suite. A release runs the fast release check. Iteration is quicker through the day.
- **What it costs:** the slow suite (usually your full gate) no longer runs before each merge. A change that breaks only
  that suite reaches main, and you learn it the next morning from the **nightly full run**. So the fast path needs the nightly
  run: the kit says so in one line at every merge until one is scheduled.
- **What never changes:** a check that runs and is RED always refuses the merge or release. A toggle file the kit cannot read
  runs as the strict mode.
- **Numbers, from ONE night in the project that grew these scripts, not a measurement of yours:** a fix was built and checked in 35
  minutes (before, every change waited at least 2 hours on checks); a release went out without waiting for the 84-minute full
  check; the first nightly full run was green, and its browser half found 3 stale checks of 74 and no product bug. One night of
  data is not proof; look at your own morning reports before you trust it.

How to use it:

1. **Mark your slow checks.** In the `seat_merge:` block add ` [slow]` to the check's name:
   `check: full gate [slow] | * | npm test`. A config with no `[slow]` mark skips nothing, so upgrading changes no merge until you mark one.
2. **Schedule the nightly run:** `bash scripts/nightly-schedule.sh install --apply` (prints the cron line first without
   `--apply`; default 03:15; `status` and `remove` undo it). `scripts/nightly-main.sh` runs EVERY check on a fresh checkout of
   origin/main, keeps going past a red, and writes one report with one `RED <check> (exit N): <first failing line>` line per red to
   `~/.orcastration-kit/nightly/<project>/latest.txt` (evidence logs beside it). Exit 0 = no red, 1 = reds to fix, 2 = harness fault
   or a stopped run. A check that did not run (a failed install, a stop, `NIGHTLY_BUDGET_S` running out) is a `NOT RUN <check> (<why>)`
   line and counts as a red; a red that was red the runs before is marked `REPEAT (red N runs in a row)`. Last run's reds run first,
   then what it did not run. A stopped run (TERM, INT, HUP) still writes its report (`STOPPED`), and a run that died with no report
   (a kill, a reboot) gets a `DIED` report from the next run. While the fast path is ON, `bottleneck-watch.sh` flags a missing report,
   one older than 30 hours, and a report that is not GREEN that no board line names (a fix row cites the report name, `<date>-<sha10>`).
   No `crontab` on your machine: the install prints the line to run from any scheduler.
3. **Release:** `bash scripts/release-check.sh` reads a `release:` block (`test_cmd`, `fast_cmd`, `full_cmd`) and runs
   `test_cmd` then `fast_cmd`; `--full` runs `full_cmd` instead.
   **Before you trust the first cron install, prove these three** (a cron job runs in a bare environment, not your shell):
   - *Its PATH is short.* Cron's PATH has no nvm node, no pnpm, no tools your shell profile adds. Run your check commands the way cron
     would: `env -i HOME="$HOME" PATH=/usr/bin:/bin bash -c '<your check>'`; if it fails, put the full path or a `PATH=...` in the check or the cron line.
   - *git fetch has no ssh agent.* The nightly run starts with `git fetch origin`; cron has no ssh agent or keychain. Test with
     `env -i HOME="$HOME" PATH=/usr/bin:/bin git -C <project> fetch origin`; an HTTPS remote with a stored token, or a key without a passphrase, works.
   - *WSL does not start cron by default.* On WSL the cron service is off until you start it (`sudo service cron start`, or enable
     systemd in `/etc/wsl.conf`), and it does not run while WSL itself is stopped. Check `status` the next morning:
     `nightly-schedule.sh latest` shows the newest report's age, and every merge says so when it is older than 36 hours.
   Run `bash scripts/nightly-main.sh` once by hand first; the report it writes shows what a night will do.
4. **Want the stricter, slower setting?** `bash scripts/fast-path.sh off`: every check, `[slow]` ones included, runs before every
   merge, and `release-check.sh` runs the full check by default. `fast-path.sh on` returns; `fast-path.sh status` shows which.
   The setting is per machine.

Also new: `scripts/worktree-discard.sh [--mine] <tree> [-- <path>...]`, a safe discard of a session's OWN worktree: it refuses the main
checkout, a tree another process is in, a tree mid-merge/rebase/bisect, and (without `--mine`) a tree with a file changed in the
last 30 minutes; it saves the working edits, the staged edits and the untracked files (read back) under
`~/.orcastration-kit/worktree-discards/` first, discards only then, and prints the undo command as its last line.
Also new: `scripts/gate-priority.sh show | set <path> | drop [<path>] | match <path>`, the writer for the throttle's priority list.
Its lines now carry a time and expire after 2 hours (`GATE_PRIO_TTL_S`), so a surge line left overnight cannot hold the priority
slot over a release. Old bare lines still work.

## Disk sweep

Since 0.18.0 the kit cleans up after itself. In a kit project (one with `docs/orchestration/.kit-hooks`), the SessionStart hook
starts `scripts/disk-sweep-cron.sh` in the background at most once a day, and `gate-disk-guard.sh` starts it early when free
space is under the floor (`KIT_SWEEP_FLOOR_GB`, or `disk_sweep_floor_gb:` in the team block, default 50 GB). It runs at low
priority, one sweep per machine at a time, and never makes a session start wait. A running gate does not stop it: its keep
rules protect anything in use.

A project that keeps its own board and briefs can tell the sweep where to look: `sweep_keep_sources:` in the team block lists board
files and brief folders (a worktree is kept while an open board line, or a brief whose row is open, names its branch, folder or path),
and `sweep_idle_days:` sets the idle age for unmerged, detached and dirty worktrees (default 14). Both are optional; no key = no change.
Every report states how many worktrees it removed or would remove (`worktrees: N removed`).

- **The first run for each project is a dry run.** The next session start shows its report. From the second run it removes.
- **Turn it off:** `bash <kit>/scripts/disk-sweep.sh --off` (on again: `--on`; `--status` shows which).
- **Run it by hand:** `bash <kit>/scripts/disk-sweep.sh [--repo DIR]` is a dry run; add `--apply` to remove, `--urgent` for
  shorter ages (automatic at 85% used).

| It removes | It keeps |
|---|---|
| a worktree merged into origin's default branch, clean, untouched 2 days (urgent: 1) | the main checkout and the tree it runs in; a locked tree (`git worktree lock`); a tree an open board line names; a tree a running process uses (its folder, an open file, a command line); a tree a Docker compose project uses; a file changed inside the age; a file git ignores that is not build output (a `.env`, for example) |
| an unmerged worktree, clean, untouched 14 days, when origin has the SAME tip (the branch stays) | a tip origin lacks or that differs from origin's |
| a detached worktree on a commit no remote has, untouched 14 days, after `refs/kit-sweep-keep/<folder>` is written and read back | |
| a worktree with unsaved work, untouched 14 days, AFTER its work is saved and read back (`changes.patch`, `files.tar`, `info.txt` with the undo steps, under `~/.orcastration-kit/disk-sweep/saved/`; removed after 30 days) | a tree with a hidden edit (skip-worktree, assume-unchanged), a rebase or merge in progress, or work inside a submodule; a tree whose save fails or would leave under 5 GB free (`KIT_SWEEP_SAVE_MIN_FREE_GB`): listed under "needs a decision"; a failed save is removed and not retried until the tree changes |
| ignored `node_modules` copied by npm or yarn, and ignored build output found by content (`index.html` + `assets/`), inside idle worktrees | pnpm's hard-linked `node_modules`; tracked folders |
| `playwright-artifacts-*`, `playwright_chromiumdev_profile-*`, `.org.chromium.Chromium.*` in the temp folder, untouched 6 h | anything a process holds |
| test temp folders a killed test run left behind: direct children of the temp folder and `/dev/shm` whose name starts with one of YOUR prefixes (`KIT_SWEEP_TEST_TMP_PREFIXES=myfx-:dbtest-`, or `disk_sweep_test_tmp_prefixes:` in the team block), no file changed in 24 h (`KIT_SWEEP_TEST_TMP_HOURS`, never under 6) | a symlink, a file, a nested folder, any other name, anything a process holds; with no prefix set the class does nothing |
| Docker build cache over max(20 GB, 1.5 x the largest image), at most 40% of free space; the freed number is Docker's own | images, volumes, containers (never `docker system prune`) |
| with `KIT_SWEEP_SCRATCH` set: `node_modules`, build output and browser profiles inside a scratch folder untouched 7 days (a line goes to `PURGED.txt` first) | a folder holding `.keep`; git checkouts |

**Branches nobody owns: `scripts/branch-ledger.sh`.** The sweep keeps an unmerged worktree for 14 days and keeps every branch,
so a team that builds faster than it merges collects hundreds of unmerged branches (one project counted over 300 worktrees).
The ledger gives every branch on origin that is not on the default branch ONE state, or shows it:
`set <branch> fix <owner> "<note>"`, `set <branch> merging <who> "<note>"`, `set <branch> parked <ref> "<note>"` (a board row or
a question; `BRANCH_LEDGER_PARK_CHECK=<command>` checks the ref: exit 0 open, 1 closed). `report` (one line per branch with no
state, a fix round or merge older than 24 h, or a closed ref, then a count line; always exit 0) belongs in the seat's poll.
A branch whose commits are all on main by cherry-pick or squash is "landed" and needs no state; mutant, verdict, read, probe and wip
branches are "tool" refs (add patterns in `docs/orchestration/branch-ledger-classes.txt`). `drop <branch> "<reason>"` is a dry
run; `--apply` writes `refs/kit-keep/dropped/<branch>` and a `drops.tsv` line first, then deletes the origin branch (leased on the
sha it saw), every worktree on it (the shared removal check; never `--force`) and the local branch, and prints the undo command.
`drop --class landed "<reason>" --apply` drops every landed branch at once.

**Known limits of a save:** partial staging is flattened (the patch is taken against HEAD, so staged and unstaged edits come back
as one unstaged change). Work inside a submodule and a rebase or merge in progress are not saved: such a tree is kept instead.
With Docker installed but not answering (the daemon stopped, or a call hung past 30 s), no worktree is removed or saved.

**Where the report goes:** `~/.orcastration-kit/disk-sweep/reports/<repo>-<id>/<date>-<time>.txt` (`-dry-run.txt` for a dry
run; `KIT_SWEEP_REPORT_DIR` overrides it). Its first lines: free space before and after, freed per class, kept per reason, what
needs a decision, the saved bundles. The scheduled runs log to `~/.orcastration-kit/disk-sweep/cron.log`.

**Why node_modules matters:** pnpm hard-links every package file to one store, so a worktree's install costs almost nothing
(measured: 0.4 MB of unshared files for a six-package set). npm and yarn copy every file into every worktree (56 MB for the
same set; often 0.3 to 1.5 GB for a real project). On npm or yarn the install is often a worktree's largest cost.

Config: `KIT_SWEEP_SCRATCH`, `KIT_SWEEP_TMP` (default `$TMPDIR`, else `/tmp`), `KIT_SWEEP_DOCKER`, `KIT_SWEEP_CACHE_CAP` (GB),
`KIT_SWEEP_URGENT_PCT`, `KIT_SWEEP_PROTECTED` (a colon list never touched), `KIT_SWEEP_REPORT_DIR`, `KIT_SWEEP_SAVE_DIR`,
`KIT_SWEEP_FLOOR_GB`, `KIT_SWEEP_AUTO=0` (no automatic start). Works on Linux, WSL and macOS (no `ionice`, `setsid` or `flock`
needed; bash 3.2+).

## If you use tmux

`scripts/tmux-session.sh` is the one entry point. It creates (or reaches) the tmux session that holds the team, opens the seat in its own window, and attaches:

```bash
bash scripts/tmux-session.sh --seat Orca --model 'opus[1m]' --prompt 'Orient and orchestrate'
bash scripts/tmux-session.sh --install-command orca --seat Orca --model 'opus[1m]'   # then just: orca
```

- **One session per repo.** The name is `RECYCLE_TMUX_SESSION` if set, else the main checkout's directory name with anything outside `[A-Za-z0-9_-]` made `_` (`REPO_DIR` picks another checkout). `start-team.sh` and `recycle-sibling.sh` name their windows by the same function (`launch_tmux_session`), so every new window joins this session.
- **Recycling stays in place.** The seat's window runs `sibling-shell.sh`, the respawn loop, so `recycle-sibling.sh` replaces the session in the same window.
- **`--session NAME` names only this script's session.** If you also launch from outside tmux (`start-team.sh`, `recycle-sibling.sh` in another terminal), use RECYCLE_TMUX_SESSION, not --session: only the environment variable reaches those launchers.
- **`--install-command CMD`** writes `~/.local/bin/CMD`, a launcher that attaches when the session exists and creates it otherwise. A file at that path that the script did not write is refused.
- **WSL:** `--install-windows` adds a `CMD.cmd` and a Windows Terminal profile fragment, so a reboot costs two words.
- tmux does not survive a reboot or a WSL VM stop; run the command again, then recycle the sessions.
- Without tmux installed, `--seat` runs the seat directly in the current terminal.

## Recycling in place (v0.7.0)

`start-team.sh` and `recycle-sibling.sh` open each tab running `scripts/sibling-shell.sh <Name>`, which runs `claude` as its child. To
recycle, `recycle-sibling.sh <Name>` leaves the wrapper a small hand-off file (model, effort, permission mode, account, prompt) under
`~/.orcastration-kit/sessions/`, SIGTERMs only the old `claude`, and the wrapper starts the fresh one in the same tab. Same tab, no
stray windows, and nothing the old context held is lost, because a recycle only runs after the session replied "retro complete".
It opens a new tab instead (running the wrapper, so that session recycles in place next time) when there is no old process, the old
one was started by hand, you pass `--new-tab`, the machine has no `setsid` (macOS) and the seat is recycling itself, or the in-place
attempt times out (60 s; `RECYCLE_INPLACE_TIMEOUT`). The seat can recycle itself in place: the script prints a log path
(`~/.orcastration-kit/sessions/<Name>.recycle.log`), hands the work to a detached copy of itself and exits, and the copy ends the seat's
session about 2 s later (`RECYCLE_DETACH_DELAY`) so the seat's last command finishes first. `--dry-run` prints `mode: in-place` or `mode: new-tab`, and `detach: yes|no` for a self-recycle. A restart with `orient-brief <ROW>` onto the row the old session was started on is refused (exit 3) while that row's brief has had no commit since the old session started: the fresh session would restart the row from the brief's old steps, so put a resume note at the top of the brief first (`--brief-current` when it already says where to resume). `LAUNCH_NO_WRAPPER=1` opens tabs with a bare
`claude` as before.

**What is tested where.** The in-place path reads the process tree, so it needs `pgrep`: it is tested on Linux (and WSL), including
the `ps` code path that macOS uses (forced with `LAUNCH_NO_PROC=1`), but it has **not been run on a real Mac or in Git Bash**. Git
Bash (no `pgrep`) and the `manual` backend keep launching a bare `claude` and the old new-window recycle. On WSL a kit path that
contains a space cannot cross the `wt.exe` command line, so those tabs fall back to a bare `claude` too.

## Orcastration Station

Orcastration Station, adapted from Omar's Observatory. It is a desktop window for watching, and typing to, several kit teams at once. Every agent has its own terminal; the Station puts them all in one place: a sidebar of every agent in every project you list, and the selected agent's chat rendered like Claude Code's own panel (Markdown, folded tool calls, live updates). It lives in `station/` and is **optional**: the kit works the same without it, and a CLI-only team never needs it. It reads; it starts and stops nothing.

**The two programs.**

- **`observatory.exe`** is a native Rust window (eframe/egui, no web view) for Windows.
- **`observatory-bridge`** is a small program inside WSL. The window starts it over `wsl.exe`; the two talk in JSON lines on stdin and stdout, with no network port. The bridge reads Claude Code's session logs (`~/.claude/projects/**.jsonl`) and session registry (`~/.claude/sessions/*.json`) locally, follows them with inotify, and sends parsed messages to the window.

The programs, the config folders (`~/.config/observatory/`, `~/.local/share/observatory/`) and the `OBSERVATORY_*` environment variables keep the working name `observatory`. The commands below use those names as they are.

**What you get.** One sidebar group per project (seats first, then siblings, each with a status dot: working, idle, needs you, gone). The selected agent's chat, with your messages as bubbles, replies as Markdown, tool calls folded to one line, thinking behind a toggle, and a restarted agent continuing the same thread after a divider. Images agents save appear as thumbnails, and each project can show a **Visuals** gallery of folders you list. A list of the claude.ai pages agents published. Typing to an agent that runs in tmux (rules below). Out of scope on purpose: approve and deny buttons, diffs, editing code, starting or stopping sessions.

**Requirements.**

- Windows 10/11 with WSL2 (developed on Ubuntu). The window runs on Windows; the bridge and every build step run in WSL.
- In WSL: `python3` and `git`; `tmux` only for typing. The prebuilt install also uses `curl`, and `gh` (the GitHub CLI) for the provenance check below. A Rust toolchain via rustup with the `x86_64-pc-windows-gnu` target and the MinGW cross compiler (`gcc-mingw-w64-x86-64` on Ubuntu) are needed only to build from source.
- Claude Code sessions started the kit's way (`claude --name <Name>`), in tmux if you want to type to them.

**Install.** There are two ways, and they are equal; the first is the default because it needs no Rust. Both put the same files in the same places, and both ask for the install folder (a WSL path on the Windows drive you choose, for example `/mnt/<drive>/Apps/OrcastrationStation`) when you do not give one. Neither assumes a drive.

*Prebuilt (default, no Rust).* Run, in WSL, from the kit (a checkout or the plugin's folder):

```bash
bash station/scripts/install-prebuilt.sh --dry-run --install-root /mnt/<drive>/Apps/OrcastrationStation   # every step, nothing downloaded
bash station/scripts/install-prebuilt.sh --install-root /mnt/<drive>/Apps/OrcastrationStation
```

It downloads `observatory.exe`, the bridge and `SHA256SUMS` from this kit's GitHub release for the same version, checks both programs against the sums **before** installing anything, then installs them the same careful way `deploy.sh` does (copy, prove by sha256, rename) and makes the desktop shortcut. The release files are built by `.github/workflows/station-release.yml` on a version tag, nowhere else. The prebuilt files are a **Windows x86_64** window and a **Linux x86_64** bridge (WSL); there is no Linux desktop window and no arm64 build yet, so those platforms build from source.

**Trust.** `SHA256SUMS` comes from the same release as the two programs, so it catches a damaged or half-finished download but **not** a tampered release: whoever could swap a program could swap its checksum too. The check that holds is the build provenance: the release workflow signs, for each program, a record of which repository, workflow and commit built it, and `gh attestation verify <file> --repo Artekka/orcastration-kit` checks that record. The installer runs it for both programs when the GitHub CLI (`gh`) is installed and refuses to install if it fails. The bridge start check runs the downloaded bridge from a temporary folder, so a `/tmp` mounted `noexec` makes it fail; set `TMPDIR` to a folder that allows running programs and run the installer again. With no `gh` it still installs on the checksums alone and prints one `WARNING` line saying so; install `gh` and run the installer again to get the full check. Building from source needs no trust in a release at all.

*Build from source.* In WSL, from a checkout of this repository (a plugin cache copy is not one):

The rustup line downloads an installer script from sh.rustup.rs and runs it (`curl | sh`). To avoid that, install rustup by hand ([the manual install page](https://rust-lang.github.io/rustup/installation/other.html)) with `RUSTUP_HOME` and `CARGO_HOME` set to the same two folders, then continue at the `rustup target add` line.

```bash
cd station
export OBSERVATORY_RUST_DIR=~/observatory-rust   # rustup, cargo and a target dir per checkout live here
RUSTUP_HOME=$OBSERVATORY_RUST_DIR/rustup CARGO_HOME=$OBSERVATORY_RUST_DIR/cargo \
  sh -c 'curl -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path'
. scripts/env.sh && rustup target add x86_64-pc-windows-gnu
bash scripts/deploy.sh --dry-run --install-root /mnt/<drive>/Apps/OrcastrationStation   # every step, nothing built
bash scripts/deploy.sh --install-root /mnt/<drive>/Apps/OrcastrationStation
```

`deploy.sh` runs the gate first, builds both programs, copies `observatory.exe` and `VERSION.txt` into the folder you chose and the bridge into `~/.local/share/observatory/bin` (the window looks for it there), proves each copy by sha256, and makes a desktop shortcut named "Orcastration Station". It has no default install folder (it asks in a terminal when you give none). It refuses a dirty `station/` folder, a `station/` folder that is not on `origin/main` (`--allow-unlanded` overrides), and a gate whose last line is not `GATE PASS (<N> tests)`. To try the window with built-in sample sessions and no bridge: `. scripts/env.sh && cargo run -p observatory-app -- --demo` (WSLg). `station/README.md` has the details, and `station/docs/BRIEF.md` is the product spec.

**Config.** The bridge reads one JSON file, outside the repository: `--config <path>`, else `$OBSERVATORY_BRIDGE_CONFIG`, else `$XDG_CONFIG_HOME/observatory/bridge.json`, else `~/.config/observatory/bridge.json`. Every field is optional; an unknown field is an error the bridge reports, then it starts with defaults. Without a file only sessions started in the home folder appear, with a sidebar note saying where the file goes. The window reads it once at startup.

| key | default | meaning |
|---|---|---|
| `projects[].name` / `.root` | required | the sidebar heading; the folder (a session belongs to the project whose `root` or `worktree_roots` holds its launch folder, longest match wins) |
| `projects[].worktree_roots` | `[]` | folders holding the project's kit worktrees |
| `projects[].gallery` | `[]` | image folders for the Visuals view, scanned recursively (`*` and `?` match in a path segment) |
| `projects[].exact` | `false` | claim only `root` itself (use it for the home folder) |
| `seats` | `[]` | names shown as seats; with none set, the kit's default seat name `Orca` |
| `cutoff_days` / `liveness_secs` / `coalesce_ms` | `7` / `5` / `250` | how far back to read at startup (`0` = all); how often running processes are re-checked; how long updates to one session wait to go out together |

**Typing to an agent: the safety rules.** Typing is the only thing the Station does besides reading, so it is narrow on purpose.

- **Only on an explicit Send.** Nothing is typed until you click Send or press Enter (Shift+Enter is a new line). Nothing sends on startup, reconnect or focus, and a draft is never resent on its own.
- **Only to the selected agent's own live tmux pane.** At send time the bridge finds the pane from the running process tree (that agent's `claude` process and the tmux pane it is in), never by name. It refuses when the agent is not running, is not in tmux, or the process or pane is ambiguous.
- **Sent only when the agent's status is known to be safe.** Claude Code's session registry must say `idle` (the prompt is open), `busy` (a turn runs; the message queues) or `shell` (a shell command runs beside the open prompt). If it says `waiting` (a question or permission dialog is open), gives no status, or gives any other value, nothing is sent and the window says why.
- **Sent only while the idle input box is on screen.** Right before the paste and right before the Enter, the bridge reads the pane's visible text (`tmux capture-pane -p`, read only). It types only when Claude Code's idle input box is at the bottom of the screen; any other screen (a question, a permission dialog, a shell, an empty or unknown screen) refuses, and the window says why. If the screen cannot be read, or the read takes over two seconds, the send is refused too. This catches a dialog that opened before Claude Code wrote "waiting" to its registry.
- The text is pasted as one block (`tmux load-buffer` plus a bracketed `paste-buffer`, so newlines stay inside the message), the pane is checked again, then Enter is pressed once. If the re-check finds that something changed after the paste began, the window says the result is uncertain and keeps your draft. A change in the moment between the last check and the Enter is not detected (see the limits).

**Known limits.**

- **A question that opens at the wrong moment.** The status and screen checks happen just before the paste. If the agent opens a question in the instant between those checks and the paste, the pasted text lands in the question, though the bridge does not press Enter on it (the checks before the Enter no longer see the input box). Whether stray keys can pick an option in a real dialog has not been tested.
- **A change right before the Enter.** The last checks (status, pane, screen) run just before Enter is pressed. If a question opens in the few milliseconds between them and the Enter, it is not detected, and the Enter goes to whatever is on screen then. Nothing checks the pane after the Enter.
- **The screen check depends on how Claude Code draws its input box.** A send types only when the bottom of the pane shows the input box as Claude Code 2.1.322 draws it: a rule of `─` (it may carry the session name), the `❯` prompt row and any typed rows, a second rule, then up to six status or hint rows that start with two spaces. That shape comes from real `tmux capture-pane` captures. If a future Claude Code draws the box differently, every send is refused until the check is updated: an unknown screen refuses, it never sends. The refusal tests for the question menu and the permission dialog use shapes derived from Claude Code's code, not captured from a live dialog.
- **What `shell` means is inferred, not documented.** Claude Code's registry reports `shell` for some live sessions. On one machine with ten live sessions (each registry file checked against its process's start time in `/proc`), every `shell` entry had a running shell child process and no idle entry did, so `shell` reads as "a shell command runs beside the open prompt". Sending is allowed for it. If a future Claude Code uses `shell` for something else, this rule needs checking again. Any status the bridge does not know is refused.
- **The privacy checks are heuristics.** `real-data-check.py` does not yet catch timestamps rounded to the second or with zeroed milliseconds, epoch-millisecond numbers, or ids with changed case or dashes. `clean-tree.py` does not catch a term split across lines, a term inside base64, `%xx` or HTML entities, or a term spelled only with hex letters inside a long hex run.
- **The log format is undocumented.** The parser follows Claude Code's local files as they are today and skips unknown record types. A new Claude Code version can still change what shows.
- **Windows with WSL only, for now.** The window expects the bridge at `~/.local/share/observatory/bin/observatory-bridge` in the default WSL distro. The bridge itself starts directly on Linux, but there is no native Linux window build or installer yet.
- Pages older than `cutoff_days` do not appear in the pages list. Raise it to see older ones, at some cost in startup time.

**Choosing it in setup.** `/orcastration-kit:kit-init` asks once: interface = CLI (the default; nothing changes) or the Station. The answer is stored as `interface: cli | station` in the team block of `ORCHESTRATION.md`. Choosing the Station prints the install steps above and runs nothing.

## Assumed plugins (user-level — documented, never copied)

The workflow assumes nothing beyond stock Claude Code. These user-level plugins are
routinely present on the origin setup and complement the kit, but the kit never installs
or requires them: `superpowers` (TDD/debugging discipline), `code-review`, a token/context
hygiene plugin. If a skill here references one, treat it as optional.

## Security

Report a vulnerability privately, never in a public issue: see [SECURITY.md](SECURITY.md) for the
supported versions, the private reporting channel and what to expect. CI scans every push and pull
request for secrets, and `tests/leak-guard.test.sh` keeps personal paths and keys out of the repo.

## Contributing

Pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers setup, `bash tests/run.sh`, the
branch and PR flow, commit messages and the optional pre-push secret scan. Everyone follows the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Contributors

- Miles Brown (@MilesBrown34): also presented the disk-cleanup issue behind `retro-worktrees.sh`, `docker-cache-cap.sh` and the low-disk guard
- Naga/Omie (@Babasher): presented the disk-cleanup issue behind the same scripts
