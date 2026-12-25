#!/usr/bin/env python3
"""Context guard (orcastration-kit): measures the session's context fill on every tool call and prompt.

Why: "self-report at 350K, hand over by 400K" depended on each session remembering to run ctx-fill.py,
and on the origin project seats kept missing it (sessions found at 378K, 411K, 462K; one ran into the
1M wall at 972K and could no longer answer). A rule everyone breaks needs a mechanism.

How: Claude Code runs this as a PostToolUse and UserPromptSubmit hook with JSON on stdin
(transcript_path, session_id, hook_event_name). It reads the transcript TAIL for the last assistant
`usage` block (the same sum ctx-fill.py uses), stays silent below the warn mark, and above it injects one
short additionalContext line, again every STEP tokens of growth (and on every prompt), so it cannot be
forgotten without adding a line to every tool call.

Opt-in: silent unless the repo's main checkout carries docs/orchestration/.kit-hooks AND
docs/orchestration/ORCHESTRATION.md says `ctx_guard: on`. Window: `context_window: 1m|200k` there
(when that line is absent: the window this session was launched with, read from its own `claude --model` argument by
scripts/launched_window.py, only when this hook's claude ancestor IS this session; else 1m). A transcript naming Haiku 4.5
or older is always 200K, and a fill above 200K is never judged on the 200K marks (a /model switch is not in argv).
`context_marks: <report>/<handover>` there (for example `500k/600k`) moves the 1M marks of that project (warn = report - 50K);
no key, or a malformed one (one warning line, today's marks), changes nothing; the 200K marks never move. The key is read by
scripts/ctx_marks.py, the same file scripts/ctx-fill.py loads.
Never fails: any error = no output, exit 0.
"""
import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True   # loading scripts/launched_window.py must not leave a __pycache__ in the plugin or a checkout

TAIL_BYTES = 512 * 1024
def _kit_home():
    """The kit's state home, the same rule as scripts/lib-kit-home.sh (tests/kit-home.test.sh pins both).

    When only the 0.16 folder (~/.orchestration-kit, before the 0.17.0 id rename) exists, the new name becomes a
    relative symlink to it in one step, so 0.16 copies of the scripts and this hook keep sharing one folder.
    A dangling link at the new name is removed, the 0.16 folder is made again if it is gone, and the new name links
    to it. A fresh install makes the new folder and links the 0.16 name to it; that link is made again on every call
    when it is missing (a failed link only warns). A 0.16 path that is not a folder, or a new name that is neither a
    folder nor a dangling link, is left alone and the hook exits 1 (one line), never running on a split state."""
    home = os.path.expanduser("~")
    new, oldname = os.path.join(home, ".orcastration-kit"), ".orchestration-kit"  # the 0.16 folder name
    old = os.path.join(home, oldname)

    def broken(msg):
        sys.stderr.write("orcastration-kit: %s is not a folder (a file or a broken link); move it away, then run this again\n" % msg)
        sys.exit(1)

    if os.path.lexists(old) and not os.path.isdir(old):
        broken("the 0.16 folder path ~/%s" % oldname)
    if os.path.lexists(new) and not os.path.isdir(new) and not (os.path.islink(new) and not os.path.exists(new)):
        broken("~/.orcastration-kit")
    if os.path.islink(new) and not os.path.exists(new):
        gone = os.readlink(new)
        try:
            if os.path.islink(new) and not os.path.exists(new):  # re-checked right before the unlink
                os.unlink(new)
        except OSError:
            pass
        try:
            os.makedirs(old, exist_ok=True)  # gone (or never there): made again, so both names stay one folder
        except OSError:
            pass
        try:
            os.symlink(oldname, new)
        except OSError:
            pass  # a racing twin healed it first: the check below decides
        sys.stderr.write("orcastration-kit: ~/.orcastration-kit was a link to a missing folder (%s); it links to the 0.16 folder ~/%s again\n" % (gone, oldname))
    elif os.path.lexists(new):
        if os.path.isdir(old) and not os.path.exists(os.path.join(new, ".kit-home-both-warned")) \
                and os.path.realpath(new) != os.path.realpath(old):
            sys.stderr.write("orcastration-kit: both ~/.orcastration-kit and the 0.16 folder ~/%s exist; using ~/.orcastration-kit\n" % oldname)
            try:
                open(os.path.join(new, ".kit-home-both-warned"), "w").close()
            except OSError:
                pass
    elif os.path.isdir(old):
        try:
            os.symlink(oldname, new)
            sys.stderr.write("orcastration-kit: state folder is now ~/.orcastration-kit (a link to the 0.16 folder ~/%s)\n" % oldname)
        except OSError:
            pass  # a racing twin made it first, or HOME is read-only: the new name is used either way
    else:
        try:  # a fresh install: the new name is the real folder; the 0.16 name links to it below
            os.makedirs(new, exist_ok=True)
            sys.stderr.write("orcastration-kit: made the state folder ~/.orcastration-kit; the 0.16 folder name ~/%s links to it, so 0.16 copies of the scripts share it\n" % oldname)
        except OSError:
            pass
    if os.path.isdir(new) and not os.path.islink(new) and not os.path.lexists(old):
        try:
            os.symlink(".orcastration-kit", old)
        except OSError:
            sys.stderr.write("orcastration-kit: could not link the 0.16 folder name ~/%s to ~/.orcastration-kit; a 0.16 copy of a script would make its own folder (run /orcastration-kit:kit-init in each project to refresh the copies)\n" % oldname)
    if os.path.lexists(new) and not os.path.isdir(new):
        broken("~/.orcastration-kit")
    return new


STATE_DIR = os.path.join(os.environ.get("KIT_STATE_DIR") or _kit_home(), "ctx-guard")
MARKS = {
    "large": {"warn": 300_000, "report": 350_000, "handover": 400_000, "wall": 1_000_000, "step": 15_000},
    "small": {"warn": 100_000, "report": 120_000, "handover": 150_000, "wall": 200_000, "step": 8_000},
}
ON = re.compile(r"^[ \t]*ctx_guard:[ \t]*(on|true|yes|enforced)([ \t#]|$)", re.M)
WINDOW = re.compile(r"^[ \t]*context_window:[ \t]*(\S+)", re.M)


def _ctx_marks():
    """scripts/ctx_marks.py (the one parser of the context_marks key), or None when it cannot be loaded: the defaults then stand."""
    try:
        import importlib.util
        path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts", "ctx_marks.py")
        spec = importlib.util.spec_from_file_location("ctx_marks", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod
    except Exception:
        return None


def large_marks(override):
    """MARKS["large"], moved to (report, handover) when the project set a valid context_marks key."""
    if not override:
        return MARKS["large"]
    report, handover = override
    return dict(MARKS["large"], warn=report - 50_000, report=report, handover=handover)


def main_checkout(cwd):
    """The main worktree of the repo holding cwd (the marker and overlay live there), or None."""
    try:
        out = subprocess.run(["git", "-C", cwd, "worktree", "list", "--porcelain"],
                             capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    first = out.splitlines()[0] if out else ""
    return first[len("worktree "):] if first.startswith("worktree ") else None


def config(cwd):
    """(enabled, small_window, declared, large_override, warning) for the repo holding cwd; declared = the team block names a
    context_window; large_override = the valid (report, handover) of its context_marks key, else None; warning = one line
    about a malformed key (the defaults then stand)."""
    top = main_checkout(cwd)
    if not top or not os.path.isfile(os.path.join(top, "docs/orchestration/.kit-hooks")):
        return False, False, False, None, None
    try:
        text = open(os.path.join(top, "docs/orchestration/ORCHESTRATION.md"), encoding="utf8").read()
    except OSError:
        return False, False, False, None, None
    w = WINDOW.search(text)
    mod = _ctx_marks()
    override, warning = mod.read_key(text) if mod else (None, None)
    return bool(ON.search(text)), bool(w and w.group(1).lower() in ("200k", "200000")), bool(w), override, warning


def _launched_window():
    """scripts/launched_window.py, loaded by path."""
    import importlib.util
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts", "launched_window.py")
    spec = importlib.util.spec_from_file_location("launched_window", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def small_haiku(model):
    """True when the transcript names a Haiku with no 1M window (4.5 or older)."""
    try:
        return "haiku" in model.lower() and _launched_window().small_haiku(model)
    except Exception:
        return False


def launched_small(session_id):
    """True / False = this session was launched with a 200K / 1M window; None = not known (no claude ancestor that is this session)."""
    try:
        mod = _launched_window()
        lw = mod.from_env()
        return (lw["window"] == "200k") if mod.owns(lw, session_id) else None
    except Exception:
        return None


def last_usage(path):
    """(fill, model) from the last assistant turn that carries usage, reading only the tail."""
    size = os.path.getsize(path)
    with open(path, "rb") as fh:
        fh.seek(max(0, size - TAIL_BYTES))
        lines = fh.read().split(b"\n")
    for raw in reversed(lines):
        if b'"assistant"' not in raw or b'"usage"' not in raw:
            continue
        try:
            o = json.loads(raw)
        except ValueError:
            continue  # the first line of the tail is usually cut in half
        if o.get("type") != "assistant":
            continue
        msg = o.get("message") or {}
        u = msg.get("usage") or {}
        fill = u.get("input_tokens", 0) + u.get("cache_read_input_tokens", 0) + u.get("cache_creation_input_tokens", 0)
        if fill:
            return fill, msg.get("model") or ""
    return 0, ""


def k(n):
    return f"{n // 1000}K"


def message(fill, m):
    if fill >= m["handover"]:
        return (f"CONTEXT GUARD: fill {k(fill)} is PAST the {k(m['handover'])} handover mark (wall {k(m['wall'])}). "
                f"Stop taking new work now. Sibling: finish or park the row, report your fill to the seat, run "
                f"/orcastration-kit:retro and reply \"retro complete\". Seat: wait for your own subagents and background "
                f"shells, write the handover block under the board banner, then recycle yourself with "
                f"scripts/recycle-sibling.sh. Tell the human in one line that you are recycling.")
    if fill >= m["report"]:
        return (f"CONTEXT GUARD: fill {k(fill)} crossed the {k(m['report'])} self-report mark. Report it now "
                f"(sibling: to the seat; seat: on the board banner and to the human), start no new row, and hand "
                f"over before {k(m['handover'])}.")
    return (f"CONTEXT GUARD: fill {k(fill)}, approaching the {k(m['report'])} self-report mark. Finish in-flight "
            f"work; do not start a large row.")


def main():
    try:
        hook = json.load(sys.stdin)
        path = hook.get("transcript_path") or ""
        event = hook.get("hook_event_name") or "PostToolUse"
        sid = re.sub(r"[^A-Za-z0-9_-]", "_", hook.get("session_id") or os.path.basename(path)[:-6])
        if not path or not os.path.exists(path):
            return
        enabled, small_window, declared, override, warning = config(hook.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
        if not enabled:
            return
        if warning:
            sys.stderr.write("orcastration-kit ctx-guard: " + warning + "\n")   # one line; the guard keeps running on the default marks
        fill, model = last_usage(path)
        fits = fill <= MARKS["small"]["wall"]
        launched = None if declared else launched_small(hook.get("session_id") or os.path.basename(path)[:-6])
        small = small_window or (launched is True and fits) or (small_haiku(model) and fits)
        m = MARKS["small"] if small else large_marks(override)
        if fill < m["warn"]:
            return
        # Rate limit: speak again only after STEP more tokens, when a mark is newly crossed, or on a prompt.
        os.makedirs(STATE_DIR, exist_ok=True)
        state_file = os.path.join(STATE_DIR, f"{sid}.last")
        try:
            last = int(open(state_file).read().strip() or 0)
        except (OSError, ValueError):
            last = 0
        if last and fill < last:
            last = 0  # the session was cleared or compacted: start over
        crossed = any(last < m[key] <= fill for key in ("warn", "report", "handover"))
        if not crossed and fill - last < m["step"] and event != "UserPromptSubmit":
            return
        with open(state_file, "w") as fh:
            fh.write(str(fill))
        text = message(fill, m) + ((" (" + warning + ")") if warning and not small else "")
        print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}}))
    except Exception:
        return  # a guard must never break the session it guards


if __name__ == "__main__":
    main()
