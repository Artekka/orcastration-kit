#!/usr/bin/env bash
# fast-path.sh (orcastration-kit): show or flip the fast-path setting.
#   bash scripts/fast-path.sh status | on | off
# ON (the default): a check you marked `[slow]` in the seat_merge: block (typically the full gate) is skipped before a merge
#   with a warning, and the NIGHTLY full run (scripts/nightly-main.sh) runs it on main instead. A check that runs and is RED
#   always refuses the merge. A release check runs the fast set (release-check.sh).
# OFF = the strict mode: every check, `[slow]` ones included, runs before every merge and release. Slower, and the answer
#   arrives before the change lands, not the next morning.
# The setting is per machine (one file in the kit's runtime dir). A file the CLI did not write reads INVALID and runs strict.
set -uo pipefail
unset CDPATH
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-kit-home.sh
. "$HERE/lib-kit-home.sh"
# shellcheck source=lib-fast-path.sh
. "$HERE/lib-fast-path.sh"
if [ -n "${SEAT_MERGE_RUNTIME_DIR:-}" ]; then RT="$SEAT_MERGE_RUNTIME_DIR"
elif [ -n "${KIT_RUNTIME_DIR:-}" ]; then RT="$KIT_RUNTIME_DIR"
else RT="$(kit_home)" || exit 2; RT="$RT/runtime"; fi
f="$RT/fast-path"
usage() { echo "usage: bash scripts/fast-path.sh status | on | off" >&2; exit 2; }
[ $# -eq 1 ] || usage
case "$1" in
  on|off)
    [ ! -d "$f" ] || { echo "fast-path: $f is a folder; move it away first" >&2; exit 2; }
    mkdir -p "$RT" || exit 2
    word=fast; [ "$1" = off ] && word=strict
    tmp="$f.$$.tmp"; printf '%s since %s\n' "$word" "$(date '+%Y-%m-%d %H:%M:%S')" >"$tmp" && mv -f "$tmp" "$f" || { rm -f "$tmp"; exit 2; }
    ;;
  status) ;;
  *) usage ;;
esac
case "$(fast_path_state "$f")" in
  FAST) if [ -e "$f" ]; then echo "fast-path: ON ($f): [slow] checks are skipped before a merge and run in the nightly full run; a RED check always refuses"
        else echo "fast-path: ON (default; no file $f): [slow] checks are skipped before a merge and run in the nightly full run; a RED check always refuses"; fi ;;
  STRICT) echo "fast-path: OFF ($f): the strict mode; every check, [slow] ones included, runs before every merge and release" ;;
  INVALID) echo "fast-path: INVALID ($f is not a line the CLI wrote): it runs as the strict mode; fix it with: bash scripts/fast-path.sh on|off" ;;
esac
