#!/usr/bin/env bash
# lib-worktree-save.sh (orcastration-kit): the save step of scripts/worktree-discard.sh (a session's own tree, before its edits are
# discarded). One patch of the tracked changes, read back with `git apply --check -R`, and a copy of each untracked file, read back
# with `diff -r`, plus a SAVED.txt manifest. Source it; it defines functions only.
# SAVE_PATHS (a bash array, optional): limits the patch to those pathspecs. Unset or empty = the whole tree.
SAVE_PATHS=("${SAVE_PATHS[@]+"${SAVE_PATHS[@]}"}")

# Test seam: WORKTREE_SAVE_HOOK is run as "<hook> <dest> patch|copy" right after the patch or a copy is written and BEFORE it is read
# back, so a test can corrupt the save and prove the read-back refuses it.
save_hook() { [ -z "${WORKTREE_SAVE_HOOK:-}" ] || "$WORKTREE_SAVE_HOOK" "$1" "$2" >/dev/null 2>&1 || true; }

# save_tree <path> <dest> <list>: writes and READS BACK the save. Prints a reason and returns 1 on any failure (nothing deleted).
save_tree() {
  local why
  # The folder is made with a plain mkdir (refused when it exists), so a failed save removes only what THIS run made: no partial
  # folder is left for the next run to add to (a rule the caller can rely on).
  mkdir -p -- "$(dirname -- "$2")" 2>/dev/null && mkdir -- "$2" 2>/dev/null || { echo "the save folder could not be made ($2)"; return 1; }
  if why=$(save_tree_into "$@"); then return 0; fi
  rm -rf -- "${2:?}"
  echo "$why (the partial save was removed)"; return 1
}
save_tree_into() {
  local path=$1 dest=$2 list=$3 gd f k e
  gd=$(git -C "$path" rev-parse --absolute-git-dir 2>/dev/null) || { echo "git could not read the tree"; return 1; }
  for f in MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD index.lock; do
    [ -e "$gd/$f" ] && { echo "it is in the middle of a git operation ($f)"; return 1; }
  done
  [ -z "$(git -C "$path" ls-files -u 2>/dev/null)" ] || { echo "it has unmerged paths"; return 1; }
  if grep -q '^T' <<<"$list"; then
    git -C "$path" diff HEAD --binary -- "${SAVE_PATHS[@]}" >"$dest/tracked.patch" 2>/dev/null || { echo "the patch could not be written"; return 1; }
    save_hook "$dest" patch
    # An empty patch is fine: the only edit is a staged one whose working copy equals HEAD (the caller saves staged.patch).
    if [ -s "$dest/tracked.patch" ]; then
      git -C "$path" apply --check -R --binary "$dest/tracked.patch" 2>/dev/null || { echo "the saved patch did not read back"; return 1; }
    else rm -f "$dest/tracked.patch"; fi
  fi
  while IFS=$'\t' read -r k e; do
    [ "$k" = E ] || continue
    e=${e%/}
    mkdir -p -- "$dest/files/$(dirname -- "$e")" 2>/dev/null && cp -a -- "$path/$e" "$dest/files/$e" 2>/dev/null \
      || { echo "$e could not be copied"; return 1; }
    save_hook "$dest" copy
    diff -r --no-dereference -q -- "$path/$e" "$dest/files/$e" >/dev/null 2>&1 || { echo "the copy of $e did not read back"; return 1; }
  done <<<"$list"
  { echo "tree: $path"; echo "branch: ${4:-(detached)}"; echo "head: $(git -C "$path" rev-parse HEAD 2>/dev/null)"; echo "saved: $(date '+%F %T %z')"
    printf '%s\n' "$list"; } >"$dest/SAVED.txt" || { echo "the manifest could not be written"; return 1; }
  return 0
}
