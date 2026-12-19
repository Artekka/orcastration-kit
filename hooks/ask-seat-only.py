#!/usr/bin/env python3
"""ask-seat-only (orcastration-kit): a PreToolUse hook on AskUserQuestion that lets only the seat ask the human a question.

Why: every question for the human routes through the seat (the orchestrate skill). A sibling once opened an AskUserQuestion
dialog that reached the human's phone, from a session the human may not even have open (it can sit on another account). A text
rule did not hold it, so the dialog is refused before it opens.

Who the session is: the first `claude` ancestor of this hook (scripts/launched_window.py's /proc walk). Its name is the live
`name` in <config dir>/sessions/<pid>.json when that file has one; otherwise the `--name <Name>` / `--name=<Name>` / `-n <Name>`
word of its argv (sibling-shell.sh and recycle-sibling.sh put it first).
The seat's name: ASK_GUARD_SEAT, else `seat:` in the team block of docs/orchestration/ORCHESTRATION.md, else "Orca".

Allowed (exit 0, silent):
  * the session that carries the seat's name, when the call does not come from a subagent;
  * a session with NO name and no sibling-shell.sh wrapper among its ancestors: one the human started by hand, at that terminal;
  * any other tool (wire it with matcher AskUserQuestion; a wider matcher must not block other tools).
Refused (exit 2, ONE stderr line telling the session to send the question to the seat by SendMessage):
  * every named session that is not the seat, with or without a wrapper;
  * an unnamed session under a sibling-shell.sh wrapper (a launched sibling whose name could not be read);
  * a subagent of ANY session, the seat's included (the hook input carries agent_id or agent_type, or a transcript path under
    a subagents folder): a subagent must not gain the right to ask;
  * anything unreadable once the guard is on: input that is not a JSON object, no tool_name, no claude ancestor, a registry file
    that is there and does not give a name, or any error in this script. It FAILS CLOSED, unlike the Bash guards: a refusal here
    costs one SendMessage, a wrong allow reaches the human's phone.
NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py: marker docs/orchestration/.kit-hooks and `safety_guards: on`).
No override.
STATED LIMITS (a guard against accidents, not against intent): a session renamed to the seat's name passes; a seat renamed to
something else is refused (the registry name wins over argv). Linux and WSL only (it reads /proc); elsewhere no claude ancestor
is found and the dialog is refused while the guards are on. With no python3 on PATH the hooks.json line exits 0
(no guard), as every python hook of the kit does.
Test seams: LAUNCHED_WINDOW_PROC_ROOT, LAUNCHED_WINDOW_START_PID, LAUNCHED_WINDOW_CONFIG_DIR (scripts/launched_window.py).
"""
import importlib.util
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SEAT = "Orca"
SEAT_KEY = re.compile(r"^[ \t]+seat:[ \t]*([A-Za-z0-9_-]+)[ \t]*(?:#.*)?$", re.M)
TOOL = "AskUserQuestion"
WRAPPER = "sibling-shell.sh"
MAX_DEPTH = 64
MSG = (
    "ask-seat-only: REFUSED AskUserQuestion ({why}): only the seat asks the human. "
    "Send the question to the seat by SendMessage (to: {seat}; check its name with ListAgents) and keep working on what does not "
    "depend on the answer."
)


class Refuse(Exception):
    pass


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def load_lw():
    spec = importlib.util.spec_from_file_location("launched_window", os.path.join(HERE, "..", "scripts", "launched_window.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def seat_name(cwd):
    """ASK_GUARD_SEAT, else the team block's `seat:` of the repo that holds cwd, else Orca."""
    env = os.environ.get("ASK_GUARD_SEAT")
    if env:
        return env
    try:
        here = cwd if isinstance(cwd, str) and os.path.isdir(cwd) else os.getcwd()
        with open(os.path.join(here, "docs", "orchestration", "ORCHESTRATION.md"), encoding="utf-8", errors="replace") as f:
            m = SEAT_KEY.search(f.read())
        if m:
            return m.group(1)
    except OSError:
        pass
    return DEFAULT_SEAT


def argv_name(argv):
    """The value of --name / --name= / -n in a claude argv, or None. A missing or empty value is no name."""
    for i, a in enumerate(argv[1:], start=1):
        if a in ("--name", "-n"):
            return (argv[i + 1] if i + 1 < len(argv) else None) or None
        if a.startswith("--name="):
            return a.split("=", 1)[1] or None
        if not a.startswith("-"):
            return None  # --name comes first; a later word may be another flag's value (`--model Orca`)
    return None


def registry_name(config_dir, pid):
    """The live name in <config dir>/sessions/<pid>.json, or None when there is no file or no name in it.

    A file that is there and cannot give a name refuses: "unreadable" must never read as "unnamed", which is allowed."""
    path = os.path.join(config_dir, "sessions", f"{pid}.json")
    try:
        with open(path, "rb") as fh:
            data = json.load(fh)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        raise Refuse(f"the session registry file cannot be read: {type(e).__name__}")
    if not isinstance(data, dict):
        raise Refuse("the session registry file is not a JSON object")
    name = data.get("name")
    if name is not None and not isinstance(name, str):
        raise Refuse("the session registry name is not text")
    return name or None


def under_wrapper(lw, proc_root, pid):
    """True when an ancestor of `pid` is a sibling-shell.sh wrapper (a word of its argv has that basename)."""
    cur = lw._ppid(proc_root, pid)
    for _ in range(MAX_DEPTH):
        if cur <= 1:
            return False
        if any(os.path.basename(w) == WRAPPER for w in lw._argv(proc_root, cur)):
            return True
        nxt = lw._ppid(proc_root, cur)
        if nxt == cur:
            return False
        cur = nxt
    raise Refuse("the process tree is too deep to read")


def judge(hook, seat):
    """Return None to allow, or raise Refuse(why)."""
    if hook.get("agent_id") or hook.get("agent_type"):
        raise Refuse("this call comes from a subagent")
    transcript = hook.get("transcript_path")
    if isinstance(transcript, str) and "/subagents/" in transcript.replace("\\", "/"):
        raise Refuse("this call comes from a subagent")
    lw = load_lw()
    proc_root = os.environ.get("LAUNCHED_WINDOW_PROC_ROOT") or lw.DEFAULT_PROC
    pid = lw.from_env()["pid"]
    if not pid:
        raise Refuse("no claude session process is an ancestor of this hook")
    config_dir = (
        os.environ.get("LAUNCHED_WINDOW_CONFIG_DIR")
        or lw._env_value(proc_root, pid, "CLAUDE_CONFIG_DIR")
        or os.path.join(os.path.expanduser("~"), ".claude")
    )
    name = registry_name(os.path.expanduser(config_dir), pid) or argv_name(lw._argv(proc_root, pid))
    if name == seat:
        return None
    if name:
        raise Refuse(f"this session is {name!r}, not the seat")
    if under_wrapper(lw, proc_root, pid):
        raise Refuse("this session has no readable name and runs under sibling-shell.sh")
    return None  # unnamed and started by hand: the human is at that terminal


def main():
    hook, seat = None, DEFAULT_SEAT
    try:
        try:
            hook = json.loads(sys.stdin.read())
        except ValueError:
            hook = None
        cwd = hook.get("cwd") if isinstance(hook, dict) and isinstance(hook.get("cwd"), str) else None
        try:
            on = load_lib("kitgate").enabled(cwd)
        except Exception:  # the switch itself cannot be read: the guard is off (a broken switch never blocks)
            on = False
        if not on:
            return 0
        seat = seat_name(cwd)
        if hook is None:
            raise Refuse("the hook input is not JSON")
        if not isinstance(hook, dict) or not isinstance(hook.get("tool_name"), str):
            raise Refuse("the hook input names no tool")
        if hook["tool_name"] != TOOL:
            return 0
        judge(hook, seat)
        return 0
    except Refuse as e:
        why = str(e)
    except Exception as e:  # fail CLOSED: a wrong allow reaches the human's phone
        why = f"the guard failed: {type(e).__name__}"
    print(MSG.format(why=why, seat=seat), file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "ask-seat-only") if _run else main())
