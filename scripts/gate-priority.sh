#!/usr/bin/env bash
# gate-priority.sh (orcastration-kit): the one writer and reader of "$RT/gate-priority.txt", the list of worktrees that may take
# the priority gate slot (the extra slot gate-throttle.sh keeps for a release or train gate; it also turns on deploy mode). Each
# line is "<real path><TAB><epoch seconds>"; gate-throttle.sh ignores a line older than GATE_PRIO_TTL_S (default 7200 = 2 h).
# Why a time limit: a surge line left overnight once gave an ordinary row gate deploy mode over a release. A bare "<path>" line
# written by an older kit or by hand is still read, with the file's mtime as its time.
#   bash scripts/gate-priority.sh show            every line with its age and live / EXPIRED
#   bash scripts/gate-priority.sh set <path>      add or renew one line (a surge or a release tree; renew within 2 h)
#   bash scripts/gate-priority.sh clear [<path>]  drop that line, or every line
#   bash scripts/gate-priority.sh match <path>    exit 0 and print the line when a LIVE line covers <path> (the throttle's own rule:
#                                                 a prefix of "<path>/", unexpired); exit 1 otherwise. A tool that queues its own
#                                                 work (a remote or browser lane) can ask this to order its queue by the same list.
# Runtime dir: $KIT_RUNTIME_DIR, default ~/.orcastration-kit/runtime (lib-kit-home.sh), the same one gate-throttle.sh uses.
set -u
unset CDPATH
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-kit-home.sh
. "$HERE/lib-kit-home.sh"
if [ -n "${KIT_RUNTIME_DIR:-}" ]; then RT="$KIT_RUNTIME_DIR"; else RT="$(kit_home)" || exit 2; RT="$RT/runtime"; fi
f="$RT/gate-priority.txt"
usage="usage: bash scripts/gate-priority.sh show | set <path> | clear [<path>] | match <path>"
ttl="${GATE_PRIO_TTL_S:-7200}"; [[ "$ttl" =~ ^[0-9]{1,9}$ ]] || ttl=7200

canon() { realpath -m -P -- "$1" 2>/dev/null || printf '%s' "$1"; }

# every line except the one whose path part equals $1. An old-form bare line (or one with a bad time) has the
# file's mtime as its clock, and the rewrite below resets that mtime, which would revive it for 2 h. So a carried line of that
# kind is written as "<path><TAB><the mtime before the rewrite>", or dropped when it is already expired.
others() {
  [ -f "$f" ] || return 0
  local l p ts now mtime
  now="$(date +%s)"; mtime="$(stat -c %Y -- "$f" 2>/dev/null || echo 0)"
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    p="${l%%$'\t'*}"
    [ "$(canon "$p")" = "$1" ] && continue
    if [[ "$l" == *$'\t'* ]]; then ts="${l##*$'\t'}"; else ts=""; fi
    if [[ "$ts" =~ ^[0-9]{1,12}$ ]]; then printf '%s\n' "$l"; continue; fi
    [ $(( now > mtime ? now - mtime : 0 )) -gt "$ttl" ] && continue
    printf '%s\t%s\n' "$p" "$mtime"
  done < "$f"
}

# write stdin to the list atomically (temp file + mv: the throttle never reads half a file)
put() {
  mkdir -p "$RT" || exit 2
  local tmp="$f.$$.tmp"
  cat > "$tmp" && mv -f "$tmp" "$f"
}

case "${1:-}" in
  show)
    [ $# = 1 ] || { echo "$usage" >&2; exit 64; }
    if [ ! -s "$f" ]; then echo "gate-priority: empty ($f)"; exit 0; fi
    now="$(date +%s)"; mtime="$(stat -c %Y -- "$f" 2>/dev/null || echo "$now")"
    while IFS= read -r l; do
      [ -n "$l" ] || continue
      if [[ "$l" == *$'\t'* ]]; then p="${l%%$'\t'*}"; ts="${l##*$'\t'}"; form=""; else p="$l"; ts="$mtime"; form=" (old form: the file's mtime)"; fi
      [[ "$ts" =~ ^[0-9]{1,12}$ ]] || { ts="$mtime"; form=" (bad time: the file's mtime)"; }
      age=$(( now > ts ? now - ts : 0 ))
      if [ "$age" -gt "$ttl" ]; then state="EXPIRED"; else state="live"; fi
      printf '%s  age %dm  %s%s\n' "$p" $(( age / 60 )) "$state" "$form"
    done < "$f"
    ;;
  set)
    [ $# = 2 ] && [ -n "$2" ] || { echo "$usage" >&2; exit 64; }
    p="$(canon "$2")"
    { others "$p"; printf '%s\t%s\n' "$p" "$(date +%s)"; } | put
    echo "gate-priority: set $p (expires in $(( ttl / 60 ))m)"
    ;;
  clear)
    [ $# -le 2 ] || { echo "$usage" >&2; exit 64; }
    if [ $# = 2 ]; then
      p="$(canon "$2")"; others "$p" | put; echo "gate-priority: cleared $p"
    else
      [ ! -e "$f" ] || : | put; echo "gate-priority: cleared every line"
    fi
    ;;
  match)
    # the same rule as gate-throttle.sh refresh_prio: canonical paths, "<here>/" against the line (a trailing "/" kept), TTL by the
    # line's own time (the file's mtime for an old-form line)
    [ $# = 2 ] && [ -n "$2" ] || { echo "$usage" >&2; exit 64; }
    [ -s "$f" ] || exit 1
    here="$(canon "$2")"; now="$(date +%s)"; mtime="$(stat -c %Y -- "$f" 2>/dev/null || echo "$now")"; hit=1
    while IFS= read -r l; do
      [ -n "$l" ] || continue
      p="$l"; ts="$mtime"
      if [[ "$l" == *$'\t'* ]]; then p="${l%%$'\t'*}"; ts="${l##*$'\t'}"; [[ "$ts" =~ ^[0-9]{1,12}$ ]] || ts="$mtime"; fi
      [ -n "$p" ] || continue
      slash=""; case "$p" in */) slash="/" ;; esac
      p="$(canon "$p")$slash"
      case "$here/" in
        "$p"*)
          age=$(( now > ts ? now - ts : 0 ))
          if [ "$age" -gt "$ttl" ]; then echo "gate-priority: line '${p%/}' covers $here but expired (age $(( age / 60 ))m)" >&2
          else echo "gate-priority: match ${p%/} (age $(( age / 60 ))m)"; hit=0; fi ;;
      esac
    done < "$f"
    exit "$hit"
    ;;
  -h|--help) echo "$usage"; exit 0 ;;
  *) echo "$usage" >&2; exit 64 ;;
esac
