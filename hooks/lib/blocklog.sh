# blocklog.sh (orcastration-kit): the bash hooks' half of the shared hook block log (hooks/lib/blocklog.py holds the rules).
# Source it, then call right before a deny:  kit_block_log <hook> <kind> <reason> "$input"
#   <input> is the hook's stdin JSON; only a call that carries a non-empty session_id is logged (a test's bare JSON writes nothing).
# Log: $KIT_HOOK_BLOCK_LOG, else ~/.orcastration-kit/hook-blocks.log when that folder exists (never made here).
# Line (TAB separated): time, hook, kind, session id, cwd, the first line of the reason (300 characters at most).
# Never changes a verdict: every fault is swallowed, and it always returns 0. Bash 3.2+, no jq, no python.
kit_block_log() {
  local hook=$1 kind=$2 reason=$3 input=${4:-} log session first stamp
  {
    log="${KIT_HOOK_BLOCK_LOG:-}"
    if [ -z "$log" ]; then
      [ -d "${HOME:-}/.orcastration-kit" ] || return 0
      log="$HOME/.orcastration-kit/hook-blocks.log"
    fi
    session="$(printf '%s' "$input" | grep -o '"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n1 | sed 's/.*:[[:space:]]*"//; s/"$//')"
    [ -n "$session" ] || return 0
    first="$(printf '%s\n' "$reason" | awk 'NF { sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, ""); print; exit }' | tr '\t' ' ' | cut -c1-300)"
    stamp="$(date '+%Y-%m-%dT%H:%M:%S%z' | sed 's/\([0-9][0-9]\)$/:\1/')"
    mkdir -p -- "$(dirname -- "$log")" && printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$stamp" "$hook" "$kind" "$session" "$(pwd 2>/dev/null || echo '?')" "$first" >> "$log"
  } 2>/dev/null
  return 0
}
