#!/usr/bin/env bash
# work-path.sh (orcastration-kit): print where a project keeps its own work (see scripts/lib-work.sh for the layout and the rules).
#   bash scripts/work-path.sh --root
#   bash scripts/work-path.sh [--make] tree row <row> <session> [kind] | tree train <n> | tree cloud <row> <kind> | tree export | tree nightly
#   bash scripts/work-path.sh [--make|--find] row <row> [file] | seat <ref> | logs [date] | archive <yyyy-mm>
# It prints one path and makes nothing, unless --make: then it makes the folder first (for a tree only the PARENT: `git worktree add`
# makes the tree itself: git worktree add "$(bash scripts/work-path.sh --make tree row <row> <session>)" ...).
# --find: the new path if it exists, else the old scratch path of a row or seat folder (read fallback), else the new path.
# Exit: 0 ok · 64 a refused name or length or a bad call · 1 not inside a git repository.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-work.sh" || { echo "work-path: lib-work.sh is missing beside this script" >&2; exit 1; }
make=0; find=0
while [ "$#" -gt 0 ]; do
  case "$1" in --make) make=1; shift ;; --find) find=1; shift ;; *) break ;; esac
done
if [ "$make" = 1 ] && [ "$find" = 1 ]; then _work_usage; exit $?; fi
if [ "${1:-}" = "--root" ]; then
  [ "$#" -eq 1 ] && [ "$make$find" = 00 ] || { _work_usage; exit $?; }
  work_root; exit $?
fi
if [ "$find" = 1 ]; then p="$(work_find "$@")"; rc=$?; else p="$(work_path "$@")"; rc=$?; fi
[ "$rc" -eq 0 ] || exit "$rc"
if [ "$make" = 1 ]; then
  d="$p"
  case "$1" in tree) d="$(dirname "$p")" ;; row) [ "$#" -eq 3 ] && d="$(dirname "$p")" ;; esac
  mkdir -p "$d" 2>/dev/null || { echo "work-path: cannot make $d" >&2; exit 1; }
fi
printf '%s\n' "$p"
