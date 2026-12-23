# Project Orchestration Config — the overlay the kit's skills read

> Generic protocol lives in the kit (`orcastration-kit` plugin) and in `AGENT_BOARD.md`'s
> protocol table. THIS file holds everything project-specific. Every kit skill reads this
> file first and defers to it. Keep it short, keep it true.

## Gate

The trusted fast verification command(s) and what a REAL pass looks like.

```
command:      <e.g. npm test | make check | cargo test --workspace>
pass proof:   <the literal summary line to assert, e.g. "Tests N passed / 0 failed" per suite —
               NEVER trust exit code alone; a chained clean run can mask an earlier failure>
never run:    <known-flaky full-suite commands and WHY, e.g. "full parallel test — container storm">
slow path:    <the exhaustive gate reserved for pre-deploy / before a train, and when it's required>
run from:     INSIDE your own worktree (a script that cd's to its own dir gates the tree it lives in)
throttle:     bash scripts/gate-throttle.sh <command>   (host-wide slots: `gate_slots:` in the team block)
```

- **One full gate per tree.** Builders run the touched test files directly while they work (RED
  proofs, mutants, mid-row checks) and the FULL gate once, at GREEN-FINAL. A verifier reading at the
  builder's GREEN-FINAL SHA uses the builder's gate log at that SHA as gate evidence (it checks the
  printed counts itself) and runs only the extra files and mutants it needs. Mutants never go
  through the full gate.
- **Every whole-suite run goes through the throttle**, the full gate and any whole test suite alike,
  so N sessions on one machine never run N heavy suites at once (load flakes look like real reds).
  One or a few test files may run directly.
- `bash scripts/quiet-mode.sh on|off|status` frees the machine for the human: no NEW throttled run
  starts while it is on; running ones finish. The seat turns it on and off when the human asks.

## Change classes

Path patterns → risk class → extra gate + verifier escalation. Classes listed here as
high-risk get an AUTO independent verification before reconcile.

| Path pattern | Class | Extra gate | Verifier model |
|---|---|---|---|
| `<e.g. src/engine/**>` | `<e.g. golden-critical>` | `<e.g. goldens byte-identical>` | strongest available |
| `<e.g. **/migrations/**, schema files>` | `migration` | `<boot/constraint check>` | strongest available |
| `<e.g. billing/auth paths>` | `economy` / `security` | `<value/path tracing>` | strongest available |
| everything else | `standard` | — | default strong model |

## Deploy

```
vehicle:      <the ONE command the seat runs for a wave train, e.g. make deploy | gh workflow run deploy>
exclusivity:  claim the DEPLOY slot on the board first; under an ORCHESTRATOR ACTIVE banner only the seat deploys
post-deploy:  <how to verify the deploy actually took, e.g. bundle marker / health URL>
deploy_policy: ask             # ask | auto-when-green
```

- `deploy_policy: ask` (default): the seat asks the human before every deploy. `auto-when-green`: the seat
  deploys a train whose rows all passed their READ and whose gate is green without asking, then tells the
  human what shipped. Hotfixes the human asked for ship at once under either policy.

## Locked

Constants, formulas, fixtures, and files that subagents must NEVER change without the
human's explicit sign-off in-context:

- `<e.g. balance constants in src/constants.ts>`
- `<e.g. golden fixtures>`

## Secrets (never read)

Paths a session must never read, search or name in a command: key stores, token files, the locked copy of
them. The kit's secrets guard (PreToolUse on Read, Grep and Bash; needs the `.kit-hooks` marker) refuses them
with a one-line reason and tells the session to ask the human. **The list is the switch:** no entries, no
guard. `~` is the home directory; a directory covers everything beneath it; an entry with `*` is a pattern
matched against the whole path. It is a speed bump for an agent, not a sandbox (a path reached through a
variable, a symlink or a script is not seen).

```
# never_read:
#   - <e.g. ~/.config/<app>/secrets/>
#   - <e.g. ~/.config/<app>/secrets.tar.gpg>
#   - <e.g. *.pem>
```

The block above is commented out on purpose: the guard stays OFF until the human removes the `#` from the
`never_read:` line and from the entries they keep (replace the examples with real paths).

**List the credential FILES, not the folders they live in.** Good entries: `~/.config/<app>/token.json`,
`~/.netrc`, `~/.ssh/id_ed25519`, a locked archive, `*.pem`. Do not list `~/.claude/` or `~/.ssh/` as a folder:
a session needs its own Claude Code settings and logs, and a listed `~/.ssh/` refuses every `ssh` command that
names a host from `~/.ssh/config`. Anything that needs a listed key (an ssh login, a token) is a step the human
runs in their own terminal; a session asks for it and never reads the key itself.

To let ONE file under a listed path through (a key a tool must read), the human adds its exact path under
`allow_read:`; it stays allowed until the line is removed. Only that file passes (Read, a Grep of that file, a
Bash command naming it only as `NAME=<file> <program>`, `export NAME=<file>; <program>` or `cat <file> | wc -c`);
the folder, its other files, a glob, a `..` / `//` spelling and any other command naming the file stay refused. An entry that
is a directory, a symlink or a pattern is ignored. Leave it empty unless the human asks.

```
# allow_read:
#   - <e.g. ~/.config/<app>/secrets/<one-key-file>>
```

## Sessions

```
board path:     docs/orchestration/AGENT_BOARD.md
archive dir:    docs/orchestration/archive/   (BOARD_ARCHIVE_<YYYY-MM-DD>.md; archive past ~60 KB)
tag scheme:     <Name> [<ref>]  — Name = the terminal's `claude --name`, ref = from ListAgents
context marks:  1M window: self-report ~350K, hand over by ~400K · 200K window: ~120K / ~150K
evidence dir:   ~/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/   (probe scripts, gate/run logs, READ evidence, mutant outputs)
questions:      blocking   (blocking | non-blocking — see the orchestrate skill §11)
                measure: python3 scripts/ctx-fill.py <uuid> --window 1m|200k   (never bytes ÷ 4)
start team:     bash scripts/start-team.sh [--dry-run] [--siblings N]   (skips names already running)
recycle:        bash scripts/recycle-sibling.sh <Name> [prompt] [--model M] [--effort E]   (prints commands + exits 2 where no terminal can be opened)
```

Team — `scripts/start-team.sh` and `scripts/recycle-sibling.sh` read this block (flags override
it; without it the defaults are seat `Orca`, siblings `Sib1`..`Sib2`, normal permissions). Keep
the `team:` line unindented and the keys indented. `permission_mode` is one of `normal`
(asks before risky actions), `accept-edits` (`--permission-mode acceptEdits`), `auto`
(`--permission-mode auto`); `start-team.sh --mode X` saves it here so recycles reuse it.
`worktrees` is `advised` (every session is instructed to work in its own git worktree; nothing
blocks it) or `enforced` (the kit's PreToolUse hook blocks file edits in the main checkout, except
`docs/orchestration/**`, the log and the status doc — needs the `.kit-hooks` marker). Keep
`advised` if your workflow deliberately shares one tree or file between agents.
`git_guard` is `off` or `on`. With `on` (and the `.kit-hooks` marker) the kit's PreToolUse Bash
hook blocks `git stash` (except `list`/`show`), `git add -A`/`--all`/`.`/`-u` without paths,
`git commit -a`/`--all` and `git pull --rebase`, telling Claude the safe alternative. Default:
`off` until set; kit-init sets `on` when it starts a team (seat + siblings). A human can still
run those in their own terminal.
`ctx_guard` is `off` or `on`. With `on` (and the `.kit-hooks` marker) the kit's context guard
(PostToolUse + UserPromptSubmit) measures each session's fill on every tool call and prompt and,
from the warn mark up, injects one line: approaching (300K), report now (350K), hand over now
(400K); on a 200K window 100K/120K/150K. It repeats every ~15K of growth (8K on 200K) and on
every prompt, so nobody has to remember to measure. Same default as `git_guard`: kit-init sets
`on` for a team. `context_window` (`1m` or `200k`, default `1m`) picks the marks for
the guard; a session whose transcript names a Haiku model always gets the 200K marks.
`context_marks` (optional, `<report>/<handover>`, for example `500k/600k`) moves the 1M marks for this project: the guard's report and
hand-over lines and `scripts/ctx-fill.py` both read it (the warn mark sits 50K below the report mark). Use it when sessions in this
project stay reliable past 350K; no key, or a malformed one (one warning line), keeps 350K / 400K. The 200K marks never move.
`rebuildable_dirs` (optional, folder names separated by commas, for example `.godot, .import`) lists the cache folders your project
rebuilds on its own, such as a Godot import cache. `scripts/retro-worktrees.sh` and `scripts/disk-sweep.sh` count an ignored file
under such a folder as rebuildable output, like `node_modules`, so a merged, clean, idle worktree that holds only that cache is
removed instead of kept for ever. A name is ONE folder, not a path or a glob (no `/`, no `*`, no `..`); a bad value is ignored with
one warning line and the trees stay. No key = no change.
`lean_start` (optional, `on` or `off`, default `on`; `off` keeps a project's start exactly as it was) is the lean start: a builder or reader launched by the kit starts without
tools it hardly uses and with a shorter skills list, so its first request is smaller (Bloodlines counted about 24,000 tokens that
almost no session used). The seat (`seat:`) is never cut; neither is a session with no seat named. `lean_tools` (optional, a comma
list) REPLACES the kit's default cut list: `ReadNotifications, Workflow, ScheduleWakeup, AskUserQuestion, ReportFindings,
mcp__claude-artifacts` (the claude.ai page tools, one server entry for all of them). Agent is NOT in the default, because a
session without it cannot run `verify-feature` (it starts the verifier agent); a project that never starts helper agents may list it.
A tool name the kit does not know, or one a session needs (SendMessage, ListAgents, Bash, Read, Edit, Write, Grep, Glob, Monitor,
CronCreate, ToolSearch, Skill), refuses the launch with one line, because claude ignores an unknown name and a typo would cut
nothing. A cut tool a session needs once (publishing a page, reading its "notifications pending" notice): the seat recycles it
with `recycle-sibling.sh --full-tools`, one launch only, never inherited. `lean_skill_budget` (optional, characters, default 6000)
caps the skills list in a session's start; every skill stays, with a shorter description. The cut is a per-launch settings file
outside `.claude/` plus one `--disallowedTools=` word, never an edit of a live settings file. `scripts/lean-check.sh` reads a
launch's argv (`sibling-shell.sh <Name> --model M --print-argv`) and fails on a name that cuts nothing.
`no_prompt` (optional, `on` or `off`, default `on`) is the no-prompt hook (`hooks/no-prompt.py`, on the PermissionRequest event). A call that
would show a permission dialog is DENIED, never granted, with one message that tells the session to do it another way (one plain
command a call, Edit or Write for files, `rm` with a full literal path alone, `tail -n +N` for a saved result) and, when no form
works, to stop that step, finish the rest and send the seat the exact command, which the seat brings to the human as a one-off. The
scratch folder in its rule 5 is the part of the `evidence dir:` line (Docs section) before its first `<` placeholder; `no_prompt_note:
<one sentence>` adds a rule only this project has. Each refusal writes one line to `~/.orcastration-kit/scratch/hooks/no-prompt.log`;
`scripts/no-prompt-report.sh` counts them by command shape (one refusal per session, time and command), so the shapes that prompt
get cured. A hook that cannot read its input answers nothing, so the dialog shows as before. Limit: the human can no longer approve
a dialog by tap; a step only they may approve reaches them as a `! <command>` they paste.
`safety_guards` is `off` or `on` (default `off`). With `on` (and the `.kit-hooks` marker) more hooks
refuse the accidents that shared checkouts keep producing, each with ONE stderr line naming the safe form: `discard-guard`
(`git checkout -- <path>`, `git restore`, `git reset --hard` over uncommitted edits, or any raw restore inside an untracked script
the command runs), `pkill-full-guard` (`pkill -f`, or a `kill` fed from `pgrep -f` / `ps | grep`),
`prettier-dir-guard` (`prettier --write` on a directory), `conflict-marker-guard` (a commit or `--continue` that would
commit a conflict marker), `sendmessage-sha-guard` (a message naming a sha git cannot resolve), `bash-rules-guard` (a background run that writes before its
gate call, an edit and its commit joined by `;` or a newline, a status read after `<tool> | tail`; each names its escape variable)
`write-rules-guard` (a Write or a line-changing Edit of the `log:` file, which is append-only, and a
haiku writer of the log, the board or the status doc), `ask-seat-only` (an `AskUserQuestion` dialog from any session but the seat, or an unnamed
session the human started by hand; siblings and subagents send the question to the seat; it fails CLOSED) and `recycle-after-write-guard` (one command that writes a file and then calls `recycle-sibling.sh`: a failed write would be lost with the session). An eighth, `clock-time-guard`, blocks a seat reply that states a clock time with no `date` run in the turn (the seat is the `seat:` key). A ninth, `launch-load-guard`, asks `scripts/where-to-run.sh` before a `recycle-sibling.sh --here` or `--host` launch and refuses one that names the busier machine unless the command states `WHERE_REASON="<why>"`, and one that names a machine under its memory floor (a `--here` recycle of a session that runs here passes). They need python3 and
fail open on anything they cannot read. A human can still run those commands in their own terminal.
`interface` is `cli` or `station` (default `cli`). `station` means you chose the optional Orcastration Station window (the README section of that name); nothing in the kit's scripts reads it, and `cli` changes nothing. `kit-init` sets it with `scripts/station-interface.sh`.
`second_host` (a `<placeholder>` or no key = one machine): the ssh target of a second machine that may take
sessions, for example `you@192.168.1.20`. There is no session cap: `scripts/where-to-run.sh` sends a new session
to the machine with the lower CPU busy share (percent of its total compute) and refuses a launch on a machine under its memory floor (set it
with `scripts/where-to-run.sh --set-second <target>`, check it with `--check-second`; `second_repo` names the
project folder there when it differs). An old `max_sessions` key is still read and limits nothing. Each
session holds several GB of RAM; on WSL, Windows kills the whole VM when it runs out of commit, with
nothing logged inside Linux. After such a crash, relaunch ONE session at a time and check it is up
before the next.
`gate_slots` (default 2) is how many throttled runs (`scripts/gate-throttle.sh`) may run at once on
this machine, plus one priority slot for the paths the seat lists in
`~/.orcastration-kit/runtime/gate-priority.txt` (release/train gates). Lower it if gates flake under load.
While a priority gate runs (deploy mode) new normal gates wait and the other running gates are confined to the first `GATE_DEPLOY_OTHERS_PCT` (25) percent of the CPUs, then given their own masks back. `gate_reuse_check` (optional; add it to the team block, or set `GATE_REUSE_CHECK`) is a command run as `<it> <the gate command>` before a gate queues: exit 0 means the tree already has a green record, so the gate is skipped.
`model` / `effort` (both optional) set the default for every launch: `model` is `opus[1m]`, `sonnet[1m]`, `haiku` or a full model id (default `opus[1m]`), `effort` one of `low|medium|high|xhigh|max` (default: not passed). The launch scripts ALWAYS pass `--model` and never inherit the old session's, so a recycled session starts on the model its lane needs, not on whatever the terminal had. `--model` / `--effort` flags override the block; a bad value in the block is ignored with a warning, a bad flag exits 64. Per-lane choices: orchestrate skill, "Model per lane".
`terminal` picks how session windows open: `auto` (detect) or one of `wsl-wt`, `wsl-conhost`,
`tmux`, `tmux-detached`, `macos-iterm`, `macos-terminal`, `gitbash-cmd`, `linux-<emulator>`
(e.g. `linux-gnome-terminal`), `manual`. `bash scripts/start-team.sh --terminal list` shows
what is available on this machine; a `--terminal` flag overrides this key.
You can change any of this at any time — just ask Claude to change it.

```
team:
  seat:             Orca
  prefix:           Sib
  siblings:         2
  permission_mode:  normal
  worktrees:        advised
  git_guard:        off
  ctx_guard:        off
  safety_guards:    off
  context_window:   1m
  # context_marks:   500k/600k    # optional: report / handover on a 1M window (default 350k/400k)
  # rebuildable_dirs: .godot, .import   # optional: cache folders a worktree may lose (default none)
  # lean_start:       on        # optional: builders and readers start without the tools they hardly use (default on; off = as before)
  # lean_tools:       ReadNotifications, Workflow, ScheduleWakeup, AskUserQuestion, ReportFindings, mcp__claude-artifacts   # optional: replaces the default list
  # lean_skill_budget: 6000     # optional: characters for the skills list at a start (default 6000)
  # no_prompt:        on        # optional: a permission dialog is denied, never shown (default on; off = dialogs show)
  # no_prompt_note:   <one sentence>   # optional: a rule only this project has, added to the refusal message
  gate_slots:       2
  second_host:      <ssh-target>
  terminal:         auto
  interface:        cli             # cli | station
```

`evidence dir`: every scratch file a session makes (probes, logs it will quote, a verifier's evidence)
goes here, never under `/tmp` or a per-session temp dir: a reboot or a crashed VM wipes `/tmp`, and with
it the evidence a verdict rests on. Quote the path in reports so the next reader can open it.
`questions` is how the seat asks the human: `blocking` (the prompt waits for the answer; most people
prefer it) or `non-blocking` (for a human who steps away: text + a push notification, work that does not
depend on the answer keeps moving).

## Merge (`scripts/seat-merge.sh`)

The seat merges a READ-passed branch with `bash scripts/seat-merge.sh <branch> <READ-sha> "<message>"`, from its own linked merge worktree. It merges `origin/<branch>` onto a fresh `origin/main`, runs the checks below on the MERGED tree, and pushes the checked sha only when they are all green. These keys are optional; an environment variable (`SEAT_MERGE_<KEY>`, upper case) beats the file. The block is read BEFORE the merge, from this worktree's checked-out copy of this file, so a branch that edits it takes effect on the next run.

- `format_cmd`: the format check. Default: your `format:check` package script, when `package.json` has one; else none (a note says so).
- `install_cmd`: runs once before the checks, only when at least one check applies, so a stale install cannot give a false green.
- `check`: repeatable, `name | globs | command`. End the name with ` [slow]` (`full gate [slow] | * | npm test`) and the fast path (the default; `scripts/fast-path.sh`) skips it before a merge, with a warning; the nightly full run (`scripts/nightly-main.sh`) runs every check on main. No `[slow]` mark = never skipped. `globs` are matched against the paths the merge changes (`docs/*` a directory, `*` every merge). A red check is rerun once alone; red twice refuses. **Recommended: one `check:` line with globs `*` that runs your fast guards, so no merge reaches main without them**; add narrower lines for the slower suites a path should trigger.
- `allowed_paths`: path prefixes (default `docs/orchestration/ docs/timeline/build-log.md docs/AI_CONTEXT.md`). When the push loses a race to commits that touch only these, the same merge is redone and pushed without re-running the checks (at most 3 times). Any other path refuses.
- `yield_max_s` / `yield_poll_s`: the merge waits (at most `yield_max_s`, default 3600, polling every `yield_poll_s`, default 5) while another session holds a "waiting pusher" ticket, so a retrying push is not starved.
- `marker_exempt`: repeatable, a path prefix the committed-conflict-marker scan skips (default none; a doc that quotes markers on purpose). The scan runs on every merge before the format check and refuses a merged tree that holds markers. It is read before the merge, so a branch cannot exempt its own markers.
- `idle_minutes`: the builder's worktree is removed after a merge only if nothing in it changed this recently (default 30).
- `generated`: repeatable, `path | command`: a file a command writes (a bundle, an index). A merge that conflicts ONLY on listed paths that both sides still hold is not refused: main's copy is taken, the command runs on the merged tree, and its output is committed on top ("chore: regenerate ..."); the checks then run on that tree. Any other conflicted path, a path one side deleted, a failing command, or a command that writes an unlisted path still refuses. Read before the merge, so a branch cannot list its own paths.
- `SEAT_MERGE_LOG_DIR` (env only): where a refused run keeps its check log; defaults to `logs/` under the runtime dir.
- `SEAT_MERGE_RUNTIME_DIR` (env only): where the lock and tickets live; defaults to `KIT_RUNTIME_DIR`, else `~/.orcastration-kit/runtime`.

```
seat_merge:
  format_cmd:     <your format check, e.g. npm run format:check>
  install_cmd:    <your install, e.g. npm ci>
  check:          guards | * | <your fast guard command, e.g. npm run test:guards>
  check:          full suite [slow] | src/* tests/* | <your slower suite for source changes; skipped before a merge on the fast path, run nightly>
  allowed_paths:  docs/orchestration/ docs/timeline/build-log.md docs/AI_CONTEXT.md
  yield_max_s:    3600
  yield_poll_s:   5
  idle_minutes:   30
  marker_exempt:  docs/quoted-markers/
  generated:      docs/index.json | node scripts/build-docs-index.js
```

Keep comments out of the block: a comment line ends it, and a trailing comment becomes part of the value.

## Release check (`scripts/release-check.sh`)

`bash scripts/release-check.sh [--fast | --full]` runs `test_cmd`, then `fast_cmd` (fast path ON, the default) or `full_cmd` (the strict
mode, or `--full`). A red stage stops it. Keep comments out of the block.

```
release:
  test_cmd:       <the tests that guard the release itself, e.g. npm run test:release>
  fast_cmd:       <typecheck + production build, e.g. npm run typecheck && npm run build>
  full_cmd:       <your full gate, e.g. npm test>
```

## Pending work (`scripts/pending-work.sh`)

The seat's periodic poll for built work that never reached main: `bash scripts/pending-work.sh [--json]` lists, from git and the board text on origin/main, rows that passed their READ but are not merged (PASSED, NOT ON MAIN), stalled branches (IDLE), a reported GREEN-FINAL commit that is on no remote (UNPUSHED GREEN-FINAL) and recent branches cut from a stale main (BEHIND MAIN). Exit 0 = nothing pending, 3 = something listed. It is read-only. Every project-specific part is a hook; the block is read from origin/main, and an environment variable wins:

- `board_path` (`PENDING_BOARD_PATH`): the live board. Default `docs/orchestration/AGENT_BOARD.md`.
- `archive_path` (`PENDING_ARCHIVE_PATH`): the directory of dated archives (`BOARD_ARCHIVE_<YYYY-MM-DD>*`). Default `docs/orchestration/archive`.
- `row_id_regex` (`PENDING_ROW_REGEX`): how a row id reads, a Python regex without anchors. Default `[A-Z][A-Z0-9]*\d+-\d+[a-z]?` (a prefix, a number, a dash, a number).
- `docs_prefixes` (`PENDING_DOCS_PREFIXES`): space-separated commit-subject prefixes that do NOT count as shipping a row. Default `docs( docs:`.

```
pending_work:
  board_path:     docs/orchestration/AGENT_BOARD.md
  archive_path:   docs/orchestration/archive
  row_id_regex:   [A-Z][A-Z0-9]*\d+-\d+[a-z]?
  docs_prefixes:  docs( docs:
```

Keep comments out of the block, as for `seat_merge:`.

## Docs (institutional memory)

```
status doc:   docs/AI_CONTEXT.md           # what orient reads first: current state, deferred work
log:          docs/timeline/build-log.md   # append-only: Edit (append after the last lines), NEVER Write
memory:       Claude Code's auto-memory (~/.claude/projects/<slug>/memory/) — created by Claude Code; retro writes lessons there
```

## Validator seat

A sibling that NEVER builds — it only READs (verifies), re-reads fix rounds, verifies trains,
falsifies guards, and measures. Independent of every row because it built none of them.

```
validator:      <e.g. Check — or "none: any non-builder sibling READs">
lanes:          READ · re-read · train/merge verification · falsification · measurement
never:          build or fix rounds (a validator that builds loses its independence)
```

## Test hazards

Project-specific traps that make a red untrustworthy or a green vacuous:

- `<e.g. integration tests flake under container concurrency — run files one at a time>`
- `<e.g. piping test output masks the exit code — always read the real summary line>`
