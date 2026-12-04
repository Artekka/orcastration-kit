#!/usr/bin/env bash
# Tests for the stale-brief refusal in scripts/recycle-sibling.sh: a recycle whose prompt is `orient-brief <ROW>`,
# of a session that was started on that SAME row, is refused (exit 3) while docs/orchestration/briefs/<ROW>.md has
# had no commit since the old session started, because the fresh session would restart the row from the brief's
# old steps. A newer commit (the resume note), --brief-current, a different row, an old session started on no row,
# another prompt, no brief in git, or no old session: no refusal. --dry-run says which.
# Run: bash tests/recycle-brief.test.sh   Linux only (SKIP elsewhere). Every `claude` is a stand-in process.
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
SUITE=recycle-brief
. "$(dirname "$0")/inplace-harness.sh"
FORBID=(FAKE_TERM_MODE=forbid)

fake_claude() {  # <name> [start prompt]: a stand-in claude (argv as sibling-shell.sh starts one) with a plain child
  ( exec -a "claude --name $1 --model m ${2:-x}" bash -c 'sleep 120 & wait' ) </dev/null >/dev/null 2>&1 &
  FC=$!; disown "$FC"; PIDS+=("$FC")
  wait_for "fake claude $1" pgrep -f "^claude --name ${1}( |\$)"
  wait_for "its child" pgrep -P "$FC"
  local c; for c in $(pgrep -P "$FC"); do PIDS+=("$c"); CHILD=$c; done
}
stop_fake() { kill -KILL "$CHILD" "$FC" 2>/dev/null; }
brief_commit() {  # <row> <seconds ago>: commit a brief dated that many seconds back
  local when; when="@$(( $(date +%s) - $2 )) +0000"
  mkdir -p "$SB/repo/docs/orchestration/briefs"; echo "brief $RANDOM" >> "$SB/repo/docs/orchestration/briefs/$1.md"
  git -C "$SB/repo" add "docs/orchestration/briefs/$1.md"
  GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$SB/repo" -c user.name=t -c user.email=t@t commit -qm "brief $1"
}
P() { echo "/orcastration-kit:orient-brief $1"; }

# B1. The brief's newest commit is older than the session (the recorded break: the seat recycled without a resume note)
sandbox; n=$(nameFor B1); git -C "$SB/repo" init -q
brief_commit ROW-1 3600
fake_claude "$n" "$(P ROW-1)"
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-1)"
has "B1 dry run names the stale brief" "brief      ROW-1: no commit since '$n' started" "$OUT"
has "B1 dry run says a real run refuses" "refuses (exit 3) without --brief-current" "$OUT"
recycle "${FORBID[@]}" -- "$n" "$(P ROW-1)"
eq "B1 real run exits 3" 3 "$RC"
has "B1 says why" "has had no commit since its session started" "$ERR"
has "B1 says what to do" "resume note at the top of the brief" "$ERR"
alive "$FC" && ok || bad "B1 the old session was left running"
eq "B1 nothing launched" 0 "$(nlaunch)"

# B2. A chained dry run and real run (how a seat often calls it): the real one still refuses
recycle "${FORBID[@]}" -- "$n" "$(P ROW-1) you are lane B, start at its last section"
eq "B2 a prompt with more words after the row still refuses" 3 "$RC"

# B3. --brief-current: the brief already says where to resume, so no refusal
recycle "${FORBID[@]}" -- --dry-run --brief-current "$n" "$(P ROW-1)"
hasnt "B3 --brief-current: no refusal line" "no commit since" "$OUT"
has "B3 --brief-current: says so" "brief      ROW-1: --brief-current, not checked" "$OUT"
recycle "${FORBID[@]}" -- --brief-current "$n" "$(P ROW-1)"
hasnt "B3 --brief-current: not refused for the brief" "has had no commit since" "$ERR"

# B4. A resume note committed after the session started: current
sleep 2; brief_commit ROW-1 0
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-1)"
has "B4 a newer brief commit is current" "brief      ROW-1: current" "$OUT"
recycle "${FORBID[@]}" -- "$n" "$(P ROW-1)"
hasnt "B4 a newer brief commit: not refused" "has had no commit since" "$ERR"
stop_fake

# B5. Other prompts, a row with no brief in git, no old session: never refused for the brief
sandbox; n=$(nameFor B5); git -C "$SB/repo" init -q
brief_commit ROW-2 3600
fake_claude "$n" "$(P ROW-2)"
recycle "${FORBID[@]}" -- --dry-run "$n" "/orcastration-kit:orient"
hasnt "B5 plain orient: no brief line" "brief " "$OUT"
stop_fake
fake_claude "$n" "$(P ROW-NONE)"
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-NONE)"
hasnt "B5 a row with no brief in git: no refusal" "no commit since" "$OUT"
stop_fake
sandbox; n=$(nameFor B5b); git -C "$SB/repo" init -q
brief_commit ROW-3 3600
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-3)"
hasnt "B5 no old session (a first start): no refusal" "no commit since" "$OUT"
has "B5 a first start says so" "brief      ROW-3: first start, not checked" "$OUT"

# B6. The brief on origin's default branch counts, as orient-brief reads it there first
sandbox; n=$(nameFor B6); git -C "$SB/repo" init -q -b main
brief_commit ROW-4 3600
fake_claude "$n" "$(P ROW-4)"
sleep 2
git -C "$SB/repo" checkout -q -b side
brief_commit ROW-4 0
git -C "$SB/repo" update-ref refs/remotes/origin/main side
git -C "$SB/repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$SB/repo" checkout -q main
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-4)"
has "B6 a resume note pushed to origin's branch counts" "brief      ROW-4: current" "$OUT"
stop_fake

# B7. The same session moved onto a NEW row whose brief was written before it started: a new brief to it, no refusal
#     (the false alarm the first version had: a builder that finished row A, restarted onto row B's older brief)
sandbox; n=$(nameFor B7); git -C "$SB/repo" init -q
brief_commit ROW-A 7200; brief_commit ROW-B 3600
fake_claude "$n" "$(P ROW-A)"
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-B)"
has "B7 a new row is named and not checked" "brief      ROW-B: a new row for '$n' (was ROW-A), not checked" "$OUT"
recycle "${FORBID[@]}" -- "$n" "$(P ROW-B)"
hasnt "B7 a new row: not refused" "has had no commit since" "$ERR"
stop_fake

# B8. An old session started with no row in its prompt (plain orient, a row sent by message): not checked
sandbox; n=$(nameFor B8); git -C "$SB/repo" init -q
brief_commit ROW-C 3600
fake_claude "$n" "/orcastration-kit:orient"
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-C)"
has "B8 says why it is not checked" "brief      ROW-C: not checked ('$n' was not started on a row)" "$OUT"
recycle "${FORBID[@]}" -- "$n" "$(P ROW-C)"
hasnt "B8 not refused" "has had no commit since" "$ERR"
stop_fake

finish
