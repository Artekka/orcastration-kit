#!/usr/bin/env python3
"""clock-time-guard: a Claude Code Stop hook for the SEAT. NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py).

Blocks a seat reply that states a clock time (14:32, 04:48:00, 3:15 pm) when no `date` command ran in the same turn.
Why: the seat has no clock. A time it writes from memory is a guess, and the human reads it as a fact.

Input: the Stop hook JSON on stdin (last_assistant_message, transcript_path, stop_hook_active).
Judged: only the session whose claude process carries the seat's name (the hook walks up from its parent to the first `claude`
  process and reads --name / --name= / -n). The seat's name is CLOCK_GUARD_SEAT, else `seat:` in the team block of
  docs/orchestration/ORCHESTRATION.md, else "Orca". Every other session passes.
The turn: every transcript entry after the last user prompt (a user entry with text; tool results are not prompts).
  A Skill load in the middle of a turn is not a prompt either: it is a user entry with isMeta true whose text starts
  "Base directory for this skill", and the date run made before it still counts. Every other isMeta entry starts a
  turn: a message from another session is one, and a date run before it belongs to an earlier turn.
Passes:
  * a `date` command ran in the turn: `date` as the command word of any part of a Bash command (after VAR=x prefixes),
    or inside $(...) or backticks. `git log --date=iso` and a quoted "date ..." are not date runs;
  * every stated time is in the turn's own input: the prompt text or a tool result (a time read from a log is not a guess);
  * the time stands in inline code or a code block (a pasted line);
  * the digits are a duration or a ratio, not a time of day: a unit word follows them ("took 11:30 minutes", min,
    seconds, sec), or the word ratio or aspect stands next to them ("a 16:10 ratio", "aspect ratio of 16:10").
    "hours" is NOT such a word: "14:00 hours" is a time of day;
  * stop_hook_active (the second stop of one turn).
Blocks: stdout {"decision":"block","reason":...}, exit 0.
Fails OPEN (exit 0, ONE stderr line) on malformed stdin or an unreadable transcript.
Known false blocks: a bare ratio with no such word beside it ("a 16:10 screen"), and a duration in hours
  ("ran 1:45 hours"), read as a clock time. Write it in inline code, name it a ratio, or write "1 h 45 min".
Test seam: CLOCK_GUARD_PROC_ROOT (a fake /proc).
"""
import importlib.util
import json
import os
import re
import shlex
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SEAT = "Orca"
SEAT_KEY = re.compile(r"^[ \t]+seat:[ \t]*([A-Za-z0-9_-]+)[ \t]*(?:#.*)?$", re.M)
REASON = (
    "clock-time-guard: this reply states a clock time (%s) and no `date` command ran in this turn. Run `date` first and "
    "state the time it prints, or leave the time out. A time copied from this turn's tool output or from the prompt passes."
)
SKILL_LOAD = "Base directory for this skill"
UNIT = r"(?:minutes?|mins?|seconds?|secs?)"
TIME = re.compile(
    r"(?<![\w:.])([01]?\d|2[0-3]):([0-5]\d)(?::[0-5]\d)?(?!\d|:\d|x)"
    r"(?!\s*%s\b)(?!\s+(?:aspect\b|ratio\b))" % UNIT
)
RATIO_BEFORE = re.compile(r"\b(?:ratio|aspect)(?:\s+(?:of|is|was))?\s+$")
FENCE = re.compile(r"```.*?(?:```|\Z)", re.DOTALL)
INLINE = re.compile(r"`[^`\n]*`")
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
SUBST_DATE = re.compile(r"(?:\$\(|`)\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*date(?=[\s)`]|$)")
SEPARATORS = {";", "&&", "||", "|", "&", "|&", "(", ")", ";;"}


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def seat_name(cwd):
    """The seat's session name: CLOCK_GUARD_SEAT, else the team block's `seat:` of the repo that holds cwd, else Orca."""
    env = os.environ.get("CLOCK_GUARD_SEAT")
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


def fail_open(why):
    sys.stderr.write("clock-time-guard: %s; hook skipped\n" % why)
    sys.exit(0)


def argv_name(argv):
    for i, a in enumerate(argv[1:], 1):
        if a in ("--name", "-n"):
            return argv[i + 1] if i + 1 < len(argv) and argv[i + 1] else None
        if a.startswith("--name="):
            return a[len("--name="):] or None
        if not a.startswith("-"):
            return None  # --name comes first (sibling-shell.sh); a later word may be another flag's value
    return None


def session_name():
    root = os.environ.get("CLOCK_GUARD_PROC_ROOT") or "/proc"
    pid = os.getppid()
    for _ in range(12):
        if pid <= 1:
            return None
        try:
            argv = [a.decode(errors="replace") for a in open(os.path.join(root, str(pid), "cmdline"), "rb").read().split(b"\0") if a]
        except OSError:
            return None
        if argv and argv[0].rsplit("/", 1)[-1] == "claude":
            return argv_name(argv)
        try:
            status = open(os.path.join(root, str(pid), "status"), errors="replace").read()
            pid = int(re.search(r"^PPid:\s*(\d+)", status, re.MULTILINE).group(1))
        except (OSError, AttributeError, ValueError):
            return None
    return None


def times(text):
    return {
        "%d:%s" % (int(m.group(1)), m.group(2))
        for m in TIME.finditer(text)
        if not RATIO_BEFORE.search(text, max(0, m.start() - 24), m.start())
    }


def block_text(b):
    """The text of one content block (a text block, or a tool result whose content is a string or a list of blocks)."""
    if not isinstance(b, dict):
        return ""
    if b.get("type") == "text":
        return str(b.get("text") or "")
    if b.get("type") == "tool_result":
        c = b.get("content")
        if isinstance(c, str):
            return c
        if isinstance(c, list):
            return "\n".join(block_text(x) for x in c)
    return ""


def read_turn(path):
    """(last assistant text, the turn's input text, the turn's Bash commands)."""
    last, given, commands = "", [], []
    with open(path, errors="replace") as fh:
        for line in fh:
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            if not isinstance(obj, dict):
                continue
            content = (obj.get("message") or {}).get("content") if isinstance(obj.get("message"), dict) else None
            if obj.get("type") == "user":
                blocks = content if isinstance(content, list) else []
                is_prompt = isinstance(content, str) or (
                    any(isinstance(b, dict) and b.get("type") == "text" for b in blocks)
                    and not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in blocks)
                )
                text = content if isinstance(content, str) else "\n".join(block_text(b) for b in blocks)
                skill_load = obj.get("isMeta") is True and text.lstrip().startswith(SKILL_LOAD)
                if is_prompt and not skill_load:
                    given, commands = [], []  # a new turn starts here
                given.append(text)
            elif obj.get("type") == "assistant" and isinstance(content, list):
                for b in content:
                    if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") == "Bash":
                        c = (b.get("input") or {}).get("command")
                        if isinstance(c, str):
                            commands.append(c)
                joined = "".join(block_text(b) for b in content if isinstance(b, dict) and b.get("type") == "text")
                if joined.strip():
                    last = joined
    return last, "\n".join(given), commands


def runs_date(command):
    if SUBST_DATE.search(command):
        return True
    try:
        lex = shlex.shlex(command.replace("\n", " ; "), posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        toks = list(lex)
    except ValueError:
        return False
    first = True
    for tok in toks:
        if tok in SEPARATORS:
            first = True
        elif first:
            if ASSIGN.match(tok):
                continue
            if tok.rsplit("/", 1)[-1] == "date":
                return True
            first = False
    return False


def main():
    try:
        data = json.load(sys.stdin)
        if not isinstance(data, dict):
            raise ValueError("not an object")
    except ValueError as e:
        fail_open("malformed stdin (%s)" % type(e).__name__)
    if data.get("stop_hook_active"):
        return 0
    cwd = data.get("cwd") if isinstance(data.get("cwd"), str) else None
    try:
        if not load_lib("kitgate").enabled(cwd):
            return 0
    except Exception:
        return 0
    if session_name() != seat_name(cwd):
        return 0
    path = data.get("transcript_path")
    if not isinstance(path, str) or not path:
        fail_open("no transcript_path")
    try:
        last, given, commands = read_turn(path)
    except OSError as e:
        fail_open("cannot read the transcript: %s" % type(e).__name__)
    text = data.get("last_assistant_message")
    if not isinstance(text, str) or not text.strip():
        text = last
    stated = times(INLINE.sub(" ", FENCE.sub(" ", text)))
    if not stated or any(runs_date(c) for c in commands):
        return 0
    guessed = stated - times(given)
    if guessed:
        sys.stdout.write(json.dumps({"decision": "block", "reason": REASON % ", ".join(sorted(guessed))}))
    return 0


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "clock-time-guard") if _run else main())
