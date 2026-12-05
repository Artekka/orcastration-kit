#!/usr/bin/env bash
# Tests for hooks/clock-time-guard.py (a Stop hook for the seat): a reply that states a clock time (14:32, 3:15 pm) is blocked when no `date`
# command ran in the same turn and the time is not in the turn's own input. Transcripts are fake jsonl files and the seat is a fake /proc
# entry for the driver process (the hook's parent). Run: bash tests/hook-clock-time-guard.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 || { echo "hook-clock-time-guard: SKIP (no python3)"; exit 0; }
while IFS= read -r line; do if [ "$line" = ok ]; then ok; else bad "$line"; fi; done < <(python3 -I - "$ROOT/hooks/clock-time-guard.py" <<'PY'
import json, os, subprocess, sys, tempfile
HOOK = sys.argv[1]
root = tempfile.mkdtemp(prefix="clock-guard-")
n = [0]
def proc_as(name):
    n[0] += 1
    p = os.path.join(root, f"proc-{n[0]}")
    d = os.path.join(p, str(os.getpid())); os.makedirs(d)
    open(os.path.join(d, "cmdline"), "wb").write(b"python3\0" if name is None else f"claude\0--name\0{name}\0--model\0m\0".encode())
    open(os.path.join(d, "status"), "w").write("Name:\tx\nPPid:\t1\n")
    return p
user = lambda t: {"type": "user", "message": {"role": "user", "content": t}}
bash = lambda c: {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash", "input": {"command": c}}]}}
result = lambda t: {"type": "user", "message": {"content": [{"type": "tool_result", "content": [{"type": "text", "text": t}]}]}}
meta = lambda t: {"type": "user", "isMeta": True, "message": {"role": "user", "content": [{"type": "text", "text": t}]}}
say = lambda t: {"type": "assistant", "message": {"content": [{"type": "text", "text": t}]}}
SKILL = "Base directory for this skill: /x/skills/orient\n\n# Orient"
PEER = 'Another Claude session sent a message:\n<cross-session-message from="x" from-name="Sib4">READ PASS</cross-session-message>'
def transcript(entries):
    n[0] += 1
    f = os.path.join(root, f"t-{n[0]}.jsonl")
    open(f, "w").write("\n".join(json.dumps(e) for e in entries) + "\n")
    return f
def run(reply, entries, name="Orca", extra=None, env_extra=None, raw=None):
    payload = {"last_assistant_message": reply, "transcript_path": transcript(entries), "stop_hook_active": False, "cwd": root}
    payload.update(extra or {})
    env = {"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", ""), "KIT_HOOKS_CHECK_ONLY": "1", "CLOCK_GUARD_PROC_ROOT": proc_as(name)}
    env.update(env_extra or {})
    r = subprocess.run(["python3", "-I", HOOK], input=raw if raw is not None else json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
    return r
def blocked(label, r, want=None):
    try:
        j = json.loads(r.stdout)
        good = r.returncode == 0 and j["decision"] == "block" and "Run `date`" in j["reason"] and (want is None or all(w in j["reason"] for w in want))
    except Exception:
        good = False
    print("ok" if good else f"FAIL {label}: expected a block, got rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")
def passes(label, r):
    print("ok" if r.returncode == 0 and r.stdout == "" else f"FAIL {label}: expected a pass, got rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")

blocked("memory time", run("The train left at 14:32 and Sib3 reports at 15:05.", [user("status?"), bash("git status")]), ["14:32", "15:05"])
blocked("earlier turn", run("It is 09:15 now.", [user("a"), bash("date"), result("Thu Dec  3 04:00:00 PST 2026"), say("ok"), user("b"), bash("ls")]))
for label, c in [("git log --date", "git log --date=iso -1"), ("update/validate", "bash scripts/update.sh && echo validate"), ("quoted date", 'git commit -m "date the entry"'), ("names with date letters", "./update.sh --now; validate-board")]:
    blocked("not a date run: " + label, run("Merged at 11:42.", [user("go"), bash(c)]))
blocked("isMeta skill after an earlier date", run("It is 09:15 now.", [user("a"), bash("date"), result("x"), say("ok"), user("b"), meta(SKILL), bash("ls")]))
blocked("peer message starts a turn", run("Merged at 14:32.", [user("status?"), bash("date"), result("Thu Dec  3 04:00:00 PST 2026"), say("ok"), meta(PEER), bash("git log -1")]), ["14:32"])
blocked("peer: the earlier prompt's time is not this turn's", run("You asked at 19:15.", [user("Art 19:15: go"), say("ok"), meta(PEER), bash("ls")]))
blocked("any non-skill isMeta starts a turn", run("It is 09:15 now.", [user("a"), bash("date"), meta("a caveat line"), bash("ls")]))
passes("a skill after a peer message keeps the date run", run("It is 09:15 now.", [user("a"), meta(PEER), bash("date"), meta(SKILL), bash("ls")]))
blocked("skill text typed as a prompt is a prompt", run("It is 09:15 now.", [user("a"), bash("date"), say("ok"), user(SKILL), bash("ls")]))
blocked("hours is a time of day", run("The window is set for 14:00 hours.", [user("go")]), ["14:00"])
blocked("hrs", run("Back at 0:30 hrs.", [user("go")]))
blocked("duration beside a time", run("The gate took 11:30 minutes and ended at 14:32.", [user("go")]))
blocked("ratio beside a time", run("The 16:10 ratio page went live at 14:32.", [user("go")]))
blocked("unit later in the sentence", run("It ended at 14:32, after 12 minutes.", [user("go")]), ["14:32"])
blocked("ratio after the time", run("At 14:32 the ratio was fine.", [user("go")]), ["14:32"])
blocked("minus", run("It ended at 14:32 minus a bit.", [user("go")]), ["14:32"])
blocked("seconds form", run("The gate ended 04:48:00 PST.", [user("go")]))
blocked("pm", run("Back at 3:15 pm.", [user("go")]))
for label, c in [("plain date", "date"), ("format", "date '+%H:%M %Z'"), ("env prefix", "TZ=America/Los_Angeles date"), ("substitution", 'echo "now $(date +%H:%M)"'), ("after another command", "git fetch -q origin && date"), ("later line", "git status\ndate -u")]:
    passes("date ran: " + label, run("It is 14:32 now.", [user("time?"), bash(c), result("ok")]))
passes("skill load mid-turn", run("It is 14:32 now.", [user("time?"), bash("date"), result("Thu Dec  3 14:32:00 PST 2026"), meta(SKILL), bash("ls"), result("ok")]))
passes("skill load keeps the prompt's time", run("You asked at 19:15.", [user("Art 19:15: go"), meta(SKILL), bash("ls")]))
for label, reply in [("minutes", "The gate took 11:30 minutes."), ("min", "Wall time 11:30 min, the budget was 12:00 min."), ("seconds", "A stage of 2:05 seconds."), ("sec/secs", "One stage 2:05 sec, the next 2:10 secs."), ("h:m:s minutes", "The run took 1:02:03 minutes."), ("ratio before", "The page uses an aspect ratio of 16:10."), ("ratio after", "A 16:10 ratio and a 21:10 aspect.")]:
    passes("duration or ratio: " + label, run(reply, [user("go")]))
passes("time in a tool result", run("The gate ended at 04:48.", [user("gate?"), bash("tail -1 gate.log"), result("measured 2026-12-03 04:48:00 PST")]))
passes("time in the prompt", run("You asked at 19:15 for the atlas page.", [user("Art 12-02 19:15: combine the pages"), bash("ls")]))
blocked("a different time than the result's", run("The gate ended at 04:49.", [user("gate?"), bash("tail -1 gate.log"), result("measured 2026-12-03 04:48:00 PST")]))
passes("inline code and a code block", run("Fill: `measured 2026-12-03 04:48:00 PST`.\n```\n12:20:33 seat-chain\n```", [user("go")]))
passes("no clock time", run("Ratio 16:9, version v0.429.3, about 12:3x on the board, 10:5 odds, row 1055.", [user("go")]))
for nm in ("Sib3", "Vali", None):
    passes(f"not the seat ({nm})", run("It is 14:32 now.", [user("go")], name=nm))
passes("stop_hook_active", run("It is 14:32 now.", [user("go")], extra={"stop_hook_active": True}))
# the seat's name is configurable: CLOCK_GUARD_SEAT, or `seat:` in the team block, else Orca
passes("a configured seat name: Orca is then not the seat", run("It is 14:32 now.", [user("go")], name="Orca", env_extra={"CLOCK_GUARD_SEAT": "Boss"}))
blocked("a configured seat name: Boss is judged", run("It is 14:32 now.", [user("go")], name="Boss", env_extra={"CLOCK_GUARD_SEAT": "Boss"}))
os.makedirs(os.path.join(root, "docs", "orchestration"))
open(os.path.join(root, "docs", "orchestration", "ORCHESTRATION.md"), "w").write("## Team\n```\nteam:\n  seat:    Skipper   # the seat\n  prefix:  S\n```\n")
blocked("team block seat: Skipper is judged", run("It is 14:32 now.", [user("go")], name="Skipper"))
passes("team block seat: Orca is not the seat", run("It is 14:32 now.", [user("go")], name="Orca"))
# fail open
r = run("x", [], raw="nope", env_extra={"CLOCK_GUARD_SEAT": "Orca"})
print("ok" if r.returncode == 0 and r.stdout == "" and len(r.stderr.strip().splitlines()) == 1 else f"FAIL malformed stdin: {r.returncode} {r.stdout!r} {r.stderr!r}")
r = run("At 14:32.", [], extra={"transcript_path": os.path.join(root, "absent.jsonl")}, env_extra={"CLOCK_GUARD_SEAT": "Orca"})
print("ok" if r.returncode == 0 and r.stdout == "" and r.stderr.startswith("clock-time-guard: ") else f"FAIL unreadable transcript: {r.returncode} {r.stdout!r} {r.stderr!r}")
# the opt-in switch: with the safety guards off (no KIT_HOOKS_CHECK_ONLY, no marker) the hook is a no-op
p = proc_as("Orca")
env = {"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", ""), "CLOCK_GUARD_PROC_ROOT": p}
r = subprocess.run(["python3", "-I", HOOK], input=json.dumps({"last_assistant_message": "It is 14:32 now.", "transcript_path": transcript([user("go")]), "cwd": root}), capture_output=True, text=True, env=env)
print("ok" if r.returncode == 0 and r.stdout == "" else f"FAIL switch off: {r.returncode} {r.stdout!r}")
PY
)
finish hook-clock-time-guard
