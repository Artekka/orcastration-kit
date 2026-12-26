#!/usr/bin/env bash
# Tests for the work-folder rules of the two hooks (work folder row, piece 2): hooks/worktree-guard.sh (a Write/Edit in the main
# checkout) and hooks/discard-guard.py (a `git worktree add`). They read the layout through scripts/lib-work.sh (shell twin) and
# hooks/lib/work_paths.py (Python twin), and must agree on the root. Fake HOME and fake repos; nothing outside the temp dir is touched.
# KIT_TEST_ROOT=<kit tree> runs the same cases against another tree (a RED proof against the base).
set -u
unset TMUX TMUX_PANE KIT_WORK_ROOT CLAUDE_PROJECT_DIR KIT_HOOKS_CHECK_ONLY ALLOW_WORK_LAYOUT
ROOT="${KIT_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
GUARD="$ROOT/hooks/worktree-guard.sh"; DG="$ROOT/hooks/discard-guard.py"; LIB="$ROOT/scripts/lib-work.sh"; PYL="$ROOT/hooks/lib/work_paths.py"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2', got '$3'"; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
lacks() { case "$3" in *"$2"*) bad "$1: '$2' must not be in: $3" ;; *) ok ;; esac; }
export HOME="$TMP/home"; mkdir -p "$HOME"
P="$TMP/projects"; R="$P/proj"; mkdir -p "$R"
git -C "$R" init -q . && git -C "$R" config user.email t@example.com && git -C "$R" config user.name T
mkdir -p "$R/docs/orchestration" "$R/src"; : > "$R/docs/orchestration/.kit-hooks"; : > "$R/src/a.ts"
printf '.work/\n.env\nbuild/\nenvwork/\n' > "$R/.gitignore"
conf() { printf '%s\n' "$@" > "$R/docs/orchestration/ORCHESTRATION.md"; }
conf "worktrees: enforced"
git -C "$R" add .gitignore docs src && git -C "$R" commit -q -m init
R="$(cd "$R" && pwd -P)"; P="$(dirname "$R")"; W="$R/.work"
mkdir -p "$W/trees/rows/ROW1" "$W/rows/ROW1" "$W/seat/Orca" "$W/logs/2026-12-24" "$W/archive/2026-12"
git -C "$R" worktree add -q --detach "$W/trees/rows/ROW1/Sib1" >/dev/null 2>&1
T="$W/trees/rows/ROW1/Sib1"; mkdir -p "$T/sub"

# guard <cwd> <file> [env assignments]: runs the REAL worktree-guard.sh; prints "PASS" or "REFUSE <reason>".
guard() {
  local cwd="$1" f="$2" j out; shift 2
  j="$(python3 -c 'import json,sys; sys.stdout.write(json.dumps({"tool_name":"Write","cwd":sys.argv[1],"tool_input":{"file_path":sys.argv[2]}},ensure_ascii=False))' "$cwd" "$f")"
  out="$(printf '%s' "$j" | env "$@" bash "$GUARD" 2>&1)"
  if [ -z "$out" ]; then echo PASS; else echo "REFUSE $out"; fi
}
both() {  # <PASS|REFUSE> <label> <file> [env]: the same answer from cwd = the main checkout and from cwd = a tree
  local want="$1" label="$2" f="$3"; shift 3
  for c in "$R" "$T"; do
    r="$(guard "$c" "$f" "$@")"; case "$r" in "$want"*) ok ;; *) bad "$label (cwd ${c##*/}): want $want, got ${r:0:200}" ;; esac
  done
}

# A. Key off, `worktrees: enforced`: the four work folders pass when git ignores them; every other verdict is today's.
both PASS   "rows folder file"        "$W/rows/ROW1/v.txt"
both PASS   "seat folder file"        "$W/seat/Orca/n.txt"
both PASS   "logs folder file"        "$W/logs/2026-12-24/a.log"
both PASS   "archive folder file"     "$W/archive/2026-12/z.txt"
both PASS   "row folder not made yet" "$W/rows/NEWROW/deep/v.txt"
both PASS   "a file inside a tree"    "$T/f.txt"
both REFUSE "trees folder, not in a tree" "$W/trees/rows/ROW1/loose.txt"
both REFUSE "an unknown folder of .work"  "$W/other/x.txt"
both REFUSE "ignored .env outside the work root" "$R/.env"
both REFUSE "ignored build/ outside the work root" "$R/build/x.js"
both REFUSE "tracked source file"     "$R/src/a.ts"
both REFUSE "CLAUDE.md in the main checkout" "$R/CLAUDE.md"
both PASS   "docs/orchestration stays editable" "$R/docs/orchestration/BOARD.md"
both PASS   "the default log stays editable"    "$R/docs/timeline/build-log.md"
both PASS   "outside the project"     "$TMP/elsewhere.txt"
r="$(guard "$T" ".work/rows/ROW1/v.txt")"; eq "relative path from a tree cwd" PASS "${r%% *}"

# A2. The pass resolves the path first: "..", a link that is the file, a link in the part below, a dangling link.
mkdir -p "$W/rows/ROW1/../seat" 2>/dev/null
ln -sf "$R/src/a.ts" "$W/rows/ROW1/filelink"; ln -sfn "$R/docs" "$W/rows/ROW1/dirlink"; ln -sfn "$TMP/nowhere" "$W/rows/ROW1/dangling"
both REFUSE ".. leaving the folders (existing)"     "$W/rows/ROW1/../../../src/a.ts"
both REFUSE ".. leaving the folders (not made yet)" "$W/rows/NEW/../../../src/a.ts"
both PASS   ".. that resolves back inside the folder" "$W/rows/ROW1/../ROW1/v.txt"
both REFUSE ".. not made yet, resolving inside is refused (cannot be resolved)" "$W/rows/NEW/../ROW1/v.txt"
both REFUSE ".. up to .env"                         "$W/rows/../../.env"
both REFUSE "the file itself is a link"             "$W/rows/ROW1/filelink"
both REFUSE "a link to a folder, file below it"     "$W/rows/ROW1/dirlink/x.md"
both REFUSE "a dangling link in the part below"     "$W/rows/ROW1/dangling/x.txt"

# A3. The root follows the team key and the env, and a folder git does not ignore does not pass.
conf "worktrees: enforced" "work_root: build/work   # ignored by git"
both PASS   "key root: rows"          "$R/build/work/rows/ROW1/v.txt"
both REFUSE "key root: the old .work no longer passes" "$W/rows/ROW1/v.txt"
conf "worktrees: enforced" "work_root: pubwork"
both REFUSE "work root that git does not ignore" "$R/pubwork/rows/ROW1/v.txt"
conf "worktrees: enforced"
both PASS   "env root"   "$R/envwork/rows/ROW1/v.txt" KIT_WORK_ROOT="$R/envwork"
both REFUSE "env root: .work no longer passes" "$W/rows/ROW1/v.txt" KIT_WORK_ROOT="$R/envwork"

# A4. The refusal text names the helper command, never a typed path; the file name is printed escaped.
r="$(guard "$R" "$R/src/a.ts")"
has "text: names the tree command" "--make tree row <row> <session>" "$r"
lacks "text: no sibling-folder order" "git worktree add ../" "$r"
r="$(guard "$R" "$R/src/$(printf 'a\177b\303\251').ts")"
has "text: DEL escaped" 'x7F' "$r"; has "text: non-ASCII escaped" 'xC3' "$r"
case "$r" in *$'\177'*) bad "text: a raw DEL reached the output" ;; *) ok ;; esac

# A4b. The command the refusal prints must WORK in a project that holds no scripts/work-path.sh (the fixture has none): it names the
#      kit's own copy by absolute path (derived from the hook's location); extract it from the text, run it, follow it.
[ ! -e "$R/scripts/work-path.sh" ] && ok || bad "fixture: the project must not hold scripts/work-path.sh"
r="$(guard "$R" "$R/src/a.ts")"
hc="$(printf '%s' "$r" | python3 -c 'import re,sys; t=sys.stdin.read().replace(chr(92)*2,chr(92)); m=re.search(r"bash ((?:\\ |\S)+) --make tree row <row> <session>", t); print(m.group(1) if m else "")')"
eq "text: the helper is the kit's own copy, by absolute path" "$(printf %q "$ROOT/scripts/work-path.sh")" "$hc"
out="$(cd "$R" && eval "bash $hc --make tree row ROWX SESSX 2>&1")"; rc=$?
eq "text: the printed command exits 0" 0 "$rc"; eq "text: it prints a path under the work root" "$W/trees/rows/ROWX/SESSX" "$out"
git -C "$R" worktree add -q -b followed "$out" >/dev/null 2>&1 && ok || bad "text: git worktree add on the printed path failed"
git -C "$R" worktree remove --force "$out" >/dev/null 2>&1; git -C "$R" branch -q -D followed >/dev/null 2>&1

# A5. The switches: no marker, or `worktrees: advised` = allow everything (as today).
rm -f "$R/docs/orchestration/.kit-hooks"; both PASS "no marker" "$R/src/a.ts"; : > "$R/docs/orchestration/.kit-hooks"
conf "worktrees: advised"; both PASS "advised" "$R/src/a.ts"; conf "worktrees: enforced"

ln -sfn "$R" "$TMP/rlink"
# B. work_layout: enforced: a NEW file directly in the folder that holds the project is refused (key off = allowed).
: > "$P/old.txt"; mkdir -p "$P/otherdir"
both PASS   "key off: new file in the parent folder" "$P/new.txt"
conf "worktrees: enforced" "work_layout: enforced"
both REFUSE "key on: new file in the parent folder" "$P/new.txt"
r="$(guard "$R" "$P/new.txt")"
has "layout text: the key" "work_layout" "$r"; has "layout text: the row command" "--make row <row>" "$r"
r="$(guard "$TMP/rlink" "$P/new10.txt")"; case "$r" in REFUSE*) ok ;; *) bad "key on: a session cwd reached through a link still finds the project's parent: ${r:0:120}" ;; esac
both PASS   "key on: an existing file there is edited" "$P/old.txt"
both PASS   "key on: a file in a folder that is not a project" "$P/otherdir/x.txt"
both REFUSE "key on: a NEW folder below the parent (the dumpster)" "$P/newdir/x.txt"
both REFUSE "key on: a new folder two levels down" "$P/newdir2/a/b/x.txt"
both PASS   "key on: a new subfolder inside a folder that exists there" "$P/otherdir/newsub/x.txt"
both PASS   "key on: override in the hook environment (file)" "$P/new9.txt" ALLOW_WORK_LAYOUT=1
both PASS   "key on: override in the hook environment (folder)" "$P/newdir9/x.txt" ALLOW_WORK_LAYOUT=1
r="$(guard "$R" "$P/newdir/x.txt")"; has "layout text: a new folder is named" "work_layout" "$r"
hc="$(printf '%s' "$r" | python3 -c 'import re,sys; t=sys.stdin.read().replace(chr(92)*2,chr(92)); m=re.search(r"bash ((?:\\ |\S)+) --make row <row>", t); print(m.group(1) if m else "")')"
eq "layout text: the helper is the kit's own copy, by absolute path" "$(printf %q "$ROOT/scripts/work-path.sh")" "$hc"
out="$(cd "$R" && eval "bash $hc --make row ROWY 2>&1")"; rc=$?; eq "layout text: the printed command exits 0" 0 "$rc"; eq "layout text: it prints a path under the work root" "$W/rows/ROWY" "$out"
for v in "work_layout: on" "# work_layout: enforced" "work_layout: advised"; do   # the HOOK itself, not only the lib function
  conf "worktrees: enforced" "$v"; both PASS "hook: key spelled [$v] is off" "$P/spell.txt"
done
conf "worktrees: enforced" "work_layout: enforced"
both PASS   "key on: a file inside the project (work folder)" "$W/rows/ROW1/v.txt"
both REFUSE "key on: tracked file in the main checkout (as before)" "$R/src/a.ts"
conf "worktrees: advised" "work_layout: enforced"
both REFUSE "key on, worktrees advised: parent folder still refused" "$P/new2.txt"
rm -f "$R/docs/orchestration/.kit-hooks"; both PASS "key on, no marker" "$P/new3.txt"; : > "$R/docs/orchestration/.kit-hooks"
conf "worktrees: enforced"

REALGIT="$(command -v git)"
# B2. A tree whose .git file holds a RELATIVE gitdir (git 2.48+ with --relative-paths writes it): resolved against the folder of the .git
#     file, never against the hook's own working folder; from the tree root and from a subfolder, the parent-folder refusal still holds.
git -C "$R" worktree add -q --detach "$W/trees/rows/ROW1/Rel" >/dev/null 2>&1
TR="$W/trees/rows/ROW1/Rel"; mkdir -p "$TR/sub/deeper"
gd="$(sed -n 's/^gitdir: //p' "$TR/.git")"
printf 'gitdir: %s\n' "$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$gd" "$TR")" > "$TR/.git"
case "$(cat "$TR/.git")" in "gitdir: ../"*) ok ;; *) bad "fixture: the .git file is not relative: $(cat "$TR/.git")" ;; esac
git -C "$TR" rev-parse --show-toplevel >/dev/null 2>&1 && ok || bad "fixture: git cannot use the relative .git file"
conf "worktrees: enforced" "work_layout: enforced"
for c in "$TR" "$TR/sub" "$TR/sub/deeper"; do
  r="$(guard "$c" "$P/relnew.txt")";   case "$r" in REFUSE*) ok ;; *) bad "relative .git, cwd ${c#"$TR"}: a new file in the parent was not refused: ${r:0:100}" ;; esac
  r="$(guard "$c" "$P/reldir/x.txt")"; case "$r" in REFUSE*) ok ;; *) bad "relative .git, cwd ${c#"$TR"}: a new top-level folder was not refused: ${r:0:100}" ;; esac
  r="$(guard "$c" "$P/otherdir/x.txt")"; case "$r" in PASS*) ok ;; *) bad "relative .git, cwd ${c#"$TR"}: a file in an existing folder must pass: ${r:0:100}" ;; esac
done
r="$(guard "$TR/sub" "$P/old.txt")"; eq "relative .git: an existing file in the parent passes" PASS "${r%% *}"
# When the resolved path is not a usable main checkout the hook asks git (never passes on a guess): a stub git answers the worktree list.
mkdir -p "$TMP/fakecwd" "$TMP/fakegit"; printf 'gitdir: ../nowhere/.git/worktrees/Z\n' > "$TMP/fakecwd/.git"
printf '#!/bin/sh\ncase "$*" in *"worktree list"*) echo "worktree %s"; exit 0 ;; esac\nexec "%s" "$@"\n' "$R" "$REALGIT" > "$TMP/fakegit/git"; chmod +x "$TMP/fakegit/git"
r="$(guard "$TMP/fakecwd" "$P/fallback.txt" PATH="$TMP/fakegit:$PATH")"; case "$r" in REFUSE*) ok ;; *) bad "an unusable main checkout path must fall back to git, not pass: ${r:0:100}" ;; esac
conf "worktrees: enforced"
for c in "$TR" "$TR/sub"; do r="$(guard "$c" "$P/relnew2.txt")"; eq "relative .git, key off: unchanged (passes)" PASS "${r%% *}"; done
conf "worktrees: enforced" "work_layout: enforced"

# C. discard-guard: `git worktree add` outside <work_root>/trees is refused only under the key; one parser (the tool's own).
dg() {  # <cwd> <command> [env assignments] -> "rc=N <stderr>"
  local cwd="$1" cmd="$2" j rc err; shift 2
  j="$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","cwd":sys.argv[1],"tool_input":{"command":sys.argv[2]}}))' "$cwd" "$cmd")"
  err="$(printf '%s' "$j" | env -i PATH="$PATH" HOME="$HOME" KIT_HOOKS_CHECK_ONLY=1 "$@" python3 -I "$DG" 2>&1 >/dev/null)"; rc=$?
  printf 'rc=%s %s' "$rc" "$err"
}
dgwant() {  # <rc> <label> <cwd> <command> [env]
  local want="$1" label="$2"; shift 2; local r; r="$(dg "$@")"
  case "$r" in "rc=$want"*) ok ;; *) bad "$label: want rc=$want, got ${r:0:240}" ;; esac
}
conf "worktrees: enforced"
dgwant 0 "key off: a worktree add anywhere" "$R" "git worktree add ../proj-s1 -b k1"
conf "worktrees: enforced" "work_layout: enforced"
dgwant 0 "key on: inside trees/rows"        "$R" "git worktree add $W/trees/rows/ROW2/S2 -b k2"
dgwant 0 "key on: inside trees/cloud"       "$R" "git worktree add -b k3 $W/trees/cloud/ROW2-build"
dgwant 0 "key on: relative path inside trees" "$R" "git worktree add .work/trees/rows/ROW2/S3 -b k4"
dgwant 2 "key on: a sibling folder"         "$R" "git worktree add ../proj-s1 -b k5"
dgwant 2 "key on: --detach loose in the parent" "$R" "git worktree add --detach $P/loose"
dgwant 2 "key on: inside .work but not in trees" "$R" "git worktree add $W/rows/ROW2/S4 -b k6"
dgwant 2 "key on: a folder that only starts like trees (trees-x)" "$R" "git worktree add $W/trees-x/S -b k20"
dgwant 2 "key on: .. leaving trees"         "$R" "git worktree add $W/trees/../x -b k7"
dgwant 2 "key on: git -C from another cwd"  "$TMP" "git -C $R worktree add $P/loose2 -b k8"
dgwant 2 "key on: after a cd and &&"        "$TMP" "cd $R && git worktree add ../loose3 -b k9"
dgwant 2 "key on: inside bash -c"           "$R" "bash -c 'git worktree add ../loose4 -b k10'"
dgwant 2 "key on: from a tree cwd"          "$T" "git worktree add ../../../../../../../proj-s5 -b k11"
dgwant 0 "key on: the override prefix"      "$R" "ALLOW_WORK_LAYOUT=1 git worktree add ../proj-s6 -b k12"
dgwant 0 "key on: a path only a substitution knows (fail open)" "$R" 'git worktree add "$(mktemp -d)" -b k13'
dgwant 0 "key on: not a worktree add"       "$R" "git worktree list"
dgwant 0 "key on: not a repo (fail open)"   "$TMP" "git worktree add ../x"
r="$(dg "$R" "git worktree add ../proj-s1 -b k5")"
hc="$(printf '%s' "$r" | python3 -c 'import re,sys; t=sys.stdin.read().replace(chr(92)*2,chr(92)); m=re.search(r"bash (\x27[^\x27]*\x27|(?:\\ |\S)+) --make tree row <row> <session>", t); print(m.group(1) if m else "")')"
eq "layout refusal: the helper is the kit's own copy, by absolute path" "$ROOT/scripts/work-path.sh" "$(eval "printf %s $hc")"   # this text uses shlex.quote (single quotes), the others printf %q
out="$(cd "$R" && eval "bash $hc --make tree row ROWZ SESSZ 2>&1")"; rc=$?
eq "layout refusal: the printed command exits 0 in a project without the script" 0 "$rc"; eq "layout refusal: it prints a path under the work root" "$W/trees/rows/ROWZ/SESSZ" "$out"
has "layout refusal names the trees root" "$W/trees" "$r"
r="$(dg "$R" "git worktree add $P/$(printf 'q\177r') -b k14")"
case "$r" in *$'\177'*) bad "layout refusal: a raw DEL reached stderr" ;; *) has "layout refusal: DEL escaped" 'x7F' "$r" ;; esac
# L2. `git worktree move` obeys the same rule (the destination is the second positional word of the one parser).
dgwant 0 "key on: move inside trees"        "$R" "git worktree move $T $W/trees/rows/ROW1/Sib1b"
dgwant 2 "key on: move an existing tree out" "$R" "git worktree move $T $P/dump"
dgwant 2 "key on: move out, relative"        "$R" "git worktree move $T ../dump"
dgwant 2 "key on: move with -f"              "$R" "git worktree move -f $T ../dump"
dgwant 2 "key on: a path that starts with - after --" "$R" "git worktree add -b k40 -- -loose"
dgwant 2 "key on: move after --"             "$R" "git worktree move -- $T ../dump"
dgwant 2 "key on: add inside trees, then move out" "$R" "git worktree add $W/trees/rows/ROW5/X -b m1 && git worktree move $W/trees/rows/ROW5/X ../dump"
dgwant 0 "key on: add then move, both inside trees" "$R" "git worktree add $W/trees/rows/ROW5/X -b m1 && git worktree move $W/trees/rows/ROW5/X $W/trees/rows/ROW5/Y"
dgwant 2 "key on: git -C then move out"      "$TMP" "git -C $R worktree move $T $P/dump"
dgwant 0 "key on: worktree list/remove/prune are not moves" "$R" "git worktree remove $T --force"
r="$(dg "$R" "git worktree move $T ../dump")"; has "move refusal names the helper" "--make tree row <row> <session>" "$r"
conf "worktrees: enforced"
dgwant 0 "key off: move out"                "$R" "git worktree move $T ../dump"
conf "worktrees: enforced" "work_layout: enforced"
# O3 : a tree INSIDE trees/ must have a shape the helper makes: rows/<row>/<session>, trains/<n>, cloud/<row>-<kind>, export, nightly.
dgwant 2 "O3 key on: a tree loose in trees/"          "$R" "git worktree add $W/trees/loose -b o1"
dgwant 2 "O3 key on: --detach, relative, loose"       "$R" "git worktree add --detach .work/trees/loose2"
dgwant 2 "O3 key on: rows/<row> with no session"      "$R" "git worktree add $W/trees/rows/ROW2 -b o2"
dgwant 2 "O3 key on: a tree inside a session folder"  "$R" "git worktree add $W/trees/rows/ROW2/S2/x -b o3"
dgwant 2 "O3 key on: the trees folder itself"         "$R" "git worktree add $W/trees -b o4"
dgwant 2 "O3 key on: trees/trains/<n>/x"              "$R" "git worktree add $W/trees/trains/7/x -b o5"
dgwant 2 "O3 key on: trees/rows alone"                "$R" "git worktree add $W/trees/rows -b o6"
dgwant 2 "O3 key on: a move to a loose place"         "$R" "git worktree move $T $W/trees/loose3"
dgwant 2 "O3 key on: add inside the shape, then move loose" "$R" "git worktree add $W/trees/rows/ROW5/X -b o7 && git worktree move $W/trees/rows/ROW5/X $W/trees/loose4"
dgwant 2 "O3 key on: trees/cloud/<name without the -kind part>" "$R" "git worktree add $W/trees/cloud/nodash -b o12"
dgwant 0 "O3 key on: trees/cloud/<row>-<kind>"        "$R" "git worktree add $W/trees/cloud/ROW2-build -b o13"
dgwant 0 "O3 key on: trees/trains/<n>"                "$R" "git worktree add $W/trees/trains/7 -b o8"
dgwant 0 "O3 key on: trees/export"                    "$R" "git worktree add --detach $W/trees/export"
dgwant 0 "O3 key on: trees/nightly"                   "$R" "git worktree add --detach $W/trees/nightly"
dgwant 0 "O3 key on: rows/<row>/<session>-<kind>"     "$R" "git worktree add $W/trees/rows/ROW2/S2-kit -b o9"
dgwant 0 "O3 key on: the override prefix still allows a loose tree" "$R" "ALLOW_WORK_LAYOUT=1 git worktree add $W/trees/loose5 -b o10"
r="$(dg "$R" "git worktree add $W/trees/loose -b o1")"
has "O3 the refusal names the shape and the helper" "trees/rows/<row>/<session>" "$r"; has "O3 and the make command" "--make tree row <row> <session>" "$r"; has "O3 and says the place is inside trees but not a shape" "not a shape the helper makes" "$r"
has "O3 and names the escape" "ALLOW_WORK_LAYOUT=1" "$r"
r="$(dg "$R" "git worktree add ../proj-s1 -b k5")"; case "$r" in *"not a shape"*) bad "O3 the outside-trees text must not change" ;; *) ok ;; esac
conf "worktrees: enforced"
dgwant 0 "O3 key off: a loose tree in trees/ passes (as before)" "$R" "git worktree add $W/trees/loose6 -b o11"
conf "worktrees: enforced" "work_layout: enforced"

# L3. The overrides: only ALLOW_WORK_LAYOUT turns the layout check off, never ALLOW_DISCARD (prefix or environment); a link inside
#     trees that points out is refused (the target is resolved); a work root reached through a link is judged by where it lives.
dgwant 2 "key on: the ALLOW_DISCARD prefix does not override the layout" "$R" "ALLOW_DISCARD=1 git worktree add ../proj-s7 -b k30"
dgwant 2 "key on: ALLOW_DISCARD in the environment does not override the layout" "$R" "git worktree add ../proj-s8 -b k31" ALLOW_DISCARD=1
dgwant 0 "key on: ALLOW_WORK_LAYOUT in the environment" "$R" "git worktree add ../proj-s9 -b k32" ALLOW_WORK_LAYOUT=1
dgwant 2 "key on: ALLOW_WORK_LAYOUT=0 is no override" "$R" "ALLOW_WORK_LAYOUT=0 git worktree add ../proj-s10 -b k33"
ln -sfn "$P" "$W/trees/out"
dgwant 2 "key on: a link inside trees that points out" "$R" "git worktree add $W/trees/out/x -b k34"
dgwant 2 "key on: a link inside trees that points out (move)" "$R" "git worktree move $T $W/trees/out/y"
ln -sfn "$R" "$TMP/rlink"
dgwant 0 "key on: a work root reached through a link" "$R" "git worktree add $TMP/rlink/envwork/trees/rows/ROW8/S -b k35" KIT_WORK_ROOT="$TMP/rlink/envwork"
printf 'changed\n' >> "$R/src/a.ts"
dgwant 2 "a dirty restore is still refused" "$R" "git checkout -- src/a.ts"
dgwant 0 "ALLOW_DISCARD in the environment still allows a dirty restore" "$R" "git checkout -- src/a.ts" ALLOW_DISCARD=1
git -C "$R" checkout -q -- src/a.ts
conf "worktrees: enforced"

# D. One root for both hooks: with a non-default `work_root:` key and with KIT_WORK_ROOT set, the shell twin and the Python twin
#    print the same root, and each hook honors it (the guard passes under it, the other hook allows a tree under it).
conf "worktrees: enforced" "work_layout: enforced" "work_root: build/work"
sr="$(cd "$R" && bash -c '. "$1" && work_root' _ "$LIB")"
pr="$(cd "$R" && python3 -I -c 'import importlib.util,sys; s=importlib.util.spec_from_file_location("w",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.work_root())' "$PYL")"
eq "key root: shell twin" "$R/build/work" "$sr"; eq "key root: python twin" "$sr" "$pr"
both PASS "key root: the guard passes under it" "$R/build/work/rows/ROW1/v.txt"
dgwant 0 "key root: a tree under it" "$R" "git worktree add $R/build/work/trees/rows/ROW3/S -b d1"
dgwant 2 "key root: the old .work/trees is outside it" "$R" "git worktree add $W/trees/rows/ROW3/S -b d2"
conf "worktrees: enforced" "work_layout: enforced"
sr="$(cd "$R" && KIT_WORK_ROOT="$R/envwork" bash -c '. "$1" && work_root' _ "$LIB")"
pr="$(cd "$R" && KIT_WORK_ROOT="$R/envwork" python3 -I -c 'import importlib.util,sys; s=importlib.util.spec_from_file_location("w",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.work_root())' "$PYL")"
eq "env root: shell twin" "$R/envwork" "$sr"; eq "env root: python twin" "$sr" "$pr"
both PASS "env root: the guard passes under it" "$R/envwork/rows/ROW1/v.txt" KIT_WORK_ROOT="$R/envwork"
dgwant 0 "env root: a tree under it" "$R" "git worktree add $R/envwork/trees/rows/ROW3/S -b d3" KIT_WORK_ROOT="$R/envwork"
dgwant 2 "env root: .work/trees is outside it" "$R" "git worktree add $W/trees/rows/ROW3/S -b d4" KIT_WORK_ROOT="$R/envwork"
conf "worktrees: enforced"

# E. The layout key in both twins.
conf "work_layout: enforced   # on"
a="$(cd "$R" && bash -c '. "$1" && work_layout_enforced && echo on || echo off' _ "$LIB")"
b="$(cd "$R" && python3 -I -c 'import importlib.util,sys; s=importlib.util.spec_from_file_location("w",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print("on" if m.layout_enforced() else "off")' "$PYL")"
eq "layout key on (shell)" on "$a"; eq "layout key on (python)" on "$b"
conf "work_layout: advised"
a="$(cd "$R" && bash -c '. "$1" && work_layout_enforced && echo on || echo off' _ "$LIB")"
b="$(cd "$R" && python3 -I -c 'import importlib.util,sys; s=importlib.util.spec_from_file_location("w",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print("on" if m.layout_enforced() else "off")' "$PYL")"
eq "layout key advised (shell)" off "$a"; eq "layout key advised (python)" off "$b"
for v in "work_layout: on" "# work_layout: enforced" "work_layout: advised"; do
  conf "$v"
  a="$(cd "$R" && bash -c '. "$1" && work_layout_enforced && echo on || echo off' _ "$LIB")"
  b="$(cd "$R" && python3 -I -c 'import importlib.util,sys; s=importlib.util.spec_from_file_location("w",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print("on" if m.layout_enforced() else "off")' "$PYL")"
  eq "layout key [$v] (shell)" off "$a"; eq "layout key [$v] (python)" off "$b"
done
conf "worktrees: enforced"

# G. Speed: with the key off a Write that creates something new starts NO extra git process for the layout key (the key is read from
#    the main checkout's file with shell builtins first). A stub git on PATH logs every call.
mkdir -p "$TMP/gitlog"; REALGIT="$(command -v git)"
printf '#!/bin/sh\necho "$@" >> "%s/calls"\nexec "%s" "$@"\n' "$TMP/gitlog" "$REALGIT" > "$TMP/gitlog/git"; chmod +x "$TMP/gitlog/git"
gitcalls() {  # <cwd> <file> -> number of git processes the hook starts
  rm -f "$TMP/gitlog/calls"; guard "$1" "$2" PATH="$TMP/gitlog:$PATH" >/dev/null; [ -f "$TMP/gitlog/calls" ] && wc -l < "$TMP/gitlog/calls" | tr -d ' ' || echo 0
}
conf "worktrees: enforced"
c_old="$(gitcalls "$T" "$T/src/a.ts")"; c_new="$(gitcalls "$T" "$T/src/newfile.ts")"; c_out="$(gitcalls "$T" "$TMP/gitlog/newfile.txt")"
eq "key off: a new file in a tree starts as many git processes as an existing one" "$c_old" "$c_new"
eq "key off: a new file outside any repo starts one git process (as before)" 1 "$c_out"
conf "worktrees: enforced" "work_layout: enforced"
c_on="$(gitcalls "$T" "$T/src/newfile.ts")"
eq "key on: a new file inside a tree starts no git call for the layout either" "$c_old" "$c_on"
c_rel_old="$(gitcalls "$TR" "$TR/src/a.ts")"; c_rel_new="$(gitcalls "$TR" "$TR/src/newfile.ts")"
eq "relative .git, key on: a new file in the tree starts no extra git process" "$c_rel_old" "$c_rel_new"
conf "worktrees: enforced"

# F. work_paths._git has a timeout: a git that hangs gives "no repository" (None) quickly instead of hanging the hook.
# The proof is the ORDER of events, not a clock (a bound on the call's seconds is a bound on machine speed). The fake git logs "start PID" and
# would log "done PID" only after a finite 30 s sleep, so a call without the timeout returns only after "done" and the test goes red instead
# of hanging. subprocess.run kills its child with SIGKILL (no trap can catch it), so there is no "term" line: the proof is that the call has
# returned (this line runs) with no "done" logged, and that every fake git that started is dead. The VALUE is pinned without a clock too: the
# snippet wraps subprocess.run and logs the timeout keyword it receives BEFORE it starts the child, so every call must have got
# GIT_TIMEOUT_S (2) and a _git that ignores the override and uses its own default goes red. The limit is 2 s so that a kill before the fake
# writes "start" is very unlikely; and an early kill cannot make the case red anyway: it needs a logged timeout (written before the child
# starts), not a "start" line, and the dead-child and no-done checks hold for a child killed at any moment.
mkdir -p "$TMP/slowbin"; SLOG="$TMP/slowgit.log"; SPIDS="$TMP/slowgit.pids"; STO="$TMP/slowgit.timeouts"; : > "$SLOG"; : > "$SPIDS"; : > "$STO"
cat > "$TMP/slowbin/git" <<'SLOWGIT'
#!/bin/sh
echo "start $$" >> "$SLOW_LOG"
sleep 30 & echo $! >> "$SLOW_PIDS"
wait
echo "done $$" >> "$SLOW_LOG"
SLOWGIT
chmod +x "$TMP/slowbin/git"
res="$(cd "$R" && SLOW_LOG="$SLOG" SLOW_PIDS="$SPIDS" SLOW_TO="$STO" PATH="$TMP/slowbin:$PATH" python3 -I -c 'import importlib.util,os,subprocess,sys
real = subprocess.run
def rec(*a, **k):
    open(os.environ["SLOW_TO"], "a").write(repr(k.get("timeout")) + "\n")
    return real(*a, **k)
subprocess.run = rec
s=importlib.util.spec_from_file_location("w",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); m.GIT_TIMEOUT_S=2; print(m.main_checkout())' "$PYL" 2>&1)"
eq "a hanging git: no repository, no traceback" "None" "$res"
nto="$(grep -c . "$STO")"; [ "$nto" -ge 1 ] && ok || bad "the hook never ran a git (timeouts logged=$nto)"
eq "a hanging git: every git call got the configured timeout (2.0 s as set, not a default)" 0 "$(grep -vcx 2 "$STO")"
eq "a hanging git: the call returned before any git ended by itself (no done line)" 0 "$(grep -c '^done ' "$SLOG")"
alive=0; while read -r w gp; do [ "$w" = start ] && kill -0 "$gp" 2>/dev/null && alive=$((alive+1)); done < "$SLOG"
eq "a hanging git: every git that started was killed by the timeout" 0 "$alive"
while read -r sp; do kill "$sp" 2>/dev/null; done < "$SPIDS"   # the sleeps the killed gits left behind

echo "worktree-guard-work: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
