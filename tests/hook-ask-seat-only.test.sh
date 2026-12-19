#!/usr/bin/env bash
# Tests for hooks/ask-seat-only.py, a PreToolUse hook on AskUserQuestion: only the seat (or an unnamed session the human started
# by hand) may open a question to the human; a named sibling, an unnamed session under sibling-shell.sh and every subagent are
# refused and told to send the question to the seat. Fails CLOSED once the guards are on. Fake /proc trees, fake registry files.
# Run: bash tests/hook-ask-seat-only.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 || { echo "hook-ask-seat-only: SKIP (no python3)"; exit 0; }
H="$ROOT/hooks/ask-seat-only.py"
while IFS= read -r line; do if [ "$line" = ok ]; then ok; else bad "$line"; fi; done < <(python3 -I - "$H" <<'PY'
import json, os, subprocess, sys, tempfile
H = sys.argv[1]
root = tempfile.mkdtemp(prefix="ask-seat-")
n = [0]
def tree(chain, registry=None, reg_raw=None):
    """chain: argv lists from the hook's parent upward; returns (proc root, start pid, config dir)."""
    n[0] += 1
    p = os.path.join(root, f"proc-{n[0]}"); cfg = os.path.join(root, f"cfg-{n[0]}"); os.makedirs(os.path.join(cfg, "sessions"))
    pids = [1000 + k for k in range(len(chain))]
    for k, argv in enumerate(chain):
        d = os.path.join(p, str(pids[k])); os.makedirs(d)
        open(os.path.join(d, "cmdline"), "wb").write(b"\0".join(a.encode() for a in argv) + b"\0")
        parent = pids[k + 1] if k + 1 < len(pids) else 1
        open(os.path.join(d, "stat"), "w").write(f"{pids[k]} (x) S {parent} 0 0\n")
        open(os.path.join(d, "environ"), "wb").write(b"")
        if argv and os.path.basename(argv[0]) == "claude":
            if reg_raw is not None:
                open(os.path.join(cfg, "sessions", f"{pids[k]}.json"), "w").write(reg_raw)
            elif registry is not None:
                open(os.path.join(cfg, "sessions", f"{pids[k]}.json"), "w").write(json.dumps({"name": registry, "sessionId": "s"}))
    return p, pids[0], cfg
def run(chain, payload=None, registry=None, reg_raw=None, raw=None, env_extra=None, check_only=True, cwd=None):
    p, start, cfg = tree(chain, registry, reg_raw)
    payload = {"tool_name": "AskUserQuestion", "tool_input": {"questions": []}, "cwd": cwd or root, **(payload or {})}
    env = {"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", ""), "LAUNCHED_WINDOW_PROC_ROOT": p,
           "LAUNCHED_WINDOW_START_PID": str(start), "LAUNCHED_WINDOW_CONFIG_DIR": cfg}
    if check_only:
        env["KIT_HOOKS_CHECK_ONLY"] = "1"
    env.update(env_extra or {})
    return subprocess.run(["python3", "-I", H], input=raw if raw is not None else json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
def allowed(label, r):
    print("ok" if r.returncode == 0 and r.stderr == "" else f"FAIL allow {label}: rc {r.returncode} {r.stderr.strip()[:200]}")
def refused(label, r, *want):
    lines = [x for x in r.stderr.split("\n") if x]
    good = r.returncode == 2 and len(lines) == 1 and "SendMessage" in r.stderr and all(w in r.stderr for w in want)
    print("ok" if good else f"FAIL refuse {label}: rc {r.returncode} {r.stderr.strip()[:200]}")
SH = ["bash", "/opt/kit/scripts/sibling-shell.sh", "Sib3", "--model", "m"]
allowed("the seat (Orca by default)", run([["claude", "--name", "Orca", "--model", "m"], ["bash"]]))
allowed("the seat under its wrapper", run([["claude", "--name", "Orca"], ["bash", "/x/sibling-shell.sh", "Orca"]]))
allowed("--name=Orca", run([["claude", "--name=Orca"]]))
allowed("an unnamed session started by hand", run([["claude"], ["bash"], ["login"]]))
allowed("a hook a few processes below the session", run([["python3", "x"], ["sh", "-c", "y"], ["claude", "--name", "Orca"]]))
refused("a named sibling", run([["claude", "--name", "Sib3", "--model", "m"], SH]), "Sib3")
refused("a named sibling with no wrapper", run([["claude", "-n", "Tester"]]), "Tester")
refused("an unnamed session under sibling-shell.sh", run([["claude"], SH]), "sibling-shell.sh")
refused("the registry name wins over argv", run([["claude", "--name", "Orca"]], registry="Sib9"), "Sib9")
allowed("a registry name of the seat", run([["claude"], SH], registry="Orca"))
refused("a registry file that does not parse", run([["claude", "--name", "Orca"]], reg_raw="{not json"), "registry")
refused("a subagent of the seat (agent_id)", run([["claude", "--name", "Orca"]], payload={"agent_id": "a1"}), "subagent")
refused("a subagent of the seat (agent_type)", run([["claude", "--name", "Orca"]], payload={"agent_type": "Explore"}), "subagent")
refused("a subagent transcript path", run([["claude", "--name", "Orca"]], payload={"transcript_path": "/x/y/subagents/a.jsonl"}), "subagent")
refused("no claude ancestor", run([["bash"], ["login"]]), "no claude")
refused("input that is not JSON", run([["claude", "--name", "Orca"]], raw="{nope"), "not JSON")
refused("input with no tool", run([["claude", "--name", "Orca"]], raw="{}"), "no tool")
allowed("another tool", run([["claude", "--name", "Sib3"]], payload={"tool_name": "Bash"}))
# the seat's name comes from ASK_GUARD_SEAT, else `seat:` in the team block
refused("ASK_GUARD_SEAT names another seat", run([["claude", "--name", "Orca"]], env_extra={"ASK_GUARD_SEAT": "Boss"}), "Orca")
allowed("ASK_GUARD_SEAT names this session", run([["claude", "--name", "Boss"]], env_extra={"ASK_GUARD_SEAT": "Boss"}))
proj = os.path.join(root, "proj"); os.makedirs(os.path.join(proj, "docs", "orchestration"))
open(os.path.join(proj, "docs", "orchestration", "ORCHESTRATION.md"), "w").write("team:\n  seat:   Captain   # the seat\n")
allowed("the team block's seat:", run([["claude", "--name", "Captain"]], cwd=proj))
refused("Orca when the team block names Captain", run([["claude", "--name", "Orca"]], cwd=proj), "Orca")
# guards off (no test seam, no marker): a no-op, even for a sibling
allowed("guards off", run([["claude", "--name", "Sib3"], SH], check_only=False, cwd=proj))
PY
)
finish hook-ask-seat-only
