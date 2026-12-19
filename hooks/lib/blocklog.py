"""blocklog: every blocking kit hook writes ONE line when it blocks a live call (orcastration-kit).

Why: a hook that refuses an act leaves no trace outside the session that was refused, so nobody can count which rules are hit,
how often, or by whom. One shared log answers that with a grep (`cut -f2 hook-blocks.log | sort | uniq -c`).

Log: $KIT_HOOK_BLOCK_LOG, else ~/.orcastration-kit/hook-blocks.log when that folder exists. The hook never makes the kit's state
folder (scripts/lib-kit-home.sh owns that, with its 0.16 link rules); no folder = no log.
Line (TAB separated): ISO time with offset, hook name, kind (exit2 | block | deny), session id, cwd, the first line of the reason
(300 characters at most; a TAB inside is a space).
Only a LIVE call is logged: the hook input JSON must carry a non-empty session_id (Claude Code always sends one). A test that feeds
a hook bare {tool_name, tool_input} writes nothing, so a test run never fills the log with fake refusals.

Use it from a hook's entry point, so no refusal site needs its own call:
    sys.exit(load_lib("blocklog").run(main, "my-guard"))
run() calls main(), lets the hook's own stdout and stderr through unchanged (a tee), and logs when the hook
  * returned or exited 2 (a PreToolUse refusal), or
  * printed {"decision": "block", ...} (a Stop hook block), or
  * printed "permissionDecision": "deny" (a PreToolUse JSON denial).
It returns the hook's exit code. An exception from main() is raised again unchanged. log_block(hook, reason, kind, session) is the
direct call. The bash hooks use hooks/lib/blocklog.sh (kit_block_log), which writes the same line.
Never changes a verdict: every fault of the logger itself (an unwritable folder, a full disk) is swallowed.
"""
import datetime
import io
import json
import os
import sys

MAX_REASON = 300


def log_path():
    """The log file, or None when there is nowhere to write (no override and no kit state folder)."""
    env = os.environ.get("KIT_HOOK_BLOCK_LOG")
    if env:
        return env
    home = os.environ.get("HOME") or os.path.expanduser("~")
    kh = os.path.join(home, ".orcastration-kit")
    return os.path.join(kh, "hook-blocks.log") if os.path.isdir(kh) else None


def log_block(hook, reason, kind="exit2", session=""):
    """Append one line; never raises."""
    try:
        path = log_path()
        if not path:
            return
        first = ""
        for ln in str(reason or "").splitlines():
            if ln.strip():
                first = ln.strip()
                break
        first = first.replace("\t", " ")[:MAX_REASON]
        try:
            cwd = os.getcwd()
        except Exception:
            cwd = "?"
        stamp = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(path, "a", encoding="utf-8") as f:
            f.write("\t".join([stamp, str(hook), kind, str(session or "-").replace("\t", " "), cwd, first]) + "\n")
    except Exception:
        pass


class _Tee:
    """Writes through to the real stream and keeps a copy."""

    def __init__(self, real):
        self._real = real
        self.copy = io.StringIO()

    def write(self, s):
        try:
            self.copy.write(s)
        except Exception:
            pass
        return self._real.write(s)

    def __getattr__(self, name):
        return getattr(self._real, name)


def _json_block(out):
    """("block" | "deny", reason) when stdout holds a block or deny JSON object, else None."""
    for ln in out.splitlines():
        ln = ln.strip()
        if not ln.startswith("{"):
            continue
        try:
            obj = json.loads(ln)
        except Exception:
            continue
        if not isinstance(obj, dict):
            continue
        if obj.get("decision") == "block":
            return "block", obj.get("reason", "")
        hso = obj.get("hookSpecificOutput")
        if isinstance(hso, dict) and hso.get("permissionDecision") == "deny":
            return "deny", hso.get("permissionDecisionReason", "")
    return None


def run(main, hook):
    """Call main() with a tee on stdout and stderr; log a block; return main's exit code."""
    session = ""
    try:
        text = sys.stdin.read()
        sys.stdin = io.StringIO(text)  # main() reads the same text
        obj = json.loads(text)
        if isinstance(obj, dict) and isinstance(obj.get("session_id"), str):
            session = obj["session_id"].strip()
    except Exception:
        pass
    out, err = _Tee(sys.stdout), _Tee(sys.stderr)
    real_out, real_err = sys.stdout, sys.stderr
    sys.stdout, sys.stderr = out, err
    try:
        try:
            rc = main()
        except SystemExit as e:
            rc = e.code
    finally:
        sys.stdout, sys.stderr = real_out, real_err
    try:
        if session:
            hit = _json_block(out.copy.getvalue())
            if hit:
                log_block(hook, hit[1], hit[0], session)
            elif (0 if rc is None else rc) == 2:
                log_block(hook, err.copy.getvalue() or out.copy.getvalue(), "exit2", session)
    except Exception:
        pass
    return rc
