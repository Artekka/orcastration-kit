#!/usr/bin/env bash
# Tests for the lean start (0.26.0): scripts/lib-lean.sh, the lean block of scripts/sibling-shell.sh, `--full-tools` in
# recycle-sibling.sh, scripts/lean-check.sh and the reader mode of skills/retro. Run: bash tests/lean-start.test.sh
# Linux only (SKIP elsewhere). Nothing real is launched: every `claude` is the stub on PATH (tests/inplace-harness.sh).
unset TMUX TMUX_PANE
SUITE=lean-start
. "$(dirname "$0")/inplace-harness.sh"
# shellcheck source=../scripts/lib-launch.sh
. "$ROOT/scripts/lib-launch.sh"
W() { WRAPPER_ARGS=("$@"); run_wrapper ${WENV[@]+"${WENV[@]}"}; }
CHECK="$ROOT/scripts/lean-check.sh"

# team_repo <seat> <extra team-block lines...>: a git repo in the sandbox with the team block; cwd moves into it.
# The six default cuts, as the kit ships them (the team block's lean_tools: overrides the whole list).
DEFAULT_CUT="ReadNotifications,Workflow,ScheduleWakeup,AskUserQuestion,ReportFindings,mcp__claude-artifacts"
team_repo() {
  local seat="$1"; shift
  mkdir -p "$SB/repo/docs/orchestration"; git -C "$SB/repo" init -q 2>/dev/null
  { printf 'team:\n  seat:             %s\n' "$seat"; local l; for l in "$@"; do printf '  %s\n' "$l"; done; } > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
  cd "$SB/repo" || exit 1
}
# the settings file path a launch got: the argv word after --settings
settings_of() { argv_of "$1" | tr '|' '\n' | awk 'p{print;exit} $0=="--settings"{p=1}'; }
deny_of() { argv_of "$1" | tr '|' '\n' | grep '^--disallowedTools=' | head -1; }

# L1. The seat is never cut, even with the profile on.
sandbox; n=$(nameFor L1); team_repo Seat1 "lean_start: on"
W Seat1 --model haiku go
eq "L1 the seat starts exactly as before" "--name|Seat1|--model|haiku|go|" "$(argv_of 1)"
W "$n" --model haiku go
has "L1 a builder gets the settings file" "|--settings|" "$(argv_of 2)"
has "L1 and the one deny token with the six cuts and the page server" "--disallowedTools=$DEFAULT_CUT|go|" "$(argv_of 2)"
sandbox; n=$(nameFor L1b); team_repo "" "lean_start: on"
W "$n" --model haiku go
eq "L1b no seat named: nobody to spare, so nobody is cut" "--name|$n|--model|haiku|go|" "$(argv_of 1)"

# L2. The per-launch settings file: one env key, no CLAUDE.md exclude, outside the repo's .claude/.
sandbox; n=$(nameFor L2); team_repo Seat1 "lean_start: on"
W "$n" --model haiku go
f="$(settings_of 1)"
exists "L2 the settings file is written" "$f"
eq "L2 it holds the skills budget and nothing else" '{"env":{"SLASH_COMMAND_TOOL_CHAR_BUDGET":"6000"}}' "$(tr -d ' \n' < "$f")"
hasnt "L2 no CLAUDE.md exclude (a worktree session would lose its own rules)" "claudeMdExcludes" "$(cat "$f")"
renomatch "L2 the file is not under a .claude/ folder" '/\.claude/' "$f"
eq "L2 argv order: --settings, then the deny token, then the prompt" "--name|$n|--model|haiku|--settings|$f|--disallowedTools=$DEFAULT_CUT|go|" "$(argv_of 1)"

# L3. The variadic flag: the deny list is ONE `=` token, so a prompt with spaces, quotes, ; $ and a newline survives byte-exact.
sandbox; n=$(nameFor L3); team_repo Seat1 "lean_start: on"
W "$n" --model haiku "$TRICKY"
last_arg_is 1 "$TRICKY" && ok || bad "L3 prompt byte-exact after the deny token"
eq "L3 no bare --disallowedTools word" "0" "$(argv_of 1 | tr '|' '\n' | grep -cx -- '--disallowedTools')"
eq "L3 exactly one deny token" "1" "$(argv_of 1 | tr '|' '\n' | grep -c '^--disallowedTools=')"

# L4. --full-tools is one launch: the next hand-off launch is lean again, unless it asks for full tools itself.
sandbox; n=$(nameFor L4); team_repo Seat1 "lean_start: on"
stage_handoff 1 "$(handoff haiku '' '' next)"
W "$n" --full-tools --model haiku first
eq "L4 --full-tools: no settings file, no deny token" "--name|$n|--model|haiku|first|" "$(argv_of 1)"
has "L4 the next launch is lean again (never inherited)" "--disallowedTools=$DEFAULT_CUT|next|" "$(argv_of 2)"
sandbox; n=$(nameFor L4b); team_repo Seat1 "lean_start: on"
stage_handoff 1 "$(handoff haiku '' '' next)"$'\nfull_tools=1\n'
W "$n" --model haiku first
has "L4b first launch lean" "--disallowedTools=" "$(argv_of 1)"
eq "L4b a hand-off with full_tools=1: that one launch is full" "--name|$n|--model|haiku|next|" "$(argv_of 2)"
sandbox; n=$(nameFor L4c); team_repo Seat1 "lean_start: on"
stage_handoff 1 "$(handoff haiku '' '' next)"$'\nfull_tools=2\n'
W "$n" --model haiku first
ne "L4c a bad full_tools value refuses the hand-off" 0 "$RC"; eq "L4c only the first launch ran" 1 "$(nlaunch)"

# L5. The worktree: a builder whose cwd is a linked worktree reads the MAIN checkout's team block, and keeps its CLAUDE.md.
sandbox; n=$(nameFor L5); team_repo Seat1 "lean_start: on"
git -C "$SB/repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init 2>/dev/null
git -C "$SB/repo" worktree add -q "$SB/wt" -b wt-branch 2>/dev/null
cd "$SB/wt" || exit 1
W "$n" --model haiku go
has "L5 from a linked worktree the profile still applies" "--disallowedTools=$DEFAULT_CUT|go|" "$(argv_of 1)"
hasnt "L5 and nothing excludes the worktree's CLAUDE.md" "claudeMdExcludes" "$(cat "$(settings_of 1)")"

# L6. A project with the key off launches as today. A team block with no key is lean (the default is on, proved on a real builder).
sandbox; n=$(nameFor L6); team_repo Seat1 "lean_start: off"
W "$n" --model haiku go
eq "L6 lean_start: off = today's argv" "--name|$n|--model|haiku|go|" "$(argv_of 1)"
sandbox; n=$(nameFor L6b); team_repo Seat1 "model: haiku"
W "$n" --model haiku go
has "L6b no key = lean (the default is on)" "--disallowedTools=$DEFAULT_CUT|go|" "$(argv_of 1)"
W Seat1 --model haiku go
eq "L6b and still not the seat" "--name|Seat1|--model|haiku|go|" "$(argv_of 2)"
sandbox; n=$(nameFor L6c); cd "$SB/repo" || exit 1   # no git repo, no team block at all
W "$n" --model haiku go
eq "L6c not a git repo: today's argv" "--name|$n|--model|haiku|go|" "$(argv_of 1)"

# L7. The tool list is the project's: lean_tools: replaces the kit's default whole; Agent is cut only when a project lists it.
sandbox; n=$(nameFor L7); team_repo Seat1 "lean_start: on" "lean_tools: Workflow, ScheduleWakeup   # a comment"
W "$n" --model haiku go
eq "L7 the team block's list replaces the default (spaces and a comment tolerated)" "--disallowedTools=Workflow,ScheduleWakeup" "$(deny_of 1)"
sandbox; n=$(nameFor L7b); team_repo Seat1 "lean_start: on"
W "$n" --model haiku go
hasnt "L7b the kit's default list keeps Agent (verify-feature starts the verifier agent)" "Agent" "$(deny_of 1)"
sandbox; n=$(nameFor L7c); team_repo Seat1 "lean_start: on" "lean_tools: Workflow, Agent, mcp__claude_ai_Claude_Docs"
W "$n" --model haiku go
eq "L7c a project may cut Agent and any MCP server by name" "--disallowedTools=Workflow,Agent,mcp__claude_ai_Claude_Docs" "$(deny_of 1)"

# L8. Safety guards on: the AskUserQuestion cut and the lean list make ONE token with no duplicate.
sandbox; n=$(nameFor L8); team_repo Seat1 "lean_start: on" "safety_guards: on"; : > "$SB/repo/docs/orchestration/.kit-hooks"
W "$n" --model haiku go
eq "L8 one token, AskUserQuestion once" "1" "$(argv_of 1 | tr '|' '\n' | grep -c '^--disallowedTools=')"
eq "L8 AskUserQuestion appears once in it" "1" "$(deny_of 1 | tr ',' '\n' | grep -cx 'AskUserQuestion\|--disallowedTools=AskUserQuestion')"
sandbox; n=$(nameFor L8b); team_repo Seat1 "lean_start: on" "safety_guards: on" "lean_tools: Workflow"; : > "$SB/repo/docs/orchestration/.kit-hooks"
W "$n" --model haiku go
eq "L8b the guards' cut joins a lean list that lacks it" "--disallowedTools=Workflow,AskUserQuestion" "$(deny_of 1)"
sandbox; n=$(nameFor L8c); team_repo Seat1 "lean_start: off" "safety_guards: on"; : > "$SB/repo/docs/orchestration/.kit-hooks"
W "$n" --model haiku go
eq "L8c lean off, guards on: today's token and no settings file" "--name|$n|--model|haiku|--disallowedTools=AskUserQuestion|go|" "$(argv_of 1)"
sandbox; n=$(nameFor L8d); team_repo Seat1 "lean_start: on" "safety_guards: on" "lean_tools: Workflow"; : > "$SB/repo/docs/orchestration/.kit-hooks"
W "$n" --full-tools --model haiku go
eq "L8d --full-tools brings back the lean cuts, not the guards' own AskUserQuestion cut" "--name|$n|--model|haiku|--disallowedTools=AskUserQuestion|go|" "$(argv_of 1)"

# L9. A typo cuts nothing and says nothing (claude ignores an unknown name), so the launch REFUSES one, and a protected tool.
sandbox; n=$(nameFor L9); team_repo Seat1 "lean_start: on" "lean_tools: Workflow, ScheduleWakup"
W "$n" --model haiku go
ne "L9 an unknown tool name refuses the launch" 0 "$RC"; eq "L9 nothing launched" 0 "$(nlaunch)"; has "L9 names the bad word" "ScheduleWakup" "$ERR"
for t in SendMessage ListAgents Bash Read Edit Write Grep Glob Monitor CronCreate ToolSearch Skill; do
  sandbox; n=$(nameFor L9p); team_repo Seat1 "lean_start: on" "lean_tools: Workflow, $t"
  W "$n" --model haiku go
  if [ "$RC" != 0 ] && [ "$(nlaunch)" = 0 ]; then ok; else bad "L9 protected tool $t was accepted in lean_tools"; fi
done
sandbox; n=$(nameFor L9m); team_repo Seat1 "lean_start: on" "lean_tools: mcp__bad name"
W "$n" --model haiku go
ne "L9m a malformed MCP entry refuses" 0 "$RC"
sandbox; n=$(nameFor L9v); team_repo Seat1 "lean_start: maybe"
W "$n" --model haiku go
ne "L9v lean_start must be on or off" 0 "$RC"

# L10. The skills budget: lean_skill_budget: N sets the env key; a non-number refuses.
sandbox; n=$(nameFor L10); team_repo Seat1 "lean_start: on" "lean_skill_budget: 9000"
W "$n" --model haiku go
eq "L10 the budget is the team block's" '{"env":{"SLASH_COMMAND_TOOL_CHAR_BUDGET":"9000"}}' "$(tr -d ' \n' < "$(settings_of 1)")"
sandbox; n=$(nameFor L10b); team_repo Seat1 "lean_start: on" "lean_skill_budget: lots"
W "$n" --model haiku go
ne "L10b a non-number budget refuses" 0 "$RC"

# L11. --print-argv: the claude argv the wrapper would run, one launch, nothing started (what lean-check.sh reads).
sandbox; n=$(nameFor L11); team_repo Seat1 "lean_start: on"
W "$n" --model haiku --print-argv go
eq "L11 exit 0" 0 "$RC"; eq "L11 nothing launched" 0 "$(nlaunch)"
has "L11 prints claude, the name first, the deny token and the prompt" "claude --name $n --model haiku --settings " "$OUT"
has "L11 the deny token is in it" "--disallowedTools=$DEFAULT_CUT go" "$OUT"
W Seat1 --model haiku --print-argv go
eq "L11 a seat launch prints no cut" "claude --name Seat1 --model haiku go" "$OUT"
printf '%s\n' "$OUT" > "$SB/seat.argv"

# L12. lean-check.sh reads an argv (stdin or a file): good passes; a typo, a protected tool, two tokens, or a bare variadic flag fail.
good="claude --name B1 --model haiku --settings /x/B1.json --disallowedTools=$DEFAULT_CUT go"
printf '%s\n' "$good" | bash "$CHECK" >/dev/null 2>&1; eq "L12 a good argv passes" 0 "$?"
printf '%s\n' "claude --name B1 --model haiku --disallowedTools=Workflow,ScheduleWakup go" | bash "$CHECK" >/dev/null 2>&1; ne "L12 a typo fails" 0 "$?"
printf '%s\n' "claude --name B1 --model haiku --disallowedTools=Workflow,ScheduleWakup go" | bash "$CHECK" 2>&1 | grep -q ScheduleWakup && ok || bad "L12 the failure names the word"
printf '%s\n' "claude --name B1 --model haiku --disallowedTools=Workflow,SendMessage go" | bash "$CHECK" >/dev/null 2>&1; ne "L12 a protected tool fails" 0 "$?"
printf '%s\n' "claude --name B1 --model haiku --disallowedTools=Workflow --disallowedTools=Agent go" | bash "$CHECK" >/dev/null 2>&1; ne "L12 two tokens fail" 0 "$?"
printf '%s\n' "claude --name B1 --model haiku --disallowedTools Workflow go" | bash "$CHECK" >/dev/null 2>&1; ne "L12 the bare variadic form fails (it eats the prompt)" 0 "$?"
printf '%s\n' "claude --name Seat1 --model haiku go" | bash "$CHECK" >/dev/null 2>&1; eq "L12 an argv with no cut passes (the seat)" 0 "$?"
printf '%s\n' "claude --name B1 --model haiku --disallowedTools=Workflow,mcp__claude-artifacts__guide go" | bash "$CHECK" >/dev/null 2>&1; eq "L12 an MCP tool of a server passes" 0 "$?"
bash "$CHECK" "$SB/seat.argv" >/dev/null 2>&1; eq "L12 a file argument works" 0 "$?"
# end to end: the wrapper's own dry-run argv goes through the check
sandbox; n=$(nameFor L12e); team_repo Seat1 "lean_start: on"
W "$n" --model haiku --print-argv go; printf '%s\n' "$OUT" | bash "$CHECK" >/dev/null 2>&1; eq "L12e the wrapper's argv passes the check" 0 "$?"

# L13. recycle-sibling.sh --full-tools: written to the hand-off for that one launch, shown in the dry run, never inherited.
sandbox; n=$(nameFor L13); team_repo Seat1 "lean_start: on"
SIBLING_STATE_DIR="$SB/state" LAUNCH_FULL_TOOLS=1 launch_write_handoff "$n" "go" 2>/dev/null; has "L13 the hand-off carries full_tools=1" "full_tools=1" "$(cat "$SB/state/$n.next")"
rm -f "$SB/state/$n.next"
SIBLING_STATE_DIR="$SB/state" LAUNCH_FULL_TOOLS=0 launch_write_handoff "$n" "go" 2>/dev/null; hasnt "L13 without the flag the hand-off has no such key" "full_tools" "$(cat "$SB/state/$n.next")"
sandbox; n=$(nameFor L13b); team_repo Seat1 "lean_start: on"
recycle -- --dry-run --full-tools --model haiku "$n" go; eq "L13b dry-run exit 0" 0 "$RC"
has "L13b the dry run says full tools" "tools      full (--full-tools" "$OUT"
recycle -- --dry-run --model haiku "$n" go
has "L13b a plain dry run says lean" "tools      lean" "$OUT"
recycle -- --dry-run --model haiku Seat1 go
has "L13b the seat's dry run says full" "tools      full (the seat" "$OUT"
sandbox; n=$(nameFor L13c); team_repo Seat1 "lean_start: off"
recycle -- --dry-run --model haiku "$n" go
has "L13c lean off: the dry run says so" "tools      full (lean_start is off" "$OUT"
sandbox; n=$(nameFor L13d); team_repo Seat1 "lean_start: on" "lean_tools: Workflow, ScheduleWakup"
recycle -- --dry-run --model haiku "$n" go
eq "L13d a typo in lean_tools refuses the recycle (exit 64) before anything is touched" 64 "$RC"
has "L13d and names the word" "ScheduleWakup" "$ERR"
recycle -- --model haiku "$n" go
eq "L13d a real run refuses too" 64 "$RC"; eq "L13d no hand-off file written" "" "$(ls -A "$SB/state")"
cd "$ROOT" || exit 1

# L13e. An exported LAUNCH_FULL_TOOLS never carries over: sourcing lib-launch.sh resets it, so only recycle-sibling.sh's own flag can set it.
eq "L13e an exported LAUNCH_FULL_TOOLS=1 is reset at source time" 0 "$(LAUNCH_FULL_TOOLS=1 bash -c '. "$1/scripts/lib-launch.sh"; echo "$LAUNCH_FULL_TOOLS"' _ "$ROOT")"
sandbox; n=$(nameFor L13e); team_repo Seat1 "lean_start: on"
recycle LAUNCH_FULL_TOOLS=1 -- --dry-run --model haiku "$n" go
has "L13e an exported LAUNCH_FULL_TOOLS=1 does not make a recycle full" "tools      lean" "$OUT"
cd "$ROOT" || exit 1

# L14. The reader retro and the docs pins.
retro="$ROOT/skills/retro/SKILL.md"
grep -q '^## Reader mode' "$retro" && ok || bad "L14 skills/retro has a Reader mode section"
sec="$(sed -n '/^## Reader mode/,/^## /p' "$retro")"
has "L14 reader mode: one note" "one note" "$sec"
has "L14 reader mode: no worktree sweep unless the reader made a worktree" "unless" "$sec"
has "L14 reader mode ends with retro complete" "retro complete" "$sec"
tpl="$ROOT/templates/ORCHESTRATION.md"
for k in lean_start lean_tools lean_skill_budget; do grep -q "$k" "$tpl" && ok || bad "L14 template documents $k"; done
grep -q -- '--full-tools' "$ROOT/scripts/recycle-sibling.sh" && ok || bad "L14 recycle-sibling.sh documents --full-tools"
grep -q 'ReadNotifications' "$ROOT/CHANGELOG.md" && ok || bad "L14 CHANGELOG names the ReadNotifications limit"
grep -q 'verify-feature' "$ROOT/CHANGELOG.md" && ok || bad "L14 CHANGELOG names the Agent / verify-feature limit"

finish
