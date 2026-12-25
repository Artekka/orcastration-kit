#!/usr/bin/env bash
# The one removal-safety check shared by scripts/seat-merge.sh (a merged row's builder worktree) and any retro step that
# retires merged worktrees. Source it; it defines functions only.
#
# worktree_removal_blocker <path> <branch> <exempt-worktree> [detached]
#   Prints ONE reason (no "kept" prefix) when the tree must NOT be removed, and nothing when it may be. Returns 0 either way.
#   <exempt-worktree> is a tree that is never removed (the caller's own); pass "" for none. Run it inside the repo.
#   detached: the literal word "detached" skips only the "commits not on origin/main" check, for a caller (scripts/disk-sweep.sh)
#   that proves another way that origin has every commit (the same tip on origin, or a keep ref written first). Any other value
#   (or none) keeps the check.
#   The order is the safety order: every check fails closed (a git or find error keeps the tree).
#   `git worktree remove` deletes IGNORED files a plain status omits, hence the ignored / skip-worktree / ahead / recent checks.
#
#   After the recent-file check, a process whose cwd is inside the tree and a LIVE Claude Code session that stands in it
#   (scripts/live_session_cwds.py) keep it; BW_EXEMPT_PIDS (space-separated pids) is ignored by both checks.
#   Seams (tests): BW_PROC_ROOT (default /proc; both checks read it), BW_CLAUDE_CONFIG_DIRS (the helper's account folders),
#   BW_LIVE_SESSIONS_FILE (a fake session list in the helper's "<pid><tab><folder>" shape; set, the helper is not run). A set
#   seam prints one TEST SEAM SET line on stderr.
#
# worktree_remove_clean <path>
#   `git worktree remove <path>` (never --force) after unlinking the tree's untracked node_modules SYMLINKS, which a plain remove
#   refuses as untracked files. Only a symlink whose name is exactly node_modules goes, and `rm` on a link never touches its target.
#   Any other uncommitted or untracked entry: nothing is unlinked, one line on stderr, return 1. Call it after the blocker said "".

# ── rebuildable_dirs: a project's own rebuildable cache folders ───────────────────────────────────────────────────────────────
# bw_load_rebuildable_dirs <main checkout> reads the team block's optional `rebuildable_dirs: <folder>, <folder>` key (the main
# checkout's docs/orchestration/ORCHESTRATION.md) into _BW_RBD, one folder name a line. _bw_rebuildable then counts an ignored path
# under such a folder as rebuildable output, like node_modules: a Godot project lists `.godot, .import`, so a merged, clean, idle
# tree that holds only that cache is removed instead of kept for ever. No key (or an empty one) = an empty list, so a project that
# does not set it sees no change. A name is one folder, never a path: letters, digits, `.`, `_`, `-`; not starting with `-`; no
# `..`; never `.git`. A bad key is not guessed at: the WHOLE key is ignored (nothing extra is rebuildable, so a tree is kept, the
# safe side) and ONE warning line goes to stderr. It loads once per main checkout in one shell: call it from the script's main shell
# before the loop, or each $( ... ) call of the blocker reads the file again and repeats the warning.
_BW_RBD=""; _BW_RBD_FOR=""
bw_main_tree() { git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p'; }   # run inside the repo
bw_load_rebuildable_dirs() {
  local main=${1:-} conf raw part name list="" why="" parts=()
  [ -n "$main" ] || return 0
  [ "${_BW_RBD_FOR-}" = "$main" ] && return 0
  _BW_RBD_FOR=$main; _BW_RBD=""
  conf="$main/docs/orchestration/ORCHESTRATION.md"
  [ -f "$conf" ] || return 0
  # the first uncommented line wins (a `# rebuildable_dirs:` line is no key); a trailing `# comment` and a CR end are cut
  raw=$(sed -n 's/^[[:space:]]*rebuildable_dirs:[[:space:]]*\([^#]*\).*$/\1/p' "$conf" 2>/dev/null | head -n1 | tr -d '\r')
  raw=${raw%"${raw##*[![:space:]]}"}
  [ -n "$raw" ] || return 0
  case "$raw" in *,) why="a trailing comma" ;; esac
  if [ -z "$why" ]; then
    IFS=, read -ra parts <<< "$raw"
    for part in "${parts[@]}"; do
      name=${part#"${part%%[![:space:]]*}"}; name=${name%"${name##*[![:space:]]}"}
      if [ -z "$name" ]; then why="an empty entry"; break; fi
      if ! [[ "$name" =~ ^[A-Za-z0-9_.][A-Za-z0-9_.-]*$ ]] || [[ "$name" == *..* ]] || [ "$name" = . ] || [ "$name" = .git ]; then
        why="'$name' is not a plain folder name (letters, digits, . _ -; no slash, glob, space or ..; not .git)"; break
      fi
      list+="$name"$'\n'
    done
  fi
  if [ -n "$why" ]; then
    echo "rebuildable_dirs: $why (value '$raw'); the key is ignored, so no folder counts as rebuildable output" >&2
    return 0
  fi
  _BW_RBD=${list%$'\n'}
}

# An untracked node_modules SYMLINK: .gitignore's `node_modules/` matches a directory only, so git lists a link as "?? node_modules".
# It is rebuildable (a link to an install), so neither the blocker nor worktree_remove_clean counts it as work. A regular file or a
# directory of that name, and any quoted path, do not match.
_bw_nm_link() {  # $1 = tree path, $2 = one porcelain line
  local e
  case "$2" in "?? node_modules" | "?? "*/node_modules) e=${2#?? } ;; *) return 1 ;; esac
  [ -L "$1/$e" ]
}
# _bw_rebuildable <ignored entry as `status --ignored=matching` prints it>: true for output a command regenerates, never hand-written:
# node_modules (an install), dist (a build), *.tsbuildinfo (tsc), .turbo and coverage (caches), __pycache__ (python bytecode),
# and every folder the project lists in `rebuildable_dirs:` (bw_load_rebuildable_dirs above; empty unless the project sets it).
# Shared by the blocker below and scripts/disk-sweep.sh, which saves every OTHER ignored entry before it removes a dirty tree.
_bw_rebuildable() {
  local n
  case "$1" in
    node_modules/ | */node_modules/ | dist/ | */dist/ | *.tsbuildinfo | .turbo/ | */.turbo/ | coverage/ | */coverage/ | __pycache__/ | */__pycache__/) return 0 ;;
    \"*) return 1 ;;   # a quoted path (odd characters) is never matched against the project's list: fail closed
  esac
  # the project's own folders (rebuildable_dirs): the folder itself or anything under it, at any depth. A plain FILE of that name
  # (no slash after it) and a longer or suffixed name (.godotx, my.godot) do not match.
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    case "$1" in "$n"/* | */"$n"/*) return 0 ;; esac
  done <<< "${_BW_RBD-}"
  return 1
}
_BW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"   # live_session_cwds.py sits beside this file
worktree_removal_blocker() {
  local path=$1 br=$2 exempt=${3:-} detached=${4:-} first line st dirty ign hidden ahead idle recent cwdlink target sdirs cls kind rest
  local proc=${BW_PROC_ROOT:-/proc} sessions scwd pid k seams=""
  # a test seam left set in a real merge or sweep decides removals from a fake state: say so, loudly.
  for k in BW_LIVE_SESSIONS_FILE BW_PROC_ROOT BW_CLAUDE_CONFIG_DIRS; do [ -z "${!k+x}" ] || seams+=" $k=${!k}"; done
  [ -z "$seams" ] || echo "builder-worktree: TEST SEAM SET (${seams# }): the busy check reads that, not this host's live processes and sessions" >&2
  first=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
  bw_load_rebuildable_dirs "$first"   # a no-op when the caller's main shell loaded it already (the warning must not repeat per tree)
  if [ ! -d "$path" ]; then echo "its directory is gone (git worktree prune removes the entry)"; return 0; fi
  path=$(cd "$path" && pwd -P)
  if [ -n "$exempt" ] && [ -d "$exempt" ] && [ "$path" = "$(cd "$exempt" && pwd -P)" ]; then echo "it is the merge worktree this ran in"; return 0; fi
  if [ -n "$first" ] && [ -d "$first" ] && [ "$path" = "$(cd "$first" && pwd -P)" ]; then echo "it is the main working tree"; return 0; fi
  # ONE status call, with --untracked-files=normal given explicitly. A shared `status.showUntrackedFiles=no`
  # (or a bad value that makes git exit 128) made a plain call print nothing, which read as "clean" and let
  # `git worktree remove` delete the untracked and ignored files. Fail closed: any non-zero git exit keeps the tree.
  if ! st=$(git -C "$path" status --porcelain --untracked-files=normal --ignored=matching 2>&1); then
    echo "git status failed, so the tree cannot be shown clean ($(printf '%s' "$st" | head -1))"; return 0
  fi
  dirty=$(printf '%s\n' "$st" | grep -v '^!! ' | while IFS= read -r line; do
    [ -n "$line" ] || continue
    _bw_nm_link "$path" "$line" && continue
    printf '%s\n' "$line"; break
  done)
  if [ -n "$dirty" ]; then echo "it has uncommitted or untracked files ($dirty)"; return 0; fi
  # any ignored entry (`!! `) outside this allowlist of rebuildable output keeps the tree.
  ign=$(printf '%s\n' "$st" | sed -n 's/^!! //p' | while IFS= read -r ign; do
    _bw_rebuildable "$ign" || { printf '%s\n' "$ign"; break; }
  done)
  if [ -n "$ign" ]; then echo "it has an ignored file that is not rebuildable output ($ign)"; return 0; fi
  # a skip-worktree (S) or assume-unchanged (lowercase) entry hides local edits from status.
  if ! hidden=$(git -C "$path" -c core.quotePath=false ls-files -v 2>&1); then echo "git ls-files failed ($(printf '%s' "$hidden" | head -1))"; return 0; fi
  hidden=$(printf '%s\n' "$hidden" | grep -E '^[a-zS] ' || true)
  # A CONE sparse tree (a small worktree that checks out only a few folders) marks every file outside its set skip-worktree, so the
  # check above would keep all of them forever. There an `S` entry is exempt only when it lies OUTSIDE the set: its folder is neither
  # inside a listed folder nor an ancestor of one (a cone also keeps the files directly in an ancestor folder), and a root file is
  # always inside. A lowercase tag (assume-unchanged), a hand-set `S` inside the set, a quoted path, and any non-cone sparse tree
  # still keep the tree (fail closed).
  if [ -n "$hidden" ] && [ "$(git -C "$path" config --get core.sparseCheckout 2>/dev/null)" = true ] \
    && [ "$(git -C "$path" config --get core.sparseCheckoutCone 2>/dev/null)" = true ]; then
    sdirs=$(git -C "$path" sparse-checkout list 2>/dev/null) || sdirs=""
    if [ -n "$sdirs" ]; then
      # awk classifies: "K<TAB>entry" keeps the tree at once; "O<TAB>path" is outside the set. An outside entry still keeps the tree when
      # the path EXISTS on disk: with sparse.expectFilesOutsideOfPatterns=true git leaves the S bit on a present file and status hides
      # it, so work written there would look like "outside the set" and be deleted.
      cls=$(printf '%s\n' "$hidden" | awk -v dirs="$sdirs" '
        BEGIN { n = split(dirs, D, "\n") }
        { if (substr($0, 1, 1) != "S") { print "K\t" $0; exit }
          p = substr($0, 3); inside = 0
          if (substr(p, 1, 1) == "\"") inside = 1
          else { d = p
            if (!sub(/\/[^\/]*$/, "", d)) inside = 1
            else for (i = 1; i <= n; i++) { x = D[i]; sub(/^\//, "", x); sub(/\/$/, "", x); if (x == "") continue
              if (d == x || index(d, x "/") == 1 || index(x, d "/") == 1) inside = 1 } }
          if (inside) { print "K\t" $0; exit }
          print "O\t" p }')
      hidden=""
      while IFS=$'\t' read -r kind rest; do
        case "$kind" in
          K) hidden=$rest; break ;;
          O) if [ -e "$path/$rest" ] || [ -L "$path/$rest" ]; then hidden="S $rest"; break; fi ;;
        esac
      done <<< "$cls"
    else hidden=$(printf '%s\n' "$hidden" | head -1); fi
  else hidden=$(printf '%s\n' "$hidden" | head -1); fi
  if [ -n "$hidden" ]; then echo "it has a skip-worktree or assume-unchanged file ($hidden)"; return 0; fi
  # commits on the local branch that origin/main lacks would be stranded on a branch nobody looks at.
  if [ "$detached" != detached ]; then
    ahead=$(git rev-list --count "origin/main..refs/heads/$br" 2>/dev/null || echo "?")
  else ahead=0; fi
  if [ "$ahead" != 0 ]; then echo "branch $br has $ahead commit(s) not on origin/main"; return 0; fi
  # a live session has no cwd in its worktree between two commands, so the process scan below can miss it. A file
  # changed in the last $idle minutes (default 30) means someone is working there. Dependency and build output is skipped.
  idle="${SEAT_MERGE_IDLE_MINUTES:-30}"
  if ! recent=$(find "$path" \( -name node_modules -o -name dist -o -name .turbo -o -name coverage \) -prune -o -type f -mmin "-$idle" -print -quit 2>/dev/null); then
    echo "find could not scan it, so it cannot be shown idle"; return 0
  fi
  if [ -n "$recent" ]; then echo "a file changed in the last $idle min (${recent#"$path"/})"; return 0; fi
  for cwdlink in "$proc"/[0-9]*/cwd; do
    target=$(readlink "$cwdlink" 2>/dev/null) || continue
    pid=$(basename "$(dirname "$cwdlink")")
    case " ${BW_EXEMPT_PIDS:-} " in *" $pid "*) continue ;; esac
    case "$target" in "$path"|"$path"/*) echo "a process (pid $pid) has its cwd inside it"; return 0 ;; esac
  done
  # A LIVE Claude Code session that stands in the tree (scripts/live_session_cwds.py: its transcript's last "cwd"). A session is
  # no process cwd between two commands, so the scan above misses an idle builder, and a cleanup removed its tree (its shell fell
  # back to the main checkout). BW_EXEMPT_PIDS counts for sessions too (a session closing its own tree). The helper failing (it
  # could not read the session registry) keeps the tree: fail closed, as every check here. Nothing is signaled.
  if [ -n "${BW_LIVE_SESSIONS_FILE:-}" ]; then
    if ! sessions=$(cat -- "$BW_LIVE_SESSIONS_FILE" 2>/dev/null); then
      echo "the live-session check could not run, so no session can be ruled out"; return 0
    fi
  elif command -v python3 >/dev/null 2>&1; then
    if ! sessions=$(BW_PROC_ROOT="$proc" python3 -B "$_BW_DIR/live_session_cwds.py" 2>/dev/null); then
      echo "the live-session check could not run, so no session can be ruled out"; return 0
    fi
  else sessions=""; fi  # no python3: the process scan and the recent-file check above are the only signs (as before this check)
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    # only "<digits><tab><non-empty>" is a session line; anything else is a cannot-tell keep, never skipped (a skip would let the
    # tree be removed).
    if ! [[ "$line" =~ ^([0-9]+)$'\t'(.+)$ ]]; then
      echo "a live session (pid ?) could not be read (a malformed session list line), so it may stand in it"; return 0
    fi
    pid=${BASH_REMATCH[1]} scwd=${BASH_REMATCH[2]}
    case " ${BW_EXEMPT_PIDS:-} " in *" $pid "*) continue ;; esac
    if [ "$scwd" = "?" ]; then echo "a live session (pid $pid) could not be read, so it may stand in it"; return 0; fi
    [ -d "$scwd" ] && scwd=$(cd "$scwd" 2>/dev/null && pwd -P || printf '%s' "$scwd")
    case "$scwd" in "$path"|"$path"/*) echo "a live session (pid $pid) stands in it"; return 0 ;; esac
  done <<< "$sessions"
  return 0
}

worktree_remove_clean() {
  local path=$1 st line links=() l
  if ! st=$(git -C "$path" status --porcelain --untracked-files=normal 2>&1); then
    echo "git status failed ($(printf '%s' "$st" | head -1))" >&2; return 1
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if _bw_nm_link "$path" "$line"; then links+=("$path/${line#?? }"); continue; fi
    echo "it has uncommitted or untracked files ($line)" >&2; return 1
  done <<< "$st"
  for l in ${links[@]+"${links[@]}"}; do rm -- "$l" || return 1; done
  git worktree remove "$path"
}
