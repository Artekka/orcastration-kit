#!/usr/bin/env bash
# Tests for the live-work refusal in scripts/recycle-sibling.sh: a session whose claude still has a live
# shell child (a background gate run, a loop) is NOT recycled without --force; MCP-style non-shell children
# never count; --dry-run lists what is live. The self-recycle path (the recycle running inside the seat's
# own tool shell) is covered by tests/recycle-inplace.test.sh, which must stay green with this check on.
# Run: bash tests/recycle-safety.test.sh   Linux only (SKIP elsewhere). Every `claude` is a stand-in process.
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
SUITE=recycle-safety
. "$(dirname "$0")/inplace-harness.sh"
FORBID=(FAKE_TERM_MODE=forbid)
launches_ge() { [ "$(nlaunch)" -ge "$1" ]; }
file_has() { grep -Eq -- "$2" "$1" 2>/dev/null; }

# A stand-in claude named <Name> whose child is <kind>: "shell" = a live `bash -c` (what the Bash tool leaves
# running), "plain" = a sleep (what an MCP server looks like to this check: not a shell). Records every pid.
fake_claude() {  # <name> <shell|plain>
  local body
  if [ "$2" = shell ]; then body='bash -c "sleep 120; true" & wait'; else body='sleep 120 & wait'; fi
  ( exec -a "claude --name $1 x" bash -c "$body" ) </dev/null >/dev/null 2>&1 &
  FC=$!; disown "$FC"; PIDS+=("$FC")
  wait_for "fake claude $1" pgrep -f "^claude --name ${1}( |\$)"
  wait_for "its child" pgrep -P "$FC"
  local c; for c in $(pgrep -P "$FC"); do PIDS+=("$c"); CHILD=$c; done
}
stop_fake() {  # kill the exact recorded pids of this fake and wait until its name is gone
  local q; for q in $(descendants "$FC"); do kill -KILL "$q" 2>/dev/null; done   # the sleep under a `bash -c` child too, or it runs out its 120 s under init
  kill -KILL "$CHILD" "$FC" 2>/dev/null
  wait_for "fake claude gone" bash -c "! pgrep -f '^claude --name ${1}( |\$)'"
}

# S1. a live shell child: dry-run lists it; a real run refuses with exit 3 and touches nothing
sandbox; n=$(nameFor S1)
fake_claude "$n" shell
recycle "${FORBID[@]}" -- --dry-run "$n"
rematch "S1 dry run lists the live shell" "^live work +${CHILD} " "$OUT"
has "S1 dry run says a real run refuses" "refuses (exit 3) without --force" "$OUT"
recycle "${FORBID[@]}" -- "$n"
eq "S1 real run exits 3" 3 "$RC"
has "S1 says why" "still has live shells" "$ERR"
has "S1 names the pid" "pid ${CHILD} " "$ERR"
has "S1 says how to override" "--force" "$ERR"
has "S1 names the allowed form" "Allowed form: ask '$n' to stop its own task" "$ERR"
alive "$FC" && ok || bad "S1 the old claude was killed"
alive "$CHILD" && ok || bad "S1 the live shell was killed"
eq "S1 nothing launched" 0 "$(nlaunch)"
absent "S1 the terminal was never called" "$SB/TERM-WAS-CALLED"

# S2. --force: the dry run says so, and a real run gets past the check (the forbidden terminal then stops it)
recycle "${FORBID[@]}" -- --dry-run --force "$n"
has "S2 dry run notes --force" "--force: a real run recycles anyway" "$OUT"
recycle "${FORBID[@]}" -- --force "$n"
ne "S2 --force does not refuse" 3 "$RC"
hasnt "S2 --force: no refusal text" "still has live shells" "$ERR"
stop_fake "$n"

# S3. a non-shell child (an MCP server, a sleep) is not live work
sandbox; n=$(nameFor S3)
fake_claude "$n" plain
recycle "${FORBID[@]}" -- --dry-run "$n"
rematch "S3 non-shell child: live work none" '^live work +none$' "$OUT"
stop_fake "$n"

# S4. no old process at all: live work none, no refusal
sandbox; n=$(nameFor S4)
recycle "${FORBID[@]}" -- --dry-run "$n"
rematch "S4 no old process: live work none" '^live work +none$' "$OUT"

# S5. The seat's self-recycle while its own tool shell is still alive. The seat runs the recycle from a shell
#     that is its claude's child; that shell is the recycle's ANCESTOR, so the first check skips it. The
#     detached copy is no longer below it, and in real use the tool shell can outlive the call by a moment
#     (here: `; sleep 3`), so the copy must not check again (the parent already did) or the seat would
#     refuse to recycle itself on its own tool call.
sandbox; n=$(nameFor S5)
printf self-recycle > "$SB/stub/mode.1"; printf term-trap > "$SB/stub/mode.2"
# The harness redirects the LAST command of SELF_RECYCLE_CMD (here the sleep), so the recycle writes its own files.
start_wrapper "$n" "SELF_RECYCLE_CMD=bash $(printf %q "$RECYCLE") --repo $SB/repo --terminal linux-xterm $n go --model haiku > $SB/stub/s5.out 2> $SB/stub/s5.err; sleep 3" \
  FAKE_TERM_MODE=forbid RECYCLE_DETACH_DELAY=1
OLD="$(launch_pid 1)"
wait_for "the seat's recycle call to print its log" file_has "$SB/stub/s5.out" 'log:'
logp="$(sed -n 's/.*log: //p' "$SB/stub/s5.out" | head -1)"
hasnt "S5 the seat's own call did not refuse" "still has live shells" "$(cat "$SB/stub/s5.err" 2>/dev/null)"
wait_for "the fresh claude" launches_ge 2
wait_for "old claude gone" not_alive "$OLD"
eq "S5 the old seat was SIGTERMed" "TERM" "$(cat "$SB/stub/sigterm.$OLD" 2>/dev/null)"
hasnt "S5 the detached copy did not refuse" "still has live shells" "$(cat "$logp" 2>/dev/null)"

# S6. An IDLE session: Claude Code runs the statusline as a short-lived `sh -c` child of claude every few
#     seconds, so a single look catches one now and then and refused an idle session (exit 3). Here the stand-in
#     claude keeps a fresh short `sh -c` child alive almost all the time; each lives well under the re-check
#     interval, so no single shell is there at both looks. `; true` keeps sh from exec'ing sleep (it stays sh).
sandbox; n=$(nameFor S6)
( exec -a "claude --name $n x" bash -c 'while :; do sh -c "sleep 0.3; true"; done' ) </dev/null >/dev/null 2>&1 &
FC=$!; disown "$FC"; PIDS+=("$FC")
wait_for "fake claude $n" pgrep -f "^claude --name ${n}( |\$)"
wait_for "its first transient sh" pgrep -P "$FC"
recycle "${FORBID[@]}" -- --dry-run "$n"
rematch "S6 transient sh children: live work none" '^live work +none$' "$OUT"
recycle "${FORBID[@]}" -- "$n"
ne "S6 a real run does not refuse an idle session" 3 "$RC"
hasnt "S6 no refusal text" "still has live shells" "$ERR"
# no bare `pid N` line (a child that exited mid-check printed one, with empty etime and args)
if printf '%s\n' "$OUT" "$ERR" | grep -Eq '^ *(pid +)?[0-9]+ *$'; then bad "S6 a bare pid line: $(printf '%s\n' "$OUT" "$ERR" | grep -E '^ *(pid +)?[0-9]+ *$')"; else ok; fi
kill -KILL "$FC" 2>/dev/null; pkill -KILL -P "$FC" 2>/dev/null
wait_for "fake claude gone" bash -c "! pgrep -f '^claude --name ${n}( |\$)'"

# S7. launch_live_shells in isolation, with a fake `ps` that serves one process table per look. Pins what S6
#     cannot see from outside: a shell counts only if the SAME process (pid + start time) is there at both
#     looks (the pids here are fake, so LAUNCH_NO_PROC=1 keeps /proc out of it), a shell that vanished is never printed as a bare
#     pid, and an empty first look still waits and looks again.
S7="$(mktemp -d)"; PIDS+=()
cat > "$S7/drv.sh" <<'DRV'
. "$LIB"
launch_is_ancestor() { return 1; }
sleep() { echo "$1" >> "$S7/slept"; }
ps() {
  case "$*" in
    "-A -o pid=,ppid=,comm=") n=$(( $(cat "$S7/n") + 1 )); echo "$n" > "$S7/n"; cat "$S7/table.$n" 2>/dev/null || cat "$S7/table.1" ;;
    "-o lstart= -p "*)       cat "$S7/lstart.$(cat "$S7/n").$4" 2>/dev/null ;;
    "-o etime= -p "*)        cat "$S7/etime.$4" 2>/dev/null ;;
    "-o args= -p "*)         cat "$S7/args.$4" 2>/dev/null ;;
  esac
}
launch_live_shells 100
DRV
s7() {  # <name> → output of launch_live_shells for the files currently in $S7
  echo 0 > "$S7/n"; rm -f "$S7/slept"
  LAUNCH_NO_PROC=1 LIB="$ROOT/scripts/lib-launch.sh" S7="$S7" bash "$S7/drv.sh" 2>&1
}
s7reset() { rm -f "$S7"/table.* "$S7"/lstart.* "$S7"/etime.* "$S7"/args.*; }
s7live() {  # a shell 200 under pid 100 at both looks, same start time
  s7reset
  echo "200 100 sh" > "$S7/table.1"; echo "200 100 sh" > "$S7/table.2"
  echo "Tue Oct 13 09:00:00 2026" > "$S7/lstart.1.200"; echo "Tue Oct 13 09:00:00 2026" > "$S7/lstart.2.200"
  echo " 01:23" > "$S7/etime.200"; echo "bash gate.sh --all" > "$S7/args.200"
}
s7live;                  eq "S7 the same shell at both looks is live work" "200 01:23 bash gate.sh --all" "$(s7)"
eq "S7 it waited the default 1.5 s between looks" "1.5" "$(cat "$S7/slept" 2>/dev/null)"
s7live; echo "Tue Oct 13 09:00:07 2026" > "$S7/lstart.2.200"
eq "S7 a REUSED pid (new start time at the second look) is not live" "" "$(s7)"
s7live; echo "201 100 sh" > "$S7/table.2"
eq "S7 a transient shell (a different pid at the second look) is not live" "" "$(s7)"
s7live; rm -f "$S7/etime.200"
eq "S7 a shell gone at print time prints nothing, not a bare pid" "" "$(s7)"
s7reset; echo "300 100 node" > "$S7/table.1"
eq "S7 no shell at the first look: nothing" "" "$(s7)"
[ -e "$S7/slept" ] && ok || bad "S7 returned at an empty first look (the second look must still run)"
s7live; rm -f "$S7"/lstart.*
eq "S7 a ps without lstart falls back to a pid-only match (never drops the shell)" "200 01:23 bash gate.sh --all" "$(s7)"
# With /proc (real pids, so no LAUNCH_NO_PROC): a shell the FIRST look missed counts only when /proc says it is older than the gap.
s7real() {  # [gap]: the stub sleep never waits, so a huge gap makes any live process "younger than the gap"
  echo 0 > "$S7/n"; rm -f "$S7/slept"; LAUNCH_LIVE_RECHECK="${1:-1.5}" LIB="$ROOT/scripts/lib-launch.sh" S7="$S7" bash "$S7/drv.sh" 2>&1; }
s7reset; echo "300 100 node" > "$S7/table.1"
echo "$$ 100 bash" > "$S7/table.2"   # this test script: seconds old by now, so older than the 1.5 s gap
case "$(s7real)" in "$$ "*) ok ;; *) bad "S7 a shell the first look missed, older than the gap, is live (/proc age)" ;; esac
sleep 30 & YP=$!; PIDS+=("$YP")
echo "$YP 100 bash" > "$S7/table.2"  # a process started a moment ago: a statusline-like blink, not work
eq "S7 a shell the first look missed and younger than the gap is not live" "" "$(s7real 100000)"
kill "$YP" 2>/dev/null
rm -rf "$S7"

# S8. --force-children is the same override under its documented name: the dry run says so, a real run is not refused.
sandbox; n=$(nameFor S8)
fake_claude "$n" shell
recycle "${FORBID[@]}" -- --dry-run --force-children "$n"
has "S8 dry run notes --force-children" "--force: a real run recycles anyway" "$OUT"
recycle "${FORBID[@]}" -- --force-children "$n"
ne "S8 --force-children does not refuse" 3 "$RC"
hasnt "S8 no refusal text" "still has live shells" "$ERR"
stop_fake "$n"

# S9. launch_term_old signals the NAMED pids only, and only while each still is that session: a pid that is gone, or
#     was reused by another program, is skipped with a line. A fake `ps` and `kill` pin it without a real signal.
S9="$(mktemp -d)"
cat > "$S9/drv.sh" <<'DRV'
. "$LIB"
ps() { cat "$S9/args.$4" 2>/dev/null; }          # ps -o args= -p <pid>
kill() { echo "$*" >> "$S9/killed"; }
launch_term_old Orca 111 222 333 444
DRV
echo "claude --name Orca x" > "$S9/args.111"                 # still the session
echo "sleep 300" > "$S9/args.222"                            # the pid was reused by something else
: > "$S9/args.333"                                           # gone: ps prints nothing
echo "claude --name Orcastra x" > "$S9/args.444"             # another session whose name starts the same
out9="$(LIB="$ROOT/scripts/lib-launch.sh" S9="$S9" bash "$S9/drv.sh" 2>&1)"
eq "S9 only the pid that is still the session is signalled" "-TERM 111" "$(cat "$S9/killed" 2>/dev/null)"
has "S9 the reused pid is named as skipped" "not signalling pid 222" "$out9"
has "S9 the gone pid is named as skipped" "not signalling pid 333" "$out9"
has "S9 a longer name is another session" "not signalling pid 444" "$out9"
rm -rf "$S9"

# S10. No pattern kill anywhere in the launch scripts: the hand-run instructions and the code signal a pid, never `pkill`.
if grep -nE '(^|[^a-z_])pkill[[:space:]]' "$ROOT/scripts/recycle-sibling.sh" "$ROOT/scripts/lib-launch.sh" "$ROOT/scripts/sibling-shell.sh" "$ROOT/scripts/start-team.sh" | grep -v '^[^:]*:[0-9]*:[[:space:]]*#'; then
  bad "S10 a launch script uses or recommends pkill"; else ok; fi
sandbox; n=$(nameFor S10)
recycle "${FORBID[@]}" -- --terminal manual "$n"
rematch "S10 the manual help names the safe form" 'kill -TERM <pid>' "$OUT$ERR"
renomatch "S10 the manual help does not suggest pkill" 'pkill' "$OUT$ERR"

# S11. A model the CLI refuses leaves the old session ALONE: exit 64 before anything is touched. The stand-in CLI
#      answers the unknown-model way (a real preflight, MODEL_PREFLIGHT back on for this case).
sandbox; n=$(nameFor S11)
mkdir -p "$SB/pfbin"
cat > "$SB/pfbin/claude" <<'PF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo "9.9.9 (Stand-in)"; exit 0; fi
echo "$*" >> "$SB_PF_CALLS"
if [ "${PF_MODE:-unknown}" = unknown ]; then echo '{"result":"There is an issue with the selected model (x).","modelUsage":{}}'
else echo '{"result":"ok","modelUsage":{"x":{"inputTokens":1}}}'; fi
PF
chmod +x "$SB/pfbin/claude"
fake_claude "$n" plain
PFENV=("PATH=$SB/pfbin:$SB/bin:$PATH" "MODEL_PREFLIGHT=1" "SB_PF_CALLS=$SB/pf.calls")
recycle "${FORBID[@]}" "${PFENV[@]}" -- "$n" go --model claude-opus-9-9
eq "S11 an unknown full id exits 64" 64 "$RC"
has "S11 says the CLI does not know it" "does not know the model 'claude-opus-9-9'" "$ERR"
alive "$FC" && ok || bad "S11 the old claude was touched"
eq "S11 nothing launched" 0 "$(nlaunch)"
absent "S11 the terminal was never called" "$SB/TERM-WAS-CALLED"
# the same id once the CLI knows it: the preflight passes and the recycle goes on (the forbidden terminal then stops it)
recycle "${FORBID[@]}" "${PFENV[@]}" PF_MODE=ok -- "$n" go --model claude-opus-9-9
hasnt "S11 a known id is not refused by the guard" "does not know the model" "$ERR"
# a dry run never calls the CLI
rm -f "$SB/pf.calls"; recycle "${FORBID[@]}" "${PFENV[@]}" -- --dry-run "$n" go --model claude-opus-9-9
[ ! -e "$SB/pf.calls" ] && ok || bad "S11 a dry run called the CLI"
stop_fake "$n"

# S12. Offline shape refusal reaches the launcher: a family name plus a version without claude- is refused before
#      anything else, on both recycle-sibling.sh and start-team.sh (MODEL_PREFLIGHT=0 is the harness default).
sandbox; n=$(nameFor S12)
recycle "${FORBID[@]}" -- --dry-run "$n" go --model 'fable-5-2[1m]'
eq "S12 recycle refuses fable-5-2[1m]" 64 "$RC"; has "S12 names the claude- prefix" "needs the claude- prefix" "$ERR"
run_in_sb -- bash "$ROOT/scripts/start-team.sh" --dry-run --repo "$SB/repo" --terminal linux-xterm --model opus-5-5
eq "S12 start-team refuses opus-5-5" 64 "$RC"; has "S12 start-team names the claude- prefix" "needs the claude- prefix" "$ERR"

# S13. No path signals the old session before the preflight verdict, in place too: a wrapper-run old claude, a model the CLI refuses
#      -> exit 64, the old claude never got a SIGTERM (term-trap records one), no hand-off was written, nothing launched again.
sandbox; n=$(nameFor S13); mk_pfbin
start_wrapper "$n" STUB_MODE=term-trap
OLD13="$(launch_pid 1)"
recycle "${FORBID[@]}" "${PFENV[@]}" -- "$n" go --model claude-opus-9-9
eq "S13 an unknown model exits 64" 64 "$RC"
sleep 1
alive "$OLD13" && ok || bad "S13 the old claude died"
absent "S13 the old claude never received a SIGTERM" "$SB/stub/sigterm.$OLD13"
absent "S13 no hand-off was written" "$SB/state/$n.next"
eq "S13 nothing was launched again" 1 "$(nlaunch)"

# S14. The preflight in start-team.sh is real (mutant: the line deleted): an unknown full id exits 64 before any window opens.
sandbox; mk_pfbin
run_in_sb "${PFENV[@]}" FAKE_TERM_MODE=forbid -- bash "$ROOT/scripts/start-team.sh" --repo "$SB/repo" --terminal linux-xterm --siblings 0 --model claude-opus-9-9
eq "S14 start-team refuses an unknown full id" 64 "$RC"; has "S14 says the CLI does not know it" "does not know the model" "$ERR"
absent "S14 no window was opened" "$SB/TERM-WAS-CALLED"
[ -s "$SB/pf.calls" ] && ok || bad "S14 the CLI was never asked"

# S15/S16. The two kill sites really use launch_term_old: a `ps` stand-in says the old pid is no longer the session (its argv reads as
#      another program), so the recycle must NOT signal it. A plain kill -TERM at either site (mutants) would end the old claude.
mk_ps_reuse() {  # <pid file>: ps -o args= -p <that pid> prints "sleep 300"; everything else is the real ps
  local real; real="$(command -v ps)"; mkdir -p "$SB/psbin"
  printf '%s\n' '#!/usr/bin/env bash' "if [ \"\${1:-}\" = -o ] && [ \"\${2:-}\" = args= ] && [ \"\${3:-}\" = -p ] && [ \"\${4:-}\" = \"\$(cat '$1' 2>/dev/null)\" ]; then echo 'sleep 300'; exit 0; fi" "exec $real \"\$@\"" > "$SB/psbin/ps"
  chmod +x "$SB/psbin/ps"
}
# S15 (lib-launch.sh in-place site): the old claude runs under the wrapper
sandbox; n=$(nameFor S15)
start_wrapper "$n" STUB_MODE=term-trap
OLD15="$(launch_pid 1)"; printf '%s' "$OLD15" > "$SB/ps-reuse"; mk_ps_reuse "$SB/ps-reuse"
recycle "${FORBID[@]}" "PATH=$SB/psbin:$SB/bin:$PATH" RECYCLE_INPLACE_TIMEOUT=2 RECYCLE_CLAIMED_GRACE=1 -- "$n" go --model haiku
has "S15 in-place: the re-check refused the pid" "not signalling pid $OLD15" "$ERR"
sleep 1; alive "$OLD15" && ok || bad "S15 the old claude was signalled although it no longer looked like the session"
absent "S15 no SIGTERM reached it" "$SB/stub/sigterm.$OLD15"
# S16 (recycle-sibling.sh new-tab site): an old claude that is not under any wrapper
sandbox; n=$(nameFor S16)
fake_claude "$n" plain
printf '%s' "$FC" > "$SB/ps-reuse"; mk_ps_reuse "$SB/ps-reuse"
recycle "PATH=$SB/psbin:$SB/bin:$PATH" STUB_MODE=term-trap -- "$n" go --model haiku
has "S16 new-tab: the re-check refused the pid" "not signalling pid $FC" "$ERR"
alive "$FC" && ok || bad "S16 the old claude was signalled although it no longer looked like the session"
for q in $(descendants "$FC"); do kill -KILL "$q" 2>/dev/null; done; kill -KILL "$CHILD" "$FC" 2>/dev/null   # the fresh session (a stub) is reaped by the harness cleanup

# S17-S19. The live-shell look must not depend on a ps answer that can wobble (it failed now and then on a busy PC,
#      so a live shell was reported as none and a real run went on to recycle). Each case wraps ps with a stand-in that breaks ONE
#      answer the way a busy or clock-stepping host does, and the dry run must still list the live shell and say a real run refuses.
mk_ps_wobble() {  # <mode> <pid to hide>: everything is the real ps except the one answer the mode breaks
  local real; real="$(command -v ps)"; mkdir -p "$SB/psbin" "$SB/pswob"
  printf '%s' "$1" > "$SB/pswob/mode"; printf '%s' "$2" > "$SB/pswob/pid"
  cat > "$SB/psbin/ps" <<WOB
#!/usr/bin/env bash
d="$SB/pswob"; real="$real"; mode="\$(cat "\$d/mode")"; a="\$*"
bump() { local n=0; [ -f "\$d/n.\$1" ] && n=\$(cat "\$d/n.\$1"); n=\$((n + 1)); echo "\$n" > "\$d/n.\$1"; echo "\$n"; }
case "\$mode:\$a" in
  clock:*"-o lstart= -p"*)  # the wall clock stepped between two looks: every second answer reads one second later
    out="\$("\$real" "\$@")"; if [ \$(( \$(bump lstart) % 2 )) = 0 ]; then printf '%s +1s\\n' "\$out"; else printf '%s\\n' "\$out"; fi; exit 0 ;;
  hide-first:"-A -o pid=,ppid=,comm="*)  # the first process table misses the shell
    if [ "\$(bump table)" = 1 ]; then "\$real" "\$@" | grep -v "^ *\$(cat "\$d/pid") "; exit 0; fi ;;
  hide-second:"-A -o pid=,ppid=,comm="*)  # the SECOND process table misses the shell
    if [ "\$(bump table)" = 2 ]; then "\$real" "\$@" | grep -v "^ *\$(cat "\$d/pid") "; exit 0; fi ;;
  fail-second:"-A -o pid=,ppid=,comm="*) [ "\$(bump table)" = 2 ] && exit 1 ;;  # the second ps fails outright
  fail-first:"-A -o pid=,ppid=,comm="*) [ "\$(bump table)" = 1 ] && exit 1 ;;   # the first ps fails outright
  no-etime:*"-o etime= -p"*) exit 1 ;;  # a busy host: no elapsed time for the pid
esac
exec "\$real" "\$@"
WOB
  chmod +x "$SB/psbin/ps"
}
wobble_case() {  # <tag> <mode> <what the broken answer is>
  sandbox; n=$(nameFor "$1")
  fake_claude "$n" shell
  # The look gap is the line between a statusline and work: a shell the first look missed counts only when it is older than the
  # gap (1.5 s). A real gate run is; this stand-in must be too, or a fast host races it (run 16 of 20 failed S18 that way).
  wait_for "the shell to be older than the look gap" bash -c "[ \"\$(ps -o etimes= -p $CHILD | tr -d ' ')\" -ge 3 ]"
  mk_ps_wobble "$2" "$CHILD"
  recycle "${FORBID[@]}" "PATH=$SB/psbin:$SB/bin:$PATH" -- --dry-run "$n"
  rematch "$1 dry run lists the live shell although $3" "^live work +${CHILD} " "$OUT"
  has "$1 dry run says a real run refuses" "refuses (exit 3) without --force" "$OUT"
  rm -f "$SB"/pswob/n.*   # the real run meets the same broken first answer
  recycle "${FORBID[@]}" "PATH=$SB/psbin:$SB/bin:$PATH" -- "$n"
  eq "$1 real run exits 3" 3 "$RC"
  has "$1 says why" "still has live shells" "$ERR"
  alive "$FC" && ok || bad "$1 the old claude was killed"
  stop_fake "$n"
}
wobble_case S17 clock "the ps start time of the same shell differs between the two looks"
wobble_case S18 hide-first "the first process table misses it"
wobble_case S19 no-etime "ps has no elapsed time for it"
wobble_case S20 hide-second "the second process table misses it (/proc still shows it with the same start time)"
# S21/S22. A ps that FAILS in either look cannot rule out live work: fail closed. The dry run says so, a real run refuses (exit 3)
#      with one line that names the cause, and --force still recycles.
unread_case() {  # <tag> <mode>
  sandbox; n=$(nameFor "$1")
  fake_claude "$n" shell
  wait_for "the shell to be older than the look gap" bash -c "[ \"\$(ps -o etimes= -p $CHILD | tr -d ' ')\" -ge 3 ]"
  mk_ps_wobble "$2" "$CHILD"
  recycle "${FORBID[@]}" "PATH=$SB/psbin:$SB/bin:$PATH" -- --dry-run "$n"
  rematch "$1 dry run says the process list was not read" "^live work +UNREAD " "$OUT"
  has "$1 dry run says a real run refuses" "refuses (exit 3) without --force" "$OUT"
  rm -f "$SB"/pswob/n.*
  recycle "${FORBID[@]}" "PATH=$SB/psbin:$SB/bin:$PATH" -- "$n"
  eq "$1 real run exits 3" 3 "$RC"
  has "$1 names the cause" "the process list could not be read" "$ERR"
  hasnt "$1 does not blame a live shell" "still has live shells" "$ERR"
  alive "$FC" && ok || bad "$1 the old claude was killed"
  rm -f "$SB"/pswob/n.*
  recycle "${FORBID[@]}" "PATH=$SB/psbin:$SB/bin:$PATH" -- --force "$n"
  ne "$1 --force does not refuse" 3 "$RC"
  hasnt "$1 --force: no refusal text" "could not be read" "$ERR"
  stop_fake "$n"
}
unread_case S21 fail-second
unread_case S22 fail-first

# S23. A process that ended and that its parent has not reaped (state Z) keeps its pid: `kill -0` answers for it. launch_alive says
#      dead for it (state Z), alive for a running process, dead for a gone pid, and ALIVE when the state cannot be read (an
#      error never makes a check less strict). The two wrapper waits and the live-shell look use it. The zombie is the test's own
#      child (a holder that never reaps it), ended by the holder's pid; a fake `ps` on PATH (LAUNCH_NO_PROC=1) is the unreadable case.
S23="$(mktemp -d)"; mkdir -p "$S23/bin"
printf '#!/usr/bin/env bash\n[ -z "${S23_STAT:-}" ] || echo "$S23_STAT"\n' > "$S23/bin/ps"; chmod +x "$S23/bin/ps"
bash -c 'sleep 0.2 & echo $! > "$1"; exec sleep 120' _ "$S23/zpid" </dev/null >/dev/null 2>&1 &
ZH=$!; disown "$ZH"; PIDS+=("$ZH")
wait_for "zombie pid file" test -s "$S23/zpid"
ZP="$(cat "$S23/zpid")"; PIDS+=("$ZP")
wait_for "the child is a zombie" bash -c "[ \"\$(ps -o stat= -p $ZP | cut -c1)\" = Z ]"
sleep 120 & LP=$!; disown "$LP"; PIDS+=("$LP")
sleep 120 & GP=$!; disown "$GP"; PIDS+=("$GP"); kill -KILL "$GP" 2>/dev/null; wait_for "gone pid" bash -c "! kill -0 $GP 2>/dev/null"
la() { LIB="$ROOT/scripts/lib-launch.sh" bash -c '. "$LIB"; launch_alive "$1" && echo alive || echo dead' _ "$@" 2>&1; }
eq "S23 a running process is alive" alive "$(la "$LP")"
eq "S23 a zombie answers kill -0 but is dead" dead "$(la "$ZP")"
eq "S23 a gone pid is dead" dead "$(la "$GP")"
eq "S23 an unreadable state counts as alive" alive "$(PATH="$S23/bin:$PATH" LAUNCH_NO_PROC=1 S23_STAT="" la "$LP")"
eq "S23 the ps branch: state Z is dead" dead "$(PATH="$S23/bin:$PATH" LAUNCH_NO_PROC=1 S23_STAT="Z+" la "$LP")"
eq "S23 the ps branch: state S is alive" alive "$(PATH="$S23/bin:$PATH" LAUNCH_NO_PROC=1 S23_STAT="Ss" la "$LP")"
# the two waits: a zombie wrapper ends them at once (no sleep, no 60 s + 30 s), a live one is waited on
cat > "$S23/drv.sh" <<'DRV'
. "$LIB"
launch_pids() { :; }
launch_state_dir() { echo "$S23/state"; }
launch_write_handoff() { :; }     # the wrapper "claimed" it: no file is left to revoke
launch_term_old() { :; }
sleep() { echo "$1" >> "$S23/slept"; SECONDS=$((SECONDS + 1000)); }   # one wait, then the loop's end time has passed
if [ "$WHAT" = wait ]; then launch_wait_inplace Orca 111 "$W" 5; echo "rc=$?"
else launch_recycle_inplace Orca go 111 "$W"; echo "rc=$?"; fi
DRV
drv23() { rm -f "$S23/slept"; mkdir -p "$S23/state"; LIB="$ROOT/scripts/lib-launch.sh" S23="$S23" WHAT="$1" W="$2" bash "$S23/drv.sh" 2>&1; }
out="$(drv23 wait "$ZP")"
has "S23 launch_wait_inplace: a zombie wrapper ends the wait" "rc=1" "$out"
[ ! -e "$S23/slept" ] && ok || bad "S23 launch_wait_inplace slept for a zombie wrapper"
out="$(drv23 wait "$LP")"
[ -e "$S23/slept" ] && ok || bad "S23 launch_wait_inplace did not wait for a live wrapper"
out="$(drv23 recycle "$ZP")"
has "S23 launch_recycle_inplace: a zombie wrapper that claimed the hand-off falls back to a new tab (rc 1)" "rc=1" "$out"
has "S23 ...and says the wrapper exited" "claimed the hand-off for 'Orca' and then exited" "$out"
out="$(drv23 recycle "$LP")"
has "S23 launch_recycle_inplace: a live wrapper that claimed it and shows no claude: rc 2" "rc=2" "$out"
has "S23 ...and says NOT opening a tab" "NOT opening a tab" "$out"
# the live look: a zombie shell child is not live work; a running one and an unreadable state are
cat > "$S23/live.sh" <<'DRV'
. "$LIB"
launch_is_ancestor() { return 1; }
sleep() { :; }
ps() {
  case "$*" in
    "-A -o pid=,ppid=,comm=") cat "$S23/table" ;;
    "-o lstart= -p "*)       echo "Tue Oct 13 09:00:00 2026" ;;
    "-o stat= -p "*)         cat "$S23/stat.$4" 2>/dev/null ;;
    "-o etime= -p "*)        echo " 01:23" ;;
    "-o args= -p "*)         echo "bash gate.sh --all" ;;
  esac
}
launch_live_shells 100
DRV
echo "200 100 sh" > "$S23/table"
live23() { LAUNCH_NO_PROC=1 LIB="$ROOT/scripts/lib-launch.sh" S23="$S23" bash "$S23/live.sh" 2>&1; }
echo "Z" > "$S23/stat.200"; eq "S23 a zombie shell child is not live work" "" "$(live23)"
echo "S" > "$S23/stat.200"; eq "S23 a running shell child is live work" "200 01:23 bash gate.sh --all" "$(live23)"
rm -f "$S23/stat.200";      eq "S23 a shell child whose state cannot be read is live work" "200 01:23 bash gate.sh --all" "$(live23)"
kill -KILL "$ZH" "$LP" 2>/dev/null
rm -rf "$S23"

finish
