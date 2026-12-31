# Changelog — orcastration-kit

Newest first.

## 0.26.0 - 2026-12-31

**A rule needs its check.** From now on a project that has the kit marker cannot write a new rule without saying what holds it.
- **Added: `hooks/rule-needs-check-guard.py`, ON by default.** A Write, Edit or MultiEdit that ADDS an order (must, never, always, only, do not, don't, "no X without") to the project's `CLAUDE.md`, `docs/rules/*.md`, a skill, a handover or take file, or a memory file of kind feedback is refused, with one line saying why, unless the same write holds `enforced by: <path>` (a file that exists under `scripts/`, `tests/`, `hooks/` and the like) or `enforcement row: <id>` (a row on the board or with a brief; a project with no board accepts any id of the right shape, such as `ABC-12` or `#34`). Text with no order passes, so does a case or punctuation fix of an order already there, and so do the owner's own quoted words (`ownerNames`). It runs in every repo with the `.kit-hooks` marker; it needs no `safety_guards: on`. **Turn it off:** `rule_checks: off` in the `team:` block of `docs/orchestration/ORCHESTRATION.md`; **one source off:** `"sourcesOff": ["memory"]` in the optional `docs/orchestration/rule-checks.config.json` (also the place to add a rule source or change an order word). It needs python3 and fails open (a crash allows the write). A write by `Bash` is not seen, and only the `CLAUDE.md` at the project root is judged. The memory source finds the folder that Claude Code's `autoMemoryDirectory` setting names (project, local or user settings), so a session on another account judges the same folder.
- **Added: `scripts/rule_census.py`** (with `scripts/rule_enforce.py`, the shared logic; `kit-init` copies both). `check` is the gate command: the first run on a project with no census WRITES one (every rule marked `text`, kind `todo`, a waiting list holding all of them) and never blocks; later runs exit 1 on a rule with no row, a row that matches no rule or two, a check file that does not exist, and an unenforced rule that names no build row and is not on the waiting list (the list may only shrink). `count` prints one line, and `add --row <id>` adds a `text` row for each new rule, naming its build row. `orient` and the seat's take step print the `count` line at every start.
- **Added: `docs/RULE-CHECKS.md`** (what the hook refuses, the two ways to pass, how to add a rule source), `rule_checks` in the overlay template and `kit-init` (its step names the first census run), tests `tests/hook-rule-needs-check-guard.test.sh` (a bare project, a project with a rules folder and a board, a project whose memory folder is outside the repo) and `tests/rule-census.test.sh`.
- **Changed: the status HUD shows every account, not two** (`plugins/status-hud`). A session on account 3 or higher was counted as account 1. Now each account that a live session runs on has its own block and color, in the band's title and in a new ACCOUNTS part of the pane. The block of an account with no live session goes, unless the list below names it.
- **Added: two HUD options, both empty by default.** `accountsCmd` prints one line `<N><TAB><config folder>` for each account, so an account with nobody on it shows too (`×0`). `usageFile` names an account's usage file (`{n}` = its number) and adds the percent of its weekly limit. Only a session that draws the HUD runs the command, once a minute; a failed run keeps the last list.

## 0.25.28 - 2026-12-26

- **Added: `recycle-sibling.sh` prints the form that works when it finds no project folder** (a call from outside the repo). When the team block names a second machine and its project folder, the refusal (still exit 64) adds the `ssh` command that syncs the checkout there and recycles the name with `--here`. It is printed, never run. With no second machine set, the refusal text is unchanged.
- **Changed: three `recycle-sibling.sh` refusals name their allowed form.** The `--here` refusal for a name that runs on the second machine, the memory-floor refusal for a new session (both exit 73) and the live-shells refusal (exit 3) each add an `Allowed form:` line. Exit codes and the old lines are unchanged.
- **Added: a clone far behind its origin says so.** `read-handoff.sh` adds one `note:` line on stderr (stdout stays the one OK line) when the checkout is over 20 commits behind its upstream. `kit-init` and the brief template say: build kit changes in a fresh worktree off the kit origin branch; the local kit clone may be far behind.

## 0.25.27 - 2026-12-26

**The deploy monitor's startup race, the release helper's last line, and the end of a verdict format line.**
- **Fixed: the deploy monitor's startup wait ends when its state folder is gone** (`scripts/gate-throttle.sh`). A folder removed before the monitor first read `active` left it waiting until its owner died; a busy host made case 6a of `tests/gate-throttle-deploy.test.sh` flake by exactly this. **Added: the test seam `KIT_DM_PAUSE_START`** (seconds the monitor waits before its first look; inert unless set). Tests: case 6a waits for the monitor's ready file, new case 6a3 (the race, every time) and 6a4 (an unset seam starts no extra sleep).
- **Fixed: `brief.sh --check` refuses a verdict with text after its last result word.** A format line ends at its last result word or that word's closing paren ("Verdict: DEVIATES, BROKEN in part C" is a verdict). One trailing period, colon or semicolon is allowed ("Verdict: PASS or DEVIATES."). Still refused: two remarks after the last word, a nested remark, and text after it (", with the reason"). Known gap, kept: the text inside a remark is not read, so "Verdict: PASS (A, C) / DEVIATES (B, G)" still passes.
- **Fixed: `release-bump.sh`'s last line** says the `kit-copy-hashes.sh --generate` step runs AFTER the release commit (it reads release commits) and that the manifest is its own commit; CONTRIBUTING says the same.

## 0.25.26 - 2026-12-26

**Hand-off scripts, part 2: a release-bump helper and five small script faults.**
- **Added: `scripts/release-bump.sh <version> [--dry-run]`** edits the five version places of a release (both manifests, the bug-report placeholder, the disk-sweep version pin, the CHANGELOG heading) and prints the README line still written by hand. It refuses a version not above the current one (or with a leading zero), a dirty tree and a CHANGELOG with no Unreleased block, checks every pattern before it writes a file, and its last line names the `kit-copy-hashes.sh --generate` step a release with an unreleased manifest line needs.
- **Fixed: `brief.sh --check` no longer refuses a verdict format line** ("Verdict: PASS (...) or DEVIATES (...)": two or more whole result words, joined only by "or", "/" or a comma, a parenthesized remark between them ignored). A line with one result word ("Verdict: PASS (1 note)", "PASS (the suite passes)") or with other text between two ("PASS, no part BROKEN") is still refused.
- **Added: `retro-worktrees.sh --branch <whole name>`** removes one named branch's tree; `--prefix seat/` also matched other sessions' trees.
- **Fixed: `read-handoff.sh` runs the receipt check on a host with no `timeout`** (macOS): `timeout`, else `gtimeout`, else a background-and-kill fallback that returns 124 at the limit. **Added: `--brief <file>`** for a row whose brief lives in another repo (a kit row run from the kit tree).
- **Fixed: `run-all-suites.sh` reds a suite whose log holds "command not found"** (a helper the suite never defined counts nothing, so its checks never ran and the suite looked green); its own summary line says RED.
- **Fixed: the `KIT_TEST_ONLY` path refusal** (`tests/run.sh` and `run-all-suites.sh`) names the form it wants: the bare file name.
- **Changed: the READ message for a kit row names `scripts/read-handoff.sh <branch> <sha> <ROW>`** (with `--brief <file>` for a brief in another repo) (one line in the orchestrate skill's READ hand-off step and one in the brief template).

## 0.25.25 - 2026-12-26

**The third batch of lessons from a project's first weeks, as text.** No code changes.
- **Added: falsify lines** (a zero needs a counter or a control, a meter run against itself, a reader's model with planted faults, the cure's own mutant through your own walk, a green mutant played before it is "without effect", one mutant per caller, a guard on a git subcommand starts from the table of its spellings).
- **Added: reader lines** in `orient-read` (a brief that points at another brief, a closed file named by file, a delta note, a delta read asks "rule or case", code printed by function, `git show --remerge-diff`, a verdict names what the model reached 0 times).
- **Changed: `orient-read` keeps the read worktree** until the seat says the row is on main or the read is closed; it used to remove it once the verdict was sent.
- **Added: brief template and orchestrate lines** (drafter checks, builder habits, one-session cost rule, the READ message names branch and tip, trial merges of riders against each other and against main).
- **Added: `docs/LESSONS.md` 76 to 90.**
- Tests: new pins in `tests/docs-pins.test.sh`.

## 0.25.24 - 2026-12-26

**The kit's suites run from a path that holds a space.** Tests only; no script or hook change.
- **Fixed: nine suites no longer skip** (recycle-brief, recycle-host, recycle-input-box, session-cap, sibling-shell, recycle-inplace, recycle-safety, lean-launch, wsl-tmux-default), and `no-real-tmux` as below: the whitespace skip guards are gone from `inplace-harness.sh`, `lean-launch` and `wsl-tmux-default`. A SKIP that exits 0 looked like a green run that tested nothing.
- **Fixed: tests that built a command string with an unquoted kit path** (`recycle-inplace`, `recycle-safety`, `job-run` case 14) quote it with `printf %q`; `recycle-inplace` reads the wrapper's word by NUL split, not by splitting a space-joined command line.
- **Fixed: tests that read a helper command the kit prints** (`work-makers` S2 and S4, `worktree-guard-work`) now expect the `printf %q` form (backslash before a space) that the kit prints, and run it with `eval`.
- **Changed: the WSL cases of `lean-launch` and `wsl-tmux-default` take a repo folder from the suite's own sandbox.** The launcher refuses a repo path with a space on a WSL backend by design (wt.exe and conhost command lines); each suite now pins that refusal (exit 64, the path named).
- **Fixed: `no-real-tmux` ran no dynamic half at a spaced path** (it said "skipped" and exited 0): the skip is gone and the launcher-suite list is read NUL-separated, so a path with a space no longer splits into two files.
- **Added: `tests/space-path.test.sh`**, a pin that runs `work-makers` from a copy of the kit at a path with a space and asserts it ran (no SKIP) and passed.

## 0.25.23 - 2026-12-26

**The second batch of lessons from a project's first weeks, as text.** No code changes.
- **Added: a "Hook forms" block** above "Do now" in `orient-brief` and `orient-read`: a refusal cancels the whole call; edit then stage as one `&&` chain; no pipe before a status read; no background write before its gate; no restore of a file with uncommitted changes.
- **Added: train lessons** in `assemble-train` (rows inside a rider, merge-message checks, a rider that moves by test files alone, a clash kept as both terms) and `audit-train` (an own chain first, a standing control for `tree_eq=NO`, a control for a pin player).
- **Added: falsify lessons** (a staged act asserted, a mutant that breaks the play, the fix under test among the mutants, a negative case with one reason, rules counted before mutants, one-process mutants).
- **Added: reader checks** in `orient-read` (readings by number carry their words, a closed file stays closed, a shortened sentence loses its limit, which main a trial merge joined, round two, a tools-only row's gate line, a sparse sandbox, the brief at the read's sha).
- **Added: brief template and orchestrate lines** (a find keeps its qualifier, the shipped-today arm of a measure, a value "it has today" is looked up, a memory slug names its machine, a hand-off lists files from `git show --stat`, a find needs main to hold its file, one round one part).
- **Added: `docs/LESSONS.md` 70 to 75.**
- Tests: new pins in `tests/docs-pins.test.sh`.

## 0.25.22 - 2026-12-26

**The seat's READ hand-off check is one command, `brief.sh` reports its errors on stderr, and `job-run.sh` installs with the kit.**
- **Added: `scripts/read-handoff.sh`**, the seat's READ hand-off check as one command (gate evidence, origin's branch, the contract, an existing verdict); one line, an exit code a step; a project's own receipt check is called through the `receipt check:` key. `brief.sh` takes `BRIEF_NO_FETCH=1` for it.
- **Changed: `brief.sh --evidence-dir` and `--verdict`** print their refusal and usage text on stderr, so a caller that takes the output as a path gets nothing.
- **Added: `brief.sh`** prints the remote branches that hold a commit the brief names, with the date of their last commit.
- **Fixed: `bootstrap.sh` and `kit-init`** install `job-run.sh`, `capped-run.sh` and `lib-load-check.sh`; the reader skill says where the kit's copy is.
- **Text:** the verdict is written where `--evidence-dir` says, on the machine the seat reads it; lesson 68 and the falsify build-output bullet say one thing each.
- **Tests:** `train.test.sh` pins that a rerere resolution does not hide a conflict from `audit.sh` (a suspicion checked and refuted: `git merge-tree` never reads the rerere cache).

## 0.25.21 - 2026-12-26

**A recycle no longer waits on a dead process, starts in the right folder on the second machine, and judges a brief against a fresh origin.**
- **Fixed: a process that ended and that its parent has not reaped (state Z) counts as dead.** It keeps its pid, so `kill -0` still answered for it. `launch_alive` (`scripts/lib-launch.sh`; the state is read from `/proc` or `ps -o stat=`; an unreadable state counts as alive) now ends the two wrapper waits of an in-place recycle at once (a zombie wrapper cost the full 60 s plus 30 s and then "NOT opening a tab"), and the live-shell look no longer counts a zombie shell child as live work.
- **Fixed: a recycle sent to the second machine (`--host`) starts in the project folder there.** The far command ran in the login folder and ended "no repo dir"; it now begins with a `cd` into the project folder.
- **Fixed: the stale-brief check reads origin after the fetch.** A checkout that was behind origin judged the brief's age on an old origin and refused (exit 3) a brief that origin already has a resume note for. One fetch now runs before both brief checks; a fetch that fails or times out keeps the old judgment and says so.
- **Changed: the launch-load refusal of a `--here` recycle of a name that runs here says to leave out `--here`** (the recycle replaces it where it runs and adds no session).
- Tests: `S23` of `tests/recycle-safety.test.sh` (a real zombie made by the test's own child, a fake `ps` for the unreadable and macOS branches), `B10` of `tests/recycle-brief.test.sh`, the far-folder case of `tests/recycle-host.test.sh`, two cases of `tests/hook-launch-load-guard.test.sh`.

## 0.25.20 - 2026-12-25

**The lessons of a train, a falsify battery, a READ and a brief, as text.** No code changes.
- **Added: train lessons.** `assemble-train` (the next train's first trial starts on the prior train's tip; a merge message draws every fact from the rider's whole chain; a rider that waits for a pick goes last) and `audit-train` (a union proved against the right merge base; a text proof of a union says nothing of two rules together; "not wired" needs two searches; one read can judge two rows, the full gate waits for it).
- **Added: falsify lessons.** A mutant that did not start is NOT STARTED, not red; reds counted per case; a fix that loosens a check gets its own mutant; a race-window seam stays in the window; a text pin's needle is counted first; a harness copies `.git`; a redirection swap still runs the redirection; a probe plays the product's own setting; a live mutant is a question to the product.
- **Added: reader checks** in `orient-read` (an earlier crash's order text first; three trees in one probe; `git grep` the tests for each changed name; every older tip beside the new one; the merge tree compared at every merging READ; red lines under old and new test; the evidence folder stays closed until the list is written; every check that names the changed file).
- **Added: brief template lines** (a retold card keeps its literal words and id; a fact names the grep behind it; the population is what the row touches; a card line copies the id; a paused row checks `git branch -r --contains`; a cloud launch names every file it asks for; a banner line never names a result before its READ is back) and **`orchestrate` lines** (the READ waiver in the first message of the assignment; a hook's text does not lift a ruled rule; a hand-over carries standing approvals and spend).
- **Added: `docs/LESSONS.md` 64 to 69** (a count proves only its stages; a near run plays the files together; a new gate branch per sha; a script-written file:line table; a cloud time guess from block 1; a grep-made test list names its configuration).
- Tests: 41 new pins in `tests/docs-pins.test.sh`.

## 0.25.19 - 2026-12-25

**Four small faults of a project's first READs.**
- **Fixed: the seat's hand-off check names a path a project has.** The orchestrate skill and the brief README said `bash skills/orient-brief/brief.sh --check`; they now say `bash <orient-brief folder>/brief.sh --check` (exit 127 from a project root before). A pin covers every skill, template, doc and agent file.
- **Fixed: a reader's verdict is written where the look finds it.** The brief template tells a READ to write `verdict-<sha12>.md` through `brief.sh --evidence-dir`, with other evidence in the same folder; the `--verdict` miss line names the expected file.
- **Changed: "its directory is gone" says what to do.** The entry is stale; the seat or Art runs `git worktree prune`; a builder or reader leaves it. The GONE state still matches. The command is escaped inside the message, and two behavior tests prove the text runs nothing (a gone folder leaves the other stale entry in place).
- **Changed: the brief template says how to read a tip in a fresh clone** (`git switch -c read-<row> <sha>` or `git worktree add <dir> <sha>`), since a project hook can refuse a detached checkout there.

## 0.25.18 - 2026-12-25

**One command runs every kit suite for the seat's merge, and no suite leaves a process behind**
- **Added: `scripts/run-all-suites.sh <logdir>`.** Runs every `tests/*.test.sh` on the tree it stands in (each through `KIT_TEST_ONLY=<file> bash tests/run.sh`, so `run.sh`'s checks and its `env -u TMUX` stay in one place) plus the status HUD's own suite, the way a full `tests/run.sh` runs it (SKIP line without the `claude` CLI or under a selection). One log a suite in the folder you name, a `<name> rc=<n> <secs>s` line a suite, the same lines in `summary.txt`, and a last line to wait on: `ALL SUITES GREEN <n> of <n>` (exit 0) or `SUITES RED <k> of <n>: <names>` (exit 1). A selection that runs nothing is exit 2, as in `run.sh`. A suite quiet for `KIT_SUITE_QUIET_S` seconds (default 300) gets `still running <name> <minutes> min` in the summary; no suite is ended for being slow (only a TERM, INT or HUP to the script ends the running suite). After the last suite it lists every live process that carries the run's `KIT_SUITE_RUN` marker (pid, age, command line), counts any as RED (`leftover-processes`, one more entry in `<k> of <n>`, so k is never above n) and ends none. Limit: a process whose environment was emptied (`env -i`) carries no marker and is not listed. The marker is exact, so another session's process on the same host is never listed. `CONTRIBUTING.md` names it as the way to run the whole suite for a merge.
- **Fixed: the deploy-mode monitor of a priority gate no longer runs for ever when its state folder is gone.** Its retry loop could never take the state lock again once the runtime folder was removed under a live owner, so it looped `sleep 5` as a child of init, holding no lock or slot. It now ends when `deploy-mode/` is gone. Every suite run left two to four of them.
- **Fixed: a TERM inside a priority gate's exit path no longer skips the stop of its monitor.** `dm_leave` zeroed the owner flag first, so a TERM that landed right after re-entered through the EXIT trap, returned at once and left the monitor to find the dead owner one poll later (2 of 140 random-timed runs; the monitor did end by itself within one poll). The monitor stop now runs on every call. Test seams `KIT_DM_LEAVE_FILE` and `KIT_DM_PAUSE_LEAVE` hold the gate in that window.
- **Fixed: `seat-merge.sh` ends the job before its children.** `seat_merge_end_job` ended a check's direct children first and the job a moment later, so the job's shell could run the check's next command in the gap. It now reads the children, signals the job, then the children. No STOP is used, so a death of the script between the signals cannot leave a stopped job behind. Limit: a child born in the gap between the read and the TERM can survive (a fork-heavy probe saw 5 of 300, against 7 of 300 on the old order); a process group per check closes it, not done here.
- **Fixed: four suites left `sleep` children behind** (`recycle-inplace`, `recycle-safety`: 13 `sleep 120`; `capped-run`: `sleep 48`; `multi-account`: `sleep 30`). The shared harness (`tests/inplace-harness.sh`) now ends a stand-in's children by pid and every process carrying the test's mark (`tests/lib-no-stragglers.sh`); `capped-run` and `multi-account` end their own children first. Each of the four ends with a pin that fails, naming the processes, when anything it started is still alive.
- Tests: `tests/run-all-suites.test.sh` (new, 50 cases), `6a` and `6a2` of `tests/gate-throttle-deploy.test.sh`, `T22c` of `tests/seat-merge.test.sh`, the straggler pin in the four suites above; the three gate suites wait for a gate whose hold has ended before their cleanup signals it.

## 0.25.17 - 2026-12-25

**Nine tests that held a wall-clock bound prove the order of events instead** (tests only: no line under `scripts/` or `hooks/` changes; the same cure as `disk-sweep` r1 F2 in 0.25.13, for the same cause: a bound in seconds is a bound on machine speed, and a busy machine turned it red)
- **Changed: a hung child, a limit, a cap and a stop are proved by a log, not a clock.** `worktree-guard-work` (a hung git), `bottleneck-watch` (a hung tmux and a hung capture-pane), `nightly` (R4, the stop of a run), `job-run` (the running-time limit), `capped-run` (the timeout), `seat-merge` (T22, a signal ends the run) and the `disk-sweep` SessionStart hook. Each fake child logs `start`, sleeps a finite 30 or 60 s and would log `done` only if nobody ended it, so a script that lost its limit goes red instead of hanging. The TERM trap is the fake's first line, and counts compare with at least. The limit values stay pinned without a clock: the `bottleneck-watch` shim logs every `timeout` argument, `worktree-guard-work` wraps `subprocess.run` and logs the timeout it receives, `capped-run` and `job-run` pin the limit their own message names, and `capped-run` also pins the cap the watchdog names (its cap case now runs under `--timeout 60`). A case that needs a `start` line is avoided where a kill can land before it (the logged shim or timeout line, or exit 124, proves the call instead).
- **Changed: the `disk-sweep` hook proof uses the real launch path.** The old line timed a hook that ran its launcher in the foreground (the test seam), so it could never have caught a hook that waits for the sweep. The new case starts a long fake sweep through the real detach and checks the hook returned while it had not logged `done`. One wait is left in that case: a poll of up to 30 s for the detached fake's `start` line. It waits for an event to happen, it does not bound how long anything took, and it cannot fail from load unless the detach itself takes over 30 s.
- **Fixed: a done marker no longer counts a killed sleep as "ended on its own".** `seat-merge` T22, `nightly` R4, `capped-run` case 2 and `job-run` case 8 wrote their done file with `sleep N; touch`, so a sleep ended by the stop let the shell go on and write it. One T22 HUP run read red that way in the 87-suite run (the done file was written 56 ms after the signal, not 60 s later; 36 of 36 looped runs under load did not show it). The marker is now `sleep N && touch`. `seat-merge` T22 also prints markers on a red (time sent, signal masks, file times) and has loop knobs: `SEAT_MERGE_T22_REPEAT`, `SEAT_MERGE_T22_SIGNALS`, `SEAT_MERGE_T22_ONLY`, and `SEAT_MERGE_T22_PKILL_DELAY` (widens the gap between the script's two kills, which turns the old form red on every run). Observed, not changed: `seat-merge.sh` ends a check's direct children before the job itself, so a check's next command can run in that gap.
- **Fixed: `bottleneck-watch.test.sh` had no `eq` helper** (a use of it would have run as an unknown command and still counted as a pass).

## 0.25.16 - 2026-12-25

**The work folder, piece 6 part A: detached trees leave, closed rows are archived** (all under the team key `work_layout: enforced`; key off = as before, byte for byte)
- **Changed (key on): a detached landed tree can be removed.** `bw_tree_verdict` (the poll and `work-tree-remove.sh` share it) judges a tree with no branch: landed = its HEAD is an ancestor of origin's default ref; the commit check is replaced by that test and every other refusal stays (uncommitted, untracked or non-rebuildable ignored file, skip-worktree file, live session or process, a file changed in the last 30 min, a locked tree, the main checkout, the tree the command runs in). A detached tree made under 24 h ago is kept (EMPTY-NEW: "detached tree"). `<root>/trees/nightly` is refused by name (the nightly run owns it). Key off: "detached HEAD: no branch to check, remove it by hand if you must", as before.
- **Added: `scripts/work-archive.sh [--apply] [--month YYYY-MM] <row>`** moves `<root>/rows/<row>/` to `<root>/archive/<yyyy-mm>/<row>/` (the month of the newest file unless `--month`). A dry run is the default; one row a call; one `mv` on one filesystem (it never copies and deletes). Refuses, naming why and touching nothing: key off, a bad name or month, a missing folder, an archived folder of the row already there, a symlink on the way, a tree of the row still listed or standing, a live session or process inside, a file changed in the last 30 min. A second run says "nothing to move: already in <path>". Nothing runs it by itself.
- **Changed: readers follow the move.** `work_find row` (shell and the Python twin) answers the new folder, else `archive/<yyyy-mm>/<row>` (newest month first), else the old scratch folder, else the new path; `brief.sh --verdict` searches the archived folder too.
- **Changed: `disk-sweep.sh` reports `archive/`** (key on, only when it holds rows): one summary line (rows, size, oldest month) and one `kept` line per month. It removes nothing there.
- **Changed: `seat-merge.sh` (key on) prints one hint line** when the last tree of a row is gone and the row has a folder: `row <row> has no tree left: when it is closed, bash scripts/work-archive.sh <row> ...`. It never runs it.
- **Changed: `discard-guard.py` (key on) refuses a tree made inside `trees/` in a shape the helper does not make** (a loose tree, `rows/<row>` with no session, a tree inside a tree); the refusal names the shapes and the make command. `ALLOW_WORK_LAYOUT=1` still allows it.
- **Changed: `bootstrap.sh` and `work-init.sh` copy `work-archive.sh`.**
- **Changed (text): the template's escape sentence says HOW each hook takes `ALLOW_WORK_LAYOUT=1`** (`discard-guard`: a command prefix or the hook's environment; `worktree-guard`: the hook's environment only), checked against both hooks; two pins in `tests/docs-pins.test.sh`.
- **Fixed after the READ (round 1):** a detached tree is landed only when EVERY commit of its own HEAD reflog is on the default ref (a commit made in the tree and left by `checkout --detach` lives only there; the refusal names it), and a reflog that is missing, damaged or empty keeps the tree; `work-archive.sh` checks the filesystem before it makes `archive/<month>` and removes a folder it made when a later refusal follows; the Python twin skips hidden folders of `archive/` like the shell glob; `work-archive.sh` is in the kit-init install line (its file list feeds the copy-hash manifest) and in both chmod lists, and is committed executable; the poll and command headers say detached removal needs the key; `trees/cloud/<name>` must hold the `-<kind>` dash; the seat-merge pin uses a tracer copy that records any call; the sweep test runs under `env -i` with a bait folder.
- Tests: `tests/work-archive.test.sh` (new), section F of `tests/work-trees-poll.test.sh`, the O3 block of `tests/worktree-guard-work.test.sh`, T29c of `tests/seat-merge.test.sh`. `tests/work-init.test.sh` M1 (the copy-hash manifest) was red until the 0.25.16 manifest commit regenerated it, and is green now.

## 0.25.15 - 2026-12-25

**The `.work/` layout texts, R6 B of the work folder row** (text only: no script or hook changes behavior; key off, every place is where it was)
- **Added: the team key is documented where a project reads.** `templates/ORCHESTRATION.md` gets a `work_layout` / `work_root` / `work_engine_ignore` paragraph (what on and off do, that `scripts/work-init.sh` adopts the layout and prints the key line, that no step writes the key) and two commented lines in the team block; `docs/GETTING-STARTED.md` gets a "Work folder" paragraph and the README a short section.
- **Changed: the evidence default names its new place.** The `evidence dir:` line, its key text, the brief template and the `assemble-train` and `audit-train` tables say that with `work_layout: enforced` the default is `.work/rows/<row>/` (`bash scripts/work-path.sh row <row>`); the key-off words are unchanged, and the `evidence dir:` value is still the kit default byte for byte (`skills/orient-brief/brief.sh` reads it).
- **Changed: "own worktree" names the place** in the brief template, the board template, the orchestrate, orient-brief and kit-init skills, the verifier agent, GETTING-STARTED, HOW-IT-WORKS, the glossary (a new "Work folder" entry) and the example session: `.work/trees/rows/<row>/<session>` with the key on.
- **Added: lesson 42** in `docs/LESSONS.md` (one folder for a project's own work, ignored from the first second, one helper that every maker and reader asks).
- **Fixed after the READ: the hook sentence is per hook.** The tree guard (`discard-guard`) needs the `.kit-hooks` marker, `safety_guards: on` and `work_layout: enforced` (not `worktrees:`) and refuses a `git worktree add` or `move` outside `<root>/trees`; the file guard (`worktree-guard`) needs the marker and `work_layout: enforced` and refuses only something NEW directly in the folder that holds the project. Both take `ALLOW_WORK_LAYOUT=1`. The template paragraph, the README and lesson 42 say so.
- Tests: 31 new pins in `tests/docs-pins.test.sh` (25 for the layout texts, 6 for the hook words), each proved red by a mutant that removes its text (the one "gone" pin by a mutant that puts the old sentence back).

## 0.25.14 - 2026-12-25

**A project adopts the work folder in one step, R5 of the work folder row** (no new key; the step never writes the team key)
- **Added: `scripts/work-init.sh`**, run in the project's main checkout. A dry run by default; `--apply` writes; `--refresh-old` also refreshes unedited old copies. It refuses a folder that is not a git main checkout, a work root that is a file, and a work root that holds files it did not make (no `.kit-work` marker). With `--apply` it makes `.work/` (trees/rows, trees/trains, trees/cloud, rows, seat, logs, archive) and the marker, the engine ignore (`.gdignore` for a Godot project; the team key `work_engine_ignore:` names more), the ignore line `/.work/` in `.git/info/exclude` and `.gitignore` (each line said), and the scripts `lib-work.sh`, `work-path.sh`, `work-trees-poll.sh`, `work-tree-remove.sh` (plus `lib-builder-worktree.sh`, `lib-kit-home.sh`, `live_session_cwds.py` when missing). It prints a read-only report of the tool configs ("from the tools' docs, not measured") and the key line `work_layout: enforced` for the owner. It never commits, never writes the key, never moves or removes anything. A second run says "nothing to change" and changes no byte. A failed write stops the run and says what was written.
- **Added: `scripts/kit-copy-hashes.sh` and `scripts/kit-copy-hashes.txt`**, the sha256 of every released copy of a script a project may hold. `--refresh-old` replaces a project's copy only when it is tracked, clean in git and equal to a listed release; any other differing copy is named (edited, or kit-known old and why it stayed) and the step says the key reads as off for that script. `release-check.sh` runs `kit-copy-hashes.sh --check` when it runs in the kit and fails when a copied script changed without a manifest line (the fix is named: `bash scripts/kit-copy-hashes.sh --generate`).
- **The manifest holds every release.** `kit-copy-hashes.sh --generate` reads every `v*` tag AND every release commit (the first commit that holds each `plugin.json` version; no tag is made or pushed), so releases 0.23.0 to 0.25.11 are in. New bytes are added as `unreleased` (`--add-current`) and get their version label when `--generate` runs at the release commit. `--check-history` fails when a release holds bytes the manifest lacks or a versioned line is not true (it skips without full history).
- **Fixed after the READ:** a `work_root` that holds `..`, or that resolves outside the project through a symlinked folder, is refused (exit 2, the value named, nothing written); the marker is written first so a half-failed first run does not make the second run refuse; a `.gitignore` that is a symlink is never written through (exit 1, named); a CRLF `.gitignore` gets no second line and a new line keeps its line ending.
- **Changed: the install lists** (`skills/kit-init/SKILL.md`, `scripts/bootstrap.sh`) copy `lib-work.sh`, `work-path.sh`, `work-trees-poll.sh` and `work-tree-remove.sh`; the kit-init skill offers `work-init.sh` as a step.
- **README text:** `git clean -fdx` removes row files; `-ffdx` removes trees; without the ignore line even `-fd` removes the row files.
- Tests: `tests/work-init.test.sh` (new): refusals, dry run, apply, idempotence, copies and refresh rules, the six `git clean` outcomes with real git, the project's own copies reading the key as on, the manifest pins.

## 0.25.13 - 2026-12-25

- **Fixed (test only): `tests/disk-sweep.test.sh` case r1 F2 no longer fails under load.** It bounded the whole sweep at 15 s while the sweep's own git work takes 5 s idle and 18+ s on a busy core, so a loaded machine failed it with nothing wrong in the sweep. The fake docker now logs `start`, `term` and `done`; the case asserts every started call was killed by the sweep's timeout, none ran to its end, no sleep is left behind, and the sweep still ends clean. No wall-clock number remains. Proven red by three mutants: the timeout removed, the timeout raised to 600 s, and `KIT_SWEEP_DOCKER_TIMEOUT` ignored (default 30). A fake `timeout` on PATH logs the limit each docker call gets, so the third needs no clock; the fake docker traps TERM first, and the limit check allows a TERM that lands before its `start` line.

## 0.25.12 - 2026-12-25

**The seat sees every landed work tree and removes it on purpose, R4 of the work folder row** (no new key; the retro change is under `work_layout: enforced`)
- **Added: `scripts/work-trees-poll.sh`** (read-only; works with or without the key). One line per linked tree whose tip is on origin's default branch and that still stands, nested or old: `path, row, branch, CLEAN|DIRTY|GONE, LIVE|LIVE?|-, what to do`. A removable tree carries its removal command. `EMPTY-NEW` marks a builder's brand-new tree (its tip is on main, but nobody has started): never offered. A count line ends the output.
- **Added: `scripts/work-tree-remove.sh [--dry-run] <tree>`** removes ONE tree through the same verdict as the poll (`worktree_removal_blocker`, then `worktree_remove_clean`; never `--force`). It refuses a path git does not list for the project, the main checkout, the tree it runs in, a detached tree, a tip not on the default branch, an EMPTY-NEW tree, a tracked change, an untracked file, an ignored file that is not a cache, a live session or process in it, a recent file and a locked tree; a refusal writes no log line.
- **Added: one removal log line** (`work-tree-removals.log` in the kit state home: UTC time, path, branch, tip sha, who = `seat-merge` or `work-tree-remove`). `seat-merge.sh` writes it too; its output is unchanged.
- **Changed (key on): `seat-merge.sh` names the row's other trees** (`other trees of this row still stand: ...`, never removed) and takes the empty row folder with the last tree. **`retro-worktrees.sh` removes nothing**: it names each tree for the seat with `landed|not landed, CLEAN|DIRTY`. Key off: both behave as before, byte for byte.
- **Fixed (new code only): `git reflog | grep -q` under `set -o pipefail`** read grep's early exit as "no commit", so a landed tree could read EMPTY-NEW; the empty-tree rule (moved from `retro-worktrees.sh` into `lib-builder-worktree.sh`, `bw_empty_fresh_reason`) reads the reflog into a variable first.
- **Changed: the live-session check attributes a folder to the deepest tree** (`bw_live_in`): a session in a tree nested inside the main checkout does not mark the checkout or a neighbor tree.
- **Fixed after the READ:** the poll and the command run every git read with `GIT_OPTIONAL_LOCKS=0` (the blocker's `git status` no longer rewrites a live session's index or takes its lock); the blocker compares against origin's default branch (`origin/HEAD`'s target, `origin/main` without one), so a repo on `develop` or `master` gets a true answer; the removal log has ONE place for `seat-merge.sh` and `work-tree-remove.sh` (`bw_removal_log_dir`: the runtime-dir override's parent, else the kit home); a session-helper failure is pinned to offer nothing and refuse.
- Tests: `tests/work-trees-poll.test.sh` (new), nested-tree pins in `tests/live-sessions.test.sh`, removal-log and key pins in `tests/seat-merge.test.sh`. The install lists (`bootstrap.sh`, kit-init) do not carry the new scripts yet: that is piece 5.

## 0.25.11 - 2026-12-25

**The makers and readers use the `.work/` layout, R3 of the work folder row** (follows the team key `work_layout: enforced`, default off; a project that does nothing sees no change, byte for byte)
- **Changed: `scripts/nightly-main.sh` makes its tree at `<work root>/trees/nightly` when the key is on.** The lock, the reports and `latest.txt` stay in the state home (`~/.orcastration-kit`), which every project on the machine shares. The old tree is not moved or removed: a project that turns the key on gets a new tree and the old one stays for the disk sweep. A copy of the script with no `lib-work.sh` beside it keeps today's tree, whatever the key says.
- **Changed: `brief.sh --evidence-dir` and `--verdict` use the project's row folder (`<work root>/rows/<row>/`) when the key is on.** Rule, in one line: with the key on, an `evidence dir:` that is missing or equals the kit default (after `~`, `$HOME` and `${HOME}` are expanded, spaces and backticks cut, trailing slashes dropped) counts as unset; any other value wins as today. `--verdict` looks in the new folder first, then in the old scratch folders, so a row in flight still finds its verdict; when both hold one, the new path wins. With the key off nothing changes.
- **Changed: the order text names the helper, not a typed path.** `falsify`, `audit-train`, `assemble-train` and `orient-read` carry the same two resolver lines: `WP=` finds `work-path.sh` (a project copy, then `$CLAUDE_PLUGIN_ROOT`, then the newest cached plugin copy by version, so it runs where the variable is unset; the path is never split, a config dir with a space works) and `KEYF=` points at the MAIN checkout's `ORCHESTRATION.md` (so the key is read the same from a subfolder or a linked tree). With the key on, the block stops with a named line and makes no tree when the helper is not found (`STOP: work-path.sh not found`) or makes no path, for example an older plugin copy without the kind (`STOP: work-path.sh made no tree path`); before, an empty path reached `git worktree add` and git aborted (exit 134). Key off or absent: the old text and paths, and no helper is needed. The refusal of `scripts/seat-merge.sh` in the shared checkout names the helper beside it by absolute path.
- **Added: `work-path.sh tree nightly`** (shell, Python twin and usage text) prints `<work root>/trees/nightly`. The path passes `worktree-guard.sh` and the `git worktree add` check of `discard-guard.py` with the key enforced (pinned).
- **Tests:** new `tests/work-makers.test.sh`; `tests/work-paths.test.sh` pins the new kind and the list of files that name the helper.

## 0.25.10 - 2026-12-25

**Kit main's two CI checks green again** (no key, no new setting)
- **Fixed: the `test` job no longer runs into its 30-minute limit.** The suite is now two parallel jobs: `test` runs `tests/run.sh` with `KIT_TEST_SKIP=no-real-tmux.test.sh`, and `test-no-real-tmux` runs only that file with `KIT_TEST_ONLY=no-real-tmux.test.sh`. Measured on the runner: that one file takes about 15 min of the 30; after the split the `test` job took 23.0 min (margin about 7 min) and `test-no-real-tmux` 15.3 min. `tests/run.sh` with neither variable runs every file as before; a name that matches no test file stops the run with exit 2 (never a green empty run). `tests/run-select.test.sh` pins all of it, and that the workflow's second job runs exactly what the first skips (the whole value of each selector is compared, and neither run.sh job may carry `if:` or `continue-on-error`). A selection that would run nothing also stops with exit 2: a name with a "/" or a glob character, a lone space, or ONLY and SKIP naming the same file; a leading `./` is the same file. The HUD suite runs in no CI job (the runner has no claude CLI), as before; the `test-no-real-tmux` job now prints the same `SKIP status-hud` line instead of skipping it silently. **Known cost, a candidate for its own change:** the dynamic half of `no-real-tmux.test.sh` runs every launcher suite a second time.
- **Test file checks added for the case drain (`tests/job-run.test.sh`, no script change):** a self-test with a stand-in that ignores `release-all` proves `drain` fails on a leak and names the pid (it uses a short deadline, `DRAIN_POLLS`); the pin against an old release-all-then-sleep teardown now finds a space before or after the semicolon, a line break and `&&`, with sample texts. **Not pinned:** a runner that lingers for less than the 30 s drain deadline after its command ends passes silently, because `drain` only waits for it.
- **Fixed: the `station` job's `eframe_is_built_with_the_system_clipboard` test needs every locked package** (`cargo metadata --offline`, also the ones only other platforms use). `station/scripts/gate.sh` now runs `cargo fetch --locked` before `cargo test`. Offline it prints one NOTE line and goes on: the next test may then fail for missing packages.
- **Fixed: `aside_name` in `station/scripts/deploy.sh` let a "/" or ".." in the build id from `VERSION.txt` into a file name.** An id outside letters, digits, dot, underscore and hyphen, or with "..", now reads as `unknown`.

## 0.25.9 - 2026-12-25

**The work-tree hooks know the `.work/` layout, R2 of the work folder row** (new optional team key `work_layout: enforced`, default off)
- **Changed: `hooks/worktree-guard.sh` lets a file in the work folder pass.** A file under `<work_root>/rows`, `seat`, `logs` or `archive` passes in the MAIN checkout when git ignores it (`git check-ignore`); before, all four were refused. The path is resolved first: a `..` component, a link that is the file itself, or a link anywhere in the part below the resolved folder ends the pass, so a path that leaves the four folders is refused. Anything else in the main checkout is refused as before, ignored files outside the work root included (`.env`, `build/`). The root comes from `scripts/lib-work.sh` (the shell twin; no Python start). With the key off this and the new refusal text are the only changes.
- **Changed: the refusal text** names `git worktree add "$(bash <kit>/scripts/work-path.sh --make tree row <row> <session>)" -b <branch>` instead of a typed `../<repo>-<session>` path (that path is the parent folder again), and points notes, verdicts, logs and drafts at the work folder. `<kit>` is the kit's own copy, found from the hook's location and printed as an absolute path, because a project holds no `scripts/work-path.sh` unless it copied one. The same in `discard-guard.py`'s text. The file name in the text is printed escaped (bytes outside 0x20 to 0x7E and a backslash as `\xNN`).
- **Added: team key `work_layout: enforced`** (default off; the `.kit-hooks` marker is needed). `worktree-guard.sh` then refuses anything NEW directly in the folder that holds the project (the parent of the main checkout): a new file, or a new top-level folder (`<parent>/newdir/x.txt`); a file inside a folder that already exists there is fine. `discard-guard.py` (it also needs `safety_guards: on`) refuses a `git worktree add` or `git worktree move` whose folder lies outside `<work_root>/trees`, resolved through links, and names the helper command. Both read the path through the one parser of `git worktree add` in `discard-guard.py` and the root through the helper (`hooks/lib/work_paths.py`: `work_root(cwd)` and `layout_enforced(cwd)` now take the folder to look from). Override: the prefix `ALLOW_WORK_LAYOUT=1` on a command, or `ALLOW_WORK_LAYOUT=1` in the hook's environment (the Write guard reads only the environment). `ALLOW_DISCARD=1` (prefix or environment) never turns the layout check off; the environment form used to skip the whole hook and now skips only the discard checks.
- **Changed: a refused name is printed escaped** by `scripts/work-path.sh` and `work_paths.py` (one line, no raw control or escape byte), the same text from both twins.
- **Known gap:** a file made by a Bash command (`touch`, a redirect) in the parent folder is not judged; only the Write tools are.
- **Known gap:** a linked tree of a repo with a SEPARATE git dir (a `.git` file that does not name `.../.git/worktrees/...`) is not judged for the parent-folder refusal from the tree's own cwd.
- **Known gap:** from a submodule the superproject's root counts as the parent folder.
- **Fixed: a tree whose `.git` file holds a RELATIVE gitdir** (git 2.48+ with `--relative-paths`) is resolved against the folder of the `.git` file, not the hook's working folder; a result that is not a usable main checkout falls back to git instead of passing. No process start is added. Nothing existing is moved or removed.
- **Changed: speed.** A Write that creates nothing new directly in a folder, or whose project has the key off, starts no process for the layout key (shell builtins read the key from the main checkout's file, found from the session cwd; a linked tree's `.git` file names the main checkout). Process starts per call match 0.25.7 for an edit or a new file in a tree and a new file outside any repo. `work_paths._git` has a 5 s timeout (a hanging git gives "no repository").
- **Check:** `tests/worktree-guard-work.test.sh` runs the REAL hooks on fake repos (both cwds, every path form above, the key off and on, a non-default `work_root:` and `KIT_WORK_ROOT` giving the same root in both hooks); `tests/work-paths.test.sh` now pins the two hooks as the only callers of the helper (scripts, hooks, skills, agents, templates, station, extras, plugins) and the escaped names.

## 0.25.8 - 2026-12-24

**`tests/job-run.test.sh` no longer fails now and then at case 16b** (test only; no key, no script change)
- **Fixed: a stand-in job a slow host admitted late outlived its case.** Each case ended with `touch release-all; sleep 0.5`; the next case's `clean_marks` deleted `release-all`, so a job admitted after the wait never ended and held the single slot (`JOB_SLOTS=1`) of the next case. 16b then timed out (2 or 3 of 92 on a loaded PC). `scripts/job-run.sh` was right.
- **Added: a `drain` helper** replaces all 17 of those teardowns. It polls (30 s deadline) until none of the file's stand-ins is alive; a real leak FAILS naming each pid, age and command. Case 16c delays one stand-in 1.5 s after admission and is red without the polling. A pin fails if a release-all plus fixed sleep teardown comes back.

## 0.25.7 - 2026-12-24

**Project work folder helper, R1 of the work folder row** (no key needed, no caller yet: a project that does nothing behaves as before)
- **Added: `scripts/lib-work.sh`, `scripts/work-path.sh`, `hooks/lib/work_paths.py`.** One rule for where a project keeps its own work under `<main checkout>/.work/` (`trees/rows/<row>/<session>[-kind]`, `trees/trains/<n>`, `trees/cloud/<row>-<kind>`, `trees/export`, `rows/<row>`, `seat/<ref>`, `logs[/<date>]`, `archive/<yyyy-mm>`). The root is the MAIN checkout from any tree or subfolder; the optional team key `work_root:` (or env `KIT_WORK_ROOT`) moves it. The command only prints; `--make` makes a folder (for a tree only the parent); `--find` reads a row or seat folder at its new path, else at the old scratch path. A name holds printable ASCII only (bytes 0x21 to 0x7E, judged on bytes, no locale): an empty name, `.`, `..`, a slash, a leading `-`, a space, a control character, any non-ASCII or invalid byte is refused (exit 64, one line, never a traceback); so is a path over 200 bytes, a `--find row <row> <file>` path included, and `--find row <row> ""`. The 200-byte cap on `--find` is judged on the NEW path with its file; an existing old scratch path is returned as it is. A failed `--make` prints the same one line from both twins: `work-path: cannot make <folder>`.
- **Check:** `tests/work-paths.test.sh` runs the shell command and the Python twin over one table and compares output and exit status; it also pins that a lookup creates nothing and that no script, hook, skill or template names the helper yet.
- **Planned, not built (R2, the hook):** `worktree-guard.sh` lets a file pass only when it lies under `work_root`/`rows`, `seat`, `logs` or `archive` AND git reports it ignored; "any git-ignored path passes" is refused as too wide (it would open `.env`, build output and every ignored file of the main checkout).

## 0.25.6 - 2026-12-24

**The recycle live-shell check no longer misses a live shell** (no key, no new setting)
- **Fixed: `launch_live_shells` (`scripts/lib-launch.sh`) could report a live shell as none,** so `recycle-sibling.sh` went past its refusal and `tests/recycle-safety.test.sh` failed now and then (S1, S2). The causes below are inferred and each was forced with a fake `ps`; no natural miss was captured. (1) The shell's identity was `ps -o lstart=`, which follows the wall clock and reads differently after a clock step: now `/proc/<pid>/stat` field 22 (`lstart` only without /proc). (2) An empty first look returned at once: now the wait and the second look always run, and a shell the first look missed counts if /proc says it is older than the gap. (3) A missing `ps` etime dropped the shell: with /proc it no longer does. (4) A shell the first look listed that the second look missed counts while /proc shows the same process (same start time) alive. (5) A `ps` that FAILS in either look fails closed: `recycle-sibling.sh` refuses (exit 3, "the process list could not be read") unless `--force`. Pinned by new cases S17 to S22.

## 0.25.5 - 2026-12-24

**Five skill and template lines from lessons triage delta 4** (C06, C02, C08, C17, C16; no key, no script)
- **Skill text (C06):** `verify-feature`, `agents/verifier.md`, `orient-read` and the brief template: every all/none/never/only/every/always names its count or its source; "not shown" is never written as "no"; a builder's count or cause is quoted as the builder's.
- **Skill text (C02):** `assemble-train`: the pre-landing probe is REQUIRED (it said optional); a test with recorded expected values is run again after a clean merge; a rider with its own new value is shown to fail beside its sibling rider.
- **Skill text (C08):** `falsify`: a changed guard replays the old and the new guard over the recorded real calls in both directions; each new refusal and miss is named.
- **Skill text (C17):** `orient-read`: a live-page row has a page pin as its GO; probe files go in a local commit on the reader's detached HEAD; mutants are handed over as texts.
- **Brief template (C16):** a "Data and size" section (raw data readers, open question cards, size the row again after the first count).
- **Check:** `tests/docs-pins.test.sh` pins each new line by its operative words (and the absence of "optional" on the probe).

## 0.25.4 - 2026-12-24

**One runner for long proofs and sims** (C14 + C34; optional team keys `job_slots`, `job_hold_files`, `job_admit_cmd`)
- **Added: `scripts/job-run.sh`**, the runner for any proof, sim or probe longer than a minute that is not a gate. Own job slots (`job_slots`, default 2, apart from the gate slots); the throttle's load and memory rule in `scripts/lib-load-check.sh` (pinned equal by parity cases); the hold list (`runtime/hold`, `KIT_JOB_HOLD_FILES` or `job_hold_files:`) read before EACH start; an optional `job_admit_cmd:` (non-zero queues the job); start order by ticket (a running job never blocks the next job of its row; a waiter stopped by Ctrl-Z is skipped; ROWS SHARE the slots: the row with the fewest jobs running goes first, a tie goes to the row whose last start is oldest, then to arrival); a time limit that counts RUNNING time only (a stopped group's clock pauses, a zombie is not a live member, a hung running job dies at its limit, exit 124; a job that stops itself is never ended and `--status` says "stopped, not by a pause"); a stop file (exit 130); the `capped-run.sh` process cap (exit 125); rows-and-rate progress after 20 s; results on the caller's machine. `--pause`, `--resume`, `--stop`, `--status` act on the host's jobs.
- **Added: `capped-run.sh` seam `KIT_CAPPED_PGID_FILE`** (inert unset): writes the command's group id; the variable is taken out of the command's environment, so a job that runs `capped-run.sh` itself never overwrites its runner's file. An admit command that cannot run (exit 124, 126, 127) admits the job with a note.
- **Skill text (C34):** `orchestrate` and `orient-read`: on a machine hold, stop your own running jobs first, then answer with the count; `falsify`, the brief template and LESSON 63 name the runner. Mutants: see the header of `tests/job-run.test.sh`.

## 0.25.3 - 2026-12-24

**Train priority slot, gate waits, a flaky test, and fork-safe probes** (no key, no new setting)
- **Added: a train merge takes the priority slot.** `skills/assemble-train` sets the train worktree on the priority list at the start (`bash scripts/gate-priority.sh set <train worktree>`) and drops it at the end, also on a stop or a red; `skills/orchestrate` names it at the train step. No new hold knob in `gate-throttle.sh`.
- **Added: a gate line names its wait.** `templates/briefs/_TEMPLATE.md` has a `Waits on: <a train | a slot | nothing>` line; the briefs README says why.
- **Fixed: a dead priority gate's monitor no longer deletes its successor's deploy-mode state** (`scripts/gate-throttle.sh`). The monitor exits when `active` names another owner; before, it restored (dropping the successor's confined list) and removed the successor's `active` file. The race is closed by ONE flock (`deploy-mode/.lock`, fd 7) held around `dm_enter`'s two writes, the monitor's re-check + restore + rm, and a starting gate's stale-state repair; a caller that waits 30 s (`KIT_DM_LOCK_WAIT`) on a stuck holder skips its repair or restore and retries on its next pass, and `dm_enter` waits without a limit with a note every 30 s listing the processes that have the lock file open (a read-only `/proc` fd scan, symlinked runtime dirs resolved; the holder is one of them; nothing is killed): no caller ever acts without the lock; inert test seams (`KIT_DM_PAUSE_ENTER`, `KIT_DM_PAUSE_MONITOR`, `KIT_DM_READY_FILE`) pause inside each window so a test proves it closed. The test `tests/gate-throttle-deploy.test.sh` flaked on it about 1 run in 3 on a loaded host; `reset()` now waits for the last case's processes and gives every case a fresh runtime dir.
- **Added: `scripts/capped-run.sh`**: run a command that may fork without end in its own process group (setsid) with a per-GROUP task cap (a systemd scope with `TasksMax` when it works, always a watchdog that kills the group past the cap, exit 125) and a timeout that kills the whole group (exit 124); leftovers are swept after the exit (scope mode also kills the named scope by cgroup, so a case that starts its own session is reaped; the watchdog cannot see such a process, and `--help`, the header and LESSON 62 say so). Not `ulimit -u`: that counts every process of the user and false-reds on a busy host. LESSON 62, a rule in `skills/falsify` and `agents/verifier.md`.
- **Fixed: the `orient-brief` READY table prints no fixed marks;** it says the project's `context_marks`, as the ctx guard reads them. Pinned in `tests/docs-pins.test.sh`.

## 0.25.2 - 2026-12-24

**Reader and evidence lessons from the Bloodlines sessions** (four clusters, C01 C03 C04 C07; no key, no new setting)
- **Added: a reader never sees a builder's results (C01).** `skills/orient-brief/brief.sh --read <ROW>` (now the injected call of `orient-read`) refuses a brief that holds a result line and prints one `CONTRACT REFUSED: <file> line N is a <kind> line` line instead of the file: the file, the line number and the kind (ruler, verdict, gate, precheck, tests), never the result itself. A result line starts a line, after optional spaces, markdown marks (`-` `+` `*` `>` `#` `|`), with `RULER`, `VERDICT:` (also `*Verdict*:`, and a numbered `1. VERDICT: PASS`; a numbered acceptance item such as `5. Gate green; ...` passes), `GATE GREEN` or `GATE RED` (optional check or cross mark, optional `PRECHECK `), `PRECHECK GREEN`, `RED` or `INCOMPLETE` (optional `gate-auto: `), `Tests N passed` or `failed`, `Test Files N passed` or `failed`, in any case. The colon form `Gate: GREEN` or `Gate: RED` is also an instruction in older briefs ("Gate: RED and mid-row, run ..."), so it refuses only when GREEN or RED ends the line or is followed by `(`, `[`, `at`, `full`, `on`, `scoped` or a hex sha. A backtick-led line (a quoted output spec) and a sentence that quotes "READ PASS DERIVED" or "PRECHECK GREEN" never refuse. The builder start (no flag) is unchanged.
- **Added: `brief.sh --check <ROW>`**, the seat's hand-off check before a sha goes to a reader: exit 0 clean, 1 a result line (`file:line` and kind printed, never the text), 2 no brief or a bad row. Named in the orchestrate READ hand-off check. The injected modes still always exit 0.
- **Convention:** the contract is `docs/orchestration/briefs/<ROW>.md`; the builder's gate lines and notes go in `<ROW>.evidence.md`, which no start prints. `templates/briefs/_TEMPLATE.md` and its README say so.
- **Added: look for a verdict before a READ (C03), under one path rule.** `brief.sh --evidence-dir <ROW>` prints where a verdict is written (the project's `evidence dir:` key in ORCHESTRATION.md, the kit default when absent; the row is filled in once) and `brief.sh --verdict <ROW> <sha>` looks for `verdict-<first 12 of sha>.md` under the same rule (dated parts globbed; a sha of 7 to 11 characters matches as a prefix; exit 0 path, 1 none naming the pattern and host, 2 usage). `orient-read` step 7 and the orchestrate hand-off check look with it (one found = no READ); `orient-read` step 8 writes every verdict there, not only to a message.
- **Added: a feature switch needs one test that reads the shipped value (C04).** A mutant row in `skills/falsify` and a check in `agents/verifier.md`.
- **Added: "not found" names its search (C07).** A verifier rule and lesson 61 in `docs/LESSONS.md`. `brief.sh` (NO BRIEF), `ctx-fill.py` (NOSESSION, no such transcript, no transcripts) and `pending-work.sh` (ref not found) now name the paths searched and the host.
- Tests: new `tests/reader-contract.test.sh`; new lines in `orient-brief`, `orient-read`, `ctx-fill`, `ctx-fill-line`, `pending-work` and `docs-pins`. Each rule has a mutant that goes red.

## 0.25.1 - 2026-12-23

**The disk sweep reads a project's own board and briefs** (two new keys; no key = no change; they take effect only where a project sets them)
- **Added: `sweep_keep_sources: <path>, <path>` in the team block.** Board files and brief folders in the repo, read from origin's default branch. A worktree is kept while an open board line, or a brief whose row is open on a board, names its branch, its folder name or its full path. Before, the sweep read only `docs/orchestration/AGENT_BOARD.md` and matched only an unmerged branch, so a project with its own board and per-row briefs lost worktrees that a parked row still used once they sat idle 14 days. Set, the key replaces the default board and also keeps merged and detached worktrees.
- **Whole words only.** A name must stand alone in the text (a space, slash, backtick or punctuation on both sides): `c9` is not found inside `abc9x`. A folder name of letters only (`tree`, `main`, `sim`) is also an English word, so it counts only with its parent folder in front (`work/tree`), as the branch, or as the full path. A name with a digit, hyphen or underscore keeps the plain match.
- **A brief counts only while its row is open.** The row id is the brief's file name; it must be on an open board line (not DONE, ON MAIN, MERGED, SHIPPED or a check mark). Old briefs are never deleted, so without this they would keep every worktree for ever.
- **A key that cannot be used keeps every worktree** and prints one line saying why: a path that is not on origin's default branch, a path with `..`, a leading `/` or a glob, an empty entry, or a list of brief folders with no board file.
- **Added: `sweep_idle_days: <3 to 365>`** (default 14): the idle age for unmerged, detached and dirty worktrees. A merged, clean worktree keeps its 2 days. A bad value is ignored with one line.
- **Added: a count line.** The run output, the report's head and the session-start message say `worktrees: N removed` (or `would be removed`).
- Template and README document both keys. Tests: `tests/disk-sweep.test.sh`, each new rule has a mutant that goes red.

## 0.25.0 - 2026-12-22

**Rebuildable cache folders per project** (one new key; no key = no change)
- **Added: `rebuildable_dirs: <folder>, <folder>` in the team block** (for example `.godot, .import`). `scripts/retro-worktrees.sh` and `scripts/disk-sweep.sh` count an ignored file under a listed folder as rebuildable output, like `node_modules`. Before, a tree holding any other ignored file was kept for ever, so a Godot project (always a `.godot/` import cache) never had a worktree removed and left dead trees behind.
- **What still keeps a tree:** tracked changes, untracked files, any OTHER ignored file, a commit `origin/main` lacks, a file changed in the last 30 minutes (the cache folder is not skipped by that check), a live process or session. In `disk-sweep.sh` a dirty tree's save leaves a listed cache folder out, as it does for `node_modules`.
- **A name is one folder:** letters, digits, `.`, `_`, `-`; no `/`, glob, space or `..`; never `.git`. A bad value (or a trailing or doubled comma) is ignored as a whole with ONE warning line on stderr, so nothing extra is rebuildable and the trees stay. A plain FILE of the listed name and a longer or suffixed name (`.godotx`, `my.godot`) do not match. A quoted path never matches.
- **Changed: `scripts/lib-builder-worktree.sh`** gains `bw_load_rebuildable_dirs <main checkout>` and `bw_main_tree`; `_bw_rebuildable` consults the loaded list, so `seat-merge.sh` (same blocker) honors the key too. The scripts load it once in their main shell, so a bad key warns once, not per tree.
- Template: `templates/ORCHESTRATION.md` documents the key and carries it commented in the team block.
- Tests: `tests/rebuildable-dirs.test.sh` (the reader, retro-worktrees, disk-sweep and the docs pins); a dropped key read and an inverted match each go red.

## 0.24.0 - 2026-12-22

**Context marks per project** (one new key; no key = no change)
- **Added: `context_marks: <report>/<handover>` in the team block** (for example `500k/600k`). It moves the 1M marks of that project: the context guard's report and hand-over lines and `scripts/ctx-fill.py` (its marks, verdicts and `--line` output) both read it, and the guard's warn mark sits 50K below the report mark. Digits with an optional `k` (`500k`, `500K`, `500000`) and a trailing comment are accepted. The 200K marks and the 60% / 75% scale of a window under 1M never move. No key keeps 350K / 400K for every project.
- **A malformed key never crashes a hook.** A value that is not two numbers, a report mark of 50K or less, a report mark at or above the handover mark, or a handover mark past the 1M window is ignored with ONE warning line (stderr, and appended to the guard's line when it speaks); the default marks stand.
- **New: `scripts/ctx_marks.py`**, the one reader of the key, loaded by both `hooks/ctx-guard.py` and `scripts/ctx-fill.py` so they cannot read it two ways. `bootstrap.sh` and `kit-init` install it with `ctx-fill.py`.
- **Changed: `ctx-fill.py --host <target>`** now changes into the project folder on the remote side first, so the remote run finds the project's team block. `--check` accepts a line carrying today's marks or the marks of the project it runs in (run it from that project's checkout).
- Template: `templates/ORCHESTRATION.md` documents the key and carries it commented in the team block.
- Tests: `tests/ctx-marks.test.sh` (the parser), plus cases in `ctx-guard`, `ctx-fill`, `ctx-fill-line` and `bootstrap`; each file has a mutant that goes red.

## 0.23.0 - 2026-12-18

Ported from the project the kit grew in (its changes since 0.22.0), made project-neutral, each behavior change test-first.

**Cleanup and sweeps**
- **Added: `scripts/branch-ledger.sh`.** Every branch on origin that is not on the default branch carries ONE state: `fix <owner>`, `merging <who>` or `parked <ref>` (a board row, a question; `BRANCH_LEDGER_PARK_CHECK` can check it), or it shows in `report` (no state, a fix round or merge older than 24 h, a parked ref that closed). A branch whose commits all reached main by cherry-pick or squash is "landed"; mutant, verdict, read, probe and wip branches are "tool" refs. `drop <branch> "<reason>"` is a dry run; `--apply` writes `refs/kit-keep/dropped/<branch>` and a log line first, leases the origin delete, removes worktrees only through the shared removal check and prints the undo command. The seat's poll runs `report`. Why: one project counted hundreds of unmerged branches nobody owned, each with a worktree on disk.
- **Added: disk-sweep rule 2b, test temp leftovers.** Folders a killed test run left in the temp folder and `/dev/shm`, by the project's own fixed prefixes (`KIT_SWEEP_TEST_TMP_PREFIXES` or `disk_sweep_test_tmp_prefixes:`), idle 24 h (never under 6), never a symlink, a file or a nested folder. No prefix set = nothing removed.
- **Changed: `retro-worktrees.sh` keeps an EMPTY worktree** (its branch has no commit of its own) for `RETRO_EMPTY_KEEP_HOURS` (default 24): it was made ahead for the next builder, and its tip on main made it read as merged.
- **Changed: worktree cleanup keeps a tree a live Claude session stands in** (new `scripts/live_session_cwds.py`; unreadable = kept). Every sweep and merge cleanup uses it.
- **Added: `scripts/mem-logger.sh`** (optional): one memory sample a minute for 14 days, with the Windows commit numbers on WSL; `--unit-command` prints the systemd user unit install. GETTING-STARTED documents it and an optional root cron line that drops the page cache on WSL.

**Hooks** (new ones only with `safety_guards: on`)
- **discard-guard** reads an untracked script a command runs and refuses a raw restore inside it; it follows `cd` and `git -C` to `$HOME`, `~` or a variable set earlier in the same command.
- **pkill-full-guard** also refuses a `kill` fed from `pgrep -f` or `ps | grep`.
- **git-guard** closes two bypasses of its existing refusals: `git add *`, `..`, `/`, `$PWD` count as add-all; `--autostash` and autostash config count as stash. No new refusal class (three candidates wait for an owner decision).
- **Every blocking hook writes one line per block** to `~/.orcastration-kit/hook-blocks.log` (`KIT_HOOK_BLOCK_LOG`).
- **New: `bash-rules-guard`** (a background run that writes before its gate call; an edit and its commit joined by `;`; a status read after `<tool> | tail`), **`ask-seat-only`** (only the seat opens a question dialog; sibling-shell also starts non-seat sessions without it), **`write-rules-guard`** (the `log:` file is append-only; a haiku session does not write the log, the board or the status doc), **`launch-load-guard`** (a `recycle-sibling.sh --here/--host` naming the busier machine needs `WHERE_REASON`; a machine under its memory floor is refused).

**Launch**
- **Changed: on WSL with tmux installed the team opens in a detached tmux session** (`tmux attach -t <repo>`), not Windows Terminal tabs: a session in a tmux pane is recycled in place. `terminal: wsl-wt` keeps tabs. kit-init recommends installing tmux on WSL and offers the one-word start (`tmux-session.sh --install-command`).
- **Changed: `where-to-run.sh` decides on the CPU busy share** (percent of total compute, from `/proc/stat`), not the load average; an older second machine falls back to the load rule. ssh calls set keepalive, so a dead link ends in about 15 s.
- **Changed: `ctx-fill.py` with no uuid measures the caller's own session** (from the session registry), also after the session started over in the same terminal.
- **Added: `recycle-sibling.sh` refuses an `orient-brief`/`orient-read` launch whose brief is not on origin** (exit 3; `RECYCLE_BRIEF_REASON` overrides).

**Gate, merge, nightly**
- **nightly-main:** last night's reds run first; a red that repeats says `REPEAT`; a check that did not run is a `NOT RUN` line and counts as red; TERM/INT/HUP writes a `STOPPED` report (exit 2); `NIGHTLY_BUDGET_S`; a run killed with no report gets `DIED` at the next start; the run lock is no longer inherited by checks.
- **bottleneck-watch** judges the nightly report in fast path mode: none and no schedule, older than `BUDGET_NIGHTLY_H`, or red with no board row naming it.
- **seat-merge:** new `generated: path | command` key: a conflict only on listed generated paths takes main's copy, regenerates and commits on top; any other conflict is still refused.

**Skills:** falsify restores a mutant from saved bytes (the old `git checkout --` step was refused by the kit's own discard guard) and adds runner rules; orchestrate names the launch check, detached long jobs, the pushed-sha check before a READ and "an answer is applied only by a row"; orient-read checks the branch on origin.

## 0.22.0 — 2026-12-05

**Merged from contributors** (merge button, authorship kept; all by @MilesBrown34): the lean board (PR 17: closed rows move to the archive at seat start and the banner is capped), the audit-train skill's regen check (PR 20), the falsify skill's checklist of rules and break designs (PR 19), the **secrets guard** (PR 21: a project lists key files under `never_read:` and sessions can no longer read, search or name them), skill and agent checks plus a skill-usage counter (PR 22), the gate log that cannot claim a pass for a tree it did not test (PR 23), the hook time test (PR 24), the status HUD that keeps updating after a session deletes its own worktree (PR 25) and a restart on the same row that no longer resumes from a stale brief (PR 26).

- **Fixed: a new project no longer starts with the secrets guard switched on.** The shipped `templates/ORCHESTRATION.md` listed three placeholder paths under `never_read:`, so every `kit-init` project got the guard with junk entries. They are comments now; the guard stays off until you uncomment real ones. A test runs the shipped template through the guard.
- **Fixed: secrets guard.** A search of a folder is no longer refused because of a listed file that git ignores (an in-repo `.env` refused every search of the checkout); a relative entry no longer matches any command that holds the word; a listed `secrets/` no longer refuses `secretsfile`. The template now says to list credential FILES (not `~/.claude/` or `~/.ssh/` as folders) and that the human runs any ssh step.
- **Fixed: `--log` in `gate-throttle.sh`.** A log file inside the repo that git does not ignore made every such run VOID; the log is never counted now. A run is VOID only when HEAD changed or a tracked file changed; a new untracked file is a WARNING line.
- **Fixed: status HUD.** The optional quiet status command runs in the session's directory again (as the on and off commands do); the home-directory change had moved it.
- **Fixed: falsify skill** says one thing about where a mutant runs: in the tree it mutated, restored byte-clean.
- **Added: a recycle no longer eats text you typed.** `recycle-sibling.sh` reads the old session's tmux input box first and REFUSES (exit 74, nothing killed or launched) while text is typed and not sent, showing the first 80 characters. `--discard-input` recycles anyway. It reads twice (before anything is touched and right before the hand-off); a box it cannot read (no tmux pane, a dialog on screen) warns and goes on, so a hung session can still be recycled. New `scripts/input_box.py`; tests in `tests/recycle-input-box.test.sh`.
- **Added: `recycle-after-write-guard` hook** (with `safety_guards: on`): one Bash command that writes a file (a redirect, `tee`, `cp`, `sed -i`, `git add`, `commit`, `push` ...) and then calls `recycle-sibling.sh` is refused, because the recycle ends a session and a failed write would be lost with nobody left to read the error. Run the write as its own command, read its result, then recycle.
- **Added: `clock-time-guard` Stop hook** (with `safety_guards: on`): a seat reply that states a clock time (14:32, 3:15 pm) with no `date` run in the same turn, and a time that is not in the turn's own input, is blocked. The seat's name is `seat:` in the team block (or `CLOCK_GUARD_SEAT`).
- **Added: `/orcastration-kit:orient-read <ROW>`**, the start for a reader session: the row's brief and the banner arrive loaded, then a `READY-READ` line with an independence disclosure; contract only, never edits.
- **Fixed (review round):** `templates/ORCHESTRATION.md` calls `clock-time-guard` the seventh guard, not the sixth. The README, GETTING-STARTED and the input-box script header agree on one tested Claude Code version (2.1.322). The README and GETTING-STARTED say that `clock-time-guard` and the input-box check need Linux or WSL and do nothing on macOS. A self-recycle's second input-box refusal (exit 74) reaches only the detach log; the script header and the README row say so. `tests/secrets-guard.test.sh` gains two cases that only the text check refuses (it was never the only refusal before); the new test fixtures use neutral names.
- **Docs:** README rows for `skill-usage.py`, `orient-read`, the new hooks and the input-box guard.
- **Not in this release:** PR 18 (more git guard refusals) waits for a policy choice by the owner.

## 0.21.0 — 2026-12-03

- **Two machines, and no session cap.** New `scripts/where-to-run.sh` (worker `scripts/where_to_run.py`): the next session or job goes to the machine with the lower CPU load a core (the 1-minute load average minus tasks in D state, plus launches noted in the last 2 minutes, divided by the cores); an exact tie stays on this machine. A machine with less available memory than the larger of 15% of its memory and 3072 MB takes nothing new, and nothing overrides that floor. The second machine is one ssh target (`second_host` in the team block, or `KIT_SECOND_HOST`); it is read with one ssh call a minute at most, and a machine that does not answer never blocks a launch (a WARNING line, the launch stays here). Verbs: `<kind>`, `<kind> --on <here|second>`, `note`, `--status`, `--probe`, `--second-host`, `--second-repo`, `--set-second <target>`, `--check-second`. Every number is an env value (`WTR_N_*`).
- **`recycle-sibling.sh --host <ssh target>` and `--here`.** `--host` runs the whole recycle on the second machine (its own tmux, its own claude); `--here` keeps it on this one. With neither flag a name that does not run yet is placed by `where-to-run.sh`. The memory floor refuses a new session with exit 73. A session that already runs is recycled where it is: it adds no session, so it is never moved and never refused. That holds on both machines: before it places a name that does not run here, the script asks the second machine (`where-to-run.sh --runs-on-second <Name>`, one ssh call) and runs the recycle there when the name runs there; `--here` for such a name is refused (exit 73), and a second machine that does not answer gets one line that a double is possible. A `where-to-run.sh` that gives no verdict never blocks a launch.
- **Changed: `max_sessions` is no longer a cap.** The key is still read without error; a launch that adds a session prints one line that load and memory decide now. The overlay template carries `second_host: <ssh-target>` in its place.
- **`kit-init` walks you through it** (new step 11): an additional server, additional accounts, both or neither; for a server, its operating system; then the easiest connection for that answer with the exact steps. Linux with ssh and tmux works end to end. Windows joins through WSL. A Mac as the second machine is not supported yet. `where-to-run.sh --check-second` is the after-check: it names every missing step in plain words (a machine it cannot reach, apart from a missing ssh key; python3, tmux, Claude Code, the clone, the kit's scripts, and kit scripts there that are older than 0.21.0). The Linux steps start with the ssh server on the second machine (`openssh-server`, `systemctl enable --now ssh`); the Windows steps name the two ways past WSL's default NAT (mirrored networking, or a port forward plus a firewall rule).
- **Limits of this release:** both machines must be Linux or WSL (the reading comes from `/proc`); on another system the script says so in one line (exit 69) and every session starts on this machine, as before. Checks (gates) still run on the machine that starts them; `start-team.sh` still opens the first team on this machine. No hook judges a launch that names its machine yet.
- **Tests:** new `tests/where-to-run.test.sh` (a fake `/proc` and a stand-in ssh: the pick, the floor, the cache, `--on`, notes, the team block, `--set-second`, `--check-second`, a system with no `/proc`) and `tests/recycle-host.test.sh` (the flags, the hop, placement, the floor refusal, a running session, a broken placement script). `tests/session-cap.test.sh` now pins that `max_sessions` limits nothing. The test harness points every other recycle test at no placement script, so no test reads this host's own load.

## 0.20.0 — 2026-12-03

- **The Orcastration Station installs without Rust.** New `.github/workflows/station-release.yml`: on a version tag (`v*`) it builds `observatory.exe` (Windows x86_64, MinGW cross-build, the same pinned Rust as CI) and the bridge (Linux x86_64), writes `VERSION.txt` and `SHA256SUMS`, and attaches the four files to the GitHub release. The tag must equal the kit version in `plugin.json`, or the build stops. Only the publish job holds a write token, and it runs no third-party build code. A manual run (`workflow_dispatch`) builds and keeps the files as a workflow artifact, with no release.
- **`station/scripts/install-prebuilt.sh`:** downloads those files for the kit's own version (`--version`, or `--from DIR|https://URL` for a mirror), checks both programs against `SHA256SUMS` **before** installing anything, then installs them the way `deploy.sh` does (copy to `.new`, prove by sha256, rename; a failure leaves the old copy) and makes the desktop shortcut. No Rust, cargo or MinGW. Linux x86_64 only for the bridge; other platforms build from source.
- **Trust: the install checks who built the files, not only that they arrived whole.** `SHA256SUMS` comes from the same release as the programs, so it cannot show a tampered release. The release build now signs a build provenance attestation for both programs (`actions/attest-build-provenance`, the build job only), and the installer runs `gh attestation verify <file> --repo Artekka/orcastration-kit` for each and refuses to install if it fails. With no `gh` it installs on the checksums alone and prints one `WARNING` line. The check accepts only this kit's `station-release.yml` workflow and, when the version is known, the release's own tag (and only tag builds sign). A failed verify prints gh's own words, then a hint (not logged in, or gh too old). The installer also refuses outside WSL, and runs the downloaded bridge once (`--help`) before installing anything, so a bridge that cannot start here stops the install with nothing touched. The release build runs on ubuntu-22.04, restores no cache, and never overwrites a release that already holds files.
- **Both installers ask for the install folder.** `deploy.sh` and `install-prebuilt.sh` take `--install-root`, then `OBSERVATORY_INSTALL_ROOT`, then `install_root=` in the deploy config, and now ASK in a terminal instead of refusing. There is still no default and no suggested drive; with no terminal they refuse as before. Shared helper: `station/scripts/lib-install.sh`.
- **kit-init asks the folder too** (step 10, after a Station answer, never suggesting a drive) and `station-interface.sh station --install-root DIR` prints the two install commands, prebuilt (the default) and build from source, with that folder filled in.
- **Docs:** the README and `station/README.md` no longer say prebuilt binaries "arrive in 0.17.0"; the install section names both equal options and the platform limit. Examples use `/mnt/<drive>/...`, not a drive letter.
- **Tests:** new `tests/station-prebuilt.test.sh` (32 checks: verify-before-install, tampered files, missing sums line, the prompt, relative or empty answers, dry run, https only, platform refusal, workflow and installer file names agree, one write token); `station-interface.test.sh` and `station-scripts.test.sh` extended.

## 0.19.0 — 2026-12-03

**Upgrade note:** a project scheduled with an older kit must run `bash scripts/nightly-schedule.sh install --apply` once more to get the never-fires warning.

- **Changed: the kit now runs in fast path mode by default, and sets you up with a nightly full run.** Before: every merge ran
  every configured check. Now a check whose name ends in ` [slow]` is skipped before a merge (with a warning), and the nightly
  full run runs it on main instead; a check that runs and is RED still refuses. **A config with no `[slow]` mark skips
  nothing**, so an upgrade changes no merge until you mark a check. Strict mode (everything before every merge): `bash scripts/fast-path.sh off`.
  The trade is speed now against a morning-after answer for the slow suite; the kit says "no nightly full run is scheduled" at
  every merge until you run `bash scripts/nightly-schedule.sh install --apply`. In the project that grew this, one night showed a
  fix built and checked in 35 minutes (before, every change waited at least 2 hours on checks), a release that went out without
  waiting for the 84-minute full check, and a green first nightly full run whose browser half found 3 stale checks of 74 and no
  product bug; that is one night of data, not a measurement of your project.
- **Added:** `scripts/fast-path.sh` (the toggle: `on`, `off`, `status`), `scripts/lib-fast-path.sh`, `scripts/nightly-main.sh`
  (the nightly full run and its report), `scripts/nightly-schedule.sh` (the cron entry: `install`, `status`, `remove`),
  `scripts/release-check.sh` (a `release:` block: `test_cmd`, `fast_cmd`, `full_cmd`; fast by default, `--full` or the strict mode
  for the full check), `scripts/gate-priority.sh` (`show`, `set`, `drop`, `match` for the throttle's priority list).
- **Added:** `scripts/worktree-discard.sh` (+ `lib-worktree-save.sh`): a safe, reversible discard of a session's own worktree. It saves
  (working edits, staged edits, untracked files, each read back) before it discards, refuses the main checkout, a tree another
  process is in, a git operation in progress, and a file changed in the last 30 minutes unless you pass `--mine`, and prints the undo command last.
- **Nightly report safety:** a night that cannot run (fetch failed, dirty tree, a run already going, no checks) writes a `FAULT` report
  to `latest.txt`, so an old GREEN never stands in for it; every merge adds one line when the newest nightly report is older than
  36 hours or is not GREEN (`nightly-schedule.sh latest` shows it). `nightly-schedule.sh` matches its cron tag as the exact end of a
  line (a project path that is a prefix of another's no longer collides), refuses to write when `crontab -l` fails for any reason
  but "no crontab" (a stderr warning on a good read is no longer taken for a crontab line), refuses a project path with `%`, and handles a
  path with a backslash. `install` stamps the schedule time, so a merge also warns when a schedule is over 36 h old and no report exists. A toggle path that is a dangling symlink reads INVALID (strict).
- **Changed:** `gate-throttle.sh` reads priority lines of the form `<path><TAB><epoch>` and ignores a line older than 2 hours
  (`GATE_PRIO_TTL_S`), with one stderr note; a bare `<path>` line still works and takes the file's age.
- **Upgrading a project that already has copies of the scripts:** kit-init never overwrites. Re-run kit-init to get the new
  scripts, and replace your project's `scripts/seat-merge.sh` and `scripts/gate-throttle.sh` with the kit's if you have not edited
  them (`diff` them first), or the `[slow]` mark has no effect there.

## 0.18.0 — 2026-11-25

- **Added: the kit now removes idle merged worktrees and old build output by itself, dry run first; turn it off with `bash <kit>/scripts/disk-sweep.sh --off`.**
  Once a day, when a session starts in a kit project, a background sweep at low priority frees disk space. Its first run on
  your machine is a dry run that removes nothing: the next session start shows you its report. From the second run it removes:
  worktrees merged 2 days ago and untouched since; unmerged worktrees untouched for 14 days whose branch origin already has
  (the branch stays); node_modules folders copied by npm or yarn in idle worktrees (pnpm's shared files are left alone); saved
  build output (an `index.html` beside an `assets` folder, whatever the folder is called); old headless-browser folders in the
  temp folder; Docker build cache over its cap. A worktree with unsaved work, untouched for 14 days, is first saved (a patch
  plus a tar of its new files, read back) and then removed; anything it cannot save is listed in the report instead. It never
  forces a removal, never deletes a branch, and never touches a Docker image or volume. Every run writes a report under
  `~/.orcastration-kit/disk-sweep/`. Run it yourself any time: `bash <kit>/scripts/disk-sweep.sh` (a dry run; `--apply` removes).
  Details: README "Disk sweep".
- **Changed: `gate-disk-guard.sh`** also starts the background sweep when free space is under 50 GB. Its 20 GB gate refusal is
  unchanged.

## 0.17.0 — 2026-11-25

- **Changed: the plugin id is `orcastration-kit`** (was `orchestration-kit`), spelled like the product, the repo and the logo:
  the install command, the `enabledPlugins` key, the `/orcastration-kit:<skill>` prefix, the launch prompts and the
  scripts' state folder `~/.orcastration-kit/`. The 0.16.3 README note about two spellings is gone.
- **Added: a `renames` map in the marketplace** (`orchestration-kit` → `orcastration-kit`): Claude Code moves an existing install
  to the new id and migrates the `enabledPlugins` key in your user settings; project and local settings may need the manual
  step below. Append-only history; `claude plugin validate .` checks it.
- **Added: `scripts/lib-kit-home.sh`**, the one rule for the state folder (ctx-guard.py carries it in python): when only
  `~/.orchestration-kit/` exists, `~/.orcastration-kit` becomes a link to it in one step and one line says so, so tabs started on
  0.16 keep their recycle hand-offs; both folders = the new one plus one warning; env overrides still win.
- **Changed: `kit-init` and `bootstrap.sh`** recognize a CLAUDE.md section carrying the 0.16 marker and write the new one;
  kit-init names both 0.16 markers, the opening and the closing one.
- **Fixed: a dangling `~/.orcastration-kit` link** (its target moved or deleted) is healed by the scripts and the context guard:
  the link is removed, the 0.16 folder is made again if it is gone, and the new name links to it, with one line (never a
  second real folder: an old 0.16 copy of a script re-creates the 0.16 folder, and two folders would be two throttle slot sets).
  Anything else there that is not a folder (a file, a link to a file) is left alone, and every script that keeps state
  (gate-throttle, quiet-mode, seat-merge, the launch libraries, sibling-shell, the context guard) stops with a non-zero exit.
  Before, `quiet-mode.sh on` printed a mkdir error and exited 0 with quiet mode still off. `recycle-sibling.sh` and
  `start-team.sh` check the state folder first (a dry run too, with no change on disk), so a broken one opens no tab.
  Known limit: two scripts healing the same link at the same instant can remove each other's fresh link once; the next
  call links it again and no file is lost.
- **Changed: a fresh install makes ~/.orcastration-kit and links the 0.16 name to it**, and every call makes that link
  again when it is missing (a failed link only warns), because a project's 0.16 copy of gate-throttle.sh, quiet-mode.sh or
  seat-merge.sh would otherwise make a second real folder: a second set of throttle slots. A 0.16 path that is a file or a
  broken link stops every script (no change on disk). With two real folders, gate-throttle warns on every start and names
  the fix; the new folder is used. The rule: one folder unless the 0.16 name's link is deleted while a 0.16 copy runs first, or HOME cannot hold links; kit-init's refresh closes it.
- **Added: `scripts/kit-refresh.sh`**, which kit-init runs to list and replace a project's script copies made on 0.16 (the
  launch scripts and the three that write to the state folder). It replaces a copy only when its content is a kit 0.16
  version (never a project-edited copy), it is a regular file inside the project (never through a symlink), and the
  project's git tracks it with no uncommitted change, so `git diff` shows the refresh and `git checkout` undoes it. The
  rest are listed with the reason and the manual step. Libraries it creates are new untracked files (delete to undo).
  The project is the folder it runs from, and `scripts/` must be a real folder there (not a link), else nothing changes.
  The content check is byte-exact (no git filters, so a CRLF copy is left); a hard-linked or read-only copy is left; git
  variables and CDPATH from the caller's shell are ignored; a dangling link at a library name is left; every write goes to a temp file in
  `scripts/` and is moved onto the name, and a failed write is left with its reason. Written limits:
  - kit-refresh limit: a bind mount at or above scripts/ is not seen (it compares paths only).
  - kit-refresh limit: do not edit scripts/ while it runs; an edit made between its check and its write is lost, and a folder or link put at a name between its check and its move is LEFT (a folder, or a link to one) or replaced (any other link).
  - kit-refresh limit: on a case-folding file system (macOS, Windows) it knows only the exact file names; rename a copy whose name differs in case first.
  - kit-refresh limit: a read-only copy in a writable scripts/ is LEFT by the shell's `-w` test, which root always passes.
- **Fixed: the docs check's sweep for the 0.16 id** allows it only in the named places (history, the upgrade sections, the
  renames map, the recorded Station fixture, kit-init's upgrade lines, the state-folder code). A line that merely mentions
  "0.16" no longer passes.

### Upgrading from 0.16

```bash
claude plugin marketplace update artekka-kits
/plugin install orcastration-kit@artekka-kits      # once, in a session (or: claude plugin install orcastration-kit@artekka-kits --scope project)
```

Restart the sessions; use `/orcastration-kit:<skill>` from then on. A project or local settings file that still names the
old id, or a Claude Code too old for `renames`:
`claude plugin uninstall orchestration-kit --scope project`, then the install above, and change the `enabledPlugins` key
`"orchestration-kit@artekka-kits"` to `"orcastration-kit@artekka-kits"` in `.claude/settings.json` and `.claude/settings.local.json`.
Then run `/orcastration-kit:kit-init` once in each project adopted on 0.16: it offers to refresh the copied launch scripts,
whose default prompt still carries the old prefix.

## 0.16.3 — 2026-11-25

- **Changed: the README title reads "Orcastration Kit"**, as the repo and the logo do. The plugin id stays `orchestration-kit` (install command, slash-command prefix, runtime folder); a note under the title says so.
- **Added: the README banner** (`assets/orcastration-kit-banner.jpg`).

## 0.16.2 — 2026-11-25

- **Added: the Orcastration Kit logo** (`assets/orcastration-kit-logo.png`), shown at the top of the README. No script, skill or hook changed.

## 0.16.1 — 2026-11-24

The merge script and the throttle take the fixes their source project made after the first port.

- **Fixed: `seat-merge.sh` refuses committed conflict markers**, listed with file and line, before the format check (new `lib-conflict-markers.sh`). A `=======` line counts only between `<<<<<<<` and `>>>>>>>`; markdown is scanned; path prefixes can be exempted with `marker_exempt:` lines in the `seat_merge:` block, read before the merge so a branch cannot exempt itself.
- **Fixed: TERM, INT and HUP end a `seat-merge.sh` run at once** (exit 143, 130, 129) and stop the running install or check. The install and every check now run as a background job the script waits on, with the traps on only across it, so a signal is no longer held until a foreground child ends.
- **Fixed: a refused `seat-merge.sh` run keeps its check log** (`SEAT_MERGE_LOG_DIR`, default under the runtime dir); the path and the last failure lines go to stderr. A green run keeps nothing.
- **Fixed: every origin fetch and push in `seat-merge.sh` retries a transient connection or auth denial** (new `lib-git-retry.sh`, `GIT_NET_TRIES`, `GIT_NET_BACKOFF_S`), and never retries a rejection by the remote, so a lost race still takes the redo path.
- **Fixed: `seat-merge.sh` needs HEAD on origin/main at the start.** A re-run after a red now refuses with the printed reset instead of reading config from the refused branch's tree; a local commit in the merge worktree is refused too.
- **Fixed: a lock held by a killed merge's child is named, not mistaken for another merge.** The refusal names the orphan pid and the `kill` command that frees it; a live `seat-merge.sh` holder still gets the old message.
- **Fixed: stage times come from the monotonic clock** (new `lib-mono-clock.sh`), so a clock that steps back prints 0, never a negative span. The merge prints `checks took Ns`.
- **Added: after a pushed merge the main checkout is fast-forwarded** (`sync-main-checkout.sh`); a failure there never fails the merge.
- **Fixed: removing a merged builder worktree (`seat-merge.sh`, `retro-worktrees.sh`)** treats an untracked `node_modules` symlink as rebuildable and unlinks it (never its target) before `git worktree remove`; python bytecode counts as rebuildable output; a cone sparse worktree no longer keeps itself forever because of its hidden files outside the set (a present file there, or any other skip-worktree or assume-unchanged tag, still keeps it).
- **Fixed: `gate-throttle.sh` installs its signal traps before it takes its ticket**, so a TERM while joining the line exits 143 and leaves no ticket and no half-made ticket (test seam `KIT_THROTTLE_TICKET_GAP`).
- **Fixed: a priority-list line ending in `/` also matches the tree itself**, not only the folders inside it. The old rule was pinned by a test; that pin now says the opposite.
- **Fixed: deploy mode sizes the confined share from the kernel's online CPU list**, not the caller's `nproc`, which follows the caller's CPU mask and `OMP_NUM_THREADS` (a release gate under `taskset -c 0-7` confined the others to 2 of 28 CPUs; with `OMP_NUM_THREADS=2` it confined nothing). A missing or malformed list falls back to `nproc --all` with one stderr line (`KIT_CPU_ONLINE_FILE` is the test seam).
- **Not ported, on purpose:** the typecheck-after-merge stage (the `check:` lines of the `seat_merge:` block already run any command on the merged tree, for example a `typecheck | *.ts | <command>` line); the docs-push yield and guard-round waits, the hosted-page date bump, the old-host scan, the generated-bundle conflict resolver, the remote guard stage and the vitest pool settings of the merge script; the sim and pages pools, the process sandbox and the one-command gate entry of the throttle; the lane marker, launch log and remote-host notes of `recycle-sibling.sh` (the launch timeout kill and the model guard are already in 0.15.0); every `pending-work.sh` change (they read one project's board and hub shapes); detached-worktree removal and the masters-sparse set of the worktree check (they need the disk sweep, which the kit does not have yet).

## 0.16.0 — 2026-11-24

The Orcastration Station joins the kit: a desktop window for watching, and typing to, several teams at once. It is optional, and the CLI stays the default. The window is the work of an outside author (a pull request), adapted here under the name Orcastration Station.

- **Added: `station/`** (moved with `git mv` from the pull request's `extras/observatory/`, so history stays): two Rust programs (`observatory.exe`, a Windows window; `observatory-bridge`, a WSL bridge that reads Claude Code's session logs and can type into a tmux pane), their scripts and the product brief. Credit line: "Orcastration Station, adapted from Omar's Observatory".
- **Added: the README section "Orcastration Station"**: what it is, the two programs, requirements, build-from-source install (prebuilt binaries are stated as arriving in 0.17.0), config, the typing safety rules and every known limit in full. The rustup step says it is a `curl | sh` install and links the manual one.
- **Added: the interface question in `kit-init`** (a new step after the HUD): CLI (the default, writes nothing) or the Station. The answer is the `interface: cli | station` line in the team block of `ORCHESTRATION.md`, set by `scripts/station-interface.sh`, which runs from the plugin and prints the install paths for the Station without running anything.
- **Added: a `station` job in `.github/workflows/test.yml`**: the Station's own gate (privacy checks, fmt, clippy, every test, the Windows cross-check) on ubuntu-latest, plus a pinned `cargo audit` of the locked crates. Pinned action shas, a read-only token, no secrets, cached cargo. This is where Rust is built for the kit.
- **Changed: the Station's scripts judge only `station/`**: `deploy.sh` no longer refuses over a dirty or unpushed file elsewhere in the kit, and a `station/` folder identical to `origin/main`'s counts as landed. The cargo target dir is named `station-<tree>-<hash>`. Shell messages and the desktop shortcut say Orcastration Station.
- **Fixed: the desktop shortcut command** doubles a single quote in a path (PowerShell single-quoted strings), so a path such as `O'Brien` can no longer end the string and run the rest as code.
- **Fixed: two safety holes in the Station found by the pull-request review** (Rust, proven only by the CI job): a chat link opens only `http://` and `https://` addresses (a file path, a network share or another scheme is refused and shown struck through); a send types only when the registry status is `idle`, `busy` or `shell` AND Claude Code's idle input box is on screen, checked right before the paste and right before the Enter (the old rule refused only on `waiting`, and let an unknown status through). The README safety rules and known limits say what is still not covered.
- **Added: tests** `tests/station-scripts.test.sh` (deploy scoping, target dir, shortcut quoting; dry runs and stand-ins, no cargo) and `tests/station-interface.test.sh` (a CLI answer changes nothing; a Station answer runs nothing).
- Not in this release: prebuilt binaries and their release workflow, a native Linux window and installer, renaming the crates, binaries, config folders and `OBSERVATORY_*` variables (0.17.0).

## 0.15.0 — 2026-11-24

Recycling and launching check the model first, and a recycle signals only the process it named.

- **Added: `scripts/lib-model-tag.sh`**, the one model guard every launcher shares (`lib-launch.sh`, so `start-team.sh` and `recycle-sibling.sh`, and `sibling-shell.sh`). Shape first (lowercase letters, digits, `.`, `-`, optional `[1m]`); a family name plus a version without the `claude-` prefix (`opus-5-5`) is refused with the valid forms named; the bare aliases (`opus`, `sonnet`, `haiku`, `fable`, with or without `[1m]`) skip the CLI; any other full id is asked of the CLI once (`MODEL_PREFLIGHT=0` skips it) and a PASS is cached per model, CLI version and account under `$KIT_RUNTIME_DIR/model-preflight`. Only a definitive "unknown model" answer refuses (exit 64); a timeout, a login problem or garbled output launches with one warning, so an offline host can still recycle. The check runs before anything is signalled, in `recycle-sibling.sh` and `start-team.sh` (a dry run skips the CLI call) and again in `sibling-shell.sh` on every hand-off, against the account that launch will use.
- **Changed: a recycle SIGTERMs only the pid it resolved, and only while that pid is still the session.** Each pid's command line is re-read right before the signal; a pid that is gone, or was reused by another program, is skipped with one line. The by-hand instructions print `kill -TERM <pid>` and how to find the pid, never a pattern kill.
- **Changed: `--force-children`** is accepted as another name for `--force` (recycle although the old session still has live shells); the refusal without it, and its exit code 3, are unchanged.
- **Fixed (from the 0.15.0 READ): the model check and the account.** An explicit empty account argument now means the default account (the CLI runs with `CLAUDE_CONFIG_DIR` unset and the cache key says "default"); the caller's own variable is used only when no argument is given at all, so a hand-off from a second-account wrapper to the default account is checked against the right account. A single-account user now sees no account text at all (the "default account" line is gone from the launch output and the dry run). Tests added for the start-team check, for both signal call sites (a `ps` stand-in says the old pid is no longer the session and nothing is signalled), and for "no signal before the verdict" on the in-place path.
- Unchanged on purpose: one account stays the default. The account is carried only through the old session's `CLAUDE_CONFIG_DIR`, a hand-off for the default account has an empty `account_dir`, and no account name is assumed anywhere.
- Tests: new `model-tag` suite; the recycle and wrapper suites gain the guard, the pid re-check, the alias, the default-account case and a check that the wrapper's launch arguments read back as the right context window; each with mutants. The bootstrap and kit-init install lists carry `lib-model-tag.sh`.
- Not ported (they are the project's own, or still to come): the remote recycle on another host, the MCP lane flags, the token-audit trial, and the sprite-lane marker. The sibling's launch log and the tmux corpse-window cleanup are not in this batch.

## 0.14.0 — 2026-11-24

The seat's poll gets its eyes: a time-budget watcher, a checkout sync, and a context window that no longer has to be guessed.

- **Added: `scripts/bottleneck-watch.sh`** (+ `lib-prompt-dialog.sh`): read-only, run it at every seat poll. Flags with `OUTLIER:` and exits 3: a seat-merge past `BUDGET_MERGE` (55 min) or one that conflicts with `origin/main`; a gate under the throttle past `BUDGET_GATE` (70), a gate whose branch is already on main or whose `origin/<branch>` moved past it, and the oldest queued gate; a zombie under a stopped parent; no merge on main for `BUDGET_NO_MERGE` (90) min; a tmux pane waiting on a permission prompt (the session cannot read a message; the line says how to look, and nothing is sent); free space under `BUDGET_FREE_GB` (20). It names what to check and never kills. Only processes whose cwd is in a worktree of this repo count. Seams for tests: `BOTTLENECK_REPO`, `BOTTLENECK_PS_FILE`, `BOTTLENECK_TMUX`, `BOTTLENECK_FREE_GB`, `BOTTLENECK_NO_FETCH`.
- **Added: `scripts/main-checkout-sync.sh` and `scripts/sync-main-checkout.sh`**: fast-forward the shared main checkout to `origin/main` (poll, or right after a push from a worktree). Only ever `merge --ff-only --no-overwrite-ignore`; one `main-checkout:` line; exit 0 always; never stashes, resets or touches a dirty file.
- **Added: `scripts/launched_window.py`**: the context window a session was launched with, read from its own `claude --model <tag>` argument (the environment block drops `[1m]`). The first `claude` ancestor answers; a `[1m]` tag is 1M, any other tag 200K, Haiku always 200K; the registry id must match the session being measured.
- **Changed: `ctx-fill.py`** takes the window from the launch when you measure your own session and pass no `--window` (an explicit `--window` still wins; a proven peak above 200K overrules a launched 200K; another session's transcript still needs `--window`). **`hooks/ctx-guard.py`** does the same when `ORCHESTRATION.md` declares no `context_window:`.
- **Changed: the orchestrate skill** lists the seat's poll (`pending-work`, `bottleneck-watch`, `main-checkout-sync`). Docs pins check it names all three and that all three install.
- Tests: `bottleneck-watch`, `main-checkout-sync`, `launched-window`, with mutants; the bootstrap and kit-init install lists carry the new scripts.
- **Fixed (from the 0.13.0 READ): the conflict-marker guard** now judges `git commit <path>` (also `-i`/`--include`, `-o`/`--only`): the named paths are read from disk, and option values (`-m u.txt`, `-F u.txt`) are not paths. Its allowlist named a test file that did not exist; a test now checks every allowlist entry exists. **The leak guard's lettered row-id pattern** is now a case-sensitive `project-id` class that needs a capital first letter, so `e2e-1`, `k8s-3` and `md5sum-2` pass while ids with a capital prefix and a lettered epoch (a 340h or 340hd form) still fail. **The sha guard** text now says what the code does: only an 8-hex id after `session` or `job` is skipped; a longer one is checked like any sha (test added).
- **Fixed (from the 0.14.0 READ): `bottleneck-watch.sh`** bounds every tmux call (`BOTTLENECK_TMUX_TIMEOUT`, default 5 s): a stopped or hung tmux server is one warning and no outlier, and no longer hangs the poll. **`main-checkout-sync.sh`**: a skip because git refused the merge now names the blocking file(s); the header and README say that a dirty file the incoming commits do not touch never stops the fast-forward (by design) and one they touch does. **The leak guard** catches lower-case session ids again (the branch and file-name form; `e2e-1`, `k8s-3`, `md5sum-2`, `utf8-1`, `x86-64`, `sha256-1` and `base64-1` stay clean). Tests only otherwise: every time budget is pinned exactly (quiet at the bound, an outlier one minute past), the queued-gate and merge-conflict outliers assert the `OUTLIER:` line and exit 3, and the launched-window guard cases each use their own state directory and the owning session id.
- Not ported (they are the project's own): the board lint inside the original sync script, the docs hold, and the main-gate and disk-sweep watches of the original bottleneck script.

## 0.13.0 — 2026-11-24

Safety hooks: the accidents that shared checkouts kept producing, now refused by a hook instead of a sentence in a rules file.

- **Added: five opt-in PreToolUse hooks** (python3; each fails open on anything it cannot read, and prints ONE line naming the safe form). Off until the repo has the `docs/orchestration/.kit-hooks` marker AND `safety_guards: on` in the team block of `ORCHESTRATION.md`.
  - `hooks/discard-guard.py`: `git checkout -- <path>`, `git checkout <path>`, `git checkout -f`, `git switch -f`, `git restore <path>` and `git reset --hard` are refused while the paths they would overwrite have uncommitted edits in THAT worktree; names them. `ALLOW_DISCARD=1` overrides.
  - `hooks/pkill-full-guard.py`: `pkill -f` / `--full` (any flag cluster, any position, inside chains, `bash -c`, `$(...)`, wrappers and `ssh`); no override, `kill <pid>` is the safe form.
  - `hooks/prettier-dir-guard.py`: `prettier --write` (or `-w`) on `.`, a directory or a glob that matches one, behind `npx`, `pnpm exec`, `xargs`, `find -exec`.
  - `hooks/conflict-marker-guard.py`: a `git commit` or `--continue` that would commit a conflict marker at column 0, also one an earlier command of the same chain would stage (`git add -u && git commit`). `ALLOW_CONFLICT_MARKERS=1` overrides.
  - `hooks/sendmessage-sha-guard.py` (PreToolUse on SendMessage): a message that names a 7 to 40 hex sha git cannot resolve to any object; session refs in brackets, an 8-hex id after the word `session` or `job` (a longer id is checked like any sha), paths and color codes are skipped.
- **Changed: the leak guard's project-word class also catches session-prefix row ids with letters after a number before the dash** (forms like a 340h or 340hd epoch, or a letter suffix on a collision id). The kit's own example ids end in digits before the dash and never match; plant and clean cases are in the suite.
- **Added: `hooks/lib/shellscan.py`** (the shell-command scanner the git-aware hooks share: chains, heredocs, `bash -c`, `$(...)`, `cd` and `git -C` followed) and **`hooks/lib/kitgate.py`** (the opt-in switch).
- **Added: `safety_guards: off` in the `ORCHESTRATION.md` template**, with its paragraph.
- **Added: tests**, ported with each hook: `tests/hook-discard-guard.test.sh`, `hook-pkill-full-guard`, `hook-prettier-dir-guard`, `hook-conflict-marker-guard`, `hook-sendmessage-sha-guard` (case tables in `tests/hook-cases/`), and `tests/hook-gate.test.sh` (the opt-in switch, the hooks.json wiring).
- Not in this release (they overlap the kit's `git-guard.sh` and `worktree-guard.sh`, or need a seam): the context-fill claim guard (needs `ctx-fill.py --check`), the test-runner guard and the CPU-burn guard.

## 0.11.0 — 2026-11-24

The stack of tools that one project has run daily, now in the kit: tmux entry point, the seat's guarded merge, pending-work, a hardened gate-throttle with deploy mode, a measured context fill, and disk cleanup.

### Disk cleanup

A kit user's SSD filled (170 GB of old Docker layers, worktrees and leftovers), so the guards the originating project runs daily are in the kit (plain bash, each with a dry run; see the README section "Disk cleanup").

- **Added: a project-word class in the leak guard** (the originating project's name and its board row ids fail it; a planted one turns it red) and pins for the bug-report placeholder and the README "What's new" version.
- **Fixed: `gate-throttle.sh --log` no longer empties an existing log when the gate is refused** (disk guard, one slot per worktree, reuse check); the log is emptied only where the command starts.
- **Fixed: `retro-worktrees.sh --prefix` must end with `/`** (a bare `s5e30` also matched `s5e307/…`).
- **Added: `scripts/retro-worktrees.sh --prefix <branch-prefix> [--dry-run]`** — removes the retiring session's worktrees whose branch is already on `origin/main`. Keeps an unmerged branch, any tree with uncommitted or untracked files, a commit `origin/main` lacks, a file changed in the last 30 minutes or a process inside it, and the worktree it runs in; never `--force`; branch refs stay. An empty prefix is refused. The `retro` skill runs it as Step 4b and reports its counts.
- **Added: `scripts/docker-cache-cap.sh [--dry-run]`** — trims the Docker build cache to `KIT_BUILD_CACHE_KEEP` (default `40GB`), keeping the most recently used layers. Call it after a deploy passed its health check. A failure only warns; no docker is a note.
- **Added: `scripts/gate-disk-guard.sh`**, run by `gate-throttle.sh` before it queues: it refuses (exit 1) when free space is under `KIT_GATE_MIN_FREE_GB` / `gate_min_free_gb:` (default 20 GB, `0` = off, `KIT_GATE_DISK_PATH` picks the disk). An unreadable `df` never blocks.
- **Changed: `bootstrap.sh` and the `kit-init` skill copy the three scripts.**
- **Added: `tests/disk-cleanup.test.sh`** (fake `df` and `docker`; throwaway repos).
- Thanks to Naga/Omie (@Babasher) and Miles (@MilesBrown34) for presenting the disk-cleanup issues.

tmux entry point, ported from a project that has run it daily.

- **Added: `scripts/tmux-session.sh`** — starts or reaches the tmux session for the team, optionally with the seat as its first window (`--seat Name --model M [--effort E] [--prompt P]`), `--install-command CMD` to write a one-word launcher, `--install-windows` (WSL) to add a Windows `CMD.cmd` and a Windows Terminal profile. Falls back to running the seat in the current terminal when tmux is not installed. The default session name follows `launch_tmux_session`, so `start-team`/`recycle-sibling` add windows to the same session.
- **Added: `scripts/tmux/agents.tmux.conf`** — mouse, 200k history, true color, extended keys (Shift+Enter), passthrough, stable window names.
- **Changed: `sibling-shell.sh`** names its tmux window `<Name>` once when it runs in a tmux pane.
- **Fixed: bootstrap.sh and the kit-init skill now copy `seat-merge.sh` with its two libs** (`lib-waiting-tickets.sh`, `lib-builder-worktree.sh`), which a new project was missing; `tests/bootstrap.test.sh` pins all three.
- **Changed: `gate-throttle.sh`**, ported from a project that has run it daily.
  - An unknown `--option` is refused (exit 2) instead of being queued as a command.
  - ONE slot per worktree: a second throttle from a worktree that already holds a slot or waits is refused (exit 3), checked under the ticket lock; `GATE_ALLOW_SECOND_SLOT=1` is the seat's escape.
  - The priority list is re-read on every poll, in one canonical path form (symlinks resolved; a trailing `/` means inside the directory); a change is announced once.
  - A TERM or HUP stops the command's whole process tree (then KILL after `GATE_STOP_GRACE`, default 5 s, for a process that ignored it); the throttle exits 143 / 129.
  - Load: tasks stuck in uninterruptible sleep (D state) are subtracted from the load average (two samples `KIT_DSTATE_GAP` apart), so a hung driver cannot hold every gate.
  - Start times come from `/proc/<pid>/stat` (ps `lstart` drifted under load and made live tickets look dead; `ps` stays the fallback without `/proc`); `quiet-mode.sh status` uses the same function. A run entry is now two lines (slot/dir/command, start time).
  - The command gets `GATE_WORKERS` = CPUs / slots (held to the CPU mask, at least 2) unless you set it.
  - Not ported (own row): the project gate's own `--reuse-check` flag (the throttle's hook for it is ported; deploy mode is below).
- **Added: `tests/gate-throttle-port.test.sh`** (55 checks); `tests/gate-throttle.test.sh` sets `GATE_ALLOW_SECOND_SLOT=1` because it starts several throttles from one directory on purpose.
- **Docs: `--session` names only `tmux-session.sh`'s own session.** README, GETTING-STARTED and the `--install-command` help say to use `RECYCLE_TMUX_SESSION`, not `--session`, when you also launch from outside tmux; a test pins the line in all three.
- **Added: `ctx-fill.py --line`, `--check` and `--host`** — a fill report is measured, then checkable. `--window 1m|200k|<tokens> --line` prints one paste line (`fill N / W · marks P/H · STATUS · measured <stamp> <zone> · session <id8>`); `--check "<line>"` verifies it against the transcript in any account's project dirs: exact equality with one of the last two distinct fills at the claimed time (a mid-turn line cannot see its own turn), the stamp's zone token honored, a 30-minute age limit, exit 0 MATCH / 3 STALE, MISMATCH, NOSESSION, AMBIGUOUS / 2 not a line. `--host <ssh-target>` runs the script on another machine (`KIT_REMOTE_REPO`, else this checkout's path under `$HOME`). Verdict codes come from one `verdict_of()` shared by the report and the line.
- **Changed: the `tmux-detached` backend** starts its session with the same config when the file ships.
- **Fixed: one tmux session-name rule.** `launch_tmux_session` (lib-launch.sh) now honors `RECYCLE_TMUX_SESSION`, and `tmux-session.sh` takes its default name from that same function (and honors `REPO_DIR`), so the entry point and every later `start-team`/`recycle-sibling` window land in one session. README "If you use tmux" and a GETTING-STARTED paragraph document the entry point.
- **Added: `tests/tmux-session.test.sh`** (76 checks, stub tmux, no real server).
- **Added: `scripts/seat-merge.sh`** (+ `lib-builder-worktree.sh`, `lib-waiting-tickets.sh`) — the seat's guarded merge, ported from the project where 25 fix rounds hardened it. Project-specific parts are config hooks (`seat_merge:` block or `SEAT_MERGE_*` env): format command, install command, path-selected checks, the board/log paths that may land during a long check. Not ported: the hosted-bundle and page-reader selection (those become `check:` lines).
- **Added: `scripts/pending-work.sh`** — the seat's poll for built work that never reached main, ported from a project that ran it every ten minutes. Sections: PASSED, NOT ON MAIN · IDLE · UNPUSHED GREEN-FINAL · BEHIND MAIN; `--json`; exit 0 clean / 3 listed / 2 usage; read-only. Project parts are config hooks (`pending_work:` block in ORCHESTRATION.md or `PENDING_*` env): `board_path`, `archive_path`, `row_id_regex`, `docs_prefixes`. Not ported: the sprite-hub approvals section (it read a production database). bootstrap.sh and kit-init copy it; `templates/ORCHESTRATION.md` documents the block.
- **Fixed: bootstrap.sh and the kit-init skill now also copy `tmux-session.sh` and `scripts/tmux/agents.tmux.conf`** (the entry point loads the conf from its own directory); `tests/bootstrap.test.sh` pins both.
- **Fixed: bootstrap.sh and the kit-init skill also copy `sibling-shell.sh`** (`tmux-session.sh --seat` and the in-place recycle both run it from their own directory).
- **Fixed: the kit suite no longer touches the caller's tmux.** `tests/run.sh` starts every test without `TMUX`/`TMUX_PANE`, every test file unsets both, and `tests/no-real-tmux.test.sh` runs the launcher suites with a fake pane and a logging `tmux` and fails on any call (a suite run inside a tmux pane had renamed real windows).
- **Added: tests** for gate-throttle's and quiet-mode's liveness rules on stale fixtures (a reused live pid in a ticket or a run entry, a dead ticket, a burst of D-state tasks that ends between the two samples, a pid reused during the KILL grace window); each goes red with its mutant.
- **Added: gate-throttle deploy mode** — while a gate that took the priority slot runs, new normal gates wait (one notice) and every other running throttled gate's process tree is confined with `taskset` to the first `GATE_DEPLOY_OTHERS_PCT` (25) percent of the CPUs, at least 2. Affinity, not nice (reversible without privileges); nothing is signaled or stopped. Each process gets its OWN recorded mask back when the priority throttle exits (TERM/INT/HUP too), from its monitor when it dies without a trap, and at the top of every throttle start; a pid whose start time changed is never touched; priority gates are never confined. Without `taskset` (`KIT_TASKSET_BIN` names it) it is an admission hold with a note. A run entry gains a third line `prio=0|1`. `quiet-mode.sh status` prints `deploy mode: ON (<dir>)|OFF`.
- **Added: the reuse-check hook** — `GATE_REUSE_CHECK` or `gate_reuse_check:` in the team block names a command run as `<it> <your command and args>` before a ticket is taken; exit 0 = a green record exists, so the throttle exits 0 without queueing or running the command; any other exit queues as usual. The throttle still defines no flag of its own: a `--reuse-check` after the command reaches your gate, and a leading one is refused.
- **Added: `tests/gate-throttle-deploy.test.sh`** (58 checks; the mask cases need 4+ CPUs, two need 8).
- **Added: `tests/pending-work.test.sh`** (75 checks on throwaway repos with planted commit dates).
- **Added: `tests/seat-merge.test.sh`** (131 checks on throwaway repos).
- **Added: a `seat_merge:` section in `templates/ORCHESTRATION.md`** documenting every hook (`format_cmd`, `install_cmd`, `check`, `allowed_paths`, `yield_max_s`, `yield_poll_s`, `idle_minutes`, `SEAT_MERGE_RUNTIME_DIR`) with a recommended `check:` line whose globs are `*`; a test parses the block as written. seat-merge.sh states that config is read BEFORE the merge, and its runtime dir now follows `KIT_RUNTIME_DIR` like `gate-throttle.sh`.

## 0.10.0 — 2026-11-24

- **Removed: Solo Mode (the "Practice mode (Solo)" answer).** The kit now has one way to run: a seat plus siblings. Why: nobody needs a practice mode; it started nothing, and the team start is the same loop with the coordinating done for you. What changed: kit-init's start question has no practice answer, so every start turns the git guard and the context guard on; the README, GETTING-STARTED (the practice section is gone and later sections moved up one number), the guide, the glossary and the overlay template describe one way to run; the glossary reads "no banner = no seat". The words "Team mode" and "default" are gone too, since there is no other mode to be the default of; the section anchor is now `#3-who-does-what-the-seat-and-the-siblings`. The guide no longer offers a "Two sessions, no seat" size: the smallest setup it describes is a seat plus siblings. No script or hook branched on the mode, so nothing else changes. **If you used Solo Mode:** nothing breaks. Your committed `docs/orchestration/ORCHESTRATION.md` keeps its values (`git_guard: off`, `ctx_guard: off` stay off until you change them). To learn the loop by hand, open two sessions yourself and use the board; to run it with a seat, run `bash scripts/start-team.sh`. What you lose is only the kit-init answer that started nothing and set both guards off.
- **Added: a docs pin** that fails if "solo mode", "Practice mode" or the old mode table come back in the README, kit-init, the guide or the glossary, and a pin that fails if `plugin.json`, `marketplace.json` and the newest CHANGELOG heading disagree on the version.
- **Changed: the GitHub repository is now `Artekka/orcastration-kit`** (was `claude-orchestration-kit`). Install with `claude plugin marketplace add Artekka/orcastration-kit`; the plugin id (`orchestration-kit@artekka-kits`), its slash commands and `~/.orchestration-kit/` do not change. GitHub redirects the old URL, so existing installs keep working. README, GETTING-STARTED, CONTRIBUTING, SECURITY, the issue-template link and the Code of Conduct contact link use the new name; the plugin manifest gains `homepage` and `repository`.
- **Fixed: a team start with no Claude running exited silently.** (PRS 2026-10-17)
- **New: `gate-throttle.sh --log <file>`.** (PRS 2026-10-15)
- **New: memory-aware gate slots.** (PRS 2026-10-16)
- **New, status HUD: model badges.** (PRS 2026-10-14)
- **New, status HUD: session state at a glance.** (PRS 2026-10-14)
- Thanks to @MilesBrown34 for #3, #4, #10, #11 and #12.

## 0.9.0 — 2026-10-14

Team mode is now the default; Solo is a practice mode.

- **Changed: the README quickstart, GETTING-STARTED and the guide lead with Team mode** (seat + siblings). The 5-minute path is `kit-init`, accept "Seat + 2 siblings", talk to the seat.
- **Changed: Solo becomes "Practice mode (Solo)"**, the third answer of kit-init's start question (was "Not now"). It starts nothing and routes as before (git guard and context guard off). GETTING-STARTED §4 is a practice ground with a guided demo: you play the orchestrator, file two rows, hand one to each sibling terminal, and let each verify the other's. Sections moved: Team is now §3, Practice §4, "What you get" §5.
- **Added: a docs pin** (`tests/docs-pins.test.sh`) that fails if kit-init's first start option stops being the team start, if the last option is not "Practice mode (Solo)", or if the docs call Solo the recommended start again.
- Script behavior is unchanged; only the default answer and the wording moved.

## 0.8.2 — 2026-10-13

The status HUD's WORK/QUIET chip now shows only where it can work, says what it does, and no longer fails silently.

- **Changed: the chip is hidden without the toggle script.** New `quietModeRequiresFile` (default `scripts/quiet-mode.sh`, resolved against the session's directory). A project with no throttle script shows no chip; a chip whose quiet mode is already ON stays so you can turn it off. An empty value always shows the chip. If you use your own on/off commands, set `quietModeRequiresFile` to an empty value to keep the chip.
- **Fixed: a failed press was invisible.** The chip turns red and reads `failed` for 60 seconds (still pressable to retry), and the toast carries `exit N: first output line`.
- **Added: explanations.** Press toasts say what QUIET/WORK did, the pane shows a caption under the chips, `/hud help` prints it, and README, GETTING-STARTED and the guide page have a paragraph "What the WORK/QUIET chip does and when you'll see it".

## 0.8.1 — 2026-10-13

Polish for the guide page and its troubleshooting notes. No behavior change in any script.

- **Fixed: `docs/how-it-works.html` on a phone.** The loop diagram used to scroll sideways inside its box and cut off the Seat. Under 700 px wide the page now shows a stacked version of the same diagram (every node, nothing cut off, no sideways scrolling).
- **Fixed: diagram labels.** The "PASS" label no longer sits on an arrow, and "fix round" is moved off its arrow in both diagrams. A new check in `tests/how-it-works.test.sh` fails if any label overlaps an arrow, if the stacked diagram loses a node, or if the phone layout stops being swapped in.
- **Documented: `LAUNCH_LIVE_RECHECK`.** The guide explains the recycle refusal (exit 3), the two-look check that ignores short-lived shells, when to set `LAUNCH_LIVE_RECHECK=3`, and `--force`. A test pins the documented default to the one in `scripts/lib-launch.sh`.

## 0.8.0 — 2026-10-13

The catch-up release: ten days of practice from the project that runs this kit daily, in generic form.

- **New: release trains.** `assemble-train` lands approved rows onto a train branch one merge at a time, with a dry run before each and a full gate per row. `audit-train` is a validator's independent sweep of the finished train (`audit.sh` exits 0 when every merge is clean, 1 when a line needs explaining, 2 on a usage error).
- **New: `deploy_policy: ask | auto-when-green`** in the Deploy block of `ORCHESTRATION.md` (default `ask`). The seat's deploy step follows it.
- **New: gate throttle and quiet mode.** `scripts/gate-throttle.sh` runs heavy commands through `gate_slots` machine-wide slots plus a priority slot; `scripts/quiet-mode.sh on|off|status` holds new runs while you use the machine. Tickets carry the waiter's start time, so a reused process id no longer blocks the line.
- **New: one full gate per tree** and "whole-suite runs go through the throttle", written into the overlay template.
- **New: session cap.** `max_sessions` in the team block; `start-team.sh` and `recycle-sibling.sh` warn before a launch passes it. It counts processes named `claude`.
- **New: non-blocking questions.** `questions: blocking | non-blocking`; a permission request is one copy-pastable shell command, never a prose "please approve".
- **New: `/orchestration-kit:orient-brief <ROW>`**, the lean start: the row's brief and the live seat banner arrive already loaded.
- **New: evidence dir** (`~/.orchestration-kit/scratch/…`): scratch and READ evidence never live in `/tmp`.
- **Changed: `recycle-sibling.sh` refuses (exit 3) while the old session still has live shells**; `--force` overrides. The retro reply says `background: none` when it is safe.
- **Changed: skills load `SendMessage` and `ListAgents` through ToolSearch first**, and the docs gain a requirements list, a platform check and troubleshooting rows.
- **New, optional: the status HUD** as a second plugin in this marketplace (`status-hud@artekka-kits`): a band or pane above the prompt with every session's context fill, model and activity. `kit-init` asks (default: no); `/hud band|pane|off|quiet` switches it. Host meters work on Linux and WSL only.
- **New: `HOW-IT-WORKS.md`** (and a self-contained `docs/how-it-works.html`): one diagram of the whole loop, one short section per system, how to make it your own. `kit-init` offers it at the end.
- **Fixed: the `kit-init` HUD step** no longer says "nothing else was changed" when the install worked and the configure step failed; it says the plugin is installed with defaults and how to configure it.

## 0.7.1 — 2026-10-13

A bug fix and the first piece of the 0.8.0 catch-up, released early.

- **Fixed: `/orchestration-kit:orient --brief <ROW>` showed no seat banner on a live team.** The skill
  loader replaces positional tokens (`$0`, `$1`, …) inside skill bodies with the skill's own arguments,
  so the banner filter matched nothing and a new session concluded there was no seat. `orient` step 2 and
  `kit-init` no longer use positional tokens, an extras example uses a named placeholder, and
  `tests/skill-positional.test.sh` bans them in every loader-rendered file (rendering the real blocks
  with arguments, the way the loader does, then running them).
- **New, opt-in: context guard hook** (`hooks/ctx-guard.py`, PostToolUse + UserPromptSubmit). With
  `ctx_guard: on` in your team config (kit-init turns it on for a team start, off for solo) and the
  `docs/orchestration/.kit-hooks` marker, each session gets a `CONTEXT GUARD:` line as it nears its
  report and hand-over marks (`context_window: 1m|200k`). It reads the main checkout's config, so
  worktrees work, and it fails silent: it can never break a session.

## 0.7.0 — 2026-10-03

Recycling in place. A recycled session now restarts in the SAME terminal tab instead of opening a new
one. Ported from a project that has run this daily (its respawn wrapper, hand-off file, atomic revoke,
account writer, ancestor guard and the seat's detached self-recycle), generalized to the kit's backends and file layout.

### Recycle in the same tab

- **`scripts/sibling-shell.sh <Name> [--mode M] --model M [--effort E] [prompt]` (new):** the respawn
  loop a team tab runs. It starts `claude --name <Name> ...` as a child; when the child exits it looks
  for a hand-off file and, if `recycle-sibling.sh` left one, starts the next session in the same tab.
  No file = a plain `/exit`, and the tab closes as it always did. A crash-loop guard stops it when
  `claude` dies within 5 s twice in a row (a bad model id or a logged-out account), instead of
  respinning forever. The whole loop is parsed up front, so a plugin update that rewrites the file
  under a days-long wrapper cannot make bash resume in the middle of new text.
- **`recycle-sibling.sh` has two modes**, and `--dry-run` (or `DRY_RUN=1`) prints which one with a
  `mode:` line, and the final summary repeats it:
  - **in-place** when exactly one old `claude` exists and its parent is a `sibling-shell.sh` wrapper for
    the SAME name: write the hand-off file (model, effort, permission mode, account, and the prompt as
    one line of base64 so quotes, `;`, `$` and newlines survive), SIGTERM only the old `claude`, and
    wait for a fresh one that is a child of that very wrapper. No terminal is needed.
  - **new-tab** (the old behavior, now starting the wrapper) when there is no old process, the old one
    was started by hand, several match, `--new-tab` is passed, the seat recycles itself on a machine
    without `setsid` (or its Claude adopts orphaned processes, see below), or an in-place attempt times
    out after 60 s (`RECYCLE_INPLACE_TIMEOUT`).
- **The seat recycles itself in place too.** When the seat runs `recycle-sibling.sh` from its own shell,
  the session it targets is an ancestor of the script, and killing it in place would cut the script's own
  process chain. The script now prints a log path, re-runs a copy of itself detached (`setsid -f`, so it
  is outside the old session's process tree), and exits; the copy waits `RECYCLE_DETACH_DELAY` (2 s) so
  the seat's own command can finish and its transcript flush, then does the normal in-place hand-off. The
  copy keeps the seat's account and writes everything it prints to `<state dir>/<Name>.recycle.log`, the
  path printed first, so a failure after the old session ends is still diagnosable. A copy never detaches
  again; if it cannot get out of the old session's tree within `RECYCLE_DETACH_WAIT` (10 s, e.g. that
  session adopts orphans), it falls back to the new-tab path, which opens the tab before it ends the old
  session. A session not under the wrapper, or a machine with no `setsid` (macOS), uses the new tab as
  before, and `--dry-run` prints `detach: yes|no` beside `mode:`.
- **Safe by construction:** the hand-off is written to a temp file and moved into place; the wrapper
  claims it with an atomic `mv` and the recycler revokes an unclaimed one the same way, so exactly one
  of them wins (a plain `rm` would let a tab open after the wrapper had already started a session, and
  leave two sessions under one name). A same-name `claude` that is not a child of the wrapper never counts
  as the fresh one. A wrapper started for a different name is never taken for yours. The account is
  kept from the old session; the permission mode is NOT: a recycle uses the mode you give it with `--mode`,
  else the team block's `permission_mode:`, else normal, and writes that into the hand-off.
- **Every tab the kit opens now runs the wrapper** (`start-team.sh` and the recycle's new-tab path), on
  tmux, WSL, macOS, and Linux emulators, so a team started by the kit recycles in place from its first
  recycle. A session started by hand moves over at its next recycle. Git Bash (cmd.exe windows, no
  `pgrep`) and the `manual` backend keep a bare `claude`. `LAUNCH_NO_WRAPPER=1` turns it off.
- New env: `SIBLING_STATE_DIR` (hand-off dir, default `~/.orchestration-kit/sessions`),
  `RECYCLE_INPLACE_TIMEOUT`, `RECYCLE_CLAIMED_GRACE` (extra wait once the wrapper has claimed the
  hand-off, 30 s), `RECYCLE_POLL_SECS`, `RECYCLE_DETACH_DELAY` (2 s) and `RECYCLE_DETACH_WAIT` (10 s) for
  the seat's self-recycle, `LAUNCH_NO_PROC=1` (use `ps` instead of `/proc`; tests only).

### What is tested where

In-place recycling reads the process tree (`/proc`, else `ps`) and needs `pgrep`. The new suites run on
Linux (and WSL) and say SKIP elsewhere; the `ps` code path macOS would use is exercised by forcing it
(`LAUNCH_NO_PROC=1`), but it has **not been run on a real Mac or in Git Bash**. On WSL, a kit install path
containing a space cannot cross the `wt.exe` command line, so those tabs fall back to a bare `claude`.

### Tests

- `tests/sibling-shell.test.sh` (wrapper: argv order, hand-off relaunch and consumption, byte-exact
  prompt round trip, account per launch, permission mode, crash-loop guard incl. the no-`EPOCHREALTIME`
  clock, refusal of malformed hand-offs, bad arguments exit 64, survives being rewritten mid-run) and
  `tests/recycle-inplace.test.sh` (mode decision, end-to-end in-place, timeout fallback, decoy and
  wrong-name wrappers, the claimed-hand-off race, account inheritance, the self-recycle at depth 1 and 2,
  the `ps` parity path, the wrapper in every backend's tab command; plus the seat's real self-recycle
  with its account and delay, the old session adopting orphans, a slow launcher, no `setsid`, the
  no-detach-twice guard and a session not under the wrapper). Shared helpers in
  `tests/inplace-harness.sh`; every `claude` is a stub and cleanup kills only recorded pids. The test
  sandbox cannot reach a real terminal: it is pinned to non-WSL, non-tmux with `WT_EXE` pointing nowhere, and
  test R0 fails if auto-detect could resolve anything but the stub terminal.

## 0.6.0 — 2026-10-02

A model per lane, leaner builder starts, per-window context marks, and optional multi-account
teams. Ported from a project that ran the same package for a week (its launch flags, briefs,
lean orient and window-aware marks), generalized to the kit's backends and file layout.

### A model per lane

- **`--model M` and `--effort E` on `recycle-sibling.sh` and `start-team.sh`**, on every terminal
  backend (tmux, WSL, macOS, Git Bash/cmd.exe, Linux emulators), implemented once in `lib-launch.sh`
  (`launch_set_model`, `launch_model_flags`, `launch_resolve_model`). **A model is always passed
  explicitly**, so a fresh session never silently inherits whatever the old terminal or the account
  default happened to be; a recycle does not read the old session's model (its account, by contrast,
  is inherited on purpose). Default `opus[1m]`, configurable with `model:` / `effort:` in the
  `team:` block of `ORCHESTRATION.md`; flags override it. `--effort` is passed only when given.
  `--model` must look like `opus[1m]` / `sonnet[1m]` / `haiku` / a full model id and `--effort` is one
  of `low|medium|high|xhigh|max`; anything else exits 64 like `--account`, before anything launches.
  A bad value in the team block is ignored with a warning. `--dry-run` prints both.
  `start-team.sh --model` applies one model to the whole team; per-lane models go through recycle.
- **`skills/orchestrate` §3a, "Model per lane":** a lane table written by work type (heavy
  reasoning/verification → top tier, 1M; routine features/UI → mid tier, 1M; docs/mechanical → small
  tier, never writes facts), and the hybrid subagent policy (bounded jobs → subagents; long builds,
  every verification and user-facing work → sessions; subagents die with their parent). The recycle
  and seat-recycle commands in §9/§10 now carry `--model`.
- **`tests/lean-launch.test.sh`** (88 checks): default, explicit, `--flag=value`, six bad models and
  four bad efforts refused with exit 64, an `orient --brief <ROW>` prompt accepted on POSIX and WSL, no inheritance on recycle (a stand-in running on a different
  model), `start-team` reaching every window, all 16 backends and quoting families, team-block
  default/override/bad value. Mutation-checked: three mutants (default model not passed, validation
  off, model inherited on recycle) each turn it red.

### Leaner starts

- **`/orchestration-kit:orient --brief <ROW>`:** a lean mode for a builder assigned a row. It reads the
  row's brief file and the top of the board only, measures its fill, and sends READY. A full orient
  costs about 100K tokens of a fresh context; the brief already holds what the row needs.
- **READY now carries `model <id>` and `marks <prompt>/<handover>`** next to the fill, so the seat
  can see the lane got the model it asked for.
- **`templates/briefs/`:** `_TEMPLATE.md` (goal, numbered acceptance, fence, seam map, base, gate,
  model/effort, report protocol) and a README. Installed to `docs/orchestration/briefs/` by
  `bootstrap.sh` and kit-init. The seat commits and pushes the brief, then sends an assign message
  that only names the file. `orchestrate` §2 now points at it instead of an inline template.
- **Launch values are validated like input.** A model must start with a letter (`^[a-z][a-z0-9.-]*(\[1m\])?$`), so
  `--model --dangerously-skip-permissions`, `-x` and `.` are refused with exit 64 and never reach the
  `claude` command line, in both scripts and for `model:` / `effort:` in the team block (a bad block
  value now refuses to launch instead of warning and running the default). An empty or missing
  `--model` / `--effort` (`--model`, `--model ''`, `--model=`) is exit 64 too, tracked as "given" apart
  from "empty" so it cannot fall through to the block. `recycle-sibling.sh` refuses unknown flags, a
  `-`-led name or prompt, and a third positional.
- **Lean orient is runnable.** Step 1 is `git fetch` (one retry) then `git show origin/main:<brief>`,
  falling back to the working tree and then to the seat; step 2 extracts the current `ORCHESTRATOR
  ACTIVE` banner section only. READY names the seat and era the builder saw (`saw <seat [ref]> era-<N>`),
  and the brief template has a `seat` row. `tests/lean-orient.test.sh` extracts those commands from the
  skill and runs them against a bare origin, a stale clone and a live-shaped board.
- **Board, log and fact-writing lanes run on the mid model**, never the small one (the small model never
  writes facts). Nowhere does the kit tell a user to bare `/clear` to recycle: a bare `/clear` keeps the
  terminal's old model, so every fallback relaunches with an explicit `--model` (or `/model` first).
- **`templates/CLAUDE-slimness.md`:** why `CLAUDE.md` must stay slim (it is the startup floor, re-read
  every turn of every session) and how: rules in the file, narrative in a dated, linked archive;
  compress rationale, never the command, flag or guard. `CLAUDE-section.md` gains a short "Models"
  note and points at it. `bootstrap.sh` and kit-init install it to
  `docs/orchestration/CLAUDE-slimness.md`, the path the section names.

### Per-window context marks

- **`scripts/ctx-fill.py`:** `--window 1m|200k` (a token count still works). Marks: 1M window →
  350K/400K; **200K window → 120K/150K** (60%/75%; anything in between scales, capped at the 1M
  marks). A transcript naming a Haiku model proves a 200K window, the one model rule that can only
  lower it; Opus and Sonnet record the same string at 200K and 1M, so for them the window stays
  UNKNOWN, both sets of marks are printed, and the verdict is conditional until you pass `--window`.
- **The 200K marks moved from 140K/160K to 120K/150K** everywhere (ctx-fill, `statusline-ctx.sh`,
  the orchestrate table, CLAUDE-section, the ORCHESTRATION template, GETTING-STARTED, GLOSSARY,
  settings-snippets). Why: a seat on a ~200K window died at 175,725 tokens with no handover, so a 160K
  handover left too little room for the retro itself.
- **`tests/ctx-fill.test.sh`** (28 checks) and the extended statusline test (9) pin the marks. Mutation-checked:
  70%/80% marks, the Haiku rule off, and `--window` ignored each turn ctx-fill red.

### Multi-account (optional)

- **`docs/MULTI-ACCOUNT.md`:** run one team across several Claude Code accounts. Each account gets
  its own config dir via `CLAUDE_CONFIG_DIR` (`~/.claude-acctN` convention, a `claudeN` alias).
  Shared links for `sessions/` (the registry `ListAgents` reads, without which other-account
  sessions are invisible and unreachable), `projects/` (memories, transcripts, ctx-fill),
  `skills/` and `agents/`; `settings.json` is copied and `.credentials.json` is never shared.
  Covers the `ln -s`-into-an-existing-dir pitfall.
- **`--account N|DIR` on `recycle-sibling.sh` and `start-team.sh`.** A recycle with no flag
  inherits the old session's account from its process environment (`/proc/<pid>/environ`, or
  `ps eww` on macOS). Refused with exit 64: a missing dir, no login, or unsafe characters in the
  path. An optional `ACCOUNT` file labels the dir in dry-run and launch output. Implemented once
  in `lib-launch.sh` (`launch_set_account`, `launch_account_of_pid`, `_launch_env`) for every
  backend, including the cmd.exe `set VAR=...&&` form.
- **`tests/multi-account.test.sh`** (11 checks: default, explicit, inherit, override, three
  refusals, start-team). Mutation-checked: dropping inheritance turns it red.

## 0.5.0 — 2026-09-30

The public-release pass: an easier first path, one more guard, and the tests to back it.

- **Solo mode is the starting path.** README opens with a 5-minute "two terminals, one repo"
  quickstart; GETTING-STARTED §3 "Start small: solo mode" (board + cross-verification, no seat).
  Team mode (seat + siblings) is labeled Advanced. kit-init's "Not now" answer routes to solo.
- **Git guard hook (opt-in):** `hooks/git-guard.sh`, PreToolUse on Bash. With the `.kit-hooks`
  marker and `git_guard: on` in ORCHESTRATION.md it refuses `git stash` (except list/show),
  `git add -A` / `--all` / `.` / `:/` / `-u` without paths, `git commit -a` / `--all`, and
  `git pull --rebase`, with the reason and the safe command. Shell-style tokenizer in POSIX awk
  (quotes, comments, heredocs, `$(...)`, `bash -c`), so text that merely mentions these isn't
  blocked. **On by default in team mode, off in solo mode:** kit-init sets `git_guard: on` when
  it starts a team (seat + siblings) and `off` on "Not now"; the template default is `off`.
- **`falsify` skill:** mutation-prove a test or guard can fail — commit GREEN first, prediction
  written before the run, anchored + diff-verified mutant, red observed unfiltered, byte-clean
  restore, re-green; scoring and mutant-design tables. Stack-agnostic.
- **Context-fill statusline (optional):** `scripts/statusline-ctx.sh` shows the real fill against
  the 350K / 400K marks (70% / 80% under a 500K window); green / yellow "self-report" / red
  "hand over". Copied by kit-init and bootstrap; enable via `templates/settings-snippets.md`.
- **Tests:** `bash tests/run.sh` — git guard (55 command cases under every awk found + end-to-end
  opt-in gating), statusline (bands, 200K marks, overrides), bootstrap (dry-run touches nothing,
  second run is a no-op, live files never overwritten).
- **Ported from two never-published local releases** (their 0.4.0 / 0.4.1 numbers were reused
  above for other work): `docs/EXAMPLE-SESSION.md` (an annotated 12-hour seat + 3 siblings
  session, including the seat's six mistakes); LESSONS 42–60 (enumeration as deliverable,
  per-hit verdicts, restore = clean AND fix present, wrong-reason mutants, hedges, knobs over
  etiquette, train coupling, fail-open client guards …); verifier hardening (rebuild
  enumerations, reproduce mutants, authorized exceptions, count deltas, false signals, compile
  to prove "output unchanged", mirror assertions, delta re-verify); verify-feature's
  contract-items table; orchestrate brief rules, push verification and train coupling.
- **`LICENSE`** (MIT — plugin.json already declared it). **`docs/GLOSSARY.md`**.
- Leak sweep: internal row ids removed from lesson provenance. CHANGELOG is now newest-first.

## 0.4.5 — 2026-09-29

- **Cross-platform session launcher.** `lib-launch.sh` detects the OS and terminal and picks a
  backend: `tmux` (already inside tmux — first, even on WSL or a desktop), `wsl-wt` /
  `wsl-conhost` (Windows + WSL, unchanged), `tmux-detached` over SSH, `macos-iterm` /
  `macos-terminal` (osascript), `gitbash-cmd` (Git Bash: `cmd.exe /c start`), `linux-<emulator>`
  (`$TERMINAL`, x-terminal-emulator, gnome-terminal, konsole, xfce4-terminal, kitty, alacritty,
  wezterm, foot, xterm — each with its own "run this command" syntax), `tmux-detached` when
  headless, else `manual` (prints the per-window commands, exits 2 — the old non-WSL behavior).
- Override precedence: `--terminal <backend>` flag > `terminal:` in the ORCHESTRATION.md `team:`
  block (template default `auto`) > auto-detect. `--terminal list` prints every backend and
  whether it is available here. A forced backend that is not available refuses a real launch
  (exit 64); `--dry-run` still shows its command lines.
- Every backend runs the same `cd <repo> && [nvm] && claude --name <Name> [mode] <prompt>`;
  launch-first-then-SIGTERM and the `pgrep -f "^claude --name <Name>( |$)"` fresh-process wait
  are unchanged (the pattern is valid for BSD pgrep on macOS too). Without pgrep (Git Bash)
  launches are reported unverified and `recycle-sibling.sh` never kills the old session.
- One quoting function per backend family; the WSL no-`;`/`"`/`'` rule (and the no-spaces repo
  path rule) now applies to WSL only. `--dry-run` prints the backend, why it was chosen, and the
  exact command per session.
- `kit-init`: no new question — the setup summary says "Windows will open via: <backend>";
  on `manual` it shows the commands instead of launching.
- Docs: GETTING-STARTED covers Windows (WSL), macOS, Linux and SSH/headless/tmux; README
  "What's inside"; ORCHESTRATION template `terminal:` key; orchestrate recycle row; the stale
  `v0.4.0` in bootstrap-project's commit message is now `vX` (the installed version).
- GETTING-STARTED: SendMessage / ListAgents are built into Claude Code (nothing to install) —
  update first, a one-line "list the other Claude sessions" check, and the board-only fallback.

## 0.4.4 — 2026-09-29

- **Optional worktree enforcement.** New `worktrees: advised | enforced` key in the
  ORCHESTRATION.md `team:` block (default `advised` — today's behavior: every session is
  instructed to use its own worktree, nothing blocks it).
- New PreToolUse hook `hooks/worktree-guard.sh` (Edit|Write|MultiEdit|NotebookEdit): with
  `worktrees: enforced` and the `.kit-hooks` marker, denies edits whose target resolves inside the
  MAIN checkout (first `git worktree list` entry), with a reason telling Claude to create or use its
  own worktree. Always allowed: linked worktrees, `docs/orchestration/**`, the log and status doc
  (paths from ORCHESTRATION.md → Docs), anything outside the repo. Any parse error allows; no
  `set -e`; no network; two git calls.
- `kit-init` step 7 asks a third question in the same `AskUserQuestion` ("Separate worktrees per
  session?" — Advised (Recommended) / Enforced), persists it to the `team:` block, and the
  end-of-setup summary states which one is active.
- Docs: GETTING-STARTED "Worktrees: advised vs enforced" (incl. shared-tree workflows, how to
  switch); README hook row; CLAUDE-section (marker v0.4.4) and orient Step 0 note the rule is
  instructed by default, enforced only if the repo opted in.

## 0.4.3 — 2026-09-29

- No orientation doc? The seat (or `kit-init`, or a lone session) asks ONCE how to learn the project:
  search the repo, use an outline the human provides (path or paste), or both (outline checked
  against the repo — the repo wins on facts). The doc it then writes means the question never repeats.
  Siblings never ask; they flag it to the seat.

## 0.4.2 — 2026-09-29

- `kit-init` writes a real `AI_CONTEXT.md` by surveying the repo (README, CLAUDE.md, manifests,
  directory tree, git history, one gate run) plus one question to the human, and seeds the first
  build-log entry — no template left behind.
- `orient` bootstrap mode: if the status doc is missing or still a template, orient from the
  project itself; the seat (or a lone session) writes the doc, siblings flag it in READY instead.

## 0.4.1 — 2026-09-29

- Per-repo by default: install docs now use `claude plugin install … --scope project`
  (or `--scope local`), so the kit is active only in the repos it's installed into.
- The SessionStart hook is opt-in per repo: it runs only where `docs/orchestration/.kit-hooks`
  exists (written by `kit-init`). A repo with its own board but no marker is never nudged.

## 0.4.0 — 2026-09-29

The seat + siblings upgrade: everything a single-session user needs to run one orchestrator
and 2+ builder sessions on one repo (Windows + WSL first-class).

- **`orchestrate` rewritten** (≤200 lines): seat banner + handover block, single-allocator
  table, row brief template (briefs by message, board = status), DAG with disjoint fences,
  READY-signal rosters (`ListAgents` = liveness only), hand-off verification by a SIBLING
  SESSION (no self-reads, no mutual pairs, report to the seat, DERIVED vs
  CONSISTENCY-CHECKED), a recommended never-builds validator seat, one-at-a-time reconcile
  with push-merges-immediately, wave-train deploys via ORCHESTRATION.md's vehicle, LOG slot,
  sibling lifecycle via `recycle-sibling.sh`, seat context self-check (350K/400K on 1M
  windows; 70%/80% on 200K), all human approvals routed through the seat.
- **Zero-setup team:** `start-team.sh` opens the seat (`Orca`, `/orchestration-kit:orchestrate`)
  and N siblings (`Sib1`.., `/orchestration-kit:orient`) each in its own window; skips names
  already running; names/count from flags > the overlay's optional `team:` block > defaults;
  `--dry-run`. Shares `lib-launch.sh` with `recycle-sibling.sh` so the two cannot drift.
- **Plugin-shipped SessionStart hook** (`hooks/hooks.json`, startup|clear): tells a fresh
  session to run `/orchestration-kit:orient` and send READY to an active seat; silent no-op
  (exit 0, no output) in repos without `docs/orchestration/AGENT_BOARD.md`. The v0.3.0
  settings-snippet hook is retired (remove it if you copied it).
- **Namespaced skill names everywhere** (`/orchestration-kit:<skill>`) — launch prompts, docs
  and cross-references use the form that resolves for a plugin install.
- **Institutional-memory scaffolding:** kit-init/bootstrap create `docs/AI_CONTEXT.md` and
  `docs/timeline/build-log.md` from templates if absent (paths in ORCHESTRATION.md → Docs);
  orient reads them; retro/orchestrate append to the log with Edit, never Write; lessons go to
  Claude Code's auto-memory (never generated by the kit).
- **New scripts** (kit-init + bootstrap copy them into `scripts/`, never overwriting):
  `ctx-fill.py` — real context fill from the transcript's usage block, refuses to guess the
  session, `--window` scaling; `recycle-sibling.sh` — launch-first-then-SIGTERM on
  Windows+WSL, auto-detects distro / main checkout / wt.exe, conhost fallback when Windows
  Terminal is absent, `--dry-run`, exits 2 with manual instructions elsewhere.
- **orient:** Step 0 gains fetch+rebase (not `pull --rebase`), gate-from-own-worktree,
  archive grep, approvals-via-seat; Step 7 READY signal format.
- **board:** shared-checkout write recipe (HEAD guard, `git diff HEAD --quiet`, add+commit
  as one command, immediate push), status-not-narrative, verbatim dated archives past ~60 KB.
- **reconcile / retro / kit-init / bootstrap:** HEAD guard + push merges immediately;
  "retro complete · fill" reply to the seat; scripts copied idempotently.
- **Templates:** AGENT_BOARD gains archive table, banner, roster, READY and handover shapes;
  ORCHESTRATION gains run-from, deploy-vehicle-for-trains, session names/marks, validator
  seat; CLAUDE-section v0.4.0 non-negotiables + context lifecycle.
- **docs/GETTING-STARTED.md** (new): install (2 commands) → one CMD window → `wsl` → `claude`
  → `/orchestration-kit:kit-init` → `bash scripts/start-team.sh`; "what you get" table;
  manual `--name` launches under Advanced. **LESSONS 28–41.**
- **Team launch from setup:** kit-init ends with ONE `AskUserQuestion` (start the team now —
  seat + 2 siblings / choose how many / not now; permission mode — Normal / Auto / Accept
  edits), then runs `start-team.sh` itself only on a yes (the Bash prompt is the final OK).
- **Permission modes:** `start-team.sh` and `recycle-sibling.sh` take
  `--mode normal|accept-edits|auto` → no flag / `--permission-mode acceptEdits` /
  `--permission-mode auto`. `start-team --mode` saves `permission_mode:` in the `team:` block;
  recycles reuse it (the seat's too). Dry-run prints the exact `claude` command per session.
  A permission-bypassing mode is deliberately not offered by the scripts.
- **"Change it any time — just ask Claude"** lines in kit-init's question and summary, both
  script headers, the ORCHESTRATION team block, and a GETTING-STARTED "Changing things later"
  section with example asks.
- **Memory starter scrubbed:** 6 personal-preference memories dropped (session style, UI-mockup
  habit, deploy cadence, blanket approval, branch/push policy, link formatting); the other 25
  genericized (no project names, tools, people or channels); INDEX rewritten.
- `recycle-sibling.sh` defaults the seat's prompt to `/orchestration-kit:orchestrate` when the
  name is the configured seat.
- Version note: `0.3.0` was already tagged, so this release is `0.4.0`.

## 0.3.0 — 2026-08-21

The orchestrated-autonomy port (from the origin project's pilot, 2026-08-20/21) + the
`bootstrap-project` super-init. New: orchestrate, bootstrap-project (+ scripts/bootstrap.sh,
idempotent + --dry-run), post-feature, generic team-agent templates (optional,
install-only-if-missing, user-level precedence), agnostic memory starter (31: 30 ratified + 1 canonical merge,
trust grants excluded), extras/backfill, settings-snippets template (SessionStart hook +
auto-compact off, one approval step), LESSONS 16–27. Refreshed: orient, reconcile, retro,
verify-feature, board, CLAUDE-section (v0.3.0 marker), verifier (model-pinned;
bypassPermissions demoted to an opt-in comment — trust grants never ship as defaults).

## 0.2.0 — 2026-08-08

- New skill: `retro` — the write-back half of `orient` (board close-out, lesson
  distillation with upstream-to-kit propagation, status-doc refresh, clean-handoff
  check). Without it, LESSONS.md had no trigger to accrete — the upgrade payload
  only grows if session-end prompts the write. (the maintainer's observation, night one.)

## 0.1.0 — 2026-08-08

Initial release, extracted from the origin project's multi-session workflow
(the 2026-08-08 three-session evening: ~15 workstreams, zero collisions).

- Board template + claim protocol (fences, statuses, committed edits, session tags).
- Project overlay model (`ORCHESTRATION.md`: gate, change classes, deploy, locked, hazards).
- Skills: kit-init, board, verify-feature, reconcile, orient.
- Agent: `verifier` (contract-only, read-only, four checks, structured verdict).
- LESSONS.md v1: 15 incident-backed rules, including the two added the night of
  extraction — never `git stash` in worktree agents (shared stash refs), and
  exclusive DEPLOY-row claims.
