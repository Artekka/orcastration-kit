#!/usr/bin/env bash
# lib-fast-path.sh (orcastration-kit): the ONE reader of the fast-path toggle, sourced by seat-merge.sh, release-check.sh and
# fast-path.sh. The toggle is one file, "$RT/fast-path", where RT is the runtime dir the caller resolved (lib-kit-home.sh).
#   no file                       fast path ON (the default)
#   "fast since YYYY-MM-DD HH:MM:SS"    ON (written by `fast-path.sh on`)
#   "strict since YYYY-MM-DD HH:MM:SS"  OFF = the strict mode: every check runs before every merge and release
#   anything else (empty, junk, a folder, a line with extra words)   INVALID, and it runs as the strict mode: a toggle that
#     cannot be understood must never switch checks off.
# fast_path_state <file>  prints FAST, STRICT or INVALID. Builtins only (no fork), so a merge loop may call it.
fast_path_state() {
  local f="$1" l=""
  [ -e "$f" ] || [ -L "$f" ] || { echo FAST; return 0; }   # a dangling symlink is "there", so INVALID, not the default
  [ -f "$f" ] && { IFS= read -r l <"$f" 2>/dev/null || true; }
  if [[ "$l" =~ ^fast\ since\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then echo FAST
  elif [[ "$l" =~ ^strict\ since\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then echo STRICT
  else echo INVALID; fi
}
# fast_path_is_on <file>: exit 0 only for FAST. STRICT and INVALID both mean "run every check".
fast_path_is_on() { [ "$(fast_path_state "$1")" = FAST ]; }
