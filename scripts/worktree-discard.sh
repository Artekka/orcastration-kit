#!/usr/bin/env bash
# worktree-discard.sh (orcastration-kit): a safe, reversible discard of a session's OWN worktree.
# Usage: bash scripts/worktree-discard.sh [--mine] <tree> [-- <path>...]
#   <tree>   the root of a linked worktree of this repo (e.g. .worktrees/my-row)
#   <path>   discard only these pathspecs (relative to the tree); with none, the whole tree (tracked edits and untracked files)
#   --mine   the caller says the tree is its own: waives the recent-file check below (a session discarding its own fresh edits)
# Why: a discard written by hand (`git checkout -- <file>`, `git reset --hard`) can hit edits another session made in the same tree.
#   This script makes the discard safe: it refuses where it could hit another session's work, and it saves before it discards.
# Refused (exit 2, nothing touched, one line): a usage error; a path that is not the root of a worktree; the main checkout (other
#   sessions' work lives there); a tree in which another process has its cwd (this script's own ancestors do not count, so the
#   caller's shell may sit inside its own tree); a tree in the middle of a git operation (merge, rebase, cherry-pick, revert,
#   bisect, an index.lock) or with unmerged paths; and, without --mine, a tree with a file changed in the last
#   $WORKTREE_DISCARD_IDLE_MINUTES (default 30) minutes: a session that writes a tree by absolute path or `git -C` has no process
#   inside it, so a recent write is the only sign of it. The refusal names the newest file and its age.
# Saved first, read back, THEN discarded (scripts/lib-worktree-save.sh): the working tree against HEAD as tracked.patch (read back
#   with `git apply --check -R`), the index against HEAD as staged.patch (a partly staged file has a staged version that is in
#   neither the working tree nor HEAD; read back with `git apply --cached --check -R`), and each untracked FILE as a copy (read
#   back with `diff -r`), into "$KIT_DISCARD_SAVE_DIR" (default ~/.orcastration-kit/worktree-discards)/<tree>-<time>-<pid>/ with a
#   SAVED.txt manifest. A save that cannot be made or read back discards nothing (exit 1). Ignored files (.env, dist, node_modules),
#   also inside an untracked folder, and an untracked node_modules link are never saved or touched.
# Discard: the patch is applied in reverse to the files, the index entries of those paths go back to HEAD (`git reset -q -- <paths>`,
#   never --hard), the saved untracked files are deleted, and folders they leave empty are removed. A tree that is not clean for those
#   paths afterwards is exit 1 (e.g. a reverted .gitignore line uncovers a file it hid; that file was never touched).
# Last line, on EVERY exit after the save: "worktree-discard: undo: <command>": it applies tracked.patch to the files, staged.patch
#   to the index, and copies the untracked files back. An intent-to-add entry (`git add -N`) comes back untracked.
#   Exit 0 = discarded or nothing to discard.
# Not checked: a lease (a lease keeps a tree from REMOVAL; this script never removes a tree).
set -uo pipefail
export LC_ALL=C
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-kit-home.sh
. "$HERE/lib-kit-home.sh" || exit 2
# shellcheck source=lib-builder-worktree.sh
. "$HERE/lib-builder-worktree.sh" || exit 2

say() { echo "worktree-discard: $*"; }
refuse() { echo "worktree-discard: refused: $*" >&2; exit 2; }
usage() { sed -n '3,6p' "$0" | sed 's/^# //' >&2; exit 2; }

mine=0
[ "${1:-}" = "--mine" ] && { mine=1; shift; }
[ $# -ge 1 ] || usage
target=$1; shift
paths=()
if [ $# -gt 0 ]; then
  [ "$1" = "--" ] || usage
  shift
  [ $# -gt 0 ] || usage
  paths=("$@")
fi

tree=$( (cd "$target" 2>/dev/null && pwd -P) ) || refuse "$target is not the root of a worktree (no such folder)"
top=$(git -C "$tree" rev-parse --show-toplevel 2>/dev/null) || refuse "$tree is not the root of a worktree (not in a git repository)"
top=$( (cd "$top" && pwd -P) )
[ "$top" = "$tree" ] || refuse "$tree is not the root of a worktree (its root is $top)"
gd=$(git -C "$tree" rev-parse --path-format=absolute --git-dir 2>/dev/null) || refuse "git could not read $tree"
common=$(git -C "$tree" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || refuse "git could not read $tree"
[ "$(cd "$gd" && pwd -P)" != "$(cd "$common" && pwd -P)" ] || refuse "$tree is the main checkout (other sessions' work lives there)"
cd "$(dirname "$common")" || exit 2   # this script's own cwd is never inside the tree it discards

# This script's ancestors (the caller's shell, its Claude session) may sit inside the tree; any other process there is another session.
ancestors() {
  local p=$$ out="" pp
  while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null; do
    out="$out $p"
    pp=$(awk '{ sub(/^.*\) /, ""); print $2 }' "/proc/$p/stat" 2>/dev/null) || break
    p=$pp
  done
  printf '%s' "$out"
}
busy_reason() {  # a process with its cwd inside the tree, other than this script's ancestors
  local exempt cwdlink target pid
  exempt=$(ancestors)
  for cwdlink in /proc/[0-9]*/cwd; do
    target=$(readlink "$cwdlink" 2>/dev/null) || continue
    pid=$(basename "$(dirname "$cwdlink")")
    case " $exempt " in *" $pid "*) continue ;; esac
    case "$target" in "$tree"|"$tree"/*) echo "a process (pid $pid) has its cwd inside it"; return 0 ;; esac
  done
  return 0
}
busy=$(busy_reason)
[ -z "$busy" ] || refuse "$tree is in use by another session: $busy"
for f in MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG index.lock; do
  [ -e "$gd/$f" ] && refuse "$tree is in the middle of a git operation ($f)"
done
[ -z "$(git -C "$tree" ls-files -u 2>/dev/null)" ] || refuse "$tree has unmerged paths"

# What the discard takes: "T<TAB>file" per tracked edit, "E<TAB>file" per untracked file. Files one by one, never a collapsed folder,
# so an ignored file inside an untracked folder is never listed.
list=$(
  { git -C "$tree" -c core.quotePath=false diff --name-only HEAD -- "${paths[@]}"
    git -C "$tree" -c core.quotePath=false diff --cached --name-only -- "${paths[@]}"; } | awk '!seen[$0]++' | sed 's/^/T\t/'   # a staged change whose working copy equals HEAD counts too
  git -C "$tree" ls-files -z --others --exclude-standard -- "${paths[@]}" | while IFS= read -r -d '' e; do
    _bw_nm_link "$tree" "?? ${e%/}" && continue
    printf 'E\t%s\n' "$e"
  done
) || { echo "worktree-discard: git could not list the edits in $tree; nothing was discarded" >&2; exit 1; }
if [ -z "$list" ]; then say "nothing to discard in $tree${paths[*]:+ (paths: ${paths[*]})}"; exit 0; fi

# without --mine, a recent write anywhere in the tree (dependency and build output skipped) means someone may be working there.
if [ "$mine" = 0 ]; then
  idle="${WORKTREE_DISCARD_IDLE_MINUTES:-30}"
  newest=$(find "$tree" \( -name .git -o -name node_modules -o -name dist -o -name .turbo -o -name coverage \) -prune -o \
    -type f -mmin "-$idle" -printf '%T@\t%P\n' 2>/dev/null | sort -n | tail -1)
  if [ -n "$newest" ]; then
    age=$(( $(date +%s) - ${newest%%.*} ))
    refuse "$tree has a file changed in the last $idle min (${newest#*$'\t'}, changed $age s ago); if the tree is yours, run again with --mine"
  fi
fi

branch=$(git -C "$tree" symbolic-ref -q --short HEAD 2>/dev/null || true)
KH=$(kit_home) || exit 2
dest="${KIT_DISCARD_SAVE_DIR:-$KH/worktree-discards}/$(basename "$tree")-$(date +%Y%m%d-%H%M%S)-$$"
# shellcheck source=lib-worktree-save.sh
SAVE_PATHS=("${paths[@]+"${paths[@]}"}")
. "$HERE/lib-worktree-save.sh" || exit 2
if ! why=$(save_tree "$tree" "$dest" "$list" "$branch"); then
  echo "worktree-discard: the save failed, so nothing was discarded: $why" >&2; exit 1
fi
# the index against HEAD, so a partly staged file keeps its staged version. Empty = nothing staged (the file is removed).
if ! git -C "$tree" diff --cached --binary -- "${paths[@]}" >"$dest/staged.patch" 2>/dev/null \
  || { [ -s "$dest/staged.patch" ] && ! git -C "$tree" apply --cached --check -R --binary "$dest/staged.patch" 2>/dev/null; }; then
  rm -rf -- "${dest:?}"
  echo "worktree-discard: the save failed, so nothing was discarded: the staged patch did not read back" >&2; exit 1
fi
[ -s "$dest/staged.patch" ] || rm -f -- "$dest/staged.patch"

tracked=(); untracked=()
while IFS=$'\t' read -r k e; do
  case "$k" in T) tracked+=("$e") ;; E) untracked+=("${e%/}") ;; esac
done <<<"$list"

# the undo is known once the save is read back, and it prints on EVERY exit from here on (stdout, the last line).
q() { printf '%q' "$1"; }
undo=""
[ -f "$dest/tracked.patch" ] && undo="git -C $(q "$tree") apply --binary $(q "$dest/tracked.patch")"
[ -f "$dest/staged.patch" ] && undo="${undo:+$undo && }git -C $(q "$tree") apply --cached --binary $(q "$dest/staged.patch")"
[ ${#untracked[@]} -gt 0 ] && undo="${undo:+$undo && }cp -a $(q "$dest/files")/. $(q "$tree")/"
trap 'say "undo: $undo"' EXIT
if [ ${#tracked[@]} -gt 0 ]; then
  if [ -f "$dest/tracked.patch" ]; then
    git -C "$tree" apply -R --binary "$dest/tracked.patch" \
      || { echo "worktree-discard: the reverse patch did not apply; the tree is as it was; the save is in $dest" >&2; exit 1; }
  fi
  git -C "$tree" reset -q -- "${tracked[@]}" 2>/dev/null \
    || { echo "worktree-discard: the index could not be reset for the tracked paths; the save is in $dest" >&2; exit 1; }
fi
for e in "${untracked[@]+"${untracked[@]}"}"; do
  rm -f -- "${tree:?}/$e" || { echo "worktree-discard: $e could not be deleted; the save is in $dest" >&2; exit 1; }
  d=$(dirname -- "$e")
  while [ "$d" != "." ] && rmdir -- "$tree/$d" 2>/dev/null; do d=$(dirname -- "$d"); done   # only folders it left empty
done

left=$( {
  git -C "$tree" -c core.quotePath=false diff --name-only HEAD -- "${paths[@]}"
  git -C "$tree" -c core.quotePath=false diff --cached --name-only -- "${paths[@]}"
  git -C "$tree" ls-files -z --others --exclude-standard -- "${paths[@]}" | while IFS= read -r -d '' e; do
    _bw_nm_link "$tree" "?? ${e%/}" || printf '%s\n' "$e"
  done
} 2>&1)
[ -z "$left" ] || { echo "worktree-discard: still not clean after the discard: $(printf '%s' "$left" | tr '\n' ' '); the save is in $dest" >&2; exit 1; }

say "discarded ${#tracked[@]} tracked and ${#untracked[@]} untracked in $tree; saved to $dest"
