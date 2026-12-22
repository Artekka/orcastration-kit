#!/usr/bin/env python3
"""The ONE reader of the team block's `context_marks: <report>/<handover>` key (orcastration-kit).

Why: the 1M marks were constants in two places (hooks/ctx-guard.py MARKS["large"], scripts/ctx-fill.py ABS_PROMPT / ABS_HANDOVER),
so a project that wants builders to report later (say 500K / 600K) could not say so. The key moves the 1M marks of ONE
project; every other project, and every project without the key, keeps 350K / 400K. Both consumers load this file, so they
cannot read the key two ways (tests/ctx-marks.test.sh pins the parser, ctx-guard.test.sh and ctx-fill.test.sh pin each consumer).

    context_marks: 500k/600k     # report / handover; the guard's warn mark is report - 50K

Rules:
  * a value is two numbers around a slash: digits with an optional k or K (thousands), or a plain token count of 1000 or more;
  * report must exceed 50K (warn = report - 50K must stay positive), report < handover, handover <= the 1M wall;
  * no key = None (the caller keeps its defaults, no warning); a malformed key = None plus ONE warning line. This module never
    raises: a hook that crashes blocks the session it guards;
  * only the large (1M) window reads it. The small (200K) marks and the in-between scale stay as they are.
The first `context_marks:` line wins (a commented-out line is no key), the same way ctx-guard reads `context_window:`.
"""
import os
import re
import subprocess

DEFAULT_LARGE = (350_000, 400_000)   # report / handover on a 1M window when the project says nothing
WARN_BELOW_REPORT = 50_000           # the guard's warn mark = report - this
LARGE_WALL = 1_000_000

KEY = re.compile(r"^[ \t]*context_marks:[ \t]*([^#\n]*)", re.M)
NUM = re.compile(r"^(\d+)([kK])?$")


def _number(part):
    """Tokens for `500k`, `500K` or `500000`; None for anything else (a bare `500` is ambiguous, so it is rejected)."""
    m = NUM.match(part.strip())
    if not m:
        return None
    n = int(m.group(1))
    if m.group(2):
        return n * 1000
    return n if n >= 1000 else None


def read_key(text):
    """((report, handover) or None, warning or None) from the text of ORCHESTRATION.md."""
    m = KEY.search(text or "")
    if not m:
        return None, None
    raw = m.group(1).strip()

    def bad(why):
        return None, (f"context_marks: {why} (value '{raw}'); using the default "
                      f"{DEFAULT_LARGE[0] // 1000}K/{DEFAULT_LARGE[1] // 1000}K marks")

    parts = raw.split("/")
    if len(parts) != 2:
        return bad("want <report>/<handover>, for example 500k/600k")
    report, handover = _number(parts[0]), _number(parts[1])
    if report is None or handover is None:
        return bad("each number is digits with an optional k, for example 500k")
    if report <= WARN_BELOW_REPORT:
        return bad(f"the report mark must be above {WARN_BELOW_REPORT // 1000}K (the warn mark sits {WARN_BELOW_REPORT // 1000}K below it)")
    if report >= handover:
        return bad("the report mark must be below the handover mark")
    if handover > LARGE_WALL:
        return bad("the handover mark is past the 1M window")
    return (report, handover), None


def main_checkout(cwd):
    """The main worktree of the repo holding cwd, or None."""
    try:
        out = subprocess.run(["git", "-C", cwd, "worktree", "list", "--porcelain"],
                             capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    first = out.splitlines()[0] if out else ""
    return first[len("worktree "):] if first.startswith("worktree ") else None


def project(cwd):
    """((report, handover) or None, warning or None) for the project holding cwd: its MAIN checkout's team block."""
    try:
        top = main_checkout(cwd)
        if not top:
            return None, None
        with open(os.path.join(top, "docs/orchestration/ORCHESTRATION.md"), encoding="utf8") as fh:
            return read_key(fh.read())
    except Exception:
        return None, None
