#!/usr/bin/env bash
# PreToolUse hook (orcastration-kit) for Edit|Write|MultiEdit|NotebookEdit: OPTIONAL worktree
# enforcement. Blocks file edits in the repo's MAIN checkout so every session works in its own
# linked worktree.
#
# NO-OP (exit 0, no output) unless ALL hold:
#   - the target file's repo carries the opt-in marker docs/orchestration/.kit-hooks;
#   - docs/orchestration/ORCHESTRATION.md says `worktrees: enforced` (default is `advised`);
#   - the file resolves inside the MAIN worktree (first entry of `git worktree list`), not a linked one;
#   - the file is not allowlisted: docs/orchestration/**, the log and the status doc (paths from
#     ORCHESTRATION.md -> Docs; defaults docs/timeline/build-log.md, docs/AI_CONTEXT.md). Those are
#     edited in place and committed within seconds by design;
#   - the file is not in the project's WORK FOLDER: <work_root>/{rows,seat,logs,archive}/... (the layout of
#     scripts/lib-work.sh; the root is `work_root:` or .work) AND git says it is ignored. The path is resolved first: a
#     ".." component, or a symlink that is the file itself, ends the pass (a link could leave the four folders).
# Team key `work_layout: enforced` (default off; needs the marker, not `worktrees:`): a Write that would create anything NEW directly in
# the folder that holds the project (the parent of the main checkout: a new file OR a new top-level folder; a file inside a folder that
# exists there is fine) is refused too. The texts name the kit's own scripts/work-path.sh by absolute path (a project may hold no copy).
# Override: ALLOW_WORK_LAYOUT=1 in the hook's environment.
# Speed: a Write that creates nothing new directly in a folder, or whose project has the key off, starts no process for the layout key
# (the main checkout's ORCHESTRATION.md is found from the session cwd with shell builtins, a linked tree's .git file names it; the key
# is spelled once, in scripts/lib-work.sh).
# Anything unparseable, or outside a git repo, is allowed. Deliberately no set -e: a hook must never
# break a tool call. No network; two git calls (one more for the layout key when it is on, and check-ignore for the work-folder pass).

input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

# First value of a top-level-looking string key. JSON escapes any quote inside a string as \",
# so '"key"' followed by ':' can only match a real key, never file content.
json_str() {
  printf '%s' "$input" | grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" 2>/dev/null | head -n1 \
    | sed -e 's/^[^:]*:[[:space:]]*"//' -e 's/"$//' -e 's#\\/#/#g'
}

path="$(json_str file_path)"
[ -n "$path" ] || path="$(json_str notebook_path)"
[ -n "$path" ] || exit 0
case "$path" in *\\*) exit 0 ;; esac   # escaped chars we don't decode: allow rather than guess

if [ "${path#/}" = "$path" ]; then       # relative -> resolve against the session cwd
  cwd="$(json_str cwd)"
  [ -n "$cwd" ] || cwd="${CLAUDE_PROJECT_DIR:-$PWD}"
  path="$cwd/$path"
fi

# Nearest existing ancestor directory (Write may target a file or dirs that don't exist yet).
dir="$(dirname -- "$path")"; rest="$(basename -- "$path")"
while [ ! -d "$dir" ]; do
  rest="$(basename -- "$dir")/$rest"; dir="$(dirname -- "$dir")"
  case "$dir" in /|.) break ;; esac
done
[ -d "$dir" ] || exit 0
phys="$(cd -- "$dir" 2>/dev/null && pwd -P)" || exit 0
full="$phys/$rest"

deny() {
  local reason="$1"
  # one line in the shared block log (hooks/lib/blocklog.sh); a helper that cannot load changes nothing
  . "$HOOKDIR/lib/blocklog.sh" 2>/dev/null && kit_block_log worktree-guard deny "$reason" "$input"
  reason="$(printf '%s' "$reason" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$reason"
  exit 0
}
esc() {  # a name safe to print: control and non-ASCII bytes as \xNN (the rule of lib-work.sh's _work_esc)
  printf '%s' "$1" | LC_ALL=C od -An -v -tu1 | LC_ALL=C awk '{ for (i = 1; i <= NF; i++) { b = $i + 0; if (b >= 32 && b <= 126 && b != 92) printf "%c", b; else printf "\\x%02X", b } }'
}
hd="${BASH_SOURCE[0]}"; case "$hd" in */*) hd="${hd%/*}" ;; *) hd=. ;; esac     # parameter expansion, not dirname: no process start
HOOKDIR="$(cd -- "$hd" && pwd)"
LIBWORK="$HOOKDIR/../scripts/lib-work.sh"
helperq() {  # the kit's own scripts/work-path.sh by absolute path, shell-quoted (a project may hold no copy)
  printf '%q' "$(cd -- "$HOOKDIR/.." 2>/dev/null && pwd)/scripts/work-path.sh"
}

# work_layout: enforced = anything NEW directly in the parent folder of the project's main checkout (a file, or a first folder that
# does not exist yet) is refused. Cheap first: only when the first part below $phys is new, only when the main checkout's ORCHESTRATION.md
# (found from the session cwd) says enforced (shell builtins, no process, and no git call: the parent folder is worked out from the .git paths).
first="${rest%%/*}"
if [ ! -e "$phys/$first" ] && [ "${ALLOW_WORK_LAYOUT:-}" != 1 ] && [ -f "$LIBWORK" ]; then
  lcwd=""; re='"cwd"[[:space:]]*:[[:space:]]*"([^"]*)"'     # the session cwd without a process (json_str would start grep, head and sed)
  [[ "$input" =~ $re ]] && lcwd="${BASH_REMATCH[1]//\\\//\/}"
  [ -n "$lcwd" ] || lcwd="${CLAUDE_PROJECT_DIR:-$PWD}"
  lmain=""; ld="$lcwd"
  while [ -n "$ld" ]; do                 # the project's MAIN checkout from strings: a linked tree's .git file names it
    if [ -d "$ld/.git" ]; then lmain="$ld"; break; fi
    if [ -f "$ld/.git" ]; then
      lgit=""; IFS= read -r lgit < "$ld/.git" 2>/dev/null; lgit="${lgit#gitdir: }"
      case "$lgit" in
        */.git/worktrees/*)
          lmain="${lgit%/.git/worktrees/*}"
          case "$lmain" in /*) ;; *) lmain="$ld/$lmain" ;; esac      # a RELATIVE gitdir (git --relative-paths) is relative to the folder of the .git file
          # not a usable main checkout (no .git folder there): ask git, never pass on a guess
          [ -d "$lmain/.git" ] || lmain="$(git -C "$lcwd" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')" ;;
        *) lmain="$ld" ;;
      esac
      break
    fi
    [ "$ld" = / ] && break
    ld="${ld%/*}"; [ -n "$ld" ] || ld=/
  done
  if [ -n "$lmain" ] && . "$LIBWORK" 2>/dev/null && work_layout_key_in "$lmain/docs/orchestration/ORCHESTRATION.md"; then
    if lmain="$(cd -- "$lmain" 2>/dev/null && pwd -P)" && [ "${lmain%/*}" = "${phys%/}" ] \
       && [ -f "$lmain/docs/orchestration/.kit-hooks" ]; then
      deny "Blocked by orcastration-kit: this project keeps its work inside its own folder (work_layout: enforced), and $(esc "$first") would be new directly in $phys, the folder that holds every project (a new file or a new top-level folder; a file inside a folder that already exists there is fine). Make the right place with bash $(helperq) --make row <row> (or seat <ref> or logs [date]) and write there."
    fi
  fi
fi

top="$(git -C "$phys" rev-parse --show-toplevel 2>/dev/null)" || exit 0          # git call 1
[ -n "$top" ] || exit 0
main="$(git -C "$phys" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"  # git call 2
[ -n "$main" ] || exit 0
main="$(cd -- "$main" 2>/dev/null && pwd -P)" || exit 0
[ "$top" = "$main" ] || exit 0          # file lives in a linked worktree -> allowed

conf="$main/docs/orchestration/ORCHESTRATION.md"
[ -f "$main/docs/orchestration/.kit-hooks" ] || exit 0
[ -f "$conf" ] || exit 0
grep -Eq '^[[:space:]]*worktrees:[[:space:]]*enforced([[:space:]]|#|$)' "$conf" 2>/dev/null || exit 0

rel="${full#"$main"/}"
[ "$rel" != "$full" ] || exit 0         # not under the main checkout -> allowed

docpath() {  # <key regex> <default>
  local v
  v="$(sed -n -E "s/^[[:space:]]*($1):[[:space:]]*([^[:space:]#]+).*/\\2/p" "$conf" 2>/dev/null | head -n1)"
  case "$v" in ''|'<'*) v="$2" ;; esac
  printf '%s' "${v#./}"
}
case "$rel" in
  docs/orchestration/*) exit 0 ;;
  "$(docpath 'log' 'docs/timeline/build-log.md')") exit 0 ;;
  "$(docpath 'status doc' 'docs/AI_CONTEXT.md')") exit 0 ;;
esac

# The project's work folder passes: <work_root>/{rows,seat,logs,archive}/... AND git-ignored; resolved first.
work_pass() {
  [ -f "$LIBWORK" ] || return 1
  case "/$rest/" in */../*|*/./*) return 1 ;; esac      # a ".." could leave the folders: the written path is judged as given
  local acc="$phys" part oldifs="$IFS"                 # a link anywhere in the part below the resolved folder (the file itself,
  IFS=/; for part in $rest; do acc="$acc/$part"; if [ -L "$acc" ]; then IFS="$oldifs"; return 1; fi; done; IFS="$oldifs"   # a dangling one): it may point anywhere
  local root rootp
  root="$( . "$LIBWORK" 2>/dev/null && _work_root_of "$main" 2>/dev/null )" || return 1
  [ -n "$root" ] || return 1
  rootp="$(cd -- "$root" 2>/dev/null && pwd -P)" || rootp="$root"     # a work folder that is itself a link is judged by where it lives
  case "$full" in
    "$rootp"/rows/?*|"$rootp"/seat/?*|"$rootp"/logs/?*|"$rootp"/archive/?*) ;;
    *) return 1 ;;
  esac
  git -C "$main" check-ignore -q -- "$full" 2>/dev/null                # git call 3
}
work_pass && exit 0

deny "Blocked by orcastration-kit: this repo enforces one git worktree per session, and $(esc "$rel") is in the MAIN checkout ($main). Create or use your own worktree, then make this edit there: git worktree add \"\$(bash $(helperq) --make tree row <row> <session>)\" -b <branch> (or the EnterWorktree tool if available). Notes, verdicts, logs and drafts go in the project's work folder (bash $(helperq) --make row <row>, seat <ref> or logs), which stays editable here when git ignores it. Board, log and status-doc files stay editable in place. The user can turn enforcement off by setting worktrees: advised in docs/orchestration/ORCHESTRATION.md, or by asking Claude to change it."
