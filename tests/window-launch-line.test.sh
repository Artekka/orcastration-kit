#!/usr/bin/env bash
# The window comes from the launch line (ctx-fill.py reads it through scripts/launched_window.py); no skill, template or
# ctx-fill message may send a session to its env block for the window. Why: the env block can show the bare model id on a
# 1M launch, and an explicit --window from it overrides ctx-fill's own launch-line reading, so a 1M session reports 200K
# and hands over early.
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
for f in skills/orient/SKILL.md skills/orient-brief/SKILL.md skills/orient-read/SKILL.md skills/orchestrate/SKILL.md \
         templates/CLAUDE-section.md templates/AGENT_BOARD.md templates/briefs/_TEMPLATE.md scripts/ctx-fill.py; do
  if grep -nE 'window[^.]{0,40}(from|in) (YOUR|your|your own|own) env block|--window <1m[^>]*env block|env block[^.]{0,30}--window|what your env block says|window \(own env block\)|200K window -- read your env block|Window \(read your OWN env block\)|window your OWN env block' "$ROOT/$f"; then
    fail=$((fail+1)); echo "FAIL $f still takes the window from the env block"
  else pass=$((pass+1)); fi
done
# the launch line is named where a session measures
for f in skills/orient/SKILL.md skills/orient-brief/SKILL.md skills/orient-read/SKILL.md templates/CLAUDE-section.md; do
  grep -q 'launch line' "$ROOT/$f" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL $f does not name the launch line"; }
done
echo "window-launch-line: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
