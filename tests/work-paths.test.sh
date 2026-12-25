#!/usr/bin/env bash
# Tests for the project work folder helper (work folder row, R1): scripts/lib-work.sh (bash), scripts/work-path.sh (its command)
# and hooks/lib/work_paths.py (the same rule in Python for hooks). They answer the same for every case below, and a project that
# does nothing behaves as today (only the two work-folder hooks name the helper; a lookup creates nothing).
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
want "tree row" "$W/trees/rows/ROW1-2/Sib37" "$R" tree row ROW1-2 Sib37
want "tree row with kind" "$W/trees/rows/ROW1-2/Sib37-kit" "$R" tree row ROW1-2 Sib37 kit
want "tree train" "$W/trees/trains/7" "$R" tree train 7
want "tree cloud" "$W/trees/cloud/ROW1-2-build" "$R" tree cloud ROW1-2 build
want "tree export" "$W/trees/export" "$R" tree export
want "tree nightly" "$W/trees/nightly" "$R" tree nightly
want "tree nightly from a linked tree" "$W/trees/nightly" "$TMP/tree1" tree nightly
refused "tree nightly takes no argument" 64 "usage: work-path.sh" "$R" tree nightly extra
want "row folder" "$W/rows/ROW1-2" "$R" row ROW1-2
want "row file" "$W/rows/ROW1-2/verdict.md" "$R" row ROW1-2 verdict.md
want "seat" "$W/seat/Orca" "$R" seat Orca
want "logs" "$W/logs" "$R" logs
want "logs of a date" "$W/logs/2026-12-24" "$R" logs 2026-12-24
want "archive" "$W/archive/2026-12" "$R" archive 2026-12

# B. From a linked tree and from a subfolder it still answers with the MAIN checkout's .work (ruling 4).
want "from a linked tree" "$W/trees/rows/ROW1-2/Sib37" "$TMP/tree1" tree row ROW1-2 Sib37
want "from a folder of a linked tree" "$W/rows/ROW1-2" "$TMP/tree1/sub" row ROW1-2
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
  refused "session name [$bad_name]" 64 "refused" "$R" tree row ROW1-2 "$bad_name"
done
refused "empty name" 64 "refused" "$R" row ""
# A refused name is printed ESCAPED (bytes outside 0x20-0x7E and a backslash as \xNN): one line, no raw control or escape byte; same in both twins.
for nm in "$(printf 'a\033[31mb')" "$(printf 'a\nb')" "$(printf 'a\177b')" "$(printf 'a\\ b')"; do
  refused "escaped refusal" 64 "refused name" "$R" row "$nm"
  [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] && ok || bad "the refusal is not one line: $OUT"
  printf '%s' "$OUT" | LC_ALL=C grep -q "$(printf '[\001-\010\013-\037\177]')" && bad "a raw control byte in: $OUT" || ok
done
refused "escaped refusal text" 64 'refused name '"'"'a\x1B[31mb'"'"'' "$R" row "$(printf 'a\033[31mb')"
refused "escaped refusal text (backslash)" 64 'a\x5C b' "$R" row "$(printf 'a\\ b')"
refused "no kind" 64 "usage" "$R"
refused "unknown kind" 64 "usage" "$R" nonsense x
refused "tree without a name" 64 "usage" "$R" tree row ROW1-2
long="$(printf 'a%.0s' $(seq 1 190))"
refused "path over 200 characters" 64 "200" "$R" row "$long"
want "a long name under the cap" "$W/rows/$(printf 'b%.0s' $(seq 1 100))" "$R" row "$(printf 'b%.0s' $(seq 1 100))"

# D2. ONE name rule for both twins, with no locale dependence: a name holds printable ASCII only (bytes 0x21 to 0x7E), judged on bytes.
#     A non-ASCII or invalid-UTF-8 name is refused with 64 and the same line by both twins, never a traceback, under both locales.
EMSP="$(printf 'a\342\200\203b')"; NEL="$(printf 'a\302\205b')"; NBSP="$(printf 'a\302\240b')"
BADB="$(printf 'a\377b')"; ACC="$(printf 'caf\303\251')"
for lc in C C.UTF-8; do
  export LC_ALL="$lc"
  for nm in "$EMSP" "$NEL" "$NBSP" "$BADB" "$ACC"; do
    refused "[$lc] row name with a non-ASCII byte" 64 "refused name" "$R" row "$nm"
    refused "[$lc] session name with a non-ASCII byte" 64 "refused name" "$R" tree row ROW1-2 "$nm"
    refused "[$lc] seat name with a non-ASCII byte" 64 "refused name" "$R" seat "$nm"
    refused "[$lc] find file with a non-ASCII byte" 64 "refused name" "$R" --find row ROW1-2 "$nm"
    case "$OUT" in *Traceback*) bad "[$lc] a traceback for a non-ASCII name" ;; *) ok ;; esac
  done
  want "[$lc] a plain ASCII name still passes" "$W/rows/Ab.9_x~" "$R" row 'Ab.9_x~'
done
unset LC_ALL
refused "a DEL byte" 64 "refused name" "$R" row "$(printf 'a\177b')"
refused "a tab" 64 "refused name" "$R" row "$(printf 'a\tb')"
refused "a newline" 64 "refused name" "$R" row "$(printf 'a\nb')"
# --find row X "" is refused like row X "" (the empty file was dropped before).
refused "empty row name" 64 "empty" "$R" row ""
refused "find with an empty file" 64 "empty" "$R" --find row ROW1-2 ""
refused "find with an empty row" 64 "empty" "$R" --find row ""
refused "empty seat ref (find)" 64 "empty" "$R" --find seat ""

# D3. The 200-byte cap, measured from the ROOT's length (not from the mktemp path, not from the number in the message):
#     a path of exactly 200 bytes passes, 201 is refused; the same for a --find row path with its file, and for a root with a
#     multi-byte character (bytes count, not characters).
fill() { printf "$1%.0s" $(seq 1 "$2"); }
LB="$(printf '%s' "$W" | LC_ALL=C wc -c | tr -d ' ')"
nrow=$((200 - LB - 6))     # "$W/rows/" is LB+6 bytes
at="$(fill c $nrow)"
want "cap: a row path of exactly 200 bytes" "$W/rows/$at" "$R" row "$at"
refused "cap: a row path of 201 bytes" 64 "cap" "$R" row "${at}c"
nfile=$((200 - LB - 8))    # "$W/rows/X/" is LB+8 bytes
atf="$(fill d $nfile)"
want "cap: a --find row file path of exactly 200 bytes" "$W/rows/X/$atf" "$R" --find row X "$atf"
refused "cap: a --find row file path of 201 bytes" 64 "cap" "$R" --find row X "${atf}d"
export KIT_WORK_ROOT="$TMP/$(printf '\303\251')"
LX="$(printf '%s' "$KIT_WORK_ROOT" | LC_ALL=C wc -c | tr -d ' ')"
nx=$((200 - LX - 6)); atx="$(fill e $nx)"
want "cap: counts bytes of a multi-byte root (200)" "$KIT_WORK_ROOT/rows/$atx" "$R" row "$atx"
refused "cap: counts bytes of a multi-byte root (201)" 64 "cap" "$R" row "${atx}e"
unset KIT_WORK_ROOT

# E. Not a git repository: exit 1 and one line.
NG="$TMP/notgit"; mkdir -p "$NG"
refused "not a repo" 1 "not inside a git" "$NG" row X

# F. work_find: the new path, else the old scratch path (read fallback), else the new path. It never makes anything.
OLD="$H/.orcastration-kit/scratch/2026/December"
want "find: nothing exists" "$W/rows/ROW9-1" "$R" --find row ROW9-1
mkdir -p "$OLD/ROW9-1" "$H/.orcastration-kit/scratch/seat/Orca"
want "find: only the old row folder" "$OLD/ROW9-1" "$R" --find row ROW9-1
want "find: a file of the old row folder" "$OLD/ROW9-1/verdict.md" "$R" --find row ROW9-1 verdict.md
want "find: only the old seat folder" "$H/.orcastration-kit/scratch/seat/Orca" "$R" --find seat Orca
mkdir -p "$W/rows/ROW9-1"
want "find: the new one wins" "$W/rows/ROW9-1" "$R" --find row ROW9-1
mkdir -p "$W/seat/Orca"
want "find: the new seat folder wins" "$W/seat/Orca" "$R" --find seat Orca
# The NEWEST of two old row folders wins (by modified time, not by folder name order): one row where the first folder in name order is
# newer, one where the last is; both twins must agree.
OLDN="$H/.orcastration-kit/scratch/2026/November"
mkdir -p "$OLD/ROW9-2" "$OLDN/ROW9-2" "$OLD/ROW9-3" "$OLDN/ROW9-3"
touch -d '2026-12-20 10:00' "$OLD/ROW9-2";  touch -d '2026-11-20 10:00' "$OLDN/ROW9-2"
touch -d '2026-12-01 10:00' "$OLD/ROW9-3";  touch -d '2026-12-22 10:00' "$OLDN/ROW9-3"
want "find: newest of two old folders (the first by name)" "$OLD/ROW9-2" "$R" --find row ROW9-2
want "find: newest of two old folders (the last by name)" "$OLDN/ROW9-3" "$R" --find row ROW9-3
want "find: newest old folder with a file" "$OLDN/ROW9-3/v.txt" "$R" --find row ROW9-3 v.txt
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
# A failed --make: the same single stderr line from both twins (no tool text), exit 1.
rm -rf "$W"; : > "$W"
run "$R" --make row Z;           eq "make fails: row (exit)" 1 "$RC";  eq "make fails: row (stderr)" "work-path: cannot make $W/rows/Z" "$OUT"
run "$R" --make tree row Z S;    eq "make fails: tree (exit)" 1 "$RC"; eq "make fails: tree (stderr)" "work-path: cannot make $W/trees/rows/Z" "$OUT"
run "$R" --make row Z f.txt;     eq "make fails: row file (stderr)" "work-path: cannot make $W/rows/Z" "$OUT"
rm -f "$W"

# H. The bash functions themselves (what a script that sources the lib calls).
fn="$(cd "$R" && HOME="$H" bash -c '. "$1" && work_root && work_path tree row A B && work_find row A' _ "$LIB" 2>&1)"
eq "functions" "$W
$W/trees/rows/A/B
$W/rows/A" "$fn"

# I. A project that does nothing behaves as today (ruling 1): no script, hook, skill, template or agent names the helper yet,
#    (the two hooks of piece 2 are the only callers; tests/worktree-guard-work.test.sh pins them),
#    the evidence dir default is the old scratch root, and the helper never reads a key a project did not write.
callers="$(cd "$ROOT" && grep -rlIE 'lib-work\.sh|(^|[^A-Za-z_])work_paths|work-path\.sh|KIT_WORK_ROOT' scripts hooks skills agents templates station extras plugins 2>/dev/null | grep -vE '^(scripts/lib-work\.sh|scripts/work-path\.sh|hooks/lib/work_paths\.py)$' | sort | tr '\n' ' ')"
# Piece 4 adds retro-worktrees.sh (it reads the key: with it on, the retro removes nothing).
# Piece 3 (the makers and readers; tests/work-makers.test.sh pins their behavior) added: nightly-main.sh and brief.sh source the lib, seat-merge.sh
# sources it and names work-path.sh in a refusal, and four skills name work-path.sh in their order text. Every one reads the key first.
eq "only the named files name the helper (pieces 2 to 5: the two hooks, the install lists and work-init.sh and its manifest of piece 5, nightly-main.sh, retro-worktrees.sh, seat-merge.sh, brief.sh and the order text of four skills, piece 6: the archive command, the sweep section and the shared verdict library; the layout texts of piece 6: the template, the brief template and the orchestrate skill)" "hooks/discard-guard.py hooks/worktree-guard.sh scripts/bootstrap.sh scripts/disk-sweep.sh scripts/kit-copy-hashes.txt scripts/lib-builder-worktree.sh scripts/nightly-main.sh scripts/retro-worktrees.sh scripts/seat-merge.sh scripts/work-archive.sh scripts/work-init.sh skills/assemble-train/SKILL.md skills/audit-train/SKILL.md skills/falsify/SKILL.md skills/kit-init/SKILL.md skills/orchestrate/SKILL.md skills/orient-brief/brief.sh skills/orient-read/SKILL.md templates/ORCHESTRATION.md templates/briefs/_TEMPLATE.md " "$callers"
grep -qF 'evidence dir:   ~/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/' "$ROOT/templates/ORCHESTRATION.md" && ok || bad "the evidence dir default changed"
grep -qF 'work_root' "$ROOT/templates/ORCHESTRATION.md" && ok || bad "the overlay template no longer names work_root (the layout texts of piece 6 document the key where a project reads)"

echo "work-paths: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
