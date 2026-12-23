---
name: retro
description: Close out a session on a kit-adopted project — the write-back half of /orcastration-kit:orient. Board rows updated and fences released, durable lessons written as memories/skills (invocation IS the approval), new lessons proposed upstream to the kit's LESSONS.md, status docs refreshed, work committed, deploy ensured (or handed to the active orchestrator), and a clean-handoff check so the next session can orient cold. Use when the human says "retro", "wrap up", "close out the session" — or when an active orchestrator orders "run /orcastration-kit:retro now".
---

# retro

Capture what would evaporate on `/clear`, AND leave the session committed, logged, and (when you own deploys) live. After this, a fresh `/orcastration-kit:orient` must reflect reality. Invocation is the standing approval — write, don't ask per-item.

## Steps

1. **Walk the conversation backwards.** Corrections → feedback memory (rule + why). Quiet confirmations a non-obvious approach worked → feedback memory. Sequences run ≥2× → skill candidate. Non-obvious repo facts / root-cause paths → reference memory. Human decisions not visible in code → memory. Memories go in Claude Code's auto-memory directory (`~/.claude/projects/<slug>/memory/`, one file per lesson + a one-line pointer in its `MEMORY.md`); Claude Code creates it — never commit memories to the repo. Bar: a memory is something a future agent gets *wrong or slow* without it; empty buckets are valid. UPDATE existing files over duplicating.
2. **Propose kit-worthy lessons upstream.** A lesson that holds on ANY project belongs in the kit's `docs/LESSONS.md` (terse numbered rule + one-line provenance) — that propagation is the kit's reason to exist. Project-only lessons stay in project memory.
3. **Board write-back.** Update every row you touched: status, verifier verdict, REAL gate lines, released fences. Close only rows whose FULL scope verifiably shipped (check reality — code + log + git — not the row's description). Sync any external task board both directions if the project uses one.
4. **Commit the session's work.** From your own worktree, explicit paths (never `git add -A` / `-a` / `.`, never `git stash`; a sibling's WIP may share the tree). Board edits via the `/orcastration-kit:board` shared-checkout recipe. Release notes for user-visible work per the project's convention. Append the log entry (ORCHESTRATION.md → Docs; default `docs/timeline/build-log.md`) with **Edit, never Write**, and refresh the status doc (default `docs/AI_CONTEXT.md`: Last refresh, version, test count, deferred) in the same pass — under a banner the seat owns the LOG slot, so hand it your entry instead. Verify the diff is append-only (`git diff <log> | grep -c '^-[^-]'` = 0) and factual before committing (LESSON 23).
4b. **Remove this session's merged worktrees.** `bash scripts/retro-worktrees.sh --prefix <this session's branch prefix, e.g. s5e307/> [--dry-run]`. It removes a worktree only when its branch is on origin/main and the tree is clean and idle (never `--force`, never the worktree it runs in; branch refs stay). Run it from a worktree that is not itself being removed; an empty prefix is refused. Keep its `retro-worktrees: removed N, kept M` line and each `kept … : <why>` for Step 6. A project without the script skips this step.
5. **Deploy — banner check FIRST.** If the board carries an `ORCHESTRATOR ACTIVE` banner and you are not the orchestrator: **skip deploying entirely**; hand reconciled-but-undeployed SHAs to the orchestrator (message + board note). Otherwise ensure HEAD is live per ORCHESTRATION.md's deploy vehicle and verify a marker from this session in the live artifact.
6. **Handshake close.** Final tight summary: memories/skills written, lessons proposed upstream, worktrees removed/kept (Step 4b counts), rows closed/flagged, commits, deploy status, leftover manual actions. If an orchestrator ordered this retro (or you self-reported at the prompt mark), first stop or wait out every background shell and subagent you started (a recycle SIGTERMs your session and kills or orphans them). Then (load the tool if needed: `ToolSearch` with `select:SendMessage`) **SendMessage the seat `retro complete · fill <ctx-fill current> · background: none` — only that reply makes your terminal safe to recycle** (LESSON 24). Something still running = say what and why instead of `none`. The seat then runs `scripts/recycle-sibling.sh <YourName>` (or tells the human to relaunch the terminal with an explicit `--model`); do not start new work after sending it.

## Reader mode

Use it when you are a READER (you started with `/orcastration-kit:orient-read`, or the seat orders "retro, reader mode"). A reader built nothing and holds no rows, so five steps would only re-read a long context for nothing. Do this and no more:

1. **One note.** Walk your session once. A correction, a falsify trick that worked or a root-cause path a future reader would get wrong or slow without it becomes ONE memory note (update an existing note over a new file). Nothing durable = no note; an empty note is valid. Skip steps 2, 3, 4, 5 above: no upstream lesson hunt, no board write-back (your verdict was already sent to the seat), no commit, no deploy.
2. **No worktree sweep, unless you made a worktree.** You read the diff in a throwaway worktree: if it still exists, remove it (`git worktree remove <dir>`; the Step 4b script needs a prefix a reader has none, so name the path). No worktree made = no sweep, no look.
3. **Message.** Stop or wait out anything you started (background shells, subagents), then `SendMessage` the seat `retro complete · fill <ctx-fill current> · background: none`, naming the one note (or "no note") and any path you kept and why. Do not start new work after sending it.

Builders and the seat keep the full retro above.

## When NOT to use
Mid-task, or right after `/orcastration-kit:orient` — nothing to look back on.
