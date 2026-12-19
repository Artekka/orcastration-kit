#!/usr/bin/env python3
"""bash-rules-guard (orcastration-kit): a PreToolUse hook (Bash) for three command habits that kept breaking as text rules.

The rules, their escape variables and their stated limits live in hooks/lib/bashrules.py (ADD A RULE: one function there + a
refusal, a pass and an escape case in tests/hook-bash-rules-guard.test.sh):
  B30 background-chain  a background run that writes (commit, push, mv ...) before its gate call  (BG_CHAIN_REASON)
  B31 edit-semicolon    an edit step and a later git add/commit/--continue joined by `;`, a newline or `||`  (CHAIN_REASON)
  B39 pipe-status       a status read after `<tool> | <filter>` (it is the filter's status)  (PIPE_REASON)

Input: the PreToolUse JSON on stdin (tool_name, tool_input.command, tool_input.run_in_background).
Refused: exit 2, one stderr line per broken rule (each names the rule, the fix and the escape).
NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py: marker docs/orchestration/.kit-hooks and `safety_guards: on`).
Fails OPEN (exit 0, silent) on malformed stdin, a missing library or any fault of its own: a broken hook must never block work.
"""
import importlib.util
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main():
    try:
        hook = json.load(sys.stdin)
        if hook.get("tool_name") != "Bash":
            return 0
        tool_input = hook.get("tool_input") or {}
        if not isinstance(tool_input, dict):
            return 0
        cwd = hook.get("cwd") if isinstance(hook.get("cwd"), str) else None
        if not load_lib("kitgate").enabled(cwd):
            return 0
        lines = load_lib("bashrules").refusals(tool_input)
    except Exception:  # fail open
        return 0
    if lines:
        print("\n".join(lines), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "bash-rules-guard") if _run else main())
