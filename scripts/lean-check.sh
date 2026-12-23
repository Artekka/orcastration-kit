#!/usr/bin/env bash
# lean-check.sh (orcastration-kit 0.26.0) — read the argv of a launch and fail on a deny list that would cut nothing or cut too much.
#
#   scripts/sibling-shell.sh <Name> --model M --print-argv | scripts/lean-check.sh
#   scripts/lean-check.sh <file holding one claude command line>
#
# claude IGNORES a tool name it does not know, so a typo in lean_tools cuts nothing and says nothing. This reads the
# `--disallowedTools=<list>` word of the line and fails (exit 64, one line each on stderr) on: a name that is not a tool the kit knows
# (scripts/lib-lean.sh), a tool a builder needs (SendMessage, ListAgents, Bash, Read, Edit, Write, Grep, Glob, Monitor,
# CronCreate, ToolSearch, Skill), more than one deny word, and the bare variadic form `--disallowedTools A,B` (it would read the
# prompt as one more tool name). A line with no deny word passes (the seat).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-lean.sh
. "$here/lib-lean.sh" || { echo "lean-check: lib-lean.sh is missing beside this script" >&2; exit 64; }
if [ $# -ge 1 ] && [ -f "$1" ]; then line="$(cat -- "$1")"
elif [ $# -ge 1 ]; then echo "usage: lean-check.sh [file]   (the argv line on stdin when no file is given)" >&2; exit 64
else line="$(cat)"; fi
rc=0; n=0; list=""
for w in $line; do
  case "$w" in
    --disallowedTools|--disallowed-tools) echo "lean-check: the bare '$w' is variadic and would read the prompt as a tool name; use the one '=' word" >&2; rc=64 ;;
    --disallowedTools=*|--disallowed-tools=*) n=$((n + 1)); list="${w#*=}" ;;
  esac
done
if [ "$n" -gt 1 ]; then echo "lean-check: $n --disallowedTools words (one expected)" >&2; rc=64; fi
if [ "$n" -ge 1 ]; then lean_validate_list "$list" || rc=64; fi
[ "$rc" = 0 ] && echo "lean-check: ok"
exit "$rc"
