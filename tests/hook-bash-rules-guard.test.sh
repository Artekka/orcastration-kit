#!/usr/bin/env bash
# Tests for hooks/bash-rules-guard.py (rules in hooks/lib/bashrules.py), a PreToolUse Bash hook for three command habits that kept
# breaking as text rules: B30 background-chain, B31 edit-semicolon, B39 pipe-status. Each rule: refusals, passes, its escape
# variable; two broken rules give two lines; fail open. The hook reads TEXT and runs nothing. Run: bash tests/hook-bash-rules-guard.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 || { echo "hook-bash-rules-guard: SKIP (no python3)"; exit 0; }
H="$ROOT/hooks/bash-rules-guard.py"
while IFS= read -r line; do if [ "$line" = ok ]; then ok; else bad "$line"; fi; done < <(python3 -I - "$H" <<'PY'
import json, os, subprocess, sys
H = sys.argv[1]
ENV = {"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", ""), "KIT_HOOKS_CHECK_ONLY": "1"}
def run(stdin):
    return subprocess.run(["python3", "-I", H], input=stdin, capture_output=True, text=True, timeout=30, env=ENV)
def bash(cmd, bg=None):
    ti = {"command": cmd}
    if bg is not None:
        ti["run_in_background"] = bg
    return run(json.dumps({"tool_name": "Bash", "tool_input": ti}))
def refused(cmd, rule, esc, bg=None):
    r = bash(cmd, bg)
    print("ok" if r.returncode == 2 and rule in r.stderr and esc in r.stderr else f"FAIL refuse {rule} {cmd!r} (bg {bg}): rc {r.returncode} {r.stderr.strip()[:160]}")
def allowed(cmd, bg=None):
    r = bash(cmd, bg)
    print("ok" if r.returncode == 0 and r.stderr == "" else f"FAIL allow {cmd!r} (bg {bg}): rc {r.returncode} {r.stderr.strip()[:200]}")
PY_EDIT = "python3 - <<'EOF'\nimport pathlib\nassert False\nEOF\n"
# B30: background only the gate, never the chain
for c, bg in [("git commit -m x && bash scripts/gate-throttle.sh npm test", True), ("git push origin HEAD && bash scripts/gate-throttle.sh make check", True),
              ("mv a b && bash scripts/gate.sh", True), ("git commit -m x && bash scripts/gate-throttle.sh make check > log 2>&1 &", False),
              ("cd w && git add a && git commit -m x && bash scripts/gate-throttle.sh npm test > l &", False)]:
    refused(c, "B30 background-chain", "BG_CHAIN_REASON", bg)
for c, bg in [("bash scripts/gate-throttle.sh make check > log 2>&1", True), ('L="$HOME/x/gate.log"; bash scripts/gate-throttle.sh npm test > "$L" 2>&1', True),
              ("git commit -m x && bash scripts/gate-throttle.sh npm test", False), ("git commit -m x; bash scripts/gate-throttle.sh npm test > l 2>&1 &", False),
              ("git commit -m x && git push", True), ('BG_CHAIN_REASON="one job on purpose" git commit -m x && bash scripts/gate-throttle.sh npm test', True)]:
    allowed(c, bg)
# B31: an edit and its commit are joined by &&
for c in [PY_EDIT + "git add a && git commit -m x", "sed -i 's/a/b/' f; git add f && git commit -m x", "perl -pi -e 's/a/b/' f; git commit -am x",
          "node fix.js || git commit -m x", "python3 fix.py && npx prettier --write f; git add f", PY_EDIT + "git add a && git rebase --continue",
          PY_EDIT + "git cherry-pick --continue", "cd w && python3 - <<'EOF'\nx\nEOF\ngit add a && git commit -m x"]:
    refused(c, "B31 edit-semicolon", "CHAIN_REASON")
for c in ["python3 - <<'EOF' && git add a && git commit -m x\nx\nEOF", "sed -i 's/a/b/' f && git add f && git commit -m 'a; b'",
          "set -e\npython3 fix.py\ngit add a\ngit commit -m x", PY_EDIT + "[ $? -eq 0 ] && git add a && git commit -m x",
          "git add a && git commit -m x; git push", "python3 scripts/ctx-fill.py --line; git status",
          'CHAIN_REASON="the edit cannot fail" sed -i s/a/b/ f; git commit -m x', "echo 'sed -i x f; git commit'"]:
    allowed(c)
# B39: a status read after a pipe is the filter's
for c in ["npx vitest run x | tail -15 && echo green", "npm run typecheck 2>&1 | tail -5 && git commit -m x", "bash scripts/gate-throttle.sh npm test | tee log || echo red",
          "npx tsc -p . | head\necho rc=$?", "python3 scripts/check.py | tail -3; [ $? -eq 0 ] && echo ok", "cd w && npx vitest run a b | tail -8 && git push",
          "pytest -q | tail -3 && echo ok", "cargo test 2>&1 | tail && git push"]:
    refused(c, "B39 pipe-status", "PIPESTATUS")
for c in ["npx vitest run x | tail -15", "npx vitest run x 2>&1 | tail -15; echo rc=${PIPESTATUS[0]}", "set -o pipefail; npx vitest run x | tail -15 && echo green",
          "git log --oneline | grep -q abc && echo found", "ls | head -3 && echo ok", "bash scripts/pending-work.sh 2>&1 | tail -20",
          "bash scripts/bottleneck-watch.sh | head -30", 'PIPE_REASON="only the text matters" npx vitest run | tail && echo shown']:
    allowed(c)
# two broken rules: two lines
r = bash("sed -i s/a/b/ f; git add f && npx vitest run | tail && git commit -m x")
print("ok" if r.returncode == 2 and len(r.stderr.strip().split("\n")) == 2 else f"FAIL two rules, two lines: {r.returncode} {r.stderr!r}")
# fail open
for stdin in ["not json", "{}", json.dumps({"tool_name": "Write", "tool_input": {"content": "x; git commit"}}), json.dumps({"tool_name": "Bash", "tool_input": "x"}), ""]:
    r = run(stdin)
    print("ok" if r.returncode == 0 else f"FAIL fail open on {stdin!r}: {r.returncode}")
# no-op unless the safety guards are on (no KIT_HOOKS_CHECK_ONLY, no marker)
r = subprocess.run(["python3", "-I", H], input=json.dumps({"tool_name": "Bash", "tool_input": {"command": "sed -i x f; git commit -m x"}, "cwd": "/"}),
                   capture_output=True, text=True, timeout=30, env={"PATH": ENV["PATH"], "HOME": ENV["HOME"]})
print("ok" if r.returncode == 0 else f"FAIL guards off: {r.returncode}")
PY
)
finish hook-bash-rules-guard
