#!/usr/bin/env bash
# Tests for the second machine in scripts/recycle-sibling.sh: --host <ssh target> runs the recycle there, --here keeps
# it on this machine, and with neither flag scripts/where-to-run.sh places a name that does not run here. The memory
# floor refuses a NEW session (exit 73); a recycle of a running session adds none and goes on. `max_sessions` is no cap.
# where-to-run.sh and ssh are stand-ins (RECYCLE_WHERE_SCRIPT, RECYCLE_SSH): no network, no real load is read.
# Run: bash tests/recycle-host.test.sh   Linux only (SKIP elsewhere). Every `claude` is a stand-in process.
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
SUITE=recycle-host
. "$(dirname "$0")/inplace-harness.sh"

sandbox
mkdir -p "$SB/w" "$SB/repo/docs/orchestration"
# The stand-in where-to-run.sh: logs every call; answers from STUB_PICK ("<exit>|<line>"), STUB_ON ("<exit>|<line>"),
# STUB_HOST and a fixed project folder.
cat > "$SB/w/where-to-run.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WHERE_LOG"
ans() { printf '%s\n' "${1#*|}"; exit "${1%%|*}"; }
case "$*" in
  --second-host) printf '%s\n' "${STUB_HOST:-}" ;;
  "--runs-on-second "*) printf '%s\n' "${STUB_RUNS:-no}" ;;
  --second-repo) if [ "${STUB_NOREPO:-}" = 1 ]; then echo; else printf '%s\n' '$HOME/proj'; fi ;;
  note\ *) : ;;
  "session --on here") ans "${STUB_ON:-0|where-to-run: here allowed (load a core 0.10)}" ;;
  session) ans "${STUB_PICK:-0|where-to-run: here (the lower load a core: here 0.10, second 0.90)}" ;;
  *) exit 64 ;;
esac
EOF
cat > "$SB/w/fake-ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$SSH_LOG"
exit "${FAKE_SSH_RC:-0}"
EOF
chmod +x "$SB/w/where-to-run.sh" "$SB/w/fake-ssh"
W=("RECYCLE_WHERE_SCRIPT=$SB/w/where-to-run.sh" "RECYCLE_SSH=$SB/w/fake-ssh" "WHERE_LOG=$SB/where.log" "SSH_LOG=$SB/ssh.log" FAKE_TERM_MODE=forbid)
reset() { rm -f "$SB/where.log" "$SB/ssh.log"; }
wlog() { cat "$SB/where.log" 2>/dev/null; }
slog() { cat "$SB/ssh.log" 2>/dev/null; }
n=$(nameFor HOST)

# ---- the flags
reset; recycle "${W[@]}" -- --dry-run --host u@box --here "$n"
eq "--host with --here: exit 64" 64 "$RC"; has "--host with --here: says why" "name one machine" "$ERR"
recycle "${W[@]}" -- --dry-run --host -oProxyCommand=x "$n"
eq "--host with a dash target: exit 64" 64 "$RC"
recycle "${W[@]}" -- --dry-run --host "a b" "$n"
eq "--host with a space in the target: exit 64" 64 "$RC"
recycle "${W[@]}" -- --dry-run "$n" --host
eq "--host with no value: exit 64" 64 "$RC"

# ---- --host: the whole recycle runs on that machine
reset; recycle "${W[@]}" -- --dry-run --host u@box "$n"
eq "--host dry run: exit 0" 0 "$RC"
has "--host dry run: says where" "would run on u@box" "$OUT"
has "--host dry run: the second machine's project folder" '$HOME/proj/scripts/recycle-sibling.sh' "$OUT"
absent "--host dry run: no ssh call" "$SB/ssh.log"
reset; recycle "${W[@]}" -- --host u@box "$n" --model 'sonnet[1m]' --effort high
eq "--host: exit 0 (the exit of the ssh call)" 0 "$RC"
s="$(slog)"
has "--host: ssh got the target" "u@box" "$s"
has "--host: ssh drops a link that went dead (keepalive)" "ServerAliveInterval=5" "$s"
has "--host: ssh never asks for a password" "BatchMode=yes" "$s"
has "--host: the far side is told to stay there" "--here" "$s"
has "--host: the name goes over" "$n" "$s"
has "--host: the model goes over" "sonnet" "$s"; has "--host: the effort goes over" "high" "$s"
hasnt "--host: --host itself does not go over" "--host" "$s"
hasnt "--host: this machine's project folder does not go over" "$SB/repo" "$s"
has "--host: the launch is noted as load on the second machine" "note session second" "$(wlog)"
eq "--host: nothing was launched here" 0 "$(nlaunch)"
reset; recycle "${W[@]}" FAKE_SSH_RC=73 -- --host u@box "$n"
eq "--host: a refusal on the second machine comes back as its exit code" 73 "$RC"

# ---- neither flag: where-to-run.sh places a name that does not run here
reset; recycle "${W[@]}" STUB_HOST=me@tower "STUB_PICK=0|where-to-run: second (the lower load a core: here 0.90, second 0.10)" -- --dry-run "$n"
eq "placed on the second machine: exit 0" 0 "$RC"
has "placed on the second machine: says where" "would run on me@tower" "$OUT"
has "placed on the second machine: says why" "the lower load a core" "$ERR"
reset; recycle "${W[@]}" STUB_HOST= "STUB_PICK=0|where-to-run: second (the lower load a core: here 0.90, second 0.10)" -- --dry-run "$n"
eq "second picked but no target known: stays here, exit 0" 0 "$RC"; has "second picked but no target: a local dry run" "mode: new-tab" "$OUT"
reset; recycle "${W[@]}" -- --dry-run "$n"
eq "placed here: exit 0" 0 "$RC"; has "placed here: a local dry run" "mode: new-tab" "$OUT"
has "placed here: where-to-run was asked" "session" "$(wlog)"
reset; recycle "${W[@]}" "STUB_PICK=4|where-to-run: REFUSED: both machines are under the memory floor" -- "$n"
eq "the memory floor refuses a new session: exit 73" 73 "$RC"
has "the floor refusal names the reason" "under the memory floor" "$ERR"; has "the floor refusal: nothing launched" "Nothing was launched" "$ERR"
has "the floor refusal names its allowed form" "Allowed form: free memory here" "$ERR"
has "the floor refusal: --host helps only above the other floor" "(that helps only when the other machine is above its own memory floor)" "$ERR"
eq "the floor refusal: no launch" 0 "$(nlaunch)"; absent "the floor refusal: no ssh call" "$SB/ssh.log"

# ---- a session that runs on the SECOND machine is recycled there, never doubled here
reset; recycle "${W[@]}" STUB_HOST=me@tower STUB_RUNS=yes -- --dry-run "$n"
eq "runs on the second machine: exit 0" 0 "$RC"
has "runs on the second machine: the recycle goes there" "would run on me@tower" "$OUT"
has "runs on the second machine: says why" "runs on me@tower" "$ERR"
hasnt "runs on the second machine: no placement by load" "session" "$(wlog | grep -v -e runs-on-second -e second-host -e second-repo)"
reset; recycle "${W[@]}" STUB_HOST=me@tower STUB_RUNS=yes "STUB_PICK=4|where-to-run: REFUSED: floor" -- --dry-run "$n"
eq "runs on the second machine: the floor here does not refuse its recycle" 0 "$RC"
reset; recycle "${W[@]}" STUB_HOST=me@tower STUB_RUNS=yes -- --here "$n"
eq "--here for a name that runs on the second machine: refused, exit 73" 73 "$RC"
has "--here for a name that runs there: says where it runs" "runs on me@tower" "$ERR"
has "--here for a name that runs there: names the allowed form" "Allowed form: bash scripts/recycle-sibling.sh $n (without --here it goes to me@tower by itself), or add --host me@tower" "$ERR"
eq "--here for a name that runs there: no launch" 0 "$(nlaunch)"
reset; recycle "${W[@]}" STUB_HOST=me@tower STUB_RUNS=unknown -- --dry-run "$n"
eq "the second machine does not answer: the launch goes on, exit 0" 0 "$RC"
has "the second machine does not answer: one line says a double is possible" "could not ask" "$ERR"
reset; recycle "${W[@]}" STUB_HOST= -- --dry-run "$n"
hasnt "no second machine: it is not asked" "runs-on-second" "$(wlog)"

# ---- --here: this machine, and only the floor refuses
reset; recycle "${W[@]}" STUB_HOST=me@tower "STUB_PICK=0|where-to-run: second (x)" -- --dry-run --here "$n"
has "--here: stays on this machine" "mode: new-tab" "$OUT"; hasnt "--here: no hop" "would run on" "$OUT"
reset; recycle "${W[@]}" "STUB_ON=4|where-to-run: REFUSED: this machine is under the memory floor" -- --here "$n"
eq "--here under the floor: exit 73" 73 "$RC"; eq "--here under the floor: no launch" 0 "$(nlaunch)"
reset; recycle "${W[@]}" "STUB_ON=3|where-to-run: REFUSED: this machine is the busier machine" -- --dry-run --here "$n"
eq "--here on the busier machine: the user named it, exit 0" 0 "$RC"

# ---- a broken or absent where-to-run.sh never blocks a launch
reset; recycle "${W[@]}" "STUB_PICK=70|" -- --dry-run "$n"
eq "where-to-run gives no verdict (70): the launch goes on here" 0 "$RC"; has "no verdict: a local dry run" "mode: new-tab" "$OUT"
has "no verdict: one line says so" "gave no verdict" "$ERR"
reset; recycle "${W[@]}" "STUB_PICK=69|" -- --dry-run "$n"
eq "not Linux or WSL (69): the launch goes on here" 0 "$RC"; hasnt "not Linux or WSL: no extra line" "gave no verdict" "$ERR"
reset; recycle FAKE_TERM_MODE=forbid "RECYCLE_WHERE_SCRIPT=$SB/w/missing/where-to-run.sh" -- --dry-run "$n"
eq "a missing where-to-run.sh: the launch goes on here" 0 "$RC"

# ---- a session that RUNS here is recycled in place: no placement, no floor
( exec -a "claude --name $n x" sleep 120 ) </dev/null >/dev/null 2>&1 &
LOOSE=$!; disown "$LOOSE"; PIDS+=("$LOOSE")
wait_for "loose claude" pgrep -f "^claude --name ${n}( |\$)"
reset; recycle "${W[@]}" STUB_HOST=me@tower "STUB_PICK=4|where-to-run: REFUSED: floor" "STUB_ON=4|where-to-run: REFUSED: floor" -- --dry-run "$n"
eq "a running session: exit 0 even under the floor" 0 "$RC"
hasnt "a running session: not moved" "would run on" "$OUT"
eq "a running session: where-to-run is not asked" "" "$(wlog)"
kill -KILL "$LOOSE" 2>/dev/null

# ---- max_sessions is no cap any more
printf 'team:\n  seat:             CapSeat\n  max_sessions:     1\n' > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
reset; recycle "${W[@]}" KIT_CLAUDE_COUNT=50 -- --dry-run "$n"
eq "max_sessions 1 with 50 sessions: exit 0" 0 "$RC"
has "max_sessions: one line says load decides now" "max_sessions is no longer a cap" "$ERR"
hasnt "max_sessions: no cap warning" "passes max_sessions" "$ERR"

# ---- the far command starts IN the project folder: the far script finds its repo from its working directory (launch_repo), and
#      --repo is not forwarded, so a login shell that starts in $HOME ended with "no repo dir". The stand-in ssh runs the command
#      the way the far login shell would (cwd = an unrelated folder, HOME = the far home); the far script is a stub that prints
#      where it ran.
mkdir -p "$SB/farhome/proj/scripts" "$SB/elsewhere"
printf '#!/usr/bin/env bash\necho "FARPWD=$PWD"\n' > "$SB/farhome/proj/scripts/recycle-sibling.sh"
printf '#!/usr/bin/env bash\ncd "$SB_ELSEWHERE" && HOME="$SB_FARHOME" exec bash -c "${@: -1}"\n' > "$SB/w/run-ssh"
chmod +x "$SB/w/run-ssh"
reset; recycle "${W[@]}" "RECYCLE_SSH=$SB/w/run-ssh" "SB_ELSEWHERE=$SB/elsewhere" "SB_FARHOME=$SB/farhome" -- --host u@box "$n"
has "far command: the far script ran in the project folder" "FARPWD=$SB/farhome/proj" "$OUT"

# ---- no project folder here (a call from outside the repo): the refusal prints the command that recycles the name on the second
#      machine, only when the team block names that machine and its folder. It is printed, not run (no ssh call).
OLD_LINE="no repo dir: run inside the repo, or pass --repo DIR / set REPO_DIR"
mkdir -p "$SB/elsewhere"; cd "$SB/elsewhere" || exit 1
reset; run_in_sb "${W[@]}" STUB_HOST=u@box -- bash "$RECYCLE" --dry-run --terminal linux-xterm "$n"
eq "no repo dir with a second machine: exit stays 64" 64 "$RC"
has "no repo dir: the old refusal text is still there" "$OLD_LINE" "$ERR"
has "no repo dir: hint names the ssh target" "ssh u@box" "$ERR"
has "no repo dir: hint names the project folder on that machine" '$HOME/proj' "$ERR"
has "no repo dir: hint syncs the checkout first" "bash scripts/sync-main-checkout.sh" "$ERR"
has "no repo dir: hint recycles with --here" "recycle-sibling.sh --here $n" "$ERR"
has "no repo dir: hint says it was printed, not run" "printed the command and did not run it" "$ERR"
# A paste of the printed line must hand the FAR shell the literal $HOME (the local shell's double quotes would expand it).
hl="$(printf '%s\n' "$ERR" | grep '^  ssh ')"
paste_ssh() { ( HOME=/home/pcuser; ssh() { printf '%s\n' "$@" > "$SB/paste.argv"; }; eval "$hl" ); }
paste_ssh; pa="$(cat "$SB/paste.argv" 2>/dev/null)"
has "no repo dir: a paste sends the far shell the literal \$HOME" 'cd "$HOME/proj"' "$pa"
hasnt "no repo dir: a paste does not expand \$HOME on this machine" "/home/pcuser" "$pa"
reset; run_in_sb "${W[@]}" STUB_HOST=u@box STUB_NOREPO=1 -- bash "$RECYCLE" --dry-run --terminal linux-xterm "$n"
eq "no repo dir, second repo empty: exit 64" 64 "$RC"
eq "no repo dir, second repo empty: no hint, the old text only" "$OLD_LINE" "$ERR"
absent "no repo dir: the hint runs no ssh" "$SB/ssh.log"
reset; run_in_sb "${W[@]}" STUB_HOST= -- bash "$RECYCLE" --dry-run --terminal linux-xterm "$n"
eq "no repo dir, no second machine: exit 64" 64 "$RC"
eq "no repo dir, no second machine: the refusal is the old text, byte for byte" "$OLD_LINE" "$ERR"
cd "$SB" || exit 1
# The brief's case: a name that runs on the second machine, called from INSIDE this machine's repo, goes there by ssh (today).
reset; recycle "${W[@]}" STUB_HOST=u@box STUB_RUNS=yes -- --dry-run "$n"
eq "a name on the second machine, from inside the repo: exit 0" 0 "$RC"
has "a name on the second machine, from inside the repo: it recycles there" "would run on u@box" "$OUT"
hasnt "a name on the second machine, from inside the repo: no repo-dir refusal" "no repo dir" "$ERR"

finish
