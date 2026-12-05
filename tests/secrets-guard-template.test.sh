#!/usr/bin/env bash
# The shipped templates/ORCHESTRATION.md must leave the secrets guard OFF: every new project copies it, and an
# uncommented example entry would switch the guard on with junk paths. Runs the template itself through the guard
# (a repo with the opt-in marker, no seam) and expects every call to pass. Run: bash tests/secrets-guard-template.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; HOOK="$ROOT/hooks/secrets-guard.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
P="$TMP/proj"; mkdir -p "$P/docs/orchestration" "$P/src" "$TMP/home"
git -C "$P" init -q . && git -C "$P" -c user.email=t@example.test -c user.name=t commit -q --allow-empty -m init
cp "$ROOT/templates/ORCHESTRATION.md" "$P/docs/orchestration/ORCHESTRATION.md"; : > "$P/docs/orchestration/.kit-hooks"
echo x > "$P/src/a.ts"; echo y > "$P/cert.pem"
call() {  # <tool> <json tool_input> -> deny | allow, from the real lookup (no SECRETS_GUARD_CONF seam)
  local out
  out="$(printf '{"session_id":"t","hook_event_name":"PreToolUse","cwd":"%s","tool_name":"%s","tool_input":%s}' "$P" "$1" "$2" | env -u SECRETS_GUARD_CONF SECRETS_GUARD_HOME="$TMP/home" bash "$HOOK")"
  case "$out" in *'"permissionDecision":"deny"'*) echo deny ;; *) echo allow ;; esac
}
want() { local got; got="$(call "$2" "$3")"; if [ "$got" = "$1" ]; then ok; else bad "want $1 got $got: $2 $3"; fi; }
want allow Read '{"file_path":"'"$P"'/src/a.ts"}'
want allow Read '{"file_path":"'"$P"'/cert.pem"}'
want allow Read '{"file_path":"src/a.ts"}'
want allow Read '{"file_path":"'"$TMP"'/home/.config/app/secrets/k"}'
want allow Grep '{"pattern":"KEY","path":"'"$P"'"}'
want allow Grep '{"pattern":"KEY","path":"'"$TMP"'/home"}'
want allow Bash '{"command":"cat src/a.ts"}'
want allow Bash '{"command":"cat cert.pem"}'
want allow Bash '{"command":"ls ~/.config/app"}'
want allow Bash '{"command":"cat e.g. ~/.config/app/secrets/k"}'
# no working directory in the call: a relative path the hook cannot place is refused only while a list is in force
out="$(cd "$P" && printf '{"session_id":"t","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"src/a.ts"}}' | env -u SECRETS_GUARD_CONF -u CLAUDE_PROJECT_DIR SECRETS_GUARD_HOME="$TMP/home" bash "$HOOK")"
case "$out" in *deny*) bad "a relative Read with no cwd was refused: the template switched the guard on: $out" ;; *) ok ;; esac
# the template documents the block: its never_read lines are all comments (no entry survives), and it still shows the shape
if awk '/^never_read:/{on=1;next} on&&/^[[:space:]]*-[[:space:]]/{found=1} on&&/^```/{on=0} END{exit found?0:1}' "$ROOT/templates/ORCHESTRATION.md"; then bad "the template holds an uncommented never_read entry"; else ok; fi
grep -q '^# never_read:' "$ROOT/templates/ORCHESTRATION.md" && ok || bad "the template lost its never_read: shape"
echo "secrets-guard-template: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
