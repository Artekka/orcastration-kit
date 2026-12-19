#!/usr/bin/env bash
# Tests for hooks/write-rules-guard.py, a PreToolUse hook on Write/Edit/MultiEdit/NotebookEdit for two kit rules that lived as text:
#   W1 the log is append-only (the `log:` key of ORCHESTRATION.md, default docs/timeline/build-log.md): a Write is refused; an Edit
#      must keep its old_string whole and insert only whole lines at a line edge of the file; replace_all is refused.
#   W2 haiku never writes facts: a writer whose model names haiku may not write the log, the board or the status doc.
# Fake repos, fake transcripts and agent files. Run: bash tests/hook-write-rules-guard.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || { echo "hook-write-rules-guard: SKIP (no python3 or git)"; exit 0; }
H="$ROOT/hooks/write-rules-guard.py"
while IFS= read -r line; do if [ "$line" = ok ]; then ok; else bad "$line"; fi; done < <(python3 -I - "$H" <<'PY'
import json, os, subprocess, sys, tempfile
H = sys.argv[1]
root = tempfile.mkdtemp(prefix="write-rules-")
def repo(name, conf=None):
    r = os.path.join(root, name); os.makedirs(os.path.join(r, "docs", "orchestration")); os.makedirs(os.path.join(r, "docs", "timeline"))
    subprocess.run(["git", "init", "-q", r], check=True)
    if conf is not None:
        open(os.path.join(r, "docs", "orchestration", "ORCHESTRATION.md"), "w").write(conf)
    return r
R = repo("r")
LOG = os.path.join(R, "docs", "timeline", "build-log.md")
def put(text, path=LOG):
    os.makedirs(os.path.dirname(path), exist_ok=True); open(path, "w").write(text); return path
def hook(payload, env_extra=None, check_only=True):
    env = {"PATH": os.environ["PATH"], "HOME": root}
    if check_only:
        env["KIT_HOOKS_CHECK_ONLY"] = "1"
    env.update(env_extra or {})
    r = subprocess.run(["python3", "-I", H], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
    return r
def edit(p, old, new, **extra):
    return hook({"tool_name": "Edit", "tool_input": {"file_path": p, "old_string": old, "new_string": new, **extra}, "cwd": R})
def write(p, **top):
    return hook({"tool_name": "Write", "tool_input": {"file_path": p, "content": "x"}, "cwd": R, **top})
def want(label, r, rc, text=None):
    good = r.returncode == rc and (text is None or text in r.stderr) and (rc != 2 or len([x for x in r.stderr.split("\n") if x]) == 1)
    print("ok" if good else f"FAIL {label}: rc {r.returncode} {r.stderr.strip()[:200]}")
FILE = "## Milestone 899\n\n- Net: 10 tests passed.\n- SHA abc.\n"
# W1
put(FILE)
want("a Write to the log", write(LOG), 2, "append-only")
want("the milestone append", edit(LOG, "- SHA abc.\n", "- SHA abc.\n\n## Milestone 900\n\nDid X.\n"), 0)
want("the milestone append without the final newline", edit(LOG, "- SHA abc.", "- SHA abc.\n\n## Milestone 900\n\nDid X."), 0)
want("a whole-line insert before a line", edit(LOG, "- SHA abc.", "- Note: x.\n- SHA abc."), 0)
want("a changed fact", edit(LOG, "SHA abc", "SHA def"), 2, "append a correction line instead")
want("a dropped line", edit(LOG, "- Net: 10 tests passed.\n- SHA abc.\n", "- Net: 10 tests passed.\n"), 2)
want("a number grown inside a line", edit(LOG, "10 tests passed", "110 tests passed"), 2)
want("old '10' -> new '1\\n10' splits a line", edit(LOG, "10", "1\n10"), 2)
want("a mid-line insert", edit(LOG, "10 tests", "10 tests\nno, 9"), 2)
want("an insert before a mid-line old_string", edit(LOG, "tests passed.", "x\ntests passed."), 2)
want("replace_all", edit(LOG, "- SHA abc.\n", "- SHA abc.\nb\n", replace_all=True), 2)
put("Gate: 10 tests passed at abc.\n")
want("a mid-line insert wrapped in newlines", edit(LOG, "10 tests", "10 tests\nno, 9\n"), 2)
want("a newline-led insert mid-line", edit(LOG, "passed at abc.", "\nX\npassed at abc."), 2)
put("a\nlast")
want("text glued onto a last line with no final newline", edit(LOG, "last", "last more"), 2)
want("a new line after a last line with no final newline", edit(LOG, "last", "last\nmore"), 0)
put(FILE + "\n## Milestone 900\n\nnew.\n")
want("a typo fix in the newest entry", edit(LOG, "new.\n", "news.\n"), 2)
put(FILE)
mh = lambda edits: hook({"tool_name": "MultiEdit", "tool_input": {"file_path": LOG, "edits": edits}, "cwd": R})
want("a MultiEdit with one rewriting item", mh([{"old_string": "- SHA abc.\n", "new_string": "- SHA abc.\nx\n"}, {"old_string": "10 tests", "new_string": "9 tests"}]), 2)
want("a MultiEdit of appends, each judged on the file the items before it left", mh([{"old_string": "- SHA abc.\n", "new_string": "- SHA abc.\nx\n"}, {"old_string": "x\n", "new_string": "x\ny\n"}]), 0)
want("another file under docs/timeline", edit(os.path.join(R, "docs", "timeline", "other.md"), "a", "b"), 0)
# the log path comes from the `log:` key
R2 = repo("r2", "team:\n  seat: Orca\nlog:          notes/history.md   # append-only\n")
L2 = put("one\n", os.path.join(R2, "notes", "history.md"))
want("a Write to the configured log", hook({"tool_name": "Write", "tool_input": {"file_path": L2, "content": "x"}, "cwd": R2}), 2, "append-only")
want("the default path is not the log when log: names another", hook({"tool_name": "Write", "tool_input": {"file_path": put("x\n", os.path.join(R2, "docs", "timeline", "build-log.md")), "content": "x"}, "cwd": R2}), 0)
R3 = repo("r3", "log:          <path to your log>\n")
want("a placeholder log: keeps the default", hook({"tool_name": "Write", "tool_input": {"file_path": put("x\n", os.path.join(R3, "docs", "timeline", "build-log.md")), "content": "x"}, "cwd": R3}), 2)
# W2: haiku writes no facts
def transcript(model):
    p = tempfile.mktemp(dir=root, suffix=".jsonl")
    open(p, "w").write(json.dumps({"type": "assistant", "message": {"model": model, "content": []}}) + "\n")
    return p
BOARD = put("# board\n", os.path.join(R, "docs", "orchestration", "AGENT_BOARD.md"))
STATUS = put("# status\n", os.path.join(R, "docs", "AI_CONTEXT.md"))
NOTE = put("# x\n", os.path.join(R, "docs", "notes.md"))
hk = transcript("claude-haiku-5-5"); so = transcript("claude-sonnet-5-5")
want("a haiku session writes the board", write(BOARD, transcript_path=hk), 2, "haiku")
want("a haiku session edits the status doc", hook({"tool_name": "Edit", "tool_input": {"file_path": STATUS, "old_string": "# status\n", "new_string": "# status\nx\n"}, "cwd": R, "transcript_path": hk}), 2, "haiku")
want("a haiku session appends to the log", hook({"tool_name": "Edit", "tool_input": {"file_path": LOG, "old_string": "- SHA abc.\n", "new_string": "- SHA abc.\nx\n"}, "cwd": R, "transcript_path": hk}), 2, "haiku")
want("a haiku session writes another doc", write(NOTE, transcript_path=hk), 0)
want("a sonnet session writes the board", write(BOARD, transcript_path=so), 0)
want("no transcript: not judged", write(BOARD), 0)
ag = os.path.join(R, ".claude", "agents"); os.makedirs(ag)
open(os.path.join(ag, "scribe.md"), "w").write("---\nname: scribe\nmodel: haiku\n---\nbody\n")
open(os.path.join(ag, "heir.md"), "w").write("---\nname: heir\nmodel: inherit\n---\nbody\n")
want("a haiku subagent by its agent file", write(BOARD, agent_type="scribe", agent_id="a1", transcript_path=so), 2, "subagent")
want("an inherit subagent of a sonnet session", write(BOARD, agent_type="heir", agent_id="a2", transcript_path=so), 0)
want("an inherit subagent of a haiku session", write(BOARD, agent_type="heir", agent_id="a3", transcript_path=hk), 2, "haiku")
own = os.path.join(root, "sess"); os.makedirs(os.path.join(own, "subagents"))
open(os.path.join(own, "subagents", "agent-a4.jsonl"), "w").write(json.dumps({"type": "assistant", "message": {"model": "claude-haiku-5-5"}}) + "\n")
open(own + ".jsonl", "w").write(json.dumps({"type": "assistant", "message": {"model": "claude-opus-5-5"}}) + "\n")
want("a subagent by its own transcript", write(BOARD, agent_id="a4", agent_type="general-purpose", transcript_path=own + ".jsonl"), 2, "haiku")
r = write(BOARD, agent_type="unknown-kind", agent_id="a5", transcript_path=so)
print("ok" if r.returncode == 0 and "not judged" in r.stderr else f"FAIL an unknown subagent model: one note line: {r.returncode} {r.stderr!r}")
want("an agent_type that is a path", write(BOARD, agent_type="../../x", agent_id="a6", transcript_path=so), 0)
# fail open; guards off
for raw in ["not json", "{}", json.dumps({"tool_name": "Write", "tool_input": "x"})]:
    rr = subprocess.run(["python3", "-I", H], input=raw, capture_output=True, text=True, env={"PATH": os.environ["PATH"], "KIT_HOOKS_CHECK_ONLY": "1"}, timeout=30)
    print("ok" if rr.returncode == 0 else f"FAIL fail open on {raw!r}: {rr.returncode}")
want("a crash fails open", hook({"tool_name": "Write", "tool_input": {"file_path": LOG, "content": "x"}, "cwd": R}, env_extra={"WRITE_RULES_GUARD_TEST_CRASH": "1"}), 0)
want("guards off", hook({"tool_name": "Write", "tool_input": {"file_path": LOG, "content": "x"}, "cwd": R}, check_only=False), 0)
PY
)
finish hook-write-rules-guard
