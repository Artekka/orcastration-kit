#!/usr/bin/env bash
# Tests for skills/orient-read: the reader start. The injected call must resolve to orient-brief's brief.sh, be covered by allowed-tools,
# and the skill must say what a reader is: contract only, never edits, READY-READ to the seat, an independence line.
# Run: bash tests/orient-read.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; SK="$ROOT/skills/orient-read/SKILL.md"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
pin() { grep -qF -- "$2" "$SK" && ok || bad "$1: '$2' not in the skill"; }
[ -f "$SK" ] && ok || { bad "no skills/orient-read/SKILL.md"; echo "orient-read: $pass passed, $fail failed"; exit 1; }
pin "name" "name: orient-read"
pin "allowed-tools covers the injected call" 'allowed-tools: Bash(bash *orient-brief/brief.sh*)'
pin "the injected call" '!`bash "${CLAUDE_SKILL_DIR}/../orient-brief/brief.sh" --read '"'"'$0'"'"'`'
[ -x "$ROOT/skills/orient-brief/brief.sh" ] || [ -f "$ROOT/skills/orient-brief/brief.sh" ] && ok || bad "brief.sh is missing"
pin "reader, not builder" "You are the READER of this row, not its builder"
pin "never edits" "Never edit. Never message the builder."
pin "READY-READ line" "READY-READ <PREFIX> [<ref>]"
pin "independence disclosure" "seen:"
pin "tools preload" "select:ListAgents,SendMessage"
# the same row id a builder start would use must reach brief.sh: run it against a repo with no brief and see its NO BRIEF line
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git -C "$T" init -q -b main . && git -C "$T" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
out="$(cd "$T" && bash "$ROOT/skills/orient-read/../orient-brief/brief.sh" ROW-1 2>&1)"
case "$out" in *"NO BRIEF"*) ok ;; *) bad "brief.sh through the reader's path did not print NO BRIEF: $out" ;; esac
echo "orient-read: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
