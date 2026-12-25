#!/usr/bin/env bash
# work-init.sh (orcastration-kit): a project adopts the work folder (.work/) in one step. Run it INSIDE the project's main checkout.
#   bash <kit>/scripts/work-init.sh [--dry-run] [--apply] [--refresh-old]
# Default = a dry run: it prints what it WOULD do and writes nothing. --apply writes. --refresh-old (with --apply) also replaces a project's
# own copy of a script when, and only when, the copy is tracked and clean in git AND equals a released kit version byte for byte
# (scripts/kit-copy-hashes.txt; every other differing copy is named with its reason and left alone).
# In order: 0. refuse a folder that is not a git MAIN checkout, a work root that is a file, or one that holds files this kit did not make
# (a `.work` of the project's own; the way out is the team key `work_root: <other folder>`).  1. make <root>/ with trees/{rows,trains,cloud},
# rows, seat, logs, archive and the marker <root>/.kit-work.  2. keep the engine out (Godot: <root>/.gdignore; the team key
# `work_engine_ignore: <file>, <file>` names more).  3. the ignore line `/<root>/` in <git dir>/info/exclude (shared by every tree, takes
# effect at once, protects `git clean -fd` in the main checkout) and in .gitignore (say each line added).  4. the scripts the layout needs.
# 5. a read-only report of the tool configs.  6. print the team key line for the OWNER.
# It NEVER: commits; writes the team key (turning the layout on is the owner's act); moves or removes anything; runs `git clean`; touches
# a tree, a row folder or any file that exists (except --refresh-old, as above); writes outside the project and its git dir.
# Idempotent: a second run changes nothing and says "nothing to change". A failed write stops the run (exit 1) and says what was written.
# Exit: 0 ok · 1 a write failed · 2 refused or a bad call.  Test seam: KIT_COPY_HASHES = another manifest file.
set -uo pipefail
unset CDPATH
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
apply=0; refresh=0
for a in "$@"; do
  case "$a" in
    --apply) apply=1 ;;
    --dry-run) apply=0 ;;
    --refresh-old) refresh=1 ;;
    *) echo "usage: bash work-init.sh [--dry-run] [--apply] [--refresh-old]" >&2; exit 2 ;;
  esac
done
[ "$refresh" = 0 ] || [ "$apply" = 1 ] || { echo "work-init: --refresh-old needs --apply" >&2; exit 2; }
refuse() { echo "work-init: refused: $1" >&2; exit 2; }
# shellcheck source=lib-work.sh
. "$KIT/scripts/lib-work.sh" || { echo "work-init: lib-work.sh is missing beside this script" >&2; exit 2; }

git rev-parse --git-dir >/dev/null 2>&1 || refuse "not inside a git repository"
[ "$(git rev-parse --is-bare-repository 2>/dev/null)" = false ] || refuse "this is a bare repository (run it in the project's main checkout)"
main="$(_work_main)" || refuse "the main checkout cannot be found"
top="$(cd "$(git rev-parse --show-toplevel)" && pwd -P)"
[ "$top" = "$main" ] || refuse "this is a linked work tree; run it in the project's main checkout ($main)"
conf="$main/docs/orchestration/ORCHESTRATION.md"
cfgval() { [ -f "$conf" ] || return 0; sed -n "s/^[[:space:]]*$1:[[:space:]]*//p" "$conf" | head -n1 | sed 's/[[:space:]]*#.*//; s/[[:space:]]*$//'; }
root="$(cd "$main" && work_root)" || refuse "the work root cannot be worked out"
inside=0; rel=""; case "$root" in "$main"/*) inside=1; rel="${root#"$main"/}" ;; esac
# the root must not hold ".." and, when it is written as a folder inside the project, must not RESOLVE outside it through a symlinked folder
case "/$root/" in */../*) refuse "work_root ($([ "$inside" = 1 ] && echo "$rel" || echo "$root")) holds '..': name a folder inside the project (nothing was touched)" ;; esac
if [ "$inside" = 1 ]; then
  _p="$root"; _rest=""
  while [ ! -e "$_p" ] && [ ! -L "$_p" ]; do _rest="/$(basename "$_p")$_rest"; _p="$(dirname "$_p")"; done
  if [ -d "$_p" ]; then   # a file or a dangling link at the root is refused below, with its own words
    _phys="$(cd "$_p" && pwd -P)"
    case "$_phys$_rest/" in "$main"/*) ;; *) refuse "work_root ($rel) resolves outside the project through a symlinked folder (to $_phys$_rest); nothing was touched" ;; esac
  fi
fi
show() { [ "$inside" = 1 ] && echo "${root#"$main"/}${1:+/$1}" || echo "$root${1:+/$1}"; }

# 0. the work root: free, empty, or ours
if [ -e "$root" ] || [ -L "$root" ]; then
  [ -d "$root" ] && [ ! -L "$root" ] || refuse "$root is not a folder (a project's own file or link); name another folder with the team key work_root: <folder> in docs/orchestration/ORCHESTRATION.md"
  if [ ! -f "$root/.kit-work" ] && [ -n "$(ls -A "$root" 2>/dev/null)" ]; then
    refuse "$root holds files not made by this kit (no .kit-work marker); nothing was touched. Name another folder with the team key work_root: <folder> in docs/orchestration/ORCHESTRATION.md"
  fi
fi
engine_extra="$(cfgval work_engine_ignore)"
extra_files=""
if [ -n "$engine_extra" ]; then
  IFS=',' read -r -a parts <<< "$engine_extra"
  for p in "${parts[@]}"; do
    p="$(printf '%s' "$p" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"; [ -n "$p" ] || continue
    case "$p" in */*|.|..|-*|*..*) refuse "work_engine_ignore: '$p' is not a plain file name (it is written inside the work folder, one name each)" ;; esac
    extra_files="$extra_files $p"
  done
fi

written=""; changes=0
note() { written="${written:+$written; }$1"; }
fail() { echo "work-init: FAILED at $1; written so far: ${written:-nothing}" >&2; exit 1; }
say() { if [ "$apply" = 1 ]; then echo "$1"; else echo "WOULD $1"; fi; }
if [ "$apply" = 1 ]; then echo "work-init: apply on $main"; else echo "work-init: dry run on $main (nothing is written; add --apply to write)"; fi

# 1. the marker FIRST (so a failed first run does not make the second run refuse: the folder is then ours), then the folders
if [ ! -f "$root/.kit-work" ]; then
  say "CREATE $(show .kit-work) (the marker: this folder was made by orcastration-kit work-init)"; changes=$((changes+1))
  if [ "$apply" = 1 ]; then
    mkdir -p "$root" && printf '%s\n' "made by orcastration-kit scripts/work-init.sh; holds the project's work trees, row folders, seat folders and logs" > "$root/.kit-work" || fail "CREATE $(show .kit-work)"
    note "CREATE $(show .kit-work)"
  fi
fi
mk() { [ -d "$root/$1" ] && return 0; say "MKDIR $(show "$1")"; changes=$((changes+1)); [ "$apply" = 1 ] || return 0; mkdir -p "$root/$1" || fail "MKDIR $(show "$1")"; note "MKDIR $(show "$1")"; }
for d in trees/rows trees/trains trees/cloud rows seat logs archive; do mk "$d"; done

# 2. keep the engine out of the work folder (before any tree stands)
mkignore() { [ -e "$root/$1" ] && return 0; say "CREATE $(show "$1") ($2)"; changes=$((changes+1)); [ "$apply" = 1 ] || return 0; mkdir -p "$root" && : > "$root/$1" || fail "CREATE $(show "$1")"; note "CREATE $(show "$1")"; }
[ -e "$main/project.godot" ] && mkignore .gdignore "Godot skips this folder"
for f in $extra_files; do mkignore "$f" "named by work_engine_ignore:"; done

# 3. the ignore line, in two places
if [ "$inside" = 1 ]; then
  line="/$rel/"; spell="^/?${rel//./\\.}/?"$'\r''?$'
  addline() { # <file> <label>
    local f="$1"; if [ -f "$f" ] && grep -qE "$spell" "$f"; then return 0; fi
    say "ADD the line $line to $2"; changes=$((changes+1))
    if [ -L "$f" ]; then
      [ "$apply" = 1 ] || { echo "NOTE the apply run would FAIL here: $f is a symlink and is never written through"; return 0; }
      fail "ADD $line to $2 ($f is a symlink; it is never written through, so nothing outside the project is written)"
    fi
    [ "$apply" = 1 ] || return 0
    mkdir -p "$(dirname "$f")" || fail "ADD $line to $2"
    local cr=""; [ -s "$f" ] && [ "$(head -n1 "$f" | tail -c2 | od -An -c | tr -d ' ')" = '\r\n' ] && cr=$'\r'   # keep the file's line ending
    { [ ! -s "$f" ] || [ -z "$(tail -c1 "$f")" ] || printf '%s\n' "$cr" >> "$f"; printf '%s%s\n' "$line" "$cr" >> "$f"; } || fail "ADD $line to $2"
    note "ADD $line to $2"
  }
  gitcommon="$(git rev-parse --path-format=absolute --git-common-dir)"
  addline "$gitcommon/info/exclude" "the git dir's info/exclude (all trees share it; works at once, no commit)"
  addline "$main/.gitignore" ".gitignore (commit it: git add .gitignore)"
else
  echo "NOTE the work folder $root is outside the project: no ignore line is needed"
fi

# 4. the scripts the layout needs, in the project's scripts/ folder
MAN="${KIT_COPY_HASHES:-$KIT/scripts/kit-copy-hashes.txt}"
need="lib-work.sh work-path.sh work-trees-poll.sh work-tree-remove.sh work-archive.sh lib-builder-worktree.sh lib-kit-home.sh live_session_cwds.py"
readers="seat-merge.sh retro-worktrees.sh nightly-main.sh"
sha() { sha256sum "$1" | cut -d' ' -f1; }
leftkey=""
for f in $need $readers; do
  src="$KIT/scripts/$f"; dst="$main/scripts/$f"; [ -f "$src" ] || continue
  if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
    case " $need " in *" $f "*) ;; *) continue ;; esac   # a reader script the project never copied is not created here
    say "CREATE scripts/$f"; changes=$((changes+1))
    if [ "$apply" = 1 ]; then
      mkdir -p "$main/scripts" && cp "$src" "$dst" || fail "CREATE scripts/$f"
      case "$f" in *.sh|*.py) chmod +x "$dst" 2>/dev/null ;; esac
      note "CREATE scripts/$f"
    fi
    continue
  fi
  if [ -L "$dst" ]; then echo "LEFT scripts/$f (a symlink: not touched)"; continue; fi
  if cmp -s "$src" "$dst"; then echo "SAME scripts/$f"; continue; fi
  h="$(sha "$dst")"
  if grep -qE "^$h  $f  " "$MAN" 2>/dev/null; then kind="kit-known old"; else kind="edited"; fi
  blocker=""
  if [ "$kind" = "kit-known old" ] && [ "$refresh" = 1 ]; then
    if [ "$(stat -c %h "$dst" 2>/dev/null)" != 1 ]; then blocker="hard-linked, another name shares it"
    elif ! git -C "$main" ls-files --error-unmatch -- "scripts/$f" >/dev/null 2>&1; then blocker="not tracked by git"
    elif ! git -C "$main" diff --quiet HEAD -- "scripts/$f" 2>/dev/null || ! git -C "$main" diff --cached --quiet -- "scripts/$f" 2>/dev/null; then blocker="it has an uncommitted change"
    fi
    if [ -z "$blocker" ]; then
      say "REFRESH scripts/$f (its bytes equal a released kit version; replaced by the kit's current copy)"; changes=$((changes+1))
      if [ "$apply" = 1 ]; then cat "$src" > "$dst" || fail "REFRESH scripts/$f"; note "REFRESH scripts/$f"; fi
      continue
    fi
  fi
  case "$f" in
    seat-merge.sh|retro-worktrees.sh|nightly-main.sh|lib-builder-worktree.sh|live_session_cwds.py|lib-work.sh|work-path.sh|work-trees-poll.sh|work-tree-remove.sh|work-archive.sh)
      tl=": the key will read as off for this script until it is updated" ; leftkey=1 ;;
    *) tl="" ;;
  esac
  if [ "$kind" = "edited" ]; then why="edited: its bytes match no kit release; merge the kit's copy by hand"
  elif [ -n "$blocker" ]; then why="kit-known old, not refreshed: $blocker"
  else why="kit-known old release; run with --apply --refresh-old to replace it"; fi
  echo "LEFT scripts/$f ($why)$tl"
done

# 5. the tool-config report (read only)
cfgs="$(cd "$main" && ls tsconfig*.json vitest.config.* vite.config.* jest.config.* eslint.config.* .eslintrc* .eslintignore .prettierignore .dockerignore 2>/dev/null)"
if [ -n "$cfgs" ]; then
  echo "tool configs (report only, from the tools' docs, not measured; nothing is changed). A tool that walks the repo folder also walks $(show) unless its config says otherwise:"
  for c in $cfgs; do
    if grep -q '\.work' "$main/$c" 2>/dev/null; then echo "  $c: names .work"; else echo "  $c: no .work in it (check its include / exclude / ignore list)"; fi
  done
fi

# 6. the key line (never written)
echo "KEY for the owner (this step never writes it; turning the layout on is the owner's act): add  work_layout: enforced  to the team block of docs/orchestration/ORCHESTRATION.md"
[ -z "$leftkey" ] || echo "NOTE at least one script above was left as it is: that script keeps reading the key as off until it is updated"
if [ "$changes" = 0 ]; then echo "work-init: nothing to change"
elif [ "$apply" = 1 ]; then echo "work-init: done; $changes change(s) written. Commit by explicit path (git add .gitignore scripts/...), the step never commits"
else echo "work-init: dry run done; $changes change(s) would be written"; fi
exit 0
