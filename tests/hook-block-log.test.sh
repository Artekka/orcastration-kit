#!/usr/bin/env bash
# Tests for the shared hook block log (hooks/lib/blocklog.py and hooks/lib/blocklog.sh): every blocking kit hook appends ONE line when
# it blocks a live call (a call that carries a session_id), so anyone can count which rules are hit, how often and by whom with grep.
# Line (TAB separated): time, hook, kind (exit2 | block | deny), session id, cwd, the first line of the reason (300 chars max).
# Log: $KIT_HOOK_BLOCK_LOG, else ~/.orcastration-kit/hook-blocks.log when that folder exists (the hook never makes it).
# The logger never changes a verdict. Run: bash tests/hook-block-log.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || { echo "hook-block-log: SKIP (no python3 or git)"; exit 0; }
TMP="$(mktemp -d)"; trap 'chmod -R u+rw "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
LOG="$TMP/blocks.log"
live() {  # live <tool> <field> <value> [cwd] -> the PreToolUse JSON with a session_id
  python3 -c 'import json,sys; d={"session_id":"sess-1","tool_name":sys.argv[1],"tool_input":{sys.argv[2]:sys.argv[3]}}
if len(sys.argv)>4: d["cwd"]=sys.argv[4]
print(json.dumps(d))' "$@"
}
lines() { [ -f "$1" ] && grep -c . "$1" || echo 0; }

# 1. a python hook: a refusal of a live call writes one line; the verdict and stderr are unchanged
P="$ROOT/hooks/pkill-full-guard.py"
out="$(feed "$P" "$(live Bash command 'pkill -f testrunner')" KIT_HOOK_BLOCK_LOG="$LOG")"
has "pkill refusal still exits 2" "rc=2" "$out"; has "pkill refusal text unchanged" "pkill-full-guard: REFUSED" "$out"
eq "one line for one block" "1" "$(lines "$LOG")"
line="$(head -n1 "$LOG" 2>/dev/null)"
IFS=$'\t' read -r t hook kind sess cwd reason <<<"$line"
case "$t" in 20[0-9][0-9]-*T*) ok ;; *) bad "time field: [$t]" ;; esac
eq "hook field" "pkill-full-guard" "${hook:-}"; eq "kind field" "exit2" "${kind:-}"; eq "session field" "sess-1" "${sess:-}"
has "reason field" "pkill-full-guard: REFUSED" "${reason:-}"
[ -n "${cwd:-}" ] && ok || bad "cwd field empty"
# 2. no session_id (a test or a hand run), or an allowed command: nothing is written
out="$(feed "$P" "$(mkjson Bash command 'pkill -f testrunner')" KIT_HOOK_BLOCK_LOG="$LOG")"; has "no session: still refused" "rc=2" "$out"
eq "no session: no line" "1" "$(lines "$LOG")"
out="$(feed "$P" "$(live Bash command 'pkill -x testrunner')" KIT_HOOK_BLOCK_LOG="$LOG")"; eq "allowed: exit 0" "rc=0 " "$out"
eq "allowed: no line" "1" "$(lines "$LOG")"
# 3. a log that cannot be written changes nothing
mkdir -p "$TMP/ro"; chmod 555 "$TMP/ro"
out="$(feed "$P" "$(live Bash command 'pkill -f testrunner')" KIT_HOOK_BLOCK_LOG="$TMP/ro/sub/blocks.log")"
has "unwritable log: still refused" "rc=2" "$out"; case "$out" in *Traceback*|*Error*) bad "unwritable log printed an error: $out" ;; *) ok ;; esac
# 4. the default path: ~/.orcastration-kit/hook-blocks.log when the folder exists; never made by the hook
H1="$TMP/h1"; mkdir -p "$H1/.orcastration-kit"
feed "$P" "$(live Bash command 'pkill -f x')" HOME="$H1" >/dev/null
eq "default path when the kit home exists" "1" "$(lines "$H1/.orcastration-kit/hook-blocks.log")"
H2="$TMP/h2"; mkdir -p "$H2"
feed "$P" "$(live Bash command 'pkill -f x')" HOME="$H2" >/dev/null
[ -e "$H2/.orcastration-kit" ] && bad "the hook made the kit home" || ok
# 5. a long, multi-line reason is cut to its first line and 300 characters; a TAB in it is a space
python3 -I - "$ROOT/hooks/lib/blocklog.py" "$TMP/direct.log" <<'PY' && ok || bad "direct log_block call"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("blocklog", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
import os; os.environ["KIT_HOOK_BLOCK_LOG"] = sys.argv[2]
m.log_block("x-guard", "\n  first\tline " + "y" * 400 + "\nsecond", "deny", "s")
f = open(sys.argv[2]).read().rstrip("\n").split("\t")
assert len(f) == 6 and f[1] == "x-guard" and f[2] == "deny" and f[5].startswith("first line ") and len(f[5]) == 300 and "second" not in f[5], f
PY
# 6. a Stop hook block ({"decision":"block"}) is logged as kind block
SL="$TMP/stop.log"
python3 -I - "$ROOT/hooks/lib/blocklog.py" "$SL" <<'PY' && ok || bad "a Stop block JSON is logged as block"
import importlib.util, io, json, os, sys
spec = importlib.util.spec_from_file_location("blocklog", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
os.environ["KIT_HOOK_BLOCK_LOG"] = sys.argv[2]
sys.stdin = io.StringIO(json.dumps({"session_id": "s2"}))
real = sys.stdout; sys.stdout = io.StringIO()
def main():
    print(json.dumps({"decision": "block", "reason": "state the time only after a date run"}))
    return 0
rc = m.run(main, "clock-time-guard"); sys.stdout = real
f = open(sys.argv[2]).read().split("\t")
assert rc == 0 and f[1] == "clock-time-guard" and f[2] == "block" and f[3] == "s2" and "date run" in f[5], (rc, f)
PY
# 7. a bash hook: git-guard's deny of a live call writes one line of kind deny
R="$TMP/repo"; mkdir -p "$R/docs/orchestration"; git -C "$R" init -q
printf 'team:\n  git_guard:        on\n' > "$R/docs/orchestration/ORCHESTRATION.md"; touch "$R/docs/orchestration/.kit-hooks"
GL="$TMP/git.log"
out="$(printf '{"session_id":"sess-9","cwd":"%s","tool_name":"Bash","tool_input":{"command":"git stash"}}' "$R" | CLAUDE_PROJECT_DIR=/nonexistent KIT_HOOK_BLOCK_LOG="$GL" bash "$ROOT/hooks/git-guard.sh")"
has "git-guard still denies" '"permissionDecision":"deny"' "$out"
line="$(head -n1 "$GL" 2>/dev/null)"; IFS=$'\t' read -r t hook kind sess cwd reason <<<"$line"
eq "git-guard hook field" "git-guard" "${hook:-}"; eq "git-guard kind" "deny" "${kind:-}"; eq "git-guard session" "sess-9" "${sess:-}"
has "git-guard reason" "git stash is blocked" "${reason:-}"
# 8. every blocking hook is wired to the log (python: run(); bash: kit_block_log before its deny line)
for h in clock-time-guard conflict-marker-guard discard-guard pkill-full-guard prettier-dir-guard recycle-after-write-guard sendmessage-sha-guard bash-rules-guard ask-seat-only write-rules-guard rule-needs-check-guard; do
  grep -q 'load_lib("blocklog")' "$ROOT/hooks/$h.py" && ok || bad "$h.py does not run through blocklog"
done
for h in git-guard worktree-guard secrets-guard; do
  grep -q 'kit_block_log ' "$ROOT/hooks/$h.sh" && ok || bad "$h.sh does not call kit_block_log"
done
finish hook-block-log
