#!/usr/bin/env bash
# Tests for hooks/ctx-guard.py: opt-in gating, marks per window, rate limit, reset after /clear, robustness,
# and its registration in hooks/hooks.json. Run: bash tests/ctx-guard.test.sh   (needs bash, git, python3)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; G="$ROOT/hooks/ctx-guard.py"
command -v python3 >/dev/null 2>&1 || { echo "ctx-guard: skipped (no python3)"; exit 0; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export KIT_STATE_DIR="$TMP/state"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
empty() { [ -z "$2" ] && ok || bad "$1: want no output, got: $2"; }

REPO="$TMP/repo"; git init -q -b main "$REPO"; mkdir -p "$REPO/docs/orchestration"
conf() { printf 'team:\n  seat: Orca\n%s\n' "$1" > "$REPO/docs/orchestration/ORCHESTRATION.md"; }
marker() { : > "$REPO/docs/orchestration/.kit-hooks"; }
# A transcript whose last assistant turn used <fill> tokens on <model>. Earlier lines (a user line, a smaller
# assistant turn) make sure the LAST usage block is the one read.
tx() {  # <file> <fill> [model]
  local m="${3:-claude-opus-x}"
  {
    echo '{"type":"user","message":{"content":"hi"}}'
    echo "{\"type\":\"assistant\",\"message\":{\"model\":\"$m\",\"usage\":{\"input_tokens\":5,\"cache_read_input_tokens\":10,\"cache_creation_input_tokens\":0}}}"
    echo "{\"type\":\"assistant\",\"message\":{\"model\":\"$m\",\"usage\":{\"input_tokens\":1000,\"cache_read_input_tokens\":$(( $2 - 1500 )),\"cache_creation_input_tokens\":500}}}"
  } > "$1"
}
run() {  # <transcript> <session id> [event] → hook stdout
  printf '{"transcript_path":"%s","session_id":"%s","hook_event_name":"%s","cwd":"%s"}' "$1" "$2" "${3:-PostToolUse}" "$REPO" \
    | python3 "$G"
}
T="$TMP/t.jsonl"

# --- opt-in gating
tx "$T" 380000
empty "no marker, no config: silent" "$(run "$T" g1)"
conf "  ctx_guard: on"; empty "config on but no .kit-hooks marker: silent" "$(run "$T" g2)"
marker; conf "  ctx_guard: off"; empty "marker + ctx_guard: off: silent" "$(run "$T" g3)"
conf "  git_guard: on"; empty "marker, key absent: silent (default off)" "$(run "$T" g4)"
# each gating check has its own session id: a shared one would let the rate limit silence a check
conf "  ctx_guard: on"; out="$(run "$T" g5)"
has "on + 380K (1M): report line" "crossed the 350K self-report mark" "$out"
has "output is a hook JSON with additionalContext" '"additionalContext"' "$out"
has "hookEventName echoes the event" '"hookEventName": "PostToolUse"' "$out"
# from a worktree: the marker and config are read from the MAIN checkout
git -C "$REPO" commit -q --allow-empty -m init; git -C "$REPO" worktree add -q "$TMP/wt" -b wt
out="$(printf '{"transcript_path":"%s","session_id":"wt1","hook_event_name":"PostToolUse","cwd":"%s"}' "$T" "$TMP/wt" | python3 "$G")"
has "a worktree session reads the main checkout's config" "self-report mark" "$out"

# --- marks on a 1M window
tx "$T" 299000; empty "1M: 299K is below the warn mark" "$(run "$T" m1)"
tx "$T" 310000; has "1M: 310K warns" "approaching the 350K self-report mark" "$(run "$T" m2)"
tx "$T" 405000; has "1M: 405K is past the handover mark" "PAST the 400K handover mark" "$(run "$T" m3)"

# --- marks on a 200K window: Haiku 4.5 or older in the transcript, or context_window: 200k in the config
tx "$T" 125000 claude-haiku-4-5-20251001; has "haiku: 125K crossed the 120K report mark" "crossed the 120K self-report mark" "$(run "$T" h1)"
tx "$T" 155000 claude-haiku-4-5-20251001; has "haiku: 155K past the 150K handover" "PAST the 150K handover mark" "$(run "$T" h2)"
tx "$T" 99000 claude-haiku-4-5-20251001; empty "haiku: 99K below the 100K warn" "$(run "$T" h3)"
tx "$T" 155000 claude-haiku-5-5; empty "haiku 5.5 has a 1M window: 155K is silent" "$(run "$T" h6)"
tx "$T" 355000 claude-haiku-5-5; has "haiku 5.5: 355K crossed the 350K report mark" "crossed the 350K self-report mark" "$(run "$T" h7)"
tx "$T" 125000; empty "opus at 125K on the default 1M window: silent" "$(run "$T" h4)"
conf "  ctx_guard: on
  context_window: 200k"
has "context_window: 200k makes opus at 125K report" "crossed the 120K self-report mark" "$(run "$T" h5)"
conf "  ctx_guard: on"

# --- rate limit: once per STEP (15K on 1M) of growth, a newly crossed mark always speaks, prompts always speak
tx "$T" 310000; has "rate: first call speaks" "CONTEXT GUARD" "$(run "$T" r1)"
tx "$T" 315000; empty "rate: +5K says nothing" "$(run "$T" r1)"
tx "$T" 326000; has "rate: +16K speaks again" "CONTEXT GUARD" "$(run "$T" r1)"
tx "$T" 340000; empty "rate: +14K says nothing" "$(run "$T" r1)"
tx "$T" 351000; has "rate: crossing 350K speaks even within one step (+11K)" "self-report mark" "$(run "$T" r1)"
tx "$T" 352000; has "rate: a prompt always speaks" "CONTEXT GUARD" "$(run "$T" r1 UserPromptSubmit)"
has "rate: the prompt event is echoed" '"hookEventName": "UserPromptSubmit"' "$(run "$T" r1 UserPromptSubmit)"
# --- after /clear the fill drops: the state resets, and the next climb speaks at the warn mark again
tx "$T" 50000; empty "clear: 50K silent" "$(run "$T" r1)"
tx "$T" 305000; has "clear: the next climb past warn speaks" "approaching" "$(run "$T" r1)"

# --- per-project marks: `context_marks: <report>/<handover>` in the team block moves the 1M marks (warn = report - 50K)
conf "  ctx_guard: on
  context_marks: 500k/600k"
tx "$T" 380000; empty "context_marks 500k/600k: 380K is below the warn mark (450K), so the 350K default no longer speaks" "$(run "$T" p1)"
tx "$T" 449000; empty "context_marks: 449K is below the warn mark" "$(run "$T" p2)"
tx "$T" 455000; has "context_marks: 455K warns, naming the 500K report mark" "approaching the 500K self-report mark" "$(run "$T" p3)"
tx "$T" 505000; has "context_marks: 505K crossed the 500K report mark" "crossed the 500K self-report mark" "$(run "$T" p4)"
has "context_marks: the report line names the 600K handover" "hand over before 600K" "$(run "$T" p4 UserPromptSubmit)"
tx "$T" 605000; has "context_marks: 605K is past the 600K handover mark" "PAST the 600K handover mark" "$(run "$T" p5)"
conf "  ctx_guard: on
  context_marks: 500K/600K   # report / handover"
tx "$T" 505000; has "context_marks: upper-case K and a trailing comment parse" "crossed the 500K self-report mark" "$(run "$T" p6)"
conf "  ctx_guard: on
  context_marks: 500000/600000"
tx "$T" 505000; has "context_marks: plain token counts parse" "crossed the 500K self-report mark" "$(run "$T" p7)"
# the 200K window is untouched by the key
conf "  ctx_guard: on
  context_window: 200k
  context_marks: 500k/600k"
tx "$T" 125000; has "context_marks does not touch a 200K window" "crossed the 120K self-report mark" "$(run "$T" p8)"
conf "  ctx_guard: on
  context_marks: 500k/600k"
tx "$T" 125000 claude-haiku-4-5-20251001
has "context_marks does not touch a Haiku session (200K marks)" "crossed the 120K self-report mark" "$(run "$T" p9)"
# a bad key = today's marks, one warning line, no crash (a hook crash blocks the session)
for bad_val in "banana" "600k/500k" "500k/500k" "500k/1100k" "500k" "20k/600k" "500/600" "-5k/600k"; do
  conf "  ctx_guard: on
  context_marks: $bad_val"
  tx "$T" 380000; out="$(run "$T" "b-$bad_val" 2>&1)"
  has "context_marks '$bad_val': falls back to the 350K default" "crossed the 350K self-report mark" "$out"
  has "context_marks '$bad_val': names the ignored key" "context_marks" "$out"
done
conf "  ctx_guard: on
  context_marks: banana"
tx "$T" 380000; run "$T" bx >/dev/null 2>&1; [ $? -eq 0 ] && ok || bad "a malformed context_marks must not make the hook exit non-zero"
conf "  ctx_guard: on"

# --- robustness: never an error, never output
empty "garbage stdin: silent" "$(echo 'not json' | python3 "$G" 2>&1)"
empty "missing transcript: silent" "$(run "$TMP/nope.jsonl" x1 2>&1)"
echo '{"type":"assistant","message":{}}' > "$TMP/nousage.jsonl"; empty "no usage: silent" "$(run "$TMP/nousage.jsonl" x2 2>&1)"
printf '{"transcript_path":"%s","session_id":"../../escape","hook_event_name":"PostToolUse","cwd":"%s"}' "$T" "$REPO" | python3 "$G" >/dev/null 2>&1
[ ! -e "$TMP/escape.last" ] && ok || bad "a session id with ../ wrote outside the state dir"
echo 'x' | python3 "$G" >/dev/null 2>&1; [ $? -eq 0 ] && ok || bad "exit code is not 0 on bad input"

# --- registration: both events, through python3 with a no-python fallback, never failing the session
H="$ROOT/hooks/hooks.json"
reg="$(python3 -c '
import json,sys
h=json.load(open(sys.argv[1]))["hooks"]
for ev in ("PostToolUse","UserPromptSubmit"):
    cmds=[x["command"] for e in h.get(ev,[]) for x in e["hooks"]]
    print(ev, any("ctx-guard.py" in c and c.rstrip().endswith("|| true") for c in cmds))
' "$H")"
has "hooks.json: PostToolUse runs ctx-guard" "PostToolUse True" "$reg"
has "hooks.json: UserPromptSubmit runs ctx-guard" "UserPromptSubmit True" "$reg"

echo "ctx-guard: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
