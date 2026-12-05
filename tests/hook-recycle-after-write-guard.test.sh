#!/usr/bin/env bash
# Tests for hooks/recycle-after-write-guard.py: one command that writes a file and then calls recycle-sibling.sh is refused (the recycle
# ends a session, so a failed write is lost with nobody left to read the error); everything else passes. 51 refused forms, 23 allowed
# forms, the one-line message, fail-open. Run: bash tests/hook-recycle-after-write-guard.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 || { echo "hook-recycle-after-write-guard: SKIP (no python3)"; exit 0; }
H="$ROOT/hooks/recycle-after-write-guard.py"; C="$ROOT/tests/hook-cases"
drive "$H" "$C/recycle-after-write.refuse.jsonl" refuse --fix "its own command"
drive "$H" "$C/recycle-after-write.allow.jsonl" allow
out="$(feed "$H" "$(mkjson Bash command 'echo x > handover.md && bash scripts/recycle-sibling.sh Sib3')")"
has "refusal names the rule" "recycle-after-write-guard: REFUSED" "$out"; has "refusal names the safe form" "its own command" "$out"; has "exit 2" "rc=2" "$out"
for stdin in 'not json' '' '{}' '{"tool_name":"Write","tool_input":{"command":"echo x > f && bash scripts/recycle-sibling.sh Sib3"}}' '{"tool_name":"Bash","tool_input":{}}' \
  '{"tool_name":"Bash","tool_input":{"command":"echo '"'"'unclosed > f && bash scripts/recycle-sibling.sh Sib3"}}'; do
  out="$(feed "$H" "$stdin")"; eq "fail open on [$stdin]" "rc=0 " "$out"
done
finish hook-recycle-after-write-guard
