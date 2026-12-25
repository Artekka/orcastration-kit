#!/usr/bin/env bash
# work-trees-poll.sh (orcastration-kit): the seat's list of work trees that still stand although their tip is on the default branch.
# Usage: bash scripts/work-trees-poll.sh        (run inside the project; READ-ONLY: it removes, fetches and writes nothing)
# One line per linked tree whose tip is an ancestor of origin's default branch (origin/HEAD's target, else origin/main), tab separated:
#   <path> <row> <branch> <CLEAN|DIRTY|GONE> <LIVE|LIVE?|-> <what to do>
#   row    the folder under .../trees/rows/ the tree stands in, else "-"
#   state  DIRTY = it holds work git would lose (uncommitted, untracked, an ignored file that is not a cache, skip-worktree);
#          GONE = the folder is missing but git still lists it; CLEAN = none of that
#   LIVE   a running session's folder is in the tree (LIVE? = a session could not be read, so one may be)
#   last   a removable tree: the command that removes it (`bash scripts/work-tree-remove.sh <path>`); else why not
#          (EMPTY-NEW = a builder has not started in it, left alone; a live session; a recent file; DIRTY; ...)
# Last line: "work-trees-poll: N landed trees, R removable, K kept". Old trees outside .work/trees and nested ones both show. The main
# checkout never shows. The list is not key-controlled (it is useful before a project adopts the layout), but removing a detached tree needs work_layout: enforced (key off: it is listed and kept). It reads the local
# origin refs; run `git fetch origin` first for a fresh answer. Exit 0; 2 on a usage error or outside a git repository.
set -uo pipefail
# no git read here takes an optional index.lock in a tree a session may be using (git status would rewrite its index): set before the first git call
export GIT_OPTIONAL_LOCKS=0
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-builder-worktree.sh
. "$HERE/lib-builder-worktree.sh" || exit 2
[ $# -eq 0 ] || { echo "usage: bash scripts/work-trees-poll.sh   (no arguments; read-only)" >&2; exit 2; }
here=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "work-trees-poll: not inside a git repository" >&2; exit 2; }
main=$(bw_main_tree)
bw_load_rebuildable_dirs "$main"
_BW_DEFAULT_REF=$(bw_default_ref)   # origin's default branch, resolved once for every tree
# ONE read of the live sessions for every tree (blocker and LIVE column share it). A helper that fails leaves the cache unset: the LIVE
# column says LIVE? and the blocker fails closed per tree.
if command -v python3 >/dev/null 2>&1 && s=$(python3 -B "$HERE/live_session_cwds.py" 2>/dev/null); then _BW_SESSIONS_CACHE=$s; fi
def=$(bw_default_ref)
total=0; removable=0; kept=0
emit() {  # $1 path $2 branch $3 head
  local path=$1 br=$2 head=$3 row live what q
  git merge-base --is-ancestor "$head" "$def" 2>/dev/null || return 0   # a tip not on the default branch is not this list's business
  total=$((total + 1))
  row=-; case "$path" in */trees/rows/*/*) row=${path#*/trees/rows/}; row=${row%%/*} ;; esac
  bw_tree_verdict "$path" "$br" "$head" "$here"
  live=$(bw_live_in "$path")
  if [ -z "$BW_REASON" ]; then printf -v q '%q' "$path"; what="removable: bash scripts/work-tree-remove.sh $q"; removable=$((removable + 1))
  else what=$BW_REASON; kept=$((kept + 1)); fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$path" "$row" "$br" "$BW_STATE" "$live" "$what"
}
cur=""; br=""; head=""; first=1
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    "worktree "*) cur=${line#worktree }; br=""; head="" ;;
    "HEAD "*)     head=${line#HEAD } ;;
    "branch "*)   br=${line#branch refs/heads/} ;;
    detached)     br="(detached)" ;;
    "")           if [ -n "$cur" ]; then
                    if [ "$first" = 1 ]; then first=0; else emit "$cur" "$br" "$head"; fi
                  fi; cur="" ;;
  esac
done < <(git worktree list --porcelain 2>/dev/null; echo)
echo "work-trees-poll: $total landed trees, $removable removable, $kept kept"
