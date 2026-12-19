#!/usr/bin/env python3
"""write-rules-guard (orcastration-kit): a PreToolUse hook (Write, Edit, MultiEdit, NotebookEdit) for two kit rules that lived as
text only and were broken anyway.

W1 the log is append-only (templates/ORCHESTRATION.md: "Edit (append after the last lines), NEVER Write"). The log is the `log:`
   key of docs/orchestration/ORCHESTRATION.md in the file's own repo (default docs/timeline/build-log.md; a `<placeholder>` keeps
   the default). A Write is refused; an Edit or a MultiEdit item is refused unless its new_string keeps its old_string whole and
   only INSERTS text at a line boundary OF THE FILE (judged in the file as it is now, so "10" -> "1\n10" cannot split a line);
   replace_all is refused. A milestone append and an insert before a line pass; "10 tests" -> "110 tests" does not, and a typo
   fix in the newest entry does not either (append a correction line). A file that cannot be read, or an old_string not found
   once, falls back to the same edge check inside new_string.
W2 haiku never writes facts (the orchestrate skill's model table): a writer whose model names haiku may not write the log, the
   board (docs/orchestration/AGENT_BOARD.md) or the status doc (the `status doc:` key, default docs/AI_CONTEXT.md). A SESSION is
   judged by the newest assistant model of transcript_path. A SUBAGENT (the hook input carries agent_id or agent_type) is judged
   by ITS model: first its own transcript <session>/subagents/agent-<agent_id>.jsonl, then the model line of its agent file
   (<cwd>/.claude/agents, $CLAUDE_PROJECT_DIR/.claude/agents, then $CLAUDE_CONFIG_DIR or ~/.claude/agents; "inherit" = the
   parent's model). Unknown = not judged: a session passes silently, a subagent passes with one stderr note.
No escape variable: neither rule has a session case (a log correction is a new appended line).
NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py: marker docs/orchestration/.kit-hooks and `safety_guards: on`).
STATED LIMITS: Bash writes (cat >>, sed -i, python open) to these files are not judged; an Edit that keeps old_string whole but
appends a false fact passes; a built-in agent type with no transcript yet is unknown; a path outside a git repo is not judged.
Exit 2 + ONE stderr line when refused; exit 0 otherwise; any crash exits 0 (a broken hook never blocks a session).
Test seam: WRITE_RULES_GUARD_TEST_CRASH=1 raises inside main.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FILE_TOOLS = {"Write": "file_path", "Edit": "file_path", "MultiEdit": "file_path", "NotebookEdit": "notebook_path"}
DEFAULT_LOG = "docs/timeline/build-log.md"
DEFAULT_STATUS = "docs/AI_CONTEXT.md"
BOARD = "docs/orchestration/AGENT_BOARD.md"

MSG_LOG_WRITE = ("write-rules-guard: REFUSED, a Write replaces {p}, and the log is append-only (Edit, never Write). Use Edit "
                 "with old_string = the last lines and new_string = those lines plus the new entry.")
MSG_LOG_EDIT = ("write-rules-guard: REFUSED, this Edit of {p} changes or splits an existing line (its new_string does not keep its "
                "old_string whole and insert only whole lines at a line edge of the file, or it uses replace_all), and the log is "
                "append-only (a typo in the newest entry too): append a correction line instead.")
MSG_HAIKU = ("write-rules-guard: REFUSED, this {who} runs a haiku model ({m}) and {p} holds facts (SHAs, counts, verdicts): haiku "
             "never writes facts. Hand the text to the seat or a session on a larger model.")
MSG_UNKNOWN = ("write-rules-guard: note, subagent {a} writes {p} and its model is unknown (no transcript entry, no agent file "
               "model line): not judged.")
NOTES = []  # a pass-time note (unknown subagent model); printed only when nothing is refused, so a refusal stays ONE line
AGENT_NAME = re.compile(r"^[A-Za-z0-9_.:-]{1,100}$")
MODEL_LINE = re.compile(r"^model:\s*['\"]?([^'\"\s#]+)", re.MULTILINE)


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def toplevel(path):
    """The worktree root that holds `path` (realpath), or None."""
    d = os.path.dirname(path)
    while d and not os.path.isdir(d):
        d = os.path.dirname(d)
    try:
        out = subprocess.run(["git", "-C", d or "/", "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=3)
    except Exception:
        return None
    return os.path.realpath(out.stdout.strip()) if out.returncode == 0 and out.stdout.strip() else None


def conf_path(top, key, default):
    """`<key>: <path>` from the repo's ORCHESTRATION.md (a `<placeholder>`, an empty value or no file keeps the default)."""
    try:
        with open(os.path.join(top, "docs", "orchestration", "ORCHESTRATION.md"), encoding="utf-8", errors="replace") as f:
            for line in f:
                m = re.match(r"^\s*" + re.escape(key) + r":\s*([^\s#]+)", line)
                if m and not m.group(1).startswith("<"):
                    v = m.group(1)
                    return v[2:] if v.startswith("./") else v
    except OSError:
        pass
    return default


def latest_model(transcript_path):
    if not isinstance(transcript_path, str) or not os.path.isfile(transcript_path):
        return None
    with open(transcript_path, "rb") as f:
        f.seek(0, 2)
        f.seek(max(0, f.tell() - 2_000_000))
        lines = f.read().decode("utf8", "replace").splitlines()
    for line in reversed(lines):
        if '"assistant"' not in line:
            continue
        try:
            e = json.loads(line)
        except ValueError:
            continue
        m = (e.get("message") or {}).get("model") if e.get("type") == "assistant" else None
        if isinstance(m, str) and m and not m.startswith("<"):  # "<synthetic>" = an API error entry, not the model
            return m
    return None


def agent_file_model(hook, agent_type):
    """The model line of the agent's definition file, or None. agent_type is a name, never a path (no '/', no '..')."""
    if not isinstance(agent_type, str) or not AGENT_NAME.match(agent_type) or ".." in agent_type:
        return None
    dirs = []
    for base in (hook.get("cwd"), os.environ.get("CLAUDE_PROJECT_DIR")):
        if isinstance(base, str) and base:
            dirs.append(os.path.join(base, ".claude", "agents"))
    cfg = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    dirs.append(os.path.join(cfg, "agents"))
    for d in dirs:
        f = os.path.join(d, agent_type.split(":")[-1] + ".md")
        if os.path.isfile(f):
            with open(f, encoding="utf8", errors="replace") as fh:
                head = fh.read(4000)
            if head.startswith("---"):
                fm = head.split("---", 2)[1] if head.count("---") >= 2 else head
                m = MODEL_LINE.search(fm)
                if m:
                    return m.group(1)
            return None  # the first file found is the agent; no model line = unknown
    return None


def writer_model(hook):
    """(who, model): the model of the writer of this tool call, or (who, None) when unknown."""
    tp = hook.get("transcript_path")
    agent_id, agent_type = hook.get("agent_id"), hook.get("agent_type")
    if not (agent_id or agent_type):
        return "session", latest_model(tp)
    if isinstance(tp, str) and "/subagents/" in tp.replace("\\", "/"):
        m = latest_model(tp)  # the transcript is the subagent's own
        if m:
            return "subagent", m
    if isinstance(agent_id, str) and re.match(r"^[A-Za-z0-9_-]{1,100}$", agent_id) and isinstance(tp, str) and tp.endswith(".jsonl"):
        m = latest_model(os.path.join(tp[: -len(".jsonl")], "subagents", "agent-%s.jsonl" % agent_id))
        if m:
            return "subagent", m
    m = agent_file_model(hook, agent_type)
    if m and m.lower() == "inherit":
        return "subagent", latest_model(tp) if "/subagents/" not in str(tp) else None
    return "subagent", m


def _edge_ok(text, pos, ins):
    """Inserting ins at text[pos] keeps every existing line whole. The insertion point ITSELF must be a line boundary of
    the file (round 2: the insert's own newlines are not one, or "\n...\n" splits a line anywhere): at a line start the
    insert must end with a newline (or nothing follows), at a line end it must start with one (or the line is empty)."""
    at_start = pos == 0 or text[pos - 1] == "\n"
    at_end = pos == len(text) or text[pos] == "\n"
    return (at_start and (ins.endswith("\n") or pos == len(text))) or (at_end and (ins.startswith("\n") or at_start))


def appends_in_file(text, old, new):
    """None when the file view cannot judge (old not found exactly once); else True when new only inserts whole lines
    before or after old at a line boundary of the file."""
    if old == "" or text.count(old) != 1:
        return None
    at = text.index(old)
    if new.startswith(old) and _edge_ok(text, at + len(old), new[len(old):]):
        return True
    return bool(new.endswith(old) and _edge_ok(text, at, new[: len(new) - len(old)]))


def appends(old, new):
    """True when new keeps old whole AT A LINE EDGE: old + text that starts a new line, or text that ends a line + old.
    "10 tests" -> "110 tests" keeps old whole but changes a fact inside the line."""
    if old == "":
        return True
    if new.startswith(old) and (old.endswith("\n") or new[len(old):].startswith("\n")):
        return True
    return new.endswith(old) and (old.startswith("\n") or new[: len(new) - len(old)].endswith("\n"))


def judge(hook):
    tool = hook.get("tool_name")
    if tool not in FILE_TOOLS:
        return None
    ti = hook.get("tool_input") or {}
    path = ti.get(FILE_TOOLS[tool])
    if not isinstance(path, str) or not path:
        return None
    if not os.path.isabs(path) and isinstance(hook.get("cwd"), str):
        path = os.path.join(hook["cwd"], path)
    real = os.path.realpath(path)
    top = toplevel(real)
    if not top:
        return None
    rel = os.path.relpath(real, top).replace(os.sep, "/")
    log = conf_path(top, "log", DEFAULT_LOG)
    facts = {log, BOARD, conf_path(top, "status doc", DEFAULT_STATUS)}
    if rel in facts:  # first: a haiku writer hears the haiku rule, not an append hint
        who, m = writer_model(hook)
        if m and "haiku" in m.lower():
            return MSG_HAIKU.format(who=who, m=m, p=rel)
        if m is None and who == "subagent":
            NOTES.append(MSG_UNKNOWN.format(a=hook.get("agent_type") or hook.get("agent_id"), p=rel))
    if rel == log:
        if tool == "Write":
            return MSG_LOG_WRITE.format(p=rel)
        if tool == "Edit" and ti.get("replace_all") is True:
            return MSG_LOG_EDIT.format(p=rel)
        pairs = []
        if tool == "Edit":
            pairs = [(ti.get("old_string"), ti.get("new_string"))]
        elif tool == "MultiEdit":
            pairs = [(e.get("old_string"), e.get("new_string")) for e in (ti.get("edits") or []) if isinstance(e, dict)]
            if any(isinstance(e, dict) and e.get("replace_all") is True for e in (ti.get("edits") or [])):
                return MSG_LOG_EDIT.format(p=rel)
        try:
            with open(real, encoding="utf8", newline="") as fh:
                text = fh.read()
        except (OSError, UnicodeDecodeError):
            text = None
        for old, new in pairs:
            if not (isinstance(old, str) and isinstance(new, str)):
                continue
            ok = appends_in_file(text, old, new) if text is not None else None
            if ok is None:
                ok = appends(old, new)
            if not ok:
                return MSG_LOG_EDIT.format(p=rel)
            if text is not None and old and text.count(old) == 1:
                text = text.replace(old, new, 1)  # a MultiEdit item sees the file as the items before it left it
    return None


def main():
    try:
        hook = json.load(sys.stdin)
        if os.environ.get("WRITE_RULES_GUARD_TEST_CRASH") == "1":
            raise RuntimeError("test crash")
        if not isinstance(hook, dict):
            return 0
        cwd = hook.get("cwd") if isinstance(hook.get("cwd"), str) else None
        if not load_lib("kitgate").enabled(cwd):
            return 0
        msg = judge(hook)
    except Exception:  # fail open: a broken hook must never block all work
        return 0
    if msg:
        print(msg, file=sys.stderr)
        return 2
    for n in NOTES[:1]:
        print(n, file=sys.stderr)
    return 0


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "write-rules-guard") if _run else main())
