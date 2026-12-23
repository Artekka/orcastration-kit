#!/usr/bin/env python3
"""no-prompt (orcastration-kit): a permission dialog never reaches the human.

Wired on the PermissionRequest event (hooks/hooks.json). Every call that would show a permission dialog is DENIED, with ONE
message that tells the session how to do it another way. Why: a dialog that nobody sees (a session on another account, the
human away, a phone) blocks that session until someone taps; the human ordered that no dialog reaches them, and asked for the
forms that prompt to be counted and cured, not approved one by one.

What it does:
  * DENIES only. It never grants, never asks, never edits a setting: the only answer it can give is the deny object below.
  * Writes ONE JSON line per refusal to <kit home>/scratch/hooks/no-prompt.log (env KIT_NO_PROMPT_LOG moves it), so that
    scripts/no-prompt-report.sh can count the command shapes that prompt.
  * FAILS OPEN: input that is not a JSON object, another event, a project that switched it off, any error here: no output and exit
    0, so the dialog shows as it would without this hook. A broken hook must never turn into a wrongly refused call.
  * AskUserQuestion and ExitPlanMode get NO answer (and no log line): the CLI raises a PermissionRequest for them, but they are
    the session asking or planning with the human, and the seat's `questions: AskUserQuestion` mode needs them.
  * `no_prompt: off` in the team block of the project's docs/orchestration/ORCHESTRATION.md switches it off (default on).

Per project (read from the MAIN checkout of the payload's cwd; nothing is guessed when the file is missing):
  * the scratch folder in the message is the project's `evidence dir:` line (the part before its first `<` placeholder), else
    `~/.orcastration-kit/scratch`;
  * `no_prompt_note: <one sentence>` in the team block is appended to the message, for a rule only that project has.

STATED LIMIT: the human can no longer approve a dialog by tap. A step only the human may approve has to reach them as a
`! <command>` they paste. Runs under `python3 -I`; loaded by hooks.json with `|| true` and a python3 check, like every kit hook.
"""
import json
import os
import re
import subprocess
import sys
import time

DEFAULT_SCRATCH = "~/.orcastration-kit/scratch"
MSG = (
    "REFUSED by no-prompt: this call would have shown the human a permission prompt, and they have ordered that none reaches them. "
    "Nothing was granted. Do it another way, and never send the same form again: "
    "(1) one plain command a call: no `;` chain, no heredoc in the same call as an `rm` or a redirect; "
    "(2) change a file with the Edit or Write tool, never with python or sed in a heredoc; "
    "(3) `rm` only with a full literal path, in a call of its own; "
    "(4) read a saved tool result with the Read tool (offset, limit) or `tail -n +N <path>`; never `sed -n 'N,$p'` "
    "(the `$p` makes the shell form unsure); "
    "(5) a path outside the project, your own worktree and `{scratch}` is not for you.{note} "
    "If a permission is absolutely required and no other form works: STOP that step, finish the rest, and send the seat the exact "
    "command and this line; the seat brings it to the human, who may allow it as a one-off."
)
KEY_RE = r"^[ \t]+{key}:[ \t]*(.*?)[ \t]*$"
# CLI 2.1.357 raises a PermissionRequest for these two, but they are not permissions: AskUserQuestion is the seat's question mode
# (`questions: AskUserQuestion`) and ExitPlanMode is a plan approval. Denying them would break the seat's way to ask the human.
DIALOG_TOOLS = ("AskUserQuestion", "ExitPlanMode")


def main_checkout(cwd):
    here = cwd if isinstance(cwd, str) and os.path.isdir(cwd) else os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    out = subprocess.run(["git", "-C", here, "worktree", "list", "--porcelain"], capture_output=True, text=True, timeout=3)
    if out.returncode != 0:
        return None
    first = out.stdout.split("\n", 1)[0]
    return first[len("worktree "):] if first.startswith("worktree ") else None


def team_value(text, key):
    """A team-block key's value with a trailing ` # comment` removed; None when the key is absent."""
    m = re.search(KEY_RE.format(key=re.escape(key)), text, re.M)
    if not m:
        return None
    return re.sub(r"[ \t]+#.*$", "", m.group(1)).strip()


def project_conf(cwd):
    """(off, scratch, note) from the project's ORCHESTRATION.md; defaults when there is no file or no main checkout."""
    off, scratch, note = False, DEFAULT_SCRATCH, ""
    try:
        main = main_checkout(cwd)
        if not main:
            return off, scratch, note
        with open(os.path.join(main, "docs", "orchestration", "ORCHESTRATION.md"), encoding="utf-8", errors="replace") as f:
            text = f.read()
    except Exception:
        return off, scratch, note
    tm = re.search(r"^team:[ \t]*(?:#.*)?$", text, re.M)
    team = text[tm.end():] if tm else ""
    team = re.split(r"\n[^ \t#\n]", team, 1)[0]  # the team block ends at the next unindented line
    if (team_value(team, "no_prompt") or "").lower() in ("off", "false", "no"):
        off = True
    n = team_value(team, "no_prompt_note")
    if n:
        note = " " + n.rstrip(".") + "."
    # The path may hold a space ("Agent Scratchpad"), so it ends at the first `<` placeholder, at two spaces or at ` (`.
    m = re.search(r"^evidence dir:[ \t]*(.+)$", text, re.M)
    if m:
        base = re.split(r"<|[ \t]{2,}|[ \t]\(", m.group(1), 1)[0].strip().rstrip("/")
        if base:
            scratch = base
    return off, scratch, note


def log_path():
    p = os.environ.get("KIT_NO_PROMPT_LOG")
    return p if p else os.path.join(os.path.expanduser("~"), ".orcastration-kit", "scratch", "hooks", "no-prompt.log")


def write_log(d):
    try:
        ti = d.get("tool_input") or {}
        what = ti.get("command") or ti.get("file_path") or ti.get("path") or json.dumps(ti)[:300]
        line = {"t": time.strftime("%Y-%m-%d %H:%M:%S"), "session": d.get("session_id"), "cwd": d.get("cwd"),
                "tool": d.get("tool_name"), "what": str(what)[:600]}
        p = log_path()
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "a", encoding="utf-8") as f:
            f.write(json.dumps(line) + "\n")
    except Exception:
        pass  # a log that cannot be written never turns a refusal into a prompt


def main():
    try:
        d = json.load(sys.stdin)
        if not isinstance(d, dict) or d.get("hook_event_name") != "PermissionRequest":
            return
        if d.get("tool_name") in DIALOG_TOOLS:
            return  # a question or a plan approval is the session talking to the human, not a permission: no answer, no log
        off, scratch, note = project_conf(d.get("cwd"))
        if off:
            return
        msg = MSG.format(scratch=scratch, note=note)
    except Exception:
        return
    write_log(d)
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest",
                                             "decision": {"behavior": "deny", "message": msg}}}))


main()
