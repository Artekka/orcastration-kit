# shellcheck shell=bash
# lib-lean.sh (orcastration-kit 0.26.0): the lean start. Sourced, never run.
#
# A builder or reader starts with about 24,000 tokens it hardly uses (Bloodlines count, 247 sessions): six tools,
# the claude.ai page tools and a long skills list. This file decides, per launch, whether a session starts without
# them, and checks the list. The seat is never cut. Nothing here edits a live .claude/settings*.json: the cut is one
# per-launch `--settings <file>` (an env key) plus ONE `--disallowedTools=<list>` token on claude's argv.
#
# Team block keys (docs/orchestration/ORCHESTRATION.md), all optional:
#   lean_start:        on | off   (default on, LEAN_START_DEFAULT below; `off` keeps a project's start exactly as before)
#   lean_tools:        a comma list that REPLACES the kit's default list (LEAN_TOOLS_DEFAULT); Agent is NOT in the default,
#                      because a session without it cannot run verify-feature (it starts the verifier agent)
#   lean_skill_budget: characters for the skills list in a session's start (default 6000; the CLI's own default is larger)
#
# The `=` form of the deny token is deliberate: --disallowedTools is variadic, so `--disallowedTools A,B <prompt>` would read
# the prompt as one more tool name. A tool name claude does not know is IGNORED without an error, so a typo cuts nothing and
# says nothing; lean_validate_list refuses one (and a tool a builder needs to report or to be stopped).

LEAN_START_DEFAULT=on
LEAN_TOOLS_DEFAULT="ReadNotifications,Workflow,ScheduleWakeup,AskUserQuestion,ReportFindings,mcp__claude-artifacts"
LEAN_BUDGET_DEFAULT=6000
# Every built-in tool name the kit knows (the CLI's names; an MCP tool is checked by its shape below). A new CLI tool a
# project wants to cut: add it here in the same change.
LEAN_KNOWN_TOOLS=" Agent AskUserQuestion Artifact ArtifactCheck ArtifactComments ArtifactData Bash CronCreate CronDelete CronList Edit EndConversation EnterPlanMode EnterWorktree ExitPlanMode ExitWorktree FetchInboxMessage Glob Grep ListAgents McpTaskCheck Monitor NotebookEdit PushNotification Read ReadNotifications RemoteTrigger ReportFindings SavePlugin ScheduleWakeup SendMessage SendToProject SendToProjectContext SendUserFile Skill Task TaskStop ToolSearch WebFetch WebSearch Workflow Write "
# Never cut: what a builder or reader needs to report, to be stopped, to do its work and to run the kit's own skills.
LEAN_PROTECTED_TOOLS=" SendMessage ListAgents Bash Read Edit Write Grep Glob Monitor CronCreate ToolSearch Skill "

# lean_key <conf> <key>: the team block's value for a key, comment and spaces stripped; nothing when absent.
lean_key() {
  [ -f "$1" ] || return 0
  awk -v k="$2" '
    /^team:[[:space:]]*\r?$/ { on=1; next }
    on && /^[^[:space:]#]/ { on=0 }
    on && /^[[:space:]]+[A-Za-z_]+:/ {
      line=$0; sub(/\r$/, "", line); sub(/^[[:space:]]+/, "", line)
      key=line; sub(/:.*/, "", key)
      if (key == k) { v=line; sub(/^[^:]*:[[:space:]]*/, "", v); sub(/[[:space:]]*#.*$/, "", v); sub(/[[:space:]]+$/, "", v); print v; exit }
    }' "$1"
}

# lean_tool_known <name>: a built-in the kit knows, or an MCP server (`mcp__server`, `mcp__server*`) or one of its tools.
lean_tool_known() {
  case "$LEAN_KNOWN_TOOLS" in *" $1 "*) return 0 ;; esac
  printf '%s\n' "$1" | grep -Eq '^mcp__[A-Za-z0-9_-]+\*?$|^mcp__[A-Za-z0-9_-]+__[A-Za-z0-9_-]+$'
}

# lean_validate_list <csv>: 0 when every item is a known tool name and none is protected; else 64 and one line per bad item
# on stderr. Empty items (a trailing or doubled comma) are bad too.
lean_validate_list() {
  local csv="$1" item rc=0
  [ -n "$csv" ] || { echo "lean: the tool list is empty" >&2; return 64; }
  local IFS=','
  # shellcheck disable=SC2086
  set -- $csv
  unset IFS
  [ "${csv%,}" = "$csv" ] && [ "${csv#,}" = "$csv" ] && [ "${csv#*,,}" = "$csv" ] || { echo "lean: the tool list '$csv' has an empty item (a trailing or doubled comma)" >&2; return 64; }
  for item in "$@"; do
    case "$LEAN_PROTECTED_TOOLS" in *" $item "*) echo "lean: '$item' is never cut (a builder needs it to report, to be stopped or to work)" >&2; rc=64; continue ;; esac
    lean_tool_known "$item" || { echo "lean: '$item' is not a tool name the kit knows; claude would ignore it and cut nothing (a new tool: add it to LEAN_KNOWN_TOOLS in scripts/lib-lean.sh; an MCP server is mcp__<server>)" >&2; rc=64; }
  done
  return "$rc"
}

# lean_main_dir <dir>: the main checkout of the repo that holds <dir> (a worktree resolves to its main checkout); the dir
# itself when it is not a git repo.
lean_main_dir() {
  local gd
  gd="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || { printf '%s\n' "$1"; return 0; }
  dirname "$gd"
}

# lean_decide <name> <full 0|1> <dir>
#   Sets LEAN_ACTIVE (0|1), LEAN_WHY (one phrase), LEAN_LIST (csv), LEAN_BUDGET. Returns 0, or 64 with the reason on stderr
#   (a bad key in the team block refuses the launch: a quiet fallback would be the typo that cuts nothing).
#   Active only for a name that is not the team block's seat, with lean_start on, and not --full-tools.
lean_decide() {
  local name="$1" full="$2" conf seat start list budget
  LEAN_ACTIVE=0; LEAN_WHY=""; LEAN_LIST=""; LEAN_BUDGET="$LEAN_BUDGET_DEFAULT"
  conf="$(lean_main_dir "$3")/docs/orchestration/ORCHESTRATION.md"
  if [ ! -f "$conf" ]; then LEAN_WHY="no team block"; return 0; fi
  seat="$(lean_key "$conf" seat)"
  start="$(lean_key "$conf" lean_start)"
  case "$start" in
    '') start="$LEAN_START_DEFAULT" ;;
    on|off) ;;
    *) echo "lean: lean_start must be on or off; the team block says '$start' (fix ${conf##*/})" >&2; return 64 ;;
  esac
  if [ "$start" = off ]; then LEAN_WHY="lean_start is off"; return 0; fi
  if [ -z "$seat" ]; then LEAN_WHY="no seat named in the team block, so nobody to spare"; return 0; fi
  if [ "$name" = "$seat" ]; then LEAN_WHY="the seat is never cut"; return 0; fi
  # The list and the budget are checked even for --full-tools: a bad key is a bad key, found now and not at the next launch.
  list="$(lean_key "$conf" lean_tools)"; [ -n "$list" ] || list="$LEAN_TOOLS_DEFAULT"
  list="$(printf '%s' "$list" | sed 's/[[:space:]]*,[[:space:]]*/,/g')"
  lean_validate_list "$list" || { echo "lean: fix lean_tools in ${conf##*/}" >&2; return 64; }
  budget="$(lean_key "$conf" lean_skill_budget)"; [ -n "$budget" ] || budget="$LEAN_BUDGET_DEFAULT"
  printf '%s\n' "$budget" | grep -Eq '^[0-9]{3,6}$' || { echo "lean: lean_skill_budget must be a number of 100 to 999999 characters; the team block says '$budget'" >&2; return 64; }
  if [ "$full" = 1 ]; then LEAN_WHY="--full-tools (this launch only)"; return 0; fi
  LEAN_ACTIVE=1; LEAN_LIST="$list"; LEAN_BUDGET="$budget"; LEAN_WHY="lean_start is on"
}

# lean_write_settings <dir> <name> <budget>: writes the per-launch settings file (tmp + mv) and prints its path. Only an env key:
# no claudeMdExcludes (a glob over .worktrees would also drop a worktree session's OWN project CLAUDE.md), no hooks, no plugin
# switches. The file lives outside every .claude/ folder, so no session's permission settings change.
lean_write_settings() {
  local dir="$1" name="$2" budget="$3" f tmp
  mkdir -p "$dir" || return 1
  f="$dir/lean-$name.json"; tmp="$f.tmp.$$"
  printf '{"env":{"SLASH_COMMAND_TOOL_CHAR_BUDGET":"%s"}}\n' "$budget" > "$tmp" || return 1
  mv -f -- "$tmp" "$f" || return 1
  printf '%s\n' "$f"
}

# lean_merge_deny <lean csv> <extra>: the lean list with <extra> appended once (the guards' AskUserQuestion cut), no duplicate.
lean_merge_deny() {
  local list="$1" extra="$2"
  [ -n "$extra" ] || { printf '%s' "$list"; return 0; }
  case ",$list," in *",$extra,"*) printf '%s' "$list" ;; *) printf '%s' "${list:+$list,}$extra" ;; esac
}
