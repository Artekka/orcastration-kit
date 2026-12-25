#!/usr/bin/env bash
# Guard for scripts/env.sh: each tree must build into ITS OWN cargo target dir.
# Usage: bash scripts/test-env.sh        Last line: "TEST-ENV ALL PASS (<n> checks)" or "TEST-ENV FAILED <n>".
#
# Makes two throwaway worktrees of HEAD in a unique mktemp dir (A, and B = A plus one extra #[test] in
# core's fixtures_test), copies THIS tree's env.sh + gate.sh into both, then checks:
#   T4 FIRST, the cross-tree repro, order B, A, B, with A's files forced OLDER than B's build (the
#      condition under which a shared dir hands A B's binary): each run must report its own count
#   T1 derivation: root == subdir, A != B, name shape, the dir exists after sourcing (deploy writes into it)
#   T2 a caller-set dir OUTSIDE the rust dir ($OBSERVATORY_RUST_DIR, default ~/observatory-rust) survives sourcing, gate.sh, gate-throttle (normalized)
#   (T2's throttle check and T7 use the throttle env.sh's obs_throttle finds; with none they print SKIP.
#    Finding it, and running unthrottled without one: scripts/test-throttle-find.sh)
#   T3 table of spellings: refused ones exit non-zero with REFUSED; own-dir spellings resolve to own
#   T5 refusal under `bash -i scripts/gate.sh` stops the gate; interactive sourcing unsets the value
#   T6 job cap: default 6, OBSERVATORY_BUILD_JOBS knob, a caller-set CARGO_BUILD_JOBS wins
#   T7 queue (private throttle runtime): with every slot held, cargo-q.sh and gate.sh WAIT, then run once a
#      slot frees; inside a slot (OBS_QUEUE_HELD, or run by the throttle itself) cargo-q.sh does not queue again;
#      a STALE running file (parent not the throttle, or a throttle-named parent whose file names another
#      command) does not count as a slot: cargo-q.sh still waits; a wrapper between the throttle and cargo-q.sh
#      (timeout, /usr/bin/time, bash -c) does not make it queue a second time (one slot acquired, it runs)
#   T8 the compile cache is on in the trees T4 built (so T4 proves the cross-tree guard UNDER the cache):
#      RUSTC_WRAPPER is sccache, AND sccache's request counter rose during T4's first build by at least the
#      number of crates cargo compiled there (a server-wide counter: another build can add, none can subtract);
#      SKIP when sccache is not installed under the rust dir
# Concurrent runs are safe (unique paths). Writes only under its mktemp dir and the two trees' target
# dirs under <rust dir>/targets; all removed on exit.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# The throttle env.sh finds (obs_throttle); none = the throttle checks (T2 via the throttle, T7) SKIP.
THR=$(. "$ROOT/scripts/env.sh" >/dev/null && obs_throttle) || { echo "TEST-ENV FAILED throttle lookup"; exit 1; }
# Every compile is queued: outside a throttle slot, re-run this whole test inside one.
[ -z "$THR" ] || (. "$ROOT/scripts/env.sh" && obs_in_slot) || exec bash "$THR" bash "$ROOT/scripts/test-env.sh" "$@"
export OBS_QUEUE_HELD=1
BASE=$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/observatory-test-env.XXXXXX") || exit 1
# This tree's folder inside its git repo ("" at the repo root): A and B are that folder in each worktree.
PFX=$(git -C "$ROOT" rev-parse --show-prefix)
WA=$BASE/te-a; WB=$BASE/te-b; A=$WA/$PFX; B=$WB/$PFX; A=${A%/}; B=${B%/}; CUSTOM=$BASE/custom-target
OR=${OBSERVATORY_RUST_DIR:-$HOME/observatory-rust}
FX=crates/core/tests/fixtures_test.rs
td() { (cd "$1" && unset CARGO_TARGET_DIR && . "$(git rev-parse --show-toplevel)/${PFX}scripts/env.sh" && echo "$CARGO_TARGET_DIR"); }
cleanup() {
  for t in "$WA" "$WB"; do
    [ -d "$t" ] || continue
    d=$(td "$t" 2>/dev/null); case "$d" in "$OR/targets/station-te-"?-????????) rm -rf "$d" ;; esac
    git -C "$ROOT" worktree remove --force "$t" 2>/dev/null
  done
  rm -rf "$BASE"
}
trap cleanup EXIT
for w in "$WA" "$WB"; do
  git -C "$ROOT" worktree add -q --detach "$w" HEAD || { echo "TEST-ENV FAILED setup"; exit 1; }
  t=$w/$PFX
  for f in env.sh gate.sh cargo-q.sh; do cp "$ROOT/scripts/$f" "$t/scripts/$f"; done
  if [ -n "$THR" ]; then
    cp "$THR" "$t/scripts/gate-throttle.sh"
    # Newer kit throttles source helpers that sit beside them (lib-*.sh): copy those too.
    for l in "$(dirname "$THR")"/lib-*.sh; do [ -f "$l" ] && cp "$l" "$t/scripts/"; done
  else rm -f "$t/scripts/gate-throttle.sh"; fi
done
printf '\n#[test]\nfn only_in_tree_b() {}\n' >> "$B/$FX"
na=$(grep -c '^#\[test\]' "$A/$FX"); nb=$(grep -c '^#\[test\]' "$B/$FX")

nf=0; np=0
ok() { echo "PASS $1"; np=$((np+1)); }
bad() { echo "FAIL $1"; nf=$((nf+1)); }
chk() { if [ "$2" = "$3" ]; then ok "$1 ($2)"; else bad "$1: got '$2' want '$3'"; fi; }
[ "$nb" -eq $((na+1)) ] && ok "T0 test sets differ ($na vs $nb)" || bad "T0 setup: $na vs $nb"

# T4 first: nothing has built tree A yet.
fixtures() { (cd "$1" && unset CARGO_TARGET_DIR && . scripts/env.sh && cargo test -p observatory-core --test fixtures_test 2>&1) |
  tee "${2:-/dev/null}" | grep -E '^test result:' | sed -E 's/.*ok\. ([0-9]+) passed.*/\1/'; }
screq() { "$OR/sccache/bin/sccache" --show-stats --stats-format json 2>/dev/null |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["stats"]["compile_requests"])' 2>/dev/null; }
r0=$(screq)
chk "T4 tree b runs its own fixtures_test" "$(fixtures "$B" "$BASE/t4-b.out")" "$nb"
r1=$(screq); ncomp=$(grep -c '^ *Compiling ' "$BASE/t4-b.out")
find "$A" -path "$A/.git" -prune -o -type f -exec touch -d '2 days ago' {} +
chk "T4 tree a (sources older than b's build) runs its own" "$(fixtures "$A")" "$na"
chk "T4 tree b again" "$(fixtures "$B")" "$nb"

ta=$(td "$A"); tb=$(td "$B")
chk "T1 subdir == root" "$(td "$A/crates/core")" "$ta"
[ "$ta" != "$tb" ] && ok "T1 trees differ" || bad "T1 trees share $ta"
case "$ta" in "$OR/targets/station-te-a-"????????) ok "T1 name shape" ;; *) bad "T1 name shape $ta" ;; esac
[ -d "$ta" ] && ok "T1 dir exists after sourcing" || bad "T1 $ta not created"
nd=$(cd "$A" && CARGO_TARGET_DIR=$CUSTOM/new bash -c '. scripts/env.sh && [ -d "$CARGO_TARGET_DIR" ] && echo yes')
chk "T1 an override dir is created too" "$nd" "yes"

src() { (cd "$A" && CARGO_TARGET_DIR=$1 bash -c '. scripts/env.sh && echo "$CARGO_TARGET_DIR"' 2>/dev/null); }
chk "T2 outside override respected" "$(src "$CUSTOM")" "$CUSTOM"
chk "T2 outside override normalized" "$(src "$CUSTOM//x/../")" "$CUSTOM"
got=$(cd "$A" && CARGO_TARGET_DIR=$CUSTOM timeout 20 bash scripts/gate.sh 2>&1 | grep '^gate target:')
chk "T2 override survives gate.sh" "$got" "gate target: $CUSTOM"
if [ -n "$THR" ]; then
got=$(cd "$A" && CARGO_TARGET_DIR=$CUSTOM KIT_RUNTIME_DIR=$BASE/rt-t2 GATE_SLOTS=99 timeout 60 bash scripts/gate-throttle.sh bash scripts/gate.sh 2>&1 | grep '^gate target:')
chk "T2 override survives gate-throttle" "$got" "gate target: $CUSTOM"
else echo "SKIP T2 override survives gate-throttle (no gate-throttle.sh found)"; fi

ln -s "$OR/target" "$BASE/link-to-old"
rel_old=$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$OR/target" "$A")
rel_b=$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$tb" "$A")
bname=${tb#"$OR/targets/"}; aname=${ta#"$OR/targets/"}
refuse=("$OR/target" "$OR/target/" "$OR/target//" "${OR%/*}//${OR##*/}/target" "$OR/./target"
  "$BASE/link-to-old" "$rel_old" "~/observatory-rust/target" "$OR//targets/$bname" "$rel_b" "$tb"
  "$OR" "$OR/targets" "$OR/anything-else")
for v in "${refuse[@]}"; do
  out=$(cd "$A" && CARGO_TARGET_DIR=$v bash -c '. scripts/env.sh && echo "LEAK $CARGO_TARGET_DIR"' 2>&1); rc=$?
  if [ $rc -ne 0 ] && echo "$out" | grep -q 'env.sh: REFUSED' && ! echo "$out" | grep -q LEAK; then
    ok "T3 refused '$v'"; else bad "T3 NOT refused '$v' (rc=$rc): $out"; fi
done
for v in "$ta" "$OR//targets/$aname" "$OR/targets/./$aname/" "$OR/x/../targets/$aname"; do
  chk "T3 own-dir spelling '$v' resolves to own" "$(src "$v")" "$ta"
done

out=$(cd "$A" && CARGO_TARGET_DIR=$OR/target timeout 20 bash -i scripts/gate.sh 2>&1); rc=$?
if [ $rc -ne 0 ] && ! echo "$out" | grep -qE '^gate tree|GATE PASS'; then ok "T5 bash -i gate.sh stops on refusal (rc=$rc)"
else bad "T5 bash -i gate.sh went on (rc=$rc): $(echo "$out" | grep -E '^gate' | head -2)"; fi
out=$(cd "$A" && CARGO_TARGET_DIR=$OR/target bash -ic '. scripts/env.sh; echo "rc=$? val=${CARGO_TARGET_DIR:-unset}"' 2>&1)
echo "$out" | grep -q 'rc=1 val=unset' && ok "T5 interactive source: return 1, value unset" || bad "T5 interactive: $out"

# T6 job cap
cap() { (cd "$A" && unset CARGO_TARGET_DIR && env "$@" bash -c '. scripts/env.sh && echo "$CARGO_BUILD_JOBS"'); }
chk "T6 default cap" "$(cap -u CARGO_BUILD_JOBS -u OBSERVATORY_BUILD_JOBS)" "6"
chk "T6 knob OBSERVATORY_BUILD_JOBS" "$(cap -u CARGO_BUILD_JOBS OBSERVATORY_BUILD_JOBS=5)" "5"
chk "T6 caller CARGO_BUILD_JOBS wins" "$(cap CARGO_BUILD_JOBS=4 OBSERVATORY_BUILD_JOBS=5)" "4"

# T7 queue, in a private throttle runtime with 2 slots, both held by sleepers
if [ -z "$THR" ]; then echo "SKIP T7 queue (no gate-throttle.sh found)"; else
RT7=$BASE/rt7; mkdir -p "$RT7"
# GATE_ALLOW_SECOND_SLOT: T7 queues several commands from ONE tree on purpose; a current kit throttle
# otherwise refuses a second one per worktree (older throttles ignore it).
q() { env -u OBS_QUEUE_HELD KIT_RUNTIME_DIR=$RT7 GATE_SLOTS=2 GATE_MAX_LOAD=999 GATE_POLL=1 GATE_ALLOW_SECOND_SLOT=1 "$@"; }
hold() { for i in 1 2; do q bash "$THR" sleep "$1" 2>/dev/null & done
  for _ in $(seq 50); do [ "$(ls "$RT7/running" 2>/dev/null | wc -l)" -ge 2 ] && return; sleep 0.2; done; }
hold 8
(cd "$A" && q bash scripts/cargo-q.sh --version > "$BASE/t7-q.out" 2>&1) & QP=$!
(cd "$A" && q bash scripts/gate.sh > "$BASE/t7-g.out" 2>&1) & GP=$!
# Most tickets seen over the 4 s wait, not a count at its end: the kit throttle's liveness check compares
# `ps` start times, which follow WSL's btime, and btime was seen jumping by seconds, so a waiter now and then
# deletes a LIVE waiter's ticket (queue order only; the slot locks still hold). Kit issue, reported.
tmax=0; for _ in $(seq 20); do t=$(ls "$RT7/queue" 2>/dev/null | grep -cE '^[0-9]{10}\.'); [ "$t" -gt "$tmax" ] && tmax=$t; sleep 0.2; done
grep -q '^cargo [0-9]' "$BASE/t7-q.out" && bad "T7 cargo-q ran while both slots were held" || ok "T7 cargo-q waits while both slots are held"
grep -q '^gate tree' "$BASE/t7-g.out" && bad "T7 gate.sh ran while both slots were held" || ok "T7 gate.sh waits while both slots are held"
[ "$tmax" -ge 2 ] && ok "T7 both took tickets in the queue (most seen: $tmax)" || bad "T7 tickets: most seen $tmax, now: $(ls "$RT7/queue")"
pkill -TERM -P $GP 2>/dev/null; kill $GP 2>/dev/null
wait $QP; grep -q '^cargo [0-9]' "$BASE/t7-q.out" && grep -q 'slot [0-9] acquired' "$BASE/t7-q.out" &&
  ok "T7 cargo-q runs once a slot frees" || bad "T7 cargo-q after release: $(cat "$BASE/t7-q.out")"
wait
hold 6
t0=$SECONDS
(cd "$A" && q env OBS_QUEUE_HELD=1 timeout 5 bash scripts/cargo-q.sh --version > "$BASE/t7-h.out" 2>&1)
grep -q '^cargo [0-9]' "$BASE/t7-h.out" && ok "T7 OBS_QUEUE_HELD: no second queue" || bad "T7 held cargo-q queued: $(cat "$BASE/t7-h.out")"
(cd "$A" && q env GATE_SLOTS=3 timeout 5 bash scripts/gate-throttle.sh bash scripts/cargo-q.sh --version > "$BASE/t7-p.out" 2>&1)
grep -q '^cargo [0-9]' "$BASE/t7-p.out" && ok "T7 run by the throttle: no second queue" || bad "T7 cargo-q under the throttle queued again: $(cat "$BASE/t7-p.out")"
wait
# stale running files, with both slots held: (s) the parent is a plain bash with a file for its pid (the
# shape of a pre-crash leftover whose pid got reused); (f) the parent is named gate-throttle.sh but the file
# for its pid names a different command (a leftover, not what it runs). Both must WAIT. Read the outputs while the slots are still held.
hold 9
mkdir -p "$BASE/fake"
printf '%s\n' 'f="$KIT_RUNTIME_DIR/running/$$"; printf "1\tx\tbash scripts/gate.sh\n" > "$f"' 'bash "$1" --version; :' \
  > "$BASE/fake/gate-throttle.sh"
(cd "$A" && q timeout 5 bash -c 'echo stale > "$KIT_RUNTIME_DIR/running/$$"; bash scripts/cargo-q.sh --version; :' > "$BASE/t7-s.out" 2>&1) &
(cd "$A" && q timeout 5 bash "$BASE/fake/gate-throttle.sh" "$A/scripts/cargo-q.sh" > "$BASE/t7-f.out" 2>&1) &
sleep 6
grep -q '^cargo [0-9]' "$BASE/t7-s.out" && bad "T7 stale file, non-throttle parent: cargo-q ran with both slots held" ||
  ok "T7 stale file, non-throttle parent: cargo-q still waits"
grep -q '^cargo [0-9]' "$BASE/t7-f.out" && bad "T7 stale file naming another command, throttle-named parent: cargo-q ran with both slots held" ||
  ok "T7 stale file naming another command, throttle-named parent: cargo-q still waits"
# the queued throttle of the stale-file case (obs_queue runs it as `gate-throttle.sh env OBS_QUEUE_HELD=1 bash <cargo-q.sh>`)
pkill -f "gate-throttle.sh env OBS_QUEUE_HELD=1 bash $A/scripts/cargo-q.sh" 2>/dev/null
wait
# wrappers between the throttle and cargo-q.sh: both slots held (30 s), the throttle gets a 3rd. A second
# queue would find no free slot and time out (no cargo output); a correct run takes ONE slot and runs.
hold 30
wrapped=("timeout 6 bash scripts/cargo-q.sh --version"
  "/usr/bin/time -v bash scripts/cargo-q.sh --version"
  "bash -c 'cd . && bash scripts/cargo-q.sh --version; rc=\$?; exit \$rc'")
for wcmd in "${wrapped[@]}"; do
  (cd "$A" && eval "q env GATE_SLOTS=3 timeout 8 bash scripts/gate-throttle.sh $wcmd" > "$BASE/t7-w.out" 2>&1)
  na=$(grep -c 'slot [0-9] acquired' "$BASE/t7-w.out")
  if grep -q '^cargo [0-9]' "$BASE/t7-w.out" && [ "$na" = 1 ]; then ok "T7 wrapped '${wcmd%% *}': one slot, no second queue"
  else bad "T7 wrapped '${wcmd%% *}' queued again (slots acquired: $na): $(tr '\n' '|' < "$BASE/t7-w.out")"; fi
done
# stop the 30 s holders: only throttles in THIS test's private runtime whose command is the sleep (a
# `pkill -f <text>` would also hit any process whose command line merely contains that text)
for f in "$RT7"/running/*; do
  p=${f##*/}; case "$p" in ''|*[!0-9]*) continue ;; esac
  [ "$(cut -s -f3- "$f" 2>/dev/null)" = "sleep 30" ] && kill "$p" 2>/dev/null
done
wait
fi

# T8 the cache was on for T4's builds
if [ ! -x "$OR/sccache/bin/sccache" ]; then echo "SKIP T8 compile cache (sccache is not installed under $OR)"; else
w=$(cd "$A" && unset CARGO_TARGET_DIR RUSTC_WRAPPER && bash -c '. scripts/env.sh && echo "$RUSTC_WRAPPER"')
case "$w" in */sccache/bin/sccache) ok "T8 RUSTC_WRAPPER in the trees is sccache ($w)" ;; *) bad "T8 no compile cache in the trees: '$w'" ;; esac
if [ -n "$r0" ] && [ -n "$r1" ] && [ "$ncomp" -gt 0 ] && [ $((r1 - r0)) -ge "$ncomp" ]; then
  ok "T8 T4's first build went through sccache ($((r1 - r0)) requests >= $ncomp crates compiled; server-wide counter)"
else bad "T8 T4's first build: sccache requests ${r0:-?} -> ${r1:-?} for $ncomp crates compiled"; fi
fi

if [ $nf -eq 0 ]; then echo "TEST-ENV ALL PASS ($np checks)"; else echo "TEST-ENV FAILED $nf"; exit 1; fi
