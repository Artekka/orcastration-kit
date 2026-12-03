#!/usr/bin/env bash
# Tests for scripts/worktree-discard.sh (+ lib-worktree-save.sh): the safe, reversible discard of a session's own worktree.
# Run: bash tests/worktree-discard.test.sh
# Safety: throwaway repos under mktemp; HOME and the save folder are temp; the "other session" is a sleep process killed by pid.
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; WD="$ROOT/scripts/worktree-discard.sh"
pass=0; fail=0; SANDBOXES=(); PIDS=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local p d; for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null || true; done; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }
old() { find "$1" -path "$1/.git" -prune -o -type f -exec touch -d '3 hours ago' {} + 2>/dev/null; }   # age every file past the idle window
# sandbox: SB/repo (main checkout) with a.txt b.txt .gitignore; SB/wt = a linked worktree on branch row
sandbox() {
  SB="$(mktemp -d)"; SANDBOXES+=("$SB"); mkdir -p "$SB/home" "$SB/saves"
  git init -q -b main "$SB/repo"
  printf 'one\ntwo\nthree\n' > "$SB/repo/a.txt"; echo b > "$SB/repo/b.txt"; printf 'node_modules/\nsecret.env\n' > "$SB/repo/.gitignore"
  G -C "$SB/repo" add -A; G -C "$SB/repo" commit -q -m seed
  G -C "$SB/repo" worktree add -q -b row "$SB/wt"; SB="$(cd "$SB" && pwd -P)"
  WT="$SB/wt"
}
wd() { RC=0; env HOME="$SB/home" KIT_DISCARD_SAVE_DIR="${SAVE:-$SB/saves}" bash "$WD" "$@" >"$SB/out" 2>"$SB/err" </dev/null || RC=$?; OUT="$(cat "$SB/out")"; ERR="$(cat "$SB/err")"; }
nsaves() { ls "$SB/saves" 2>/dev/null | wc -l; }

# usage / refusals
sandbox; wd; eq "D1 no args = exit 2" 2 "$RC"
sandbox; wd "$SB/repo"; eq "D2 the main checkout is refused" 2 "$RC"; has "D2 says main checkout" "main checkout" "$ERR"
sandbox; mkdir -p "$WT/sub"; wd "$WT/sub"; eq "D3 a subfolder is not a root" 2 "$RC"; has "D3 says root" "not the root" "$ERR"
sandbox; wd "$SB/nowhere"; eq "D4 no such folder" 2 "$RC"
sandbox; echo changed >> "$WT/a.txt"; old "$WT"
( cd "$WT" && exec sleep 300 ) & PIDS+=($!); sleep 0.3
wd "$WT"; eq "D5 another process inside = exit 2" 2 "$RC"; has "D5 says in use" "in use by another session" "$ERR"; eq "D5 nothing touched" "one two three changed" "$(tr '\n' ' ' < "$WT/a.txt" | sed 's/ $//')"; eq "D5 nothing saved" 0 "$(nsaves)"
sandbox; echo changed >> "$WT/a.txt"; old "$WT"; gd=$(git -C "$WT" rev-parse --absolute-git-dir); : > "$gd/MERGE_HEAD"
wd "$WT"; eq "D6 a merge in progress = exit 2" 2 "$RC"; has "D6 names it" "MERGE_HEAD" "$ERR"
sandbox; echo changed >> "$WT/a.txt"; old "$WT"; gd=$(git -C "$WT" rev-parse --absolute-git-dir); : > "$gd/BISECT_LOG"
wd "$WT"; eq "D7 a bisect in progress = exit 2" 2 "$RC"; has "D7 names it" "BISECT_LOG" "$ERR"
# a fresh edit is refused without --mine and allowed with it
sandbox; echo changed >> "$WT/a.txt"
wd "$WT"; eq "D8 a fresh file = exit 2" 2 "$RC"; has "D8 names the file" "a.txt" "$ERR"; has "D8 offers --mine" "--mine" "$ERR"; eq "D8 file kept" 4 "$(wc -l < "$WT/a.txt")"
wd --mine "$WT"; eq "D9 --mine discards" 0 "$RC"; eq "D9 a.txt back to HEAD" 3 "$(wc -l < "$WT/a.txt")"

# the full discard: tracked edit, staged edit, untracked file in a folder, an ignored file, a node_modules link
sandbox
echo two >> "$WT/a.txt"; echo staged >> "$WT/b.txt"; G -C "$WT" add b.txt; echo more >> "$WT/b.txt"   # b.txt: staged AND unstaged edits
mkdir -p "$WT/new/deep"; echo u1 > "$WT/new/deep/u.txt"; echo u2 > "$WT/top.txt"; echo SECRET > "$WT/secret.env"; mkdir -p "$WT/real_modules"; ln -s /nonexistent "$WT/node_modules"
old "$WT"
wd "$WT"; eq "D10 exit 0" 0 "$RC"
eq "D10 tracked files clean" "" "$(git -C "$WT" diff HEAD --name-only)"; eq "D10 index clean" "" "$(git -C "$WT" diff --cached --name-only)"
[ ! -e "$WT/top.txt" ] && [ ! -e "$WT/new" ] && ok || bad "D10 untracked files and the folder they emptied are gone"
eq "D10 ignored file untouched" "SECRET" "$(cat "$WT/secret.env")"; [ -L "$WT/node_modules" ] && ok || bad "D10 node_modules link was touched"
eq "D10 last line is the undo" 1 "$(tail -n1 "$SB/out" | grep -c '^worktree-discard: undo: ')"
sv=$(ls -d "$SB"/saves/*/); has "D10 manifest" "top.txt" "$(cat "$sv/SAVED.txt")"; [ -s "$sv/tracked.patch" ] && [ -s "$sv/staged.patch" ] && ok || bad "D10 both patches saved"
# the undo restores everything, including the staged version of b.txt
undo=$(tail -n1 "$SB/out" | sed 's/^worktree-discard: undo: //'); bash -c "$undo" >/dev/null 2>&1; eq "D11 undo exit" 0 "$?"
eq "D11 a.txt edit is back" 4 "$(wc -l < "$WT/a.txt")"; eq "D11 untracked is back" "u1" "$(cat "$WT/new/deep/u.txt")"
eq "D11 b.txt staged version is back in the index" "staged" "$(git -C "$WT" show :b.txt | sed -n 2p)"; eq "D11 b.txt working edit is back" "more" "$(tail -n1 "$WT/b.txt")"

# paths: only those are discarded
sandbox; echo x >> "$WT/a.txt"; echo y >> "$WT/b.txt"; echo z > "$WT/keep.txt"; old "$WT"
wd "$WT" -- a.txt; eq "D12 exit 0" 0 "$RC"; eq "D12 a.txt reverted" 3 "$(wc -l < "$WT/a.txt")"; eq "D12 b.txt kept" 2 "$(wc -l < "$WT/b.txt")"; [ -e "$WT/keep.txt" ] && ok || bad "D12 keep.txt removed"
wd "$WT" a.txt; eq "D13 paths need the -- separator" 2 "$RC"

# nothing to discard
sandbox; old "$WT"; wd "$WT"; eq "D14 clean tree exit 0" 0 "$RC"; has "D14 says nothing" "nothing to discard" "$OUT"; eq "D14 no save" 0 "$(nsaves)"

# a save that cannot be made discards nothing
sandbox; echo x >> "$WT/a.txt"; old "$WT"; : > "$SB/blocker"; SAVE="$SB/blocker/sub" wd "$WT"; unset SAVE
eq "D15 save failed = exit 1" 1 "$RC"; has "D15 says nothing discarded" "nothing was discarded" "$ERR"; eq "D15 edit kept" 4 "$(wc -l < "$WT/a.txt")"

# the read-back is real: a corrupted save discards nothing (the hook corrupts the save between the write and the read-back)
HK="$(mktemp -d)"; SANDBOXES+=("$HK")
printf '#!/usr/bin/env bash\n[ "$2" = patch ] && : > "$1/tracked.patch" && echo garbage > "$1/tracked.patch"\nexit 0\n' > "$HK/corrupt-patch.sh"
printf '#!/usr/bin/env bash\nif [ "$2" = copy ]; then f=$(find "$1/files" -type f | head -n1); echo CORRUPT >> "$f"; fi\nexit 0\n' > "$HK/corrupt-copy.sh"
chmod +x "$HK"/*.sh
sandbox; echo x >> "$WT/a.txt"; old "$WT"; WORKTREE_SAVE_HOOK="$HK/corrupt-patch.sh" wd "$WT"
eq "D16 a patch that does not read back = exit 1" 1 "$RC"; has "D16 says so" "did not read back" "$ERR"; eq "D16 edit kept" 4 "$(wc -l < "$WT/a.txt")"; eq "D16 no partial save left" 0 "$(nsaves)"
sandbox; echo u > "$WT/new.txt"; old "$WT"; WORKTREE_SAVE_HOOK="$HK/corrupt-copy.sh" wd "$WT"
eq "D17 a copy that does not read back = exit 1" 1 "$RC"; has "D17 says so" "did not read back" "$ERR"; [ -e "$WT/new.txt" ] && ok || bad "D17 the untracked file was deleted although its save was corrupt"
# a staged change on a file whose working copy equals HEAD is discarded too, and the undo works
sandbox; cp "$WT/b.txt" "$SB/b.orig"; echo staged >> "$WT/b.txt"; G -C "$WT" add b.txt; cp "$SB/b.orig" "$WT/b.txt"; old "$WT"
wd "$WT"; eq "D18 exit 0" 0 "$RC"; eq "D18 the index is clean" "" "$(git -C "$WT" diff --cached --name-only)"
undo=$(tail -n1 "$SB/out" | sed 's/^worktree-discard: undo: //'); bash -c "$undo" >/dev/null 2>&1; eq "D18 undo exit" 0 "$?"; eq "D18 the staged change is back" "b.txt" "$(git -C "$WT" diff --cached --name-only)"
# non-ASCII tracked names
sandbox; echo e > "$WT/é.txt"; G -C "$WT" add é.txt; G -C "$WT" commit -q -m e; echo more >> "$WT/é.txt"; G -C "$WT" add é.txt; old "$WT"
wd "$WT"; eq "D19 exit 0 with a non-ASCII name" 0 "$RC"; eq "D19 file reverted" 1 "$(wc -l < "$WT/é.txt")"; eq "D19 clean" "" "$(git -C "$WT" status --porcelain)"

echo "worktree-discard.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
