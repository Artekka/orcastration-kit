#!/usr/bin/env bash
# Tests for the live-session keep of the worktree removal check: scripts/live_session_cwds.py (where each live Claude Code
# session stands now) and its use in worktree_removal_blocker (scripts/lib-builder-worktree.sh, shared by seat-merge.sh,
# retro-worktrees.sh and disk-sweep.sh). Why: a session has no process cwd in its tree between two commands, so a merge's
# cleanup could remove an idle builder's tree and its shell fell back to the main checkout.
# Safety: a fake /proc (BW_PROC_ROOT) and fake account folders (BW_CLAUDE_CONFIG_DIRS, or HOME) under mktemp; no real session
# is read. Run: bash tests/live-sessions.test.sh   (needs bash, git, python3)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
unset BW_LIVE_SESSIONS_FILE BW_PROC_ROOT BW_CLAUDE_CONFIG_DIRS BW_EXEMPT_PIDS
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LS="$ROOT/scripts/live_session_cwds.py"; LIB="$ROOT/scripts/lib-builder-worktree.sh"
command -v python3 >/dev/null 2>&1 || { echo "live-sessions: SKIP (no python3)"; exit 0; }
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }

# ── A. live_session_cwds.py ────────────────────────────────────────────────────────────────────────────────────────────────
P="$TMP/proc"; C="$TMP/cfg"
# proc <pid> [starttime]: a live process in the fake /proc (field 22 of stat = starttime)
proc() { mkdir -p "$P/$1"; printf '%s (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$1" "${2:-777}" > "$P/$1/stat"; }
# rec <cfg> <pid> <sessionId> <launch cwd> [procStart]
rec() { mkdir -p "$1/sessions"; printf '{"pid": %s, "sessionId": "%s", "cwd": "%s", "procStart": "%s"}\n' "$2" "$3" "$4" "${5:-777}" > "$1/sessions/$2.json"; }
# tx <cfg> <sessionId> <cwd...>: a transcript whose entries stand in each folder in turn (the last one wins)
tx() { local c=$1 s=$2 d; shift 2; mkdir -p "$c/projects/p"; : > "$c/projects/p/$s.jsonl"
  for d in "$@"; do printf '{"type":"user","cwd":"%s","x":1}\n' "$d" >> "$c/projects/p/$s.jsonl"; done; }
lsc() { BW_PROC_ROOT="$P" BW_CLAUDE_CONFIG_DIRS="$C" python3 "$LS" 2>"$TMP/err"; echo "rc=$?"; }

proc 101; rec "$C" 101 s-101 /launch/a; tx "$C" s-101 /launch/a /wt/one
out="$(lsc)"; has "a live session's folder is its transcript's last cwd" "$(printf '101\t/wt/one')" "$out"; has "exit 0" "rc=0" "$out"
proc 102; rec "$C" 102 s-102 /launch/b
has "no transcript yet: the launch folder" "$(printf '102\t/launch/b')" "$(lsc)"
proc 103; rec "$C" 103 s-103 /launch/c; mkdir -p "$C/projects/p"; printf '{"type":"meta"}\n' > "$C/projects/p/s-103.jsonl"
has "a transcript with no cwd at all (no tool has run): the launch folder" "$(printf '103\t/launch/c')" "$(lsc)"
rec "$C" 104 s-104 /launch/d
hasnt "a record whose pid is not alive is not a session" "104" "$(lsc)"
proc 105 999; rec "$C" 105 s-105 /launch/e 555
hasnt "a reused pid (start time differs) is not the session" "105" "$(lsc)"
proc 106; mkdir -p "$C/sessions"; printf '{torn' > "$C/sessions/106.json"
has "a live pid whose record cannot be read: ? (it may stand anywhere)" "$(printf '106\t?')" "$(lsc)"
# a second account folder is read too
C2="$TMP/cfg2"; proc 107; rec "$C2" 107 s-107 /launch/f; tx "$C2" s-107 /wt/two
out="$(BW_PROC_ROOT="$P" BW_CLAUDE_CONFIG_DIRS="$C:$C2" python3 "$LS" 2>/dev/null)"
has "every account folder is read" "$(printf '107\t/wt/two')" "$out"; has "and the first one still" "$(printf '101\t/wt/one')" "$out"
# the default folders: $HOME/.claude and every $HOME/.claude-* that holds <pid>.json records; another tool's folder is ignored
H="$TMP/home"; mkdir -p "$H"; rec "$H/.claude" 101 s-101 /launch/home1; rec "$H/.claude-acct2" 107 s-107 /launch/home2
mkdir -p "$H/.claude-tool/sessions"; printf '{}' > "$H/.claude-tool/sessions/0a1b-uuid.json"
out="$(env -u CLAUDE_CONFIG_DIR HOME="$H" BW_PROC_ROOT="$P" python3 "$LS" 2>&1)"
has "default: ~/.claude" "$(printf '101\t/launch/home1')" "$out"; has "default: ~/.claude-<account>" "$(printf '107\t/launch/home2')" "$out"
hasnt "a ~/.claude-* folder with no pid records is not an account (no skip noise)" ".claude-tool" "$out"
# a sessions folder that exists and cannot be listed: exit 3 (the caller keeps every tree)
if [ "$(id -u)" != 0 ]; then
  C3="$TMP/cfg3"; mkdir -p "$C3/sessions"; chmod 000 "$C3/sessions"
  out="$(BW_PROC_ROOT="$P" BW_CLAUDE_CONFIG_DIRS="$C3" python3 "$LS" 2>/dev/null; echo "rc=$?")"; chmod 700 "$C3/sessions"
  has "an unlistable sessions folder: exit 3" "rc=3" "$out"
fi
# no /proc at all (macOS): nothing is live, nothing printed, exit 0
out="$(BW_PROC_ROOT="$TMP/none" BW_CLAUDE_CONFIG_DIRS="$C" python3 "$LS" 2>/dev/null; echo "rc=$?")"
eq "no /proc: nothing printed, exit 0" "rc=0" "$out"

# ── B. worktree_removal_blocker keeps a tree a live session stands in ──────────────────────────────────────────────────────
SB="$TMP/repo"; git init -q --bare -b main "$SB/origin.git"; git clone -q "$SB/origin.git" "$SB/work" 2>/dev/null
G -C "$SB/work" checkout -q -b main; echo hi > "$SB/work/README.md"; G -C "$SB/work" add README.md; G -C "$SB/work" commit -q -m seed
G -C "$SB/work" push -q origin main; G -C "$SB/work" fetch -q origin
G -C "$SB/work" worktree add -q -b row/a "$SB/wt-a" origin/main
find "$SB/wt-a" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} +
WT="$(cd "$SB/wt-a" && pwd -P)"
EMPTYP="$TMP/emptyproc"; mkdir -p "$EMPTYP"
# blk [env pairs...]: the blocker's reason for wt-a (stdout), stderr to $TMP/berr
blk() { (cd "$SB/work" && env "$@" bash -c '. "$0" && worktree_removal_blocker "$1" row/a ""' "$LIB" "$WT" 2>"$TMP/berr"); }
L="$TMP/list"
: > "$L"
eq "control: no session, no process: the tree may go" "" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L")"
printf '4242\t%s\n' "$WT/sub" > "$L"
has "a live session standing in the tree keeps it" "a live session (pid 4242) stands in it" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L")"
printf '4242\t%s\n' "$SB/work" > "$L"
eq "a session in another folder does not keep it" "" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L")"
printf '4242\t%s-b\n' "$WT" > "$L"
eq "a sibling folder whose name starts the same does not keep it" "" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L")"
printf '4242\t?\n' > "$L"
has "a live session that cannot be read keeps it" "could not be read, so it may stand in it" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L")"
printf '4242 %s\n' "$WT" > "$L"
has "a malformed list line (a space for the tab) keeps it" "malformed session list line" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L")"
printf '4242\t%s\n' "$WT" > "$L"
eq "BW_EXEMPT_PIDS: the caller's own session does not keep it" "" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L" BW_EXEMPT_PIDS="1 4242")"
has "an unreadable list keeps it (fail closed)" "the live-session check could not run" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$TMP/missing")"
blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L" >/dev/null
has "a set test seam is loud on stderr" "TEST SEAM SET" "$(cat "$TMP/berr")"
# the helper itself, through the fake /proc and a fake account folder
C4="$TMP/cfg4"; proc 301; rec "$C4" 301 s-301 "$SB/work"; tx "$C4" s-301 "$SB/work" "$WT"
has "through the helper: a session whose transcript stands in the tree keeps it" "a live session (pid 301) stands in it" "$(blk BW_PROC_ROOT="$P" BW_CLAUDE_CONFIG_DIRS="$C4")"
# the process cwd scan reads the same fake /proc
mkdir -p "$EMPTYP/555"; ln -s "$WT" "$EMPTYP/555/cwd"; : > "$L"
has "a process whose cwd is inside the tree keeps it (fake /proc)" "a process (pid 555) has its cwd inside it" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L")"
eq "BW_EXEMPT_PIDS: the caller's own process does not keep it" "" "$(blk BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L" BW_EXEMPT_PIDS=555)"

# ── C. nested trees (the .work layout puts trees INSIDE the main checkout): a cwd in tree A marks only tree A ──────────────────
mkdir -p "$SB/work/.work/trees/rows/R1"
G -C "$SB/work" worktree add -q -b row/na "$SB/work/.work/trees/rows/R1/a" origin/main; G -C "$SB/work" worktree add -q -b row/nb "$SB/work/.work/trees/rows/R1/b" origin/main
find "$SB/work/.work" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} + 2>/dev/null
NA="$(cd "$SB/work/.work/trees/rows/R1/a" && pwd -P)"; NB="$(cd "$SB/work/.work/trees/rows/R1/b" && pwd -P)"; MAINP="$(cd "$SB/work" && pwd -P)"
nblk() { (cd "$SB/work" && env BW_PROC_ROOT="$EMPTYP" BW_LIVE_SESSIONS_FILE="$L" bash -c '. "$0" && worktree_removal_blocker "$1" "$2" ""' "$LIB" "$1" "$2" 2>/dev/null); }
live() { (cd "$SB/work" && bash -c '. "$0"; _BW_SESSIONS_CACHE=$(cat "$2"); bw_live_in "$1"' "$LIB" "$1" "$L"); }
: > "$L"; printf '5151\t%s/src\n' "$NA" > "$L"; mkdir -p "$NA/src"
has "nested: a session in tree A keeps tree A" "a live session (pid 5151) stands in it" "$(nblk "$NA" row/na)"
eq "nested: and does not keep its neighbor tree B" "" "$(nblk "$NB" row/nb)"
eq "nested: bw_live_in marks A" LIVE "$(live "$NA")"; eq "nested: bw_live_in does not mark B" "-" "$(live "$NB")"; eq "nested: bw_live_in does not mark the parent checkout" "-" "$(live "$MAINP")"
printf '5151\t%s\n' "$MAINP" > "$L"
eq "nested: a session in the parent checkout does not mark a tree inside it" "-" "$(live "$NA")"; eq "nested: nor keep it" "" "$(nblk "$NA" row/na)"
printf '5151\t%sx/sub\n' "$NA" > "$L"; mkdir -p "${NA}x/sub"; eq "nested: bw_live_in: a folder whose name starts like the tree (A + x) does not mark it" "-" "$(live "$NA")"
printf '5151\t?\n' > "$L"; eq "nested: a session that cannot be read may stand in any tree" "LIVE?" "$(live "$NA")"
eq "nested: no cache at all is LIVE?, never a quiet -" "LIVE?" "$(cd "$SB/work" && bash -c '. "$0"; unset _BW_SESSIONS_CACHE; bw_live_in "$1"' "$LIB" "$NA")"

echo "live-sessions: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
