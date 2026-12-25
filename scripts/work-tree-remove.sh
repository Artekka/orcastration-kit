#!/usr/bin/env bash
# work-tree-remove.sh (orcastration-kit): the seat removes ONE work tree that scripts/work-trees-poll.sh listed as removable.
# Usage: bash scripts/work-tree-remove.sh [--dry-run] <tree path>        (run inside the project)
# The same verdict as the poll (bw_tree_verdict in scripts/lib-builder-worktree.sh), then `git worktree remove` (never --force) through
# worktree_remove_clean, then ONE line in the removal log (work-tree-removals.log in the kit state home: time, path, branch, tip, who =
# work-tree-remove). Refused, with one line and exit 2, nothing touched, no log line: a path git does not list for this project (a tree
# outside the project, a plain folder), the main checkout, the tree this ran in, a detached tree is refused unless work_layout: enforced (then it is judged by its HEAD and every commit of its HEAD reflog, and the nightly tree is refused), a tip not on origin's default branch
# (a branch that moved after the merge), an EMPTY-NEW tree, and everything worktree_removal_blocker refuses (tracked change, untracked
# file, an ignored file that is not a cache, a live session or process in it, a recent file, commits not on origin/main).
# --dry-run prints "would remove <path>" or the refusal and removes nothing. Exit 0 = removed (or would be), 2 = refused or bad call.
set -uo pipefail
# no git read here takes an optional index.lock in a tree a session may be using (git status would rewrite its index): set before the first git call
export GIT_OPTIONAL_LOCKS=0
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-builder-worktree.sh
. "$HERE/lib-builder-worktree.sh" || exit 2
usage() { echo "usage: bash scripts/work-tree-remove.sh [--dry-run] <tree path>" >&2; exit 2; }
dry=0; target=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1; shift ;;
    -*) usage ;;
    *) [ -z "$target" ] || usage; target=$1; shift ;;
  esac
done
[ -n "$target" ] || usage
refuse() { echo "work-tree-remove: refused $target: $1" >&2; exit 2; }
here=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "work-tree-remove: not inside a git repository" >&2; exit 2; }
main=$(bw_main_tree)
bw_load_rebuildable_dirs "$main"
_BW_DEFAULT_REF=$(bw_default_ref)   # origin's default branch, resolved once for every tree
rec=$(bw_tree_record "$target") || refuse "git does not list it as a work tree of this project"
br=${rec%%$'\t'*}; head=${rec#*$'\t'}
if [ -d "$target" ]; then phys=$(cd "$target" && pwd -P); else phys=$target; fi
mainp=$main; [ -d "$main" ] && mainp=$(cd "$main" && pwd -P)
[ "$phys" != "$mainp" ] || refuse "it is the main checkout"
[ "$phys" != "$here" ] || refuse "it is the tree this ran in"
if command -v python3 >/dev/null 2>&1 && s=$(python3 -B "$HERE/live_session_cwds.py" 2>/dev/null); then _BW_SESSIONS_CACHE=$s; fi
bw_tree_verdict "$phys" "$br" "$head" "$here"
[ -z "$BW_REASON" ] || refuse "$BW_REASON"
[ "$BW_STATE" = CLEAN ] || refuse "state is $BW_STATE"
if [ "$dry" = 1 ]; then echo "work-tree-remove: would remove $phys"; exit 0; fi
if err=$(bw_remove_logged "$phys" "$br" work-tree-remove 2>&1); then
  [ -z "$err" ] || echo "$err" >&2
  echo "work-tree-remove: removed $phys"
else refuse "git refused to remove it ($(printf '%s' "$err" | head -1))"; fi
