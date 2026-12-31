#!/usr/bin/env python3
"""rule-needs-check-guard (orcastration-kit): a PreToolUse hook (Write, Edit, MultiEdit): a rule needs its check.

A write that ADDS an order (must, never, always, only, do not, don't, "no <noun> without") to a rule source of the project (its
CLAUDE.md, its rules folder, a skill, a handover or take file, a memory file of kind feedback) is REFUSED unless the same write holds
`enforced by: <path>` (a file that exists, by default under scripts/, tests/ or hooks/) or `enforcement row: <id>` (a row on the
project's board or with a brief; a project with no board accepts an id of the right shape, such as ABC-12 or #34). Text with no
order passes, and so does a case or punctuation fix of an order that is already there. Exit 2 + ONE stderr line on a refusal;
exit 0 silent otherwise; any crash or bad input exits 0 (a broken hook never blocks a session).

ON by default in every repo that carries the kit marker docs/orchestration/.kit-hooks (kit-init writes it). Turn it off with
`rule_checks: off` in the team block of docs/orchestration/ORCHESTRATION.md, or one source off with "sourcesOff" in
docs/orchestration/rule-checks.config.json (docs/RULE-CHECKS.md). The logic is scripts/rule_enforce.py (read its header for the
judging steps and the stated limits); every project-specific value is the one optional config file.
No escape variable. Test seam: RULE_NEEDS_CHECK_TEST_CRASH=1 raises inside main.
"""
import importlib.util
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def load_path(path, name):
    """A module loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path."""
    return load_path(os.path.join(HERE, "lib", name + ".py"), name)


def main():
    try:
        if os.environ.get("RULE_NEEDS_CHECK_TEST_CRASH") == "1":
            raise RuntimeError("test crash")
        hook = json.load(sys.stdin)
        if not isinstance(hook, dict) or hook.get("tool_name") not in ("Write", "Edit", "MultiEdit"):
            return 0
        cwd = hook.get("cwd") if isinstance(hook.get("cwd"), str) else None
        if not load_lib("kitgate").rule_checks_enabled(cwd):
            return 0
        msg = load_path(os.path.join(HERE, "..", "scripts", "rule_enforce.py"), "rule_enforce").judge(hook)
    except Exception:  # fail open: a broken hook must never block all work
        return 0
    if msg:
        print(msg, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "rule-needs-check-guard") if _run else main())
