#!/usr/bin/env bash
# Tests for gate-throttle.sh DEPLOY MODE and the reuse-check hook, ported from a project that has run them daily:
#   a priority gate that runs confines every OTHER running gate's tree to a CPU subset (taskset; affinity is reversible, nice is
#   not), holds new normal gates, never signals anyone, and gives each process back its OWN recorded mask on exit, on a dead owner
#   (monitor) and at the next throttle start (a SIGKILLed release gate cannot leave anything confined).
#   GATE_REUSE_CHECK / gate_reuse_check: ask first whether the tree already has a green record; a hit exits 0 without queueing.
# The base behavior stays in tests/gate-throttle.test.sh and tests/gate-throttle-port.test.sh.
# Run: bash tests/gate-throttle-deploy.test.sh   (needs bash, flock, timeout, taskset; the mask cases need 4+ CPUs)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
# the disk guard (scripts/gate-disk-guard.sh) refuses under 20 GB free: this suite is about throttling, not disk, so it must not turn red on a full host
export KIT_GATE_MIN_FREE_GB=0
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; GT="$ROOT/scripts/gate-throttle.sh"; QM="$ROOT/scripts/quiet-mode.sh"
command -v flock >/dev/null 2>&1 || { echo "gate-throttle-deploy: skipped (no flock)"; exit 0; }
command -v timeout >/dev/null 2>&1 || { echo "gate-throttle-deploy: skipped (no timeout)"; exit 0; }
command -v taskset >/dev/null 2>&1 || { echo "gate-throttle-deploy: skipped (no taskset)"; exit 0; }
TMP="$(mktemp -d)"; PIDS=(); STRAYS=()
cleanup() {
  local p
  for p in ${PIDS[@]+"${PIDS[@]}"} ${STRAYS[@]+"${STRAYS[@]}"}; do kill "$p" 2>/dev/null; done
  wait 2>/dev/null; rm -rf "$TMP"
}
trap cleanup EXIT
export KIT_RUNTIME_DIR="$TMP/rt" GATE_POLL=0.1 GATE_MAX_LOAD=1000000 GATE_SLOTS=2 KIT_DEPLOY_POLL=0.3 GATE_DEPLOY_OTHERS_PCT=25
unset GATE_ALLOW_SECOND_SLOT GATE_WORKERS KIT_CPUS KIT_CPUS_ALL GATE_REUSE_CHECK
echo 0 > "$TMP/dzero"; export KIT_DSTATE_COUNT_FILE="$TMP/dzero"
RT="$KIT_RUNTIME_DIR"; ACTIVE="$RT/deploy-mode/active"
NPROC="$(nproc)"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
eq()    { [ "$2" = "$3" ] && ok || bad "$1: want '$2' got '$3'"; }
mask()  { taskset -p "$1" 2>/dev/null | sed 's/.*: //'; }
until_() {  # <seconds> <command...>: poll until it succeeds
  local n=$(( $1 * 10 )) i=0; shift
  while ! "$@" 2>/dev/null; do i=$((i+1)); [ "$i" -gt "$n" ] && return 1; sleep 0.1; done; return 0
}
fileset() { [ -s "$1" ]; }
exists() { [ -e "$1" ]; }
gone() { [ ! -e "$1" ]; }
differs() { [ "$(mask "$1")" != "$2" ]; }
equals() { [ "$(mask "$1")" = "$2" ]; }
# Nothing of an earlier case may outlive it: a killed priority throttle's monitor kept polling for a poll period and then wrote to
# the NEXT case's state (it flaked "a malformed online list never confined" about 1 run in 3 on a loaded host). So reset() waits
# until no process mentions this run's private $TMP path, and every reset gets a fresh runtime dir (nothing shared by name).
gone_all() { ! pgrep -f -- "$TMP/" >/dev/null 2>&1; }
RTN=0
reset() {
  local p; for p in ${PIDS[@]+"${PIDS[@]}"} ${STRAYS[@]+"${STRAYS[@]}"}; do kill "$p" 2>/dev/null; done; wait 2>/dev/null
  until_ 15 gone_all || echo "NOTE: reset: processes of the last case are still alive after 15 s"
  PIDS=(); STRAYS=(); RTN=$((RTN+1)); RT="$TMP/rt$RTN"; export KIT_RUNTIME_DIR="$RT"; ACTIVE="$RT/deploy-mode/active"
  rm -rf "$TMP"/*.pid "$TMP/go" "$TMP/mon.ready"; mkdir -p "$TMP/rel" "$TMP/work" "$RT"
  printf '%s\n' "$TMP/rel" > "$RT/gate-priority.txt"
}
# a normal gate that RUNS: its payload is a sleep whose pid lands in $1.pid; sets NT (throttle pid) and NS (the sleep's pid)
normal() {  # <name> [env...]
  local n="$1"; shift
  (cd "$TMP/work" && exec env "$@" bash "$GT" bash -c "sleep 120 & echo \$! > '$TMP/$n.pid'; wait" 2>>"$TMP/err") & NT=$!; PIDS+=($NT)
  until_ 10 fileset "$TMP/$n.pid" || bad "normal gate $n never started"
  NS="$(cat "$TMP/$n.pid" 2>/dev/null)"; STRAYS+=("$NS")
}
# a priority gate (cwd on the priority list) holding the priority slot ~60 s; sets PT and PS
prio() {  # [env...]
  (cd "$TMP/rel" && exec env "$@" bash "$GT" bash -c "sleep ${PRIO_PAYLOAD_S:-60} & echo \$! > '$TMP/prio.pid'; wait" 2>>"$TMP/err") & PT=$!; PIDS+=($PT)
  until_ 10 fileset "$TMP/prio.pid" || bad "priority gate never started"
  PS="$(cat "$TMP/prio.pid" 2>/dev/null)"; STRAYS+=("$PS")
}
# The design floor is 2 CPUs (test 12), so on a 4-CPU runner the quarter (1) is below the floor: the cap is max(2, quarter).
ceil_quarter() { local q=$(( (NPROC * 25 + 99) / 100 )); echo $(( q < 2 ? 2 : q )); }
popcount() { printf '%d' "0x$1" | awk '{ n=$1; c=0; while (n>0) { c+=n%2; n=int(n/2) } print c }'; }

# ── 1. confine a running normal gate, restore its exact mask; the priority gate keeps every CPU ──
if [ "$NPROC" -ge 4 ]; then
  reset; normal A; before="$(mask "$NS")"
  prio; until_ 10 fileset "$ACTIVE" || bad "deploy mode never became active"
  until_ 10 differs "$NS" "$before" && ok || bad "the running normal gate was never confined"
  c="$(popcount "$(mask "$NS")")"
  [ "$c" -ge 2 ] && [ "$c" -le "$(ceil_quarter)" ] && ok || bad "confined to $c CPUs (want 2..$(ceil_quarter))"
  sleep 1.2; eq "the priority gate keeps its full mask" "$before" "$(mask "$PS")"
  kill -TERM "$PS"
  until_ 10 gone "$ACTIVE" && ok || bad "deploy state was not removed after the priority gate finished"
  until_ 10 equals "$NS" "$before" && ok || bad "the normal gate did not get its exact original mask back"
else echo "gate-throttle-deploy: mask cases skipped (< 4 CPUs)"; fi

# ── 2. nothing is ever signaled or stopped ──
reset; normal A; prio; until_ 10 fileset "$ACTIVE"; sleep 0.8
for p in "$NT" "$NS"; do
  [ -d "/proc/$p" ] && ok || bad "pid $p died"
  [ "$(sed 's/^.*) //' "/proc/$p/stat" | cut -c1)" != T ] && ok || bad "pid $p was stopped"
done
kill -TERM "$PS"

# ── 3. admission: no new normal gate while deploy mode is on; one notice; runs once it ends ──
reset; prio; until_ 10 fileset "$ACTIVE"
out="$(cd "$TMP/work" && timeout 3 bash "$GT" true 2>&1; echo "rc=$?")"
has "a new normal gate waits in line (timed out)" "rc=124" "$out"
has "with a DEPLOY MODE notice" "DEPLOY MODE" "$out"
eq "exactly one notice" 1 "$(printf '%s\n' "$out" | grep -c 'DEPLOY MODE')"
kill -TERM "$PS"; until_ 10 gone "$ACTIVE" || bad "state not removed"
out="$(cd "$TMP/work" && timeout 20 bash "$GT" true 2>&1; echo "rc=$?")"
has "after the priority gate exited the normal gate runs" "rc=0" "$out"

# ── 4. a second priority-listed gate is not held by the admission wait ──
reset; prio; until_ 10 fileset "$ACTIVE"
out="$(cd "$TMP/rel" && GATE_ALLOW_SECOND_SLOT=1 timeout 10 bash "$GT" true 2>&1; echo "rc=$?")"   # same worktree as the release gate: the seat's escape
has "premise: the second priority-listed gate ran" "rc=0" "$out"
hasnt "a priority-listed gate is not held by deploy mode" "DEPLOY MODE" "$out"
kill -TERM "$PS"

# ── 5. a SIGKILLed release gate leaves state that the NEXT throttle start repairs ──
if [ "$NPROC" -ge 4 ]; then
  reset; normal A; before="$(mask "$NS")"; prio; until_ 10 fileset "$ACTIVE"
  until_ 10 differs "$NS" "$before" || bad "never confined"
  mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"
  kill -KILL "$PT" "$mon" 2>/dev/null; kill -KILL "$PS" 2>/dev/null; sleep 0.2
  [ "$(mask "$NS")" != "$before" ] && ok || bad "premise: nothing may have restored yet"
  mkdir -p "$TMP/other"   # not $TMP/work: the normal gate A still runs there (one slot per worktree)
  out="$(cd "$TMP/other" && timeout 30 bash "$GT" true 2>&1; echo "rc=$?")"
  has "the next start is not blocked by the dead deploy state" "rc=0" "$out"
  eq "and it gave the mask back" "$before" "$(mask "$NS")"
  [ ! -e "$ACTIVE" ] && ok || bad "the dead state was not removed"
fi

# ── 5b. the start-of-run repair happens even when that start is REFUSED (one slot per worktree) before the wait loop ──
reset; normal A; sleep 120 & dm=$!; STRAYS+=("$dm"); mkdir -p "$RT/deploy-mode"
printf 'pid=999999\nlstart=1\ncwd=%s\nmonitor=999998\n' "$TMP/rel" > "$ACTIVE"
out="$(cd "$TMP/work" && timeout 10 bash "$GT" true 2>&1; echo "rc=$?")"
has "premise: the second start from the worktree is refused" "rc=3" "$out"
[ ! -e "$ACTIVE" ] && ok || bad "a refused start left a dead owner's deploy state behind"

# ── 6. an orphaned monitor restores by itself when its priority gate dies ──
reset; normal A; before="$(mask "$NS")"; prio; until_ 10 fileset "$ACTIVE"
[ "$NPROC" -ge 4 ] && { until_ 10 differs "$NS" "$before" || bad "never confined"; }
kill -KILL "$PT" 2>/dev/null; kill -KILL "$PS" 2>/dev/null
until_ 20 gone "$ACTIVE" && ok || bad "the monitor did not clean up a dead owner's state"
eq "and the mask is back" "$before" "$(mask "$NS")"

# ── 6a. a monitor whose state folder is GONE ends (a live owner, the folder removed under it) ──
# The monitor used to look for the owner's state, fail to take the state lock (its folder was gone) and retry for ever, a child with
# parent 1 that no later run could find or end; a test's cleanup removing the runtime folder before the gate had left was enough.
# Mutant: drop the `[ -d "$dm_dir" ] || exit 0` line at the top of the monitor loop. The case waits for the EVENT (the monitor is gone). The wait is long (120 s):
# a monitor mid-sweep on a busy host finishes its pass before it looks at the folder again (one full run saw 30 s too few).
gone_pid() { local s; s="$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')"; [ -z "$s" ] || [ "${s#Z}" != "$s" ]; }
reset; PRIO_PAYLOAD_S=600 prio KIT_DM_READY_FILE="$TMP/mon.ready"; until_ 10 fileset "$ACTIVE"   # a payload far longer than the wait: only the monitor's own exit can end it inside the wait
mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"; STRAYS+=("$mon")
[ -n "$mon" ] && ! gone_pid "$mon" && ok || bad "6a premise: the monitor is not running (monitor='$mon')"
# The folder goes only once the monitor is in its MAIN loop (it has read `active`): this case is about the main loop's folder check. The
# startup wait has its own case (6a3); without this wait a monitor that had not yet read `active` made this case flake on a busy host.
until_ 10 exists "$TMP/mon.ready" || bad "6a premise: the monitor never reached its main loop"
rm -rf "$RT/deploy-mode"
until_ 120 gone_pid "$mon" && ok || bad "6a the monitor is still running after its state folder was removed"
kill -0 "$PT" 2>/dev/null && ok || bad "6a the owner gate itself was ended (only the monitor may end)"
kill -TERM "$PS" 2>/dev/null

# ── 6a3. a monitor that has NOT read `active` yet, its state folder gone, ends (the startup wait checks the folder too) ──
# The startup loop (`until [ -f active ]`) had no folder check: a folder removed before the monitor read `active` left it waiting until its
# owner died (6a's old form flaked on a busy host by exactly this). KIT_DM_PAUSE_START holds the monitor before its first look, so the
# folder goes inside that wait EVERY time. The wait is 3 s, the monitor must be alive at 1 s (the removal really came first) and gone by 10 s,
# while its owner (a 600 s payload) still lives. Mutant: drop the `[ -d "$dm_dir" ] || exit 0` in the startup loop.
reset; PRIO_PAYLOAD_S=600 prio KIT_DM_PAUSE_START=3; until_ 10 fileset "$ACTIVE"
mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"; STRAYS+=("$mon")
rm -rf "$RT/deploy-mode"
sleep 1
[ -n "$mon" ] && ! gone_pid "$mon" && ok || bad "6a3 premise: the monitor was already gone inside its start pause (monitor='$mon')"
until_ 10 gone_pid "$mon" && ok || bad "6a3 the monitor is still running 10 s after its state folder was removed before it read active"
kill -0 "$PT" 2>/dev/null && ok || bad "6a3 the owner gate itself was ended (only the monitor may end)"
kill -TERM "$PS" 2>/dev/null

# ── 6a4. KIT_DM_PAUSE_START unset changes nothing: no pause sleep, and a monitor that starts as fast as before ──
# A shim `sleep` logs every sleep any part of the gate starts. With the seam unset, dm_pause must start none: the log holds only the
# values this suite sets itself (GATE_POLL 0.1, KIT_DEPLOY_POLL 0.3, the 60 s payload and the monitor's own 0.1 startup poll). The monitor reaches its main
# loop (ready file) within 5 s of `active`. Control: with the seam set to 2, the log gains a `2` and the ready file is NOT there at 1 s.
# Mutant: `${KIT_DM_PAUSE_START:-}` -> `${KIT_DM_PAUSE_START:-1}` (a pause when unset: a `1` in the log).
REALSLEEP="$(command -v sleep)"; mkdir -p "$TMP/shim"
printf '#!/usr/bin/env bash\necho "$*" >> "$SLEEP_LOG"\nexec "%s" "$@"\n' "$REALSLEEP" > "$TMP/shim/sleep"; chmod +x "$TMP/shim/sleep"
reset; : > "$TMP/sleep.log"; prio PATH="$TMP/shim:$PATH" SLEEP_LOG="$TMP/sleep.log" KIT_DM_READY_FILE="$TMP/mon.ready"; until_ 10 fileset "$ACTIVE"
until_ 5 exists "$TMP/mon.ready" && ok || bad "6a4 the monitor did not reach its main loop within 5 s with the seam unset"
extra="$(sort -u "$TMP/sleep.log" | grep -vxE '0\.1|0\.3|60' | tr '\n' ' ')"
eq "6a4 no sleep other than the suite's own values with the seam unset" "" "$extra"
kill -TERM "$PS" 2>/dev/null
reset; : > "$TMP/sleep.log"; prio PATH="$TMP/shim:$PATH" SLEEP_LOG="$TMP/sleep.log" KIT_DM_READY_FILE="$TMP/mon.ready" KIT_DM_PAUSE_START=2; until_ 10 fileset "$ACTIVE"
sleep 1; [ ! -e "$TMP/mon.ready" ] && ok || bad "6a4 control: the seam set to 2 did not hold the monitor at 1 s"
until_ 10 exists "$TMP/mon.ready" && ok || bad "6a4 control: the monitor never started after the seam's pause"
has "6a4 control: the seam's pause is a sleep of 2" "2" "$(grep -x 2 "$TMP/sleep.log")"
kill -TERM "$PS" 2>/dev/null

# ── 6a2. a TERM inside the gate's exit path must not skip the monitor's stop ──
# dm_leave clears dm_owner first; a TERM that lands right after (the trap runs between two commands) ran on_exit a second time, which
# returned at once and left the monitor to end by itself one poll later (seen 2 in 140 random-timed runs). KIT_DM_LEAVE_FILE is created and
# KIT_DM_PAUSE_LEAVE holds the gate in that window so the case hits it every time. The poll is 600 s, far longer than the 60 s wait: only the monitor's STOP,
# not its own dead-owner check, can end it inside the wait. Mutant: put `dm_owner=0` before the monitor stop again (a return when it is 0).
reset; prio KIT_DM_LEAVE_FILE="$TMP/leave.in" KIT_DM_PAUSE_LEAVE=3 KIT_DEPLOY_POLL=600; until_ 10 fileset "$ACTIVE"
mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"; STRAYS+=("$mon")
kill -TERM "$PS" 2>/dev/null   # the payload ends: the gate leaves normally and enters dm_leave
until_ 10 exists "$TMP/leave.in" || bad "6a2 premise: the gate never reached the pause inside dm_leave"
kill -TERM "$PT" 2>/dev/null   # the TERM lands inside the window
until_ 60 gone_pid "$mon" && ok || bad "6a2 the monitor survived a TERM inside the gate's exit path"
rm -f "$TMP/leave.in"

# ── 6b. a dead owner's monitor never touches a SUCCESSOR's state ──
# The monitor of a killed priority gate used to see "active names someone else", restore (deleting the successor's confined list)
# and, its owner being dead, delete the successor's active file. Mutant: drop the "names a successor" exit in the monitor loop.
reset; prio KIT_DM_READY_FILE="$TMP/mon.ready"; until_ 10 fileset "$ACTIVE"
until_ 10 exists "$TMP/mon.ready" || bad "the monitor never reached its main loop"   # STOP only after that: in its start loop it exits on a dead owner and never runs the code under test
sleep 120 & succ=$!; STRAYS+=("$succ")
mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"; kill -STOP "$mon"   # freeze the monitor so it cannot win the race below
kill -KILL "$PT" 2>/dev/null; kill -KILL "$PS" 2>/dev/null     # the owner dies; its monitor wakes only after the successor wrote
printf 'pid=%s\nlstart=%s\ncwd=%s\nmonitor=0\n' "$succ" "$(awk '{print $22}' "/proc/$succ/stat")" "$TMP/rel" > "$ACTIVE"
printf '#mask=3\n' > "$RT/deploy-mode/confined"
kill -CONT "$mon"; STRAYS+=("$mon"); sleep 1.5   # five monitor polls
[ -s "$ACTIVE" ] && ok || bad "a dead owner's monitor deleted the successor's active file"
[ -s "$RT/deploy-mode/confined" ] && ok || bad "a dead owner's monitor deleted the successor's confined list"
eq "the successor still owns it" "$succ" "$(sed -n 's/^pid=//p' "$ACTIVE")"

# ── 6c. the race is CLOSED, not narrowed: a dead owner's monitor, paused inside its window, must not delete a SUCCESSOR's state ──
# The monitor re-checks the owner, then restores. Without ONE lock around the re-check + restore + rm and around dm_enter's two
# writes, a successor that writes inside that window loses its confined list. KIT_DM_PAUSE_MONITOR holds the monitor in the window.
# Mutant: drop the flock in the monitor's finish (or in dm_enter, or in dm_stale_check).
reset; prio KIT_DM_PAUSE_MONITOR=2.5 KIT_DM_READY_FILE="$TMP/mon.ready"; until_ 10 fileset "$ACTIVE"; until_ 10 exists "$TMP/mon.ready"
kill -KILL "$PT" "$PS" 2>/dev/null   # the owner dies; its monitor enters the window within one 0.3 s poll
sleep 0.8
(cd "$TMP/rel" && exec env bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio2.pid'; wait" 2>>"$TMP/err") & P2T=$!; PIDS+=($P2T)
until_ 15 fileset "$TMP/prio2.pid" || bad "the successor priority gate never started"
sleep 3.5   # past the monitor's pause
eq "the successor still owns deploy mode after the dead owner's monitor finished" "$P2T" "$(sed -n 's/^pid=//p' "$ACTIVE")"
[ -e "$RT/deploy-mode/confined" ] && ok || bad "the dead owner's monitor deleted the successor's confined list"
kill -TERM "$P2T" 2>/dev/null

# ── 6d. a starting gate's stale check must not delete an owner that is INSIDE dm_enter (confined written, active not yet) ──
# Mutant: drop the flock in dm_stale_check (or in dm_enter).
reset
(cd "$TMP/rel" && exec env KIT_DM_PAUSE_ENTER=2.5 bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio.pid'; wait" 2>>"$TMP/err") & PT=$!; PIDS+=($PT)
until_ 6 fileset "$RT/deploy-mode/confined" || bad "premise: the entering owner never wrote confined"
[ ! -e "$ACTIVE" ] && ok || bad "premise: active must not exist inside the window"
(cd "$TMP/work" && exec bash "$GT" true 2>>"$TMP/err") & NT2=$!; PIDS+=($NT2)   # a normal gate starts inside the window
sleep 4.5
until_ 10 fileset "$ACTIVE" || bad "the entering owner never wrote active"
eq "the owner that was inside dm_enter owns deploy mode" "$PT" "$(sed -n 's/^pid=//p' "$ACTIVE")"
[ -e "$RT/deploy-mode/confined" ] && ok || bad "a starting gate's stale check deleted the entering owner's confined list"
kill -TERM "$PT" 2>/dev/null

# ── 6e. a lock holder stuck PAST the wait: a starting gate SKIPS its repair, it never acts without the lock ──
# The owner is paused 6 s inside dm_enter (it holds the state lock); the normal gate waits only 1 s (KIT_DM_LOCK_WAIT). After the
# wait it used to go on unlocked and delete the entering owner's confined list. Mutant: make dm_stale_check go on after a timeout.
reset
(cd "$TMP/rel" && exec env KIT_DM_PAUSE_ENTER=6 bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio.pid'; wait" 2>>"$TMP/err") & PT=$!; PIDS+=($PT)
until_ 6 fileset "$RT/deploy-mode/confined" || bad "premise: the entering owner never wrote confined"
(cd "$TMP/work" && exec env KIT_DM_LOCK_WAIT=1 bash "$GT" true 2>>"$TMP/err") & NT2=$!; PIDS+=($NT2)
sleep 3   # the normal gate's 1 s wait is over; the owner is still inside its 6 s window
[ -e "$RT/deploy-mode/confined" ] && ok || bad "a starting gate went on without the lock and deleted the entering owner's confined list"
until_ 15 fileset "$ACTIVE" || bad "the entering owner never wrote active"
eq "and the owner owns deploy mode in the end" "$PT" "$(sed -n 's/^pid=//p' "$ACTIVE")"
kill -TERM "$PT" 2>/dev/null

# ── 6f. the same for the dead owner's monitor: after the wait it SKIPS and retries on its next pass ──
# P1's monitor is frozen, P1 dies, P2 repairs the dead state and then sits 6 s inside dm_enter holding the lock. The monitor wakes,
# waits 1 s, times out. Mutant: make the monitor go on after a timeout (it then restores over P2's confined list).
reset; prio KIT_DM_LOCK_WAIT=1 KIT_DM_READY_FILE="$TMP/mon.ready"; until_ 10 fileset "$ACTIVE"; until_ 10 exists "$TMP/mon.ready"
mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"; kill -STOP "$mon"
kill -KILL "$PT" "$PS" 2>/dev/null
(cd "$TMP/rel" && exec env KIT_DM_PAUSE_ENTER=6 bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio2.pid'; wait" 2>>"$TMP/err") & P2T=$!; PIDS+=($P2T)
until_ 6 fileset "$RT/deploy-mode/confined" || bad "premise: the successor never wrote confined"
kill -CONT "$mon"; STRAYS+=("$mon")
sleep 3.5   # the monitor woke, waited 1 s and timed out; P2 is still inside its window
[ -e "$RT/deploy-mode/confined" ] && ok || bad "the dead owner's monitor went on without the lock and deleted the successor's confined list"
until_ 15 fileset "$TMP/prio2.pid" || bad "the successor never started its payload"
sleep 1
eq "the successor owns deploy mode in the end" "$P2T" "$(sed -n 's/^pid=//p' "$ACTIVE")"
[ -e "$RT/deploy-mode/confined" ] && ok || bad "the successor's confined list is gone at the end"
kill -TERM "$P2T" 2>/dev/null

# ── 6g. dm_enter NEVER goes on without the lock: a holder stuck past the wait, then resumed, must not delete what the successor wrote ──
# A dead owner's monitor holds the lock, has passed its owner re-check, and is paused 8 s (a stand-in for a stopped or starved
# process). The successor priority gate waits only 1 s per round (KIT_DM_LOCK_WAIT=1). It used to enter unlocked after the first
# round and write active and confined; the monitor then resumed and deleted both. Now it waits (no limit), prints one note per
# round that names the holder's pid, and enters after the holder is done. Mutant: put the unlocked enter back.
reset; : > "$TMP/err"
prio KIT_DM_PAUSE_MONITOR=8 KIT_DM_READY_FILE="$TMP/mon.ready"; until_ 10 fileset "$ACTIVE"; until_ 10 exists "$TMP/mon.ready"
mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"
kill -KILL "$PT" "$PS" 2>/dev/null   # the owner dies; its monitor takes the lock within one 0.3 s poll and pauses holding it
sleep 1
(cd "$TMP/rel" && exec env KIT_DM_LOCK_WAIT=1 bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio2.pid'; wait" 2>>"$TMP/err") & P2T=$!; PIDS+=($P2T)
has_note() { grep -q "waiting for the state lock" "$TMP/err"; }
until_ 6 has_note || bad "the successor never printed a waiting note"   # the note comes after its holder scan; the monitor is still paused (8 s)
[ ! -s "$TMP/prio2.pid" ] && ok || bad "the successor entered (its payload started) while a holder still held the state lock"
has "the waiting note says the gate waits for the state lock" "waiting for the state lock" "$(cat "$TMP/err")"
has "the waiting note names the holder pid" "pid $mon (" "$(cat "$TMP/err")"
until_ 20 fileset "$TMP/prio2.pid" || bad "the successor never started after the holder finished"
until_ 20 gone "/proc/$mon" || bad "the paused holder never finished"   # the holder has resumed and done its step
sleep 0.5
eq "the successor owns deploy mode in the end" "$P2T" "$(sed -n 's/^pid=//p' "$ACTIVE")"
[ -e "$RT/deploy-mode/confined" ] && ok || bad "the successor's confined list was deleted by the resumed holder"
kill -TERM "$P2T" 2>/dev/null

# ── 6h. the waiting note names the holder when the runtime dir is reached through a SYMLINK ──
# The fd links show the resolved path; the scan used to compare the unresolved one and found nothing ("an unknown process").
# Mutant: compare the lock path unresolved (drop the realpath).
reset; : > "$TMP/err"; ln -s "$RT" "$TMP/rtlink"
prio KIT_DM_PAUSE_MONITOR=5 KIT_DM_READY_FILE="$TMP/mon.ready"; until_ 10 fileset "$ACTIVE"; until_ 10 exists "$TMP/mon.ready"
mon="$(sed -n 's/^monitor=//p' "$ACTIVE")"
kill -KILL "$PT" "$PS" 2>/dev/null
sleep 1
(cd "$TMP/rel" && exec env KIT_RUNTIME_DIR="$TMP/rtlink" KIT_DM_LOCK_WAIT=1 bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio2.pid'; wait" 2>>"$TMP/err") & P2T=$!; PIDS+=($P2T)
until_ 6 has_note || bad "the successor never printed a waiting note (symlinked runtime dir)"
has "the note names the holder through a symlinked runtime dir" "pid $mon (" "$(cat "$TMP/err")"
until_ 20 fileset "$TMP/prio2.pid" || bad "the successor never started after the holder finished (symlinked runtime dir)"
kill -TERM "$P2T" 2>/dev/null

# ── 7. TERM and HUP to the priority throttle restore and drop the state (the EXIT trap) ──
for sig in TERM HUP; do
  reset; normal A; before="$(mask "$NS")"; prio; until_ 10 fileset "$ACTIVE"
  kill -$sig "$PT"; wait "$PT" 2>/dev/null
  until_ 10 gone "$ACTIVE" && ok || bad "$sig: state left behind"
  until_ 10 equals "$NS" "$before" && ok || bad "$sig: mask not restored"
done

# ── 8. quiet-mode.sh status says whether deploy mode is on ──
reset
has "status says deploy mode OFF" "deploy mode: OFF" "$(bash "$QM" status)"
prio; until_ 10 fileset "$ACTIVE"
has "status shows ON with the release gate's directory" "deploy mode: ON ($TMP/rel)" "$(bash "$QM" status)"
kill -TERM "$PS"

# ── 9. each process is restored to ITS OWN mask; a child born after the last sweep is freed too ──
if [ "$NPROC" -ge 8 ]; then
  reset
  (cd "$TMP/work" && exec bash "$GT" bash -c "taskset -c 2-5 sleep 120 & echo \$! > '$TMP/custom.pid'; wait" 2>>"$TMP/err") & NT=$!; PIDS+=($NT)
  until_ 10 fileset "$TMP/custom.pid"; cu="$(cat "$TMP/custom.pid")"; STRAYS+=("$cu")
  eq "premise: the custom child has its own mask" 3c "$(mask "$cu")"; rootb="$(mask "$NT")"
  prio; until_ 10 fileset "$ACTIVE"; until_ 10 differs "$cu" 3c || bad "custom child never confined"
  kill -TERM "$PS"; until_ 10 gone "$ACTIVE"
  until_ 10 equals "$cu" 3c && ok || bad "the custom-mask child was not restored to ITS mask"
  eq "the root keeps its own" "$rootb" "$(mask "$NT")"
  reset
  (cd "$TMP/work" && exec bash "$GT" bash -c "sleep 120 & echo \$! > '$TMP/early.pid'; while [ ! -f '$TMP/go' ]; do sleep 0.1; done; sleep 120 & echo \$! > '$TMP/late.pid'; wait" 2>>"$TMP/err") & NT=$!; PIDS+=($NT)
  until_ 10 fileset "$TMP/early.pid"; ea="$(cat "$TMP/early.pid")"; STRAYS+=("$ea"); before="$(mask "$ea")"
  par="$(sed 's/^.*) //' "/proc/$ea/stat" | cut -d' ' -f2)"; parb="$(mask "$par")"
  prio KIT_DEPLOY_POLL=30; until_ 10 fileset "$ACTIVE"
  until_ 10 differs "$ea" "$before" || bad "early child never confined"; until_ 10 differs "$par" "$parb" || bad "parent never confined"
  : > "$TMP/go"; until_ 10 fileset "$TMP/late.pid"; la="$(cat "$TMP/late.pid")"; STRAYS+=("$la")
  [ "$(mask "$la")" = "$(mask "$par")" ] && ok || bad "premise: the late child was not born confined"
  kill -TERM "$PS"; until_ 10 gone "$ACTIVE"
  until_ 10 equals "$la" "$before" && ok || bad "a child born after the last sweep was not freed"
fi

# ── 10. pid reuse: a recorded entry whose start time no longer matches is never touched; the stale state IS processed ──
reset; sleep 120 & dm=$!; STRAYS+=("$dm"); before="$(mask "$dm")"
mkdir -p "$RT/deploy-mode"
printf 'pid=999999\nlstart=1\ncwd=%s\nmonitor=999998\n' "$TMP/rel" > "$ACTIVE"
printf '#mask=7f\n%s|1|1\n' "$dm" > "$RT/deploy-mode/confined"
out="$(cd "$TMP/work" && timeout 30 bash "$GT" true 2>&1; echo "rc=$?")"
has "a dead deploy owner does not block" "rc=0" "$out"
[ ! -e "$ACTIVE" ] && ok || bad "the stale state was not processed"
eq "the reused pid's mask was left alone" "$before" "$(mask "$dm")"

# ── 11. a priority-listed gate in a NORMAL slot is never confined ──
reset; prio; until_ 10 fileset "$ACTIVE"
(cd "$TMP/rel" && exec env GATE_ALLOW_SECOND_SLOT=1 bash "$GT" bash -c "sleep 120 & echo \$! > '$TMP/prio2.pid'; wait" 2>>"$TMP/err") & PIDS+=($!)   # same worktree as the release gate: the seat's escape
until_ 10 fileset "$TMP/prio2.pid" || bad "premise: the second priority-listed gate never started"
p2="$(cat "$TMP/prio2.pid")"; STRAYS+=("$p2")
sleep 1.5; eq "a second priority-listed gate keeps the full mask (not read from a racing 'before')" "$(mask "$PS")" "$(mask "$p2")"
kill -TERM "$PS"

# ── 12. never confined to fewer than 2 CPUs, however small the percentage ──
if [ "$NPROC" -ge 4 ]; then
  reset; normal A GATE_DEPLOY_OTHERS_PCT=1; before="$(mask "$NS")"; prio GATE_DEPLOY_OTHERS_PCT=1
  until_ 10 fileset "$ACTIVE"; until_ 10 differs "$NS" "$before" || bad "never confined"
  eq "exactly 2 CPUs at 1%" 2 "$(popcount "$(mask "$NS")")"
  kill -TERM "$PS"
fi

# ── 13. no taskset: a note, and the admission hold still works ──
reset; (cd "$TMP/rel" && exec env KIT_TASKSET_BIN=no-such-taskset bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio.pid'; wait" 2>"$TMP/err.nt") & PT=$!; PIDS+=($PT)
until_ 10 fileset "$TMP/prio.pid"; PS="$(cat "$TMP/prio.pid")"; STRAYS+=("$PS"); until_ 10 fileset "$ACTIVE"
has "the missing taskset is said" "taskset missing, admission hold only" "$(cat "$TMP/err.nt")"
out="$(cd "$TMP/work" && timeout 3 bash "$GT" true 2>&1; echo "rc=$?")"
has "new normal gates are still held" "rc=124" "$out"
kill -TERM "$PS"

# ── 14. the run entry records the priority flag (line 3) ──
reset; normal A; prio; until_ 10 fileset "$ACTIVE"
eq "a normal gate's run entry says prio=0" "prio=0" "$(sed -n 3p "$RT/running/$NT")"
eq "the priority gate's run entry says prio=1" "prio=1" "$(sed -n 3p "$RT/running/$PT")"
kill -TERM "$PS"

# ── 15. reuse check: the hook runs BEFORE a ticket; exit 0 = a green record exists, so exit 0 without queueing ──
reset; : > "$TMP/ran"
HIT="$TMP/hit.sh"; printf '#!/usr/bin/env bash\necho "reusing green for: $*"\nexit 0\n' > "$HIT"
MISS="$TMP/miss.sh"; printf '#!/usr/bin/env bash\necho "no record for: $*"\nexit 3\n' > "$MISS"
out="$(cd "$TMP/work" && GATE_REUSE_CHECK="bash $HIT" timeout 10 bash "$GT" bash -c 'echo ran >> "$0"' "$TMP/ran" 2>&1; echo "rc=$?")"
has "a hit exits 0" "rc=0" "$out"; has "the hook's output passes through" "reusing green for: bash -c" "$out"
eq "a hit does not run the command" 0 "$(wc -l < "$TMP/ran")"
[ -z "$(ls "$RT/queue" 2>/dev/null | grep -E '^[0-9]{10}\.')" ] && ok || bad "a hit left a ticket"
[ -z "$(ls "$RT/running" 2>/dev/null)" ] && ok || bad "a hit left a run entry"
out="$(cd "$TMP/work" && GATE_REUSE_CHECK="bash $MISS" timeout 10 bash "$GT" bash -c 'echo ran >> "$0"' "$TMP/ran" 2>&1; echo "rc=$?")"
has "a miss queues and runs the command" "rc=0" "$out"; eq "the command ran once" 1 "$(wc -l < "$TMP/ran")"
has "the miss output passes through" "no record for" "$out"
# the hook comes from the team block too (env wins)
mkdir -p "$TMP/conf/docs/orchestration"; git init -q "$TMP/conf" 2>/dev/null
printf 'team:\n  gate_reuse_check: bash %s\n' "$HIT" > "$TMP/conf/docs/orchestration/ORCHESTRATION.md"
: > "$TMP/ran"
out="$(cd "$TMP/conf" && timeout 10 bash "$GT" bash -c 'echo ran >> "$0"' "$TMP/ran" 2>&1; echo "rc=$?")"
has "gate_reuse_check: in the team block is read" "reusing green for" "$out"; eq "and the command did not run" 0 "$(wc -l < "$TMP/ran")"
out="$(cd "$TMP/conf" && GATE_REUSE_CHECK="bash $MISS" timeout 10 bash "$GT" bash -c 'echo ran >> "$0"' "$TMP/ran" 2>&1; echo "rc=$?")"
has "the environment wins over the block" "no record for" "$out"
# no hook: nothing changes
: > "$TMP/ran"; (cd "$TMP/work" && timeout 10 bash "$GT" bash -c 'echo ran >> "$0"' "$TMP/ran" >/dev/null 2>&1); eq "no hook: the command just runs" 1 "$(wc -l < "$TMP/ran")"

# ── 16. a --reuse-check meant for the GATE passes through; the throttle defines no flags of its own ──
reset
out="$(cd "$TMP/work" && timeout 10 bash "$GT" bash -c 'echo "gate got: $*"' _ --reuse-check pnpm 2>&1; echo "rc=$?")"
has "--reuse-check after the command reaches the command" "gate got: --reuse-check pnpm" "$out"
out="$(cd "$TMP/work" && timeout 10 bash "$GT" --reuse-check bash -c true 2>&1; echo "rc=$?")"
has "a LEADING --reuse-check is refused (exit 2)" "rc=2" "$out"; has "and named" "unknown option '--reuse-check'" "$out"

# ── 17. a child born confined that a LATER sweep sees is not pinned ──
# Test 9 stops the monitor after one sweep. Here the monitor keeps sweeping (0.3 s) while the late child sits on the confined mask:
# the sweep must skip it (recording the confined mask as its "original" would pin it forever), so the restore frees it from its
# gate's recorded mask. Mutant: drop the born-confined skip in dm_sweep.
if [ "$NPROC" -ge 8 ]; then
  reset
  (cd "$TMP/work" && exec bash "$GT" bash -c "sleep 120 & echo \$! > '$TMP/early.pid'; while [ ! -f '$TMP/go' ]; do sleep 0.1; done; sleep 120 & echo \$! > '$TMP/late.pid'; wait" 2>>"$TMP/err") & NT=$!; PIDS+=($NT)
  until_ 10 fileset "$TMP/early.pid"; ea="$(cat "$TMP/early.pid")"; STRAYS+=("$ea"); before="$(mask "$ea")"
  par="$(sed 's/^.*) //' "/proc/$ea/stat" | cut -d' ' -f2)"
  prio; until_ 10 fileset "$ACTIVE"; until_ 10 differs "$ea" "$before" || bad "early child never confined"
  : > "$TMP/go"; until_ 10 fileset "$TMP/late.pid"; la="$(cat "$TMP/late.pid")"; STRAYS+=("$la")
  [ "$(mask "$la")" = "$(mask "$par")" ] && ok || bad "premise: the late child was not born confined"
  sleep 1.5   # several sweeps SEE the late child while the deploy runs
  kill -TERM "$PS"; until_ 10 gone "$ACTIVE"
  until_ 10 equals "$la" "$before" && ok || bad "a born-confined child that a later sweep saw stayed pinned"
else echo "gate-throttle-deploy: test 17 skipped (< 8 CPUs)"; fi

# ── 18. restore frees an UNRECORDED confined process even when a record with a WRONG start time names its pid ──
# A dead deployer's state built by hand (no real deploy runs): the root is registered and recorded, the child sits on the confined
# mask (3) and its record belongs to a reused pid. Mutant: dm_orig_of matches by pid only (the child would count as "recorded").
if [ "$NPROC" -ge 4 ]; then
  reset
  bash -c "sleep 120 & echo \$! > '$TMP/t.pid'; wait" & root=$!; PIDS+=($root)
  until_ 10 fileset "$TMP/t.pid"; ch="$(cat "$TMP/t.pid")"; STRAYS+=("$ch")
  full="$(mask "$root")"; taskset -a -p 3 "$ch" >/dev/null
  rstart="$(sed 's/^.*) //' "/proc/$root/stat" | cut -d' ' -f20)"
  mkdir -p "$RT/running" "$RT/deploy-mode"
  printf '%s\n%s\nprio=0\n' "$TMP/work" "$rstart" > "$RT/running/$root"
  printf 'pid=999999\nlstart=1\ncwd=%s\nmonitor=999998\n' "$TMP/rel" > "$ACTIVE"
  printf '#mask=3\n%s|%s|%s\n%s|1|ff\n' "$root" "$rstart" "$full" "$ch" > "$RT/deploy-mode/confined"
  eq "premise: the child sits on the confined mask" 3 "$(mask "$ch")"
  (cd "$TMP/work" && timeout 30 bash "$GT" true >/dev/null 2>&1)
  eq "the wrong-start record does not count as recorded: the child gets its gate's mask" "$full" "$(mask "$ch")"
fi

# ── 19. a leave while a sweep is mid-flight does not re-confine what it just restored ──
# KIT_DEPLOY_SWEEP_DELAY makes every sweep dawdle after reading the tree, so the leave lands INSIDE a sweep. The sweep visits the
# gate's processes one by one, so the throttle AND its payload are both sampled: whichever the sweep had not reached yet at the
# leave is the one a sweep without the owner re-check would confine afterwards. The masks are SAMPLED for 4 s, because the stale
# sweep re-confines only until the monitor heals it. Mutant: drop the owner re-check in dm_sweep.
if [ "$NPROC" -ge 4 ]; then
  reset; normal A; before="$(mask "$NS")"; beforeT="$(mask "$NT")"
  prio KIT_DEPLOY_SWEEP_DELAY=1.5; until_ 10 fileset "$ACTIVE"
  anyconf() { [ "$(mask "$NS")" != "$before" ] || [ "$(mask "$NT")" != "$beforeT" ]; }
  until_ 45 anyconf || bad "the first sweep never confined the gate"
  sleep 0.4   # the next process is now asleep inside the delay
  kill -TERM "$PS"; until_ 10 gone "$ACTIVE" || bad "deploy state was not removed after the leave"
  seen=""; for _ in $(seq 40); do seen="$seen $(mask "$NS")/$(mask "$NT")"; sleep 0.1; done
  u="$(tr ' ' '\n' <<<"$seen" | sort -u | grep -v '^$' | tr '\n' ' ')"
  eq "a leave mid-sweep: no process of the gate was re-confined" "$before/$beforeT " "$u"
fi

# ── 20. INT to the priority throttle restores and drops the state (the EXIT trap), like TERM and HUP in test 7 ──
# A job started with `&` from a non-interactive shell ignores INT and cannot trap it, so the throttle is started through python3
# with the default disposition restored (exec keeps it).
if [ "$NPROC" -ge 4 ] && command -v python3 >/dev/null 2>&1; then
  reset; normal A; before="$(mask "$NS")"
  (cd "$TMP/rel" && exec python3 -c 'import os,signal,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
    bash "$GT" bash -c "sleep 60 & echo \$! > '$TMP/prio.pid'; wait" 2>>"$TMP/err") & PT=$!; PIDS+=($PT)
  until_ 10 fileset "$TMP/prio.pid"; PS="$(cat "$TMP/prio.pid" 2>/dev/null)"; STRAYS+=("$PS")
  until_ 10 fileset "$ACTIVE"; until_ 10 differs "$NS" "$before" || bad "INT: the normal gate was never confined"
  kill -INT "$PT"; wait "$PT" 2>/dev/null
  until_ 10 gone "$ACTIVE" && ok || bad "INT: state left behind"
  until_ 10 equals "$NS" "$before" && ok || bad "INT: mask not restored"
  # The trap also stops the throttle's own child tree (stop_tree). Without an INT trap the throttle dies at once and the payload
  # runs on. Mutant: drop the INT trap.
  until_ 15 gone "/proc/$PS" && ok || bad "INT: the payload (pid $PS) is still running after the INT"
else echo "gate-throttle-deploy: INT test skipped (< 4 CPUs or no python3)"; fi

# ── 14. the confined share comes from the kernel's ONLINE CPU list, never from the caller's nproc ──
# A release gate run under `taskset -c 0-7` (or with OMP_NUM_THREADS=2) used to size the others' share from its own nproc: it
# confined them to 2 of 28 CPUs, or confined nothing. KIT_CPU_ONLINE_FILE is the seam: "0-7" at 50% must confine to 4 CPUs.
if [ "$NPROC" -ge 8 ]; then
  echo "0-7" > "$TMP/online"
  reset; normal A GATE_DEPLOY_OTHERS_PCT=50; before="$(mask "$NS")"; prio GATE_DEPLOY_OTHERS_PCT=50 KIT_CPU_ONLINE_FILE="$TMP/online" OMP_NUM_THREADS=2
  until_ 10 fileset "$ACTIVE"; until_ 10 differs "$NS" "$before" || bad "the online list with OMP_NUM_THREADS=2 never confined"
  eq "50% of an 8-CPU online list = 4 CPUs, whatever the caller's nproc says" 4 "$(popcount "$(mask "$NS")")"
  kill -TERM "$PS"
  # a malformed list falls back loudly to nproc --all and still confines
  echo "7-0,x" > "$TMP/online"
  reset; normal A GATE_DEPLOY_OTHERS_PCT=50; before="$(mask "$NS")"; : > "$TMP/err"; prio GATE_DEPLOY_OTHERS_PCT=50 KIT_CPU_ONLINE_FILE="$TMP/online"
  until_ 10 fileset "$ACTIVE"; until_ 10 differs "$NS" "$before" || bad "a malformed online list never confined"
  has "a malformed online list is said, once, on stderr" "is missing, empty or malformed" "$(cat "$TMP/err")"
  kill -TERM "$PS"
else echo "gate-throttle-deploy: online-list test skipped (< 8 CPUs)"; fi

echo "gate-throttle-deploy: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
