#!/usr/bin/env bash
# Tests for moves between two machines in scripts/recycle-sibling.sh:
#   M  --host for a name that runs HERE: the far launch first, the copy here SIGTERMed only once the far machine reports
#      the name; a far launch that fails or never shows up leaves the copy here running.
#   B  --here for a name that runs on the SECOND machine: the far copy is checked first (RECYCLE_CLOSE_CHECK=1 --close
#      there), the launch here, then --close there; a far copy that may not be closed refuses before any launch.
#   C  --close ends the session of that name on this machine (RECYCLE_CLOSE_CHECK=1: only says whether it may).
# where-to-run.sh and ssh are stand-ins (RECYCLE_WHERE_SCRIPT, RECYCLE_SSH): no network. Every `claude` is a stand-in.
# Run: bash tests/recycle-move.test.sh   Linux only (SKIP elsewhere).
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
SUITE=recycle-move
. "$(dirname "$0")/inplace-harness.sh"

sandbox
mkdir -p "$SB/w" "$SB/repo/docs/orchestration"
# where-to-run.sh stand-in: --runs-on-second answers from the file $RUNS_FILE (the ssh stand-in flips it to yes when it
# "launches" the far copy), so the answer can change during one recycle.
cat > "$SB/w/where-to-run.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WHERE_LOG"
case "$*" in
  --second-host) printf '%s\n' "${STUB_HOST:-}" ;;
  "--runs-on-second "*) cat "$RUNS_FILE" 2>/dev/null || echo no ;;
  --second-repo) printf '%s\n' '$HOME/proj' ;;
  --enlisted) echo "yes (test)" ;;
  note\ *) : ;;
  "session --on here") echo "where-to-run: here allowed (test)" ;;
  session) echo "where-to-run: here (test)" ;;
  *) exit 64 ;;
esac
EOF
# ssh stand-in: one line per call: "<kind> here=<alive|gone> <args>". kind = check (RECYCLE_CLOSE_CHECK), close (--close)
# or launch. here = whether a `claude --name $NAME` runs on THIS machine at the moment of the call (the order proof).
cat > "$SB/w/fake-ssh" <<'EOF'
#!/usr/bin/env bash
all="$*"; kind=launch
case "$all" in *RECYCLE_CLOSE_CHECK=1*) kind=check ;; *--close*) kind=close ;; esac
if pgrep -f "^claude --name ${NAME}( |\$)" >/dev/null; then here=alive; else here=gone; fi
printf '%s here=%s %s\n' "$kind" "$here" "$all" >> "$SSH_LOG"
case "$kind" in
  check) exit "${FAKE_SSH_RC_CHECK:-0}" ;;
  close) exit "${FAKE_SSH_RC_CLOSE:-0}" ;;
  launch) rc="${FAKE_SSH_RC_LAUNCH:-0}"; [ "$rc" != 0 ] || [ -n "${FAKE_SSH_NO_UP:-}" ] || echo yes > "$RUNS_FILE"; exit "$rc" ;;
esac
EOF
chmod +x "$SB/w/where-to-run.sh" "$SB/w/fake-ssh"
n=$(nameFor TWO)
W=("RECYCLE_WHERE_SCRIPT=$SB/w/where-to-run.sh" "RECYCLE_SSH=$SB/w/fake-ssh" "WHERE_LOG=$SB/where.log" "SSH_LOG=$SB/ssh.log"
   "RUNS_FILE=$SB/runs" "NAME=$n" "RECYCLE_FAR_WAIT=5")
reset() { rm -f "$SB/where.log" "$SB/ssh.log" "$SB/runs" "$SB/stub/launches"; }
slog() { cat "$SB/ssh.log" 2>/dev/null; }
LOOSE=""
loose() {  # a session of name $n running HERE, not under a wrapper
  ( exec -a "claude --name $n x" sleep 120 ) </dev/null >/dev/null 2>&1 &
  LOOSE=$!; disown "$LOOSE"; PIDS+=("$LOOSE")
  wait_for "loose claude" pgrep -f "^claude --name ${n}( |\$)"
}
unloose() { [ -z "$LOOSE" ] || kill -KILL "$LOOSE" 2>/dev/null; LOOSE=""; sleep 0.1; }
gone_soon() { local i; for i in $(seq 1 25); do alive "$1" || return 0; sleep 0.2; done; return 1; }
lose() { if gone_soon "$2"; then ok; else bad "$1: pid $2 still runs"; fi; }
keep() { if alive "$2"; then ok; else bad "$1: pid $2 was stopped"; fi; }

# ---- M: a move to the second machine (the name runs here)
reset; loose
recycle "${W[@]}" FAKE_TERM_MODE=forbid -- --dry-run --host u@box "$n"
eq "M0 dry run: exit 0" 0 "$RC"
has "M0 dry run: says the copy here is stopped after" "SIGTERM the copy here" "$OUT"
absent "M0 dry run: no ssh call" "$SB/ssh.log"; keep "M0 dry run: the copy here still runs" "$LOOSE"

reset
recycle "${W[@]}" FAKE_TERM_MODE=forbid -- --host u@box "$n"
eq "M1 move: exit 0" 0 "$RC"
has "M1 move: the far launch ran while the copy here still ran" "launch here=alive" "$(slog)"
has "M1 move: the far side is told to stay there" "--here" "$(slog)"
lose "M1 move: the copy here is stopped once the far one runs" "$LOOSE"
has "M1 move: says so" "moved ${n} to u@box" "$OUT"
eq "M1 move: nothing launched here" 0 "$(nlaunch)"

reset; loose
recycle "${W[@]}" FAKE_TERM_MODE=forbid FAKE_SSH_NO_UP=1 RECYCLE_FAR_WAIT=1 -- --host u@box "$n"
eq "M2 far copy never shows: exit 1" 1 "$RC"; has "M2: says the copy here is left" "left running" "$ERR"
keep "M2: the copy here still runs" "$LOOSE"

reset
recycle "${W[@]}" FAKE_TERM_MODE=forbid FAKE_SSH_RC_LAUNCH=73 -- --host u@box "$n"
eq "M3 far launch refused: its exit code" 73 "$RC"; has "M3: says the session keeps running here" "keeps running here" "$ERR"
keep "M3: the copy here still runs" "$LOOSE"
unloose

reset
recycle "${W[@]}" FAKE_TERM_MODE=forbid -- --host u@box "$n"
eq "M4 a name that runs nowhere: --host launches there, exit 0" 0 "$RC"
eq "M4: one ssh call" 1 "$(slog | wc -l | tr -d ' ')"
hasnt "M4: no move line" "moved" "$OUT"

# ---- B: a move back here (the name runs on the second machine)
reset; echo yes > "$SB/runs"
recycle "${W[@]}" STUB_HOST=me@tower FAKE_TERM_MODE=forbid -- --dry-run --here "$n"
eq "B0 dry run: exit 0" 0 "$RC"; has "B0 dry run: says it moves here" "moving it here" "$ERR"
has "B0 dry run: names the close there" "--close" "$OUT"; absent "B0 dry run: no ssh call" "$SB/ssh.log"

reset; echo yes > "$SB/runs"
recycle "${W[@]}" STUB_HOST=me@tower STUB_MODE=term-trap -- --here "$n"
eq "B1 move back: exit 0" 0 "$RC"
eq "B1: one launch here" 1 "$(nlaunch)"
s="$(slog)"
eq "B1: two ssh calls (check, then close)" "check close" "$(printf '%s\n' "$s" | awk '{printf "%s%s", sep, $1; sep=" "}')"
has "B1: the check ran before anything started here" "check here=gone" "$s"
has "B1: the close ran once the new one ran here" "close here=alive" "$s"
has "B1: the close names the session" "$n" "$(printf '%s\n' "$s" | sed -n 2p)"
for p in $(awk '{print $1}' "$SB/stub/launches" 2>/dev/null); do kill -KILL "$p" 2>/dev/null; done; sleep 0.2

reset; echo yes > "$SB/runs"
recycle "${W[@]}" STUB_HOST=me@tower STUB_MODE=term-trap FAKE_SSH_RC_CHECK=3 -- --here "$n"
eq "B2 far copy may not be closed: its exit code" 3 "$RC"
has "B2: says nothing was launched" "Nothing was launched" "$ERR"
eq "B2: no launch here" 0 "$(nlaunch)"; eq "B2: only the check" 1 "$(slog | wc -l | tr -d ' ')"

reset; echo yes > "$SB/runs"
recycle "${W[@]}" STUB_HOST=me@tower STUB_MODE=term-trap -- --here --force --discard-input "$n"
has "B3: --force goes to the far check" "--force" "$(slog | sed -n 1p)"; has "B3: --discard-input goes to the far check" "--discard-input" "$(slog | sed -n 1p)"
has "B3: --force goes to the far close" "--force" "$(slog | sed -n 2p)"
for p in $(awk '{print $1}' "$SB/stub/launches" 2>/dev/null); do kill -KILL "$p" 2>/dev/null; done; sleep 0.2

# ---- C: --close
reset
recycle "${W[@]}" FAKE_TERM_MODE=forbid -- --close "$n"
eq "C0 --close, nothing runs: exit 0" 0 "$RC"; has "C0: says so" "no session named" "$OUT"
recycle "${W[@]}" -- --close --host u@box "$n"
eq "C1 --close with --host: exit 64" 64 "$RC"
loose
recycle "${W[@]}" FAKE_TERM_MODE=forbid RECYCLE_CLOSE_CHECK=1 -- --close "$n"
eq "C2 check only: exit 0" 0 "$RC"; has "C2: may be closed" "may be closed" "$OUT"; keep "C2: still runs" "$LOOSE"
recycle "${W[@]}" FAKE_TERM_MODE=forbid -- --close "$n"
eq "C3 --close: exit 0" 0 "$RC"; lose "C3: the session is stopped" "$LOOSE"
eq "C3: nothing launched" 0 "$(nlaunch)"; absent "C3: no ssh" "$SB/ssh.log"
eq "C3: where-to-run was not asked (empty log)" "" "$(cat "$SB/where.log" 2>/dev/null)"

finish
