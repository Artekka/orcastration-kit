#!/usr/bin/env bash
# recycle-sibling.sh — replace a named Claude Code session with a fresh one (orcastration-kit).
#
# Two modes (v0.7.0). Run ONLY after the session replied "retro complete" (the retro-before-clear
# handshake); SIGTERM, never KILL, so the old transcript flushes either way.
#   in-place  The old `claude`'s parent is a scripts/sibling-shell.sh <Name> wrapper (the respawn loop
#             every tab the kit opens runs). Write the wrapper a hand-off file, SIGTERM ONLY the old
#             claude (never the wrapper), and wait for a fresh `claude --name <Name>` under the SAME
#             wrapper. Same tab, fresh context, explicit model. Kill-then-launch: safe because the
#             session already said "retro complete". No terminal is needed for this path.
#             SELF-RECYCLE (the target claude is an ancestor of this script, i.e. the seat runs it
#             from its own shell tool): the script first re-runs a copy of itself detached
#             (`setsid -f`, log path printed), exits, and the copy does the in-place hand-off from
#             outside the old claude's process tree. No `setsid` (macOS) = new-tab, as before.
#   new-tab   No old process, an old one NOT under a wrapper (started by hand), --new-tab, several
#             old processes, a self-recycle that cannot detach (no `setsid`, or the old claude adopts
#             its orphans), or an in-place attempt that timed out: open a NEW window running the
#             wrapper (so that session recycles in place from then on), wait until the fresh process
#             exists, THEN SIGTERM the old one — launch-first-then-kill, so no seat is ever empty.
# Terminal detection, quoting, nvm: see lib-launch.sh. Where no fresh process can be confirmed (Git
# Bash: no pgrep) the old one is never killed, and in-place is not attempted.
# With no usable terminal ('manual') the new-tab path prints what to do by hand and exits 2.
# You can change the team's names, permission mode or terminal at any time — just ask Claude.
#
# Usage:
#   scripts/recycle-sibling.sh [--dry-run] [--mode normal|accept-edits|auto] [--account N|DIR]
#                              [--model M] [--effort E] [--new-tab] [--force|--force-children] [--discard-input]
#                              [--terminal BACKEND|auto|list] [--repo DIR] [--host TARGET | --here] [--brief-current]
#                              <Name> [prompt]
#   scripts/recycle-sibling.sh --close [--force] [--discard-input] <Name>
#     prompt defaults to /orcastration-kit:orient, or /orcastration-kit:orchestrate for the seat.
#     mode / terminal default to the team block (ORCHESTRATION.md), else normal / auto-detect.
#     account: the fresh session INHERITS the old one's Claude Code account (its CLAUDE_CONFIG_DIR);
#     --account N|DIR moves it (1 = default ~/.claude, N = ~/.claude-acctN). docs/MULTI-ACCOUNT.md
#     model: ALWAYS passed to the fresh session, never inherited from the old one (the account is,
#     the model is not). --model M = opus[1m] | sonnet[1m] | haiku | a full model id; default = the
#     team block's `model:`, else opus[1m]. --effort low|medium|high|xhigh|max is passed only when
#     given. Bad values exit 64. The lane -> model table is in skills/orchestrate ("Model per lane").
#     --new-tab: skip the in-place path and open a new window, as before v0.7.0.
#     Two machines (v0.21.0): --host TARGET runs this whole recycle ON that ssh target (its own tmux, its
#     own claude; the project is cloned there, see scripts/where-to-run.sh --check-second). --here keeps
#     it on this machine. With neither, scripts/where-to-run.sh places a name that does NOT run here: the
#     machine with the lower CPU busy share takes it. There is no session cap. The memory floor refuses
#     a NEW session (exit 73, nothing overrides it); a recycle of a session that runs here replaces it,
#     adds none, and is never moved or refused. A name that runs on the second machine is recycled THERE
#     (one ssh call asks). A where-to-run.sh that gives no verdict never blocks.
#     Moves close the old copy once the new one is up, so one name never runs twice: --host for a name that runs
#     here launches it there, waits until that machine reports it (RECYCLE_FAR_WAIT, default 90 s), then SIGTERMs
#     the copy here; --here for a name that runs on the second machine checks the copy there first (live shells,
#     unsent input; --force / --discard-input go along), launches here, then closes the copy there.
#     --close: end the session of that name on this machine after the same checks, launching nothing.
#     Stale brief: with a prompt of `orient-brief <ROW>`, the fresh session starts from that row's brief
#     (docs/orchestration/briefs/<ROW>.md). When the old session was started on that SAME row and the brief has
#     had no commit since then, the brief still holds the steps the old session began with, and the fresh one
#     restarts the row from them. So the script REFUSES (exit 3) until the brief has a newer commit: a resume note
#     at its top (what is done, where to pick up, who owns what). A restart onto a different row, or from a
#     session whose start prompt named no row, is never checked. --brief-current recycles anyway (the brief
#     already says where to resume). --dry-run says which applies.
#     Brief not pushed: a prompt that STARTS with `orient-brief <ROW>` or `orient-read <ROW>` needs the brief on
#     origin's default branch (fetched first): a session in another worktree or on the second machine reads it
#     there. Until then the script REFUSES (exit 3, nothing killed or launched). No origin remote: not checked.
#     RECYCLE_BRIEF_REASON="<why>" launches anyway and prints one line with the reason.
#     Live work: the old session's live shells (background gate runs, loops) die or run on orphaned when
#     it is SIGTERMed, so the script REFUSES (exit 3) and lists them while any are running. Wait for them,
#     or have the session stop them; --force (alias --force-children) recycles anyway. Subagents are invisible to this check: the
#     session's "retro complete" must say none are running. --dry-run lists the live shells too. A `ps` that fails while it
#     looks also REFUSES (exit 3: the process list could not be read; live shells cannot be ruled out); --force overrides.
#     Unsent input: text typed in the old session's input box and not yet sent would be lost, so the script reads the
#     box first (the old claude's tmux pane, from its own environment; scripts/input_box.py parses it) and REFUSES
#     (exit 74, nothing killed or launched), printing the first 80 characters. --discard-input recycles anyway, for a
#     caller who checked. The box is read twice: before anything is touched, and again right before the hand-off file
#     or the new window. In a SELF-recycle the second read runs in the detached copy, after the caller is gone: an
#     exit 74 there (text typed in the last seconds) reaches only the detach log, not the caller; the old session is
#     left running and nothing is launched. A box that cannot be read (not in tmux, a failed capture, a dialog on screen) warns and goes
#     on, so a hung session can still be recycled. A dry run does not read it.
#   scripts/recycle-sibling.sh Orca          # seat self-recycle
#   scripts/recycle-sibling.sh Sib2 --model 'sonnet[1m]' --effort high
#   DRY_RUN=1 scripts/recycle-sibling.sh <Name>   # same as --dry-run; prints `mode: in-place|new-tab`
#
# Env overrides: REPO_DIR (repo to open in), WT_EXE (full path to wt.exe), SIBLING_STATE_DIR (hand-off
# dir, default ~/.orcastration-kit/sessions), RECYCLE_INPLACE_TIMEOUT (seconds to wait for the in-place
# child, default 60), RECYCLE_CLAIMED_GRACE (extra seconds once the wrapper has claimed the hand-off,
# default 30), RECYCLE_POLL_SECS (default 1), RECYCLE_DETACH_DELAY (seconds the detached copy of a
# self-recycle waits before the SIGTERM, default 2), RECYCLE_DETACH_WAIT (seconds it waits to leave the
# old claude's process tree, default 10), LAUNCH_NO_WRAPPER=1 (open tabs with a bare claude).
set -euo pipefail
orig_args=("$@")   # the detached copy of a self-recycle re-runs with exactly these
# shellcheck source-path=SCRIPTDIR source=lib-launch.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib-launch.sh"

usage() { sed -n '/^# Usage:/,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2; exit 64; }

DRY=0; [ -z "${DRY_RUN:-}" ] || DRY=1; FORCE_NEW_TAB=0; FORCE=0; BRIEF_CURRENT=0; DISCARD_INPUT=0; REPO=""; MODE=""; TERM_OPT=""; ACCOUNT=""; MODEL=""; EFFORT=""; MODEL_SET=0; EFFORT_SET=0; HOST=""; HERE_ONLY=0; CLOSE=0; args=()
# A flag whose value is missing is exit 64 like a bad value (`${1:?}` would exit 1).
need_value() { [ "$1" -ge 2 ] || { echo "$2 needs a value: $3" >&2; exit 64; }; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --new-tab) FORCE_NEW_TAB=1 ;;
    --host) need_value $# --host "an ssh target, e.g. you@192.168.1.20"; shift; HOST="$1"
            case "$HOST" in ''|-*|*[!A-Za-z0-9._@:-]*) echo "--host needs a plain ssh target (letters, digits, . _ @ : -), e.g. you@192.168.1.20; got $(printf '%q' "$HOST")" >&2; exit 64 ;; esac ;;
    --here) HERE_ONLY=1 ;;
    --close) CLOSE=1 ;;
    --force|--force-children) FORCE=1 ;;
    --brief-current) BRIEF_CURRENT=1 ;;
    --discard-input) DISCARD_INPUT=1 ;;
    --repo) shift; REPO="${1:?--repo needs a directory}" ;;
    --mode) shift; MODE="${1:?--mode needs normal|accept-edits|auto}" ;;
    --account) shift; ACCOUNT="${1:?--account needs a number (1, 2, 3...) or a config directory}" ;;
    # MODEL_SET / EFFORT_SET record "given", apart from "empty": `--model=` is a given, invalid value.
    --model) need_value $# --model "a model id, e.g. opus[1m]"; shift; MODEL="$1"; MODEL_SET=1 ;;
    --model=*) MODEL="${1#--model=}"; MODEL_SET=1 ;;
    --effort) need_value $# --effort "low|medium|high|xhigh|max"; shift; EFFORT="$1"; EFFORT_SET=1 ;;
    --effort=*) EFFORT="${1#--effort=}"; EFFORT_SET=1 ;;
    --terminal) shift; TERM_OPT="${1:?--terminal needs a backend, auto, or list}" ;;
    -h|--help) usage ;;
    -*) echo "unknown flag: $1" >&2; usage ;;
    *) args+=("$1") ;;
  esac
  shift
done
if [ -n "$HOST" ] && [ "$HERE_ONLY" = 1 ]; then echo "--host and --here contradict each other: name one machine" >&2; exit 64; fi
if [ -n "$HOST" ] && [ "$CLOSE" = 1 ]; then echo "--close ends the session of that name on THIS machine: run it there, without --host" >&2; exit 64; fi
[ "${#args[@]}" -le 2 ] || { echo "too many arguments (<Name> [prompt] only; quote a prompt that has spaces): ${args[*]}" >&2; usage; }
# No project folder here (a call from the first machine's home, not its repo): when the team block names a second machine and its
# project folder, print the command that recycles the name THERE (it is only printed, never run). Nothing is printed when either key is
# unset, so a one-machine project sees the old refusal byte for byte.
no_repo_hint() {
  local w far rrepo n="${args[0]:-}"
  w="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/where-to-run.sh"
  case "${RECYCLE_WHERE_SCRIPT:-}" in */where-to-run.sh) w="$RECYCLE_WHERE_SCRIPT" ;; esac
  [ -f "$w" ] || return 0
  launch_valid_name "$n" || n="<Name>"
  far="$(WTR_DRY=1 bash "$w" --second-host 2>/dev/null)" || far=""
  case "$far" in ''|-*|*[!A-Za-z0-9._@:-]*) return 0 ;; esac
  rrepo="$(WTR_DRY=1 bash "$w" --second-repo 2>/dev/null)" || rrepo=""
  [ -n "$rrepo" ] || return 0
  echo "if ${n} runs on ${far}, recycle it there (this script printed the command and did not run it):" >&2
  rrepo="${rrepo//\$/\\\$}"   # a pasted line must hand the far shell the literal $HOME: the outer double quotes would expand it here
  echo "  ssh ${far} \"bash -lc 'cd \\\"${rrepo}\\\" && bash scripts/sync-main-checkout.sh && bash scripts/recycle-sibling.sh --here ${n}'\"" >&2
}
REPO="$(launch_repo "$REPO")" || { no_repo_hint; exit 64; }
if [ "$TERM_OPT" = list ]; then launch_list_backends; exit 0; fi
[ "${#args[@]}" -ge 1 ] || usage
name="${args[0]}"
launch_team_conf "$REPO"
default_prompt="/orcastration-kit:orient"
if [ "$name" = "${TEAM_SEAT:-Orca}" ]; then default_prompt="/orcastration-kit:orchestrate"; fi
prompt="${args[1]:-$default_prompt}"
launch_check_args "$name" "$prompt"
launch_set_mode "${MODE:-${TEAM_MODE:-normal}}"
launch_resolve_model "$MODEL" "$MODEL_SET" "$EFFORT" "$EFFORT_SET"
launch_init "$REPO" "${TERM_OPT:-${TEAM_TERMINAL:-}}"

# ---- Which machine? (v0.21.0) Only a NEW session is placed or refused: a name that runs here is replaced in place.
WHERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/where-to-run.sh"
case "${RECYCLE_WHERE_SCRIPT:-}" in */where-to-run.sh) WHERE="$RECYCLE_WHERE_SCRIPT" ;; esac   # tests
where_note() { [ "$DRY" -eq 1 ] || [ ! -f "$WHERE" ] || bash "$WHERE" note session "$1" >/dev/null 2>&1 || true; }
# A MOVE closes the old copy once the new one is up, in either direction (one name never runs twice):
#   --host for a name that runs HERE: this machine's checks first (live shells, unsent input, brief), then the far
#   launch, then a wait until the far machine reports the name (RECYCLE_FAR_WAIT s, default 90), then SIGTERM here.
#   --here for a name that runs on the SECOND machine: the far copy is checked first (its own live shells and input
#   box: `--close` with RECYCLE_CLOSE_CHECK=1 there), then the launch here, then `--close` there ends the far copy.
far_cmd() {  # <env words, each with a leading space> <recycle args>: the command the second machine runs; $rrepo may hold a literal $HOME there
  # cd first: the far script finds its repo from its working directory (--repo is not forwarded), and a login shell starts in $HOME
  local pre=""; [ -z "$1" ] || pre="export$1; "
  printf '%scd "%s" && bash "%s/scripts/recycle-sibling.sh" --here %s' "$pre" "$rrepo" "$rrepo" "$2"
}
far_ssh() {  # <ssh target> <command>; keepalive: a machine that drops off ends the call in about 15 s
  "${RECYCLE_SSH:-ssh}" -n -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "$1" "bash -lc $(printf '%q' "$2")"
}
far_repo() {  # <ssh target>: sets rrepo
  rrepo="$(WTR_DRY="$DRY" bash "$WHERE" --second-repo 2>/dev/null)" || rrepo=""
  [ -n "$rrepo" ] || { echo "recycle: cannot tell where the project is on ${1} (scripts/where-to-run.sh --second-repo); set second_repo in the team block" >&2; exit 70; }
}
close_flags() { local f=""; [ "$FORCE" = 0 ] || f="--force "; [ "$DISCARD_INPUT" = 0 ] || f="${f}--discard-input "; printf '%s' "$f"; }
MOVE_FAR=""; FAR_CLOSE=""; rrepo=""
[ "$CLOSE" = 0 ] || WHERE=/nonexistent/where-to-run.sh   # --close ends a session here: no machine is chosen
if [ -n "$HOST" ] && [ -n "$(launch_pids "$name")" ]; then MOVE_FAR=1; FORCE_NEW_TAB=1; fi   # no in-place hand-off here
if [ -z "$HOST" ] && [ -z "$(launch_pids "$name")" ] && [ -f "$WHERE" ]; then
  # The name does not run HERE. It may run on the second machine: then the recycle goes there (a launch here would
  # run two sessions of one name). One ssh call, only when a second machine is set.
  far="$(WTR_DRY="$DRY" bash "$WHERE" --second-host 2>/dev/null)" || far=""
  case "$far" in ''|-*|*[!A-Za-z0-9._@:-]*) far="" ;; esac
  if [ -n "$far" ]; then
    runs="$(WTR_DRY="$DRY" bash "$WHERE" --runs-on-second "$name" 2>/dev/null)" || runs=unknown
    case "$runs" in
      yes) if [ "$HERE_ONLY" = 1 ]; then
             # A move back here: the far copy is checked first and closed once the new one runs here.
             echo "recycle: ${name} runs on ${far}: moving it here (--here); the copy there is closed once this one is up" >&2
             FAR_CLOSE="$far"
           else
             echo "recycle: ${name} runs on ${far}: recycling it there" >&2; HOST="$far"
           fi ;;
      no) : ;;
      *) echo "recycle: could not ask ${far} whether ${name} runs there (it did not answer); if it does, this launch makes a second ${name}" >&2 ;;
    esac
  fi
fi
if [ -z "$HOST" ] && [ -z "$(launch_pids "$name")" ]; then
  launch_cap_warn 1
  if [ -f "$WHERE" ]; then
    wrc=0
    # A dry run changes nothing on disk: WTR_DRY=1 makes where-to-run.sh answer without a state folder or a cache write.
    if [ "$HERE_ONLY" = 1 ]; then wline="$(WTR_DRY="$DRY" bash "$WHERE" session --on here)" || wrc=$?
    else wline="$(WTR_DRY="$DRY" bash "$WHERE" session)" || wrc=$?; fi
    case "$wrc" in
      4) echo "refusing to launch ${name}: ${wline#where-to-run: }. Nothing was launched." >&2
         echo "Allowed form: free memory here (end an idle session) and run this again, or name the other machine with --host <ssh target> (that helps only when the other machine is above its own memory floor). A recycle of a session that runs here is never refused for memory." >&2; exit 73 ;;
      0) case "$HERE_ONLY:$wline" in
           0:"where-to-run: second "*)
             HOST="$(WTR_DRY="$DRY" bash "$WHERE" --second-host 2>/dev/null)" || HOST=""
             case "$HOST" in ''|-*|*[!A-Za-z0-9._@:-]*) HOST=""; echo "recycle: ${wline}, but no ssh target for the second machine is known; launching ${name} here" >&2 ;;
               *) echo "recycle: ${wline}: launching ${name} on ${HOST} (--here keeps it on this machine)" >&2 ;; esac ;;
         esac ;;
      3) : ;;    # --here on the busier machine: the user named the machine
      69) : ;;   # no load reading on this system (not Linux or WSL): placement is off, the launch goes on here
      *) echo "recycle: where-to-run.sh gave no verdict (exit ${wrc}); launching ${name} here" >&2 ;;
    esac
  fi
  [ -n "$HOST" ] || where_note here
fi
if [ -n "$HOST" ]; then
  far_repo "$HOST"
  # The far side gets every argument except the ones that name THIS machine's choices (--host, --repo, --dry-run),
  # plus --here so it never hops again. $rrepo may hold a literal $HOME for the far shell to expand: double quotes.
  fwd=(); skip=0
  for a in "${orig_args[@]}"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$a" in --host|--repo) skip=1 ;; --here|--dry-run) : ;; *) fwd+=("$(printf '%q' "$a")") ;; esac
  done
  rcmd="$(far_cmd "" "${fwd[*]}")"
  if [ "$DRY" -eq 1 ]; then
    echo "[dry-run] would run on ${HOST}: ${rcmd}"
    [ -z "$MOVE_FAR" ] || echo "[dry-run] then, once ${name} runs on ${HOST}, SIGTERM the copy here: $(launch_pids "$name" | tr '\n' ' ')"
    exit 0
  fi
  if [ -z "$MOVE_FAR" ]; then where_note second; far_ssh "$HOST" "$rcmd"; exit $?; fi
fi
if [ -n "$FAR_CLOSE" ]; then
  far_repo "$FAR_CLOSE"
  closecmd="$(far_cmd "" "--close $(close_flags)$(printf '%q' "$name")")"
  checkcmd="$(far_cmd " RECYCLE_CLOSE_CHECK=1" "--close $(close_flags)$(printf '%q' "$name")")"
  if [ "$DRY" -eq 1 ]; then echo "[dry-run] after the launch here: on ${FAR_CLOSE}: ${closecmd}"; fi
fi

manual_help() {
  cat >&2 <<HELP
No terminal this script can open windows in ($LAUNCH_REASON). Do it by hand:
  1. Open a new terminal.
  2. Run:  $(launch_manual_cmd "$name" "$prompt")
  3. Once the fresh session is up, close the old '${name}' terminal (or: kill -TERM <pid>; list the pid with: pgrep -f '$(launch_pattern "$name")').
HELP
}

old="$(launch_pids "$name")"
if [ "$CLOSE" = 1 ]; then :
elif [ -n "$ACCOUNT" ]; then
  launch_set_account "$ACCOUNT"
elif [ -n "$old" ]; then  # keep the session on the account it was running on
  launch_set_account "$(launch_account_of_pid "$(printf '%s\n' "$old" | head -1)")"
fi

# Which mode? In-place needs EXACTLY one old claude whose PARENT is a `sibling-shell.sh <Name>` wrapper
# for this very Name, and a way to see processes (pgrep). Anything else is the new-tab path.
mode=new-tab; wrapper_pid=""
if [ "$FORCE_NEW_TAB" = 0 ] && [ "${LAUNCH_CAN_VERIFY:-0}" = 1 ] && [ -n "$old" ] \
   && [ "$(printf '%s\n' "$old" | wc -l | tr -d ' ')" = 1 ]; then
  wrapper_pid="$(launch_wrapper_pid_of "$old" "$name")"
fi
# Seat self-recycle: when the target claude is an ANCESTOR of this very script (the seat recycling
# itself from its own shell), the in-place SIGTERM would cut our own parent chain before the wait loop
# could finish. v0.7.0 answered with a new tab; now we DETACH instead: re-run a copy of ourselves in a
# new session (`setsid -f`, so it is reparented to init at once) and exit; the copy does the normal
# in-place hand-off from outside the old claude's tree. The copy re-checks the walk (RECYCLE_DETACHED
# is set) and, if the old claude adopts its orphans (a child subreaper) so the copy is still inside,
# falls back to the new tab, whose launch-first-then-kill order survives that.
detach=no
if [ -n "$wrapper_pid" ] && launch_is_ancestor "$old"; then
  if [ -n "${RECYCLE_DETACHED:-}" ]; then
    end=$((SECONDS + ${RECYCLE_DETACH_WAIT:-10}))
    while launch_is_ancestor "$old" && [ "$SECONDS" -lt "$end" ]; do sleep 0.2; done
    if launch_is_ancestor "$old"; then
      echo "detached copy is still inside claude ${old}'s process tree (it adopts its orphans); in-place would SIGTERM our own parent chain, falling back to a new tab" >&2
      wrapper_pid=""
    fi
  elif command -v setsid >/dev/null 2>&1; then
    echo "target claude ${old} is an ancestor of this script (self-recycle): detaching a copy out of its process tree, then recycling in place" >&2
    detach=yes
  else
    echo "target claude ${old} is an ancestor of this script (self-recycle) and setsid is missing: in-place would SIGTERM our own parent chain; using a new tab" >&2
    wrapper_pid=""
  fi
fi
[ -z "$wrapper_pid" ] || mode=in-place

# The CLI half of the model guard (a full id the CLI does not know), once the account is final and BEFORE the old
# session is touched: a refused model must leave the old claude running. A dry run skips it (it would call the CLI).
launch_require_kit_home || exit 1   # a broken state folder stops here, before any tab, signal or hand-off (a dry run too)
[ "$DRY" -eq 1 ] || [ "$CLOSE" = 1 ] || launch_preflight_model

# Live work under the old session (see launch_live_shells). The detached copy of a self-recycle skips it:
# the parent already checked, and the seat's own tool shell, an ancestor then, is no longer one now.
live=""
if [ -n "$old" ] && [ -z "${RECYCLE_DETACHED:-}" ] && [ "${LAUNCH_CAN_VERIFY:-0}" = 1 ]; then
  # shellcheck disable=SC2086  # $old is a newline-separated pid list
  live="$(launch_live_shells $old)"
fi

# Stale brief (see Usage). The detached copy of a self-recycle skips it, like the live-work check.
brief_stale_since() {  # <repo> <row> <pid>: "<brief time>|<session start>" when the brief's newest commit is older
  local repo="$1" row="$2" pid="$3" path ct=0 c ref branch et secs start   # than the session; else nothing
  path="docs/orchestration/briefs/$row.md"
  branch="$(git -C "$repo" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
  for ref in ${branch:+"origin/$branch"} HEAD; do
    c="$(git -C "$repo" log -1 --format=%ct "$ref" -- "$path" 2>/dev/null || true)"
    if [ -n "$c" ] && [ "$c" -gt "$ct" ]; then ct=$c; fi
  done
  [ "$ct" -gt 0 ] || return 0                       # no brief in git: orient-brief says NO BRIEF itself
  et="$(ps -o etime= -p "$pid" 2>/dev/null | tr -d ' ' || true)"   # [[dd-]hh:]mm:ss, Linux and macOS alike
  [ -n "$et" ] || return 0
  secs="$(printf '%s\n' "$et" | awk -F'[-:]' '{ n = NF; s = $n + 60 * $(n-1); if (n >= 3) s += 3600 * $(n-2); if (n == 4) s += 86400 * $1; print s }')"
  start=$(( $(date +%s) - secs ))
  [ "$ct" -lt "$start" ] || return 0
  printf '%s|%s' "$(date -d "@$ct" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$ct" '+%Y-%m-%d %H:%M')" \
                 "$(date -d "@$start" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$start" '+%Y-%m-%d %H:%M')"
  return 0
}
brief_row_of() {  # <text>: the row an `orient-brief <ROW>` prompt names, else nothing
  printf '%s\n' "$1" | sed -n 's/.*orient-brief[[:space:]][[:space:]]*\([A-Za-z0-9][A-Za-z0-9_.-]*\).*/\1/p' | head -n1
}
old_args() {  # <pid>: the old claude's command line (`claude --name <Name> ... <prompt>`, sibling-shell.sh run_claude)
  { tr '\0' ' ' < "/proc/$1/cmdline"; } 2>/dev/null || ps -o args= -p "$1" 2>/dev/null || true
}
# One fetch of origin for both brief checks below, made BEFORE either reads an origin ref: a checkout that is behind origin (a second
# machine's shared checkout) judged the brief's age on an old origin and refused a brief that origin already has a resume note for. A
# fetch that fails or times out (20 s) keeps the old judgment (the last fetched origin) and says so, so an error never lets a stale brief
# through and never blocks a recycle that passed before.
brief_fetched=0
brief_fetch() {
  [ "$brief_fetched" = 0 ] || return 0
  brief_fetched=1
  git -C "$REPO" remote get-url origin >/dev/null 2>&1 || return 0
  if command -v timeout >/dev/null 2>&1; then timeout 20 git -C "$REPO" fetch -q origin 2>/dev/null
  else git -C "$REPO" fetch -q origin 2>/dev/null; fi || echo "recycle-sibling: brief check: the fetch failed; judging the last fetched origin" >&2
}
brief_row="$(brief_row_of "$prompt")"
brief_stale=""; brief_old_row=""
if [ -n "$brief_row" ] && [ -n "$old" ] && [ -z "${RECYCLE_DETACHED:-}" ]; then
  brief_old_pid="$(printf '%s\n' "$old" | head -n1)"
  brief_old_row="$(brief_row_of "$(old_args "$brief_old_pid")")"
  # Only a restart on the SAME row can resume from a stale brief; a new row's brief is new to the session anyway.
  if [ "$brief_old_row" = "$brief_row" ] && [ "$BRIEF_CURRENT" = 0 ]; then
    brief_fetch
    brief_stale="$(brief_stale_since "$REPO" "$brief_row" "$brief_old_pid")"
  fi
fi

# Brief not pushed (see Usage): a prompt that STARTS with orient-brief or orient-read <ROW> needs
# docs/orchestration/briefs/<ROW>.md on origin's default branch, fetched first, because a session in another worktree or on
# the second machine reads the brief from there (a recycle chained to a push that failed started on a missing brief). Only a
# leading command counts: prose that names it mid-text is no brief launch. No origin remote, or a ref that cannot be read:
# not checked (fail open; one note when an origin is set). RECYCLE_BRIEF_REASON="<why>" lets it pass with one line. The
# detached copy of a self-recycle skips it, like the other checks.
brief_launch_row="$(printf '%s\n' "$prompt" | head -n1 | sed -nE 's#^[[:space:]]*/?([A-Za-z0-9_.-]+:)?orient-(brief|read)[[:space:]]+([A-Za-z0-9][A-Za-z0-9._-]*).*$#\3#p')"
brief_unpushed=""; brief_push_ref=""
if [ -n "$brief_launch_row" ] && [ -z "${RECYCLE_DETACHED:-}" ] && git -C "$REPO" remote get-url origin >/dev/null 2>&1; then
  brief_fetch
  brief_push_ref="$(git -C "$REPO" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  [ -n "$brief_push_ref" ] || brief_push_ref=origin/main
  if ! git -C "$REPO" rev-parse -q --verify "$brief_push_ref^{commit}" >/dev/null 2>&1; then
    echo "recycle-sibling: brief check skipped: $brief_push_ref cannot be read in $REPO" >&2
  elif ! git -C "$REPO" cat-file -e "$brief_push_ref:docs/orchestration/briefs/$brief_launch_row.md" 2>/dev/null; then
    brief_unpushed=1
  fi
fi

if [ "$DRY" -eq 1 ] && [ "$CLOSE" = 1 ]; then
  echo "[dry-run] close: ${old:-no session named ${name} runs here}; live work: ${live:-none}"; exit 0
fi
if [ "$DRY" -eq 1 ]; then
  echo "[dry-run] nothing will be launched or killed"
  launch_describe_env
  launch_describe "$name" "$prompt"
  echo "mode: ${mode}"
  echo "detach: ${detach}"
  if [ -n "$live" ]; then
    printf 'live work  %s\n' "$(printf '%s\n' "$live" | head -1)"; printf '%s\n' "$live" | sed 1d | sed 's/^/           /'
    if [ "$FORCE" = 1 ]; then echo "           --force: a real run recycles anyway"; else echo "           a real run refuses (exit 3) without --force"; fi
  else
    echo "live work  none"
  fi
  if [ -n "$brief_unpushed" ]; then
    echo "brief      ${brief_launch_row}: not on ${brief_push_ref} yet; a real run refuses (exit 3) unless RECYCLE_BRIEF_REASON=\"<why>\" is set"
  fi
  if [ -n "$brief_stale" ]; then
    echo "brief      ${brief_row}: no commit since '${name}' started (brief ${brief_stale%%|*}, session ${brief_stale#*|}); a real run refuses (exit 3) without --brief-current"
  elif [ -n "$brief_row" ] && [ -z "$old" ]; then
    echo "brief      ${brief_row}: first start, not checked"
  elif [ -n "$brief_row" ] && [ -z "$brief_old_row" ]; then
    echo "brief      ${brief_row}: not checked ('${name}' was not started on a row)"
  elif [ -n "$brief_row" ] && [ "$brief_old_row" != "$brief_row" ]; then
    echo "brief      ${brief_row}: a new row for '${name}' (was ${brief_old_row}), not checked"
  elif [ -n "$brief_row" ] && [ "$BRIEF_CURRENT" = 1 ]; then
    echo "brief      ${brief_row}: --brief-current, not checked"
  elif [ -n "$brief_row" ]; then
    echo "brief      ${brief_row}: current"
  fi
  if [ "$LAUNCH_CAN_VERIFY" = 1 ]; then
    echo "old pids   ${old:-none} (matched: pgrep -f '$(launch_pattern "$name")') -> SIGTERM after the fresh one appears"
  else
    echo "old pids   unknown (no pgrep) -> nothing is killed; close the old '$name' window by hand"
  fi
  exit 0
fi

if [ -n "$live" ] && [ "$FORCE" = 0 ] && [ "${live%% *}" = UNREAD ]; then
  echo "refusing to recycle '${name}': the process list could not be read (ps failed), so live shells cannot be ruled out. Run this again. --force recycles anyway." >&2
  exit 3
fi
if [ -n "$live" ] && [ "$FORCE" = 0 ]; then
  {
    echo "refusing to recycle '${name}': its session still has live shells, which a SIGTERM would kill or orphan:"
    printf '%s\n' "$live" | sed 's/^/  pid /'
    echo "Wait for them to finish (or have '${name}' stop them), then run this again. --force recycles anyway."
    echo "Allowed form: ask '${name}' to stop its own task (a live shell is a task of that session), then run this again."
  } >&2
  exit 3
fi

if [ -n "$brief_unpushed" ] && [ -n "${RECYCLE_BRIEF_REASON:-}" ]; then
  echo "recycle-sibling: allowed on the stated reason: ${RECYCLE_BRIEF_REASON} (RECYCLE_BRIEF_REASON: docs/orchestration/briefs/${brief_launch_row}.md is not on ${brief_push_ref})" >&2
elif [ -n "$brief_unpushed" ]; then
  {
    echo "refusing to launch '${name}': the prompt sends the session to the brief of ${brief_launch_row}, and docs/orchestration/briefs/${brief_launch_row}.md is not on ${brief_push_ref} yet."
    echo "Fix: push the brief (check it with git ls-remote origin), then run this again. A launch that needs no pushed brief: RECYCLE_BRIEF_REASON=\"<why>\"."
  } >&2
  exit 3
fi
if [ -n "$brief_stale" ]; then
  {
    echo "refusing to recycle '${name}': docs/orchestration/briefs/${brief_row}.md has had no commit since its session started (brief ${brief_stale%%|*}, session ${brief_stale#*|}), so the fresh session would restart the row from the brief's old steps."
    echo "Put a resume note at the top of the brief (what is done and must not be redone; where to pick up: status file, branch, worktree; who owns what), commit and push it, then run this again. --brief-current recycles anyway (the brief already says where to resume)."
  } >&2
  exit 3
fi
# Unsent text in the old session's input box (see "Unsent input" in the header). Pure parser (input_box.py); the capture is
# the one tmux call. Read before the first side effect and once more right before it (the callers below).
check_input() {
  local pid envs sock pane shot text rc why box
  [ "$DRY" -eq 0 ] || return 0
  box="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/input_box.py"
  for pid in $old; do
    kill -0 "$pid" 2>/dev/null || continue
    envs="$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null || true)"
    sock="$(sed -n 's/^TMUX=//p' <<<"$envs")"; sock="${sock%,*,*}"
    pane="$(sed -n 's/^TMUX_PANE=//p' <<<"$envs")"
    why=""
    if [ -z "$sock" ] || [ -z "$pane" ]; then why="claude ${pid} is not in a tmux pane"
    elif ! command -v tmux >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then why="tmux or python3 is missing"
    elif ! shot="$(timeout 5 tmux -S "$sock" capture-pane -p -e -t "$pane" 2>/dev/null)"; then why="tmux capture-pane failed for pane ${pane}"
    else
      rc=0
      text="$(printf '%s\n' "$shot" | python3 -I "$box")" || rc=$?
      case "$rc" in
        10) ;;
        11) why="no input box on the screen of pane ${pane} (a dialog may be open)" ;;
        0)
          if [ "$DISCARD_INPUT" = 1 ]; then
            echo "WARNING: --discard-input: recycling '${name}' over unsent text in its input box: ${text}" >&2
          else
            echo "refusing to recycle '${name}': its input box (tmux pane ${pane}) holds unsent text, which a recycle would lose. It starts: ${text}" >&2
            echo "Wait until it is sent or erased; a caller who checked passes --discard-input. Nothing was killed or launched." >&2
            exit 74
          fi ;;
        *) why="the input box parser failed with exit ${rc}" ;;
      esac
    fi
    [ -z "$why" ] || echo "WARNING: the input box of '${name}' was not read (${why}); unsent text there would be lost" >&2
  done
}
check_input

# --close: end the session of this name on THIS machine, after the same checks as a recycle (live shells, unsent input).
# RECYCLE_CLOSE_CHECK=1 stops after the checks (exit 0 = it may be closed): the other machine asks before a move here.
if [ "$CLOSE" = 1 ]; then
  if [ -z "$old" ]; then echo "close: no session named ${name} runs on this machine"; exit 0; fi
  if [ -n "${RECYCLE_CLOSE_CHECK:-}" ]; then echo "close: ${name} (${old//$'\n'/ }) may be closed"; exit 0; fi
  # shellcheck disable=SC2086
  launch_term_old "$name" $old
  echo "closed ${name}: SIGTERM ${old//$'\n'/ } · $(date '+%H:%M:%S %Z')"; exit 0
fi

# A move to the second machine (--host for a name that runs here): launch there, wait for it, then end the copy here.
if [ -n "$MOVE_FAR" ]; then
  where_note second
  frc=0; far_ssh "$HOST" "$rcmd" || frc=$?
  if [ "$frc" != 0 ]; then echo "recycle: the launch on ${HOST} failed (exit ${frc}); ${name} keeps running here" >&2; exit "$frc"; fi
  end=$((SECONDS + ${RECYCLE_FAR_WAIT:-90}))
  until [ "$(bash "$WHERE" --runs-on-second "$name" 2>/dev/null)" = yes ]; do
    if [ "$SECONDS" -ge "$end" ]; then
      echo "recycle: ${HOST} does not report a running ${name} after ${RECYCLE_FAR_WAIT:-90} s; the copy here is left running: ${old//$'\n'/ }" >&2; exit 1
    fi
    sleep "${RECYCLE_POLL_SECS:-2}"
  done
  # shellcheck disable=SC2086
  launch_term_old "$name" $old
  echo "moved ${name} to ${HOST} · SIGTERM old here: ${old//$'\n'/ } · $(date '+%H:%M:%S %Z')"; exit 0
fi
# A move back here: the far copy must be closable before anything starts here.
if [ -n "$FAR_CLOSE" ]; then
  ccrc=0; far_ssh "$FAR_CLOSE" "$checkcmd" >&2 || ccrc=$?
  if [ "$ccrc" != 0 ]; then echo "refusing to move ${name} here: its copy on ${FAR_CLOSE} cannot be closed (exit ${ccrc}, above). Nothing was launched." >&2; exit "$ccrc"; fi
fi

if [ "$detach" = yes ]; then
  # The copy's stdout/stderr go to a log, because this process (and the seat's tool call that holds it)
  # is gone by the time the copy fails or finishes. Print the path BEFORE detaching so a failure after
  # the old claude dies is still diagnosable. The copy reads the same flags back from $orig_args.
  sd="$(launch_state_dir)" || exit 1   # kit_home said why
  mkdir -p "$sd"
  detach_log="$sd/$name.recycle.log"
  : > "$detach_log"
  self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  echo "detaching: a copy will SIGTERM claude ${old} in ${RECYCLE_DETACH_DELAY:-2}s and restart '${name}' in place under wrapper ${wrapper_pid}; log: ${detach_log}"
  RECYCLE_DETACHED=1 setsid -f bash "$self" "${orig_args[@]}" > "$detach_log" 2>&1 < /dev/null
  exit 0
fi

if [ "$mode" = in-place ]; then
  # A detached copy waits a beat first, so the seat's own tool call (which printed the log path and
  # returned) can reach its transcript before the SIGTERM below ends that session.
  [ -z "${RECYCLE_DETACHED:-}" ] || sleep "${RECYCLE_DETACH_DELAY:-2}"
  check_input   # again, right before the hand-off file and the SIGTERM
  rc=0; launch_recycle_inplace "$name" "$prompt" "$old" "$wrapper_pid" || rc=$?
  case "$rc" in
    0) echo "fresh ${name}: ${LAUNCH_FRESH} · mode: in-place$(launch_account_note) · model ${LAUNCH_MODEL} · SIGTERM old: ${old} · $(date '+%H:%M:%S %Z')"
       exit 0 ;;
    2) exit 1 ;;
  esac
  mode=new-tab   # fell back: the hand-off is gone and nothing will relaunch it
fi

if [ "$LAUNCH_FORCED" = 1 ] && [ "$LAUNCH_AVAILABLE" = 0 ]; then
  echo "terminal '$LAUNCH_BACKEND' — $LAUNCH_REASON. See: scripts/recycle-sibling.sh --terminal list" >&2; exit 64
fi
if [ "$LAUNCH_BACKEND" = manual ]; then manual_help; exit 2; fi

check_input   # again, right before the new window (after an in-place timeout the old claude may be gone: skipped)
if ! launch_open "$name" "$prompt" "$old"; then
  echo "no fresh '$name' process appeared; the old one is left running: ${old:-none}" >&2
  exit 1
fi
if [ "$LAUNCH_FRESH" = unverified ]; then
  echo "opened a fresh ${name} window (${LAUNCH_BACKEND}) but cannot confirm it here (no pgrep)."
  echo "Nothing was killed: once the new window is up, close the old '${name}' window yourself."
  exit 0
fi

# shellcheck disable=SC2086  # $old may hold several pids, one per line
# (In the in-place fallback `old` may already be dead: it was SIGTERMed there.)
launch_term_old "$name" $old
if [ -n "$FAR_CLOSE" ]; then
  crc=0; far_ssh "$FAR_CLOSE" "$closecmd" || crc=$?
  [ "$crc" = 0 ] || echo "recycle: ${name} now runs here, but closing its copy on ${FAR_CLOSE} failed (exit ${crc}): close it there" >&2
fi
echo "fresh ${name}: ${LAUNCH_FRESH} · mode: ${mode}$(launch_account_note) · model ${LAUNCH_MODEL} · SIGTERM old: ${old:-none} · via ${LAUNCH_BACKEND} · $(date '+%H:%M:%S %Z')"
if [ "$LAUNCH_BACKEND" = tmux-detached ]; then echo "attach with: tmux attach -t $(launch_tmux_session)"; fi
