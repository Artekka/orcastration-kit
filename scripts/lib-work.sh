#!/usr/bin/env bash
# lib-work.sh (orcastration-kit): where a project keeps its OWN work: trees, row folders, seat folders, logs, archive.
# Sourced; scripts/work-path.sh is its command, hooks/lib/work_paths.py is the same rule for hooks (tests/work-paths.test.sh pins both
# to the same answers). It only PRINTS and resolves paths: nothing is made by a lookup (the command's --make flag makes a folder).
#
#   <root>/trees/rows/<row>/<session>[-kind]   trees/trains/<n>   trees/cloud/<row>-<kind>   trees/export   trees/nightly
#   <root>/rows/<row>[/<file>]   <root>/seat/<ref>   <root>/logs[/<date>]   <root>/archive/<yyyy-mm>
#
# <root> = the project's MAIN checkout (from any tree or subfolder: git's common dir) + `work_root:` of docs/orchestration/ORCHESTRATION.md
# (default `.work`; relative = inside the main checkout; absolute and ~/ as written; a <placeholder> = the default); env KIT_WORK_ROOT first.
# The runtime state (gate slots, job slots, holds) is NOT here: it stays in ~/.orcastration-kit (lib-kit-home.sh), counted across projects.
# work_find: the new path when it exists, else (a row) its folder in archive/<yyyy-mm>/ (newest month first), else the OLD scratch path of
# the row or seat (read fallback while rows in flight live there), else the new path. Callers follow the team key `work_layout: enforced` (default off), so a project that does nothing behaves as before:
# the hooks (R2) and the makers and readers (R3: nightly-main.sh, brief.sh, the order text).
#
# Exit status: 0 ok · 64 a refused name, a refused length or a bad call (one line on stderr) · 1 no git repository here.

_work_err() { echo "work-path: $*" >&2; }
_work_usage() {
  _work_err "usage: work-path.sh [--make|--find] --root | tree row <row> <session> [kind] | tree train <n> | tree cloud <row> <kind> | tree export | tree nightly | row <row> [file] | seat <ref> | logs [date] | archive <yyyy-mm>"
  return 64
}

# _work_esc <name>: the name as one safe printable piece for a message: bytes 0x20 to 0x7E stay (a backslash does not), every other
# byte becomes \xNN (two upper-case hex digits), so a newline or an escape byte never reaches the terminal. Same rule in work_paths.py.
_work_esc() {
  printf '%s' "$1" | LC_ALL=C od -An -v -tu1 | LC_ALL=C awk '{ for (i = 1; i <= NF; i++) { b = $i + 0; if (b >= 32 && b <= 126 && b != 92) printf "%c", b; else printf "\\x%02X", b } }'
}

# _work_name <name>: one path part. Refused: empty, ".", "..", a slash, a leading "-", and any byte outside printable ASCII (0x21 to 0x7E:
# so no space, control character, non-ASCII or invalid byte). Judged on BYTES with LC_ALL=C, so the answer never depends on the locale;
# hooks/lib/work_paths.py applies the same rule to the same bytes.
_work_name() {
  local n="$1" why=""
  if   [ -z "$n" ];                    then why="empty"
  elif [ "$n" = "." ];                 then why="is '.'"
  elif [[ "$n" == *..* ]];             then why="holds '..'"
  elif [[ "$n" == */* ]];              then why="holds a slash"
  elif [ "$(printf '%s' "$n" | LC_ALL=C tr -d '!-~' | wc -c | tr -d ' ')" != 0 ]; then why="holds a byte outside printable ASCII (white space, control and non-ASCII bytes are refused)"
  elif [[ "$n" == -* ]];               then why="starts with '-'"
  fi
  [ -z "$why" ] && return 0
  _work_err "refused name '$(_work_esc "$n")': $why"; return 64
}

# _work_cap <path>: refuse a path over 200 BYTES (exit 64, one line).
_work_cap() {
  local n; n="$(printf '%s' "$1" | LC_ALL=C wc -c | tr -d ' ')"
  [ "$n" -le 200 ] && return 0
  _work_err "refused: the path is $n characters, over the 200 cap"; return 64
}

# _work_main: the MAIN checkout's physical path (the same from a linked tree), or return 1.
_work_main() {
  local cd main
  cd="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && [ -n "$cd" ] || return 1
  if [ "$(basename "$cd")" = ".git" ]; then main="$(dirname "$cd")"
  else main="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"; fi
  [ -n "$main" ] || return 1
  ( cd "$main" 2>/dev/null && pwd -P )
}

# work_layout_enforced: true when the team key `work_layout: enforced` is set in the MAIN checkout's ORCHESTRATION.md (default off).
# work_layout_key_in <file>: true when the file holds `work_layout: enforced` (a comment, `on` or `advised` is off). The ONE place that
# spells the key in shell (work_paths.py spells it for Python; tests/worktree-guard-work.test.sh pins both and the hook). Starts no process.
work_layout_key_in() {
  local line re='^[[:space:]]*work_layout:[[:space:]]*enforced([[:space:]]|#|$)'
  [ -r "$1" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ $re ]] && return 0
  done < "$1"
  return 1
}
work_layout_enforced() {
  local main; main="$(_work_main)" || return 1
  work_layout_key_in "$main/docs/orchestration/ORCHESTRATION.md"
}

# work_root: the project's work root, absolute.
work_root() {
  local main
  main="$(_work_main)" || { _work_err "not inside a git repository"; return 1; }
  _work_root_of "$main"
}

# _work_root_of <main checkout>: the root for a main checkout the caller already knows (a hook that has resolved it).
_work_root_of() {
  local main="$1" v
  v="${KIT_WORK_ROOT:-}"
  if [ -z "$v" ]; then
    v="$(sed -n -E 's/^[[:space:]]*work_root:[[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p' "$main/docs/orchestration/ORCHESTRATION.md" 2>/dev/null | head -n1)"
    v="$(printf '%s' "$v" | sed -E 's/[[:space:]]+#.*$//; s/[[:space:]]+$//; s/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/; s/^`(.*)`$/\1/')"
  fi
  case "$v" in ''|'<'*) v=".work" ;; esac
  case "$v" in
    "~/"*) v="${HOME:-}/${v#\~/}" ;;
    /*)    ;;
    *)     v="$main/${v#./}" ;;
  esac
  while [ "${#v}" -gt 1 ] && [ "${v%/}" != "$v" ]; do v="${v%/}"; done
  printf '%s\n' "$v"
}

# work_path <kind> <args...>: see the top of this file. Prints the path; makes nothing.
work_path() {
  local kind="${1:-}" root p rc
  [ "$#" -gt 0 ] && shift
  case "$kind" in
    tree)
      local sub="${1:-}"; [ "$#" -gt 0 ] && shift
      case "$sub" in
        row)    { [ "$#" -ge 2 ] && [ "$#" -le 3 ]; } || { _work_usage; return $?; }
                for a in "$@"; do _work_name "$a" || return $?; done
                p="trees/rows/$1/$2${3:+-$3}" ;;
        train)  [ "$#" -eq 1 ] || { _work_usage; return $?; }
                _work_name "$1" || return $?; p="trees/trains/$1" ;;
        cloud)  [ "$#" -eq 2 ] || { _work_usage; return $?; }
                for a in "$@"; do _work_name "$a" || return $?; done
                p="trees/cloud/$1-$2" ;;
        export) [ "$#" -eq 0 ] || { _work_usage; return $?; }; p="trees/export" ;;
        nightly) [ "$#" -eq 0 ] || { _work_usage; return $?; }; p="trees/nightly" ;;
        *)      _work_usage; return $? ;;
      esac ;;
    row)     { [ "$#" -ge 1 ] && [ "$#" -le 2 ]; } || { _work_usage; return $?; }
             for a in "$@"; do _work_name "$a" || return $?; done
             p="rows/$1${2:+/$2}" ;;
    seat)    [ "$#" -eq 1 ] || { _work_usage; return $?; }
             _work_name "$1" || return $?; p="seat/$1" ;;
    logs)    [ "$#" -le 1 ] || { _work_usage; return $?; }
             if [ "$#" -eq 1 ]; then _work_name "$1" || return $?; p="logs/$1"; else p="logs"; fi ;;
    archive) [ "$#" -eq 1 ] || { _work_usage; return $?; }
             _work_name "$1" || return $?; p="archive/$1" ;;
    *)       _work_usage; return $? ;;
  esac
  root="$(work_root)" || return $?
  p="$root/$p"
  _work_cap "$p" || return $?
  printf '%s\n' "$p"
}

# work_find row <row> [file] | seat <ref>: the new path if it exists, else (a row) the archived folder if there is one, else the old scratch
# path if it exists, else the new path.
# A file argument is appended to the chosen row folder (it need not exist); its name is checked like any name, and the new path with the
# file must fit the 200-byte cap whichever folder is chosen. Logs, trees and archive have no old home: the new path.
work_find() {
  local kind="${1:-}" new old file="" hasfile=0 scratch="${HOME:-}/.orcastration-kit/scratch" m best
  case "$kind" in
    row)  { [ "$#" -ge 2 ] && [ "$#" -le 3 ]; } || { _work_usage; return $?; }; [ "$#" -eq 3 ] && { hasfile=1; file="$3"; }
          new="$(work_path row "$2")" || return $?
          if [ "$hasfile" = 1 ]; then _work_name "$file" || return $?; _work_cap "$new/$file" || return $?; fi
          if [ ! -e "$new" ]; then
            # a row the seat archived (scripts/work-archive.sh): <root>/archive/<yyyy-mm>/<row>, the newest month first (names sort by month)
            best=""; for m in "$(work_root)"/archive/*/"$2"; do [ -d "$m" ] && best="$m"; done
            [ -n "$best" ] && new="$best"
          fi
          if [ ! -e "$new" ]; then
            best=""; for m in "$scratch"/*/*/"$2"; do [ -d "$m" ] || continue
              if [ -z "$best" ] || [ "$m" -nt "$best" ]; then best="$m"; fi; done
            [ -n "$best" ] && new="$best"
          fi ;;
    seat) [ "$#" -eq 2 ] || { _work_usage; return $?; }
          new="$(work_path seat "$2")" || return $?
          [ -e "$new" ] || { [ -d "$scratch/seat/$2" ] && new="$scratch/seat/$2"; } ;;
    *)    work_path "$@"; return $? ;;
  esac
  [ "$hasfile" = 1 ] && new="$new/$file"
  printf '%s\n' "$new"
}
