#!/usr/bin/env bash
# Tests for scripts/capped-run.sh: a command that may fork without end runs in its own process group, with a per-GROUP task cap
# and a timeout that kills the whole group. Run: bash tests/capped-run.test.sh   (needs bash, setsid, pgrep, ps)
# Mutants (each must turn a named case red; run by hand, see CHANGELOG):
#   M1 parent-only timeout: replace kill_group's `kill -KILL -- "-$pgid"` with `kill -KILL "$pid"`  -> cases 2 and 3 (orphans)
#   M2 cap removed: delete the `members -gt cap` branch                                              -> case 3 (watchdog) not 125
#   M3 per-user cap: wrap the command in `bash -c 'ulimit -u <cap>; exec "$@"'`                       -> case 4 (false red)
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; CR="$ROOT/scripts/capped-run.sh"
for c in setsid pgrep ps; do command -v "$c" >/dev/null 2>&1 || { echo "capped-run: skipped (no $c)"; exit 0; }; done
. "$ROOT/tests/lib-no-stragglers.sh"
TMP="$(mktemp -d)"; BG=()
trap 'for p in ${BG[@]+"${BG[@]}"}; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf "$TMP"; assert_no_stragglers' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2' got '$3'"; }
left() { pgrep -f -- "$1" | grep -vx "$$" | wc -l; }   # processes whose command line carries this run's private marker

# ── 1. a plain command: its output and its exit code pass through ──
out="$(bash "$CR" -- bash -c 'echo hello; exit 7' 2>&1)"; rc=$?
eq "exit code passes through" 7 "$rc"; eq "output passes through" hello "$out"

# ── 2. the timeout kills the WHOLE group: no orphan is left (a parent-only kill orphans the sleeps) ──
M2="$TMP/m2"; mkdir -p "$M2"
# The proof is the ORDER of events, not a clock: one child logs "start", sleeps a finite 30 s and would log "done" only if nobody ended it, so
# a run without the timeout ends by itself with "done" logged and the test goes red instead of hanging. --timeout 1 and exit 124 stay pinned.
rm -f "$M2/log"
# Exit 124 itself proves the group lived to its limit (a command that ended by itself gives its own code), so no "start" line is required
# and a kill before the child writes one cannot redden the case. The limit value is pinned by the message: "timeout after 1s".
bash "$CR" --timeout 1 -- bash -c "bash -c 'echo start >> $M2/log; sleep 30 && echo done >> $M2/log; true # $M2' & bash -c 'sleep 42; true # $M2' & bash -c 'sleep 43; true # $M2' & wait" >/dev/null 2>"$TMP/to2.err"; rc=$?
eq "a timeout exits 124" 124 "$rc"
grep -q 'timeout after 1s' "$TMP/to2.err" && ok || bad "the timeout was not the given 1 s: $(head -c 200 "$TMP/to2.err")"
eq "a timeout: no child ran to its end by itself (no done line)" 0 "$(grep -c '^done' "$M2/log" 2>/dev/null)"
sleep 0.3; eq "no sleep outlives a timeout" 0 "$(left "$M2")"
# and a clean exit leaves nothing behind either
bash "$CR" -- bash -c "bash -c 'sleep 44; true # $M2' & exit 0" >/dev/null 2>&1; sleep 0.3
eq "no orphan outlives a clean exit" 0 "$(left "$M2")"

# ── 3. a self-recursive command: the cap holds and nothing is left. The recursion is a depth-6 binary tree (127 bash + 64 sleeps at
# most), so even a broken cap cannot bomb the host. The watchdog alone is forced so the cap is the thing under test. ──
M3="$TMP/m3"; mkdir -p "$M3"
cat > "$TMP/rec.sh" <<'R'
#!/usr/bin/env bash
d="${D:-0}"; m="$1"
if [ "$d" -ge 6 ]; then bash -c "sleep 45; true # $m"; exit 0; fi
D=$((d+1)) bash "$0" "$m" & D=$((d+1)) bash "$0" "$m" & wait
R
# No clock number: the exit code says WHICH limit ended the run. 125 is the cap, 124 would be the timeout (20 s) doing the work, so a cap
# that is removed or whose value is ignored gives 124 and goes red here (it cannot win a race against a slow machine, only against the timeout).
# The default cap (200) also trips on this tree, so the exit code alone cannot tell the given value from the default: the watchdog's message
# names the cap it enforced ("passed 40 tasks"), and that is pinned too.
KIT_CAPPED_NO_SYSTEMD=1 bash "$CR" --cap 40 --timeout 60 -- bash "$TMP/rec.sh" "$M3" >/dev/null 2>"$TMP/cap3.err"; rc=$?
eq "the watchdog stops a recursive group with 125 (not the timeout's 124)" 125 "$rc"
grep -q 'the group passed 40 tasks' "$TMP/cap3.err" && ok || bad "the watchdog did not enforce the given cap of 40: $(head -c 200 "$TMP/cap3.err")"
sleep 0.5; eq "no process of the recursive case is left" 0 "$(left "$M3")"
# with the systemd scope (when it works here) the kernel cap holds and the group is still gone after the exit
bash "$CR" --cap 40 --timeout 6 -- bash "$TMP/rec.sh" "$M3" >/dev/null 2>&1; rc=$?
case "$rc" in 124|125|0) ok ;; *) bad "scope mode: exit $rc" ;; esac
sleep 0.5; eq "scope mode: no process of the recursive case is left" 0 "$(left "$M3")"

# ── 4. a user who already runs MANY processes must not turn a small case red (the cap counts the group, never the user) ──
M4="$TMP/m4"; mkdir -p "$M4"
for i in $(seq 1 300); do sleep 120 & BG+=($!); done
out="$(KIT_CAPPED_NO_SYSTEMD=1 bash "$CR" --cap 20 -- bash -c 'for i in 1 2 3 4 5; do true & done; wait; echo fine' 2>&1)"; rc=$?
eq "300 other processes of the user: still exit 0" 0 "$rc"; eq "and the output is there" fine "$out"
for p in "${BG[@]}"; do kill "$p" 2>/dev/null; done; BG=(); wait 2>/dev/null

# ── 4b. a case that starts its OWN session (setsid, set -m) escapes the group: scope mode stops the whole scope by its unit name ──
# (the kernel kills by cgroup); the watchdog cannot see such a process, and --help says so. Mutant: drop the unit kill.
M7="$TMP/m7"; mkdir -p "$M7"
if systemd-run --user --scope -q -p TasksMax=50 true >/dev/null 2>&1; then
  bash "$CR" --timeout 2 -- bash -c "setsid bash -c 'sleep 46; true # $M7' & wait" >/dev/null 2>&1; rc=$?
  eq "scope mode: a timeout exits 124 with an own-session child" 124 "$rc"
  sleep 0.5; eq "scope mode: the own-session child is gone after a timeout" 0 "$(left "$M7")"
  bash "$CR" -- bash -c "setsid bash -c 'sleep 47; true # $M7' & exit 0" >/dev/null 2>&1; sleep 0.5
  eq "scope mode: the own-session child is gone after a clean exit" 0 "$(left "$M7")"
else echo "capped-run: scope-mode own-session cases skipped (no user systemd scope here)"; fi
out="$(bash "$CR" --help 2>&1)"; rc=$?
eq "--help exits 0" 0 "$rc"
case "$out" in *"a case that starts its own session escapes the group sweep"*"scope mode"*) ok ;; *) bad "--help does not state the own-session limit: $out" ;; esac

# ── 4c. the own-group refusal: a command that did not get its own group is refused (exit 2) and the CALLER's group survives ──
# KIT_CAPPED_NO_SETSID=1 forces it. The caller here is a setsid wrapper with a sibling sleeper: killing "its own group" would kill both.
# Mutant: drop the `[ "$pgid" != "$mine" ]` guard.
M6="$TMP/m6"; mkdir -p "$M6"; rm -f "$TMP/m6.rc"
setsid -w bash -c "bash -c 'sleep 48; true # $M6' & KIT_CAPPED_NO_SETSID=1 KIT_CAPPED_NO_SYSTEMD=1 bash '$CR' -- sleep 3 >/dev/null 2>&1; echo \$? > '$TMP/m6.rc'" >/dev/null 2>&1
eq "no own group: exit 2" 2 "$(cat "$TMP/m6.rc" 2>/dev/null)"
eq "and the caller's sibling process survived" 1 "$(left "$M6")"
for p in $(pgrep -f -- "$M6"); do [ "$p" = "$$" ] || { pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; }; done   # its `sleep 48` child first: a child of a killed parent runs out its sleep under init

# ── 5. usage errors ──
bash "$CR" >/dev/null 2>&1; eq "no command: exit 2" 2 "$?"
bash "$CR" --cap x -- true >/dev/null 2>&1; eq "a bad --cap: exit 2" 2 "$?"
bash "$CR" --timeout 0 -- true >/dev/null 2>&1; eq "a bad --timeout: exit 2" 2 "$?"

# ── 6. the group-id seam: KIT_CAPPED_PGID_FILE names the command's own group (job-run.sh signals it); unset, nothing is written ──
KIT_CAPPED_NO_SYSTEMD=1 KIT_CAPPED_PGID_FILE="$TMP/pg" bash "$CR" -- bash -c 'cut -d" " -f5 /proc/$$/stat > '"$TMP"'/own' >/dev/null 2>&1
eq "the seam file holds the command's group id" "$(cat "$TMP/own" 2>/dev/null)" "$(cat "$TMP/pg" 2>/dev/null)"
rm -f "$TMP/pg"; KIT_CAPPED_NO_SYSTEMD=1 bash "$CR" -- true >/dev/null 2>&1; [ ! -e "$TMP/pg" ] && ok || bad "no seam file without the seam"

echo "capped-run: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
