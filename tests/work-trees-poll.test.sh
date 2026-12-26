#!/usr/bin/env bash
# Tests for the seat's work-tree poll and removal command (R4 of the work folder row):
#   scripts/work-trees-poll.sh (read-only list of landed trees that still stand), scripts/work-tree-remove.sh (removes ONE of them),
#   the shared helpers in scripts/lib-builder-worktree.sh, and retro-worktrees.sh under the team key `work_layout: enforced`.
# Safety: every repo is a throwaway under mktemp (a bare "origin" plus a clone); HOME and git config are temp; /proc and the Claude
# account folders are FAKE (BW_PROC_ROOT, BW_CLAUDE_CONFIG_DIRS), so no real session or process decides anything; no network, no tmux.
# Run: bash tests/work-trees-poll.test.sh   (needs bash, git, python3)
set -u
unset TMUX TMUX_PANE GIT_OPTIONAL_LOCKS BW_LIVE_SESSIONS_FILE BW_EXEMPT_PIDS KIT_REMOVAL_LOG_DIR RETRO_EMPTY_KEEP_HOURS SEAT_MERGE_IDLE_MINUTES
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
POLL="$ROOT/scripts/work-trees-poll.sh"; RM="$ROOT/scripts/work-tree-remove.sh"; RW="$ROOT/scripts/retro-worktrees.sh"; LIB="$ROOT/scripts/lib-builder-worktree.sh"
command -v python3 >/dev/null 2>&1 || { echo "work-trees-poll: SKIP (no python3)"; exit 0; }
pass=0; fail=0; SANDBOXES=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local d; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do chmod -R u+rwx "$d" 2>/dev/null; rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }

# sandbox: SB/origin.git (bare), SB/work (the clone = the main checkout), a fake /proc and fake account folders, a temp HOME.
# SB/work/.gitignore ignores *.env so an ignored, NON-cache file can be made.
sandbox() {
  SB="$(mktemp -d)"; SANDBOXES+=("$SB"); SB="$(cd "$SB" && pwd -P)"
  git init -q --bare -b main "$SB/origin.git"
  git clone -q "$SB/origin.git" "$SB/work" 2>/dev/null; G -C "$SB/work" checkout -q -b main
  printf '*.env\n' > "$SB/work/.gitignore"; echo hi > "$SB/work/README.md"
  G -C "$SB/work" add .gitignore README.md; G -C "$SB/work" commit -q -m seed; G -C "$SB/work" push -q origin main; G -C "$SB/work" fetch -q origin
  mkdir -p "$SB/proc" "$SB/cfg" "$SB/home"
  export HOME="$SB/home" BW_PROC_ROOT="$SB/proc" BW_CLAUDE_CONFIG_DIRS="$SB/cfg"
}
# tree <path> <branch> <merged 0|1>: a worktree at <path> on a new branch at origin/main; merged=1 puts one commit of it on origin/main.
# Files are aged 3 hours so the idle check passes. Sets TREE.
tree() {
  local path=$1 br=$2
  mkdir -p "$(dirname "$path")"
  G -C "$SB/work" worktree add -q -b "$br" "$path" origin/main
  if [ "$3" = 1 ]; then
    echo x > "$path/${br//\//-}.txt"; G -C "$path" add . ; G -C "$path" commit -q -m "feat: $br"
    G -C "$path" push -q origin "$br:main"; G -C "$SB/work" fetch -q origin
  fi
  find "$path" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} + 2>/dev/null
  touch -d '3 hours ago' "$SB/work/.git/worktrees/$(basename "$path")/commondir" 2>/dev/null
  TREE="$path"
}
# a live session standing in <folder>
session() { local pid=$1 dir=$2; mkdir -p "$SB/proc/$pid" "$SB/cfg/sessions" "$SB/cfg/projects/p"
  printf '%s (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 777 0 0\n' "$pid" > "$SB/proc/$pid/stat"
  printf '{"pid": %s, "sessionId": "s-%s", "cwd": "%s", "procStart": "777"}\n' "$pid" "$pid" "$dir" > "$SB/cfg/sessions/$pid.json"
  printf '{"type":"user","cwd":"%s"}\n' "$dir" > "$SB/cfg/projects/p/s-$pid.jsonl"; }
poll() { (cd "$SB/work" && bash "$POLL" "$@" 2>&1; echo "rc=$?"); }
rmv()  { (cd "$SB/work" && bash "$RM" "$@" 2>&1; echo "rc=$?"); }
LOG() { echo "$SB/home/.orcastration-kit/work-tree-removals.log"; }
nlog() { [ -f "$(LOG)" ] && wc -l < "$(LOG)" | tr -d ' ' || echo 0; }
line_of() { printf '%s\n' "$2" | grep -F -- "$1" | head -1; }

# ── A. the poll ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
sandbox; out="$(poll)"; has "A1 no trees: a count line" "work-trees-poll: 0 landed trees, 0 removable, 0 kept" "$out"; has "A1 exit 0" "rc=0" "$out"
sandbox; tree "$SB/work/.work/trees/rows/R1/s1" r1/a 1; a="$TREE"
out="$(poll)"; l="$(line_of "$a" "$out")"
has "A2 a landed, clean, idle nested tree is listed" "$a" "$l"
eq "A2 the columns: path, row, branch, state, live, what" "$(printf '%s\tR1\tr1/a\tCLEAN\t-\tremovable: bash scripts/work-tree-remove.sh %s' "$a" "$a")" "$l"
has "A2 the count" "work-trees-poll: 1 landed trees, 1 removable, 0 kept" "$out"
hasnt "A2 the main checkout never shows" "$SB/work	" "$out"
[ -d "$a" ] && ok || bad "A2 the poll removed a tree"
eq "A2 and the trees git lists are unchanged" 2 "$(git -C "$SB/work" worktree list | wc -l | tr -d ' ')"
# an old tree outside .work/trees shows too, with row "-"
sandbox; tree "$SB/old-tree" r2/b 1; out="$(poll)"; has "A3 an old tree elsewhere shows, row -" "$(printf '%s\t-\tr2/b\tCLEAN' "$SB/old-tree")" "$out"
# a tip NOT on the default branch is not listed
sandbox; tree "$SB/wip" r3/c 0; echo y > "$SB/wip/y.txt"; G -C "$SB/wip" add .; G -C "$SB/wip" commit -q -m own; out="$(poll)"
hasnt "A4 a tree whose tip is not on origin/main is not listed" "r3/c" "$out"
# DIRTY: tracked change, untracked file, ignored non-cache file
sandbox; tree "$SB/t1" d/one 1; echo more >> "$SB/t1/README.md"; out="$(poll)"; l="$(line_of "$SB/t1" "$out")"
has "A5 a tracked change reads DIRTY" "$(printf 'd/one\tDIRTY')" "$l"; hasnt "A5 and is not offered" "removable:" "$l"
sandbox; tree "$SB/t2" d/two 1; echo n > "$SB/t2/notes.txt"; out="$(poll)"; l="$(line_of "$SB/t2" "$out")"
has "A6 an untracked file reads DIRTY" "$(printf 'd/two\tDIRTY')" "$l"; hasnt "A6 not offered" "removable:" "$l"
sandbox; tree "$SB/t3" d/three 1; echo k > "$SB/t3/secret.env"; out="$(poll)"; l="$(line_of "$SB/t3" "$out")"
has "A7 an ignored file that is not a cache reads DIRTY" "$(printf 'd/three\tDIRTY')" "$l"; hasnt "A7 not offered" "removable:" "$l"
# LIVE: a session in the tree or a subfolder; a session in /x/ab does not mark /x/a; a session in tree A marks neither main nor tree B
sandbox; tree "$SB/a" l/a 1; tree "$SB/ab" l/ab 1; tree "$SB/b" l/b 1; mkdir -p "$SB/a/sub/deeper"; session 301 "$SB/a/sub/deeper"
out="$(poll)"
has "A8 a session in a subfolder marks the tree LIVE" "$(printf 'l/a\tCLEAN\tLIVE')" "$out"
has "A8 the live tree is not offered" "$(printf 'LIVE\ta live session')" "$out"
has "A8 /x/ab is not marked by a session in /x/a" "$(printf 'l/ab\tCLEAN\t-\tremovable')" "$out"
has "A8 tree B is not marked" "$(printf 'l/b\tCLEAN\t-\tremovable')" "$out"
session 302 "$SB/work/.work/trees/rows/R9/zz"; mkdir -p "$SB/work/.work/trees/rows/R9/zz"
tree "$SB/work/.work/trees/rows/R9/s1" l/n 1; session 303 "$SB/work/.work/trees/rows/R9/s1/src"; mkdir -p "$SB/work/.work/trees/rows/R9/s1/src"
out="$(poll)"; has "A9 a session in a nested tree marks that tree" "$(printf 'l/n\tCLEAN\tLIVE')" "$out"
# an unreadable session may stand anywhere: LIVE?
sandbox; tree "$SB/q" l/q 1; mkdir -p "$SB/proc/401" "$SB/cfg/sessions"; printf '{torn' > "$SB/cfg/sessions/401.json"; out="$(poll)"
has "A10 a session that cannot be read marks every tree LIVE?" "$(printf 'l/q\tCLEAN\tLIVE?')" "$out"
# EMPTY-NEW: a tree with no commit of its own is a builder that has not started
sandbox; tree "$SB/e" e/new 0; touch "$SB/work/.git/worktrees/e/commondir"; out="$(poll)"; l="$(line_of "$SB/e" "$out")"
has "A11 an empty fresh tree is listed as EMPTY-NEW" "EMPTY-NEW" "$l"; hasnt "A11 and not offered" "removable:" "$l"
out="$(cd "$SB/work" && RETRO_EMPTY_KEEP_HOURS=0 bash "$POLL" 2>&1)"; has "A11 the rule is the shared one: keep hours 0 offers it" "removable:" "$(line_of "$SB/e" "$out")"
# a path with a space, and a prunable tree (folder gone, still registered)
sandbox; tree "$SB/with space/t" s/sp 1; out="$(poll)"; has "A12 a path with a space is one line" "$(printf '%s\t-\ts/sp\tCLEAN' "$SB/with space/t")" "$out"
has "A12 the command is quoted for a shell" "work-tree-remove.sh $(printf '%q' "$SB/with space/t")" "$out"
sandbox; tree "$SB/gone" g/one 1; rm -rf "$SB/gone"; out="$(poll)"; l="$(line_of "$SB/gone" "$out")"
has "A13 a registered tree whose folder is gone: a GONE line, no crash" "$(printf 'g/one\tGONE')" "$l"; has "A13 exit 0" "rc=0" "$out"; hasnt "A13 not offered" "removable:" "$l"
# a detached tree on main
sandbox; mkdir -p "$SB/dt"; G -C "$SB/work" worktree add -q --detach "$SB/dt" origin/main; out="$(poll)"; l="$(line_of "$SB/dt" "$out")"
has "A14 a detached tree is listed" "(detached)" "$l"; hasnt "A14 never offered" "removable:" "$l"
# usage and outside a repo
sandbox; out="$(cd "$SB/work" && bash "$POLL" extra 2>&1; echo "rc=$?")"; has "A15 an argument is a usage error" "rc=2" "$out"
out="$(cd "$SB" && bash "$POLL" 2>&1; echo "rc=$?")"; has "A15 outside a repository: exit 2" "rc=2" "$out"
# it works from inside a tree (the tree it runs in is never offered)
sandbox; tree "$SB/me" m/e 1; out="$(cd "$SB/me" && bash "$POLL" 2>&1)"; hasnt "A16 the tree the poll runs in is not offered" "removable: bash scripts/work-tree-remove.sh $SB/me" "$out"

# ── B. the removal command ───────────────────────────────────────────────────────────────────────────────────────────────────
sandbox; tree "$SB/work/.work/trees/rows/R1/s1" b/one 1; a="$TREE"; tip=$(git -C "$a" rev-parse HEAD)
out="$(rmv "$a")"; has "B1 removed" "work-tree-remove: removed $a" "$out"; has "B1 exit 0" "rc=0" "$out"
[ ! -d "$a" ] && ok || bad "B1 the tree is still there"
[ -n "$(git -C "$SB/work" branch --list b/one)" ] && ok || bad "B1 the branch ref was deleted (it must stay)"
eq "B1 exactly one log line" 1 "$(nlog)"
IFS=$'\t' read -r t_ p_ b_ s_ w_ x_ < "$(LOG)"
eq "B1 log: path" "$a" "$p_"; eq "B1 log: branch" "b/one" "$b_"; eq "B1 log: the tip sha" "$tip" "$s_"; eq "B1 log: who" "work-tree-remove" "$w_"; eq "B1 log: no sixth field" "" "$x_"
case "$t_" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ok ;; *) bad "B1 log: time is UTC ISO: $t_" ;; esac
# every refusal: exit 2, a "refused" line, the tree stays, NO log line
refused() {  # <label> <path> [args...]
  local label=$1 path=$2 before out; shift 2; before=$(nlog)
  out="$(rmv "$@" "$path")"
  has "$label: refused" "work-tree-remove: refused" "$out"; has "$label: exit 2" "rc=2" "$out"
  [ -e "$path" ] && ok || bad "$label: the path is gone"
  eq "$label: a refused removal writes no log line" "$before" "$(nlog)"
  REFUSAL="$out"
}
sandbox; tree "$SB/x1" r/tracked 1; echo more >> "$SB/x1/README.md"; refused "B2 tracked change" "$SB/x1"; has "B2 says why" "uncommitted or untracked" "$REFUSAL"
sandbox; tree "$SB/x2" r/untracked 1; echo n > "$SB/x2/notes.txt"; refused "B3 untracked file" "$SB/x2"; has "B3 names the file" "notes.txt" "$REFUSAL"
sandbox; tree "$SB/x3" r/ignored 1; echo k > "$SB/x3/secret.env"; refused "B4 ignored non-cache file" "$SB/x3"
sandbox; tree "$SB/x4" r/live 1; mkdir -p "$SB/x4/deep"; session 501 "$SB/x4/deep"; refused "B5 live session in a subfolder" "$SB/x4"; has "B5 says so" "live session" "$REFUSAL"
sandbox; tree "$SB/x5" r/unlanded 0; echo y > "$SB/x5/y.txt"; G -C "$SB/x5" add .; G -C "$SB/x5" commit -q -m own; refused "B6 tip not on the default branch" "$SB/x5"; has "B6 says so" "not on origin/main" "$REFUSAL"
sandbox; tree "$SB/x6" r/moved 1; echo z > "$SB/x6/z.txt"; G -C "$SB/x6" add .; G -C "$SB/x6" commit -q -m after-merge; refused "B7 a branch that moved after the merge" "$SB/x6"
sandbox; refused "B8 the main checkout" "$SB/work"; has "B8 says so" "main checkout" "$REFUSAL"
sandbox; mkdir -p "$SB/plain/dir"; refused "B9 a plain folder outside the project" "$SB/plain/dir"; has "B9 says so" "does not list" "$REFUSAL"
sandbox; git init -q "$SB/other"; G -C "$SB/other" commit -q --allow-empty -m s; G -C "$SB/other" worktree add -q "$SB/other-wt" -b o/x; refused "B10 a tree of another project" "$SB/other-wt"
sandbox; before=$(nlog); out="$(rmv "$SB/nope")"; has "B11 a path that does not exist is refused" "rc=2" "$out"; eq "B11 no log line" "$before" "$(nlog)"
sandbox; tree "$SB/x7" r/empty 0; touch "$SB/work/.git/worktrees/x7/commondir"; refused "B12 EMPTY-NEW" "$SB/x7"; has "B12 says so" "EMPTY-NEW" "$REFUSAL"
sandbox; mkdir -p "$SB/x8"; G -C "$SB/work" worktree add -q --detach "$SB/x8" origin/main; refused "B13 a detached tree" "$SB/x8"; has "B13 says detached" "detached HEAD" "$REFUSAL"
sandbox; tree "$SB/x9" r/self 1; out="$(cd "$SB/x9" && bash "$RM" "$SB/x9" 2>&1; echo "rc=$?")"; has "B14 the tree it runs in is refused" "rc=2" "$out"; [ -d "$SB/x9" ] && ok || bad "B14 removed itself"
sandbox; tree "$SB/x10" r/locked 1; G -C "$SB/work" worktree lock "$SB/x10"; refused "B15 a locked tree (git's own guard, never --force)" "$SB/x10"
sandbox; tree "$SB/x11" r/gone 1; rm -rf "$SB/x11"; before=$(nlog); out="$(rmv "$SB/x11")"; has "B16 a tree whose folder is gone is refused (prune is not this command)" "rc=2" "$out"; eq "B16 no log line" "$before" "$(nlog)"
# the default branch is origin/HEAD's target, not a typed main: a tree landed on main only, in a clone whose default is develop
sandbox; G -C "$SB/work" push -q origin main:develop; G -C "$SB/work" fetch -q origin; tree "$SB/dv" dv/one 1; G -C "$SB/work" remote set-head origin develop
out="$(poll)"; hasnt "B22 a tip not on the clone's default branch is not listed" "dv/one" "$out"
out="$(rmv "$SB/dv")"; has "B22 the command refuses it, naming the default branch" "its tip is not on origin/develop" "$out"; [ -d "$SB/dv" ] && ok || bad "B22 removed"
# --dry-run, usage
sandbox; tree "$SB/d1" r/dry 1; out="$(rmv --dry-run "$SB/d1")"; has "B17 --dry-run says would remove" "work-tree-remove: would remove $SB/d1" "$out"; [ -d "$SB/d1" ] && ok || bad "B17 dry run removed it"; eq "B17 no log line" 0 "$(nlog)"
out="$(rmv)"; has "B18 no path: usage, exit 2" "rc=2" "$out"; out="$(rmv a b)"; has "B18 two paths: usage" "rc=2" "$out"; out="$(rmv --force "$SB/d1")"; has "B18 an unknown option is refused (there is no --force)" "rc=2" "$out"
# a tree with a space; and a nested tree removed leaves its row folder alone (the command removes ONE tree)
sandbox; tree "$SB/with space/t" s/sp 1; out="$(rmv "$SB/with space/t")"; has "B19 a path with a space is removed" "removed $SB/with space/t" "$out"
# a log that cannot be written: the removal stands, one line on stderr
sandbox; tree "$SB/lg" r/log 1; mkdir -p "$SB/home/.orcastration-kit"; mkdir "$SB/home/.orcastration-kit/work-tree-removals.log"; out="$(rmv "$SB/lg")"
has "B20 an unwritable log is said" "removal log: could not write" "$out"; [ ! -d "$SB/lg" ] && ok || bad "B20 the tree should be removed (the log is not a gate)"
# the poll and the command agree: every "removable" line is removed, every other line is refused
sandbox; tree "$SB/p1" p/one 1; tree "$SB/p2" p/two 1; echo n > "$SB/p2/n.txt"; tree "$SB/p3" p/three 1; mkdir -p "$SB/p3/s"; session 601 "$SB/p3/s"
out="$(poll)"
for p in p1 p2 p3; do
  l="$(line_of "$SB/$p" "$out")"; r="$(rmv --dry-run "$SB/$p")"
  case "$l" in *removable:*) has "B21 $p: poll removable = command would remove" "would remove" "$r" ;; *) has "B21 $p: poll kept = command refused" "refused" "$r" ;; esac
done

# ── C. the lib helpers ───────────────────────────────────────────────────────────────────────────────────────────────────────
eq "C1 clean" CLEAN "$(. "$LIB"; bw_state_of_reason 'a process (pid 3) has its cwd inside it')"
eq "C1 clean for a branch reason" CLEAN "$(. "$LIB"; bw_state_of_reason 'branch x has 2 commit(s) not on origin/main')"
eq "C1 dirty: uncommitted" DIRTY "$(. "$LIB"; bw_state_of_reason 'it has uncommitted or untracked files (?? a)')"
eq "C1 dirty: ignored" DIRTY "$(. "$LIB"; bw_state_of_reason 'it has an ignored file that is not rebuildable output (a.env)')"
eq "C1 dirty: skip-worktree" DIRTY "$(. "$LIB"; bw_state_of_reason 'it has a skip-worktree or assume-unchanged file (S a)')"
eq "C1 dirty: git could not say" DIRTY "$(. "$LIB"; bw_state_of_reason 'git status failed (x)')"
eq "C1 gone" GONE "$(. "$LIB"; bw_state_of_reason 'its directory is gone; the entry is stale (the seat or Art runs `git worktree prune`; a builder or reader leaves it)')"
eq "C1 empty reason = clean" CLEAN "$(. "$LIB"; bw_state_of_reason '')"
# the cache: a set cache decides the live check (no helper run); unset = the old path
sandbox; tree "$SB/c1" c/one 1; mkdir -p "$SB/c1/in"
r="$(cd "$SB/work" && . "$LIB" && _BW_SESSIONS_CACHE=$(printf '9\t%s' "$SB/c1/in") && worktree_removal_blocker "$SB/c1" c/one "")"; has "C2 a cached session list keeps the tree" "a live session (pid 9) stands in it" "$r"
r="$(cd "$SB/work" && . "$LIB" && _BW_SESSIONS_CACHE="" && worktree_removal_blocker "$SB/c1" c/one "")"; eq "C2 an empty cache: no session, removable" "" "$r"
# who is logged: seat-merge writes the same line shape
sandbox; tree "$SB/c2" c/two 1; ( cd "$SB/work" && . "$LIB" && KIT_REMOVAL_LOG_DIR="$SB/logs" bw_remove_logged "$SB/c2" c/two seat-merge ) 2>&1
eq "C3 a log dir override is used, with the who" "seat-merge" "$(cut -f5 "$SB/logs/work-tree-removals.log")"; eq "C3 the kit home stays untouched" no "$([ -e "$SB/home/.orcastration-kit" ] && echo yes || echo no)"

# ── D. retro-worktrees.sh under the team key ─────────────────────────────────────────────────────────────────────────────────
keyon() { mkdir -p "$SB/work/docs/orchestration"; printf 'work_layout: enforced\n' > "$SB/work/docs/orchestration/ORCHESTRATION.md"; }
rwr() { (cd "$SB/work" && bash "$RW" --prefix "$1" 2>&1; echo "rc=$?"); }
sandbox; tree "$SB/work/.work/trees/rows/R1/s1" s9/a 1; a="$TREE"; out="$(rwr s9/)"
has "D1 key off: a landed clean tree is removed (today's retro)" "retro-worktrees: removed $a" "$out"; has "D1 summary" "retro-worktrees: removed 1, kept 0" "$out"
sandbox; keyon; tree "$SB/work/.work/trees/rows/R1/s1" s9/a 1; a="$TREE"; out="$(rwr s9/)"
has "D2 key on: a LANDED clean tree is NOT removed, it is named for the seat" "retro-worktrees: kept $a: the seat removes it at the merge (landed, CLEAN): tell the seat" "$out"
[ -d "$a" ] && ok || bad "D2 the retro removed a tree with the key on"; has "D2 summary" "retro-worktrees: removed 0, kept 1" "$out"
sandbox; keyon; tree "$SB/b" s9/b 0; echo y > "$SB/b/y.txt"; G -C "$SB/b" add .; G -C "$SB/b" commit -q -m own; echo dirty >> "$SB/b/README.md"; out="$(rwr s9/)"
has "D3 key on: an unlanded, dirty tree is named with both facts" "(not landed, DIRTY): tell the seat" "$out"; [ -d "$SB/b" ] && ok || bad "D3 removed"
sandbox; keyon; tree "$SB/c" s9/c 1; out="$(cd "$SB/work" && bash "$RW" --prefix s9/ --dry-run 2>&1)"; has "D4 key on, --dry-run: nothing would be removed" "would remove 0, kept 1" "$out"
sandbox; printf 'work_layout: advised\n' > /dev/null; mkdir -p "$SB/work/docs/orchestration"; printf 'work_layout: advised\n' > "$SB/work/docs/orchestration/ORCHESTRATION.md"; tree "$SB/d" s9/d 1; out="$(rwr s9/)"
has "D5 any value but enforced is key off" "retro-worktrees: removed $SB/d" "$out"
# key off, byte for byte: the retro's lines for a landed clean tree, an unmerged tree and a dirty landed tree, and its summary
sandbox; tree "$SB/k1" s8/a 1; tree "$SB/k2" s8/b 0; echo y > "$SB/k2/y.txt"; G -C "$SB/k2" add .; G -C "$SB/k2" commit -q -m own; tree "$SB/k3" s8/c 1; echo w >> "$SB/k3/README.md"
out="$(rwr s8/)"
eq "D6 key off: the three lines and the summary, exactly" "$(printf 'retro-worktrees: removed %s\nretro-worktrees: kept %s: branch s8/b is not merged into origin/main\nretro-worktrees: kept %s: it has uncommitted or untracked files ( M README.md)\nretro-worktrees: removed 1, kept 2\nrc=0' "$SB/k1" "$SB/k2" "$SB/k3")" "$(printf '%s\n' "$out" | grep -v 'TEST SEAM')"
# static pins: the empty-tree rule lives once, in the lib, and does not pipe git into grep -q (pipefail reads grep's early exit as no match)
eq "D7 retro-worktrees.sh no longer holds its own empty-tree rule" 0 "$(grep -c '^empty_fresh_reason()' "$RW")"
eq "D7 the lib does not pipe the reflog into grep" 0 "$(grep -c 'reflog show.*| *grep' "$LIB")"
# the sandbox of the poll test never reads a real session: every run above had the seams set
has "D8 the seams are set for every check" "BW_PROC_ROOT=$SB/proc" "$(cd "$SB/work" && bash -c '. "$0"; worktree_removal_blocker "$1" "" "" 2>&1' "$LIB" "$SB/k1")"

# ── E. the reader's fix round (LOW-1, LOW-3, LOW-4, LOW-5) ────────────────────────────────────────────────────────────────────
# LOW-1: the session helper failing (exit 3: the registry folder cannot be listed) means NOTHING is offered and the command refuses
if [ "$(id -u)" != 0 ]; then
  sandbox; tree "$SB/f1" f/one 1; mkdir -p "$SB/cfg/sessions"; chmod 000 "$SB/cfg/sessions"
  out="$(poll)"; hasnt "E1 helper failing: the poll offers nothing" "removable:" "$out"; has "E1 the LIVE column says LIVE?" "$(printf 'f/one\tCLEAN\tLIVE?')" "$out"; has "E1 and the count is 0 removable" "0 removable" "$out"
  out="$(rmv "$SB/f1")"; has "E1 the command refuses" "rc=2" "$out"; has "E1 naming the live-session check" "the live-session check could not run" "$out"; [ -d "$SB/f1" ] && ok || bad "E1 removed"
  eq "E1 no log line" 0 "$(nlog)"
  chmod 700 "$SB/cfg/sessions"
fi
# LOW-3: every git call the poll and the command make has GIT_OPTIONAL_LOCKS=0 (a wrapper records it), and a held index.lock neither
# fails nor stalls the poll and is left as it was; no other tree gets a lock
sandbox; tree "$SB/g1" g/one 1; tree "$SB/g2" g/two 1; mkdir -p "$SB/bin"; REALGIT="$(command -v git)"
printf '#!/bin/sh\necho "$*|${GIT_OPTIONAL_LOCKS-unset}" >> "%s/git-env.log"\nexec "%s" "$@"\n' "$SB" "$REALGIT" > "$SB/bin/git"; chmod +x "$SB/bin/git"
g1gd="$(git -C "$SB/g1" rev-parse --absolute-git-dir)"; echo held > "$g1gd/index.lock"
out="$(cd "$SB/work" && PATH="$SB/bin:$PATH" timeout 60 bash "$POLL" 2>&1; echo "rc=$?")"
has "E2 a held index.lock does not fail the poll" "rc=0" "$out"; has "E2 both trees are still listed" "g/two" "$out"
eq "E2 the held lock is untouched" held "$(cat "$g1gd/index.lock")"; eq "E2 no other tree got a lock" 0 "$(find "$SB/g2" "$(git -C "$SB/g2" rev-parse --absolute-git-dir)" -name index.lock 2>/dev/null | wc -l | tr -d ' ')"
[ -s "$SB/git-env.log" ] && ok || bad "E2 the wrapper saw no git call"
eq "E2 every git call of the poll had GIT_OPTIONAL_LOCKS=0" 0 "$(grep -vc '|0$' "$SB/git-env.log")"
rm -f "$g1gd/index.lock" "$SB/git-env.log"; (cd "$SB/work" && PATH="$SB/bin:$PATH" bash "$RM" --dry-run "$SB/g2" >/dev/null 2>&1)
[ -s "$SB/git-env.log" ] && ok || bad "E2 the wrapper saw no git call of the command"; eq "E2 every git call of the command had GIT_OPTIONAL_LOCKS=0" 0 "$(grep -vc '|0$' "$SB/git-env.log")"
# the blocker's own status and ls-files reads (seat-merge and retro call it without the scripts' export) also carry it
rm -f "$SB/git-env.log"; (cd "$SB/work" && PATH="$SB/bin:$PATH" bash -c '. "$0"; worktree_removal_blocker "$1" g/two ""' "$LIB" "$SB/g2" >/dev/null 2>&1)
[ "$(grep -cE '^-C .* (status|-c core.quotePath=false ls-files)' "$SB/git-env.log")" -ge 2 ] && ok || bad "E2 the blocker made no status and ls-files call the wrapper saw"
eq "E2 the blocker's status and ls-files reads carry GIT_OPTIONAL_LOCKS=0 on their own" 0 "$(grep -E '^-C .* (status|-c core.quotePath=false ls-files)' "$SB/git-env.log" | grep -vc '|0$')"
# LOW-4: the blocker uses origin's default branch, not a typed origin/main: a clone whose default is develop gets a true answer
sandbox; G -C "$SB/work" push -q origin main:develop; G -C "$SB/work" fetch -q origin; G -C "$SB/work" remote set-head origin develop
mkdir -p "$SB"; G -C "$SB/work" worktree add -q -b dv/land "$SB/dl" origin/develop; echo l > "$SB/dl/l.txt"; G -C "$SB/dl" add .; G -C "$SB/dl" commit -q -m land; G -C "$SB/dl" push -q origin dv/land:develop; G -C "$SB/work" fetch -q origin
find "$SB/dl" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} +; touch -d '3 hours ago' "$SB/work/.git/worktrees/dl/commondir"
out="$(poll)"; has "E3 a tree landed on the default branch (develop) is removable" "$(printf '%s\t-\tdv/land\tCLEAN\t-\tremovable' "$SB/dl")" "$out"
has "E3 the command would remove it" "would remove $SB/dl" "$(rmv --dry-run "$SB/dl")"
G -C "$SB/work" worktree add -q -b dv/own "$SB/do" origin/develop; echo o > "$SB/do/o.txt"; G -C "$SB/do" add .; G -C "$SB/do" commit -q -m own; find "$SB/do" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} +
has "E3 an unlanded commit is counted against origin/develop" "branch dv/own has 1 commit(s) not on origin/develop" "$(cd "$SB/work" && . "$LIB" && worktree_removal_blocker "$SB/do" dv/own "" 2>/dev/null)"
# LOW-5: ONE removal log. Default: the kit state home for seat-merge and the command alike; with a runtime-dir override, the override's
# parent for both (the helper is the one place that decides)
sandbox; eq "E4 default: the log dir is the kit state home" "$SB/home/.orcastration-kit" "$(. "$LIB"; bw_removal_log_dir)"
eq "E4 SEAT_MERGE_RUNTIME_DIR: its parent" "$SB" "$(SEAT_MERGE_RUNTIME_DIR="$SB/rt" bash -c '. "$0"; bw_removal_log_dir' "$LIB")"
eq "E4 KIT_RUNTIME_DIR: its parent" "$SB" "$(KIT_RUNTIME_DIR="$SB/rt" bash -c '. "$0"; bw_removal_log_dir' "$LIB")"
eq "E4 SEAT_MERGE_RUNTIME_DIR wins over KIT_RUNTIME_DIR" "$SB/a" "$(SEAT_MERGE_RUNTIME_DIR="$SB/a/rt" KIT_RUNTIME_DIR="$SB/b/rt" bash -c '. "$0"; bw_removal_log_dir' "$LIB")"
eq "E4 KIT_REMOVAL_LOG_DIR wins over both" "$SB/z" "$(KIT_REMOVAL_LOG_DIR="$SB/z" SEAT_MERGE_RUNTIME_DIR="$SB/a/rt" bash -c '. "$0"; bw_removal_log_dir' "$LIB")"
rm -rf "$SB/home/.orcastration-kit"; tree "$SB/h1" h/one 1; out="$(cd "$SB/work" && SEAT_MERGE_RUNTIME_DIR="$SB/rt" bash "$RM" "$SB/h1" 2>&1)"
eq "E4 the command under an override logs where seat-merge would" 1 "$(wc -l < "$SB/work-tree-removals.log" | tr -d ' ')"; eq "E4 and not in the kit home" no "$([ -e "$SB/home/.orcastration-kit" ] && echo yes || echo no)"
eq "E4 seat-merge.sh no longer picks its own log dir" 0 "$(grep -c 'KIT_REMOVAL_LOG_DIR' "$ROOT/scripts/seat-merge.sh")"

# ── F. detached landed trees: removable only with the team key `work_layout: enforced`; key off = as before ───
# dtree <path> [age: old|new]: a worktree DETACHED at origin/main. old (default): files age 3 hours and the worktree 3 days, so the idle and 24 h
# checks pass. Sets TREE.
dtree() {
  local path=$1 age=${2:-old}
  mkdir -p "$(dirname "$path")"
  G -C "$SB/work" worktree add -q --detach "$path" origin/main
  if [ "$age" = old ]; then
    find "$path" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} + 2>/dev/null
    touch -d '3 days ago' "$SB/work/.git/worktrees/$(basename "$path")/commondir" 2>/dev/null
  fi
  TREE="$path"
}
# thash <tree>: the tree's whole state (git status incl. ignored, HEAD, every file's hash), so "touches nothing" is a state compare
thash() { (cd "$1" && { git status --porcelain --ignored=matching; git rev-parse HEAD; find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs -r sha1sum; } 2>&1 | sha1sum); }
# drefused <label> <path> <fragment>: refused, exit 2, the fragment named, the tree byte-identical, no log line
drefused() {
  local label=$1 path=$2 frag=$3 before h0 h1 out; before=$(nlog); h0=$(thash "$path")
  out="$(rmv "$path")"; h1=$(thash "$path")
  has "$label: refused" "work-tree-remove: refused" "$out"; has "$label: exit 2" "rc=2" "$out"; has "$label: names why" "$frag" "$out"
  eq "$label: the tree is byte-identical" "$h0" "$h1"; eq "$label: no log line" "$before" "$(nlog)"
}
# F1 key on: a clean, idle, landed, detached tree is listed as removable, the command removes it and logs it with branch (detached)
sandbox; keyon; dtree "$SB/work/.work/trees/rows/R1/s1"; a="$TREE"; out="$(poll)"; l="$(line_of "$a" "$out")"
has "F1 the poll offers a landed detached tree" "$(printf '%s\tR1\t(detached)\tCLEAN\t-\tremovable: bash scripts/work-tree-remove.sh' "$a")" "$l"
has "F1 the count" "work-trees-poll: 1 landed trees, 1 removable, 0 kept" "$out"
out="$(rmv --dry-run "$a")"; has "F1 --dry-run would remove it" "would remove $a" "$out"; [ -d "$a" ] && ok || bad "F1 dry run removed it"
out="$(rmv "$a")"; has "F1 the command removes it" "work-tree-remove: removed $a" "$out"; [ ! -e "$a" ] && ok || bad "F1 still there"
eq "F1 one log line, branch (detached)" "(detached)" "$(cut -f3 "$(LOG)")"; eq "F1 who" "work-tree-remove" "$(cut -f5 "$(LOG)")"
eq "F1 git no longer lists it" 1 "$(git -C "$SB/work" worktree list | wc -l | tr -d ' ')"
# F2 key off (also: any value but enforced): the old verdict, word for word
sandbox; dtree "$SB/f2"; out="$(poll)"; l="$(line_of "$SB/f2" "$out")"
has "F2 key off: the old reason" "detached HEAD: no branch to check, remove it by hand if you must" "$l"; hasnt "F2 key off: never offered" "removable:" "$l"
drefused "F2 key off: the command" "$SB/f2" "detached HEAD: no branch to check, remove it by hand if you must"
sandbox; mkdir -p "$SB/work/docs/orchestration"; printf 'work_layout: advised\n' > "$SB/work/docs/orchestration/ORCHESTRATION.md"; dtree "$SB/f2b"
drefused "F2 advised is key off" "$SB/f2b" "detached HEAD: no branch to check"
# F3 not landed: a detached tree whose HEAD holds a commit origin/main lacks is refused and named; the poll does not list it (as for every tree)
sandbox; keyon; dtree "$SB/f3"; echo y > "$SB/f3/y.txt"; G -C "$SB/f3" add .; G -C "$SB/f3" commit -q -m own; find "$SB/f3" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} +
hasnt "F3 the poll does not list an unlanded detached tree" "$SB/f3" "$(poll)"; drefused "F3 not landed" "$SB/f3" "its tip is not on origin/main"
# F4 to F10: each thing git would lose, or a session would miss, refuses by name and touches nothing
sandbox; keyon; dtree "$SB/f4"; echo more >> "$SB/f4/README.md"; drefused "F4 tracked change" "$SB/f4" "uncommitted or untracked"
sandbox; keyon; dtree "$SB/f5"; echo n > "$SB/f5/notes.txt"; drefused "F5 untracked file" "$SB/f5" "notes.txt"
sandbox; keyon; dtree "$SB/f6"; echo k > "$SB/f6/secret.env"; drefused "F6 ignored non-cache file" "$SB/f6" "ignored file that is not rebuildable"
sandbox; keyon; dtree "$SB/f7"; mkdir -p "$SB/f7/deep"; session 701 "$SB/f7/deep"; drefused "F7 live session in a subfolder" "$SB/f7" "live session"
sandbox; keyon; dtree "$SB/f8" new; find "$SB/f8" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} +; drefused "F8 made under 24 h ago" "$SB/f8" "detached tree"
sandbox; keyon; dtree "$SB/f9"; touch "$SB/f9/README.md"; drefused "F9 a file changed in the last 30 min" "$SB/f9" "a file changed in the last"
sandbox; keyon; dtree "$SB/f10"; G -C "$SB/work" worktree lock "$SB/f10"; drefused "F10 a locked tree (never --force)" "$SB/f10" "git refused to remove it"
sandbox; keyon; dtree "$SB/f11"; git -C "$SB/f11" update-index --skip-worktree README.md; drefused "F11 a skip-worktree file" "$SB/f11" "skip-worktree"
# F12 the nightly tree is owned by the nightly run: refused BY NAME even when clean, idle and landed; the poll says the same
sandbox; keyon; dtree "$SB/work/.work/trees/nightly"; n="$TREE"; drefused "F12 the nightly tree" "$n" "nightly"
l="$(line_of "$n" "$(poll)")"; has "F12 the poll keeps it, naming nightly" "nightly" "$l"; hasnt "F12 never offered" "removable:" "$l"
# F16 (read fix round): a commit that ONLY the tree's own HEAD reflog holds (committed in the tree, then `checkout --detach origin/main`): the tree is
# clean, landed, idle and old, but removing it loses the commit. Refused, the commit named, the tree byte-identical.
sandbox; keyon; dtree "$SB/f16"; echo c > "$SB/f16/c.txt"; G -C "$SB/f16" add c.txt; G -C "$SB/f16" commit -q -m own; own=$(git -C "$SB/f16" rev-parse HEAD)
G -C "$SB/f16" checkout -q --detach origin/main; find "$SB/f16" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} + 2>/dev/null
eq "F16 the probe is the real case: clean, landed, and the commit is on no ref" 0 "$(git -C "$SB/work" branch -a --contains "$own" 2>/dev/null | wc -l | tr -d ' ')"
l="$(line_of "$SB/f16" "$(poll)")"; hasnt "F16 the poll does not offer it" "removable:" "$l"; has "F16 the poll names the commit" "${own:0:12}" "$l"
drefused "F16 a commit only the HEAD reflog holds" "$SB/f16" "HEAD reflog holds commit ${own:0:12}"
git -C "$SB/work" cat-file -e "$own" && ok || bad "F16 the commit is gone"
# F17 the same tree, once that commit is on the default branch (landed through a push): the reflog holds only landed commits, so it is removable
sandbox; keyon; dtree "$SB/f17"; echo c > "$SB/f17/c.txt"; G -C "$SB/f17" add c.txt; G -C "$SB/f17" commit -q -m own; G -C "$SB/f17" push -q origin HEAD:main; G -C "$SB/work" fetch -q origin
G -C "$SB/f17" checkout -q --detach origin/main; find "$SB/f17" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} + 2>/dev/null
has "F17 every commit in the reflog is on the default branch: removable" "would remove $SB/f17" "$(rmv --dry-run "$SB/f17")"
# F18 a reflog that cannot be read or is empty keeps the tree (git itself prints nothing and exits 0 for both, so the check is on what it printed)
sandbox; keyon; dtree "$SB/f18"; rm -f "$SB/work/.git/worktrees/f18/logs/HEAD"; drefused "F18 the HEAD reflog is missing" "$SB/f18" "HEAD reflog"
sandbox; keyon; dtree "$SB/f19"; echo garbage > "$SB/work/.git/worktrees/f19/logs/HEAD"; drefused "F18 the HEAD reflog is garbage" "$SB/f19" "HEAD reflog"
# F20 key off: the reflog is not looked at (the old refusal, word for word)
sandbox; dtree "$SB/f20"; rm -f "$SB/work/.git/worktrees/f20/logs/HEAD"; drefused "F20 key off: the old reason" "$SB/f20" "detached HEAD: no branch to check"
# F21 the poll header and the command header say detached removal needs the key
has "F21 the poll header says detached removal needs the key" "removing a detached tree needs work_layout: enforced" "$(sed -n 1,20p "$POLL")"
has "F21 the command header says it too" "a detached tree is refused unless work_layout: enforced" "$(sed -n 1,20p "$RM")"
# F13 the main checkout and the tree the command runs in stay refused (key on)
sandbox; keyon; drefused "F13 the main checkout" "$SB/work" "main checkout"
dtree "$SB/f13"; out="$(cd "$SB/f13" && bash "$RM" "$SB/f13" 2>&1; echo "rc=$?")"; has "F13 the tree it runs in" "rc=2" "$out"; [ -d "$SB/f13" ] && ok || bad "F13 removed itself"
# F14 the poll and the command agree on a mix (key on)
sandbox; keyon; dtree "$SB/m1"; dtree "$SB/m2"; echo n > "$SB/m2/n.txt"; dtree "$SB/m3"; mkdir -p "$SB/m3/s"; session 702 "$SB/m3/s"; tree "$SB/m4" m/branch 1
out="$(poll)"
for p in m1 m2 m3 m4; do
  l="$(line_of "$SB/$p" "$out")"; r="$(rmv --dry-run "$SB/$p")"
  case "$l" in *removable:*) has "F14 $p: poll removable = command would remove" "would remove" "$r" ;; *) has "F14 $p: poll kept = command refused" "refused" "$r" ;; esac
done
has "F14 only the clean detached tree and the clean branch tree are removable" "work-trees-poll: 4 landed trees, 2 removable, 2 kept" "$out"
# F15 key on does not change a BRANCH tree's verdict (the same line as key off)
sandbox; tree "$SB/b1" b/one 1; k0="$(line_of "$SB/b1" "$(poll)")"; keyon; k1="$(line_of "$SB/b1" "$(poll)")"; eq "F15 a branch tree reads the same with the key on" "$k0" "$k1"

# The "directory is gone" reason prints the command it names and runs NOTHING: its text once held `git worktree prune` in backticks inside
# a double-quoted string, so every call pruned every stale entry of the repo the caller stood in (the text lost the command too).
sandbox; tree "$SB/p1" r/p1 1; tree "$SB/p2" r/p2 1; rm -rf "$SB/p1" "$SB/p2"
n0="$(git -C "$SB/work" worktree list | wc -l | tr -d ' ')"
msg="$(cd "$SB/work" && . "$LIB" && worktree_removal_blocker "$SB/p1" r/p1 2>&1)"
n1="$(git -C "$SB/work" worktree list | wc -l | tr -d ' ')"
eq "H1 a gone folder: the other stale entry stays (entry count unchanged)" "$n0" "$n1"
has "H1 the reason prints the command: git worktree prune" 'git worktree prune' "$msg"
has "H1 the reason names who runs it" "the seat or Art runs" "$msg"

echo "work-trees-poll: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
