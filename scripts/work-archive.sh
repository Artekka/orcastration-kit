#!/usr/bin/env bash
# work-archive.sh (orcastration-kit): the seat moves ONE closed row's folder <work root>/rows/<row>/ to <work root>/archive/<yyyy-mm>/<row>/.
# Usage: bash scripts/work-archive.sh [--apply] [--month YYYY-MM] <row>        (run inside the project)
# A DRY RUN is the default: it prints "would move <from> to <to>" (or the refusal) and touches nothing; --apply moves. One row a call.
# The month is the month of the newest file in the row folder (an empty folder: this month) unless --month says otherwise.
# Who and when: the seat, after the row is merged and its trees are gone (seat-merge.sh prints one hint line and never runs this).
# A retro runs nothing. Readers follow the move: work-path.sh --find, brief.sh --verdict and --evidence-dir look in archive/ before they say "missing".
# Only with the team key `work_layout: enforced` (the layout is the only place this folder exists). Refused, with one line and exit 2, nothing
# touched: the key off; a row name the helper refuses; a month that is not YYYY-MM; a folder that is missing and not archived; an archived
# folder of the row already in archive/ (a row has one); a symlink as the work root, rows/, the row folder, archive/ or archive/<month>;
# a tree of the row git still lists or a non-empty trees/rows/<row>/; a live session or a process standing in the row folder (or a session
# list that could not be read); a file changed in the last 30 min (a verdict is being written: SEAT_MERGE_IDLE_MINUTES, as the removal
# command); a row folder on another filesystem than archive/ (the move is one rename; it never copies and deletes).
# Second run on an archived row: "nothing to move: already in <path>", exit 0. Exit 0 = moved, would move, or nothing to move; 2 = refused or bad call.
set -uo pipefail
export GIT_OPTIONAL_LOCKS=0
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-work.sh
. "$HERE/lib-work.sh" || exit 2
# shellcheck source=lib-builder-worktree.sh
. "$HERE/lib-builder-worktree.sh" || exit 2
usage() { echo "usage: bash scripts/work-archive.sh [--apply] [--month YYYY-MM] <row>" >&2; exit 2; }
apply=0; month=""; month_set=0; row=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) apply=1; shift ;;
    --month) [ $# -ge 2 ] || usage; month=$2; month_set=1; shift 2 ;;
    -*) usage ;;
    *) [ -z "$row" ] || usage; row=$1; shift ;;
  esac
done
[ -n "$row" ] || usage
refuse() { echo "work-archive: refused $row: $1" >&2; exit 2; }
git rev-parse --git-dir >/dev/null 2>&1 || { echo "work-archive: not inside a git repository" >&2; exit 2; }
work_layout_enforced || refuse "the work layout is off (team key work_layout: enforced); there is no archive folder to move to"
_work_name "$row" || exit 2
if [ "$month_set" = 1 ] && ! [[ "$month" =~ ^[0-9]{4}-(0[1-9]|1[0-2])$ ]]; then refuse "--month $month is not YYYY-MM"; fi
root=$(work_root) || exit 2
rows="$root/rows"; rowdir="$rows/$row"; arch="$root/archive"

# a symlink anywhere on the way: refused (the move must stay inside the work folder, on one filesystem)
for p in "$root" "$rows" "$rowdir" "$arch"; do
  [ ! -L "$p" ] || refuse "$p is a symlink"
done

# already archived? (one row, one archived folder: any month counts)
archived=""
for m in "$arch"/*/"$row"; do [ -e "$m" ] || [ -L "$m" ] && archived=$m; done
if [ ! -e "$rowdir" ]; then
  if [ -n "$archived" ]; then echo "work-archive: nothing to move: already in $archived"; exit 0; fi
  refuse "there is no folder $rowdir"
fi
[ -d "$rowdir" ] || refuse "$rowdir is not a folder"
[ -z "$archived" ] || refuse "an archived folder of this row already exists ($archived); a row has one"

# trees of the row: a tree git lists, or anything left in its folder of trees
real_root=$(cd "$root" && pwd -P)
while IFS= read -r w; do
  [ -n "$w" ] || continue
  case "$w" in "$root/trees/rows/$row/"*|"$real_root/trees/rows/$row/"*) refuse "git still lists the tree $w (remove it first: bash scripts/work-trees-poll.sh)" ;; esac
done < <(git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
td="$root/trees/rows/$row"
if [ -d "$td" ] && [ -n "$(ls -A "$td" 2>/dev/null)" ]; then refuse "$td still holds files or folders (a tree of this row)"; fi

# a live session or a process standing in the row folder; a session list that cannot be read keeps it (fail closed)
physrow=$(cd "$rowdir" && pwd -P)
if command -v python3 >/dev/null 2>&1 && s=$(python3 -B "$HERE/live_session_cwds.py" 2>/dev/null); then _BW_SESSIONS_CACHE=$s; fi
live=$(bw_live_in "$physrow")
case "$live" in LIVE) refuse "a live session stands in $rowdir" ;; "LIVE?") refuse "the live-session check could not run (or a session could not be read), so no session can be ruled out" ;; esac
proc=${BW_PROC_ROOT:-/proc}
for cwdlink in "$proc"/[0-9]*/cwd; do
  target=$(readlink "$cwdlink" 2>/dev/null) || continue
  case "$target" in "$physrow"|"$physrow"/*) refuse "a process (pid $(basename "$(dirname "$cwdlink")")) has its cwd inside $rowdir" ;; esac
done

# a file changed lately: someone is writing here
idle="${SEAT_MERGE_IDLE_MINUTES:-30}"
if ! recent=$(find "$rowdir" -type f -mmin "-$idle" -print -quit 2>/dev/null); then refuse "find could not scan $rowdir, so it cannot be shown idle"; fi
[ -z "$recent" ] || refuse "a file changed in the last $idle min (${recent#"$rowdir"/})"

# the month: the newest file's, else this month
mtime_of() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
if [ -z "$month" ]; then
  newest=0
  while IFS= read -r f; do
    t=$(mtime_of "$f") || continue
    [[ "$t" =~ ^[0-9]+$ ]] && [ "$t" -gt "$newest" ] && newest=$t
  done < <(find "$rowdir" -type f 2>/dev/null)
  if [ "$newest" -gt 0 ]; then month=$(date -d "@$newest" +%Y-%m 2>/dev/null || date -r "$newest" +%Y-%m 2>/dev/null) || month=""; fi
  [ -n "$month" ] || month=$(date +%Y-%m)
fi
dst="$arch/$month/$row"
[ ! -L "$arch/$month" ] || refuse "$arch/$month is a symlink"
{ [ ! -e "$dst" ] && [ ! -L "$dst" ]; } || refuse "the target $dst exists"

if [ "$apply" = 0 ]; then echo "work-archive: would move $rowdir to $dst (a dry run: add --apply to move it)"; exit 0; fi
dev_of() { stat -c %d "$1" 2>/dev/null || stat -f %d "$1" 2>/dev/null; }
# the folder this run makes is removed again (empty) by any refusal that follows, so a refusal touches nothing
made_arch=0; made_month=0
[ -d "$arch" ] || made_arch=1
[ -d "$arch/$month" ] || made_month=1
undo() { [ "$made_month" = 1 ] && rmdir -- "$arch/$month" 2>/dev/null; [ "$made_arch" = 1 ] && rmdir -- "$arch" 2>/dev/null; return 0; }
refuse_undo() { undo; refuse "$1"; }
# the filesystem of the nearest folder that exists, checked BEFORE anything is made
near="$arch/$month"; while [ ! -e "$near" ]; do near=$(dirname "$near"); done
[ "$(dev_of "$rowdir")" = "$(dev_of "$near")" ] || refuse "$rowdir and $near are on different filesystems (the move is one rename; it never copies and deletes)"
mkdir -p -- "$arch/$month" || refuse_undo "cannot make $arch/$month"
[ "$(dev_of "$rowdir")" = "$(dev_of "$arch/$month")" ] || refuse_undo "$rowdir and $arch/$month are on different filesystems (the move is one rename; it never copies and deletes)"
mv -n -- "$rowdir" "$dst" || refuse_undo "mv failed"
{ [ -d "$dst" ] && [ ! -e "$rowdir" ]; } || { echo "work-archive: the move did not leave $dst in place of $rowdir; check both" >&2; exit 2; }
echo "work-archive: moved $rowdir to $dst"
