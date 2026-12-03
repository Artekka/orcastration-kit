#!/usr/bin/env bash
# nightly-schedule.sh (orcastration-kit): the cron entry that runs scripts/nightly-main.sh (the full run on main) every night.
#   bash scripts/nightly-schedule.sh install [--repo DIR] [--hour H] [--minute M] [--apply]
#   bash scripts/nightly-schedule.sh status  [--repo DIR] [--quiet]     exit 0 = scheduled, 1 = not
#   bash scripts/nightly-schedule.sh remove  [--repo DIR]
#   bash scripts/nightly-schedule.sh latest  [--repo DIR] [--path]      the newest report: "<age in seconds><TAB><verdict line><TAB><path>" (exit 1 = none yet); --path prints only the path
# install without --apply only PRINTS the line it would add (nothing changes); with --apply it adds it to your crontab, once:
# running it again replaces the entry (a new time), never doubles it. Default 03:15 local time. Other crontab lines are never
# touched. The entry is tagged "# orcastration-kit-nightly <project path>", which is how status and remove find it.
# No `crontab` on the machine (some containers, WSL without cron running): install prints the line and exits 2 with --apply;
# run the line from any scheduler you have (systemd timer, Windows Task Scheduler via wsl.exe, a loop in tmux).
# Test seam: KIT_CRONTAB_CMD (default `crontab`). The project is the main checkout of the repo given by --repo (default: here).
set -uo pipefail
unset CDPATH
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-kit-home.sh
. "$HERE/lib-kit-home.sh"
CRON="${KIT_CRONTAB_CMD:-crontab}"
usage() { echo "usage: bash scripts/nightly-schedule.sh install [--repo DIR] [--hour H] [--minute M] [--apply] | status [--repo DIR] [--quiet] | remove [--repo DIR] | latest [--repo DIR] [--path]" >&2; exit 2; }
[ $# -ge 1 ] || usage
cmd=$1; shift
repo="."; hour=3; minute=15; apply=0; quiet=0; pathonly=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
    --hour) [ $# -ge 2 ] || usage; hour=$2; shift 2 ;;
    --minute) [ $# -ge 2 ] || usage; minute=$2; shift 2 ;;
    --apply) apply=1; shift ;;
    --quiet) quiet=1; shift ;;
    --path) pathonly=1; shift ;;
    *) usage ;;
  esac
done
[[ "$hour" =~ ^([0-9]|1[0-9]|2[0-3])$ ]] || { echo "nightly-schedule: --hour must be 0 to 23 (got: $hour)" >&2; exit 2; }
[[ "$minute" =~ ^([0-9]|[1-5][0-9])$ ]] || { echo "nightly-schedule: --minute must be 0 to 59 (got: $minute)" >&2; exit 2; }
common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { echo "nightly-schedule: $repo is not a git repository" >&2; exit 2; }
main=$(dirname "$common")
case "$main" in *"'"*|*$'\n'*|*%*) echo "nightly-schedule: the project path contains a quote, a newline or a % (cron reads % as a newline); move the project" >&2; exit 2 ;; esac
tag="# orcastration-kit-nightly $main"
# The nightly folder, read-only resolution (nightly-main.sh uses kit_home, which is the same ~/.orcastration-kit).
nd="${KIT_NIGHTLY_DIR:-$HOME/.orcastration-kit/nightly}"
pdir="$nd/$(basename "$main")-$(printf %s "$main" | sha256sum | cut -c1-8)"   # the same key nightly-main.sh uses
have_cron() { command -v "$CRON" >/dev/null 2>&1 || [ -x "$CRON" ]; }
# table: prints the crontab. Only "no crontab for <user>" means an empty table; any other failure of `crontab -l` (a spool that cannot
# be read, a permission error) returns 1 with nothing printed, because writing a new table after a failed read would wipe the user's.
table() {
  local out rc=0 errf
  errf=$(mktemp "${TMPDIR:-/tmp}/nightly-schedule-err-XXXXXX") || return 1
  out=$("$CRON" -l 2>"$errf") || rc=$?   # stderr is kept apart: a warning on a successful read is not a line of the table
  TABLE_ERR=$(cat "$errf" 2>/dev/null); rm -f "$errf"
  if [ "$rc" -ne 0 ]; then
    case "$TABLE_ERR$out" in *"no crontab for"*) return 0 ;; esac
    [ -n "$TABLE_ERR" ] || TABLE_ERR="$out"
    return 1
  fi
  printf '%s\n' "$out"
}
# The tag is matched as the EXACT end of a line preceded by a space: a project whose path is a prefix of another's must not match it.
# The tag goes to awk through the environment: `awk -v` would read backslash escapes in a project path.
tagged() { TAG="$tag" awk '{ tag=ENVIRON["TAG"]; n=length($0); t=length(tag); if (n >= t && substr($0, n-t+1) == tag && (n == t || substr($0, n-t, 1) == " ")) found=1 } END { exit found ? 0 : 1 }'; }
others() { TAG="$tag" awk '{ tag=ENVIRON["TAG"]; n=length($0); t=length(tag); if (n >= t && substr($0, n-t+1) == tag && (n == t || substr($0, n-t, 1) == " ")) next; print }'; }
tagline() { TAG="$tag" awk '{ tag=ENVIRON["TAG"]; n=length($0); t=length(tag); if (n >= t && substr($0, n-t+1) == tag && (n == t || substr($0, n-t, 1) == " ")) { print $2 ":" $1; exit } }'; }
read_table() { tbl=$(table) || { echo "nightly-schedule: could not read your crontab ($CRON -l failed: ${TABLE_ERR:-no output}); nothing was changed" >&2; return 1; }; }
case "$cmd" in
  status)
    if ! have_cron; then [ "$quiet" = 1 ] || echo "nightly: not scheduled (no crontab on this machine)"; exit 1; fi
    tbl=$(table) || { [ "$quiet" = 1 ] || echo "nightly: not scheduled (could not read your crontab: ${TABLE_ERR:-no output})"; exit 1; }
    if printf '%s\n' "$tbl" | tagged; then
      [ "$quiet" = 1 ] || echo "nightly: scheduled for $main: $(printf '%s\n' "$tbl" | tagline) (hour:minute, daily)"
      exit 0
    fi
    [ "$quiet" = 1 ] || echo "nightly: not scheduled for $main; set it up with: bash scripts/nightly-schedule.sh install --apply"
    exit 1 ;;
  install)
    KH=$(kit_home) || exit 2
    line="$minute $hour * * * bash '$HERE/nightly-main.sh' --repo '$main' >>'${KIT_NIGHTLY_DIR:-$KH/nightly}/cron.log' 2>&1 $tag"
    if [ "$apply" != 1 ]; then
      echo "nightly: would add this line to your crontab (nothing changed; add --apply to do it):"
      echo "$line"
      exit 0
    fi
    have_cron || { echo "nightly-schedule: no crontab command on this machine ($CRON); run this line from any scheduler instead: $line" >&2; exit 2; }
    mkdir -p "${KIT_NIGHTLY_DIR:-$KH/nightly}" || exit 2
    read_table || exit 2
    new=$( { printf '%s\n' "$tbl" | others; echo "$line"; } )   # the whole new table is read BEFORE crontab replaces the old one
    printf '%s\n' "$new" | "$CRON" - || { echo "nightly-schedule: crontab refused the new table" >&2; exit 2; }
    mkdir -p "$pdir" && : >"$pdir/scheduled" || { echo "nightly-schedule: could not write the schedule stamp in $pdir" >&2; exit 2; }   # when it was scheduled: a merge warns if no report appears
    echo "nightly: scheduled for $main at $(printf '%02d:%02d' "$hour" "$minute") every day; the report lands in $KH/nightly (bash scripts/nightly-schedule.sh remove undoes it)"
    exit 0 ;;
  remove)
    have_cron || { echo "nightly: nothing to remove (no crontab on this machine)"; exit 0; }
    read_table || exit 2
    new=$(printf '%s\n' "$tbl" | others)
    printf '%s\n' "$new" | "$CRON" - || { echo "nightly-schedule: crontab refused the new table" >&2; exit 2; }
    rm -f "$pdir/scheduled"
    echo "nightly: removed the schedule for $main"
    exit 0 ;;
  latest)
    # Read-only: this runs at every merge, so it must never create the kit folder (kit_home does).
    lf="$pdir/latest.txt"
    if [ "$pathonly" = 1 ]; then echo "$lf"; [ -f "$lf" ]; exit $?; fi
    if [ ! -f "$lf" ]; then
      # No report, but a schedule stamp: the age since it was scheduled, with the verdict NONE (a schedule that never fires).
      [ -f "$pdir/scheduled" ] || exit 1
      printf '%s\t%s\t%s\n' "$(( $(date +%s) - $(stat -c %Y -- "$pdir/scheduled" 2>/dev/null || date +%s) ))" "verdict: NONE" "$lf"; exit 0
    fi
    printf '%s\t%s\t%s\n' "$(( $(date +%s) - $(stat -c %Y -- "$lf" 2>/dev/null || date +%s) ))" "$(grep -m1 '^verdict:' "$lf" || echo 'verdict: ?')" "$lf"
    exit 0 ;;
  *) usage ;;
esac
