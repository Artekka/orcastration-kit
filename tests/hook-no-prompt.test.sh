#!/usr/bin/env bash
# Tests for hooks/no-prompt.py (a PermissionRequest hook: a permission dialog never reaches the human) and
# scripts/no-prompt-report.sh (counts the refusals by command shape). Run: bash tests/hook-no-prompt.test.sh
set -u
unset TMUX TMUX_PANE
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 || { echo "hook-no-prompt: SKIP (no python3)"; exit 0; }
H="$ROOT/hooks/no-prompt.py"; REPORT="$ROOT/scripts/no-prompt-report.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
req() {  # req <command> [cwd]: the PermissionRequest payload for a Bash call
  python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PermissionRequest","session_id":"s1","cwd":sys.argv[2],"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1" "${2:-$T}"
}
run() {  # run <stdin> [env...]: prints the hook's stdout; sets RC
  local input=$1; shift
  OUT="$(printf '%s' "$input" | env -i PATH="$PATH" HOME="$T/home" KIT_NO_PROMPT_LOG="$T/log" "$@" python3 -I "$H" 2>"$T/err")"; RC=$?
}

# N1. It denies, and only denies: one JSON object, behavior deny, a message, exit 0; nothing that grants.
: > "$T/log"; run "$(req 'rm -rf /tmp/x*')"
eq "N1 exit 0" 0 "$RC"
eq "N1 behavior deny" deny "$(printf '%s' "$OUT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["decision"]["behavior"])')"
eq "N1 the event name is PermissionRequest" PermissionRequest "$(printf '%s' "$OUT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["hookEventName"])')"
has "N1 the message says REFUSED by no-prompt" "REFUSED by no-prompt" "$OUT"
has "N1 and Nothing was granted" "Nothing was granted" "$OUT"
case "$OUT" in *'"allow"'*|*'updatedPermissions'*|*'updatedInput'*) bad "N1 the answer carries a grant" ;; *) ok ;; esac
grep -q '"allow"\|updatedPermissions\|"ask"' "$H" && bad "N1 the source mentions allow, ask or updatedPermissions" || ok
# N1b. The last sentence: stop the step, finish the rest, send the seat the exact command; the seat brings it to the human (one-off).
has "N1b one-off sentence" "send the seat the exact command" "$OUT"
has "N1b one-off sentence: one-off" "one-off" "$OUT"

# N1c. No fixed machine advice in the message: the acct2 folder spelling belongs to a project's no_prompt_note, not to every adopter.
case "$OUT" in *"claude-acct2"*) bad "N1c the default message names a fixed account folder" ;; *) ok ;; esac

# N7. A question and a plan approval raise a PermissionRequest but are not permissions: no answer, no log line (the seat's
#     `questions: AskUserQuestion` mode and plan approval need them). Every other tool is still refused.
: > "$T/log"
for dlg in AskUserQuestion ExitPlanMode; do
  run "$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PermissionRequest","session_id":"s1","cwd":sys.argv[2],"tool_name":sys.argv[1],"tool_input":{}}))' "$dlg" "$T")"
  [ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "N7 $dlg was answered: rc=$RC out=[$OUT]"
done
eq "N7 no log line for either" 0 "$(wc -l < "$T/log" | tr -d ' ')"
for tl in Bash Edit Write Read WebFetch mcp__x__y; do
  run "$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"PermissionRequest","session_id":"s1","cwd":sys.argv[2],"tool_name":sys.argv[1],"tool_input":{"command":"x"}}))' "$tl" "$T")"
  has "N7 $tl is still refused" '"deny"' "$OUT"
done

# N2. It fails open: input it cannot read, another event, an unusual shape = no output, exit 0, no log line.
: > "$T/log"
for bad_in in '' 'not json' '[]' '"str"' '{}' '{"hook_event_name":"PreToolUse","tool_name":"Bash"}' '{"hook_event_name":42}' '{"tool_name":"Bash"}'; do
  run "$bad_in"
  [ "$RC" = 0 ] && [ -z "$OUT" ] && ok || bad "N2 [$bad_in]: rc=$RC out=[$OUT]"
done
eq "N2 no log line for any of them" 0 "$(wc -l < "$T/log" | tr -d ' ')"

# N3. One log line per refusal: tool, what, session, cwd, time. An unwritable log never turns a refusal into a prompt.
: > "$T/log"; run "$(req 'echo one')" >/dev/null; run "$(req 'echo two')" >/dev/null
eq "N3 two refusals, two lines" 2 "$(wc -l < "$T/log" | tr -d ' ')"
eq "N3 each line is JSON with the command" "echo one|echo two" "$(python3 -c 'import json,sys; print("|".join(json.loads(l)["what"] for l in open(sys.argv[1])))' "$T/log")"
eq "N3 and the tool and the session" "Bash s1" "$(python3 -c 'import json,sys; d=json.loads(open(sys.argv[1]).readline()); print(d["tool"], d["session"])' "$T/log")"
run "$(req 'echo three')" KIT_NO_PROMPT_LOG="$T/no/such/dir/that/cannot/be/made/../x"
mkdir -p "$T/ro" && touch "$T/ro/file"
run "$(req 'echo four')" KIT_NO_PROMPT_LOG="$T/ro/file/log"
has "N3 an unwritable log still denies" '"deny"' "$OUT"
run '{"hook_event_name":"PermissionRequest","session_id":"s2","cwd":"","tool_name":"Edit","tool_input":{"file_path":"/etc/hosts"}}'
has "N3 a file tool is logged by its path" "/etc/hosts" "$(tail -n 1 "$T/log")"

# N4. Per project: the scratch folder is the project's `evidence dir:` line; a team note is appended; a worktree reads the main checkout.
mkproj() {  # mkproj <dir> <ORCHESTRATION.md text>
  mkdir -p "$1/docs/orchestration"; git -C "$1" init -q 2>/dev/null
  printf '%s\n' "$2" > "$1/docs/orchestration/ORCHESTRATION.md"
}
mkproj "$T/p1" 'evidence dir:   ~/projects/Agent Scratchpad/<YYYY>/<Month>/<row>/   (probe scripts)
team:
  seat:             Orca
  no_prompt_note:   Never write under ~/other.   # a comment'
: > "$T/log"; run "$(req 'x' "$T/p1")"
has "N4 the project's scratch folder is in rule 5" '`~/projects/Agent Scratchpad` is not for you' "$OUT"
has "N4 the team note is appended" "Never write under ~/other." "$OUT"
case "$OUT" in *"a comment"*) bad "N4 the trailing comment leaked into the note" ;; *) ok ;; esac
case "$OUT" in *"~/.orcastration-kit/scratch"*) bad "N4 the default scratch named for a project that has its own" ;; *) ok ;; esac
git -C "$T/p1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m i 2>/dev/null
git -C "$T/p1" worktree add -q "$T/p1wt" -b b1 2>/dev/null
run "$(req 'x' "$T/p1wt")"
has "N4 a linked worktree reads the main checkout's file" 'Agent Scratchpad` is not for you' "$OUT"
run "$(req 'x' "$T/nowhere")"
has "N4 no project: the default scratch" '`~/.orcastration-kit/scratch` is not for you' "$OUT"
mkdir -p "$T/plain"; run "$(req 'x' "$T/plain")"
has "N4 a folder that is no repo: the default scratch" '`~/.orcastration-kit/scratch`' "$OUT"
mkproj "$T/p2" 'team:
  seat: Orca'
run "$(req 'x' "$T/p2")"
has "N4 a team block with no evidence dir line: the default scratch" '`~/.orcastration-kit/scratch`' "$OUT"

# N5. `no_prompt: off` in the team block switches it off for that project: no output, no log line. Other values keep it on.
mkproj "$T/p3" 'team:
  seat: Orca
  no_prompt: off'
: > "$T/log"; run "$(req 'x' "$T/p3")"
[ -z "$OUT" ] && ok || bad "N5 off: still answered"; eq "N5 off: no log line" 0 "$(wc -l < "$T/log" | tr -d ' ')"
mkproj "$T/p4" 'team:
  seat: Orca
  no_prompt: on'
run "$(req 'x' "$T/p4")"; has "N5 on: denies" '"deny"' "$OUT"
mkproj "$T/p5" 'team:
  seat: Orca
no_prompt: off'
run "$(req 'x' "$T/p5")"; has "N5 a key outside the team block does not count" '"deny"' "$OUT"

# N6. hooks.json wires it on PermissionRequest, with the python3 check and `|| true` (a broken hook never blocks).
while IFS= read -r line; do if [ "$line" = ok ]; then ok; else bad "N6 $line"; fi; done < <(python3 -I - "$ROOT/hooks/hooks.json" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
ev = h.get("PermissionRequest")
print("ok" if ev else "no PermissionRequest entry")
cmds = [x["command"] for e in (ev or []) for x in e["hooks"]]
print("ok" if any("hooks/no-prompt.py" in c for c in cmds) else "no-prompt.py is not wired")
print("ok" if all("command -v python3" in c and "|| true" in c for c in cmds) else "the command lacks the python3 check or || true")
PY
)

# R1. The report: counts by shape, one refusal per (session, time, command), --since, --top, a missing log.
cat > "$T/rep.log" <<'LOG'
{"t": "2026-12-23 10:00:00", "session": "a", "cwd": "/p", "tool": "Bash", "what": "cat <<EOF > f\nx\nEOF"}
{"t": "2026-12-23 10:00:00", "session": "a", "cwd": "/p", "tool": "Bash", "what": "cat <<EOF > f\nx\nEOF"}
{"t": "2026-12-23 10:01:00", "session": "a", "cwd": "/p", "tool": "Bash", "what": "rm -rf /tmp/x*"}
{"t": "2026-12-23 10:02:00", "session": "b", "cwd": "/p", "tool": "Bash", "what": "rm -rf /tmp/x*"}
{"t": "2026-12-23 10:03:00", "session": "b", "cwd": "/p", "tool": "Bash", "what": "sed -n '5,$p' f"}
{"t": "2026-12-23 10:04:00", "session": "b", "cwd": "/p", "tool": "Bash", "what": "git status; git log"}
{"t": "2026-12-23 10:05:00", "session": "b", "cwd": "/p", "tool": "Edit", "what": "/etc/foo/bar/baz.txt"}
not json
{"t": "2026-12-22 09:00:00", "session": "c", "cwd": "/p", "tool": "Bash", "what": "ls"}
{"t": "2026-12-23 10:10:00", "session": "d", "cwd": "/p", "tool": "Bash", "what": "ls /x"}
{"t": "2026-12-23 10:10:01", "session": "d", "cwd": "/p", "tool": "Bash", "what": "ls /x"}
{"t": "2026-12-23 10:10:06", "session": "d", "cwd": "/p", "tool": "Bash", "what": "ls /x"}
{"t": "2026-12-23 10:11:00", "session": "e", "cwd": "/p", "tool": "Bash", "what": "ls /a"}
{"t": "2026-12-23 10:11:00", "session": "e", "cwd": "/p", "tool": "Bash", "what": "ls /b"}
LOG
rep="$(bash "$REPORT" --log "$T/rep.log" 2>&1)"
has "R1 the total counts a doubled line once, and a pair that straddles a second once (10:10:00 and :01), a repeat 6 s later twice, and two different commands in one second twice" "no-prompt refusals: 11" "$rep"
has "R1 a heredoc with a redirect" "Bash:cat+heredoc+redirect" "$rep"
has "R1 an rm with a glob counted twice (two sessions)" "    2  Bash:rm+rm-glob" "$rep"
has "R1 the sed form" "Bash:sed+sed-N-p" "$rep"
has "R1 a chain" "Bash:git+chain" "$rep"
has "R1 a file tool by its first two folders" "Edit:/etc/foo" "$rep"
has "R1 one example per shape" "e.g. rm -rf /tmp/x*" "$rep"
since="$(bash "$REPORT" --log "$T/rep.log" --since '2026-12-23 00:00:00' 2>&1)"
has "R1 --since drops the older line" "no-prompt refusals: 10" "$since"
topn="$(bash "$REPORT" --log "$T/rep.log" --top 1 2>&1 | wc -l | tr -d ' ')"
eq "R1 --top 1: the total and one shape" 2 "$topn"
miss="$(bash "$REPORT" --log "$T/none.log" 2>&1)"; mrc=$?
eq "R1 a missing log is not an error" 0 "$mrc"; has "R1 and says so" "no log at" "$miss"
bash "$REPORT" --bogus >/dev/null 2>&1; eq "R1 an unknown flag is exit 64" 64 "$?"
bash "$REPORT" --top x >/dev/null 2>&1; eq "R1 a bad --top is exit 64" 64 "$?"

finish hook-no-prompt
