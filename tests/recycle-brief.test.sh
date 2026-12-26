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

# B9. A brief launch needs its brief PUSHED: a prompt that starts with orient-brief or orient-read <ROW> is refused (exit 3) while
#     docs/orchestration/briefs/<ROW>.md is not on origin's default branch (fetched first). A session on another machine or
#     in another worktree reads the brief from origin; a recycle chained to a push that failed started on a missing brief.
sandbox; n=$(nameFor B9); git -C "$SB/repo" init -q -b main
git init -q --bare -b main "$SB/origin.git"; git -C "$SB/repo" remote add origin "$SB/origin.git"
brief_commit ROW-P 0; git -C "$SB/repo" push -q origin main; git -C "$SB/repo" remote set-head origin main >/dev/null 2>&1
brief_commit ROW-Q 0   # committed here, never pushed
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-Q)"
has "B9 dry run: an unpushed brief is named" "brief      ROW-Q: not on origin/main yet" "$OUT"
recycle "${FORBID[@]}" -- "$n" "$(P ROW-Q)"
eq "B9 an unpushed brief: exit 3" 3 "$RC"
has "B9 says the brief is not on origin" "docs/orchestration/briefs/ROW-Q.md is not on origin/main" "$ERR"
has "B9 says what to do" "push the brief" "$ERR"
eq "B9 nothing launched" 0 "$(nlaunch)"
recycle "${FORBID[@]}" -- "$n" "/orcastration-kit:orient-read ROW-Q"
eq "B9 an orient-read launch is checked too" 3 "$RC"
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-P)"
hasnt "B9 a pushed brief is not named as unpushed" "not on origin" "$OUT"
recycle "${FORBID[@]}" -- "$n" "$(P ROW-P)"
hasnt "B9 a pushed brief: not refused" "is not on origin" "$ERR"
recycle "${FORBID[@]}" -- "$n" "please read /orcastration-kit:orient-brief ROW-Q later"
hasnt "B9 prose that names the command mid-text is no brief launch" "is not on origin" "$ERR"
recycle "${FORBID[@]}" RECYCLE_BRIEF_REASON="the brief travels in the message" -- "$n" "$(P ROW-Q)"
hasnt "B9 RECYCLE_BRIEF_REASON lets it pass" "refusing" "$ERR"
has "B9 and says it passed on the stated reason" "allowed on the stated reason: the brief travels in the message" "$ERR"
# the push lands on origin after this repo's last fetch: the check fetches first, so it passes
git clone -q "$SB/origin.git" "$SB/other" && cp "$SB/repo/docs/orchestration/briefs/ROW-Q.md" "$SB/other/docs/orchestration/briefs/" \
  && git -C "$SB/other" add docs/orchestration/briefs/ROW-Q.md && git -C "$SB/other" -c user.name=t -c user.email=t@t commit -qm q \
  && git -C "$SB/other" push -q origin main
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-Q)"
hasnt "B9 a brief pushed from elsewhere is seen after the fetch" "not on origin" "$OUT"

# B10. The staleness check reads origin's newest brief commit AFTER the fetch: a checkout that is behind origin (a second machine's
#      shared checkout) must not refuse a brief that origin already has a resume note for. A fetch that fails keeps the old
#      judgment (the last fetched origin) and says so: an error never lets a stale brief through and never blocks more than before.
sandbox; n=$(nameFor B10); git -C "$SB/repo" init -q -b main
git init -q --bare -b main "$SB/origin.git"; git -C "$SB/repo" remote add origin "$SB/origin.git"
brief_commit ROW-S 3600; git -C "$SB/repo" push -q origin main; git -C "$SB/repo" remote set-head origin main >/dev/null 2>&1
OLD10="$(git -C "$SB/repo" rev-parse origin/main)"
fake_claude "$n" "$(P ROW-S)"
sleep 2
git clone -q "$SB/origin.git" "$SB/other" && echo "resume note" >> "$SB/other/docs/orchestration/briefs/ROW-S.md" \
  && git -C "$SB/other" add docs/orchestration/briefs/ROW-S.md && git -C "$SB/other" -c user.name=t -c user.email=t@t commit -qm note \
  && git -C "$SB/other" push -q origin main
recycle "${FORBID[@]}" -- --dry-run "$n" "$(P ROW-S)"
has "B10 a resume note that only origin has (checkout behind): the brief is current" "brief      ROW-S: current" "$OUT"
git -C "$SB/repo" update-ref refs/remotes/origin/main "$OLD10"   # behind again (the dry run's fetch caught it up)
recycle "${FORBID[@]}" -- "$n" "$(P ROW-S)"
hasnt "B10 ...and a real run is not refused for it" "has had no commit since" "$ERR"
git -C "$SB/repo" update-ref refs/remotes/origin/main "$OLD10"   # behind again
mv "$SB/origin.git" "$SB/origin.gone"
recycle "${FORBID[@]}" -- "$n" "$(P ROW-S)"
eq "B10 the fetch fails: the last fetched origin is judged (stale: exit 3)" 3 "$RC"
has "B10 ...with the stale-brief text" "has had no commit since its session started" "$ERR"
has "B10 ...and the failed fetch is named" "the fetch failed" "$ERR"
stop_fake

finish
