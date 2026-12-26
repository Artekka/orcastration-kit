#!/usr/bin/env bash
# scripts/run-all-suites.sh <logdir>: every kit suite on the tree it stands in, one log and one rc line a suite, a LAST line the
# caller can wait on, a "still running" line for a quiet suite, and a list of every process a suite left alive (found by a marker
# in the environment, never killed). Every case runs the wrapper against a sandbox tree of fake suites; no case bounds a running
# time: a quiet suite is held by a release file and the case waits for the EVENT (the line appears), then lets the suite go.
# Run: bash tests/run-all-suites.test.sh   (needs bash, ps; Linux /proc for the leftover cases)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2' got '$3'"; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
# the CI test job exports KIT_TEST_SKIP, and the wrapper itself exports KIT_TEST_ONLY and a marker to every suite: none may reach the sandbox runs
unset KIT_TEST_ONLY KIT_TEST_SKIP KIT_SUITE_RUN
SB="$(mktemp -d)"; PIDS=()
cleanup() { local p; for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null; done; rm -rf "$SB"; }
trap cleanup EXIT
mkdir -p "$SB/scripts" "$SB/tests" "$SB/bin"
cp "$ROOT/tests/run.sh" "$SB/tests/run.sh"
[ -f "$ROOT/scripts/run-all-suites.sh" ] && cp "$ROOT/scripts/run-all-suites.sh" "$SB/scripts/run-all-suites.sh"
W="$SB/scripts/run-all-suites.sh"
suite() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$SB/tests/$1.test.sh"; }
suite a 'echo "ran-a"; exit 0'
suite b 'echo "ran-b"; exit 0'
suite c 'echo "ran-c"; exit 0'
printf '#!/usr/bin/env bash\necho "hud-ran $*" >> "%s/hud.calls"\nexit "${HUD_RC:-0}"\n' "$SB" > "$SB/bin/claude"; chmod +x "$SB/bin/claude"
mkdir -p "$SB/plugins/status-hud"
run() {  # run <logdir> [env assignments...]: sets OUT (stdout+stderr) and RC
  local d="$1"; shift
  OUT="$(cd "$SB" && env "$@" bash scripts/run-all-suites.sh "$d" 2>&1)"; RC=$?
}
last() { printf '%s\n' "$OUT" | tail -n 1; }

# 1. usage: no folder, an unknown option, a missing selection name: exit 2, nothing runs
OUT="$(cd "$SB" && bash scripts/run-all-suites.sh 2>&1)"; RC=$?; eq "1 no folder: exit 2" 2 "$RC"; has "1 no folder: usage" "usage" "$OUT"
OUT="$(cd "$SB" && bash scripts/run-all-suites.sh --bogus "$SB/l0" 2>&1)"; RC=$?; eq "1 unknown option: exit 2" 2 "$RC"
run "$SB/l0" KIT_TEST_ONLY="typo.test.sh" PATH="$SB/bin:$PATH"; eq "1 a name that matches no suite: exit 2" 2 "$RC"; has "1 ...names it" "typo.test.sh" "$OUT"
run "$SB/l0" KIT_TEST_SKIP="a.test.sh b.test.sh c.test.sh" PATH="$SB/bin:$PATH"; eq "1 a selection with no suite left: exit 2" 2 "$RC"
case "$(last)" in "ALL SUITES GREEN"*) bad "1 a zero-suite selection printed a green verdict" ;; *) ok ;; esac

# 2. all green: one log and one rc line a suite, the last line, exit 0; the summary file equals what was printed
rm -f "$SB/hud.calls"
run "$SB/l1" PATH="$SB/bin:$PATH"
eq "2 exit 0" 0 "$RC"; eq "2 last line: ALL SUITES GREEN 4 of 4 (3 suites + the HUD suite)" "ALL SUITES GREEN 4 of 4" "$(last)"
for n in a b c; do has "2 the log of $n holds its output" "ran-$n" "$(cat "$SB/l1/$n.test.sh.log" 2>/dev/null)"; has "2 an rc line for $n" "$n.test.sh rc=0" "$OUT"; done
has "2 the HUD suite has its own rc line" "status-hud rc=0" "$OUT"
has "2 the HUD suite ran the way run.sh runs it" "hud-ran plugin test ../plugins/status-hud" "$(cat "$SB/hud.calls" 2>/dev/null)"
[ -s "$SB/l1/status-hud.log" ] || [ -e "$SB/l1/status-hud.log" ] && ok || bad "2 the HUD suite has no log"
eq "2 summary.txt equals the printed text" "$OUT" "$(cat "$SB/l1/summary.txt" 2>/dev/null)"

# 3. one red suite: the others still run, the last line names it, exit 1
suite b 'echo "ran-b"; echo "FAIL inside b"; exit 1'
run "$SB/l2" PATH="$SB/bin:$PATH"
eq "3 exit 1" 1 "$RC"; eq "3 last line names the red suite" "SUITES RED 1 of 4: b.test.sh" "$(last)"
has "3 its rc line" "b.test.sh rc=1" "$OUT"; has "3 c still ran after b" "c.test.sh rc=0" "$OUT"; has "3 b's log keeps the failure" "FAIL inside b" "$(cat "$SB/l2/b.test.sh.log")"
suite b 'echo "ran-b"; exit 0'

# 4. the HUD suite: red when its run is red; a SKIP line (not red, not counted) without the claude CLI and under a selection
run "$SB/l3" PATH="$SB/bin:$PATH" HUD_RC=1
eq "4 a red HUD run: exit 1" 1 "$RC"; eq "4 a red HUD run: named" "SUITES RED 1 of 4: status-hud" "$(last)"
NOCL="$SB/nobin"; mkdir -p "$NOCL"; for t in bash env sh dirname basename cat grep sed head tail tr sort ps date mkdir rm sleep kill cut awk wc printf seq mktemp tee; do p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$NOCL/$t"; done
OUT="$(cd "$SB" && env PATH="$NOCL" "$(command -v bash)" scripts/run-all-suites.sh "$SB/l4" 2>&1)"; RC=$?
eq "4 no claude CLI: exit 0" 0 "$RC"; has "4 no claude CLI: a SKIP line with the reason" "SKIP status-hud" "$OUT"; eq "4 no claude CLI: n counts the suites only" "ALL SUITES GREEN 3 of 3" "$(last)"
run "$SB/l5" PATH="$SB/bin:$PATH" KIT_TEST_ONLY="a.test.sh"; eq "4 a selection: only that suite" "ALL SUITES GREEN 1 of 1" "$(last)"; has "4 a selection skips the HUD suite, said out loud" "SKIP status-hud" "$OUT"
run "$SB/l6" PATH="$SB/bin:$PATH" KIT_TEST_SKIP="a.test.sh"; eq "4 SKIP a: three entries" "ALL SUITES GREEN 3 of 3" "$(last)"

# 5. a quiet suite gets "still running <name> <minutes> min" in the summary while it runs; the wrapper never ends it.
#    The suite blocks on a release file: the case waits for the EVENT (the line shows up), then releases it.
suite c 'echo started > "$HOLD_DIR/c.started"; while [ ! -e "$HOLD_DIR/release-c" ]; do sleep 0.05; done; echo "ran-c"; exit 0'
mkdir -p "$SB/hold"; rm -f "$SB/hold"/*
( cd "$SB" && env PATH="$SB/bin:$PATH" HOLD_DIR="$SB/hold" KIT_SUITE_QUIET_S=1 KIT_SUITE_TICK_S=0.2 KIT_SUITE_MINUTE_S=1 bash scripts/run-all-suites.sh "$SB/l7" > "$SB/l7.out" 2>&1 ) & wp=$!; PIDS+=("$wp")
seen=no; for _ in $(seq 1 600); do grep -Eq '^still running c\.test\.sh [0-9]+ min' "$SB/l7.out" 2>/dev/null && { seen=yes; break; }; sleep 0.1; done
eq "5 a quiet suite gets a still-running line (waited for the event)" yes "$seen"
kill -0 "$wp" 2>/dev/null && ok || bad "5 the wrapper ended while the quiet suite was held"
: > "$SB/hold/release-c"; wait "$wp"; RC=$?
eq "5 the held suite ended by itself (nobody killed it): green" 0 "$RC"; eq "5 last line" "ALL SUITES GREEN 4 of 4" "$(tail -n 1 "$SB/l7.out")"
has "5 the suite's own output is intact" "ran-c" "$(cat "$SB/l7/c.test.sh.log")"
suite c 'echo "ran-c"; exit 0'

# 6. leftovers: a process a suite started and left alive is found by the marker, listed with pid, age and command line, counted RED,
#    and NOT killed. A process with no marker (another session's) is never listed.
if [ -r /proc/self/environ ]; then
  suite c 'setsid sleep 301 </dev/null >/dev/null 2>&1 & echo $! > "$HOLD_DIR/left.pid"; echo "ran-c"; exit 0'
  env -u KIT_SUITE_RUN setsid sleep 302 </dev/null >/dev/null 2>&1 & OTHER=$!; PIDS+=("$OTHER")
  rm -f "$SB/hold"/*
  run "$SB/l8" PATH="$SB/bin:$PATH" HOLD_DIR="$SB/hold"
  eq "6 exit 1" 1 "$RC"; eq "6 last line: the leftover check is red, and counts as an entry (k never above n)" "SUITES RED 1 of 5: leftover-processes" "$(last)"
  LP="$(cat "$SB/hold/left.pid" 2>/dev/null)"; [ -n "$LP" ] && ok || bad "6 the suite never wrote its leftover pid"
  has "6 the leftover is listed by pid" "leftover pid $LP" "$OUT"; has "6 ...with its command line" "sleep 301" "$OUT"; has "6 ...and its age" " age " "$OUT"
  hasnt "6 a process without the marker is not listed" "sleep 302" "$OUT"; hasnt "6 the wrapper does not list itself" "run-all-suites.sh" "$(printf '%s\n' "$OUT" | grep '^leftover pid')"
  kill -0 "$LP" 2>/dev/null && ok || bad "6 the wrapper killed the leftover"
  kill "$LP" 2>/dev/null
  kill "$LP" 2>/dev/null
  # a red suite AND a leftover: two reds of five entries, never "2 of 4"
  suite b 'echo "FAIL inside b"; exit 1'
  suite c 'setsid sleep 303 </dev/null >/dev/null 2>&1 & echo $! > "$HOLD_DIR/left.pid"; exit 0'
  rm -f "$SB/hold"/*; run "$SB/l8b" PATH="$SB/bin:$PATH" HOLD_DIR="$SB/hold"
  eq "6 a red suite and a leftover: k of n with k never above n" "SUITES RED 2 of 5: b.test.sh, leftover-processes" "$(last)"
  kill "$(cat "$SB/hold/left.pid" 2>/dev/null)" 2>/dev/null
  suite b 'echo "ran-b"; exit 0'
  suite c 'echo "ran-c"; exit 0'
  # a clean run lists nothing
  run "$SB/l9" PATH="$SB/bin:$PATH"; eq "6 a clean run: green" "ALL SUITES GREEN 4 of 4" "$(last)"; hasnt "6 a clean run: no leftover line" "leftover pid" "$OUT"
else
  echo "skip leftover cases: no /proc"
fi

# 7. the marker reaches every suite and differs between two runs
suite c 'printf "%s\n" "${KIT_SUITE_RUN:-none}" > "$HOLD_DIR/marker.$$"; exit 0'
rm -f "$SB/hold"/*; run "$SB/l10" PATH="$SB/bin:$PATH" HOLD_DIR="$SB/hold"; m1="$(cat "$SB/hold"/marker.* 2>/dev/null)"
rm -f "$SB/hold"/*; run "$SB/l11" PATH="$SB/bin:$PATH" HOLD_DIR="$SB/hold"; m2="$(cat "$SB/hold"/marker.* 2>/dev/null)"
case "$m1" in ''|none) bad "7 the suite saw no KIT_SUITE_RUN" ;; *) ok ;; esac; [ "$m1" != "$m2" ] && ok || bad "7 two runs share one marker: $m1"

# 8. a suite that calls a helper it never defined ends 0 and looks green, but its checks never ran: its log holds "command not found" -> RED
suite c 'hasnt "x" "y"; echo "ran-c"; exit 0'
run "$SB/l12" PATH="$SB/bin:$PATH"
eq "8 exit 1" 1 "$RC"; eq "8 last line names the vacuous suite" "SUITES RED 1 of 4: c.test.sh" "$(last)"
has "8 says why" "RED: its log holds 'command not found'" "$OUT"; has "8 the suite's own summary line says RED (rc=0, then RED on the same line)" "c.test.sh rc=0 " "$OUT"
case "$(grep '^c.test.sh rc=' "$SB/l12/summary.txt")" in *" RED: "*) ok ;; *) bad "8 the summary line of c.test.sh does not say RED: $(cat "$SB/l12/summary.txt")" ;; esac
suite c 'hasnt "x" "y"; exit 1'
run "$SB/l13" PATH="$SB/bin:$PATH"; eq "8 a red suite with the same text is counted once" "SUITES RED 1 of 4: c.test.sh" "$(last)"
suite c 'echo "ran-c"; exit 0'
run "$SB/l14" PATH="$SB/bin:$PATH"; eq "8 a clean suite stays green" "ALL SUITES GREEN 4 of 4" "$(last)"

# 9. a path in KIT_TEST_ONLY is refused with the form it wants
run "$SB/l15" KIT_TEST_ONLY="tests/a.test.sh" PATH="$SB/bin:$PATH"; eq "9 a path: exit 2" 2 "$RC"
has "9 a path: the refusal names the form wanted" "give the bare file name, for example recycle-safety.test.sh" "$OUT"

echo "run-all-suites: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
