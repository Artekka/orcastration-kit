#!/usr/bin/env bash
# Tests for the unsent-input guard of scripts/recycle-sibling.sh and its parser scripts/input_box.py: text typed in the old
# session's input box and not sent is never lost to a recycle. The parser is pure (a captured pane in, an exit code out); the
# recycle cases run the real script against a stand-in `claude` that sits in a FAKE tmux pane (TMUX and TMUX_PANE in its
# environment, a stand-in `tmux` on PATH that prints a file instead of a screen). Linux only (SKIP elsewhere).
# Run: bash tests/recycle-input-box.test.sh
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
SUITE=recycle-input-box
. "$(dirname "$0")/inplace-harness.sh"
BOX="$ROOT/scripts/input_box.py"
RULE="$(printf '─%.0s' $(seq 1 40))"; NB=$' '

# ---- the parser: exit 0 = unsent text (first 80 chars on stdout), 10 = empty box, 11 = no input box on the screen
parse() {  # <capture text, printf %b style> -> sets PRC POUT
  POUT="$(printf '%b' "$1" | python3 -I "$BOX")"; PRC=$?
}
parse "hello\n${RULE}\n❯${NB}fix the login bug\n${RULE}\n  ? for shortcuts"
eq "P1 typed text: exit 0" 0 "$PRC"; eq "P1 prints the text" "fix the login bug" "$POUT"
parse "${RULE}\n❯${NB}\x1b[2mTry \"edit foo\"\x1b[0m\n${RULE}"
eq "P2 dim placeholder only: empty" 10 "$PRC"
parse "${RULE}\n❯${NB}\x1b[7mT\x1b[0;2mry \"edit foo\"\x1b[0m\n${RULE}"
eq "P3 cursor on a placeholder: empty" 10 "$PRC"
parse "${RULE}\n❯${NB}\n${RULE}"
eq "P4 nothing at all: empty" 10 "$PRC"
parse "user@host:~\$ ls\nREADME.md"
eq "P5 a shell, no box: 11" 11 "$PRC"
parse "${RULE}\nDo you want to proceed?\n${RULE}"
eq "P6 a dialog between two rules: 11" 11 "$PRC"
parse "${RULE} ↑ 3 more ───\nthe third line of a long paste\n${RULE}"
eq "P7 a scrolled box (no prompt mark): unsent" 0 "$PRC"
parse "${RULE}\n!${NB}git status\n${RULE}"
eq "P8 shell mode (!): unsent" 0 "$PRC"; eq "P8 prints it" "git status" "$POUT"
parse "${RULE}\n❯${NB}$(printf 'x%.0s' $(seq 1 120))\n${RULE}"
eq "P9 at most 80 characters" 80 "${#POUT}"
parse "${RULE}\n❯${NB}ab\n  cd\n${RULE}"
eq "P10 a two-line box is joined by one space" "ab cd" "$POUT"
parse "${RULE}\n❯${NB}typed \x1b[2mghost\x1b[0m\n${RULE}"
eq "P11 typed text keeps, a dim ghost after it is dropped" "typed" "$POUT"

# ---- the recycle script. A stand-in claude inside a fake pane; the tmux stand-in prints $PANE_FILE for capture-pane.
mk_tmux() {
  cat > "$SB/bin/tmux" <<'T'
#!/usr/bin/env bash
echo "tmux $*" >> "$SB/tmux.calls"
case "$*" in *capture-pane*) [ -f "$SB/pane.txt" ] || exit 1; cat "$SB/pane.txt" ;; *) exit 0 ;; esac
T
  chmod +x "$SB/bin/tmux"
}
pane() { printf '%b\n' "$1" > "$SB/pane.txt"; }
fake_claude() {  # <name> [no-pane]
  if [ "${2:-}" = no-pane ]; then ( exec -a "claude --name $1 x" sleep 120 ) </dev/null >/dev/null 2>&1 &
  else ( export TMUX="$SB/fake.sock,1,0" TMUX_PANE="%7"; exec -a "claude --name $1 x" sleep 120 ) </dev/null >/dev/null 2>&1 &
  fi
  FC=$!; disown "$FC"; PIDS+=("$FC")
  wait_for "fake claude $1" pgrep -f "^claude --name ${1}( |\$)"
}
stop_fake() { kill -KILL "$FC" 2>/dev/null; wait_for "fake claude gone" bash -c "! pgrep -f '^claude --name ${1}( |\$)'"; }
tmux_calls() { grep -c 'capture-pane' "$SB/tmux.calls" 2>/dev/null || echo 0; }

# R1. unsent text refuses with exit 74, shows the text and the override, kills and launches nothing
sandbox; mk_tmux; n=$(nameFor R1); FORBID=(FAKE_TERM_MODE=forbid "SB=$SB")
fake_claude "$n"; pane "${RULE}\n❯${NB}my long unsent paragraph\n${RULE}"
recycle "${FORBID[@]}" -- --new-tab "$n"
eq "R1 exit 74" 74 "$RC"
has "R1 says why" "holds unsent text" "$ERR"
has "R1 shows the text" "my long unsent paragraph" "$ERR"
has "R1 names the override" "--discard-input" "$ERR"
has "R1 reads the pane it was started in" "-t %7" "$(cat "$SB/tmux.calls")"
alive "$FC" && ok || bad "R1 the old claude was killed"
eq "R1 nothing launched" 0 "$(nlaunch)"
absent "R1 the terminal was never called" "$SB/TERM-WAS-CALLED"

# R2. --discard-input goes on and says what it discards; a refusal is not exit 74
recycle "${FORBID[@]}" -- --new-tab --discard-input "$n"
ne "R2 --discard-input does not refuse" 74 "$RC"
has "R2 warns what it discards" "WARNING: --discard-input" "$ERR"
has "R2 names the text" "my long unsent paragraph" "$ERR"
stop_fake "$n"

# R3. an empty box (placeholder only) passes without a word about input
sandbox; mk_tmux; n=$(nameFor R3); FORBID=(FAKE_TERM_MODE=forbid "SB=$SB")
fake_claude "$n"; pane "${RULE}\n❯${NB}\x1b[2mTry \"fix lint errors\"\x1b[0m\n${RULE}"
recycle "${FORBID[@]}" -- --new-tab "$n"
ne "R3 an empty box does not refuse" 74 "$RC"
hasnt "R3 no input warning" "input box" "$ERR"
stop_fake "$n"

# R4. a session that is not in a tmux pane warns and goes on (a refusal here would block every non-tmux recycle)
sandbox; mk_tmux; n=$(nameFor R4); FORBID=(FAKE_TERM_MODE=forbid "SB=$SB")
fake_claude "$n" no-pane
recycle "${FORBID[@]}" -- --new-tab "$n"
ne "R4 no pane does not refuse" 74 "$RC"
has "R4 warns it did not read the box" "was not read (claude " "$ERR"
eq "R4 tmux was never asked" 0 "$(tmux_calls)"
stop_fake "$n"

# R5. a failed capture warns and goes on; a dialog on screen (no box) warns and goes on
sandbox; mk_tmux; n=$(nameFor R5); FORBID=(FAKE_TERM_MODE=forbid "SB=$SB")
fake_claude "$n"; rm -f "$SB/pane.txt"
recycle "${FORBID[@]}" -- --new-tab "$n"
ne "R5 a failed capture does not refuse" 74 "$RC"; has "R5 warns" "capture-pane failed" "$ERR"
pane "${RULE}\nDo you trust this folder?\n${RULE}"
recycle "${FORBID[@]}" -- --new-tab "$n"
ne "R5 a dialog does not refuse" 74 "$RC"; has "R5 warns about the dialog" "no input box on the screen" "$ERR"
stop_fake "$n"

# R6. a dry run reads nothing
sandbox; mk_tmux; n=$(nameFor R6); FORBID=(FAKE_TERM_MODE=forbid "SB=$SB")
fake_claude "$n"; pane "${RULE}\n❯${NB}unsent\n${RULE}"
recycle "${FORBID[@]}" -- --dry-run "$n"
eq "R6 dry run exits 0" 0 "$RC"; eq "R6 dry run never calls tmux" 0 "$(tmux_calls)"
stop_fake "$n"

# R7. text typed AFTER the first read refuses at the second read, before the terminal is opened. The first read sees an
#     empty box; the tmux stand-in switches to typed text after its first capture.
sandbox; n=$(nameFor R7); FORBID=(FAKE_TERM_MODE=forbid "SB=$SB")
cat > "$SB/bin/tmux" <<'T'
#!/usr/bin/env bash
case "$*" in *capture-pane*)
  c=$(( $(cat "$SB/count" 2>/dev/null || echo 0) + 1 )); echo "$c" > "$SB/count"
  if [ "$c" -ge 2 ]; then cat "$SB/late.txt"; else cat "$SB/early.txt"; fi ;; esac
exit 0
T
chmod +x "$SB/bin/tmux"
printf '%b\n' "${RULE}\n❯${NB}\x1b[2mTry x\x1b[0m\n${RULE}" > "$SB/early.txt"
printf '%b\n' "${RULE}\n❯${NB}typed in the meantime\n${RULE}" > "$SB/late.txt"
fake_claude "$n"
recycle "${FORBID[@]}" -- --new-tab "$n"
eq "R7 the second read refuses" 74 "$RC"; has "R7 shows the late text" "typed in the meantime" "$ERR"
alive "$FC" && ok || bad "R7 the old claude was killed"
eq "R7 nothing launched" 0 "$(nlaunch)"
eq "R7 two captures" 2 "$(cat "$SB/count")"
stop_fake "$n"

# R8. in place (the old claude runs under a sibling-shell wrapper): text typed after the first read refuses at the read right before
#     the hand-off file and the SIGTERM; the old claude lives and no hand-off file was written
sandbox; n=$(nameFor R8); FORBID=(FAKE_TERM_MODE=forbid "SB=$SB")
cat > "$SB/bin/tmux" <<'T'
#!/usr/bin/env bash
case "$*" in *capture-pane*)
  c=$(( $(cat "$SB/count" 2>/dev/null || echo 0) + 1 )); echo "$c" > "$SB/count"
  if [ "$c" -ge 2 ]; then cat "$SB/late.txt"; else cat "$SB/early.txt"; fi ;; esac
exit 0
T
chmod +x "$SB/bin/tmux"
printf '%b\n' "${RULE}\n❯${NB}\x1b[2mTry x\x1b[0m\n${RULE}" > "$SB/early.txt"
printf '%b\n' "${RULE}\n❯${NB}typed before the hand-off\n${RULE}" > "$SB/late.txt"
stand_in_wrapper "w$n" "$n" "" "TMUX=$SB/fake.sock,1,0" "TMUX_PANE=%7"
recycle "${FORBID[@]}" -- "$n"
eq "R8 in place: the read before the hand-off refuses" 74 "$RC"; has "R8 shows the late text" "typed before the hand-off" "$ERR"
alive "$SCPID" && ok || bad "R8 the old claude was killed"
eq "R8 two captures" 2 "$(cat "$SB/count")"
eq "R8 no hand-off file" 0 "$(ls "$SB/state" 2>/dev/null | grep -c '\.next$')"
kill -KILL "$SCPID" 2>/dev/null

finish
