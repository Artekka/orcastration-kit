#!/usr/bin/env bash
# Tests for the adoption step of the project work folder (work folder row, piece 5): scripts/work-init.sh (dry run by default, --apply to
# write, --refresh-old), scripts/kit-copy-hashes.sh (the manifest of released script copies), the install lists, the README text.
# Fixtures only: fake HOME, throwaway repos under one temp dir; nothing outside it is touched, no plugin variable is set.
# Run: bash tests/work-init.test.sh
set -u
unset TMUX TMUX_PANE KIT_WORK_ROOT CLAUDE_PLUGIN_ROOT CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR KIT_COPY_HASHES ALLOW_WORK_LAYOUT
ROOT="${KIT_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
WI="$ROOT/scripts/work-init.sh"; CH="$ROOT/scripts/kit-copy-hashes.sh"
TMP="$(mktemp -d)"; trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export HOME="$TMP/home"; mkdir -p "$HOME"
pass=0; fail=0
ok()    { pass=$((pass+1)); }
bad()   { fail=$((fail+1)); echo "FAIL $*"; }
eq()    { [ "$2" = "$3" ] && ok || bad "$1: want [$2] got [$3]"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
G() { git "$@" >/dev/null 2>&1; }
# snap <dir>: every file's bytes and mtime plus the folder list (the proof that a run changed nothing)
snap() { ( cd "$1" && find . -path ./.git -prune -o -print0 | LC_ALL=C sort -z | xargs -0 stat -c '%n %F %s %Y' 2>/dev/null; cd "$(git -C "$1" rev-parse --git-common-dir)" && cat info/exclude 2>/dev/null ) | sha256sum | cut -d' ' -f1; }

# proj <name>: SB/<name>.git (bare), SB/<name> (main checkout on main, pushed, with an ORCHESTRATION.md), PD = its physical path.
proj() {
  local n="$1"
  rm -rf "$TMP/$n" "$TMP/$n.git"
  git init -q --bare -b main "$TMP/$n.git"; git clone -q "$TMP/$n.git" "$TMP/$n" 2>/dev/null; G -C "$TMP/$n" checkout -q -b main
  mkdir -p "$TMP/$n/docs/orchestration" "$TMP/$n/scripts"
  printf 'seat_merge:\n  check: unit | * | echo unit ok\n' > "$TMP/$n/docs/orchestration/ORCHESTRATION.md"
  echo base > "$TMP/$n/f.txt"
  G -C "$TMP/$n" add -A; G -C "$TMP/$n" commit -q -m seed; G -C "$TMP/$n" push -q origin main
  PD="$(cd "$TMP/$n" && pwd -P)"
}
# wi <dir> <args...>: run the step inside <dir> -> RC OUT
wi() { local d="$1"; shift; RC=0; OUT="$(cd "$d" && bash "$WI" "$@" 2>&1)" || RC=$?; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
FOUR="lib-work.sh work-path.sh work-trees-poll.sh work-tree-remove.sh"

# ---- R. refusals: exit 2, nothing touched, one named reason
proj r1; s0="$(snap "$PD")"
mkdir "$TMP/notgit"; wi "$TMP/notgit" --apply; eq "R1 not a git repository: exit 2" 2 "$RC"; has "R1 says why" "not inside a git repository" "$OUT"
G -C "$PD" worktree add -q "$TMP/r1-linked" -b side; wi "$TMP/r1-linked" --apply; eq "R2 a linked tree: exit 2" 2 "$RC"; has "R2 says why" "main checkout" "$OUT"
[ ! -e "$TMP/r1-linked/.work" ] && ok || bad "R2 a .work appeared in the linked tree"
git init -q --bare "$TMP/bare.git"; wi "$TMP/bare.git" --apply; eq "R3 a bare repository: exit 2" 2 "$RC"
s1="$(snap "$PD")"; eq "R4 the refusals changed nothing in the project" "$s0" "$s1"
proj r2; : > "$PD/.work"; wi "$PD" --apply; eq "R5 .work is a file: exit 2" 2 "$RC"; has "R5 names it" ".work" "$OUT"; has "R5 says it is not a folder" "not a folder" "$OUT"; has "R5 names the key way out" "work_root:" "$OUT"
rm -f "$PD/.work"; mkdir "$PD/.work"; echo mine > "$PD/.work/notes.txt"; s0="$(snap "$PD")"
wi "$PD" --apply; eq "R6 .work with a foreign file: exit 2" 2 "$RC"; has "R6 says foreign" "not made by this kit" "$OUT"
eq "R6 nothing touched" "$s0" "$(snap "$PD")"; eq "R6 the foreign file stays" "mine" "$(cat "$PD/.work/notes.txt")"
rm -f "$PD/.work/notes.txt"; wi "$PD" --apply; eq "R7 an EMPTY .work folder is taken: exit 0" 0 "$RC"; [ -f "$PD/.work/.kit-work" ] && ok || bad "R7 no marker"

# ---- D. dry run (the default) writes nothing and says what it would do
proj d1; s0="$(snap "$PD")"; wi "$PD"; eq "D1 default run: exit 0" 0 "$RC"; eq "D1 changed nothing" "$s0" "$(snap "$PD")"
has "D1 says dry run" "dry run" "$OUT"; has "D1 would make the folder" "WOULD" "$OUT"; has "D1 names --apply" "--apply" "$OUT"
[ ! -e "$PD/.work" ] && ok || bad "D1 .work exists after a dry run"
wi "$PD" --dry-run; eq "D2 --dry-run is accepted: exit 0" 0 "$RC"; eq "D2 changed nothing" "$s0" "$(snap "$PD")"

# ---- A. --apply: folders, marker, ignore lines (each said), engine ignore, scripts, key line printed and never written
proj a1; printf 'node_modules/\n' > "$PD/.gitignore"; G -C "$PD" add .gitignore; G -C "$PD" commit -q -m gi
before_log="$(git -C "$PD" rev-list --count HEAD)"; before_key="$(sha "$PD/docs/orchestration/ORCHESTRATION.md")"
wi "$PD" --apply; eq "A1 apply: exit 0" 0 "$RC"
for d in trees/rows trees/trains trees/cloud rows seat logs archive; do [ -d "$PD/.work/$d" ] && ok || bad "A1 no folder .work/$d"; done
[ -f "$PD/.work/.kit-work" ] && ok || bad "A1 no marker"
eq "A2 info/exclude holds /.work/" "1" "$(grep -cxF '/.work/' "$PD/.git/info/exclude")"
eq "A2 .gitignore holds /.work/ and keeps node_modules/" "2" "$(grep -cxE '/\.work/|node_modules/' "$PD/.gitignore")"
has "A2 says each line it added (exclude)" "info/exclude" "$OUT"; has "A2 says each line it added (gitignore)" ".gitignore" "$OUT"
git -C "$PD" check-ignore -q .work/trees && ok || bad "A2 git does not treat .work as ignored"
eq "A3 no .gdignore without project.godot" "0" "$([ -e "$PD/.work/.gdignore" ] && echo 1 || echo 0)"
eq "A4 never commits" "$before_log" "$(git -C "$PD" rev-list --count HEAD)"
eq "A4 never writes the key (overlay bytes)" "$before_key" "$(sha "$PD/docs/orchestration/ORCHESTRATION.md")"
has "A5 prints the key line" "work_layout: enforced" "$OUT"; has "A5 says it is the owner's act" "owner" "$OUT"
for f in $FOUR lib-builder-worktree.sh lib-kit-home.sh live_session_cwds.py; do [ -f "$PD/scripts/$f" ] && ok || bad "A6 scripts/$f not created"; done
for f in $FOUR; do [ -x "$PD/scripts/$f" ] && ok || bad "A6 scripts/$f is not executable"; done
eq "A6 the copies are the kit's bytes" "$(sha "$ROOT/scripts/work-path.sh")" "$(sha "$PD/scripts/work-path.sh")"
# idempotent: a second apply changes no byte, no mtime, and says so
s1="$(snap "$PD")"; sleep 1; wi "$PD" --apply; eq "A7 second apply: exit 0" 0 "$RC"; has "A7 says nothing to change" "nothing to change" "$OUT"
eq "A7 no byte or mtime changed" "$s1" "$(snap "$PD")"; eq "A7 no second ignore line" "1" "$(grep -cxF '/.work/' "$PD/.git/info/exclude")"
# an ignore line already there (the old spelling) is not doubled
proj a2; printf '.work/\n' > "$PD/.gitignore"; G -C "$PD" add .gitignore; G -C "$PD" commit -q -m gi
wi "$PD" --apply; eq "A8 a project that already ignores .work/: .gitignore keeps one line" "1" "$(grep -cE '^/?\.work/?$' "$PD/.gitignore")"
# Godot and the engine-ignore key
proj g1; : > "$PD/project.godot"; wi "$PD" --apply; eq "G1 project.godot: .work/.gdignore made" "1" "$([ -f "$PD/.work/.gdignore" ] && echo 1 || echo 0)"; has "G1 says it" ".gdignore" "$OUT"
proj g2; printf 'team:\n  work_engine_ignore: .ignore-me, .also\n' >> "$PD/docs/orchestration/ORCHESTRATION.md"; wi "$PD" --apply
eq "G2 the key names two more files" "2" "$(ls "$PD/.work/.ignore-me" "$PD/.work/.also" 2>/dev/null | wc -l | tr -d ' ')"
proj g3; printf 'team:\n  work_engine_ignore: ../escape\n' >> "$PD/docs/orchestration/ORCHESTRATION.md"; s0="$(snap "$PD")"; wi "$PD" --apply
eq "G3 a path in the key is refused: exit 2" 2 "$RC"; eq "G3 nothing written" "$s0" "$(snap "$PD")"

# ---- S. the project's own copies: never overwritten without the rule; named with the reason; the key reads off until updated
manifest="$TMP/manifest.txt"; cp "$ROOT/scripts/kit-copy-hashes.txt" "$manifest" 2>/dev/null || : > "$manifest"
mkold() { # <file> -> an "old release" copy: the kit's current bytes plus one comment line; its hash goes into the test manifest
  { cat "$ROOT/scripts/$1"; echo "# old release marker"; } > "$PD/scripts/$1"; printf '%s  %s  0.0.1-test\n' "$(sha "$PD/scripts/$1")" "$1" >> "$manifest"; }
proj s1; cp "$ROOT/scripts/seat-merge.sh" "$PD/scripts/seat-merge.sh"            # identical
mkold retro-worktrees.sh                                                         # kit-known old
{ cat "$ROOT/scripts/nightly-main.sh"; echo "# my own edit"; } > "$PD/scripts/nightly-main.sh"   # edited, in no release
G -C "$PD" add scripts; G -C "$PD" commit -q -m copies
export KIT_COPY_HASHES="$manifest"
e_hash="$(sha "$PD/scripts/nightly-main.sh")"; o_hash="$(sha "$PD/scripts/retro-worktrees.sh")"
wi "$PD" --apply; eq "S1 apply with differing copies: exit 0" 0 "$RC"
eq "S1 identical copy: reported same, untouched" "$(sha "$ROOT/scripts/seat-merge.sh")" "$(sha "$PD/scripts/seat-merge.sh")"
has "S2 the edited copy is named" "nightly-main.sh" "$OUT"; has "S2 reason edited" "edited" "$OUT"
has "S2 says the key reads as off for it" "key will read as off" "$OUT"
eq "S2 the edited copy is untouched" "$e_hash" "$(sha "$PD/scripts/nightly-main.sh")"
has "S3 the old copy is named kit-known old" "kit-known old" "$OUT"; has "S3 names --refresh-old" "--refresh-old" "$OUT"
eq "S3 without the flag the old copy is untouched" "$o_hash" "$(sha "$PD/scripts/retro-worktrees.sh")"
wi "$PD" --apply --refresh-old; eq "S4 --refresh-old: exit 0" 0 "$RC"
eq "S4 the kit-known old copy is now the kit's" "$(sha "$ROOT/scripts/retro-worktrees.sh")" "$(sha "$PD/scripts/retro-worktrees.sh")"
eq "S4 the edited copy is STILL untouched" "$e_hash" "$(sha "$PD/scripts/nightly-main.sh")"
has "S4 says what it refreshed" "REFRESH" "$OUT"
# the refresh needs git-clean AND tracked
proj s2; mkold retro-worktrees.sh; G -C "$PD" add scripts; G -C "$PD" commit -q -m copies; echo "# dirty" >> "$PD/scripts/retro-worktrees.sh"
d_hash="$(sha "$PD/scripts/retro-worktrees.sh")"; printf '%s  %s  0.0.1-test\n' "$d_hash" retro-worktrees.sh >> "$manifest"
wi "$PD" --apply --refresh-old; eq "S5 a known-old copy with an uncommitted change is not refreshed" "$d_hash" "$(sha "$PD/scripts/retro-worktrees.sh")"; has "S5 says dirty" "uncommitted" "$OUT"
proj s3; mkold retro-worktrees.sh                                               # known old, never added to git
wi "$PD" --apply --refresh-old; eq "S6 an untracked known-old copy is not refreshed" "1" "$(grep -c 'old release marker' "$PD/scripts/retro-worktrees.sh")"; has "S6 says untracked" "not tracked" "$OUT"
proj s4; { cat "$ROOT/scripts/retro-worktrees.sh"; echo "# old release marker"; } > "$TMP/linked-target.sh"; printf '%s  %s  0.0.1-test\n' "$(sha "$TMP/linked-target.sh")" retro-worktrees.sh >> "$manifest"
ln -s "$TMP/linked-target.sh" "$PD/scripts/retro-worktrees.sh"; G -C "$PD" add scripts; G -C "$PD" commit -q -m link
wi "$PD" --apply --refresh-old; [ -L "$PD/scripts/retro-worktrees.sh" ] && ok || bad "S7 a symlink was replaced"
eq "S7 the file behind the symlink is untouched" "1" "$(grep -c 'old release marker' "$TMP/linked-target.sh")"; has "S7 says symlink" "symlink" "$OUT"
proj s5; mkold retro-worktrees.sh; G -C "$PD" add scripts; G -C "$PD" commit -q -m copies; ln "$PD/scripts/retro-worktrees.sh" "$TMP/second-name"
wi "$PD" --apply --refresh-old; eq "S8 a hard-linked known-old copy is not refreshed" "1" "$(grep -c 'old release marker' "$PD/scripts/retro-worktrees.sh")"; has "S8 says hard-linked" "hard-linked" "$OUT"
proj s6; wi "$PD" --apply; for f in seat-merge.sh retro-worktrees.sh nightly-main.sh; do [ ! -e "$PD/scripts/$f" ] && ok || bad "S9 scripts/$f was created in a project that never copied it"; done
unset KIT_COPY_HASHES

# ---- T. the tool-config check: report only, says it is from the docs
proj t1; echo '{"compilerOptions":{}}' > "$PD/tsconfig.json"; printf '{"exclude":[".work"]}\n' > "$PD/tsconfig.build.json"; : > "$PD/.dockerignore"
s0="$(snap "$PD/docs")"; wi "$PD" --apply
has "T1 says not measured" "from the tools' docs, not measured" "$OUT"
has "T1 tsconfig.json has no .work" "tsconfig.json: no .work" "$OUT"; has "T1 tsconfig.build.json names it" "tsconfig.build.json: names .work" "$OUT"
eq "T1 the configs are untouched" '{"compilerOptions":{}}' "$(cat "$PD/tsconfig.json")"

# ---- F. a failed write: the step stops, says what was written, exit 1
if [ "$(id -u)" != 0 ]; then
  proj f1; chmod 555 "$PD/scripts"; wi "$PD" --apply; chmod 755 "$PD/scripts"
  eq "F1 a write that fails: exit 1" 1 "$RC"; has "F1 says what was written" "written so far" "$OUT"; has "F1 names the failing step" "FAILED" "$OUT"
  [ -f "$PD/.work/.kit-work" ] && ok || bad "F1 the folders written before the failure are gone"
  wi "$PD" --apply; eq "F2 a re-run after the fix finishes the job" 0 "$RC"; [ -f "$PD/scripts/work-path.sh" ] && ok || bad "F2 the script is still missing"
fi

# ---- C. git clean in the main checkout with a tree nested under .work: the six outcomes (real git) and the README text
cleanrun() { # <dir> <flags> -> the list a dry run prints
  git -C "$1" clean -n $2 2>&1 | LC_ALL=C sort | tr '\n' '|'; }
mkclean() { proj "$1"; mkdir -p "$PD/.work/rows/r1"; echo ev > "$PD/.work/rows/r1/evidence.txt"; G -C "$PD" worktree add -q "$PD/.work/trees/rows/r1/s1" -b "b-$1"; echo n > "$PD/.work/trees/rows/r1/s1/new.txt"; }
mkclean c1                                                          # NOT ignored
out="$(cleanrun "$PD" -fd)"; has "C1 not ignored, -fd: removes the row files" "Would remove .work/rows" "$out"; has "C1 not ignored, -fd: skips the tree" "Would skip repository .work/trees/rows/r1/s1" "$out"
out="$(cleanrun "$PD" -ffd)"; has "C2 not ignored, -ffd: removes .work whole" "Would remove .work/" "$out"
proj c2; wi "$PD" --apply; G -C "$PD" add .gitignore scripts; G -C "$PD" commit -q -m adopt   # adopted (the owner commits the copies): ignored
mkdir -p "$PD/.work/rows/r1"; echo ev > "$PD/.work/rows/r1/evidence.txt"; G -C "$PD" worktree add -q "$PD/.work/trees/rows/r1/s1" -b b-c2; echo n > "$PD/.work/trees/rows/r1/s1/new.txt"
out="$(cleanrun "$PD" -fd)"; eq "C3 adopted, -fd: removes nothing" "" "$out"
out="$(cleanrun "$PD" -ffd)"; eq "C4 adopted, -ffd: removes nothing" "" "$out"
out="$(cleanrun "$PD" -fdx)"; has "C5 adopted, -fdx: removes row files" "Would remove .work/rows" "$out"; has "C5 adopted, -fdx: still skips the tree" "Would skip repository .work/trees/rows/r1/s1" "$out"
out="$(cleanrun "$PD" -ffdx)"; has "C6 adopted, -ffdx: removes the trees (.work whole)" "Would remove .work/" "$out"
R="$(cat "$ROOT/README.md")"
has "C7 README: -fdx removes row files" 'git clean -fdx` removes row files' "$R"; has "C7 README: -ffdx removes trees" '-ffdx` removes trees' "$R"

# ---- U. after adoption with the key on, no plugin variable: the project's own copies work
proj u1; printf 'work_layout: enforced\n' >> "$PD/docs/orchestration/ORCHESTRATION.md"
for f in seat-merge.sh retro-worktrees.sh nightly-main.sh; do cp "$ROOT/scripts/$f" "$PD/scripts/$f"; done
G -C "$PD" add -A; G -C "$PD" commit -q -m copies; G -C "$PD" push -q origin main
wi "$PD" --apply; eq "U1 apply on a project with the key on" 0 "$RC"; hasnt "U1 no old-copy warning (all copies are the kit's)" "key will read as off" "$OUT"
eq "U2 the project's lib-work.sh reads the key as ON" "on" "$(cd "$PD" && . scripts/lib-work.sh && work_layout_enforced && echo on || echo off)"
eq "U2 the helper gives a path under .work/trees" "$PD/.work/trees/rows/ROW1/Sib1" "$(cd "$PD" && bash scripts/work-path.sh tree row ROW1 Sib1)"
G -C "$PD" worktree add -q "$(cd "$PD" && bash scripts/work-path.sh --make tree row ROW1 Sib1)" -b b-u1; G -C "$PD" commit -q --allow-empty -m "x"
out="$(cd "$PD" && bash scripts/work-trees-poll.sh 2>&1)"; has "U3 the project's own poll runs and counts" "work-trees-poll: " "$out"
# the order block of piece 3 (falsify), whole, with the project's copy and NO plugin variable
blk="$(awk '/^WP=\$\(/{on=1} on{print} on && /^git worktree add/{exit}' "$ROOT/skills/falsify/SKILL.md" | sed 's#<evidence dir>#'"$TMP/ev"'#; s#<red-commit>#HEAD#; s#<row>#ROW1#; s#<session>#Sib1#')"
t="$(cd "$PD" && env -u CLAUDE_PLUGIN_ROOT bash -c "$blk"$'\n''echo "TREE=$TREE"' 2>&1 | tail -n 1)"
eq "U4 the falsify block makes its tree under .work/trees" "TREE=$PD/.work/trees/rows/ROW1/Sib1-red" "$t"
[ -e "$PD/.work/trees/rows/ROW1/Sib1-red/.git" ] && ok || bad "U4 the tree was not made"

# ---- M. the manifest of released copies and the install lists
eq "M1 kit-copy-hashes --check is green on this tree" 0 "$(bash "$CH" --check >/dev/null 2>&1; echo $?)"
cp -r "$ROOT" "$TMP/kitcopy" 2>/dev/null; rm -rf "$TMP/kitcopy/.git"
echo "# a released script changed" >> "$TMP/kitcopy/scripts/seat-merge.sh"
out="$(bash "$TMP/kitcopy/scripts/kit-copy-hashes.sh" --check 2>&1)"; rc=$?; eq "M2 a changed script with no manifest line: exit 1" 1 "$rc"; has "M2 names the script" "seat-merge.sh" "$out"; has "M2 names the fix command" "kit-copy-hashes.sh --generate" "$out"
cp "$ROOT/scripts/kit-copy-hashes.txt" "$TMP/kitcopy/scripts/kit-copy-hashes.txt"; ( cd "$TMP/kitcopy" && bash scripts/kit-copy-hashes.sh --add-current >/dev/null 2>&1 ); out="$(bash "$TMP/kitcopy/scripts/kit-copy-hashes.sh" --check 2>&1)"; rc=$?
eq "M3 after --add-current the check is green again" 0 "$rc"
lines_before="$(wc -l < "$TMP/kitcopy/scripts/kit-copy-hashes.txt")"; ( cd "$TMP/kitcopy" && bash scripts/kit-copy-hashes.sh --add-current >/dev/null 2>&1 ); eq "M4 a second --add-current adds nothing" "$lines_before" "$(wc -l < "$TMP/kitcopy/scripts/kit-copy-hashes.txt")"
eq "M4 the manifest keeps the old hashes (append only)" "$(grep -c "  seat-merge.sh  " "$ROOT/scripts/kit-copy-hashes.txt")" "$(( $(grep -c "  seat-merge.sh  " "$TMP/kitcopy/scripts/kit-copy-hashes.txt") - 1 ))"
for f in $FOUR; do
  has "M5 kit-init list carries $f" " $f " "$(grep -h 'for f in lib-launch.sh' "$ROOT/skills/kit-init/SKILL.md")"
  has "M5 bootstrap list carries $f" " $f " "$(grep -h 'for f in lib-launch.sh' "$ROOT/scripts/bootstrap.sh")"
done
has "M6 release-check runs the manifest check in the kit" "kit-copy-hashes" "$(cat "$ROOT/scripts/release-check.sh")"
has "M7 kit-init names work-init" "work-init.sh" "$(cat "$ROOT/skills/kit-init/SKILL.md")"
has "M8 CHANGELOG Unreleased names the step" "work-init.sh" "$(awk '/^## Unreleased/{on=1;next} /^## 0\./{on=0} on' "$ROOT/CHANGELOG.md")"

echo "work-init tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
