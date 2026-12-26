#!/usr/bin/env bash
# Tests for the makers and readers of the project work folder (work folder row, piece 3): scripts/nightly-main.sh (its tree),
# skills/orient-brief/brief.sh (--evidence-dir, --verdict), the order text in scripts/seat-merge.sh and in the skills falsify,
# audit-train, assemble-train and orient-read. They follow the team key `work_layout: enforced` (default off): key off = today's
# path byte for byte; key on = the helper's path (scripts/lib-work.sh). Fake HOME and fake repos; nothing outside the temp dir is touched.
# Run: bash tests/work-makers.test.sh
set -u
unset TMUX TMUX_PANE KIT_WORK_ROOT CLAUDE_PLUGIN_ROOT CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR KIT_HOOKS_CHECK_ONLY ALLOW_WORK_LAYOUT
ROOT="${KIT_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
NM="$ROOT/scripts/nightly-main.sh"; BS="$ROOT/skills/orient-brief/brief.sh"; SM="$ROOT/scripts/seat-merge.sh"
GUARD="$ROOT/hooks/worktree-guard.sh"; DG="$ROOT/hooks/discard-guard.py"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()    { pass=$((pass+1)); }
bad()   { fail=$((fail+1)); echo "FAIL $*"; }
eq()    { [ "$2" = "$3" ] && ok || bad "$1: want [$2] got [$3]"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
G() { git "$@" >/dev/null 2>&1; }
YEAR="$(date +%Y)"; MONTH="$(date +%B)"

# proj <name> <extra ORCHESTRATION.md lines...>: SB/<name>.git (bare), SB/<name> (main checkout, pushed), HOME=SB/home.
H="$TMP/home"; mkdir -p "$H"
proj() {
  local n="$1"; shift
  rm -rf "$TMP/$n" "$TMP/$n.git"
  git init -q --bare -b main "$TMP/$n.git"; git clone -q "$TMP/$n.git" "$TMP/$n" 2>/dev/null; G -C "$TMP/$n" checkout -q -b main
  mkdir -p "$TMP/$n/docs/orchestration"
  { echo "seat_merge:"; echo "  check: unit | * | echo unit ok"; printf '%s\n' "$@"; } > "$TMP/$n/docs/orchestration/ORCHESTRATION.md"
  echo base > "$TMP/$n/f.txt"; printf '.work/\n' > "$TMP/$n/.gitignore"
  G -C "$TMP/$n" add -A; G -C "$TMP/$n" commit -q -m seed; G -C "$TMP/$n" push -q origin main
  TMP_P="$(cd "$TMP/$n" && pwd -P)"
}
nm() {  # <script> <repo> -> RC OUT ERR; one nightly run with a fresh nightly dir under HOME
  local script="$1" repo="$2"; RC=0
  env HOME="$H" KIT_NIGHTLY_DIR="$TMP/nl" bash "$script" --repo "$repo" >"$TMP/out" 2>"$TMP/err" </dev/null || RC=$?
  OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"
}

# ---- N. nightly-main.sh: the tree follows the key; the lock, the reports and latest.txt never move.
proj nA                                                    # key off
rm -rf "$TMP/nl"; mkdir -p "$TMP/nl"; nm "$NM" "$TMP/nA"; eq "N1 key off: exit 0" 0 "$RC"
t="$(ls -d "$TMP"/nl/*/tree 2>/dev/null | head -n1)"; [ -n "$t" ] && [ -e "$t/.git" ] && ok || bad "N1 key off: the tree is not at <nightly dir>/<key>/tree"
[ ! -e "$TMP_P/.work" ] && ok || bad "N1 key off: a .work folder appeared in the project"
proj nB "work_layout: enforced"                            # key on
rm -rf "$TMP/nl"; mkdir -p "$TMP/nl"; nm "$NM" "$TMP/nB"; eq "N2 key on: exit 0" 0 "$RC"
eq "N2 key on: the tree is <root>/trees/nightly" "1" "$([ -e "$TMP_P/.work/trees/nightly/.git" ] && echo 1 || echo 0)"
eq "N2 key on: no tree in the state home" "0" "$(ls -d "$TMP"/nl/*/tree 2>/dev/null | wc -l | tr -d ' ')"
eq "N2 key on: the tree is detached at origin/main" "$(git -C "$TMP/nB" rev-parse HEAD)" "$(git -C "$TMP_P/.work/trees/nightly" rev-parse HEAD)"
d="$(ls -d "$TMP"/nl/*/ | head -n1)"
[ -e "${d}lock" ] && ok || bad "N3 key on: the lock file left the state home"
eq "N3 key on: one report in the state home" 1 "$(ls "${d}reports"/*.txt 2>/dev/null | wc -l | tr -d ' ')"
[ -s "${d}latest.txt" ] && ok || bad "N3 key on: latest.txt left the state home"
eq "N3 key on: no lock, report or latest.txt in the work folder" 0 "$(find "$TMP_P/.work" -maxdepth 2 \( -name lock -o -name 'latest.txt' -o -name reports \) 2>/dev/null | wc -l | tr -d ' ')"
rm -rf "$TMP/nl"; mkdir -p "$TMP/nl"; nm "$NM" "$TMP/nB"; eq "N4 key on: a second run reuses the tree (exit 0)" 0 "$RC"
# a work_root key moves the tree with the root
proj nC "work_layout: enforced" "work_root: build/work"
rm -rf "$TMP/nl"; mkdir -p "$TMP/nl"; nm "$NM" "$TMP/nC"
eq "N5 key on + work_root: the tree follows the root" 1 "$([ -e "$TMP_P/build/work/trees/nightly/.git" ] && echo 1 || echo 0)"
# the key spelled any other way is OFF
for v in "work_layout: on" "# work_layout: enforced" "work_layout: advised"; do
  proj nD "$v"; rm -rf "$TMP/nl"; mkdir -p "$TMP/nl"; nm "$NM" "$TMP/nD"
  eq "N6 [$v] is off: the old tree" 1 "$(ls -d "$TMP"/nl/*/tree 2>/dev/null | wc -l | tr -d ' ')"
done
# a project copy with no lib-work.sh beside it (kit-init copies it only in piece 5): today's path, never a failure
mkdir -p "$TMP/lonely"; cp "$ROOT"/scripts/*.sh "$TMP/lonely/"; rm -f "$TMP/lonely/lib-work.sh" "$TMP/lonely/work-path.sh"
cp "$ROOT"/scripts/*.py "$TMP/lonely/" 2>/dev/null
proj nE "work_layout: enforced"; rm -rf "$TMP/nl"; mkdir -p "$TMP/nl"; nm "$TMP/lonely/nightly-main.sh" "$TMP/nE"
eq "N7 lib-work.sh absent, key on: exit 0" 0 "$RC"
eq "N7 lib-work.sh absent, key on: today's tree" 1 "$(ls -d "$TMP"/nl/*/tree 2>/dev/null | wc -l | tr -d ' ')"
[ ! -e "$TMP_P/.work" ] && ok || bad "N7 lib-work.sh absent: a .work folder appeared"

# ---- H. the hooks' view: a tree at <root>/trees/nightly passes both hooks with the key enforced.
proj nH "work_layout: enforced" "worktrees: enforced"; : > "$TMP_P/docs/orchestration/.kit-hooks"
HP="$TMP_P"; rm -rf "$TMP/nl"; mkdir -p "$TMP/nl"; nm "$NM" "$TMP/nH"
NT="$HP/.work/trees/nightly"; mkdir -p "$NT/sub"
guard() {  # <cwd> <file> -> PASS or REFUSE
  local j out; j="$(python3 -c 'import json,sys; sys.stdout.write(json.dumps({"tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2]}}))' "$1" "$2")"
  out="$(printf '%s' "$j" | env HOME="$H" bash "$GUARD" 2>&1)"; [ -z "$out" ] && echo PASS || echo "REFUSE $out"
}
dg() {  # <cwd> <command> -> rc
  local j; j="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2")"
  printf '%s' "$j" | env -i PATH="$PATH" HOME="$H" KIT_HOOKS_CHECK_ONLY=1 python3 -I "$DG" >/dev/null 2>&1; echo $?
}
eq "H1 worktree-guard: a file in the nightly tree, cwd the main checkout" PASS "$(guard "$HP" "$NT/sub/x.txt" | cut -d' ' -f1)"
eq "H1 worktree-guard: a file in the nightly tree, cwd the tree" PASS "$(guard "$NT" "$NT/sub/x.txt" | cut -d' ' -f1)"
eq "H2 discard-guard: git worktree add at <root>/trees/nightly" 0 "$(dg "$HP" "git worktree add --detach $HP/.work/trees/nightly origin/main")"
eq "H2 discard-guard: the same add outside the trees root is refused" 2 "$(dg "$HP" "git worktree add --detach $HP/../nightly-x origin/main")"

# ---- B. brief.sh: --evidence-dir and --verdict follow the key; the overlay `evidence dir:` key wins unless it IS the kit default.
SHA=0123456789abcdef0123456789abcdef01234567; DEF='~/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/'
hrun() { local d="$1"; shift; OUT="$(cd "$d" && env HOME="$H" bash "${BSX:-$BS}" "$@" 2>&1)"; RC=$?; }
setconf() { printf '%s\n' "$@" > "$BP/docs/orchestration/ORCHESTRATION.md"; }
BP="$TMP/brief"; git init -q -b main "$BP"; mkdir -p "$BP/docs/orchestration"; BPR="$(cd "$BP" && pwd -P)"
OLD="$H/.orcastration-kit/scratch/$YEAR/$MONTH"
setconf "evidence dir:   $DEF   (probe scripts)"
hrun "$BP" --evidence-dir S9-1; eq "B1 key off, default text: today's path" "$H/.orcastration-kit/scratch/$YEAR/$MONTH/S9-1/" "$OUT"
setconf "x"
hrun "$BP" --evidence-dir S9-1; eq "B2 key off, no key: today's path" "$H/.orcastration-kit/scratch/$YEAR/$MONTH/S9-1/" "$OUT"
setconf "work_layout: enforced"
hrun "$BP" --evidence-dir S9-1; eq "B3 key on, no evidence key: the helper's row folder" "$BPR/.work/rows/S9-1/" "$OUT"
for v in "$DEF" '$HOME/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/' '${HOME}/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/' \
         '~/.orcastration-kit/scratch/<YYYY>/<Month>/<row>' "$H/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/" '`~/.orcastration-kit/scratch/<YYYY>/<Month>/<ROW>/`' ; do
  setconf "work_layout: enforced" "evidence dir:    $v     (probe scripts, run logs)"
  hrun "$BP" --evidence-dir S9-1; eq "B4 key on, default as [$v]: the helper's row folder" "$BPR/.work/rows/S9-1/" "$OUT"
done
setconf "work_layout: enforced" "evidence dir: ~/ev2/<row>/"
hrun "$BP" --evidence-dir S9-1; eq "B5 key on, a custom value: the custom value wins" "$H/ev2/S9-1/" "$OUT"
setconf "work_layout: enforced" "evidence dir: ~/.orcastration-kit/scratch/other/<row>/"
hrun "$BP" --evidence-dir S9-1; eq "B5 key on, a nearly-default value is custom" "$H/.orcastration-kit/scratch/other/S9-1/" "$OUT"
setconf "evidence dir: $DEF" "work_layout: advised"
hrun "$BP" --evidence-dir S9-1; eq "B6 key not 'enforced', default text: today's path" "$H/.orcastration-kit/scratch/$YEAR/$MONTH/S9-1/" "$OUT"
# the row folder of a row in flight sits at the OLD path: it is the evidence dir while the new one does not exist
setconf "work_layout: enforced"
mkdir -p "$OLD/S9-2"
hrun "$BP" --evidence-dir S9-2; eq "B7 key on, a row folder only at the old path: the old path" "$OLD/S9-2/" "$OUT"
mkdir -p "$BPR/.work/rows/S9-2"
hrun "$BP" --evidence-dir S9-2; eq "B7 key on, the new folder exists too: the new path wins" "$BPR/.work/rows/S9-2/" "$OUT"
# --verdict: old path only, new path only, both (new wins), none
setconf "work_layout: enforced"
mkdir -p "$OLD/S9-3"; printf 'PASS old\n' > "$OLD/S9-3/verdict-0123456789ab.md"
hrun "$BP" --verdict S9-3 "$SHA"; eq "B8 verdict only at the old path: found (exit)" 0 "$RC"; eq "B8 verdict only at the old path: that path" "$OLD/S9-3/verdict-0123456789ab.md" "$OUT"
mkdir -p "$BPR/.work/rows/S9-4"; printf 'PASS new\n' > "$BPR/.work/rows/S9-4/verdict-0123456789ab.md"
hrun "$BP" --verdict S9-4 "$SHA"; eq "B9 verdict only at the new path: found (exit)" 0 "$RC"; eq "B9 verdict only at the new path: that path" "$BPR/.work/rows/S9-4/verdict-0123456789ab.md" "$OUT"
mkdir -p "$OLD/S9-4"; printf 'DEVIATES old\n' > "$OLD/S9-4/verdict-0123456789ab.md"
hrun "$BP" --verdict S9-4 "$SHA"; eq "B10 verdict at both: the NEW path wins" "$BPR/.work/rows/S9-4/verdict-0123456789ab.md" "$OUT"
# the new row folder exists but holds a verdict of ANOTHER sha, the old holds this sha: found at the old path
mkdir -p "$BPR/.work/rows/S9-5" "$OLD/S9-5"; printf 'x\n' > "$BPR/.work/rows/S9-5/verdict-ffffffffffff.md"; printf 'PASS\n' > "$OLD/S9-5/verdict-0123456789ab.md"
hrun "$BP" --verdict S9-5 "$SHA"; eq "B11 new folder without this sha, old with it: the old file is found" "$OLD/S9-5/verdict-0123456789ab.md" "$OUT"
hrun "$BP" --verdict S9-6 "$SHA"; eq "B12 verdict nowhere: exit 1" 1 "$RC"; has "B12 says it looked" "NO VERDICT for S9-6" "$OUT"
# key off: --verdict looks only where it looked before (a verdict in the helper's folder is not searched)
setconf "x"
hrun "$BP" --verdict S9-4 "$SHA"; eq "B13 key off: the new path is not searched (the old file answers)" "$OLD/S9-4/verdict-0123456789ab.md" "$OUT"
rm -f "$OLD/S9-4/verdict-0123456789ab.md"; hrun "$BP" --verdict S9-4 "$SHA"; eq "B13 key off: a verdict only at the new path is not found" 1 "$RC"
# a copy of brief.sh with no lib-work.sh near it (a project-local skill copy): today's path, exit 0
mkdir -p "$TMP/lonelyskill"; cp "$BS" "$TMP/lonelyskill/brief.sh"
setconf "work_layout: enforced"
BSX="$TMP/lonelyskill/brief.sh" hrun "$BP" --evidence-dir S9-1
eq "B14 lib-work.sh not found, key on: today's path" "$H/.orcastration-kit/scratch/$YEAR/$MONTH/S9-1/" "$OUT"
unset BSX

# ---- O. order text: the resolver lines, identical in the four skills, and the WHOLE order block of each skill RUN in a project shaped like
#         the live ones (no scripts/work-path.sh in it), with the plugin found, not found, old, or in a path with a space.
SKS="falsify audit-train assemble-train orient-read"
for s in $SKS; do
  f="$ROOT/skills/$s/SKILL.md"
  [ "$(grep -c '^WP=\$(' "$f")" -ge 1 ] && ok || bad "O1 $s names no WP= resolver line"
  [ "$(grep -c '^KEYF=' "$f")" -ge 1 ] && ok || bad "O1 $s names no KEYF= line (the key is read from the main checkout)"
  grep -qF 'work_layout: enforced' "$f" && ok || bad "O1 $s does not say the key decides"
  grep -qF 'scripts/work-path.sh --make' "$f" && bad "O1 $s names a project path scripts/work-path.sh --make (no project holds it)" || ok
  grep -qF 'STOP: work-path.sh not found' "$f" && ok || bad "O1 $s has no named stop for a helper that is not found"
  grep -qF 'STOP: work-path.sh made no tree path' "$f" && ok || bad "O1 $s has no named stop for a helper that makes no path"
  grep -qE '^[[:space:]]+KEYF=|"\$\(dirname "\$\(git rev-parse --path-format=absolute --git-common-dir' "$f" && ok || bad "O1 $s: KEYF is not read from the main checkout"
done
eq "O1 the WP= line is the same in all four skills" 1 "$(for s in $SKS; do grep -h '^WP=\$(' "$ROOT/skills/$s/SKILL.md"; done | sort -u | wc -l | tr -d ' ')"
eq "O1 the KEYF= line is the same in all four skills" 1 "$(for s in $SKS; do grep -h '^KEYF=' "$ROOT/skills/$s/SKILL.md"; done | sort -u | wc -l | tr -d ' ')"
WPLINE="$(grep -h '^WP=\$(' "$ROOT/skills/falsify/SKILL.md" | head -n1)"
OP="$TMP/oproj"; git init -q -b main "$OP"; mkdir -p "$OP/docs/orchestration" "$OP/ev"; printf 'work_layout: enforced\n' > "$OP/docs/orchestration/ORCHESTRATION.md"
G -C "$OP" add -A; G -C "$OP" commit -q -m init; OPR="$(cd "$OP" && pwd -P)"
G -C "$OP" worktree add --detach "$TMP/otree" HEAD; mkdir -p "$TMP/otree/sub/deeper"
OK2="$TMP/okproj"; git init -q -b main "$OK2"; G -C "$OK2" commit -q --allow-empty -m init; OK2R="$(cd "$OK2" && pwd -P)"   # key OFF: no ORCHESTRATION.md at all
mkdir -p "$TMP/fakeplugin/scripts"; cp "$ROOT/scripts/lib-work.sh" "$ROOT/scripts/work-path.sh" "$TMP/fakeplugin/scripts/"
runwp() {  # <cwd> <env assignments...> -> WP (the resolved path, may be empty)
  local d="$1"; shift; ( cd "$d" && env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_CONFIG_DIR HOME="$H" "$@" bash -c "$WPLINE"'; printf "%s" "$WP"' )
}
eq "O2 plugin root set: the plugin's copy" "$TMP/fakeplugin/scripts/work-path.sh" "$(runwp "$TMP/otree/sub" CLAUDE_PLUGIN_ROOT="$TMP/fakeplugin")"
for v in 0.25.7 0.25.10 0.25.9; do mkdir -p "$TMP/cfg/plugins/cache/mk/orcastration-kit/$v/scripts"; cp "$TMP/fakeplugin/scripts/"* "$TMP/cfg/plugins/cache/mk/orcastration-kit/$v/scripts/"; done
eq "O3 plugin root unset: the newest cached copy (version order, not text order)" "$TMP/cfg/plugins/cache/mk/orcastration-kit/0.25.10/scripts/work-path.sh" "$(runwp "$TMP/otree/sub" CLAUDE_CONFIG_DIR="$TMP/cfg")"
mkdir -p "$H/.claude/plugins/cache/mk/orcastration-kit/0.1.0/scripts"; cp "$TMP/fakeplugin/scripts/"* "$H/.claude/plugins/cache/mk/orcastration-kit/0.1.0/scripts/"
eq "O3 plugin root unset, default config dir: the cache under HOME/.claude" "$H/.claude/plugins/cache/mk/orcastration-kit/0.1.0/scripts/work-path.sh" "$(runwp "$TMP/otree/sub")"
rm -rf "$H/.claude"
mkdir -p "$TMP/cfg sp/plugins/cache/mk/orcastration-kit/0.25.9/scripts"; cp "$TMP/fakeplugin/scripts/"* "$TMP/cfg sp/plugins/cache/mk/orcastration-kit/0.25.9/scripts/"
eq "O3b a config dir with a space still resolves (the path is not split)" "$TMP/cfg sp/plugins/cache/mk/orcastration-kit/0.25.9/scripts/work-path.sh" "$(runwp "$TMP/otree/sub" CLAUDE_CONFIG_DIR="$TMP/cfg sp")"
mkdir -p "$TMP/otree/scripts"; cp "$TMP/fakeplugin/scripts/"* "$TMP/otree/scripts/"
eq "O4 a project copy in cwd comes first" "scripts/work-path.sh" "$(runwp "$TMP/otree" CLAUDE_PLUGIN_ROOT="$TMP/fakeplugin")"
rm -rf "$TMP/otree/scripts"
eq "O5 nothing found: WP is empty (the block then stops, see O8)" "" "$(runwp "$TMP/otree/sub")"

# blockrun <skill> <cwd> <env...>: the order block of the skill (from its WP= line to its `git worktree add` line), placeholders filled, RUN.
# Sets BRC (exit status), BOUT (stdout+stderr). SP is the audit-train scratch dir; the other defaults are folders inside the project.
blockrun() {
  local s="$1" d="$2"; shift 2
  awk '/^WP=\$\(/{on=1} on{print} on && /^git worktree add/{exit}' "$ROOT/skills/$s/SKILL.md" \
    | sed -e 's#origin/<train-branch>#HEAD#g; s#<evidence dir>#ev#g; s#<dir>#dflt-tree#g; s#<path the seat names>#dflt-tree#g; s#<REGEN_SHA>^#HEAD#g; s#<red-commit>#HEAD#g; s#<sha>#HEAD#g' \
          -e 's#<row>#R1-1#g; s#<ROW>#R1-1#g; s#<session>#Sib1#g; s#<you>#Sib1#g; s#<n>#7#g; s#<train-branch>#main#g' > "$TMP/block.sh"
  BOUT="$(cd "$d" && env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_CONFIG_DIR HOME="$H" SP="$TMP/sp" "$@" bash "$TMP/block.sh" 2>&1)"; BRC=$?
}
ntrees() { git -C "$1" worktree list --porcelain | grep -c '^worktree'; }
cleanup_trees() { local w; for w in $(git -C "$1" worktree list --porcelain | sed -n 's/^worktree //p' | grep -E '/\.work/|/red-tree$|/dflt-tree$|/wt-regen$'); do git -C "$1" worktree remove --force "$w" 2>/dev/null; done; rm -rf "$1/.work" "$1/ev/red-tree" "$1/dflt-tree" "$TMP/sp"; git -C "$1" worktree prune; git -C "$1" branch -D Sib1/train-asm >/dev/null 2>&1; }
mkdir -p "$TMP/sp"
for s in $SKS; do
  # O6: the plugin's copy, key on: the tree lands in the MAIN checkout's .work, from the project root and from a subfolder of a linked tree
  for where in "$OP" "$TMP/otree/sub/deeper"; do
    blockrun "$s" "$where" CLAUDE_PLUGIN_ROOT="$TMP/fakeplugin"
    eq "O6 [$s from ${where##*/}] the whole block exits 0" 0 "$BRC"
    n="$(find "$OPR/.work/trees" -mindepth 3 -maxdepth 4 -name .git 2>/dev/null | wc -l | tr -d ' ')"
    eq "O6 [$s from ${where##*/}] one tree stands under the main checkout's .work/trees" 1 "$n"
    eq "O6 [$s from ${where##*/}] no tree at the old default" 0 "$(ls -d "$OPR/ev/red-tree" "$OPR/dflt-tree" "$TMP/sp/wt-regen" 2>/dev/null | wc -l | tr -d ' ')"
    cleanup_trees "$OP"
  done
  # O7: the same from the cache with a space in the config dir
  blockrun "$s" "$OP" CLAUDE_CONFIG_DIR="$TMP/cfg sp"
  eq "O7 [$s] cached copy in a path with a space: exit 0" 0 "$BRC"; cleanup_trees "$OP"
  # O8 (the READ's HIGH): nothing found, key on: a named stop, NOT a git abort, no tree made
  blockrun "$s" "$OP" CLAUDE_CONFIG_DIR=/nonexistent
  eq "O8 [$s] nothing found, key on: exit 1 (not 134)" 1 "$BRC"; has "O8 [$s] the named stop shows" "STOP: work-path.sh not found" "$BOUT"; hasnt "O8 [$s] no git abort" "BUG" "$BOUT"
  eq "O8 [$s] no tree was made (only the main checkout and the linked test tree)" 2 "$(ntrees "$OP")"; [ ! -e "$OPR/.work" ] && ok || bad "O8 [$s] a .work folder was made"; cleanup_trees "$OP"
  # O9 (LOW 3): a cached copy that cannot make this kind (an older kit): the second named stop, no tree, no abort
  mkdir -p "$TMP/oldcfg/plugins/cache/mk/orcastration-kit/0.22.0/scripts"
  printf '#!/usr/bin/env bash\necho "work-path: usage: only --root" >&2; exit 64\n' > "$TMP/oldcfg/plugins/cache/mk/orcastration-kit/0.22.0/scripts/work-path.sh"
  blockrun "$s" "$OP" CLAUDE_CONFIG_DIR="$TMP/oldcfg"
  eq "O9 [$s] an old copy that refuses the kind: exit 1" 1 "$BRC"; has "O9 [$s] the second named stop shows" "STOP: work-path.sh made no tree path" "$BOUT"; hasnt "O9 [$s] no git abort" "BUG" "$BOUT"; eq "O9 [$s] no tree was made" 2 "$(ntrees "$OP")"; cleanup_trees "$OP"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/oldcfg/plugins/cache/mk/orcastration-kit/0.22.0/scripts/work-path.sh"   # an old copy that exits 0 and prints nothing
  blockrun "$s" "$OP" CLAUDE_CONFIG_DIR="$TMP/oldcfg"
  eq "O9 [$s] an old copy that prints nothing: exit 1" 1 "$BRC"; has "O9 [$s] the second named stop shows" "STOP: work-path.sh made no tree path" "$BOUT"; eq "O9 [$s] no tree was made" 2 "$(ntrees "$OP")"; cleanup_trees "$OP"
  # O10: key OFF and nothing found: today's path, no stop (a project that does nothing needs no plugin copy)
  blockrun "$s" "$OK2" CLAUDE_CONFIG_DIR=/nonexistent
  eq "O10 [$s] key off, nothing found: exit 0" 0 "$BRC"; hasnt "O10 [$s] no stop" "STOP" "$BOUT"
  eq "O10 [$s] key off: the tree is at the old default" 1 "$(ls -d "$OK2R/ev/red-tree" "$OK2R/dflt-tree" "$TMP/sp/wt-regen" 2>/dev/null | wc -l | tr -d ' ')"; cleanup_trees "$OK2"
done

# ---- S. seat-merge.sh: the refusal text names the helper when the key is on and the helper stands beside it; else today's text.
smrun() {  # <script> <repo> -> RC ERR (the run is refused in the shared checkout, before it touches anything)
  RC=0; ERR="$(cd "$2" && env HOME="$H" SEAT_MERGE_RUNTIME_DIR="$TMP/rt" bash "$1" feat "$SHA" "m" 2>&1 >/dev/null)" || RC=$?
}
OLDTXT='Run it in its own merge worktree: git worktree add --detach <path> origin/main (then cd there and install)'
proj sA; smrun "$SM" "$TMP/sA"; eq "S1 key off: refused (exit)" 1 "$RC"; has "S1 key off: today's text, byte for byte" "$OLDTXT" "$ERR"; hasnt "S1 key off: no helper named" "work-path.sh" "$ERR"
proj sB "work_layout: enforced"; smrun "$SM" "$TMP/sB"
eq "S2 key on: refused (exit)" 1 "$RC"; has "S2 key on: names the sibling helper by absolute path" "$(printf '%q' "$ROOT/scripts/work-path.sh")" "$ERR"
has "S2 key on: the make form for a tree" "--make tree row" "$ERR"; hasnt "S2 key on: no typed place" "~/projects" "$ERR"; hasnt "S2 key on: no bare scripts/work-path.sh" " scripts/work-path.sh" "$ERR"
mkdir -p "$TMP/smcopy"; cp "$ROOT"/scripts/* "$TMP/smcopy/" 2>/dev/null; rm -f "$TMP/smcopy/work-path.sh" "$TMP/smcopy/lib-work.sh"
smrun "$TMP/smcopy/seat-merge.sh" "$TMP/sB"
eq "S3 key on, helper not copied: refused (exit)" 1 "$RC"; has "S3 key on, helper not copied: today's text" "$OLDTXT" "$ERR"
# the helper command printed in S2 RUNS from the shared checkout of a project that holds no copy
cmd="$(printf '%s' "$ERR" | head -c0)"
smrun "$SM" "$TMP/sB"; wpcmd="$(printf '%s\n' "$ERR" | grep -oE "bash (\\\\ |[^ ])*work-path\.sh[^)]*" | head -n1)"
[ -n "$wpcmd" ] && ok || bad "S4 no runnable helper command in the text: $ERR"
rows="$(cd "$TMP/sB" && eval "$(printf '%s' "$wpcmd" | sed 's/<row>/S9-1/')" 2>&1)"; rrc=$?
eq "S4 the printed command exits 0" 0 "$rrc"; has "S4 it prints a path under the work root" "$(cd "$TMP/sB" && pwd -P)/.work/trees/rows/S9-1/" "$rows"

echo "work-makers: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
