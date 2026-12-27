#!/usr/bin/env bash
# Tests for scripts/read-handoff.sh: the seat's READ hand-off check as ONE script (gate evidence names the sha, origin's branch is at
# it, the brief holds no result line, no verdict exists yet) with one verdict line and one exit code a step.
# Run: bash tests/read-handoff.test.sh      (needs bash, git; no network)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; RH="$ROOT/scripts/read-handoff.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export HOME="$TMP/home"; mkdir -p "$HOME"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
eq()    { [ "$2" = "$3" ] && ok || bad "$1: want '$2', got '$3'"; }
rh() {  # <args...>: runs in $SEAT; sets SO (stdout), SE (stderr), RC
  SO="$(cd "$SEAT" && bash "$RH" "$@" 2>"$TMP/rh.err")"; RC=$?; SE="$(cat "$TMP/rh.err")"
}
[ -f "$RH" ] && ok || bad "scripts/read-handoff.sh does not exist"

ORIGIN="$TMP/origin.git"; SEAT="$TMP/seat"; OTHER="$TMP/other"
git init -q --bare -b main "$ORIGIN"; git clone -q "$ORIGIN" "$SEAT" 2>/dev/null
EV="$TMP/ev"
mkdir -p "$SEAT/docs/orchestration/briefs"
printf '# board\n## 🎛 ORCHESTRATOR ACTIVE — **era-3 · Seat `[abc123]`**\n- row\n' > "$SEAT/docs/orchestration/AGENT_BOARD.md"
printf 'evidence dir:   %s/<YYYY>/<Month>/<row>/\n' "$EV" > "$SEAT/docs/orchestration/ORCHESTRATION.md"
printf '# S3-1 brief\nacceptance: the text\n' > "$SEAT/docs/orchestration/briefs/S3-1.md"
printf '# S3-2 brief\nGATE GREEN at 0123456789ab\n' > "$SEAT/docs/orchestration/briefs/S3-2.md"
git -C "$SEAT" add docs && git -C "$SEAT" commit -qm base && git -C "$SEAT" push -q origin main 2>/dev/null
git -C "$SEAT" switch -q -c b1; echo one > "$SEAT/one.txt"; git -C "$SEAT" add one.txt; git -C "$SEAT" commit -qm one
git -C "$SEAT" push -q origin b1 2>/dev/null; SHA="$(git -C "$SEAT" rev-parse HEAD)"; S10="${SHA:0:10}"; S12="${SHA:0:12}"
echo two > "$SEAT/two.txt"; git -C "$SEAT" add two.txt; git -C "$SEAT" commit -qm two; SHA2="$(git -C "$SEAT" rev-parse HEAD)"   # local only, never pushed
git -C "$SEAT" reset -q --hard "$SHA"
LOG="$TMP/gate.log"; printf 'Tests 12 passed (12)\nGATE GREEN at %s\n' "$SHA" > "$LOG"

# 1. usage: wrong argument count, a sha that is no commit here, an unknown option
rh; eq "usage: no arguments" 64 "$RC"; has "usage text on stderr" "usage:" "$SE"; eq "usage: stdout empty" "" "$SO"
rh b1 "$SHA"; eq "usage: two arguments" 64 "$RC"
rh b1 0000000000000000000000000000000000000000 S3-1; eq "usage: a sha that is no commit" 64 "$RC"
rh b1 "$SHA" S3-1 --bogus; eq "usage: an unknown option" 64 "$RC"
rh b1 "$SHA" S3-1 --log; eq "usage: --log without a file" 64 "$RC"

# 2. the happy path with a gate log: one OK line on stdout, nothing on stderr, exit 0; a short sha resolves
rh b1 "$SHA" S3-1 --log "$LOG"; eq "ok: exit" 0 "$RC"
has "ok: the one line" "read-handoff: OK S3-1 $S10 branch b1" "$SO"; has "ok: names the gate evidence" "gate: log names the sha" "$SO"
has "ok: contract clean" "contract clean" "$SO"; has "ok: no verdict yet" "no verdict yet" "$SO"; eq "ok: stderr empty" "" "$SE"
eq "ok: ONE line" 1 "$(printf '%s\n' "$SO" | wc -l | tr -d ' ')"
rh b1 "$S12" S3-1 --log "$LOG"; eq "ok: a short sha resolves" 0 "$RC"

# 3. no log and no configured check: NOT CHECKED is said IN the line, and the exit stays 0
rh b1 "$SHA" S3-1; eq "none configured: exit" 0 "$RC"; has "none configured: said in the line" "gate: NOT CHECKED (none configured)" "$SO"

# 4. gate evidence refusals (66): a log of another sha, an unreadable log, a red log, a log with no green line
printf 'GATE GREEN at %s\n' "$SHA2" > "$TMP/other.log"
rh b1 "$SHA" S3-1 --log "$TMP/other.log"; eq "log of another sha: exit" 66 "$RC"; has "log of another sha: REFUSED on stderr" "read-handoff: REFUSED gate" "$SE"; eq "log of another sha: stdout empty" "" "$SO"
rh b1 "$SHA" S3-1 --log "$TMP/no-such.log"; eq "unreadable log: exit" 66 "$RC"; has "unreadable log: says so" "cannot read" "$SE"
rh b1 "$SHA" S3-1 --log "$TMP"; eq "a folder as the log: exit" 66 "$RC"
printf 'GATE RED at %s\nTests 3 failed\n' "$SHA" > "$TMP/red.log"
rh b1 "$SHA" S3-1 --log "$TMP/red.log"; eq "red log: exit" 66 "$RC"
printf 'built %s and stopped\n' "$SHA" > "$TMP/nogreen.log"
rh b1 "$SHA" S3-1 --log "$TMP/nogreen.log"; eq "log with no green line: exit" 66 "$RC"
printf 'GATE GREEN at %s\nTests 3 failed\n' "$SHA" > "$TMP/mixed.log"
rh b1 "$SHA" S3-1 --log "$TMP/mixed.log"; eq "a green line AND a red line: exit" 66 "$RC"; has "mixed log: says red" "red line" "$SE"
# the throttle's log: a first line "SHA <sha>" and a last line "exit <rc>". (A) the SHA line names another commit and the sha is only
# mentioned elsewhere; (B) a last line "exit 1"; (C) a VOID line; (D) "Test Files 1 failed" beside "Tests 900 passed"; (E) a log with
# no SHA line that names only the 12-character prefix; (F) a REFUSED line
printf 'SHA %s\nbase %s\nTests 12 passed (12)\nexit 0\n' "$SHA2" "$SHA" > "$TMP/a.log"
rh b1 "$SHA" S3-1 --log "$TMP/a.log"; eq "A SHA line of another commit, the sha only mentioned: exit" 66 "$RC"; has "A names the SHA line" "SHA line" "$SE"
printf 'SHA %s\nTests 12 passed (12)\nexit 1\n' "$SHA" > "$TMP/b.log"
rh b1 "$SHA" S3-1 --log "$TMP/b.log"; eq "B last line exit 1: exit" 66 "$RC"; has "B names the exit" "exit 1" "$SE"
printf 'SHA %s\nVOID: the tree changed during the run\nTests 12 passed (12)\nexit 0\n' "$SHA" > "$TMP/c.log"
rh b1 "$SHA" S3-1 --log "$TMP/c.log"; eq "C a VOID line: exit" 66 "$RC"; has "C names VOID" "VOID" "$SE"
printf 'SHA %s\nTest Files  1 failed | 40 passed (41)\nTests  900 passed (900)\n' "$SHA" > "$TMP/d.log"
rh b1 "$SHA" S3-1 --log "$TMP/d.log"; eq "D Test Files 1 failed with Tests passed: exit" 66 "$RC"
printf 'SHA %s\nTest Files  41 passed (41)\nTests  900 passed (900)\nexit 0\n' "$SHA" > "$TMP/d2.log"
rh b1 "$SHA" S3-1 --log "$TMP/d2.log"; eq "D2 a full green throttle log (Test Files 0 failed, exit 0): ok" 0 "$RC"
printf 'Tests 12 passed (12)\nGATE GREEN at %s\n' "$S12" > "$TMP/e.log"
rh b1 "$SHA" S3-1 --log "$TMP/e.log"; eq "E no SHA line and only the 12-character prefix: exit" 66 "$RC"
printf 'SHA %s\nREFUSED: the gate would not start\nTests 12 passed (12)\nexit 0\n' "$SHA" > "$TMP/f.log"
rh b1 "$SHA" S3-1 --log "$TMP/f.log"; eq "F a REFUSED line: exit" 66 "$RC"
printf 'SHA %s\nTests 12 passed (12)\n' "$SHA" > "$TMP/g.log"
rh b1 "$SHA" S3-1 --log "$TMP/g.log"; eq "G a SHA line, green, no exit line yet: ok" 0 "$RC"
: > "$TMP/empty.log"; rh b1 "$SHA" S3-1 --log "$TMP/empty.log"; eq "empty log: exit" 66 "$RC"

# 5. a project's own check, called through the "receipt check:" key (never replaced): it gets the full sha and the branch
mkdir -p "$TMP/chk"; printf '#!/usr/bin/env bash\necho "stub got $1 $2"\nexit 0\n' > "$TMP/chk/pass.sh"
printf '#!/usr/bin/env bash\necho "stub says no"\nexit 7\n' > "$TMP/chk/fail.sh"
setchk() { printf 'evidence dir:   %s/<YYYY>/<Month>/<row>/\nreceipt check:  %s\n' "$EV" "$1" > "$SEAT/docs/orchestration/ORCHESTRATION.md"
           git -C "$SEAT" commit -qam "chk" 2>/dev/null; git -C "$SEAT" push -q origin HEAD:main 2>/dev/null; }
setchk "bash $TMP/chk/pass.sh"
rh b1 "$SHA" S3-1; eq "check passes: exit" 0 "$RC"; has "check passes: said in the line" "gate: receipt check passed" "$SO"; hasnt "check passes: not NOT CHECKED" "NOT CHECKED" "$SO"
setchk "bash $TMP/chk/fail.sh"
rh b1 "$SHA" S3-1; eq "check fails: exit" 66 "$RC"; has "check fails: its exit and words" "exit 7" "$SE"; has "check fails: its output" "stub says no" "$SE"
setchk "bash $TMP/chk/no-such-script.sh"
rh b1 "$SHA" S3-1; eq "check cannot run: a refusal, never a skip" 66 "$RC"
setchk "bash $TMP/chk/fail.sh"
rh b1 "$SHA" S3-1 --log "$LOG"; eq "check fails even with a good log: BOTH must pass" 66 "$RC"
printf 'evidence dir:   %s/<YYYY>/<Month>/<row>/\n' "$EV" > "$SEAT/docs/orchestration/ORCHESTRATION.md"; git -C "$SEAT" commit -qam "no chk" 2>/dev/null; git -C "$SEAT" push -q origin HEAD:main 2>/dev/null

# 5b. the receipt check runs under a time limit (READ_HANDOFF_CHECK_TIMEOUT_S, default 120): a hung check is a refusal at the limit
printf '#!/usr/bin/env bash\nsleep 30\nexit 0\n' > "$TMP/chk/hang.sh"; setchk "bash $TMP/chk/hang.sh"
t0=$(date +%s); READ_HANDOFF_CHECK_TIMEOUT_S=2 rh b1 "$SHA" S3-1; t1=$(date +%s)
eq "a hung check: refused (66)" 66 "$RC"; has "a hung check: says the limit" "time limit" "$SE"
[ $((t1 - t0)) -lt 15 ] && ok || bad "a hung check kept the script for $((t1 - t0)) s with a 2 s limit"
grep -q 'READ_HANDOFF_CHECK_TIMEOUT_S:-120' "$RH" && ok || bad "the default limit is not 120 s"
printf 'evidence dir:   %s/<YYYY>/<Month>/<row>/\n' "$EV" > "$SEAT/docs/orchestration/ORCHESTRATION.md"; git -C "$SEAT" commit -qam "no chk 2" 2>/dev/null; git -C "$SEAT" push -q origin HEAD:main 2>/dev/null

# 5c. a host with neither `timeout` nor `gtimeout` (macOS by default): the check still runs, a failure still refuses, a hung check is
# still ended at the limit with the same refusal. PATH holds every tool of the host except those two.
NB="$TMP/nobin"; mkdir -p "$NB"
for d in /usr/bin /bin; do for f in "$d"/*; do n="${f##*/}"; case "$n" in timeout|gtimeout) continue ;; esac; [ -e "$NB/$n" ] || ln -s "$f" "$NB/$n" 2>/dev/null; done; done
[ -z "$(PATH="$NB" command -v timeout gtimeout)" ] && ok || bad "5c: timeout or gtimeout is still on the test PATH"
setchk "bash $TMP/chk/pass.sh"
PATH="$NB" rh b1 "$SHA" S3-1; eq "5c no timeout: a passing check passes" 0 "$RC"; has "5c no timeout: said in the line" "gate: receipt check passed" "$SO"
setchk "bash $TMP/chk/fail.sh"
PATH="$NB" rh b1 "$SHA" S3-1; eq "5c no timeout: a failing check is refused" 66 "$RC"; has "5c no timeout: its exit" "exit 7" "$SE"
setchk "bash $TMP/chk/hang.sh"
t0=$(date +%s); PATH="$NB" READ_HANDOFF_CHECK_TIMEOUT_S=2 rh b1 "$SHA" S3-1; t1=$(date +%s)
eq "5c no timeout: a hung check is refused (66)" 66 "$RC"; has "5c no timeout: the limit is named, so the fallback returned 124" "time limit" "$SE"
[ $((t1 - t0)) -lt 15 ] && ok || bad "5c no timeout: a hung check kept the script for $((t1 - t0)) s with a 2 s limit"
printf 'evidence dir:   %s/<YYYY>/<Month>/<row>/\n' "$EV" > "$SEAT/docs/orchestration/ORCHESTRATION.md"; git -C "$SEAT" commit -qam "no chk 3" 2>/dev/null; git -C "$SEAT" push -q origin HEAD:main 2>/dev/null

# 5d. --brief <file>: the row's brief lives in ANOTHER repo (a kit row run from the kit tree, its brief in the project). The contract
# step reads that file and skips the lookup in this tree; a missing file is refused with its path; nothing is left in $TMPDIR.
mkdir -p "$TMP/other-brief" "$TMP/tmpd"; printf '# S9-9 brief\nacceptance: the text\n' > "$TMP/other-brief/S9-9.md"
printf '# S9-9 brief\nGATE GREEN at 0123456789ab\n' > "$TMP/other-brief/S9-9-bad.md"
rh b1 "$SHA" S9-9; eq "5d without --brief, a row with no brief in this repo: refused (65)" 65 "$RC"
TMPDIR="$TMP/tmpd" rh b1 "$SHA" S9-9 --brief "$TMP/other-brief/S9-9.md"; eq "5d --brief: the contract check reads the file (exit)" 0 "$RC"; has "5d --brief: contract clean" "contract clean" "$SO"
eq "5d --brief: no scratch folder left behind" "" "$(ls -A "$TMP/tmpd")"
TMPDIR="$TMP/tmpd" rh b1 "$SHA" S9-9 --brief "$TMP/other-brief/S9-9-bad.md"; eq "5d --brief: a result line in that file is refused (65)" 65 "$RC"; has "5d --brief: names the kind" "result line" "$SE"
eq "5d --brief, refused: no scratch folder left behind" "" "$(ls -A "$TMP/tmpd")"
rh b1 "$SHA" S9-9 --brief "$TMP/other-brief/no-such.md"; eq "5d --brief: a missing file is refused (65)" 65 "$RC"; has "5d --brief: the refusal names the path" "$TMP/other-brief/no-such.md" "$SE"
rh b1 "$SHA" S9-9 --brief; eq "5d --brief without a file: usage (64)" 64 "$RC"
SO="$(cd "$TMP/other-brief" && bash "$RH" -C "$SEAT" b1 "$SHA" S9-9 --brief S9-9.md 2>&1)"; RC=$?; eq "5d --brief with a relative path and -C" 0 "$RC"

# 6. origin (67 not at the sha or no branch, 68 cannot ask)
printf 'GATE GREEN at %s\n' "$SHA2" > "$TMP/g2.log"
rh b1 "$SHA2" S3-1 --log "$TMP/g2.log"; eq "origin's branch is at another sha: exit" 67 "$RC"; has "mismatch names the push" "git push origin" "$SE"
rh nobranch "$SHA" S3-1 --log "$LOG"; eq "no such branch on origin: exit" 67 "$RC"
READ_HANDOFF_REMOTE="$TMP/no-such-remote.git" rh b1 "$SHA" S3-1 --log "$LOG"; eq "origin cannot be asked: exit" 68 "$RC"; has "cannot ask: says so" "CANNOT ASK" "$SE"

# 7. the contract (65): a result line in the brief, and no brief at all
rh b1 "$SHA" S3-2 --log "$LOG"; eq "result line in the brief: exit" 65 "$RC"; has "result line: REFUSED contract" "read-handoff: REFUSED contract" "$SE"
rh b1 "$SHA" S3-404 --log "$LOG"; eq "no brief: exit" 65 "$RC"

# 8. a verdict already at the sha (3): the path is printed, it is not read twice
mkdir -p "$EV/$(date +%Y)/$(date +%B)/S3-1"; : > "$EV/$(date +%Y)/$(date +%B)/S3-1/verdict-$S12.md"
rh b1 "$SHA" S3-1 --log "$LOG"; eq "verdict exists: exit" 3 "$RC"; has "verdict exists: ALREADY READ and the path" "ALREADY READ S3-1 $S10" "$SO"; has "verdict exists: the file" "verdict-$S12.md" "$SO"
rm -f "$EV/$(date +%Y)/$(date +%B)/S3-1/verdict-$S12.md"

# 9. read only: no fetch into the project (no FETCH_HEAD, remote refs stay where they were), no write to the tree
git clone -q "$ORIGIN" "$OTHER" 2>/dev/null; git -C "$OTHER" switch -q main; echo late > "$OTHER/late.txt"; git -C "$OTHER" add late.txt; git -C "$OTHER" commit -qm late; git -C "$OTHER" push -q origin main 2>/dev/null
rm -f "$SEAT/.git/FETCH_HEAD"; before="$(git -C "$SEAT" for-each-ref; git -C "$SEAT" status --porcelain)"
rh b1 "$SHA" S3-1 --log "$LOG"; eq "read-only run: exit" 0 "$RC"
after="$(git -C "$SEAT" for-each-ref; git -C "$SEAT" status --porcelain)"
[ ! -e "$SEAT/.git/FETCH_HEAD" ] && ok || bad "read-only: a fetch ran (FETCH_HEAD exists)"
eq "read-only: refs and tree unchanged" "$before" "$after"

# 10. -C <repo>: run from another folder against the project
SO="$(cd "$TMP" && bash "$RH" -C "$SEAT" b1 "$SHA" S3-1 --log "$LOG" 2>&1)"; RC=$?; eq "-C: exit" 0 "$RC"; has "-C: the OK line" "read-handoff: OK S3-1" "$SO"

# 11. the header says a project's own check is called, not replaced
head -30 "$RH" | grep -q 'receipt check:' && ok || bad "header does not name the receipt check: key"
head -30 "$RH" | grep -qi 'not replaced' && ok || bad "header does not say the project's own check is not replaced"

# 12. a checkout far behind its upstream: ONE note on stderr (over 20 commits), nothing on stdout, no note at 20 or on a branch with no upstream
OLD="$TMP/old"; PUSHER="$TMP/pusher"
git clone -q "$ORIGIN" "$OLD" 2>/dev/null; git clone -q "$ORIGIN" "$PUSHER" 2>/dev/null
OLDSHA="$(git -C "$OLD" rev-parse HEAD)"
for i in $(seq 1 20); do git -C "$PUSHER" commit -q --allow-empty -m "n$i"; done
git -C "$PUSHER" push -q origin main 2>/dev/null; git -C "$OLD" fetch -q origin
SO="$(bash "$RH" -C "$OLD" main "$OLDSHA" S3-1 2>"$TMP/rh.err")"; RC=$?; SE="$(cat "$TMP/rh.err")"
hasnt "behind: 20 commits is no note" "commits behind its origin" "$SE"
git -C "$PUSHER" commit -q --allow-empty -m n21; git -C "$PUSHER" push -q origin main 2>/dev/null; git -C "$OLD" fetch -q origin
SO="$(bash "$RH" -C "$OLD" main "$OLDSHA" S3-1 2>"$TMP/rh.err")"; RC=$?; SE="$(cat "$TMP/rh.err")"
has "behind: 21 commits adds the note" "read-handoff: note: this checkout is 21 commits behind its origin; read and build in a fresh worktree off the origin, not here" "$SE"
hasnt "behind: the note is not on stdout" "commits behind" "$SO"
rh b1 "$SHA" S3-1 --log "$LOG"; hasnt "no upstream: no note" "commits behind its origin" "$SE"

echo "read-handoff: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
