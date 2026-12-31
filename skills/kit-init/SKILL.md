---
name: kit-init
description: Initialize a project for the multi-session orchestration workflow — scaffold the shared AGENT_BOARD, the ORCHESTRATION.md project overlay, the institutional-memory docs (AI_CONTEXT + build log), the session scripts (start-team, recycle-sibling, ctx-fill), and (with approval) the CLAUDE.md starter section. Use on any project adopting the orcastration-kit, when the user says "set up the board", "init the orchestration kit", "make this project multi-session ready". Idempotent — safe to re-run; never overwrites an existing file.
---

# kit-init

Scaffold a repo for the seat + siblings workflow. Sources: `${CLAUDE_PLUGIN_ROOT}/templates/` and `${CLAUDE_PLUGIN_ROOT}/scripts/`. **Every file is created only if missing** — an existing board, overlay, log, status doc or script is live state, never scaffolding.

A local clone of the kit may be far behind its origin. To change the kit itself, build in a fresh worktree off the kit origin branch, never in that clone.

## Steps

1. **Copy what's missing** (prints CREATE/SKIP per file):
   ```bash
   K="${CLAUDE_PLUGIN_ROOT}"
   # Named variables only: the skill loader replaces dollar-digit tokens in this file with the invocation's args.
   put() { if [ -e "$DST" ]; then echo "SKIP   $DST (exists)"; else mkdir -p "$(dirname "$DST")" && cp "$SRC" "$DST" && echo "CREATE $DST"; fi; }
   for p in templates/AGENT_BOARD.md:docs/orchestration/AGENT_BOARD.md \
            templates/ORCHESTRATION.md:docs/orchestration/ORCHESTRATION.md \
            templates/briefs/README.md:docs/orchestration/briefs/README.md \
            templates/briefs/_TEMPLATE.md:docs/orchestration/briefs/_TEMPLATE.md \
            templates/CLAUDE-slimness.md:docs/orchestration/CLAUDE-slimness.md \
            templates/AI_CONTEXT.md:docs/AI_CONTEXT.md \
            templates/build-log.md:docs/timeline/build-log.md; do
     SRC="$K/${p%%:*}" DST="${p#*:}" put
   done
   [ -e docs/orchestration/.kit-hooks ] || { printf '%s\n' "# opt-in marker: the orcastration-kit SessionStart hook runs only in repos carrying this file. Delete it to silence the hook." > docs/orchestration/.kit-hooks && echo "CREATE docs/orchestration/.kit-hooks"; }
   for f in lib-launch.sh lib-kit-home.sh start-team.sh recycle-sibling.sh where-to-run.sh where_to_run.py ctx-fill.py statusline-ctx.sh gate-throttle.sh quiet-mode.sh seat-merge.sh lib-waiting-tickets.sh lib-builder-worktree.sh pending-work.sh tmux-session.sh tmux/agents.tmux.conf sibling-shell.sh retro-worktrees.sh docker-cache-cap.sh gate-disk-guard.sh bottleneck-watch.sh lib-prompt-dialog.sh main-checkout-sync.sh sync-main-checkout.sh launched_window.py ctx_marks.py lib-model-tag.sh lib-git-retry.sh lib-conflict-markers.sh lib-mono-clock.sh lib-disk-sweep-launch.sh disk-sweep.sh disk-sweep-cron.sh fast-path.sh lib-fast-path.sh nightly-main.sh nightly-schedule.sh release-check.sh gate-priority.sh worktree-discard.sh lib-worktree-save.sh branch-ledger.sh branch_ledger.py mem-logger.sh lib-work.sh work-path.sh work-trees-poll.sh work-tree-remove.sh work-archive.sh live_session_cwds.py job-run.sh capped-run.sh lib-load-check.sh rule_census.py rule_enforce.py; do SRC="$K/scripts/$f" DST="scripts/$f" put; done
   chmod +x scripts/start-team.sh scripts/recycle-sibling.sh scripts/where-to-run.sh scripts/ctx-fill.py scripts/statusline-ctx.sh scripts/gate-throttle.sh scripts/quiet-mode.sh scripts/seat-merge.sh scripts/pending-work.sh scripts/tmux-session.sh scripts/sibling-shell.sh scripts/retro-worktrees.sh scripts/docker-cache-cap.sh scripts/gate-disk-guard.sh scripts/disk-sweep.sh scripts/disk-sweep-cron.sh scripts/fast-path.sh scripts/nightly-main.sh scripts/nightly-schedule.sh scripts/release-check.sh scripts/gate-priority.sh scripts/worktree-discard.sh scripts/bottleneck-watch.sh scripts/main-checkout-sync.sh scripts/sync-main-checkout.sh scripts/launched_window.py scripts/branch-ledger.sh scripts/mem-logger.sh scripts/work-path.sh scripts/work-trees-poll.sh scripts/work-tree-remove.sh scripts/work-archive.sh scripts/job-run.sh scripts/capped-run.sh scripts/rule_census.py
   ```
   **Rule census (0.26.0), on by default:** the `.kit-hooks` marker also turns on `rule-needs-check-guard`: a rule added to CLAUDE.md, a rules folder, a skill, a handover file or a feedback memory is refused unless the same write names its check (`enforced by: <file>`) or its build row (`enforcement row: <id>`). Tell the human in one line what it does and how to turn it off (`rule_checks: off` in the team block). Then run `python3 scripts/rule_census.py check` once: with no census yet it writes the first one (every rule `text`, nothing blocks), commit what it prints by explicit path; add that command to the project's gate or merge check so a new rule without a row fails (docs/RULE-CHECKS.md).
   If the overlay names different doc paths (ORCHESTRATION.md → Docs), use those instead.
   **Disk sweep (0.18.0), on by default:** the `.kit-hooks` marker also turns on the scheduled disk sweep. The SessionStart hook
   starts `disk-sweep-cron.sh` in the background at most once a day (and `gate-disk-guard.sh` starts it early under 50 GB free).
   Its first run is a dry run; the next session start shows the report. Tell the human in one line what was scheduled and the
   command that turns it off: `bash <kit>/scripts/disk-sweep.sh --off` (README "Disk sweep").
   **Fast path and the nightly run (on by default):** the kit skips checks you mark `[slow]` before a merge and runs everything in a
   nightly full run on main (README "Fast path and the nightly full run"). Tell the human in plain words what that trades (speed
   now, the slow suite's answer the next morning) and that one night of use in the project that grew it is not a measurement of
   theirs. Then ask ONCE: "Mark your full gate `[slow]` and schedule the nightly run (03:15 daily)?" Yes → add ` [slow]` to the full
   gate's `check:` line in `docs/orchestration/ORCHESTRATION.md` (confirm which line with the human; never guess) and run
   `bash scripts/nightly-schedule.sh install --apply`; no `crontab` on the machine → show the printed line and say to run it from
   another scheduler. No → leave the checks unmarked (nothing is skipped) and say the strict mode is `bash scripts/fast-path.sh off`.
   Existing project (copies of the scripts predate this): `put` never overwrites, so offer to replace an UNEDITED `scripts/seat-merge.sh`
   and `scripts/gate-throttle.sh` with the kit's (show `diff` first); an edited one stays and the human merges by hand.
   **Scripts copied on 0.16 (before the 0.17.0 id rename):** `put` never overwrites, so a project adopted on 0.16 keeps launch scripts whose default prompt is the 0.16 command prefix, which no longer exists, and copies of gate-throttle.sh, quiet-mode.sh and seat-merge.sh that write to the 0.16 state folder (a second throttle slot set when the 0.16 name's link is missing). List them with `bash "$K/scripts/kit-refresh.sh"` (read-only; `STALE` lines). Any → show the list and ask the human ONCE whether to refresh. Yes → `bash "$K/scripts/kit-refresh.sh" --apply`: it works on `scripts/` in the folder it runs from (a linked `scripts/` is refused, exit 3) and replaces only copies whose exact bytes are a kit 0.16 version (never a project-edited copy), that are regular files (no symlink, no second hard link, writable), and that the project's git tracks with no uncommitted change (so `git diff -- scripts/` shows the refresh and `git checkout -- <file>` undoes one); it creates any library they source that is missing (new untracked files: undo by deleting them) and prints `LEFT <file> (<reason>)` with the manual step for the rest (exit 3). Report each `REFRESH`/`CREATE`/`LEFT` line, stage the refreshed files with the CREATE paths, and show the human `git diff --stat -- scripts/`. Until then, pass the prompt explicitly (`recycle-sibling.sh <Name> /orcastration-kit:orient`).
2. **Fill the overlay** (only if just created) — infer candidates from the repo (`package.json` scripts, `Makefile`, CI config), then ASK the human to confirm: gate command + pass-proof line, never-run commands, deploy vehicle (or "none"), validator seat (optional), locked items. Never silently guess a gate. Leave the `team:` block at its defaults unless the human wants other names.
3. **Write AI_CONTEXT.md** (only if just created) — never leave it a template.
   **First ask, once — ONE `AskUserQuestion`:** "No orientation doc found. How should I learn this project?" → **Search the project (Recommended)** · **I'll give you an outline** (a file path, or paste it in your reply) · **Both — my outline first, then check it against the project**. With an outline: read it, treat it as the human's word on purpose/priorities, and verify its factual claims (paths, commands, versions) against the repo — the repo wins on facts, flag any mismatch. The doc you then write is the record, so this question never repeats.
   Survey (search path, or to check an outline):
   ```bash
   ls; cat README* CLAUDE.md 2>/dev/null | head -200      # purpose, setup, conventions
   ls package.json pyproject.toml Cargo.toml go.mod Makefile 2>/dev/null   # stack + scripts
   find . -maxdepth 2 -type d -not -path './.git*' -not -path '*/node_modules*' | head -60
   ls docs .github/workflows 2>/dev/null; git log --oneline -30; git tag --sort=-v:refname | head -3
   ```
   Fill EVERY section: version (tag/manifest), test count (one gate run, literal pass line), what works, in flight (open branches), architecture quick-ref (path → what it is), deferred work (TODO/FIXME hotspots, open issues if visible). Mark anything inferred-not-verified `(unverified)`. Ask the human ONE `AskUserQuestion` for what the repo can't tell you: top priority right now + working-style preferences (offer "skip"). Also append the first log entry: `Milestone 1 — <date>: adopted orcastration-kit (baseline: <version>, <test line>)`.
4. **CLAUDE.md section** — offer to append `templates/CLAUDE-section.md` (managed block `<!-- orcastration-kit vX -->`). Requires the human's yes; no CLAUDE.md → offer to create it with just this section. Marker already present → diff against the new template and propose the delta. The 0.16 marker spelling (opening `<!-- orchestration-kit vX -->`, closing `<!-- /orchestration-kit -->`) counts as present, and the delta rewrites both to the new ones (`<!-- orcastration-kit vX -->`, `<!-- /orcastration-kit -->`).
5. **Memory** — nothing to create. Claude Code makes its auto-memory (`~/.claude/projects/<slug>/memory/`) itself; `/orcastration-kit:retro` writes lessons there.
6. **Commit** — stage exactly the paths reported CREATE (never `git add -A`), `git commit -m "chore(orchestration): adopt orcastration-kit vX"`, `git push`.
6a. **Work folder (optional)** — the layout where a project keeps its own work trees, row folders and logs inside `.work/` (README, "v0.25.14"; ORCHESTRATION.md, `work_layout`). Show the dry run first: `bash "$K/scripts/work-init.sh"`; on a yes run `bash "$K/scripts/work-init.sh" --apply` (add `--refresh-old` only when the dry run named a kit-known old copy), then commit by explicit path what it printed (`.gitignore`, the new `scripts/` files). It never writes the team key: print its key line (`work_layout: enforced`) and leave turning it on to the owner. Never run it on a live project that has not agreed.
7. **Ask to start the team — ONE `AskUserQuestion` call, three questions.** Never run start-team without the answers.
   First detect the terminal backend (no question — shown in the summary; override later with `terminal:` in the team block):
   ```bash
   bash scripts/start-team.sh --dry-run --siblings 0 | grep -E '^(backend|reason) '   # backend + why it was picked
   ```

   **WSL without tmux** (the backend line says `wsl-wt` or `wsl-conhost` and `command -v tmux` finds nothing): before the questions, recommend tmux in one line: "Install tmux (recommended): sessions then recycle in place in one tmux window each, instead of a new Windows Terminal tab per recycle. Run `sudo apt install -y tmux` in your terminal, then say done." The human runs it (sudo asks for a password); on done, run the detection again (it now says `tmux-detached`). A no keeps tabs.

   | Q | Options (first = recommended) |
   |---|---|
   | "Start the team now? You can change the team size, names, permission mode or worktree setting at any time — just ask Claude to change it." | **Seat + 2 siblings (Recommended)** · **Choose how many** (follow up: 1–9) |
   | "Permission mode for the team's sessions?" | **Normal (Recommended)** — asks before risky actions (no flag) · **Auto** — `--permission-mode auto`: Claude Code's automatic permission checks decide instead of prompting · **Accept edits** — `--permission-mode acceptEdits`: file edits approved automatically, commands still ask |
   | "Separate worktrees per session? Sessions are instructed to use their own worktree either way; some workflows deliberately share one tree or file between agents, so enforcement is optional." | **Advised (Recommended)** — every session is told to use its own worktree, but nothing blocks it · **Enforced** — a hook blocks edits in the main checkout except board/log files |

   On a start answer, run it through Bash — say in one line first: "Your OK on the next Bash prompt is the final go-ahead to open the windows."
   ```bash
   bash scripts/start-team.sh --siblings <N> --mode <normal|auto|accept-edits>
   ```
   `--mode` is saved to the `team:` block (`permission_mode:`) so recycles reuse it — commit that change (explicit path). Backend `manual` (nothing here can open windows) → say so, and instead of launching show the per-window commands from `bash scripts/start-team.sh --siblings <N> --mode <mode> --dry-run` (`by hand` lines): one terminal each, in the repo. `tmux-detached` → also tell the human `tmux attach -t <session>` (the script prints it), and offer the one-word start for later (after a reboot tmux is gone): `bash scripts/tmux-session.sh --install-command orca --seat <Seat> --model '<seat model>' --prompt '/orcastration-kit:orchestrate'` (on WSL add `--install-windows`, so `orca` also works from a Windows terminal); `orca` then starts or reaches the session.
   **Platform check (say it before launching, from the dry run's `backend` line):** `gitbash-cmd` or `manual` → recycling cannot happen in place (no `pgrep`): each recycle opens a new window and the human closes the old one. `wsl-*` with a space or `;`/quote in the repo path → refused by the WSL launcher; move the repo to a plain path (`~/projects/<name>`). macOS → a seat self-recycle opens a new tab (no `setsid`). Claude Code older than the tested version (`claude --version`, GETTING-STARTED §0) → `claude update` first.
   Persist the worktree answer, and set the git guard **from the start answer — no question**: every start (seat + 1–9 siblings) → `git_guard: on` and `ctx_guard: on`. Then commit that path:
   ```bash
   C=docs/orchestration/ORCHESTRATION.md
   setkey() {  # KEY=<key> VAL=<value> setkey   (named variables: the skill loader eats dollar-digit tokens)
     if grep -Eq "^[[:space:]]+$KEY:" "$C"; then sed -i -E "s/^([[:space:]]+$KEY:[[:space:]]*).*/\1$VAL/" "$C"
     elif grep -q '^team:[[:space:]]*$' "$C"; then sed -i "/^team:[[:space:]]*\$/a\  $KEY:        $VAL" "$C"
     else printf '\nteam:\n  %s:        %s\n' "$KEY" "$VAL" >> "$C"; fi
   }
   KEY=worktrees VAL=<advised|enforced> setkey; KEY=git_guard VAL=on setkey; KEY=ctx_guard VAL=on setkey
   git add "$C" && git commit -m "chore(orchestration): worktrees + git_guard + ctx_guard settings"
   ```
   Both take effect at once: the plugin's PreToolUse hooks read the file on every call (only in repos with `.kit-hooks`).
8. **End-of-setup summary** (print it): files created/skipped · gate + deploy recorded · "Windows will open via: <backend> (change any time — just ask Claude)" (for `manual`: "Windows can't be opened automatically here — run these commands, one terminal each:" + the commands) · team started (names, mode) or the command to start it · "talk to the seat window; siblings report to it" · "Each session is instructed to work in its own worktree; this is [advised/enforced] — change it any time by asking Claude." (fill in the answer) · "Risky git commands (stash, add -A, commit -a, pull --rebase) are [blocked — on, set by kit-init when it starts the team; say "turn off the git guard" to relax it] — change it any time by asking Claude." · and this line verbatim: **"You can change any of this — team size, names, permission mode, gate or deploy commands — at any time. Just ask Claude to change it."**
9. **Status HUD (optional) — ONE `AskUserQuestion`**, after the summary: "Install the status HUD? It draws every session's context fill, model and activity (plus host load) above the seat's prompt. Change it any time — just ask Claude." → **No (Recommended)** · **Yes**. Put the answer in `HUD=` and run (it needs the `claude` CLI; it installs for the default account and every logged-in `~/.claude-acctN`, and shows the HUD only in the seat named in the `team:` block):
   ```bash
   HUD=<yes|no>
   if [ "$HUD" != yes ]; then echo "SKIP status HUD (not installed; say \"install the status HUD\" any time)"; else
     SEAT=$(sed -nE 's/^[[:space:]]+seat:[[:space:]]*([^[:space:]#]+).*/\1/p' docs/orchestration/ORCHESTRATION.md | head -1)
     QF="${KIT_RUNTIME_DIR:-$HOME/.orcastration-kit/runtime}/quiet-mode"
     VALS=$(printf '{"showForNames":"%s","quietModeFlagFile":"%s","quietModeOnCmd":"bash scripts/quiet-mode.sh on","quietModeOffCmd":"bash scripts/quiet-mode.sh off"}' "${SEAT:-Orca}" "$QF")
     for D in default "$HOME"/.claude-acct*; do
       # an extra account counts when logged in; macOS keeps logins in the Keychain, so there every dir counts
       if [ "$D" = default ]; then unset CLAUDE_CONFIG_DIR; SJ="$HOME/.claude/settings.json"; WHO="the default account"
       elif [ -d "$D" ] && { [ "$(uname -s)" = Darwin ] || [ -e "$D/.credentials.json" ]; }; then export CLAUDE_CONFIG_DIR="$D"; SJ="$D/settings.json"; WHO="$D"
       else continue; fi
       # a status HUD already loaded from a folder (CLAUDE_CODE_PLUGIN_DIRS, in this shell or that account's settings env)
       PD="$(grep -o '"CLAUDE_CODE_PLUGIN_DIRS"[^,}]*' "$SJ" 2>/dev/null) ${CLAUDE_CODE_PLUGIN_DIRS:-}"
       case "$PD" in *status-hud*)
         echo "SKIP status HUD for $WHO: a status HUD already loads there through CLAUDE_CODE_PLUGIN_DIRS (${PD# }); two copies would both draw and the configure step fails. Remove that entry from the settings env, then ask again."
         continue ;; esac
       if ! claude plugin install status-hud@artekka-kits --scope project; then
         echo "status HUD install FAILED for $WHO (claude's own message is above; tell the human)"
       elif ! printf '%s' "$VALS" | claude plugin configure status-hud@artekka-kits --values-stdin; then
         echo "status HUD installed for $WHO, but configuring it FAILED (claude's own message is above): the plugin is installed and runs with its defaults (its default showForNames is the seat name, so it draws only in the seat's window; set showForNames to your seat). Tell the human, and offer to retry: printf '%s' '$VALS' | claude plugin configure status-hud@artekka-kits --values-stdin${CLAUDE_CONFIG_DIR:+ (with CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR)}"
       else
         echo "status HUD installed for $WHO (shown in: ${SEAT:-Orca})"
       fi
     done
     unset CLAUDE_CONFIG_DIR
   fi
   ```
   On Yes, commit `.claude/settings.json` if the install changed it (explicit path), and tell the human: "The HUD appears in the seat's window from its next start; `/hud band`, `/hud pane` or `/hud off` switch it, `/hud quiet` toggles quiet mode."
10. **Interface (optional) — `AskUserQuestion`**, after the HUD step: "How do you want to watch and talk to your team? Change it any time — just ask Claude." → **CLI (Recommended)** — the terminals you already have; nothing changes · **Orcastration Station** — an optional desktop window (Windows with WSL) that shows every agent's chat and can type to one in tmux. On **Station**, ask ONE more question in plain text before running anything: "Where should the Station be installed? Give a folder on the Windows drive you want, as a WSL path (for example `/mnt/d/Apps/OrcastrationStation`)." Never suggest or assume a drive; wait for the answer. Put the answers in `IFACE=` and `FOLDER=` and run it from the plugin (the script is not copied into the project):
   ```bash
   IFACE=<cli|station>
   FOLDER=<the folder the human gave for a station answer; leave it empty for a cli answer>
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/station-interface.sh" "$IFACE" ${FOLDER:+--install-root "$FOLDER"}
   ```
   Show the human the script's output as it is. A `cli` answer writes nothing. A `station` answer sets `interface: station` in the overlay (commit that file by explicit path) and prints the two install commands, **prebuilt (the default, no Rust needed)** and **build from source**, with the folder filled in. Run no installer yourself: the human runs the one they pick.
11. **More machines or accounts (optional) — `AskUserQuestion`**, after the interface step: "Will you add an additional server (a second machine that runs sessions), additional Claude accounts, both, or neither? Change it any time — just ask Claude." → **Neither (Recommended for a first run)** · **An additional server** · **Additional accounts** · **Both**. On **Neither**, go on. There is no session cap either way: `scripts/where-to-run.sh` places each launch by CPU load and refuses it under a memory floor.
    - **An additional server:** ask ONE more question: "What operating system does that machine run?" → **Linux** · **Windows** · **macOS**. Then ask in plain text for its ssh address ("the user and address you would type after `ssh`, for example `you@192.168.1.20`"). Never guess an address.
      - **Linux (the easiest path; it works today):** the connection is ssh, and sessions there run in tmux. Print these steps with the address filled in, and run only the ones for THIS machine after a yes:
        ```bash
        # on the SECOND machine FIRST (the human runs these there): an ssh server (a fresh desktop install has none), then the tools
        sudo apt install -y openssh-server && sudo systemctl enable --now ssh
        sudo apt install -y tmux python3 git                   # or that system's own installer
        hostname -I                                            # its address, for <you@address>
        #   install Claude Code the same way as on this machine, run `claude` once and sign in
        git clone <the project's git address> <the same folder under the home folder as here>
        # on THIS machine
        [ -f ~/.ssh/id_ed25519 ] || ssh-keygen -t ed25519      # only if there is no key yet
        ssh-copy-id <you@address>                              # asks for that machine's password once
        bash scripts/where-to-run.sh --set-second <you@address>
        bash scripts/where-to-run.sh --check-second
        ```
        `--check-second` names every step that is still missing, in plain words (it tells "cannot reach the machine" apart from "no key"); repeat it until it says `ready`. Commit `docs/orchestration/ORCHESTRATION.md` by explicit path (the `second_host` line). Then tell the human: `bash scripts/recycle-sibling.sh <Name>` now picks the machine by load, `--host <you@address>` or `--here` names it, `bash scripts/where-to-run.sh --status` shows both, and `ssh <you@address>` then `tmux attach` opens the sessions there.
      - **Windows:** recommend WSL on that machine, then the Linux steps above inside WSL. Say plainly: a Windows machine without WSL is not supported, and WSL's default network (NAT) hides the WSL ssh server from other machines, so ONE of these two is needed first. Print both and let the human pick:
        ```powershell
        # in an administrator PowerShell on the Windows machine
        wsl --install                                          # only if WSL is not there yet; then restart
        # EASIEST (Windows 11 22H2 or newer): mirrored networking. WSL then answers on the Windows machine's own address.
        Add-Content "$env:USERPROFILE\.wslconfig" "[wsl2]`nnetworkingMode=mirrored"
        wsl --shutdown
        New-NetFirewallRule -DisplayName "WSL ssh" -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow
        # OR (Windows 10, or no mirrored mode): forward port 22 to WSL. The WSL address changes at a restart: run the first line again then.
        netsh interface portproxy add v4tov4 listenport=22 listenaddress=0.0.0.0 connectport=22 connectaddress=$(wsl hostname -I).Trim().Split()[0]
        New-NetFirewallRule -DisplayName "WSL ssh" -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow
        ```
        Inside WSL the ssh server is started with `sudo apt install -y openssh-server && sudo systemctl enable --now ssh` (the Linux steps do that). The ssh address is the Windows machine's address with the WSL user name.
      - **macOS:** say plainly that a Mac as the second machine is not supported yet (the load reading needs `/proc`); a Mac can be THIS machine only with every session on it. Write no `second_host`.
    - **Additional accounts:** follow `docs/MULTI-ACCOUNT.md` (a config folder per account, `claude` signed in once in each, `--account N` on the launch scripts). For an account that will be used on the second machine, the sign-in is done ON that machine.
    - **Both:** the server first, then the accounts.
12. **Offer the tour (last thing, whatever the HUD answer was)** — ask in plain text, one line: "Want the tour? `HOW-IT-WORKS.md` explains the whole loop in one diagram: the seat, the board, builders in their own worktrees, independent checks, trains, and every setting you can change." On Yes, give the link `https://github.com/Artekka/orcastration-kit/blob/main/HOW-IT-WORKS.md` (the same page ships as `docs/how-it-works.html` in the plugin) and summarize the loop in five lines. On No, say it stays linked from the README and `docs/GETTING-STARTED.md`.

## Rules

- Idempotent: never overwrite; re-running reports SKIP for everything that exists.
- The plugin ships its hooks itself — nothing to install in `.claude/settings.json`: SessionStart (fresh sessions are told to orient + send READY) PreToolUse `worktree-guard.sh` (a no-op unless `worktrees: enforced`) PreToolUse `git-guard.sh` on Bash (a no-op unless `git_guard: on`), and the context guard `ctx-guard.py` on PostToolUse + UserPromptSubmit (a no-op unless `ctx_guard: on`; needs `python3`). All run only in repos carrying `.kit-hooks`. The rule hook `rule-needs-check-guard` (PreToolUse on Write, Edit, MultiEdit) is on by default there (`rule_checks: off` turns it off; python3, fails open). The secrets guard (Read/Grep/Bash) is on as soon as ORCHESTRATION.md → Secrets lists a `never_read:` path; offer the human to list their key store there.
