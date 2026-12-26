#!/usr/bin/env bash
# Tests for scripts/gate-priority.sh (the one writer of the priority list gate-throttle.sh reads) and the throttle's reading of
# its lines: "<path><TAB><epoch seconds>", or the old bare "<path>" (time = the file's mtime); a line older than
# GATE_PRIO_TTL_S (default 7200) is ignored, with one note. Run: bash tests/gate-priority.test.sh (needs flock, timeout)
set -u
unset TMUX TMUX_PANE
export KIT_GATE_MIN_FREE_GB=0
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; GP="$ROOT/scripts/gate-priority.sh"; GT="$ROOT/scripts/gate-throttle.sh"
command -v flock >/dev/null 2>&1 || { echo "gate-priority: skipped (no flock)"; exit 0; }
command -v timeout >/dev/null 2>&1 || { echo "gate-priority: skipped (no timeout)"; exit 0; }
TMP="$(mktemp -d)"; PIDS=()
HELD=()   # "pid:name" of every gate bg() started
# A gate whose hold has logged "end <name>" is leaving by itself: wait for it (an event, with a generous safety count) before a
# cleanup signals it, so no TERM lands inside its exit path and no state folder is removed under its deploy-mode monitor.
settle() { local e p n i; for e in ${HELD[@]+"${HELD[@]}"}; do p=${e%%:*}; n=${e#*:}; grep -qx "end $n" "$LOG" 2>/dev/null || continue; i=0; while kill -0 "$p" 2>/dev/null && [ "$i" -lt 1200 ]; do i=$((i+1)); sleep 0.05; done; done; }
cleanup() { settle; for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT
export KIT_RUNTIME_DIR="$TMP/rt" GATE_POLL=0.1 GATE_MAX_LOAD=1000000 LOG="$TMP/log" GATE_ALLOW_SECOND_SLOT=1 GATE_SLOTS=1
export KIT_DSTATE_COUNT_FILE="$TMP/dzero"; echo 0 > "$TMP/dzero"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
gp() { RC=0; OUT="$(bash "$GP" "$@" 2>"$TMP/gperr")" || RC=$?; ERR="$(cat "$TMP/gperr")"; }
F="$KIT_RUNTIME_DIR/gate-priority.txt"
mkdir -p "$TMP/train" "$TMP/other"; TRAIN="$(cd "$TMP/train" && pwd -P)"; OTHER="$(cd "$TMP/other" && pwd -P)"

# ---- the script
gp show; eq "P1 empty show exit 0" 0 "$RC"; has "P1 says empty" "empty" "$OUT"
gp set "$TRAIN"; eq "P2 set exit 0" 0 "$RC"; has "P2 says expiry" "expires in 120m" "$OUT"
eq "P2 file line is path TAB epoch" 1 "$(grep -cE "^$TRAIN	[0-9]{9,}$" "$F")"
gp show; has "P3 show lists it live" "$TRAIN" "$OUT"; has "P3 live" "live" "$OUT"
gp match "$TRAIN"; eq "P4 match exit 0" 0 "$RC"; has "P4 prints the line" "match" "$OUT"
gp match "$TRAIN/sub"; eq "P5 a subdirectory matches (prefix rule)" 0 "$RC"
gp match "$OTHER"; eq "P6 other dir no match" 1 "$RC"
gp set "$TRAIN"; eq "P7 set again keeps ONE line" 1 "$(wc -l < "$F")"
gp set "$OTHER"; eq "P8 two lines" 2 "$(wc -l < "$F")"
gp drop "$OTHER"; eq "P9 drop one" 1 "$(wc -l < "$F")"; gp match "$OTHER"; eq "P9 gone" 1 "$RC"
gp drop; gp match "$TRAIN"; eq "P10 drop all" 1 "$RC"
# expiry: a line 3 h old is not a match, and show says EXPIRED
printf '%s\t%s\n' "$TRAIN" "$(( $(date +%s) - 10800 ))" > "$F"
gp match "$TRAIN"; eq "P11 expired line = no match" 1 "$RC"; has "P11 says expired" "expired" "$ERR"
gp show; has "P11 show says EXPIRED" "EXPIRED" "$OUT"
GATE_PRIO_TTL_S=20000 gp match "$TRAIN"; eq "P12 TTL env widens it" 0 "$RC"
# old form: a bare line takes the file's mtime
printf '%s\n' "$TRAIN" > "$F"; gp match "$TRAIN"; eq "P13 bare line fresh = match" 0 "$RC"
touch -d '3 hours ago' "$F"; gp match "$TRAIN"; eq "P14 bare line, old file = expired" 1 "$RC"
# a set on a file with an old bare line carries it with its OLD time (never revived by the rewrite)
printf '%s\n' "$OTHER" > "$F"; touch -d '1 hour ago' "$F"; gp set "$TRAIN"
gp match "$OTHER"; eq "P15 carried bare line keeps its age (still live at 1 h)" 0 "$RC"
printf '%s\n' "$OTHER" > "$F"; touch -d '3 hours ago' "$F"; gp set "$TRAIN"
gp match "$OTHER"; eq "P16 an expired bare line is dropped by set" 1 "$RC"; eq "P16 one line left" 1 "$(wc -l < "$F")"
gp bogus; eq "P17 bad verb = exit 64" 64 "$RC"; gp set; eq "P18 set needs a path" 64 "$RC"
gp -h; eq "P19 help exit 0" 0 "$RC"

# ---- the throttle reads the TAB form and the TTL
HOLD="$TMP/hold.sh"
cat > "$HOLD" <<'HEOF'
#!/usr/bin/env bash
echo "start $1" >> "$LOG"
while [ ! -e "$(dirname "$LOG")/release-$1" ] && [ -d "$(dirname "$LOG")" ]; do sleep 0.05; done
echo "end $1" >> "$LOG"
HEOF
waitfor() { local i=0 n=$(( ${2:-10} * 20 )); while ! grep -qx "$1" "$LOG" 2>/dev/null; do i=$((i+1)); [ "$i" -gt "$n" ] && return 1; sleep 0.05; done; }
bg() { (cd "${2:-$TMP}" && exec bash "$GT" bash "$HOLD" "$1" 2>>"$TMP/err") & PIDS+=($!); HELD+=("$!:$1"); }
reset() { settle; for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; PIDS=(); HELD=(); rm -rf "$TMP/rt" "$LOG" "$TMP"/release-* "$TMP/err"; mkdir -p "$KIT_RUNTIME_DIR"; }
# a FRESH tab line gives the priority slot while the one normal slot is held
reset; bash "$GP" set "$TRAIN" >/dev/null
bg A; waitfor "start A" || bad "T1 A never started"
bg P "$TRAIN"; waitfor "start P" 5 && ok || bad "T1 a fresh priority line did not give the priority slot"
: > "$TMP/release-A"; : > "$TMP/release-P"; waitfor "end A"; waitfor "end P"
# an EXPIRED line is a normal slot: P waits behind A, and one stderr note says the line expired
reset; printf '%s\t%s\n' "$TRAIN" "$(( $(date +%s) - 10800 ))" > "$F"
bg A; waitfor "start A" || bad "T2 A never started"
bg P "$TRAIN"; sleep 1
grep -q "start P" "$LOG" && bad "T2 an expired priority line still gave the priority slot" || ok
has "T2 the throttle says the line expired" "expired" "$(cat "$TMP/err" 2>/dev/null)"
: > "$TMP/release-A"; waitfor "start P" 5 && ok || bad "T2 P never started after A"
: > "$TMP/release-P"; waitfor "end P"

echo "gate-priority.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
