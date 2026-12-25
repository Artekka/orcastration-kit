#!/usr/bin/env bash
# Tests for the team block's `rebuildable_dirs: <folder>, <folder>` key: cache folders (a Godot project's .godot, say) that
# scripts/retro-worktrees.sh and scripts/disk-sweep.sh treat as rebuildable output, like node_modules, so a clean, merged,
# idle tree that holds only such a folder is removed. The reader and the matcher live in scripts/lib-builder-worktree.sh.
# Run: bash tests/rebuildable-dirs.test.sh
# Safety: every repo is a throwaway under mktemp (a bare "origin" plus a clone); HOME, the kit state folder, the temp folder and
# the report folder are temp; `df` and `docker` are FAKE, so no real disk or container is read or touched. No network, no tmux.
set -u
unset TMUX TMUX_PANE KIT_SWEEP_SCRATCH KIT_SWEEP_AUTO KIT_SWEEP_LAUNCH KIT_SWEEP_CRON_SWEEP KIT_GATE_MIN_FREE_GB KIT_SWEEP_FLOOR_GB
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RW="$ROOT/scripts/retro-worktrees.sh"; DS="$ROOT/scripts/disk-sweep.sh"; LIB="$ROOT/scripts/lib-builder-worktree.sh"
pass=0; fail=0; SANDBOXES=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local d; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do chmod -R u+w "$d" 2>/dev/null; rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }
TMP="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$TMP")
FDF="$TMP/fakedf"
printf '#!/usr/bin/env bash\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "fake 999999999 1 $(( 100 * 1024 * 1024 )) 40%% /"\n' > "$FDF"; chmod +x "$FDF"
NODOCKER="$TMP/no-such-docker"

# sandbox: SB/origin.git (bare), SB/work (the main checkout), SB/home, SB/tmp, SB/reports. The seed commit tracks sub/keep.txt so a
# nested ignored folder shows up as `sub/<name>/` (a folder that holds only ignored files shows as `sub/` instead).
sandbox() {
  SB="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$SB")
  git init -q --bare -b main "$SB/origin.git"
  git clone -q "$SB/origin.git" "$SB/work" 2>/dev/null; G -C "$SB/work" checkout -q -b main
  mkdir -p "$SB/work/sub"; echo hi > "$SB/work/README.md"; echo k > "$SB/work/sub/keep.txt"
  G -C "$SB/work" add README.md sub/keep.txt; G -C "$SB/work" commit -q -m seed; G -C "$SB/work" push -q origin main
  G -C "$SB/work" fetch -q origin
  mkdir -p "$SB/home" "$SB/tmp" "$SB/reports"
}
# team <text>: the project's team block, as the MAIN checkout holds it (untracked there, so no tree carries a copy)
team() { mkdir -p "$SB/work/docs/orchestration"; printf '%s\n' "$1" > "$SB/work/docs/orchestration/ORCHESTRATION.md"; }
exclude() { printf '%s\n' "$1" >> "$SB/work/.git/info/exclude"; }
age() { find "$1" -exec touch -h -d "$2 days ago" {} + 2>/dev/null; }
# tree NAME [MERGED=1] [DAYS=3]: a worktree on a new branch NAME at origin/main; MERGED=1 also lands one commit of it on origin/main.
tree() {
  local path="$SB/${1//\//-}"
  G -C "$SB/work" worktree add -q -b "$1" "$path" origin/main
  if [ "${2:-1}" = 1 ]; then
    echo x > "$path/${1//\//-}.txt"; G -C "$path" add . ; G -C "$path" commit -q -m "feat: $1"
    G -C "$path" push -q origin "$1:main"; G -C "$SB/work" fetch -q origin
  fi
  TREE="$path"
}
# cache DIR NAME...: ignored cache content under each NAME inside DIR, then every file ages 3 days (the blocker's recent-file check
# does not skip these folders)
cache() { local d=$1 n; shift; for n in "$@"; do mkdir -p "$d/$n"; echo c > "$d/$n/f.bin"; done; age "$d" 3; }
rw() { (cd "$SB/work" && bash "$RW" --prefix "$1" 2>&1; echo "rc=$?"); }
ds() { (cd "$SB/work" && env HOME="$SB/home" KIT_SWEEP_TMP="$SB/tmp" KIT_SWEEP_DOCKER="$NODOCKER" KIT_SWEEP_DF="$FDF" KIT_SWEEP_REPORT_DIR="$SB/reports" bash "$DS" --repo "$SB/work" "$@" 2>&1; echo "rc=$?"); }
there() { if [ -e "$2" ]; then ok; else bad "$1 (missing: $2)"; fi; }
gone() { if [ ! -e "$2" ]; then ok; else bad "$1 (still there: $2)"; fi; }

# ── A. the reader: bw_load_rebuildable_dirs <main checkout> sets _BW_RBD (one name a line) and warns on stderr ──────────────────
load() {  # <team block text> -> "<names joined by comma>|<warning or ->"
  local d; d="$(mktemp -d)"; SANDBOXES+=("$d"); mkdir -p "$d/docs/orchestration"; printf '%s\n' "$1" > "$d/docs/orchestration/ORCHESTRATION.md"
  ( . "$LIB"; bw_load_rebuildable_dirs "$d" 2>"$d/err"; w=$(head -n1 "$d/err"); n=$(printf '%s' "${_BW_RBD-}" | paste -sd, -)
    printf '%s|%s' "$n" "${w:--}" )
}
eq "no key: empty list, no warning" "|-" "$(load $'team:\n  seat: Orca')"
eq "one folder" ".godot|-" "$(load $'team:\n  rebuildable_dirs: .godot')"
eq "a list, with spaces" ".godot,.import|-" "$(load $'team:\n  rebuildable_dirs:   .godot ,  .import')"
eq "a trailing comment" ".godot,.import|-" "$(load $'team:\n  rebuildable_dirs: .godot, .import    # Godot caches')"
eq "an indented key inside the block" "__pycache__|-" "$(load $'team:\n    rebuildable_dirs: __pycache__')"
eq "a commented-out key is no key" "|-" "$(load $'team:\n  # rebuildable_dirs: .godot')"
eq "the first key wins" ".godot|-" "$(load $'team:\n  rebuildable_dirs: .godot\n  rebuildable_dirs: .import')"
eq "an empty value is an empty list, no warning" "|-" "$(load $'team:\n  rebuildable_dirs:')"
eq "a CRLF file reads the same" ".godot|-" "$(load $'team:\r\n  rebuildable_dirs: .godot\r')"
for v in ".godot, /abs" "a/b" "../x" ".." "." "*.cache" ".godot,,.import" ".godot, " "has space" "-x" ".git" 'q"uote' 'back\slash' ".godot, [ab]" "a?b"; do
  r="$(load "team:
  rebuildable_dirs: $v")"
  case "$r" in "|rebuildable_dirs"*) ok ;; *) bad "bad value '$v': want an empty list plus a warning starting 'rebuildable_dirs', got: $r" ;; esac
done
# no main checkout file at all: no key, no warning, no crash
eq "no ORCHESTRATION.md: empty list, no warning" "" "$( ( . "$LIB"; bw_load_rebuildable_dirs "$TMP/none" 2>&1; printf '%s' "${_BW_RBD-}" | paste -sd, - ) )"

# ── B. scripts/retro-worktrees.sh ───────────────────────────────────────────────────────────────────────────────────────────────
# without the key a tree that holds only a .godot cache is kept (the behavior every project had before)
sandbox; exclude '.godot/'; tree s2/a; cache "$TREE" .godot; a="$TREE"
out="$(rw s2/)"; has "no key: an ignored .godot keeps the tree" "ignored file that is not rebuildable output (.godot/)" "$out"; there "no key: the .godot folder stays" "$a/.godot/f.bin"
# with the key the same tree goes; the branch stays
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; cache "$TREE" .godot; a="$TREE"
out="$(rw s2/)"; has "the key: a clean, merged, idle tree with only .godot is removed" "retro-worktrees: removed $a" "$out"; has "the summary" "removed 1, kept 0" "$out"
gone "the key: the tree folder is gone" "$a"; [ -n "$(git -C "$SB/work" branch --list 's2/a')" ] && ok || bad "the branch ref was deleted (it must stay)"
# a nested folder of that name
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; cache "$TREE/sub" .godot; age "$TREE" 3; a="$TREE"
out="$(rw s2/)"; has "a nested sub/.godot is rebuildable too" "removed $a" "$out"
# two folders in the list
sandbox; exclude $'.godot/\n.import/'; team $'team:\n  rebuildable_dirs: .godot, .import   # Godot'; tree s2/a; cache "$TREE" .godot .import; a="$TREE"
out="$(rw s2/)"; has "a list: both folders are rebuildable" "removed $a" "$out"
# any OTHER ignored file still keeps the tree
sandbox; exclude $'.godot/\n.env'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; cache "$TREE" .godot; echo 'T=x' > "$TREE/.env"; age "$TREE" 3; a="$TREE"
out="$(rw s2/)"; has "another ignored file keeps the tree" "ignored file that is not rebuildable output (.env)" "$out"; there "the .env stays" "$a/.env"
# names that only look like a listed one are not it: a longer name, a suffix, a plain FILE of that name
for pat in '.godotx/' 'my.godot/'; do
  sandbox; exclude "$pat"; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; cache "$TREE" "${pat%/}"; a="$TREE"
  out="$(rw s2/)"; has "$pat is not .godot: the tree stays" "ignored file that is not rebuildable output" "$out"; there "$pat: the folder stays" "$a/${pat%/}/f.bin"
done
sandbox; exclude '/.godot'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; echo c > "$TREE/.godot"; age "$TREE" 3; a="$TREE"
out="$(rw s2/)"; has "an ignored FILE named .godot is not a folder: the tree stays" "ignored file that is not rebuildable output (.godot)" "$out"; there "the .godot file stays" "$a/.godot"
# tracked work and unmerged commits keep the tree whatever the key says
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; cache "$TREE" .godot; echo more >> "$TREE/README.md"; a="$TREE"
out="$(rw s2/)"; has "a tracked change keeps the tree" "uncommitted or untracked files" "$out"; there "the edited tree stays" "$a/.godot/f.bin"
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; cache "$TREE" .godot; echo n > "$TREE/new.txt"; a="$TREE"
out="$(rw s2/)"; has "an untracked file keeps the tree" "uncommitted or untracked files" "$out"; there "the tree with a new file stays" "$a/new.txt"
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a 0; echo y > "$TREE/y.txt"; G -C "$TREE" add y.txt; G -C "$TREE" commit -q -m "unmerged"; cache "$TREE" .godot; a="$TREE"
out="$(rw s2/)"; has "an unmerged commit keeps the tree" "not merged into origin/main" "$out"; there "the unmerged tree stays" "$a/y.txt"
# a commit that is not on origin/main but sits on a merged-looking branch is caught by the shared blocker too
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: .godot'; tree s2/a; echo y > "$TREE/y.txt"; G -C "$TREE" add y.txt; G -C "$TREE" commit -q -m "local only"; cache "$TREE" .godot; a="$TREE"
out="$(cd "$SB/work" && . "$LIB" && bw_load_rebuildable_dirs "$SB/work" && worktree_removal_blocker "$a" s2/a "" 2>&1)"; has "the blocker: commits not on origin/main keep the tree" "not on origin/main" "$out"
# a bad value is loud and keeps the old behavior (nothing is rebuildable): the tree stays
for v in ".godot, /abs" "a/b" "../x" "*.cache" ".godot,,.import"; do
  sandbox; exclude '.godot/'; team "team:
  rebuildable_dirs: $v"; tree s2/a; cache "$TREE" .godot; a="$TREE"
  out="$(rw s2/)"; has "bad value '$v': one warning line names the key" "rebuildable_dirs" "$out"; has "bad value '$v': the tree stays" "kept $a" "$out"; there "bad value '$v': the cache stays" "$a/.godot/f.bin"
done
# the warning is not repeated per tree
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: a/b'; tree s2/a; cache "$TREE" .godot; tree s2/b; cache "$TREE" .godot
out="$(rw s2/)"; eq "a bad key warns ONCE for two trees" "1" "$(printf '%s\n' "$out" | grep -c 'rebuildable_dirs')"
# a commented-out key changes nothing
sandbox; exclude '.godot/'; team $'team:\n  # rebuildable_dirs: .godot'; tree s2/a; cache "$TREE" .godot; a="$TREE"
out="$(rw s2/)"; has "a commented-out key is no key" "kept $a" "$out"

# ── C. scripts/disk-sweep.sh ────────────────────────────────────────────────────────────────────────────────────────────────────
sandbox; exclude '.godot/'; tree s3/a; cache "$TREE" .godot; a="$TREE"
out="$(ds --apply)"; has "sweep, no key: an ignored .godot keeps a 3-day tree" "ignored file that is not rebuildable output" "$out"; there "sweep, no key: the tree stays" "$a/.godot/f.bin"
sandbox; exclude '.godot/'; team $'team:\n  rebuildable_dirs: .godot'; tree s3/a; cache "$TREE" .godot; a="$TREE"
out="$(ds --apply)"; has "sweep, the key: a merged, clean, idle tree with only .godot is removed" "removed $a" "$out"; gone "sweep, the key: the tree is gone" "$a"
[ -n "$(git -C "$SB/work" branch --list 's3/a')" ] && ok || bad "sweep: the branch ref was deleted (it must stay)"
# a dirty idle tree is SAVED; the listed cache folder is not part of the save (it rebuilds), the other work is
sandbox; exclude $'.godot/\n.env'; team $'team:\n  rebuildable_dirs: .godot'; tree s3/a; echo new > "$TREE/new.txt"; echo 'T=x' > "$TREE/.env"; cache "$TREE" .godot; a="$TREE"; age "$a" 15
out="$(ds --apply)"; has "sweep: a dirty tree with a listed cache is saved" "saved $a" "$out"; gone "sweep: the saved tree is removed" "$a"
sv="$(find "$SB/home/.orcastration-kit/disk-sweep/saved" -mindepth 2 -maxdepth 2 -type d -name 's3-a-*' | head -1)"
tl="$(tar -tf "$sv/files.tar" 2>/dev/null)"; has "sweep: the save holds the untracked file" "new.txt" "$tl"; has "sweep: the save holds the ignored .env" ".env" "$tl"
hasnt "sweep: the save leaves the listed cache out" ".godot" "$tl"
sandbox; exclude '.godot/'; tree s3/a; echo new > "$TREE/new.txt"; cache "$TREE" .godot; a="$TREE"; age "$a" 15
out="$(ds --apply)"; has "sweep, no key: without the key the cache goes into the save" "saved $a" "$out"
sv="$(find "$SB/home/.orcastration-kit/disk-sweep/saved" -mindepth 2 -maxdepth 2 -type d -name 's3-a-*' | head -1)"
has "sweep, no key: the tar holds .godot" ".godot" "$(tar -tf "$sv/files.tar" 2>/dev/null)"

# ── D. pins: the docs name the key ──────────────────────────────────────────────────────────────────────────────────────────────
grep -q 'rebuildable_dirs' "$ROOT/templates/ORCHESTRATION.md" && ok || bad "templates/ORCHESTRATION.md does not document rebuildable_dirs"
grep -q 'rebuildable_dirs' "$ROOT/README.md" && ok || bad "README.md does not name rebuildable_dirs"
grep -q 'rebuildable_dirs' "$ROOT/CHANGELOG.md" && ok || bad "CHANGELOG.md does not name rebuildable_dirs"
grep -q 'bw_load_rebuildable_dirs' "$ROOT/scripts/retro-worktrees.sh" && ok || bad "retro-worktrees.sh does not load the key once (the warning would repeat per tree)"
grep -q 'bw_load_rebuildable_dirs' "$ROOT/scripts/disk-sweep.sh" && ok || bad "disk-sweep.sh does not load the key"

echo "rebuildable-dirs: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
