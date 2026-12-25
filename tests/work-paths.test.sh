#!/usr/bin/env bash
# Tests for the project work folder helper (ORCA340-2423 R1): scripts/lib-work.sh (bash), scripts/work-path.sh (its command)
# and hooks/lib/work_paths.py (the same rule in Python for hooks). They answer the same for every case below, and a project that
# does nothing behaves as today (no caller names the helper; a lookup creates nothing).
# Run: bash tests/work-paths.test.sh   (fake HOME and fake repos; nothing outside the temp dir is touched)
set -u
unset TMUX TMUX_PANE KIT_WORK_ROOT   # never reach the caller's real tmux (tests/no-real-tmux.test.sh); no ambient override
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib-work.sh"; CLI="$ROOT/scripts/work-path.sh"; PYL="$ROOT/hooks/lib/work_paths.py"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2', got '$3'"; }
for f in "$LIB" "$CLI" "$PYL"; do [ -f "$f" ] || { echo "FAIL ${f#"$ROOT"/} is missing"; echo "work-paths: $pass passed, $((fail+1)) failed"; exit 1; }; done

H="$TMP/home"; mkdir -p "$H"
R="$TMP/proj"; mkdir -p "$R"
git -C "$R" init -q . && git -C "$R" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
REAL="$(cd "$R" && pwd -P)"
git -C "$R" worktree add -q --detach "$TMP/tree1" >/dev/null 2>&1
TREE="$(cd "$TMP/tree1" && pwd -P)"
mkdir -p "$R/docs/orchestration" "$R/sub/deeper" "$TMP/tree1/sub"
CONF="$R/docs/orchestration/ORCHESTRATION.md"
W="$REAL/.work"

# run <dir> <args...>: the shell command and the Python twin must answer the same (stdout+stderr and exit status).
run() {
  local d="$1"; shift
  OUT="$(cd "$d" && HOME="$H" bash "$CLI" "$@" 2>&1)"; RC=$?
  local pout prc
  pout="$(cd "$d" && HOME="$H" python3 -I "$PYL" "$@" 2>&1)"; prc=$?
  [ "$pout" = "$OUT" ] && [ "$prc" = "$RC" ] && ok || bad "shell and python differ for [$*] in $d: shell rc=$RC '$OUT' / python rc=$prc '$pout'"
}
want() {  # <label> <expected stdout> <dir> <args...>
  local label="$1" exp="$2" d="$3"; shift 3
  run "$d" "$@"; eq "$label" "$exp" "$OUT"; eq "$label (exit)" 0 "$RC"
}
refused() {  # <label> <expected rc> <reason fragment> <dir> <args...>
  local label="$1" erc="$2" frag="$3" d="$4"; shift 4
  run "$d" "$@"; eq "$label (exit)" "$erc" "$RC"
  case "$OUT" in *"$frag"*) ok ;; *) bad "$label: the reason lacks '$frag': $OUT" ;; esac
}

# A. The default root and every kind of path.
want "root default" "$W" "$R" --root
want "tree row" "$W/trees/rows/ORCA1-2/Sib37" "$R" tree row ORCA1-2 Sib37
want "tree row with kind" "$W/trees/rows/ORCA1-2/Sib37-kit" "$R" tree row ORCA1-2 Sib37 kit
want "tree train" "$W/trees/trains/7" "$R" tree train 7
want "tree cloud" "$W/trees/cloud/ORCA1-2-build" "$R" tree cloud ORCA1-2 build
want "tree export" "$W/trees/export" "$R" tree export
want "row folder" "$W/rows/ORCA1-2" "$R" row ORCA1-2
want "row file" "$W/rows/ORCA1-2/verdict.md" "$R" row ORCA1-2 verdict.md
want "seat" "$W/seat/Orca" "$R" seat Orca
want "logs" "$W/logs" "$R" logs
want "logs of a date" "$W/logs/2026-12-24" "$R" logs 2026-12-24
want "archive" "$W/archive/2026-12" "$R" archive 2026-12

# B. From a linked tree and from a subfolder it still answers with the MAIN checkout's .work (ruling 4).
want "from a linked tree" "$W/trees/rows/ORCA1-2/Sib37" "$TMP/tree1" tree row ORCA1-2 Sib37
want "from a folder of a linked tree" "$W/rows/ORCA1-2" "$TMP/tree1/sub" row ORCA1-2
want "from a subfolder of the main checkout" "$W/seat/Orca" "$R/sub/deeper" seat Orca
want "root from a linked tree" "$W" "$TMP/tree1" --root

# C. The team key work_root: relative = inside the main checkout, absolute as written, ~/ = HOME, a placeholder = the default,
#    the env KIT_WORK_ROOT first; the key is read from the MAIN checkout even when the call is made in a tree.
printf 'worktrees: advised\nwork_root: build/work   # where this project keeps it\n' > "$CONF"
want "key relative" "$REAL/build/work/rows/X" "$R" row X
want "key read from a linked tree" "$REAL/build/work/rows/X" "$TMP/tree1" row X
printf 'work_root: %s/elsewhere\n' "$TMP" > "$CONF"
want "key absolute" "$TMP/elsewhere/seat/Orca" "$R" seat Orca
printf 'work_root: ~/kitwork\n' > "$CONF"
want "key with ~/" "$H/kitwork/logs" "$R" logs
printf 'work_root: <dir>\n' > "$CONF"
want "key placeholder = default" "$W/logs" "$R" logs
printf '# work_root: nope/commented\n' > "$CONF"
want "commented key = default" "$W/logs" "$R" logs
printf 'work_root: build/work\n' > "$CONF"
OUT="$(cd "$R" && HOME="$H" KIT_WORK_ROOT="$TMP/envroot" bash "$CLI" logs 2>&1)"
eq "env wins (shell)" "$TMP/envroot/logs" "$OUT"
OUT="$(cd "$R" && HOME="$H" KIT_WORK_ROOT="$TMP/envroot" python3 -I "$PYL" logs 2>&1)"
eq "env wins (python)" "$TMP/envroot/logs" "$OUT"
rm -f "$CONF"

# D. Names (ruling 3): "/", "..", a space, a leading "-" or nothing = exit 64 with the reason; the 200-character cap too.
for bad_name in "a/b" ".." "a..b" "a b" "-x" "." ; do
  refused "row name [$bad_name]" 64 "refused" "$R" row "$bad_name"
  refused "session name [$bad_name]" 64 "refused" "$R" tree row ORCA1-2 "$bad_name"
done
refused "empty name" 64 "refused" "$R" row ""
refused "no kind" 64 "usage" "$R"
refused "unknown kind" 64 "usage" "$R" nonsense x
refused "tree without a name" 64 "usage" "$R" tree row ORCA1-2
long="$(printf 'a%.0s' $(seq 1 190))"
refused "path over 200 characters" 64 "200" "$R" row "$long"
want "a long name under the cap" "$W/rows/$(printf 'b%.0s' $(seq 1 100))" "$R" row "$(printf 'b%.0s' $(seq 1 100))"

# E. Not a git repository: exit 1 and one line.
NG="$TMP/notgit"; mkdir -p "$NG"
refused "not a repo" 1 "not inside a git" "$NG" row X

# F. work_find: the new path, else the old scratch path (read fallback), else the new path. It never makes anything.
OLD="$H/.orcastration-kit/scratch/2026/December"
want "find: nothing exists" "$W/rows/ORCA9-1" "$R" --find row ORCA9-1
mkdir -p "$OLD/ORCA9-1" "$H/.orcastration-kit/scratch/seat/Orca"
want "find: only the old row folder" "$OLD/ORCA9-1" "$R" --find row ORCA9-1
want "find: a file of the old row folder" "$OLD/ORCA9-1/verdict.md" "$R" --find row ORCA9-1 verdict.md
want "find: only the old seat folder" "$H/.orcastration-kit/scratch/seat/Orca" "$R" --find seat Orca
mkdir -p "$W/rows/ORCA9-1"
want "find: the new one wins" "$W/rows/ORCA9-1" "$R" --find row ORCA9-1
want "find: logs have no old home" "$W/logs" "$R" --find logs

# G. A lookup creates nothing; --make creates the folder (for a tree: only the parent, git makes the tree).
rm -rf "$W" "$H/.orcastration-kit"; mkdir -p "$H"
before="$(find "$TMP" -path "$TMP/tree1" -prune -o -print | sort | md5sum)"
for a in "--root" "row Z" "seat Z" "logs" "archive 2026-12" "tree row Z S" "--find row Z"; do run "$R" $a; done
after="$(find "$TMP" -path "$TMP/tree1" -prune -o -print | sort | md5sum)"
eq "lookups create nothing" "$before" "$after"
[ ! -e "$W" ] && ok || bad "a lookup made $W"
run "$R" --make row Z; eq "make row" "$W/rows/Z" "$OUT"; [ -d "$W/rows/Z" ] && ok || bad "--make row made no folder"
run "$R" --make tree row Z S; eq "make tree prints the tree path" "$W/trees/rows/Z/S" "$OUT"
[ -d "$W/trees/rows/Z" ] && [ ! -e "$W/trees/rows/Z/S" ] && ok || bad "--make tree must make the parent only"
git -C "$R" worktree add -q --detach "$(cd "$R" && bash "$CLI" --make tree row Z S2)" >/dev/null 2>&1 && [ -e "$W/trees/rows/Z/S2/.git" ] && ok || bad "git worktree add on the printed path failed"
run "$R" --make seat Q; [ -d "$W/seat/Q" ] && ok || bad "--make seat made no folder"
run "$R" --make logs 2026-12-24; [ -d "$W/logs/2026-12-24" ] && ok || bad "--make logs made no folder"
run "$R" --make --find row Z; refused "make with find" 64 "usage" "$R" --make --find row Z

# H. The bash functions themselves (what a script that sources the lib calls).
fn="$(cd "$R" && HOME="$H" bash -c '. "$1" && work_root && work_path tree row A B && work_find row A' _ "$LIB" 2>&1)"
eq "functions" "$W
$W/trees/rows/A/B
$W/rows/A" "$fn"

# I. A project that does nothing behaves as today (ruling 1): no script, hook, skill, template or agent names the helper yet,
#    the evidence dir default is the old scratch root, and the helper never reads a key a project did not write.
callers="$(cd "$ROOT" && grep -rlE 'lib-work\.sh|work_paths|work-path\.sh|KIT_WORK_ROOT' scripts hooks skills agents templates 2>/dev/null | grep -vE '^(scripts/lib-work\.sh|scripts/work-path\.sh|hooks/lib/work_paths\.py)$' | sort | tr '\n' ' ')"
eq "no caller names the helper (R1 changes no caller)" "" "$callers"
grep -qF 'evidence dir:   ~/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/' "$ROOT/templates/ORCHESTRATION.md" && ok || bad "the evidence dir default changed"
grep -qF 'work_root' "$ROOT/templates/ORCHESTRATION.md" && bad "the overlay template names work_root before a project can adopt it" || ok

echo "work-paths: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
