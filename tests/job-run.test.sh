#!/usr/bin/env bash
# Tests for scripts/job-run.sh (ORCA340-2417): one load-checked, hold-aware runner for long proofs, sims and probes that are not
# gates. Admission (job slots, load, memory, an admit command), one hold read before EACH start, start order, a time limit that
# counts RUNNING time only (a stopped group's clock pauses), a stop file, the process cap, progress and results.
# Run: bash tests/job-run.test.sh   (needs bash, flock, setsid, pgrep, ps)
# Mutants (each must turn the named case red; run by hand, see CHANGELOG):
#   M1 wall clock: add the tick to `used` even when the group is stopped            -> case 9 (a paused job is killed for frozen time)
#   M2 no limit: delete the `used >= limit` branch                                   -> case 8 (a hung running job outlives its limit)
#   M3 running ticket blocks its row: count run entries as older tickets             -> case 4 (two jobs of one row run one at a time)
#   M4 hold read once: read the hold files only when the ticket is taken            -> case 6 (a hold set after the wait began is ignored)
#   M5 no CONT before TERM: skip the SIGCONT at the limit                            -> case 8b (a stopped job survives its stop-file end)
#   M6 admit command ignored                                                         -> case 7
#   M7 memory floor ignored for a second job                                         -> case 5b
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; JR="$ROOT/scripts/job-run.sh"; GT="$ROOT/scripts/gate-throttle.sh"
for c in flock setsid pgrep ps timeout; do command -v "$c" >/dev/null 2>&1 || { echo "job-run: skipped (no $c)"; exit 0; }; done
TMP="$(mktemp -d)"; BG=()
cleanup() { for p in ${BG[@]+"${BG[@]}"}; do kill -KILL -- "-$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2' got '$3'"; }
has() { [ -e "$2" ] && ok || bad "$1: missing $2"; }
no()  { [ ! -e "$2" ] && ok || bad "$1: present $2"; }
# wait up to $2 s for file $1 to exist
waitfor() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt $(( ${2:-5} * 20 )) ]; do sleep 0.05; i=$((i+1)); done; [ -e "$1" ]; }
left() { pgrep -f -- "$1" | grep -vx "$$" | wc -l; }

export KIT_RUNTIME_DIR="$TMP/rt" JOB_POLL=0.1 JOB_TICK=0.2 JOB_KILL_GRACE=1 GATE_MAX_LOAD=1000000 KIT_CAPPED_NO_SYSTEMD=1 JOB_SLOTS=2
export KIT_DSTATE_COUNT_FILE="$TMP/dzero"; echo 0 > "$TMP/dzero"
export KIT_MEMINFO_FILE="$TMP/mem-high"; echo "MemAvailable:   20971520 kB" > "$KIT_MEMINFO_FILE"
export KIT_GATE_MIN_FREE_GB=0 GATE_ALLOW_SECOND_SLOT=1
unset KIT_JOB_HOLD_FILES KIT_JOB_ADMIT_CMD
W="$TMP/work"; mkdir -p "$W"; cd "$W" || exit 1
newrt() { rm -rf "$TMP/rt"; mkdir -p "$TMP/rt"; }
runjob() {  # runjob <name> <row> [extra job-run args]: background, own group
  local n="$1" r="$2"; shift 2
  setsid bash "$JR" --row "$r" "$@" -- bash -c "touch $TMP/$n.start; while [ ! -e $TMP/release-$n ] && [ ! -e $TMP/release-all ]; do sleep 0.05; done; touch $TMP/$n.end" > "$TMP/$n.out" 2>&1 &
  BG+=($!)
}
clean_marks() { rm -f "$TMP"/*.start "$TMP"/*.end "$TMP"/release-* "$TMP"/*.out; }

# ── 1. a plain command: output and exit code pass through; JOB_RESULTS_FILE and JOB_PROGRESS_FILE are set ──
newrt
out="$(bash "$JR" --row r1 -- bash -c 'echo hello; exit 7' 2>&1)"; rc=$?
eq "exit code passes through" 7 "$rc"; case "$out" in *hello*) ok ;; *) bad "output lost: $out" ;; esac
bash "$JR" --row r1 -- bash -c 'echo "$JOB_RESULTS_FILE" > '"$TMP"'/rf; echo "$JOB_PROGRESS_FILE" > '"$TMP"'/pf' >/dev/null 2>&1
[ -s "$TMP/rf" ] && [ -s "$TMP/pf" ] && ok || bad "the job gets JOB_RESULTS_FILE and JOB_PROGRESS_FILE"
bash "$JR" --row r1 --results "$TMP/res.txt" -- bash -c 'echo "$JOB_RESULTS_FILE" > '"$TMP"'/rf2' >/dev/null 2>&1
eq "--results names the results file" "$TMP/res.txt" "$(cat "$TMP/rf2" 2>/dev/null)"

# ── 2. usage errors: exit 2 ──
bash "$JR" >/dev/null 2>&1; eq "no command: exit 2" 2 "$?"
bash "$JR" --timeout x -- true >/dev/null 2>&1; eq "bad --timeout: exit 2" 2 "$?"
bash "$JR" --cap 0 -- true >/dev/null 2>&1; eq "bad --cap: exit 2" 2 "$?"

# ── 3. the job slot limit: one slot = the second job queues until the first ends ──
newrt; clean_marks; export JOB_SLOTS=1
runjob a r1; waitfor "$TMP/a.start" 5 && ok || bad "job a did not start"
runjob b r2; sleep 1; no "slots=1: the second job waits" "$TMP/b.start"
touch "$TMP/release-a"; waitfor "$TMP/b.start" 5 && ok || bad "job b never started after a ended"
touch "$TMP/release-b"; sleep 0.5; export JOB_SLOTS=2

# ── 4. job order: two jobs of ONE row with two free slots run at once (a running ticket never blocks its row) ──
newrt; clean_marks
runjob c1 rowx; runjob c2 rowx
waitfor "$TMP/c1.start" 5 && waitfor "$TMP/c2.start" 5 && ok || bad "two jobs of one row did not run at once"
no "both running, neither ended" "$TMP/c1.end"
touch "$TMP/release-all"; sleep 0.5
# ... and start order inside a row: with one slot the queue is first come, first served
newrt; clean_marks; export JOB_SLOTS=1
runjob o1 rowy; waitfor "$TMP/o1.start" 5; runjob o2 rowy; sleep 0.4; runjob o3 rowy; sleep 0.4
touch "$TMP/release-o1"; waitfor "$TMP/o2.start" 5 && ok || bad "o2 did not start next"
no "o3 is behind o2" "$TMP/o3.start"
touch "$TMP/release-o2"; waitfor "$TMP/o3.start" 5 && ok || bad "o3 did not start after o2"
touch "$TMP/release-all"; sleep 0.5; export JOB_SLOTS=2
# jobs of different rows share the slots
newrt; clean_marks
runjob d1 rowa; runjob d2 rowb
waitfor "$TMP/d1.start" 5 && waitfor "$TMP/d2.start" 5 && ok || bad "two rows did not share the two slots"
touch "$TMP/release-all"; sleep 0.5

# ── 5. load and memory admission, the throttle's own rule ──
newrt; clean_marks
echo "9.00 9.00 9.00 1/100 1" > "$TMP/loadavg"
KIT_LOADAVG_FILE="$TMP/loadavg" GATE_MAX_LOAD=4 runjob l1 r1; sleep 1; no "load 9 over max 4: queued" "$TMP/l1.start"
echo "1.00 1.00 1.00 1/100 1" > "$TMP/loadavg"; waitfor "$TMP/l1.start" 5 && ok || bad "load fell below max and the job did not start"
touch "$TMP/release-all"; sleep 0.5
# D-state sleepers do not count (loadavg minus the tasks still in D)
newrt; clean_marks
echo "9.00 9.00 9.00 1/100 1" > "$TMP/loadavg"; echo 8 > "$TMP/d8"
KIT_LOADAVG_FILE="$TMP/loadavg" KIT_DSTATE_COUNT_FILE="$TMP/d8" GATE_MAX_LOAD=4 runjob l2 r1
waitfor "$TMP/l2.start" 5 && ok || bad "load 9 minus 8 in D state is 1: the job should start"
touch "$TMP/release-all"; sleep 0.5
# memory: the FIRST job always starts; a second job needs the floor
newrt; clean_marks; echo "MemAvailable:   1048576 kB" > "$TMP/mem-low"
KIT_MEMINFO_FILE="$TMP/mem-low" runjob m1 r1; waitfor "$TMP/m1.start" 5 && ok || bad "5b: the first job starts under low memory"
KIT_MEMINFO_FILE="$TMP/mem-low" runjob m2 r2; sleep 1; no "5b: a second job waits under low memory" "$TMP/m2.start"
touch "$TMP/release-all"; sleep 0.5

# ── 5c. parity: the job rule and the throttle's rule admit or queue the same load/D-state fixtures ──
parity() {  # parity <label> <loadavg> <dcount> : each admits or not within 2 s
  echo "$2 $2 $2 1/100 1" > "$TMP/pl"; echo "$3" > "$TMP/pd"
  local g j
  KIT_LOADAVG_FILE="$TMP/pl" KIT_DSTATE_COUNT_FILE="$TMP/pd" GATE_MAX_LOAD=4 GATE_SLOTS=2 KIT_RUNTIME_DIR="$TMP/rt-g" GATE_POLL=0.1 timeout 2 bash "$GT" true >/dev/null 2>&1; g=$?
  KIT_LOADAVG_FILE="$TMP/pl" KIT_DSTATE_COUNT_FILE="$TMP/pd" GATE_MAX_LOAD=4 KIT_RUNTIME_DIR="$TMP/rt-j" timeout 2 bash "$JR" --row p -- true >/dev/null 2>&1; j=$?
  [ "$g" = 0 ] && g=admit || g=queue; [ "$j" = 0 ] && j=admit || j=queue
  eq "parity $1" "$g" "$j"
}
rm -rf "$TMP/rt-g" "$TMP/rt-j"; parity "low load" 1.00 0; parity "high load" 9.00 0; parity "high load, D-state offset" 9.00 8; parity "just under" 3.90 0; parity "at max" 4.00 0

# ── 6. the hold: read before EACH start, never a failure, the job just queues ──
newrt; clean_marks; export JOB_SLOTS=1
mkdir -p "$TMP/rt/hold-dir"
runjob h1 r1; waitfor "$TMP/h1.start" 5 && ok || bad "h1 did not start"
runjob h2 r1; sleep 0.5
# the hold appears AFTER h2 began waiting and BEFORE its slot frees: h2 must still not start
touch "$TMP/rt/hold"
touch "$TMP/release-h1"; sleep 1; no "a hold set during the wait blocks the start" "$TMP/h2.start"
case "$(cat "$TMP/h2.out" 2>/dev/null)" in *hold*) ok ;; *) bad "the queued job should say a hold is on: $(cat "$TMP/h2.out" 2>/dev/null)" ;; esac
rm -f "$TMP/rt/hold"; waitfor "$TMP/h2.start" 5 && ok || bad "the hold went and h2 did not start"
touch "$TMP/release-all"; sleep 0.5
# a configured hold path (one with a space in it) and the env list
newrt; clean_marks; mkdir -p "$TMP/with space"
KIT_JOB_HOLD_FILES="$TMP/with space/flag" runjob h3 r1 ; sleep 0.0
waitfor "$TMP/h3.start" 5 && ok || bad "no hold file present: the job starts"
touch "$TMP/release-all"; sleep 0.5; clean_marks
touch "$TMP/with space/flag"
KIT_JOB_HOLD_FILES="$TMP/nothing:$TMP/with space/flag" runjob h4 r1; sleep 1; no "a configured hold path (with a space) holds the job" "$TMP/h4.start"
rm -f "$TMP/with space/flag"; waitfor "$TMP/h4.start" 5 && ok || bad "configured hold removed: h4 should start"
touch "$TMP/release-all"; sleep 0.5; export JOB_SLOTS=2

# ── 7. the admit command: non-zero queues the job ──
newrt; clean_marks
KIT_JOB_ADMIT_CMD="test -f $TMP/admit-ok" runjob q1 r1; sleep 1; no "admit command non-zero: queued" "$TMP/q1.start"
touch "$TMP/admit-ok"; waitfor "$TMP/q1.start" 5 && ok || bad "admit command exits 0: the job should start"
touch "$TMP/release-all"; sleep 0.5; rm -f "$TMP/admit-ok"

# ── 8. the time limit counts RUNNING time: a hung running job dies at its limit, the whole group ──
newrt; M8="$TMP/m8"; mkdir -p "$M8"
t0=$SECONDS; bash "$JR" --row r1 --timeout 2 -- bash -c "bash -c 'sleep 41; true # $M8' & bash -c 'sleep 42; true # $M8' & wait" >/dev/null 2>&1; rc=$?
eq "a running job over its limit exits 124" 124 "$rc"
[ $(( SECONDS - t0 )) -le 9 ] && ok || bad "the limit took $(( SECONDS - t0 )) s (want about 2)"
sleep 0.3; eq "no sleep outlives the limit" 0 "$(left "$M8")"
# 8b. the stop file ends a job cleanly (exit 130), also a stopped one
newrt; M8b="$TMP/m8b"; mkdir -p "$M8b"
setsid bash "$JR" --row r1 --stop-file "$TMP/stopme" -- bash -c "trap 'touch $TMP/gotterm; exit 0' TERM; sleep 43 & wait; true # $M8b" >/dev/null 2>&1 & BG+=($!); sp=$!
sleep 1; pg8="$(cat "$TMP"/rt/jobs/run/*/pgid 2>/dev/null | head -n1)"; [ -n "$pg8" ] && kill -STOP -- "-$pg8" 2>/dev/null   # a STOPPED job must still end (CONT first)
sleep 0.5; touch "$TMP/stopme"; wait "$sp" 2>/dev/null; eq "a stop file ends the job: exit 130" 130 "$?"
sleep 0.3; eq "the stop file leaves no orphan" 0 "$(left "$M8b")"
has "8b: a STOPPED job got its TERM (CONT first), not only a KILL" "$TMP/gotterm"

# ── 9. a PAUSED job keeps its limit: frozen time does not count (the clock pauses with the group) ──
newrt; M9="$TMP/m9"; mkdir -p "$M9"; rm -f "$TMP/m9.done"
# the job needs about 1.5 s of RUNNING time; the limit is 3 s; it is frozen for 5 s of wall time
setsid bash "$JR" --row r9 --timeout 3 -- bash -c "for i in \$(seq 1 15); do sleep 0.1; done; touch $TMP/m9.done; true # $M9" > "$TMP/m9.out" 2>&1 &
BG+=($!); p9=$!
sleep 0.5
pout="$(bash "$JR" --pause --row r9 2>&1)"
case "$pout" in *paused*limit=3s*used=*) ok ;; *) bad "9: --pause prints each frozen job's limit and used time: '$pout'" ;; esac
sleep 5
kill -0 "$p9" 2>/dev/null && ok || bad "9: the paused job was killed for frozen time"
no "9: the paused job did not finish" "$TMP/m9.done"
bash "$JR" --resume --row r9 >/dev/null 2>&1
wait "$p9" 2>/dev/null; eq "9: after resume the job finishes, exit 0" 0 "$?"
has "9: it ran to the end" "$TMP/m9.done"
# a job paused BY HAND (SIGSTOP of its group) is also not charged: the same rule, no job-run involved
newrt; M9b="$TMP/m9b"; mkdir -p "$M9b"; rm -f "$TMP/m9b.done"
setsid bash "$JR" --row r9b --timeout 3 -- bash -c "for i in \$(seq 1 15); do sleep 0.1; done; touch $TMP/m9b.done; true # $M9b" > "$TMP/m9b.out" 2>&1 &
BG+=($!); p9b=$!; sleep 0.5
pg="$(cat "$TMP"/rt/jobs/run/*/pgid 2>/dev/null | head -n1)"
[ -n "$pg" ] && kill -STOP -- "-$pg" 2>/dev/null; sleep 5
kill -0 "$p9b" 2>/dev/null && ok || bad "9b: a group stopped by hand was killed for frozen time"
[ -n "$pg" ] && kill -CONT -- "-$pg" 2>/dev/null
wait "$p9b" 2>/dev/null; eq "9b: after a CONT the job finishes, exit 0" 0 "$?"

# ── 10. the process cap: a job that forks past --cap exits 125 ──
newrt
bash "$JR" --row r1 --cap 8 --timeout 20 -- bash -c 'for i in $(seq 1 40); do sleep 30 & done; wait' >/dev/null 2>&1; eq "cap passed: exit 125" 125 "$?"

# ── 11. progress after the first interval, rows and rate; results home ──
newrt
out="$(JOB_PROGRESS_AFTER=1 bash "$JR" --row r1 -- bash -c 'echo "rows=50 total=100" > "$JOB_PROGRESS_FILE"; sleep 2.5' 2>&1)"
case "$out" in *"rows 50 of 100"*"/s"*) ok ;; *) bad "11: progress line (rows, total, rate) missing: $out" ;; esac

# ── 12. a dead runner's entry does not hold a slot; --status names live jobs; --stop touches the stop files ──
newrt; clean_marks; export JOB_SLOTS=1
M12="$TMP/m12"; mkdir -p "$M12"
setsid bash "$JR" --row r12 -- bash -c "sleep 44; true # $M12" >/dev/null 2>&1 & BG+=($!); r12=$!
sleep 0.8
bash "$JR" --status 2>&1 | grep -q 'r12' && ok || bad "12: --status lists the running job"
kill -KILL "$r12" 2>/dev/null; sleep 0.3
for g in "$TMP"/rt/jobs/run/*/pgid; do [ -r "$g" ] && kill -KILL -- "-$(cat "$g")" 2>/dev/null; done
runjob z1 r13; waitfor "$TMP/z1.start" 5 && ok || bad "12: a dead runner's entry still holds the only slot"
bash "$JR" --stop --row r13 >/dev/null 2>&1; wait "${BG[-1]}" 2>/dev/null; eq "12: --stop ends my job: exit 130" 130 "$?"
export JOB_SLOTS=2
# a TERM to the runner takes its job group down with it
newrt; M12b="$TMP/m12b"; mkdir -p "$M12b"
setsid bash "$JR" --row r1 -- bash -c "sleep 45; true # $M12b" >/dev/null 2>&1 & BG+=($!); r12b=$!
sleep 0.8; kill -TERM "$r12b"; wait "$r12b" 2>/dev/null; sleep 0.5
eq "12: a TERM to the runner leaves no orphan" 0 "$(left "$M12b")"

echo "job-run: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
