#!/usr/bin/env bash
# sibling-shell.sh — the respawn loop a team terminal runs, so a recycle can happen in the SAME tab
# (orcastration-kit v0.7.0).
#
#   scripts/sibling-shell.sh <Name> [--mode M] --model M [--effort E] [--full-tools] [--print-argv] [prompt]
#       (prompt defaults to /orcastration-kit:orient; --mode is normal|accept-edits|auto)
#
# It runs `claude --name <Name> [mode flags] --model M [--effort E] [--settings F] [--disallowedTools=<list>] <prompt>` as a CHILD,
# not via exec (the deny token: the AskUserQuestion cut of every name but the seat when the safety guards are on, see ask_block,
# joined with the LEAN START cut when the team block says `lean_start: on`, see lib-lean.sh and lean_prepare below).
# LEAN START (0.26.0): a builder or reader starts without the tools it hardly uses and with a shorter skills list; the seat is
# never cut. `--full-tools` (or `full_tools=1` in a hand-off) starts ONE launch with everything back; it is never inherited.
# `--print-argv` prints the claude command line this wrapper would run for ONE launch and exits (scripts/lean-check.sh reads it).
# When the child exits it looks for a hand-off file; if scripts/recycle-sibling.sh left one, it starts
# the next claude from it IN THE SAME TAB. No file = a plain /exit, and the wrapper exits so the tab
# closes as it always did. That is what makes a recycle in-place: recycle-sibling.sh writes the file,
# SIGTERMs only the old claude, and this loop does the launch. The order is kill-then-launch, which is
# safe because a recycle only ever runs after the session replied "retro complete": nothing the old
# context held is still needed.
# start-team.sh and recycle-sibling.sh open every new terminal tab running this wrapper, so a team
# started by the kit recycles in place from its first recycle on. A session started by hand (a bare
# `claude`) is not under a wrapper: its first recycle opens a new tab that runs one.
#
# HAND-OFF FILE  ${SIBLING_STATE_DIR:-~/.orcastration-kit/sessions}/<Name>.next
#   model=opus[1m]        required: the model is always explicit, never inherited
#   effort=high           optional; empty = no --effort flag
#   mode=auto             optional permission mode. recycle-sibling.sh always writes it (its --mode, else the
#                         team block's permission_mode:, else normal), never the old session's mode. Absent
#                         (a hand-written file only) = the wrapper keeps the mode it was started with
#   account_dir=/home/x/.claude-acctN   CLAUDE_CONFIG_DIR for this launch; empty = the default account (unset)
#   prompt_b64=<base64>   the prompt, base64 on ONE line, so spaces, quotes, `;`, `$`, backticks and
#                         newlines survive with no shell parsing of the file at all
# The file is read with a plain line loop and never sourced or eval'd. Unknown keys, a malformed
# model/effort/mode or a missing model are REFUSED (the wrapper exits non-zero) rather than launched.
# The writer moves a finished temp file into place (tmp + mv), so this loop never sees a half file.
#
# CRASH-LOOP GUARD: if claude exits within SIBLING_MIN_RUN_SECS (default 5) twice in a row, the
# wrapper stops even if a hand-off is waiting, and says why. A bad model id or a logged-out account
# makes claude die at once; without this the loop would respin forever.
#
# Why `main` and the one-line `main "$@"; exit $?` at the bottom: bash reads a script a few bytes at
# a time while it runs, and this one lives for days. If the file is rewritten in place meanwhile
# (an editor, a checkout, a plugin update) bash would resume at its old byte offset in the NEW text.
# Parsing the whole loop as one function, and ending on a line that never returns to the file, rules
# that out.
#
# Env (tests set these): SIBLING_STATE_DIR, SIBLING_MIN_RUN_SECS. The child inherits this shell's
# stdin/stdout, which is why it is a foreground child (a `&` job would lose the terminal's stdin).
# Written for bash 3.2+ (macOS /bin/bash).
set -uo pipefail
# The shared model guard (lib-model-tag.sh, beside this script). Missing = refuse: an unchecked model is the incident.
# shellcheck source=lib-model-tag.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-model-tag.sh" || { echo "sibling-shell: lib-model-tag.sh is missing beside this script; refusing to launch an unchecked model" >&2; exit 64; }

# The lean start's rules (lib-lean.sh, beside this script). Missing = no lean start, never a refusal: an older copy of this
# wrapper next to a newer one must still start its sessions.
# shellcheck source=lib-lean.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-lean.sh" 2>/dev/null || LEAN_LIB_MISSING=1

main() {
  local name="" model="" effort="" mode="normal" prompt="/orcastration-kit:orient" have_prompt=0 full=0 print_argv=0
  local state_dir   # kit_home: lib-kit-home.sh, via lib-model-tag.sh; a kit home that cannot be a folder stops the wrapper
  if [ -n "${SIBLING_STATE_DIR:-}" ]; then state_dir="$SIBLING_STATE_DIR"
  else state_dir="$(kit_home)" || return 1; state_dir="$state_dir/sessions"; fi
  local min_run="${SIBLING_MIN_RUN_SECS:-5}"

  while [ $# -gt 0 ]; do
    case "$1" in
      --model) [ $# -ge 2 ] || { echo "sibling-shell: --model needs a model id" >&2; return 64; }; model="$2"; shift 2 ;;
      --effort) [ $# -ge 2 ] || { echo "sibling-shell: --effort needs low|medium|high|xhigh|max" >&2; return 64; }; effort="$2"; shift 2 ;;
      --mode) [ $# -ge 2 ] || { echo "sibling-shell: --mode needs normal|accept-edits|auto" >&2; return 64; }; mode="$2"; shift 2 ;;
      --full-tools) full=1; shift ;;
      --print-argv) print_argv=1; shift ;;
      -*) echo "sibling-shell: unknown flag '$1' (flags: --model M, --effort E, --mode M, --full-tools, --print-argv)" >&2; return 64 ;;
      *)
        if [ -z "$name" ]; then name="$1"
        elif [ "$have_prompt" = 0 ]; then prompt="$1"; have_prompt=1
        else echo "sibling-shell: too many arguments; quote a prompt that has spaces" >&2; return 64
        fi
        shift ;;
    esac
  done
  [ -n "$name" ] || { echo "usage: sibling-shell.sh <Name> [--mode M] --model M [--effort E] [--full-tools] [--print-argv] [prompt]" >&2; return 64; }
  model_tag_check "$model" "${CLAUDE_CONFIG_DIR:-}" || { echo "sibling-shell: $MODEL_TAG_ERR" >&2; return 64; }
  case "$effort" in ''|low|medium|high|xhigh|max) ;; *) echo "sibling-shell: --effort must be one of low|medium|high|xhigh|max; got '$effort'" >&2; return 64 ;; esac
  case "$mode" in normal|accept-edits|auto) ;; *) echo "sibling-shell: --mode must be one of normal|accept-edits|auto; got '$mode'" >&2; return 64 ;; esac

  local next="$state_dir/$name.next"
  # Under tmux, name this window <Name> once, so `tmux list-windows` reads like the board. rename-window also turns
  # automatic-rename off for it (otherwise tmux renames it back to "claude"). Best-effort: a tmux that is gone or a stale
  # pane id never stops the wrapper. SIBLING_TMUX is the tmux binary (a test stand-in).
  if [ -n "${TMUX_PANE:-}" ]; then
    "${SIBLING_TMUX:-tmux}" rename-window -t "$TMUX_PANE" "$name" >/dev/null 2>&1 || true
  fi
  local fast=0 rc start end elapsed claimed
  while :; do
    # EPOCHREALTIME (bash 5) when present, else whole seconds from `date`: $SECONDS only ticks in whole
    # seconds, so an instant exit that straddles a tick would read as a 1 s run. Milliseconds either way.
    start=$(now_ms)
    # The child's argv is exactly `claude --name <Name> [mode flags] --model M [--effort E] [--settings F] [--disallowedTools=<list>] <prompt>`:
    # --name stays FIRST, because pgrep -f "^claude --name <Name>( |$)" finds the child by it.
    # A bad lean key refuses the launch (a quiet fallback would be the typo that cuts nothing); the hand-off was consumed already.
    lean_prepare "$name" "$full" || return $?
    if [ "$print_argv" = 1 ]; then print_claude "$name" "$mode" "$model" "$effort" "$prompt"; return 0; fi
    run_claude "$name" "$mode" "$model" "$effort" "$prompt"
    rc=$?
    end=$(now_ms)
    elapsed=$((end - start))

    # Consume the hand-off: mv is atomic, so a file is claimed by exactly one reader, and the claimed
    # copy is deleted below whatever we then decide. An unconsumed file would relaunch a duplicate.
    claimed="$next.claimed.$$"
    if ! mv -- "$next" "$claimed" 2>/dev/null; then
      return "$rc"                      # no hand-off: a plain exit closes the tab
    fi

    if [ "$elapsed" -lt $((min_run * 1000)) ]; then fast=$((fast + 1)); else fast=0; fi
    if [ "$fast" -ge 2 ]; then
      rm -f -- "$claimed"
      echo "sibling-shell: claude exited within ${min_run}s twice in a row; not relaunching ${name} (a hand-off was waiting). Check the model id and that the account is logged in." >&2
      [ -t 0 ] && read -r -p "Press Enter to close this tab. " _
      return 1
    fi

    local m="" e="" md="" a="" p64="" ft="" have_a=0 line key val bad=""
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      key="${line%%=*}"; val="${line#*=}"
      case "$key" in
        model) m="$val" ;;
        effort) e="$val" ;;
        mode) md="$val" ;;
        account_dir) a="$val"; have_a=1 ;;
        full_tools) ft="$val" ;;
        prompt_b64) p64="$val" ;;
        *) bad="unknown key '$key'" ;;
      esac
    done < "$claimed"
    rm -f -- "$claimed"
    # Shape and family names first (offline), then the CLI check for a full id against the account this launch will use.
    if [ -z "$m" ]; then bad="${bad:-model must be explicit; the hand-off has none}"
    elif ! model_tag_check "$m" "$([ "$have_a" = 1 ] && printf '%s' "$a" || printf '%s' "${CLAUDE_CONFIG_DIR:-}")"; then bad="${bad:-model refused: $MODEL_TAG_ERR}"; fi
    case "$e" in ''|low|medium|high|xhigh|max) ;; *) bad="${bad:-bad effort '$e'}" ;; esac
    case "$md" in ''|normal|accept-edits|auto) ;; *) bad="${bad:-bad mode '$md'}" ;; esac
    case "$ft" in ''|0|1) ;; *) bad="${bad:-bad full_tools '$ft'}" ;; esac
    if [ -n "$bad" ]; then
      echo "sibling-shell: refusing the hand-off for ${name} (${bad}); not launching it." >&2
      return 1
    fi

    model="$m"; effort="$e"
    full="${ft:-0}"   # never inherited: a hand-off with no full_tools line is a lean launch again
    [ -z "$md" ] || mode="$md"
    # `|| true`: a prompt that is not valid base64 becomes an empty one, which falls back to the default
    # orient prompt. `--decode` (not -d) is the spelling both GNU and macOS base64 accept.
    prompt=$(printf '%s' "$p64" | base64 --decode 2>/dev/null || true)
    [ -n "$prompt" ] || prompt="/orcastration-kit:orient"
    # The account is part of the hand-off: empty means the default account, so unset the variable a
    # previous iteration may have exported.
    if [ "$have_a" = 1 ]; then
      if [ -n "$a" ]; then export CLAUDE_CONFIG_DIR="$a"; else unset CLAUDE_CONFIG_DIR; fi
    fi
  done
}

now_ms() {
  local t
  # SIBLING_NO_EPOCHREALTIME is a test switch: it forces the `date` branch (bash 3.2 has no EPOCHREALTIME).
  if [ -z "${SIBLING_NO_EPOCHREALTIME:-}" ] && [ -n "${EPOCHREALTIME:-}" ]; then t=${EPOCHREALTIME/[.,]/}; echo $((t / 1000))
  else echo $(($(date +%s) * 1000)); fi
}

# Only the seat asks the human (the second layer of hooks/ask-seat-only.py: it holds with no hook registered). With the safety
# guards on (docs/orchestration/.kit-hooks + `safety_guards: on` in the MAIN checkout's ORCHESTRATION.md, as hooks/lib/kitgate.py
# reads them) every name but the team block's `seat:` starts without the AskUserQuestion tool. Prints the tool name, or nothing
# (guards off, no seat named, not a git repo).
ask_block() {  # <name>
  local gd main conf seat
  gd="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
  main="$(dirname "$gd")"; conf="$main/docs/orchestration/ORCHESTRATION.md"
  [ -f "$main/docs/orchestration/.kit-hooks" ] && [ -f "$conf" ] || return 0
  grep -Eq '^[[:space:]]*safety_guards:[[:space:]]*(on|enforced|true|yes)([[:space:]]|#|$)' "$conf" || return 0
  seat="$(sed -n 's/^[[:space:]]*seat:[[:space:]]*\([A-Za-z0-9_.-]*\).*/\1/p' "$conf" | head -n1)"
  [ -n "$seat" ] && [ "$1" != "$seat" ] && printf '%s' "AskUserQuestion"
  return 0
}

# The extra argv words of one launch: LEAN_EXTRA is `--settings <file>` (lean start) and CUT_TOKEN is the ONE
# `--disallowedTools=<list>` word (lean list + the guards' AskUserQuestion, no duplicate). ONE `=` token: the flag is variadic and
# would eat the prompt otherwise. Returns non-zero (reason on stderr) when a lean key is bad: nothing launches.
CUT_TOKEN=""; CUT_SETTINGS=""
lean_prepare() {  # <name> <full 0|1>
  local ask list="" rt
  CUT_TOKEN=""; CUT_SETTINGS=""
  ask="$(ask_block "$1")"
  if [ -z "${LEAN_LIB_MISSING:-}" ]; then
    lean_decide "$1" "$2" "$PWD" || return $?
    if [ "$LEAN_ACTIVE" = 1 ]; then
      list="$LEAN_LIST"
      if [ -n "${KIT_RUNTIME_DIR:-}" ]; then rt="$KIT_RUNTIME_DIR"; else rt="$(kit_home)/runtime" || return 1; fi
      CUT_SETTINGS="$(lean_write_settings "$rt/lean" "$1" "$LEAN_BUDGET")" || { echo "sibling-shell: cannot write the lean settings file under $rt/lean" >&2; return 1; }
    fi
  fi
  list="$(lean_merge_deny "$list" "$ask")"
  [ -z "$list" ] || CUT_TOKEN="--disallowedTools=$list"
  return 0
}

# The one place claude's argv is built. The mode flags mirror lib-launch.sh's launch_mode_flags (a test
# compares the two, so they cannot drift). The caller ran lean_prepare first.
build_claude_argv() {  # <name> <mode> <model> <effort> <prompt> -> ARGV
  ARGV=(claude --name "$1")
  case "$2" in
    accept-edits) ARGV+=(--permission-mode acceptEdits) ;;
    auto) ARGV+=(--permission-mode auto) ;;
  esac
  ARGV+=(--model "$3")
  [ -z "$4" ] || ARGV+=(--effort "$4")
  [ -z "$CUT_SETTINGS" ] || ARGV+=(--settings "$CUT_SETTINGS")
  [ -z "$CUT_TOKEN" ] || ARGV+=("$CUT_TOKEN")
  ARGV+=("$5")
}
run_claude() {  # <name> <mode> <model> <effort> <prompt>
  local ARGV; build_claude_argv "$@"
  "${ARGV[@]}"
}
print_claude() {  # the command line run_claude would run, words joined by one space (display only; a prompt is not quoted)
  local ARGV; build_claude_argv "$@"
  echo "${ARGV[*]}"
}

main "$@"; exit $?
