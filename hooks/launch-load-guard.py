#!/usr/bin/env python3
"""launch-load-guard: a Claude Code PreToolUse hook (Bash). NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py).

Asks scripts/where-to-run.sh before a session launch that NAMES its machine, and refuses one that names the busier machine
without a stated reason. scripts/recycle-sibling.sh with neither --here nor --host asks where-to-run.sh itself and goes to the
less busy machine; a launch that names its machine skips that choice, so this hook asks the same question for it.

Judged (the launch commands that choose a machine by hand):
  - `recycle-sibling.sh <Name> --here`        = a session on this machine:   `where-to-run.sh session --on here`
  - `recycle-sibling.sh --host <target> <Name>` = a session on the second one: `where-to-run.sh session --on second`
  With neither flag the launcher places the session itself, and the hook stays out. A dry run (--dry-run, or DRY_RUN=<value>
  in front) launches nothing and is not judged.
Verdicts of where-to-run.sh:
  0  allowed (its WARNING line, when a machine gave no reading, goes to stderr).
  3  the named machine is the busier one (50% busy or more and 25 points or more above the other): REFUSED (exit 2) with
     where-to-run's line, unless the command states a reason: `WHERE_REASON="<why>" bash scripts/recycle-sibling.sh ...`
     (also `env WHERE_REASON=...`, or an `export WHERE_REASON=...` earlier in the same command text).
  4  the named machine is under its memory floor: REFUSED. No reason overrides the floor. One exception: a `--here` recycle of
     a name that RUNS on this machine replaces that session and adds none, so it is allowed (the launcher's own rule).
  anything else, a missing script, a timeout: an error of the tooling, not a verdict: ALLOWED with one stderr note.
Never judged: a command that names recycle-sibling.sh only as an argument (an echo, a grep, a commit message). `bash -c` and
`eval` payloads are read (hooks/lib/shellscan.py), up to four levels deep.

TIME: each ask waits at most LAUNCH_LOAD_TIMEOUT seconds (default 8: where-to-run.sh may read the CPU over 2 s and the second
machine over ssh); hooks.json gives the hook 12. The hook FAILS OPEN on every error of its own: a broken hook must never block
all Bash. LAUNCH_LOAD_GUARD=off in the hook's environment (the session's, never the command text) switches it off.
Seams (tests): LAUNCH_LOAD_WHERE (the where-to-run.sh to ask; default: scripts/where-to-run.sh beside this hook's kit),
LAUNCH_LOAD_TIMEOUT, LAUNCH_LOAD_PROC_ROOT (the /proc read for a running name).
Exit 2 + stderr refuses.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MAX_DEPTH = 4
TARGET = "recycle-sibling.sh"
REASON = re.compile(r"^WHERE_REASON=(.*)$", re.S)
NAME = re.compile(r"^[A-Za-z][A-Za-z0-9_-]{0,31}$")
# recycle-sibling.sh options that take a value (so the value is not read as the session name)
VALUE_OPTS = {"--host", "--account", "--model", "--effort", "--terminal", "--repo", "--mode"}


def load_lib(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def positional(args):
    out, i = [], 0
    while i < len(args):
        if args[i] in VALUE_OPTS:
            i += 2
        elif args[i].startswith("-"):
            i += 1
        else:
            out.append(args[i])
            i += 1
    return out


def has_reason(words):
    return any((REASON.match(w) and REASON.match(w).group(1).strip()) for w in words)


def find_launches(ss, text, depth=0, exported=False):
    """[(machine, name, has_reason)] for every recycle-sibling.sh call in the text that names its machine."""
    out = []
    if depth > MAX_DEPTH:
        return out
    for words in ss.simple_commands(ss.strip_heredocs(text)):
        words = ss.strip_redirects(words)
        if not words:
            continue
        i, _ = ss.command_start(words)
        lead, rest = words[:i], words[i:]
        if rest and rest[0] == "export":
            exported = exported or has_reason(rest[1:])
            continue
        reason = exported or has_reason(lead)
        for inner in ss.nested_commands(words):
            out += [(m, n, r or reason) for m, n, r in find_launches(ss, inner, depth + 1, reason)]
        if not rest:
            continue
        # `bash scripts/recycle-sibling.sh ...` or `scripts/recycle-sibling.sh ...`
        j = 0
        if rest[0].rsplit("/", 1)[-1] in ss.SHELLS:
            j = 1
            while j < len(rest) and rest[j].startswith("-"):
                if re.fullmatch(r"-[A-Za-z]*[cn][A-Za-z]*", rest[j]):
                    j = len(rest)  # `bash -c` is read as a nested command above; `bash -n` is a syntax check
                    break
                j += 1
        if j >= len(rest) or rest[j].rsplit("/", 1)[-1] != TARGET:
            continue
        args = rest[j + 1:]
        if "--dry-run" in args or any(w.startswith("DRY_RUN=") and w != "DRY_RUN=" for w in lead):
            continue
        names = positional(args)
        if "--host" in args:
            out.append(("second", names[0] if names else None, reason))
        elif "--here" in args:
            out.append(("here", names[0] if names else None, reason))
    return out


def runs_here(name):
    """True when a session of that name runs on this machine (the launcher's rule: `claude --name <Name>`)."""
    if not name or not NAME.match(name):
        return False
    proc = os.environ.get("LAUNCH_LOAD_PROC_ROOT") or "/proc"
    try:
        pids = [p for p in os.listdir(proc) if p.isdigit()]
    except OSError:
        return False
    for p in pids:
        try:
            with open(os.path.join(proc, p, "cmdline"), "rb") as f:
                argv = f.read().split(b"\0")
        except OSError:
            continue
        if len(argv) >= 3 and os.path.basename(argv[0]) == b"claude" and argv[1] == b"--name" and argv[2] == name.encode():
            return True
    return False


def ask(where, machine, timeout):
    """(rc, stdout + stderr text) of `where-to-run.sh session --on <machine>`, or (None, why) when it gave no verdict."""
    if not os.path.isfile(where):
        return None, "%s is missing" % where
    try:
        p = subprocess.Popen(["bash", where, "session", "--on", machine], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             stdin=subprocess.DEVNULL, text=True, start_new_session=True)
    except OSError as e:
        return None, "where-to-run.sh could not start (%s)" % e
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, 9)
        except OSError:
            pass
        return None, "where-to-run.sh gave no answer in %d s" % timeout
    return p.returncode, ((out or "").strip() + ("\n" + err.strip() if (err or "").strip() else "")).strip()


def main():
    try:
        if os.environ.get("LAUNCH_LOAD_GUARD") == "off":
            return 0
        hook = json.load(sys.stdin)
        if hook.get("tool_name") != "Bash":
            return 0
        command = hook.get("tool_input", {}).get("command")
        if not isinstance(command, str) or TARGET not in command:
            return 0
        cwd = hook.get("cwd") if isinstance(hook.get("cwd"), str) else None
        if not load_lib("kitgate").enabled(cwd):
            return 0
        launches = find_launches(load_lib("shellscan"), command)
        if not launches:
            return 0
        where = os.environ.get("LAUNCH_LOAD_WHERE") or os.path.join(os.path.dirname(HERE), "scripts", "where-to-run.sh")
        try:
            timeout = max(1, min(30, int(os.environ.get("LAUNCH_LOAD_TIMEOUT", "8"))))
        except ValueError:
            timeout = 8
    except Exception:  # fail open: a broken hook must never block all work
        return 0
    for machine, name, reason in launches:
        try:
            rc, text = ask(where, machine, timeout)
        except Exception:
            continue
        first = text.splitlines()[0] if text else ""
        if rc is None:
            print("launch-load-guard: no verdict (%s); the launch is allowed" % text, file=sys.stderr)
            continue
        if rc == 0:
            if "WARNING" in text:
                print(text, file=sys.stderr)
            continue
        if rc == 4:
            if machine == "here" and runs_here(name):
                print("launch-load-guard: %s is under the memory floor, but %s runs here: a recycle replaces it and adds no "
                      "session, so it is allowed" % ("this machine", name), file=sys.stderr)
                continue
            print("launch-load-guard: REFUSED: %s. No reason overrides the memory floor: close a session, wait for a job "
                  "to end, or launch on the other machine." % first, file=sys.stderr)
            return 2
        if rc == 3:
            if reason:
                print("launch-load-guard: allowed on the stated WHERE_REASON (%s)" % first, file=sys.stderr)
                continue
            print("launch-load-guard: REFUSED: %s. Leave out --here / --host and the launcher picks the less busy machine, "
                  "or state why it must run there: WHERE_REASON=\"<why>\" bash scripts/recycle-sibling.sh ..." % first,
                  file=sys.stderr)
            if machine == "here" and runs_here(name):
                print("launch-load-guard: %s runs on this machine: leave out --here and the recycle replaces it where it "
                      "runs (a recycle of a running name adds no session, so the load does not matter)." % name, file=sys.stderr)
            return 2
        print("launch-load-guard: no verdict (where-to-run.sh exit %s); the launch is allowed" % rc, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
