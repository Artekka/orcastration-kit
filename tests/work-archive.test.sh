#!/usr/bin/env bash
# Tests for the archive of a closed row's folder: scripts/work-archive.sh, the readers that follow the move
# (lib-work.sh work_find, its Python twin hooks/lib/work_paths.py, brief.sh --evidence-dir and --verdict), the sweep's archive
# report (scripts/disk-sweep.sh) and the one hint line of seat-merge.sh.
# Safety: every repo is a throwaway under mktemp (a bare "origin" plus a clone); HOME and git config are temp; /proc and the Claude
# account folders are FAKE (BW_PROC_ROOT, BW_CLAUDE_CONFIG_DIRS), so no real session or process decides anything; no network, no tmux.
# Every pin is a state or an order of events: no wall-clock bound anywhere (file ages are set with touch -d).
# Run: bash tests/work-archive.test.sh   (needs bash, git, python3)
set -u
unset TMUX TMUX_PANE GIT_OPTIONAL_LOCKS BW_LIVE_SESSIONS_FILE BW_EXEMPT_PIDS KIT_REMOVAL_LOG_DIR KIT_WORK_ROOT SEAT_MERGE_IDLE_MINUTES
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="$ROOT/scripts/work-archive.sh"; WP="$ROOT/scripts/work-path.sh"; PYL="$ROOT/hooks/lib/work_paths.py"; BRIEF="$ROOT/skills/orient-brief/brief.sh"
command -v python3 >/dev/null 2>&1 || { echo "work-archive: SKIP (no python3)"; exit 0; }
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
# The key is ON (ORCHESTRATION.md in the main checkout); keyoff turns it off.
sandbox() {
  SB="$(mktemp -d)"; SANDBOXES+=("$SB"); SB="$(cd "$SB" && pwd -P)"
  git init -q --bare -b main "$SB/origin.git"
  git clone -q "$SB/origin.git" "$SB/work" 2>/dev/null; G -C "$SB/work" checkout -q -b main
  printf '.work/\n' > "$SB/work/.gitignore"; echo hi > "$SB/work/README.md"
  mkdir -p "$SB/work/docs/orchestration"; printf 'work_layout: enforced\n' > "$SB/work/docs/orchestration/ORCHESTRATION.md"
  G -C "$SB/work" add .gitignore README.md docs; G -C "$SB/work" commit -q -m seed; G -C "$SB/work" push -q origin main; G -C "$SB/work" fetch -q origin
  mkdir -p "$SB/proc" "$SB/cfg" "$SB/home" "$SB/tmp" "$SB/reports"
  printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "fake 999999999 1 104857600 40%% /"\n' > "$SB/fakedf"; chmod +x "$SB/fakedf"
  export HOME="$SB/home" BW_PROC_ROOT="$SB/proc" BW_CLAUDE_CONFIG_DIRS="$SB/cfg"
  W="$SB/work/.work"
}
keyoff() { printf 'work_layout: advised\n' > "$SB/work/docs/orchestration/ORCHESTRATION.md"; }
# mkrow <row> [mtime]: a row folder with two files and a subfolder, aged (default 3 days ago, in the month of that date)
mkrow() {
  local row=$1 when=${2:-3 days ago}
  mkdir -p "$W/rows/$row/sub"; echo v > "$W/rows/$row/verdict-aaaaaaaaaaaa.md"; echo e > "$W/rows/$row/sub/evidence.txt"
  find "$W/rows/$row" -exec touch -d "$when" {} + 2>/dev/null
}
session() { local pid=$1 dir=$2; mkdir -p "$SB/proc/$pid" "$SB/cfg/sessions" "$SB/cfg/projects/p"
  printf '%s (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 777 0 0\n' "$pid" > "$SB/proc/$pid/stat"
  printf '{"pid": %s, "sessionId": "s-%s", "cwd": "%s", "procStart": "777"}\n' "$pid" "$pid" "$dir" > "$SB/cfg/sessions/$pid.json"
  printf '{"type":"user","cwd":"%s"}\n' "$dir" > "$SB/cfg/projects/p/s-$pid.jsonl"; }
arch() { (cd "$SB/work" && bash "$ARCH" "$@" 2>&1; echo "rc=$?"); }
# thash <folder>: names, types and file hashes of a folder (a symlink is shown as a link), so "touches nothing" is a state compare
thash() { (cd "$1" 2>/dev/null && { find . -printf '%y %p\n' | LC_ALL=C sort; find . -type f -print | LC_ALL=C sort | xargs -r sha1sum; } | sha1sum); }
# refused <label> <fragment> <args...>: exit 2, the reason named, the work folder byte-identical, in the default mode AND with --apply
refused() {
  local label=$1 frag=$2 h0 h1 out mode; shift 2
  for mode in "" "--apply"; do
    h0=$(thash "$W"); out="$(arch $mode "$@")"; h1=$(thash "$W")
    has "$label ${mode:-dry}: refused" "work-archive: refused" "$out"; has "$label ${mode:-dry}: exit 2" "rc=2" "$out"
    has "$label ${mode:-dry}: names why" "$frag" "$out"; eq "$label ${mode:-dry}: the work folder is byte-identical" "$h0" "$h1"
  done
}

# the command is executable, in the file system and in git (the install makes it executable too: docs-pins pins both install lists)
[ -x "$ARCH" ] && ok || bad "work-archive.sh is not executable"
eq "work-archive.sh is committed with mode 100755" 100755 "$(git -C "$ROOT" ls-files -s -- scripts/work-archive.sh | cut -d' ' -f1)"
# ── A. the move ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
sandbox; mkrow R1 "2026-03-10 12:00"; h=$(thash "$W/rows/R1"); out="$(arch R1)"
has "A1 the default is a dry run: it says what it would move" "work-archive: would move $W/rows/R1 to $W/archive/2026-03/R1" "$out"; has "A1 and says how to move" "--apply" "$out"; has "A1 exit 0" "rc=0" "$out"
eq "A1 nothing moved" "$h" "$(thash "$W/rows/R1")"; [ ! -e "$W/archive" ] && ok || bad "A1 a dry run made archive/"
out="$(arch --apply R1)"; has "A2 --apply moves it" "work-archive: moved $W/rows/R1 to $W/archive/2026-03/R1" "$out"; has "A2 exit 0" "rc=0" "$out"
[ ! -e "$W/rows/R1" ] && ok || bad "A2 the row folder is still there"
eq "A2 the folder arrives whole (names, types, file hashes)" "$h" "$(thash "$W/archive/2026-03/R1")"
eq "A2 the month is the newest file's month" 2026-03 "$(ls "$W/archive")"
# the second run: nothing to move, exit 0, nothing touched; with and without --apply and --month
h=$(thash "$W"); out="$(arch --apply R1)"; has "A3 a second run: nothing to move" "work-archive: nothing to move: already in $W/archive/2026-03/R1" "$out"; has "A3 exit 0" "rc=0" "$out"
out="$(arch R1)"; has "A3 the dry run says the same" "nothing to move: already in" "$out"; out="$(arch --apply --month 2026-03 R1)"; has "A3 with --month too" "nothing to move" "$out"; eq "A3 nothing touched" "$h" "$(thash "$W")"
# --month
sandbox; mkrow R2 "2026-03-10 12:00"; out="$(arch --apply --month 2026-11 R2)"; has "A4 --month names the folder" "$W/archive/2026-11/R2" "$out"; [ -d "$W/archive/2026-11/R2/sub" ] && ok || bad "A4 not moved"
for bm in 2026-13 2026-00 26-11 2026-1 nov "2026-11/x" ""; do sandbox; mkrow R2; h=$(thash "$W"); out="$(arch --month "$bm" R2)"; has "A5 a bad month [$bm] is refused" "rc=2" "$out"; eq "A5 [$bm] touches nothing" "$h" "$(thash "$W")"; done
# an empty row folder: this month
# the archive keeps another row's month folder
sandbox; mkrow R4 "2026-02-10 12:00"; mkrow R5 "2026-02-12 12:00"; arch --apply R4 >/dev/null; arch --apply R5 >/dev/null
eq "A7 two rows in one month folder" "R4 R5" "$(ls "$W/archive/2026-02" | tr '\n' ' ' | sed 's/ $//')"
# one row a call, usage
sandbox; mkrow R6; for a in "" "R6 R7" "--bogus R6" "--month"; do out="$(arch $a)"; has "A8 usage [$a]" "rc=2" "$out"; done; [ -d "$W/rows/R6" ] && ok || bad "A8 moved on a usage error"

# ── B. refusals: each names why and touches nothing, in the dry run and with --apply ───────────────────────────────────────────
sandbox; mkrow R1; keyoff; refused "B1 key off (advised)" "layout is off" R1
sandbox; mkrow R1; rm "$SB/work/docs/orchestration/ORCHESTRATION.md"; refused "B1 no key at all" "layout is off" R1
sandbox; refused "B2 the row folder is missing" "no folder" R1
for bn in "a/b" ".." "-x" ".hidden/.." "with space"; do sandbox; mkrow R1; out="$(arch "$bn")"; has "B3 a bad name [$bn]" "rc=2" "$out"; done
sandbox; mkrow R1; mkdir -p "$W/archive/2026-03/R1"; refused "B4 an archived folder of the row exists (same month)" "already exists" R1
sandbox; mkrow R1; mkdir -p "$W/archive/2025-01/R1"; refused "B4 an archived folder of the row exists (another month)" "already exists" R1
sandbox; mkrow R1; mkdir -p "$SB/real/R1"; echo x > "$SB/real/R1/f"; rm -rf "$W/rows/R1"; ln -s "$SB/real/R1" "$W/rows/R1"; refused "B5 the row folder is a symlink" "symlink" R1
sandbox; mkrow R1; mv "$W/rows" "$SB/realrows"; ln -s "$SB/realrows" "$W/rows"; refused "B5 rows/ is a symlink" "symlink" R1
sandbox; mkrow R1; mkdir -p "$SB/realarch"; ln -s "$SB/realarch" "$W/archive"; refused "B5 archive/ is a symlink" "symlink" R1
sandbox; mkrow R1 "2026-03-10 12:00"; mkdir -p "$W/archive" "$SB/realm"; ln -s "$SB/realm" "$W/archive/2026-03"; refused "B5 archive/<month> is a symlink" "symlink" R1
sandbox; mkrow R1; mv "$W" "$SB/realwork"; ln -s "$SB/realwork" "$W"; refused "B5 the work root is a symlink" "symlink" R1
sandbox; mkrow R1; echo x > "$W/rows/R1x"; out="$(arch R1x)"; has "B6 a plain file is not a row folder" "rc=2" "$out"
# a tree of the row: one git still lists, and a leftover plain folder
sandbox; mkrow R1; G -C "$SB/work" worktree add -q --detach "$W/trees/rows/R1/s1" origin/main; refused "B7 git still lists a tree of the row" "git still lists the tree" R1
sandbox; mkrow R1; mkdir -p "$W/trees/rows/R1/s9"; refused "B7 a leftover folder in trees/rows/<row>" "still holds" R1
sandbox; mkrow R1; mkdir -p "$W/trees/rows/R1"; out="$(arch --apply R1)"; has "B7 an EMPTY trees/rows/<row> folder does not block" "work-archive: moved" "$out"
sandbox; mkrow R1; mkrow R2; G -C "$SB/work" worktree add -q --detach "$W/trees/rows/R2/s1" origin/main; out="$(arch --apply R1)"; has "B7 another row's tree does not block this row" "work-archive: moved" "$out"
# a live session in the row folder (also in a subfolder) and one that cannot be read
sandbox; mkrow R1; session 801 "$W/rows/R1/sub"; refused "B8 a live session in a subfolder" "live session" R1
sandbox; mkrow R1; session 802 "$W/rows/R1"; refused "B8 a live session in the row folder" "live session" R1
sandbox; mkrow R1; mkrow R2; session 803 "$W/rows/R2"; out="$(arch --apply R1)"; has "B8 a session in ANOTHER row does not block" "work-archive: moved" "$out"
sandbox; mkrow R1; session 804 "$W/rows/R1x"; out="$(arch --apply R1)"; has "B8 the slash rule: a session in rows/R1x does not hold rows/R1" "work-archive: moved" "$out"
if [ "$(id -u)" != 0 ]; then sandbox; mkrow R1; mkdir -p "$SB/cfg/sessions"; chmod 000 "$SB/cfg/sessions"; refused "B9 the session list cannot be read" "live-session check could not run" R1; chmod 700 "$SB/cfg/sessions"; fi
# a process with its cwd inside the row folder (fake /proc)
sandbox; mkrow R1; mkdir -p "$SB/proc/901"; ln -s "$W/rows/R1/sub" "$SB/proc/901/cwd"; refused "B10 a process cwd inside the row folder" "pid 901" R1
# a file changed lately (10 minutes ago): refused; the same file 3 hours ago: moves
sandbox; mkrow R1; touch -d '10 minutes ago' "$W/rows/R1/sub/evidence.txt"; refused "B11 a file changed 10 minutes ago" "a file changed in the last 30 min" R1
sandbox; mkrow R1; touch -d '3 hours ago' "$W/rows/R1/sub/evidence.txt"; out="$(arch --apply R1)"; has "B11 the same file 3 hours old moves" "work-archive: moved" "$out"
sandbox; mkrow R1; touch -d '10 minutes ago' "$W/rows/R1/sub/evidence.txt"; out="$(cd "$SB/work" && SEAT_MERGE_IDLE_MINUTES=5 bash "$ARCH" --apply R1 2>&1)"; has "B11 SEAT_MERGE_IDLE_MINUTES is honored" "work-archive: moved" "$out"
# a target that exists although the month is given
sandbox; mkrow R1 "2026-03-10 12:00"; mkdir -p "$W/archive/2026-11"; echo keep > "$W/archive/2026-11/R1"; refused "B12 the target exists (--month)" "already exists" --month 2026-11 R1
# not inside a repository
out="$(cd "$SB" && bash "$ARCH" R1 2>&1; echo "rc=$?")"; has "B13 outside a git repository" "rc=2" "$out"

# F3: the refusals that come AFTER the folder checks (another filesystem, a failing mv) leave no empty archive/<month> behind.
# A fake `stat` reports another device for any path with "archive" in it; a fake `mv` fails. They sit first on PATH for the one call.
REALSTAT="$(command -v stat)"; REALMV="$(command -v mv)"
fakes() { mkdir -p "$SB/fakebin"
  printf '#!/bin/sh\ncase "$*" in *%%d*) for a in "$@"; do case "$a" in *archive*) echo 99999; exit 0 ;; esac; done ;; esac\nexec "%s" "$@"\n' "$REALSTAT" > "$SB/fakebin/stat"
  printf '#!/bin/sh\nexit 1\n' > "$SB/fakebin/mv"; chmod +x "$SB/fakebin/stat" "$SB/fakebin/mv"; }
sandbox; mkrow R1 "2026-03-10 12:00"; fakes; h0=$(thash "$W"); out="$(cd "$SB/work" && PATH="$SB/fakebin:$PATH" bash "$ARCH" --apply R1 2>&1; echo "rc=$?")"; h1=$(thash "$W")
has "A9 another filesystem: refused, naming it" "different filesystems" "$out"; has "A9 exit 2" "rc=2" "$out"; eq "A9 the work folder is byte-identical (no empty archive/<month>)" "$h0" "$h1"
[ ! -e "$W/archive" ] && ok || bad "A9 left archive/ behind"
sandbox; mkrow R1 "2026-03-10 12:00"; fakes; rm "$SB/fakebin/stat"; h0=$(thash "$W"); out="$(cd "$SB/work" && PATH="$SB/fakebin:$PATH" bash "$ARCH" --apply R1 2>&1; echo "rc=$?")"; h1=$(thash "$W")
has "A9 a failing mv: refused" "mv failed" "$out"; eq "A9 the work folder is byte-identical (no empty archive/<month>)" "$h0" "$h1"
sandbox; mkrow R1 "2026-03-10 12:00"; mkdir -p "$W/archive/2026-01/OTHER"; fakes; rm "$SB/fakebin/stat"; h0=$(thash "$W"); (cd "$SB/work" && PATH="$SB/fakebin:$PATH" bash "$ARCH" --apply R1 >/dev/null 2>&1); h1=$(thash "$W")
eq "A9 another month's folder stays, and nothing else changes" "$h0" "$h1"
# A6 (NIT): the empty row folder goes to THIS month: the month read before and after the run, so a month change during it cannot fail the test
sandbox; mkdir -p "$W/rows/R3"; m0=$(date +%Y-%m); out="$(arch --apply R3)"; m1=$(date +%Y-%m)
case "$out" in *"$W/archive/$m0/R3"*|*"$W/archive/$m1/R3"*) ok ;; *) bad "A6 empty row folder: neither $m0 nor $m1 in: $out" ;; esac

# ── C. the readers follow the move ───────────────────────────────────────────────────────────────────────────────────────────
# both languages answer the same: the new path when it exists, else the archived folder (newest month first), else the old scratch folder, else the new path
find2() {  # <dir> <args...>: shell and Python twin, same answer
  local d=$1; shift; local s p
  s="$(cd "$d" && bash "$WP" --find "$@" 2>&1; echo "rc=$?")"; p="$(cd "$d" && python3 -I "$PYL" --find "$@" 2>&1; echo "rc=$?")"
  [ "$s" = "$p" ] && ok || bad "C shell and python differ for [$*]: [$s] / [$p]"
  FOUND="$s"
}
sandbox; mkrow R1 "2026-03-10 12:00"; find2 "$SB/work" row R1; eq "C1 before the move: the row folder" "$W/rows/R1
rc=0" "$FOUND"
arch --apply R1 >/dev/null; find2 "$SB/work" row R1; eq "C2 after the move: the archived folder" "$W/archive/2026-03/R1
rc=0" "$FOUND"
find2 "$SB/work" row R1 verdict-aaaaaaaaaaaa.md; eq "C2 with a file" "$W/archive/2026-03/R1/verdict-aaaaaaaaaaaa.md
rc=0" "$FOUND"
find2 "$SB/work" row NOPE; eq "C3 a row nowhere: the new path, as before" "$W/rows/NOPE
rc=0" "$FOUND"
mkdir -p "$W/archive/2026-11/R1" "$W/archive/2025-01/R1"; find2 "$SB/work" row R1; eq "C4 two months hold it: the newest" "$W/archive/2026-11/R1
rc=0" "$FOUND"
mkrow R1; find2 "$SB/work" row R1; eq "C5 a new row folder wins over the archive" "$W/rows/R1
rc=0" "$FOUND"
# the archive wins over the OLD scratch folder, which wins over nothing
sandbox; mkdir -p "$SB/home/.orcastration-kit/scratch/2026/November/R9" "$W/archive/2026-12/R9"; find2 "$SB/work" row R9; eq "C6 archive before the old scratch folder" "$W/archive/2026-12/R9
rc=0" "$FOUND"
rm -rf "$W/archive"; find2 "$SB/work" row R9; eq "C6 no archive: the old scratch folder, as before" "$SB/home/.orcastration-kit/scratch/2026/November/R9
rc=0" "$FOUND"
# F4: a row under a HIDDEN folder of archive/ is found by neither twin (the shell glob skips dot names; the Python twin skips them too)
sandbox; mkdir -p "$W/archive/.old/R1"; find2 "$SB/work" row R1; eq "C9 a hidden folder holds the row: neither twin finds it (the new path)" "$W/rows/R1
rc=0" "$FOUND"
mkdir -p "$W/archive/2026-02/R1"; find2 "$SB/work" row R1; eq "C9 a visible month beside it still wins" "$W/archive/2026-02/R1
rc=0" "$FOUND"
# the key does not matter to the reader (a project that turned it off after archiving still finds the folder)
sandbox; mkrow R1 "2026-03-10 12:00"; arch --apply R1 >/dev/null; keyoff; find2 "$SB/work" row R1; eq "C7 key off: the archived folder is still found" "$W/archive/2026-03/R1
rc=0" "$FOUND"
# brief.sh --evidence-dir and --verdict find an archived row (the verdict file is inside the archive)
sandbox; mkrow R1 "2026-03-10 12:00"; echo "# verdict" > "$W/rows/R1/verdict-abcdef123456.md"; touch -d "2026-03-10 12:00" "$W/rows/R1/verdict-abcdef123456.md"
out="$(cd "$SB/work" && bash "$BRIEF" --verdict R1 abcdef1234567890 2>&1)"; has "C8 before the move: the verdict is found in rows/" "$W/rows/R1/verdict-abcdef123456.md" "$out"
arch --apply R1 >/dev/null
out="$(cd "$SB/work" && bash "$BRIEF" --verdict R1 abcdef1234567890 2>&1)"; has "C8 after the move: the verdict is found in archive/" "$W/archive/2026-03/R1/verdict-abcdef123456.md" "$out"
out="$(cd "$SB/work" && bash "$BRIEF" --evidence-dir R1 2>&1)"; has "C8 --evidence-dir names the archived folder" "$W/archive/2026-03/R1/" "$out"
out="$(cd "$SB/work" && bash "$BRIEF" --verdict R1 ffffffffffff 2>&1)"; has "C8 a verdict that is not there is still NO VERDICT" "NO VERDICT" "$out"

# ── D. the sweep reports archive/ and removes nothing ──────────────────────────────────────────────────────────────────────────
SWEEP="$ROOT/scripts/disk-sweep.sh"
# every outside thing is a seam into the sandbox (the temp folder, docker, df, the report folder): nothing on this host is read or removed
# `env -i`: NO variable of the caller reaches the sweep (KIT_SWEEP_SCRATCH, _SHM, _TEST_TMP_PREFIXES, _RM, _PROTECTED, ... would aim an --apply
# sweep at a host path); the case D6 below proves it with a bait folder.
sweep() { (cd "$SB/work" && env -i PATH="$PATH" HOME="$SB/home" KIT_SWEEP_TMP="$SB/tmp" KIT_SWEEP_DOCKER="$SB/no-such-docker" KIT_SWEEP_DF="$SB/fakedf" KIT_SWEEP_REPORT_DIR="$SB/reports" KIT_SWEEP_DISK_PCT=10 bash "$SWEEP" --repo "$SB/work" "$@" 2>&1; echo "rc=$?"); }
sandbox; mkrow R1 "2026-03-10 12:00"; mkrow R2 "2026-05-10 12:00"; arch --apply R1 >/dev/null; arch --apply R2 >/dev/null
h=$(thash "$W/archive"); out="$(sweep --apply)"
has "D1 key on: the sweep reports the archive (rows, size, oldest month)" "work archive: $W/archive holds 2 rows" "$out"; has "D1 the oldest month" "oldest 2026-03" "$out"
has "D1 one keep line per month" "kept $W/archive/2026-03: " "$out"; has "D1 and the other month" "kept $W/archive/2026-05: " "$out"
eq "D1 with --apply the archive is byte-identical: the sweep removes NOTHING there" "$h" "$(thash "$W/archive")"
out="$(sweep)"; has "D2 the dry run reports it too" "work archive: $W/archive holds 2 rows" "$out"
# nothing archived: no section; key off: no section (the output stays as before)
sandbox; out="$(sweep)"; hasnt "D3 no archive folder: no section" "work archive" "$out"
sandbox; mkrow R1 "2026-03-10 12:00"; arch --apply R1 >/dev/null; keyoff; out="$(sweep)"; hasnt "D4 key off: no section" "work archive" "$out"
# D6 a hostile caller environment: KIT_SWEEP_SCRATCH points at a bait folder holding an old node_modules (the scratch rule would remove it). The sweep
# must not see the variable, so the bait is untouched after --apply.
sandbox; mkrow R1 "2026-03-10 12:00"; arch --apply R1 >/dev/null; mkdir -p "$SB/bait/job/node_modules/p"; echo b > "$SB/bait/job/node_modules/p/f"; find "$SB/bait" -exec touch -d '60 days ago' {} + 2>/dev/null
out="$(KIT_SWEEP_SCRATCH="$SB/bait" sweep --apply)"; [ -f "$SB/bait/job/node_modules/p/f" ] && ok || bad "D6 the caller's KIT_SWEEP_SCRATCH reached the sweep and it removed the bait"
has "D6 and the sweep still reported the archive" "work archive:" "$out"
# a project that keeps .work outside the checkout (work_root: absolute) is read the same way
sandbox; mkdir -p "$SB/ext"; printf 'work_layout: enforced\nwork_root: %s\n' "$SB/ext" > "$SB/work/docs/orchestration/ORCHESTRATION.md"; mkdir -p "$SB/ext/archive/2026-01/R1"; echo a > "$SB/ext/archive/2026-01/R1/f"
out="$(sweep --apply)"; has "D5 an absolute work_root" "work archive: $SB/ext/archive holds 1 rows" "$out"; [ -f "$SB/ext/archive/2026-01/R1/f" ] && ok || bad "D5 removed"

echo "work-archive: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
