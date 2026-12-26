#!/usr/bin/env bash
# Tests for scripts/job-run.sh: one load-checked, hold-aware runner for long proofs, sims and probes that are not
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
#   M8 a zombie counts as a running member -> case 13; M9 the pgid seam leaks into the job env -> case 14
#   M10 a stopped waiter still blocks the line -> case 15; M11 global FIFO, rows do not share -> case 16
#   M14 arrival order as the only tie-break (the row whose last start is oldest does not go first) -> case 16b
#   M12 admit command 126/127 queues forever -> case 17; M13 a hand stop is not named in --status -> case 9b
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
  local n="$1" r="$2" also_all="&& [ ! -e $TMP/release-all ]"; shift 2
  [ -z "${STAND_IN_IGNORE_ALL:-}" ] || also_all=""   # a stand-in that ignores release-all: a leak for the drain self-test
  setsid bash "$JR" --row "$r" "$@" -- bash -c "${STAND_IN_DELAY:+sleep $STAND_IN_DELAY; }touch $TMP/$n.start; while [ ! -e $TMP/release-$n ] $also_all; do sleep 0.05; done; touch $TMP/$n.end" > "$TMP/$n.out" 2>&1 &
  BG+=($!)
}
clean_marks() { rm -f "$TMP"/*.start "$TMP"/*.end "$TMP"/release-* "$TMP"/*.out; }

# Every case ends by draining: release all stand-in jobs, then WAIT until none of this file's stand-ins is alive. A fixed sleep let a
# job that a slow host admitted late outlive release-all (clean_marks deletes it) and hold the single slot of the NEXT case.
standins() { pgrep -f -- "touch $TMP/[a-z0-9]*\\.start"; }
drain() {
  touch "$TMP/release-all"; local i=0 p
  # poll the state, not the clock: the deadline (30 s) only bounds a real leak, which then FAILS below naming the pids (never killed here)
  while [ "$i" -lt "${DRAIN_POLLS:-600}" ] && [ -n "$(standins)" ]; do sleep 0.05; i=$((i+1)); done
  p="$(standins | tr '\n' ' ')"; p="${p% }"
  [ -z "$p" ] && ok || bad "drain: runners left alive: $p$(ps -o pid=,etime=,args= -p ${p// /,} 2>/dev/null | cut -c1-150 | sed 's/^/\n   /')"
}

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
drain
# ... and start order inside a row: with one slot the queue is first come, first served
newrt; clean_marks; export JOB_SLOTS=1
runjob o1 rowy; waitfor "$TMP/o1.start" 5; runjob o2 rowy; sleep 0.4; runjob o3 rowy; sleep 0.4
touch "$TMP/release-o1"; waitfor "$TMP/o2.start" 5 && ok || bad "o2 did not start next"
no "o3 is behind o2" "$TMP/o3.start"
touch "$TMP/release-o2"; waitfor "$TMP/o3.start" 5 && ok || bad "o3 did not start after o2"
drain; export JOB_SLOTS=2
# jobs of different rows share the slots
newrt; clean_marks
runjob d1 rowa; runjob d2 rowb
waitfor "$TMP/d1.start" 5 && waitfor "$TMP/d2.start" 5 && ok || bad "two rows did not share the two slots"
drain

# ── 5. load and memory admission, the throttle's own rule ──
newrt; clean_marks
echo "9.00 9.00 9.00 1/100 1" > "$TMP/loadavg"
KIT_LOADAVG_FILE="$TMP/loadavg" GATE_MAX_LOAD=4 runjob l1 r1; sleep 1; no "load 9 over max 4: queued" "$TMP/l1.start"
echo "1.00 1.00 1.00 1/100 1" > "$TMP/loadavg"; waitfor "$TMP/l1.start" 5 && ok || bad "load fell below max and the job did not start"
drain
# D-state sleepers do not count (loadavg minus the tasks still in D)
newrt; clean_marks
echo "9.00 9.00 9.00 1/100 1" > "$TMP/loadavg"; echo 8 > "$TMP/d8"
KIT_LOADAVG_FILE="$TMP/loadavg" KIT_DSTATE_COUNT_FILE="$TMP/d8" GATE_MAX_LOAD=4 runjob l2 r1
waitfor "$TMP/l2.start" 5 && ok || bad "load 9 minus 8 in D state is 1: the job should start"
drain
# memory: the FIRST job always starts; a second job needs the floor
newrt; clean_marks; echo "MemAvailable:   1048576 kB" > "$TMP/mem-low"
KIT_MEMINFO_FILE="$TMP/mem-low" runjob m1 r1; waitfor "$TMP/m1.start" 5 && ok || bad "5b: the first job starts under low memory"
KIT_MEMINFO_FILE="$TMP/mem-low" runjob m2 r2; sleep 1; no "5b: a second job waits under low memory" "$TMP/m2.start"
drain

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
drain
# a configured hold path (one with a space in it) and the env list
newrt; clean_marks; mkdir -p "$TMP/with space"
KIT_JOB_HOLD_FILES="$TMP/with space/flag" runjob h3 r1 ; sleep 0.0
waitfor "$TMP/h3.start" 5 && ok || bad "no hold file present: the job starts"
drain; clean_marks
touch "$TMP/with space/flag"
KIT_JOB_HOLD_FILES="$TMP/nothing:$TMP/with space/flag" runjob h4 r1; sleep 1; no "a configured hold path (with a space) holds the job" "$TMP/h4.start"
rm -f "$TMP/with space/flag"; waitfor "$TMP/h4.start" 5 && ok || bad "configured hold removed: h4 should start"
drain; export JOB_SLOTS=2

# ── 7. the admit command: non-zero queues the job ──
newrt; clean_marks
KIT_JOB_ADMIT_CMD="test -f $TMP/admit-ok" runjob q1 r1; sleep 1; no "admit command non-zero: queued" "$TMP/q1.start"
touch "$TMP/admit-ok"; waitfor "$TMP/q1.start" 5 && ok || bad "admit command exits 0: the job should start"
drain; rm -f "$TMP/admit-ok"

# ── 8. the time limit counts RUNNING time: a hung running job dies at its limit, the whole group ──
newrt; M8="$TMP/m8"; mkdir -p "$M8"
# The proof is the ORDER of events, not a clock (a bound on the limit's seconds is a bound on machine speed). One child logs "start", sleeps a
# finite 30 s and would log "done" only if nobody ended it, so a job without the limit (or with a larger one) ends by itself with "done" logged
# and the test goes red instead of hanging. The limit value stays pinned: --timeout 2 and the exit code 124.
rm -f "$M8/log"
# Exit 124 itself proves the job lived to its limit, so no "start" line is required (a kill before the child writes one cannot redden the
# case). The limit value is pinned by the message: "passed its 2s running-time limit".
bash "$JR" --row r1 --timeout 2 -- bash -c "bash -c 'echo start >> $M8/log; sleep 30 && echo done >> $M8/log; true # $M8' & bash -c 'sleep 41; true # $M8' & bash -c 'sleep 42; true # $M8' & wait" >/dev/null 2>"$M8/err"; rc=$?
eq "a running job over its limit exits 124" 124 "$rc"
grep -q 'passed its 2s running-time limit' "$M8/err" && ok || bad "the limit was not the given 2 s: $(head -c 200 "$M8/err")"
eq "a running job over its limit: no child ran to its end by itself (no done line)" 0 "$(grep -c '^done' "$M8/log" 2>/dev/null)"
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
bash "$JR" --status 2>&1 | grep -q 'stopped, not by a pause' && ok || bad "9b: --status names a group stopped by hand (LOW-7)"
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


# ── 13. HIGH-1: a zombie in a PAUSED group does not make the group look running: the clock still pauses ──
# `sleep 0.2 & exec sleep 2`: the child exits at 0.2 s and its (stopped) parent cannot reap it, so the group reads "Ts Z".
newrt; rm -f "$TMP/z13.done"
setsid bash "$JR" --row r13z --timeout 3 -- bash -c 'sleep 0.2 & exec sleep 2' > "$TMP/z13.out" 2>&1 &
BG+=($!); p13=$!; sleep 1
bash "$JR" --pause --row r13z >/dev/null 2>&1
sleep 6
kill -0 "$p13" 2>/dev/null && ok || bad "13: a paused job with a zombie in its group was killed for frozen time (limit 3 s, frozen 6 s)"
bash "$JR" --resume --row r13z >/dev/null 2>&1
wait "$p13" 2>/dev/null; eq "13: after resume the job finishes, exit 0" 0 "$?"

# ── 14. HIGH-2: the pgid seam never reaches the job: a job that runs capped-run.sh itself leaves the runner's group alone ──
newrt; rm -f "$TMP/outer.pid"
setsid bash "$JR" --row r14 --timeout 20 -- bash -c 'echo $$ > '"$TMP"'/outer.pid; exec bash '"$(printf %q "$ROOT")"'/scripts/capped-run.sh -- sleep 4' > "$TMP/n14.out" 2>&1 &
BG+=($!); p14=$!; waitfor "$TMP/outer.pid" 5; sleep 0.6
eq "14: the runner's group file still names the OUTER group" "$(cat "$TMP/outer.pid" 2>/dev/null)" "$(cat "$TMP"/rt/jobs/run/*/pgid 2>/dev/null | head -n1)"
bash "$JR" --pause --row r14 >/dev/null 2>&1; sleep 0.5
o14="$(cat "$TMP/outer.pid" 2>/dev/null)"; st14="$(cut -d' ' -f3 "/proc/$o14/stat" 2>/dev/null)"
eq "14: pause froze the OUTER process (the nested capped-run)" T "$st14"
bash "$JR" --resume --row r14 >/dev/null 2>&1
wait "$p14" 2>/dev/null; eq "14: the nested job finishes, exit 0" 0 "$?"
# and capped-run's own seam: the command it starts has no KIT_CAPPED_PGID_FILE in its environment
KIT_CAPPED_NO_SYSTEMD=1 KIT_CAPPED_PGID_FILE="$TMP/pg14" bash "$ROOT/scripts/capped-run.sh" -- bash -c 'echo "${KIT_CAPPED_PGID_FILE-unset}" > '"$TMP"'/env14' >/dev/null 2>&1
eq "14: the job's environment has no KIT_CAPPED_PGID_FILE" unset "$(cat "$TMP/env14" 2>/dev/null)"

# ── 15. MEDIUM-3: a waiter that is itself stopped (Ctrl-Z) does not block the line; continued, it takes its turn again ──
newrt; clean_marks; export JOB_SLOTS=1
runjob s1 r15; waitfor "$TMP/s1.start" 5
runjob w1 r15; w1pid="${BG[-1]}"; sleep 0.5
kill -STOP "$w1pid" 2>/dev/null
runjob w2 r15b; sleep 0.5
touch "$TMP/release-s1"
waitfor "$TMP/w2.start" 5 && ok || bad "15: a stopped waiter blocks every job behind it"
no "15: the stopped waiter has not started" "$TMP/w1.start"
touch "$TMP/release-w2"; sleep 0.5
kill -CONT "$w1pid" 2>/dev/null
waitfor "$TMP/w1.start" 5 && ok || bad "15: a continued waiter never took its turn"
drain; export JOB_SLOTS=2

# ── 16. MEDIUM-4: rows share the slots: a row with nothing running goes before a second job of a row that already runs ──
newrt; clean_marks
runjob fa1 rowA; runjob fa2 rowA; waitfor "$TMP/fa1.start" 5; waitfor "$TMP/fa2.start" 5
runjob fa3 rowA; sleep 0.4; runjob fb1 rowB; sleep 0.4
touch "$TMP/release-fa1"
waitfor "$TMP/fb1.start" 5 && ok || bad "16: B1 did not start at the first free slot"
no "16: the older A3 waits behind B1 (rowA already runs one)" "$TMP/fa3.start"
drain
waitfor "$TMP/fa3.start" 5 && ok || bad "16: A3 never started"
# arrival order still decides between rows that run the same number of jobs
newrt; clean_marks; export JOB_SLOTS=1
runjob ga1 rowA; waitfor "$TMP/ga1.start" 5; runjob gb1 rowB; sleep 0.4; runjob gc1 rowC; sleep 0.4
touch "$TMP/release-ga1"; waitfor "$TMP/gb1.start" 5 && ok || bad "16: ties go by arrival: B1 first"
no "16: C1 behind B1" "$TMP/gc1.start"
drain; export JOB_SLOTS=2

# ── 16b. the tie-break is the row whose last START is oldest (Vali6's shape at JOB_SLOTS=1): with one slot the busy row has 0 running
# at every decision, so the heads tie on running jobs; arrival order alone would be FIFO again and B1 would wait behind every A job ──
newrt; clean_marks; export JOB_SLOTS=1
runjob ha1 rowA; waitfor "$TMP/ha1.start" 5
runjob ha2 rowA; sleep 0.3; runjob ha3 rowA; sleep 0.3; runjob ha4 rowA; sleep 0.3; runjob hb1 rowB; sleep 0.4
touch "$TMP/release-ha1"
waitfor "$TMP/hb1.start" 5 && ok || bad "16b: B1 did not start at the next free slot after it arrived (arrival order alone is FIFO)"
no "16b: the older A2 waits behind B1 (rowA started last)" "$TMP/ha2.start"
touch "$TMP/release-hb1"; waitfor "$TMP/ha2.start" 5 && ok || bad "16b: A2 never started after B1"
drain; export JOB_SLOTS=2
# a row that never started a job counts as oldest, and rows that started equally long ago go by arrival
newrt; clean_marks; export JOB_SLOTS=1
runjob ia1 rowA; waitfor "$TMP/ia1.start" 5; runjob ib1 rowB; sleep 0.3; runjob ic1 rowC; sleep 0.3
touch "$TMP/release-ia1"; waitfor "$TMP/ib1.start" 5 && ok || bad "16b: two rows that never started: arrival order, B1 first"
no "16b: C1 behind B1" "$TMP/ic1.start"
touch "$TMP/release-ib1"; waitfor "$TMP/ic1.start" 5 && ok || bad "16b: C1 never started"
drain; export JOB_SLOTS=2

# ── 16c. a stand-in a slow host admits LATE must not outlive its case. The job below starts 1.5 s after it is admitted,
# which is later than the old fixed 0.5 s wait: the old teardown deleted release-all under it and the job held the next case's slot ──
newrt; clean_marks; export JOB_SLOTS=1
runjob za1 rowA; waitfor "$TMP/za1.start" 5
STAND_IN_DELAY=1.5 runjob za2 rowA; sleep 0.3
touch "$TMP/release-za1"
drain
export JOB_SLOTS=2

# ── 16d. drain must FAIL on a real leak (a check that cannot fail proves nothing): a stand-in that ignores release-all outlives
# a short deadline, and drain reports it, naming the pid ──
newrt; clean_marks; export JOB_SLOTS=1
STAND_IN_IGNORE_ALL=1 runjob la1 rowA; waitfor "$TMP/la1.start" 5
bad_def="$(declare -f bad)"; leak_seen=0; leak_msg=""; bad() { leak_seen=1; leak_msg="$*"; }
DRAIN_POLLS=10 drain
eval "$bad_def"
eq "16d drain fails on a runner that ignores release-all" 1 "$leak_seen"
case "$leak_msg" in *"runners left alive: "[0-9]*) ok ;; *) bad "16d the drain failure does not name the pid: $leak_msg" ;; esac
touch "$TMP/release-la1"; drain
export JOB_SLOTS=2

# ── 17. MEDIUM-5: an admit command that cannot run (127 not found, 126 not executable) fails open with a note ──
newrt; clean_marks
KIT_JOB_ADMIT_CMD="$TMP/no-such-admit-cmd" runjob ad1 r17; waitfor "$TMP/ad1.start" 5 && ok || bad "17: an admit command that does not exist queued the job forever"
case "$(cat "$TMP/ad1.out" 2>/dev/null)" in *"admit command"*) ok ;; *) bad "17: no note that the admit command could not run: $(cat "$TMP/ad1.out" 2>/dev/null)" ;; esac
drain
newrt; clean_marks; : > "$TMP/admit-noexec"
KIT_JOB_ADMIT_CMD="$TMP/admit-noexec" runjob ad2 r17; waitfor "$TMP/ad2.start" 5 && ok || bad "17: a non-executable admit command (126) queued the job forever"
drain

# ── 18. LOW-6: parity with the throttle on the default max, the D-state scan, an unreadable load, and the memory rule ──
cpus="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
parity_env() {  # parity_env <label> <loadavg-file> <extra env...>: both admit or both queue, all other seams default
  local label="$1" lf="$2"; shift 2
  local g j
  rm -rf "$TMP/rt-g" "$TMP/rt-j"
  env -u GATE_MAX_LOAD -u KIT_DSTATE_COUNT_FILE KIT_LOADAVG_FILE="$lf" KIT_DSTATE_GAP=0 "$@" GATE_SLOTS=2 KIT_RUNTIME_DIR="$TMP/rt-g" GATE_POLL=0.1 timeout 3 bash "$GT" true >/dev/null 2>&1; g=$?
  env -u GATE_MAX_LOAD -u KIT_DSTATE_COUNT_FILE KIT_LOADAVG_FILE="$lf" KIT_DSTATE_GAP=0 "$@" KIT_RUNTIME_DIR="$TMP/rt-j" timeout 3 bash "$JR" --row p -- true >/dev/null 2>&1; j=$?
  [ "$g" = 0 ] && g=admit || g=queue; [ "$j" = 0 ] && j=admit || j=queue
  eq "parity $label" "$g" "$j"; echo "$g" > "$TMP/last-parity"
}
lo="$(awk -v n="$cpus" 'BEGIN { printf "%.2f", n * 0.9 - 0.3 }')"; hi="$(awk -v n="$cpus" 'BEGIN { printf "%.2f", n * 0.9 + 0.3 }')"
echo "$lo 1 1 1/1 1" > "$TMP/pl-lo"; echo "$hi 1 1 1/1 1" > "$TMP/pl-hi"
mkdir -p "$TMP/emptyproc"   # no D-state tasks: the load verdict must not depend on this host's own D-state sleepers
parity_env "default max (CPUs x 0.9), just under" "$TMP/pl-lo" KIT_PROC_DIR="$TMP/emptyproc"; eq "parity: just under admits" admit "$(cat "$TMP/last-parity")"
parity_env "default max (CPUs x 0.9), just over" "$TMP/pl-hi" KIT_PROC_DIR="$TMP/emptyproc"; eq "parity: just over queues" queue "$(cat "$TMP/last-parity")"
# D-state scan on a stand-in /proc: 3 tasks in D state; load = max + 2, so the effective load is under the max only when the scan counts them
mkdir -p "$TMP/fproc" "$TMP/emptyproc"; for i in 1 2 3; do mkdir -p "$TMP/fproc/$i"; echo "$i (t) D 1 1 1 0 0" > "$TMP/fproc/$i/stat"; done
dl="$(awk -v n="$cpus" 'BEGIN { printf "%.2f", n * 0.9 + 2 }')"; echo "$dl 1 1 1/1 1" > "$TMP/pl-d"
parity_env "D-state scan (3 tasks in D)" "$TMP/pl-d" KIT_PROC_DIR="$TMP/fproc"; eq "parity: the D-state scan admits" admit "$(cat "$TMP/last-parity")"
parity_env "no D-state tasks, same load" "$TMP/pl-d" KIT_PROC_DIR="$TMP/emptyproc"; eq "parity: without D tasks the load queues" queue "$(cat "$TMP/last-parity")"
parity_env "unreadable load" "$TMP/no-such-loadavg" KIT_PROC_DIR="$TMP/emptyproc"; eq "parity: an unreadable load admits" admit "$(cat "$TMP/last-parity")"
# the memory rule: with one job already running, a second needs the floor, in both runners
memparity() {  # memparity <label> <meminfo-file>
  local m="$2" g j hp
  rm -rf "$TMP/rt-g" "$TMP/rt-j"
  KIT_MEMINFO_FILE="$m" GATE_SLOTS=2 KIT_RUNTIME_DIR="$TMP/rt-g" GATE_POLL=0.1 setsid bash "$GT" sleep 6 >/dev/null 2>&1 & hp=$!; sleep 0.8
  KIT_MEMINFO_FILE="$m" GATE_SLOTS=2 KIT_RUNTIME_DIR="$TMP/rt-g" GATE_POLL=0.1 timeout 2 bash "$GT" true >/dev/null 2>&1; g=$?
  kill -TERM -- "-$hp" 2>/dev/null; wait "$hp" 2>/dev/null
  KIT_MEMINFO_FILE="$m" KIT_RUNTIME_DIR="$TMP/rt-j" setsid bash "$JR" --row h -- sleep 6 >/dev/null 2>&1 & hp=$!; sleep 0.8
  KIT_MEMINFO_FILE="$m" KIT_RUNTIME_DIR="$TMP/rt-j" timeout 2 bash "$JR" --row q -- true >/dev/null 2>&1; j=$?
  kill -TERM -- "-$hp" 2>/dev/null; wait "$hp" 2>/dev/null
  [ "$g" = 0 ] && g=admit || g=queue; [ "$j" = 0 ] && j=admit || j=queue
  eq "parity $1" "$g" "$j"; echo "$g" > "$TMP/last-parity"
}
memparity "memory high, a job running" "$TMP/mem-high"; eq "parity: enough memory admits the second" admit "$(cat "$TMP/last-parity")"
memparity "memory low, a job running" "$TMP/mem-low"; eq "parity: low memory queues the second" queue "$(cat "$TMP/last-parity")"
sleep 1

# pin: no case ends with a fixed wait after release-all (the pattern is split so this line does not match itself)
# reads text on stdin; lines are joined, so a line break, a space before or after the semicolon, or && all count
old_teardowns() { tr '\n' ' ' | grep -oE 'release-all['"'"'"]?[[:space:]]*((;|&&|\|\|[[:space:]]*true[[:space:]]*;)[[:space:]]*)?sle''ep' | wc -l; }
eq "pin sample: the plain form is found" 1 "$(printf 'touch "$TMP/release-all"; %s 0.5\n' sle''ep | old_teardowns)"
eq "pin sample: a space before the semicolon is found" 1 "$(printf 'touch "$TMP/release-all" ; %s 0.5\n' sle''ep | old_teardowns)"
eq "pin sample: no space after the semicolon is found" 1 "$(printf 'touch "$TMP/release-all";%s 0.5\n' sle''ep | old_teardowns)"
eq "pin sample: a line break is found" 1 "$(printf 'touch "$TMP/release-all";\n  %s 0.5\n' sle''ep | old_teardowns)"
eq "pin sample: && is found" 1 "$(printf 'touch "$TMP/release-all" && %s 1\n' sle''ep | old_teardowns)"
eq "pin sample: single quotes are found" 1 "$(printf "touch '\$TMP/release-all'; %s 0.5\\n" sle''ep | old_teardowns)"
eq "pin sample: || true; is found" 1 "$(printf 'touch "$TMP/release-all" || true; %s 0.5\n' sle''ep | old_teardowns)"
eq "pin sample: a drain call is not found" 0 "$(printf 'drain\n' | old_teardowns)"
eq "no teardown is a release-all plus a fixed sleep" 0 "$(old_teardowns < "$ROOT/tests/job-run.test.sh")"

echo "job-run: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
