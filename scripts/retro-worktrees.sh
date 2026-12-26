#!/usr/bin/env bash
# A retiring session removes its MERGED worktrees (run by /retro, Step 4b). Ported from a project whose disk filled with
# hundreds of stale worktrees.
# Usage: scripts/retro-worktrees.sh --prefix <branch-prefix> [--dry-run]     (e.g. --prefix s5e307/)
#        scripts/retro-worktrees.sh --branch <whole branch name> [--dry-run]  (e.g. --branch seat/train-56: exactly that branch, so an
#        assembler's train tree goes without the prefix "seat/" matching other sessions' trees; --prefix and --branch exclude each other)
# Candidates: worktrees (git worktree list --porcelain) whose branch starts with the prefix. A tree whose tip is not an
# ancestor of origin/main is kept (its commits are not on main yet). The rest go through worktree_removal_blocker
# (scripts/lib-builder-worktree.sh, the check seat-merge.sh uses): clean, no non-rebuildable ignored file (node_modules, dist and
# the like, plus every folder the team block's `rebuildable_dirs:` lists, e.g. .godot), no commit beyond
# origin/main, no file changed in the last 30 min, no process cwd inside. Skipped silently: other prefixes, detached trees.
# The worktree this runs in is never removed. Never `--force`; branch refs stay, so no commit is lost.
# A tree whose branch has NO commit of its own (an empty worktree made ahead for the next builder) has a tip that is an ancestor
# of origin/main, so it reads as merged. It is kept while the worktree is younger than $RETRO_EMPTY_KEEP_HOURS (default 24); an
# older one is removed as before. "No commit of its own" = the branch's reflog holds no commit, cherry-pick, revert, merge, am or
# pull entry (a rebase of an empty branch adds none). The age is the mtime of the worktree admin folder's `commondir` file, which
# git writes once, when it makes the worktree. An age that cannot be read keeps the tree.
# --prefix is REQUIRED and may not be empty: an empty prefix would match every worktree on the host.
# One removed/kept line per candidate, then "retro-worktrees: removed N, kept M" (--dry-run: "would remove N, kept M").

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-builder-worktree.sh
. "$LIB/lib-builder-worktree.sh"

usage() { echo 'usage: scripts/retro-worktrees.sh --prefix <branch-prefix> | --branch <whole branch name> [--dry-run]' >&2; exit 2; }
prefix=""; have_prefix=0; branch=""; have_branch=0; dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) [ $# -ge 2 ] || usage; prefix=$2; have_prefix=1; shift 2 ;;
    --branch) [ $# -ge 2 ] || usage; branch=$2; have_branch=1; shift 2 ;;
    --dry-run) dry=1; shift ;;
    *) usage ;;
  esac
done
[ "$have_prefix" = 0 ] || [ "$have_branch" = 0 ] || { echo "retro-worktrees: --prefix and --branch exclude each other" >&2; exit 2; }
if [ "$have_branch" = 1 ]; then [ -n "$branch" ] || usage; else [ "$have_prefix" = 1 ] && [ -n "$prefix" ] || usage; fi
# A prefix without its closing slash would also match a longer session id (s5e30 matches s5e307/a): require the slash.
[ "$have_branch" = 1 ] || case "$prefix" in */) ;; *) echo "retro-worktrees: --prefix must end with / (e.g. s5e307/), or it can match another session's branches" >&2; exit 2 ;; esac

here=$(git rev-parse --show-toplevel) || exit 2
# The project's rebuildable cache folders (team block `rebuildable_dirs:`), read once here so a bad value warns once, not per tree.
bw_load_rebuildable_dirs "$(bw_main_tree)"
# One retry. A stale origin/main only makes fewer trees look merged, which is the safe direction.
git fetch origin >/dev/null 2>&1 || { sleep 2; git fetch origin >/dev/null 2>&1; } || echo "retro-worktrees: fetch failed; using the local origin/main" >&2

# the team key work_layout: enforced (lib-work.sh, only where the project installed it): key off = the retro below, as before
layout=0
if [ -r "$LIB/lib-work.sh" ] && ( . "$LIB/lib-work.sh" && work_layout_enforced ) 2>/dev/null; then layout=1; fi
removed=0; kept=0; verb=removed; [ "$dry" = 1 ] && verb="would remove"
handle() {  # $1 = path, $2 = branch
  local path=$1 br=$2 why err
  if [ -d "$path" ] && [ "$(cd "$path" && pwd -P)" = "$(cd "$here" && pwd -P)" ]; then
    echo "retro-worktrees: kept $path: it is the worktree this ran in"; kept=$((kept + 1)); return
  fi
  if [ "$layout" = 1 ]; then
    # work_layout: enforced: the seat removes a tree at the merge, not the session at its retro (Art, 2026-12-24). Nothing is removed here;
    # every tree is named for the seat with its state, landed or not (bash scripts/work-trees-poll.sh lists what the seat may remove).
    local lnd="not landed" st why2
    git merge-base --is-ancestor "refs/heads/$br" "$(bw_default_ref)" 2>/dev/null && lnd=landed
    why2=$(worktree_removal_blocker "$path" "$br" "$here")
    st=$(bw_state_of_reason "$why2")
    echo "retro-worktrees: kept $path: the seat removes it at the merge ($lnd, $st): tell the seat"; kept=$((kept + 1)); return
  fi
  if ! git merge-base --is-ancestor "refs/heads/$br" origin/main 2>/dev/null; then
    echo "retro-worktrees: kept $path: branch $br is not merged into origin/main"; kept=$((kept + 1)); return
  fi
  why=$(bw_empty_fresh_reason "$path" "$br")
  if [ -n "$why" ]; then echo "retro-worktrees: kept $path: $why"; kept=$((kept + 1)); return; fi
  why=$(worktree_removal_blocker "$path" "$br" "$here")
  if [ -n "$why" ]; then echo "retro-worktrees: kept $path: $why"; kept=$((kept + 1)); return; fi
  path=$(cd "$path" && pwd -P)
  if [ "$dry" = 1 ]; then echo "retro-worktrees: would remove $path"; removed=$((removed + 1)); return; fi
  if err=$(worktree_remove_clean "$path" 2>&1); then echo "retro-worktrees: removed $path"; removed=$((removed + 1))
  else echo "retro-worktrees: kept $path: git refused to remove it ($(printf '%s' "$err" | head -1))"; kept=$((kept + 1)); fi
}

cur=""
while IFS= read -r line; do
  case "$line" in
    "worktree "*) cur=${line#worktree } ;;
    "branch refs/heads/"*)
      b=${line#branch refs/heads/}
      if [ "$have_branch" = 1 ]; then [ "$b" = "$branch" ] && handle "$cur" "$b"; else case "$b" in "$prefix"*) handle "$cur" "$b" ;; esac; fi ;;
  esac
done < <(git worktree list --porcelain)
echo "retro-worktrees: $verb $removed, kept $kept"
