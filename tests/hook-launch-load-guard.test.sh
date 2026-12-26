#!/usr/bin/env bash
# Tests for hooks/launch-load-guard.py: a session launch that NAMES its machine (recycle-sibling.sh --here / --host) is asked of
# where-to-run.sh; the busier machine is refused unless WHERE_REASON states why, the memory floor is refused (except a --here
# recycle of a name that runs here), anything that is no verdict is allowed. where-to-run.sh is a stand-in.
# Run: bash tests/hook-launch-load-guard.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 || { echo "hook-launch-load-guard: SKIP (no python3)"; exit 0; }
H="$ROOT/hooks/launch-load-guard.py"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# the stand-in: logs its args; answers STUB_<MACHINE> = "<exit>|<line>"
cat > "$TMP/where.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WLOG"
case "$*" in
  "session --on here") a="${STUB_HERE:-0|where-to-run: here allowed (CPU 10%)}" ;;
  "session --on second") a="${STUB_SECOND:-0|where-to-run: second allowed (CPU 10%)}" ;;
  *) exit 64 ;;
esac
[ -z "${STUB_SLEEP:-}" ] || sleep "$STUB_SLEEP"
printf '%s\n' "${a#*|}"; exit "${a%%|*}"
EOF
chmod +x "$TMP/where.sh"
P="$TMP/proc"; mkdir -p "$P/900"; printf 'claude\0--name\0Sib7\0--model\0m\0' > "$P/900/cmdline"
BUSY="3|where-to-run: REFUSED: this machine is the busier machine (CPU 80% against 10%)"
FLOOR="4|where-to-run: REFUSED: this machine is under the memory floor"
run() {  # run <command> [env pairs...]
  local c=$1; shift
  : > "$TMP/wlog"
  feed "$H" "$(mkjson Bash command "$c")" LAUNCH_LOAD_WHERE="$TMP/where.sh" WLOG="$TMP/wlog" LAUNCH_LOAD_PROC_ROOT="$P" "$@"
}
asked() { cat "$TMP/wlog"; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }   # <label> <unwanted substring> <got>
R=scripts/recycle-sibling.sh

# ---- the busier machine
has "--here on the busier machine: refused" "rc=2" "$(run "bash $R Sib9 --here" STUB_HERE="$BUSY")"
has "the refusal shows where-to-run's line" "busier machine (CPU 80% against 10%)" "$(run "bash $R Sib9 --here" STUB_HERE="$BUSY")"
has "a --here recycle of a name that runs here: the refusal says to leave out --here" "leave out --here and the recycle replaces it where it runs" "$(run "bash $R Sib7 --here" STUB_HERE="$BUSY")"
hasnt "a name that does not run here: no such line" "replaces it where it runs" "$(run "bash $R Sib9 --here" STUB_HERE="$BUSY")"
hasnt "a --host refusal of a name that runs here: the leave-out---here line stays off (it is for --here only)" "replaces it where it runs" "$(run "bash $R --host u@box Sib7" STUB_SECOND="$BUSY")"
has "the refusal names the way out" 'WHERE_REASON="<why>"' "$(run "bash $R Sib9 --here" STUB_HERE="$BUSY")"
eq "it asked about this machine" "session --on here" "$(run "bash $R Sib9 --here" STUB_HERE="$BUSY" >/dev/null; asked)"
has "--host on the busier machine: refused" "rc=2" "$(run "bash $R --host u@box Sib9" STUB_SECOND="$BUSY")"
eq "--host: it asked about the second machine" "session --on second" "$(run "bash $R --host u@box Sib9" STUB_SECOND="$BUSY" >/dev/null; asked)"
has "a stated reason passes" "rc=0" "$(run "WHERE_REASON='the GPU is here' bash $R Sib9 --here" STUB_HERE="$BUSY")"
has "and says so" "allowed on the stated WHERE_REASON" "$(run "WHERE_REASON='the GPU is here' bash $R Sib9 --here" STUB_HERE="$BUSY")"
has "env WHERE_REASON=... passes" "rc=0" "$(run "env WHERE_REASON=x bash $R Sib9 --here" STUB_HERE="$BUSY")"
has "an export earlier in the command passes" "rc=0" "$(run "export WHERE_REASON=x; bash $R Sib9 --here" STUB_HERE="$BUSY")"
has "an EMPTY reason is no reason" "rc=2" "$(run "WHERE_REASON= bash $R Sib9 --here" STUB_HERE="$BUSY")"
has "a launch inside bash -c is judged" "rc=2" "$(run "bash -c 'bash $R Sib9 --here'" STUB_HERE="$BUSY")"
has "a launch run directly (./path) is judged" "rc=2" "$(run "./$R Sib9 --here" STUB_HERE="$BUSY")"

# ---- the memory floor
has "--here under the floor, a new name: refused" "rc=2" "$(run "bash $R Sib9 --here" STUB_HERE="$FLOOR")"
has "the floor refusal says no reason overrides it" "No reason overrides the memory floor" "$(run "WHERE_REASON=x bash $R Sib9 --here" STUB_HERE="$FLOOR")"
has "--here under the floor, a name that runs here (a recycle adds none): allowed" "rc=0" "$(run "bash $R Sib7 --here" STUB_HERE="$FLOOR")"
has "--host under the floor: refused" "rc=2" "$(run "bash $R --host u@box Sib7" STUB_SECOND="$FLOOR")"

# ---- not judged / allowed
has "a quiet machine: allowed" "rc=0" "$(run "bash $R Sib9 --here")"
eq "no --here and no --host: the launcher places it, never asked" "" "$(run "bash $R Sib9" STUB_HERE="$BUSY" >/dev/null; asked)"
eq "--dry-run is not judged" "" "$(run "bash $R --dry-run Sib9 --here" STUB_HERE="$BUSY" >/dev/null; asked)"
eq "DRY_RUN=1 in front is not judged" "" "$(run "DRY_RUN=1 bash $R Sib9 --here" STUB_HERE="$BUSY" >/dev/null; asked)"
eq "the name in an echo is prose" "" "$(run "echo bash $R Sib9 --here" STUB_HERE="$BUSY" >/dev/null; asked)"
eq "the name in a grep is prose" "" "$(run "grep -n here $R" STUB_HERE="$BUSY" >/dev/null; asked)"
eq "a commit message naming it is prose" "" "$(run "git commit -m 'bash $R Sib9 --here'" STUB_HERE="$BUSY" >/dev/null; asked)"
eq "bash -n (a syntax check) is not a launch" "" "$(run "bash -n $R" STUB_HERE="$BUSY" >/dev/null; asked)"
eq "a heredoc body is text" "" "$(run "cat > f <<'EOF'
bash $R Sib9 --here
EOF" STUB_HERE="$BUSY" >/dev/null; asked)"
has "no verdict (exit 70): allowed with a note" "rc=0" "$(run "bash $R Sib9 --here" STUB_HERE="70|broken")"
has "a missing where-to-run.sh: allowed with a note" "no verdict" "$(feed "$H" "$(mkjson Bash command "bash $R Sib9 --here")" LAUNCH_LOAD_WHERE="$TMP/none.sh")"
has "a where-to-run.sh that hangs: allowed after the timeout" "rc=0" "$(run "bash $R Sib9 --here" STUB_HERE="$BUSY" STUB_SLEEP=5 LAUNCH_LOAD_TIMEOUT=1)"
has "LAUNCH_LOAD_GUARD=off switches it off" "rc=0" "$(run "bash $R Sib9 --here" STUB_HERE="$BUSY" LAUNCH_LOAD_GUARD=off)"
for stdin in 'not json' '' '{}' '{"tool_name":"Bash","tool_input":{}}'; do eq "fail open on [$stdin]" "rc=0 " "$(feed "$H" "$stdin")"; done
# the switch: with the safety guards off (no KIT_HOOKS_CHECK_ONLY, no repo marker) the hook allows everything
out="$(printf '%s' "$(mkjson Bash command "bash $R Sib9 --here" "$TMP")" | env -i PATH="$PATH" HOME="$HOME" LAUNCH_LOAD_WHERE="$TMP/where.sh" WLOG="$TMP/wlog" STUB_HERE="$BUSY" python3 -I "$H" 2>&1; echo "rc=$?")"
eq "safety guards off: allowed, no question asked" "rc=0" "$out"
finish hook-launch-load-guard
