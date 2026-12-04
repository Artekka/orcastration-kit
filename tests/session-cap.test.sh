#!/usr/bin/env bash
# Tests for `max_sessions:` in the team block. Before v0.21.0 it was a session cap that warned. There is no session
# cap now (scripts/where-to-run.sh decides by load and memory): the key is still read without error, a launch that
# adds a session says once that the key limits nothing, and no launch is ever warned about a count or refused by one.
# Run: bash tests/session-cap.test.sh   Linux only (SKIP elsewhere). Every `claude` is a stand-in process.
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
SUITE=session-cap
. "$(dirname "$0")/inplace-harness.sh"
START="$ROOT/scripts/start-team.sh"
# The sibling prefix is unique per run, so it never matches a real session on a host that runs a team.
SIBP=$(nameFor CapSib)
conf() { mkdir -p "$SB/repo/docs/orchestration"; printf 'team:\n  seat:             CapSeat\n  prefix:           %s\n  siblings:         1\n%s\n' "$SIBP" "$1" > "$SB/repo/docs/orchestration/ORCHESTRATION.md"; }
capfn() {  # <adding> → stderr of launch_cap_warn after parsing the sandbox repo's team block
  KIT_CLAUDE_COUNT=50 bash -c 'set -euo pipefail; . "$1"; launch_team_conf "$2"; launch_cap_warn "$3"; echo SURVIVED' _ "$ROOT/scripts/lib-launch.sh" "$SB/repo" "$1" 2>&1
}
NOTE="max_sessions is no longer a cap"

sandbox
conf ""; eq "no max_sessions: nothing is said" "SURVIVED" "$(capfn 5)"
conf "  max_sessions:     abc"; eq "an invalid max_sessions: read without error, nothing is said" "SURVIVED" "$(capfn 5)"
conf "  max_sessions:     0"; eq "max_sessions 0: read without error, nothing is said" "SURVIVED" "$(capfn 5)"
conf "  max_sessions:     6"; out="$(capfn 2)"
has "max_sessions set, 50 sessions run: the note" "$NOTE" "$out"
has "the note names the value in the block" "the team block says 6" "$out"
has "the note says where to look" "where-to-run.sh --status" "$out"
hasnt "no count warning" "passes max_sessions" "$out"
hasnt "no count of running sessions" "Claude sessions already run" "$out"
has "a set -e caller survives" "SURVIVED" "$out"
eq "a launch that adds no session: nothing is said" "SURVIVED" "$(capfn 0)"

# start-team: the note, and every launch is still planned
run_in_sb FAKE_TERM_MODE=forbid KIT_CLAUDE_COUNT=50 -- bash "$START" --repo "$SB/repo" --terminal linux-xterm --dry-run
eq "start-team with max_sessions far below the count: exit 0" 0 "$RC"
has "start-team: the note" "$NOTE" "$ERR"
hasnt "start-team: no count warning" "passes max_sessions" "$ERR"
has "start-team: still plans the seat" "LAUNCH CapSeat" "$OUT"
conf ""
run_in_sb FAKE_TERM_MODE=forbid KIT_CLAUDE_COUNT=50 -- bash "$START" --repo "$SB/repo" --terminal linux-xterm --dry-run
hasnt "start-team without the key: no note" "max_sessions" "$ERR"

# recycle: a new name gets the note; a recycle that replaces a session says nothing
conf "  max_sessions:     5"; n=$(nameFor CAP)
recycle FAKE_TERM_MODE=forbid KIT_CLAUDE_COUNT=50 -- --dry-run "$n"
eq "recycle of a new name: exit 0" 0 "$RC"
has "recycle of a new name: the note" "$NOTE" "$ERR"
( exec -a "claude --name $n x" sleep 120 ) </dev/null >/dev/null 2>&1 &
LOOSE=$!; disown "$LOOSE"; PIDS+=("$LOOSE")
wait_for "loose claude" pgrep -f "^claude --name ${n}( |\$)"
recycle FAKE_TERM_MODE=forbid KIT_CLAUDE_COUNT=50 -- --dry-run "$n"
hasnt "recycle that replaces a session: nothing is said" "max_sessions" "$ERR"
kill -KILL "$LOOSE" 2>/dev/null

finish
