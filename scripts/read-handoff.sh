#!/usr/bin/env bash
# read-handoff.sh (orcastration-kit): the seat's READ hand-off check as ONE command, before a sha goes to a reader.
#   bash read-handoff.sh [-C <repo>] <branch> <sha> <ROW> [--log <file>] [--brief <file>]
# Steps, in this order (the first refusal stops it):
#   1. gate evidence (exit 66). --log <file>: the file must be readable, name the sha (its first 12 characters), hold a green line
#      (GATE GREEN, PRECHECK GREEN, or "Tests N passed") and no red one (GATE RED, PRECHECK RED, "Tests N failed").
#      The project's own receipt check is called through the `receipt check:` key of its ORCHESTRATION.md (a command; it gets the full
#      sha and the branch as its two arguments, runs in the repo, exit 0 = pass). It is called, not replaced: this script has no
#      receipt format of its own. A check that exits non-zero or cannot run is a refusal, never a skip. With a key AND a log, both pass.
#      With neither, the OK line says "gate: NOT CHECKED (none configured)": the line says it, the exit stays 0.
#   2. origin (67 / 68): `git ls-remote origin refs/heads/<branch>` prints the sha. 67 = another sha or no such branch (the push to run is
#      named), 68 = origin cannot be asked. The remote name is $READ_HANDOFF_REMOTE (default origin).
#   3. the contract (65): `brief.sh --check <ROW>` (no result line in the brief); no brief, or a result line, is a refusal. --brief <file>:
#      the brief of a row whose brief lives in ANOTHER repo (a kit row run from the kit tree, its brief in the project): this step reads that
#      file and skips the lookup in this tree (a missing or unreadable file is a refusal that names its path). Everything else still
#      reads THIS repo: step 1's `receipt check:` key, step 2's origin, step 4's evidence dir (the verdict lookup). Run from the repo
#      whose branch and origin the sha is on.
#   4. a verdict (3): `brief.sh --verdict <ROW> <sha>` finds none = go; a verdict file already there = "ALREADY READ" and the path, exit 3.
# One line on stdout when it passes ("read-handoff: OK <ROW> <sha10> branch <b> at origin · gate: ... · contract clean · no verdict yet");
# a checkout over 20 commits behind its upstream adds one `note:` line on stderr (never stdout);
# a refusal prints "read-handoff: REFUSED <step>: <why>" on stderr and leaves stdout empty. Exit: 0 ok, 3 already read, 64 usage (also a
# sha that is no commit here), 65 contract, 66 gate evidence, 67 origin mismatch or no branch, 68 origin cannot be asked.
# READ ONLY: `git ls-remote`, reads of the checkout and of the brief; no fetch into the project, nothing written or deleted (--brief
# stages a copy of the file in a scratch folder under $TMPDIR and removes it before this script ends)
# (brief.sh runs with BRIEF_NO_FETCH=1, so the brief is read from the checkout's last fetched origin copy, else the working tree).
# brief.sh is found beside this script's plugin (../skills/orient-brief/brief.sh), else under $CLAUDE_PLUGIN_ROOT, else at $BRIEF_SH.
set -u
usage() { echo "usage: bash read-handoff.sh [-C <repo>] <branch> <sha> <ROW> [--log <file>] [--brief <file>]" >&2; exit 64; }
repo=""; log=""; logset=0; briefile=""; briefset=0; pos=()
while [ $# -gt 0 ]; do
  case "$1" in
    -C) [ $# -ge 2 ] || usage; repo="$2"; shift 2 ;;
    --log) [ $# -ge 2 ] || usage; log="$2"; logset=1; shift 2 ;;
    --brief) [ $# -ge 2 ] || usage; briefile="$2"; briefset=1; shift 2 ;;
    -*) usage ;;
    *) pos+=("$1"); shift ;;
  esac
done
[ "${#pos[@]}" -eq 3 ] || usage
branch="${pos[0]}"; shaarg="${pos[1]}"; row="${pos[2]}"
if [ "$briefset" = 1 ]; then case "$briefile" in /*) ;; *) briefile="$PWD/$briefile" ;; esac; fi   # before -C moves the folder
[ -z "$repo" ] || cd "$repo" 2>/dev/null || { echo "read-handoff: cannot enter $repo" >&2; exit 64; }
sha="$(git rev-parse -q --verify "$shaarg^{commit}" 2>/dev/null)" || { echo "read-handoff: $shaarg is no commit in this repo" >&2; usage; }
s10="${sha:0:10}"; s12="${sha:0:12}"
# A checkout far behind its origin (last fetched, no fetch here) is a reason to read in a fresh worktree: say so on STDERR only. Stdout stays
# the one OK line; the seat reads both streams and no script parses stderr.
behind="$(git rev-list --count 'HEAD..@{upstream}' 2>/dev/null)" || behind=0
if [ "${behind:-0}" -gt 20 ]; then echo "read-handoff: note: this checkout is ${behind} commits behind its origin; read and build in a fresh worktree off the origin, not here" >&2; fi
refuse() { echo "read-handoff: REFUSED $1: $2" >&2; exit "$3"; }
# run_limited <seconds> <command...>: the command under a time limit, exit 124 when the limit ended it. GNU `timeout`, else `gtimeout` (macOS
# with coreutils), else a background-and-kill fallback (macOS has neither by default): the command runs as its own process group, a
# watcher ends the whole group after the limit, and the exit is mapped to 124 as `timeout` does.
run_limited() {
  local lim=$1 pid w fired rc; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$lim" "$@"; return $?; fi
  if command -v gtimeout >/dev/null 2>&1; then gtimeout "$lim" "$@"; return $?; fi
  fired="$(mktemp)" || return 125
  set -m; "$@" & pid=$!; set +m
  ( sleep "$lim" & sp=$!; trap 'kill "$sp" 2>/dev/null; exit 0' TERM; wait "$sp"
    if kill -0 "$pid" 2>/dev/null; then echo 1 > "$fired"; kill -TERM -- "-$pid" 2>/dev/null; sleep 1; kill -KILL -- "-$pid" 2>/dev/null; fi ) >/dev/null 2>&1 &
  w=$!
  wait "$pid"; rc=$?
  kill -TERM "$w" 2>/dev/null; wait "$w" 2>/dev/null
  [ -s "$fired" ] && rc=124
  rm -f "$fired"; return "$rc"
}

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
brief=""
for c in "${BRIEF_SH:-}" "$HERE/../skills/orient-brief/brief.sh" "${CLAUDE_PLUGIN_ROOT:-/nonexistent}/skills/orient-brief/brief.sh"; do
  [ -n "$c" ] && [ -r "$c" ] && { brief="$c"; break; }
done
[ -n "$brief" ] || refuse contract "cannot find brief.sh (set BRIEF_SH or CLAUDE_PLUGIN_ROOT)" 65

# ── 1. gate evidence ──────────────────────────────────────────────────────────
ob="${BRIEF_BRANCH:-$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')}"; ob="${ob:-main}"
orch="docs/orchestration/ORCHESTRATION.md"
otext="$(git show "origin/$ob:$orch" 2>/dev/null || cat "$orch" 2>/dev/null)"
chk="$(printf '%s\n' "$otext" | sed -nE 's/^receipt check:[[:space:]]*//p' | head -1 | sed -E 's/ {2,}#.*//; s/[[:space:]]+$//; s/^`//; s/`$//')"
gate=()
if [ -n "$chk" ]; then
  # a time limit (READ_HANDOFF_CHECK_TIMEOUT_S, default 120 s): timeout signals the check's whole process group; 124 = the limit was hit
  climit="${READ_HANDOFF_CHECK_TIMEOUT_S:-120}"
  cout="$(run_limited "$climit" bash -c "$chk \"\$@\"" receipt "$sha" "$branch" 2>&1)"; crc=$?
  [ "$crc" -ne 124 ] || refuse gate "the project's receipt check ($chk) ran past its time limit of $climit s" 66
  [ "$crc" -eq 0 ] || refuse gate "the project's receipt check ($chk) failed at $s10 (exit $crc): $(printf '%s' "$cout" | head -3 | tr '\n' ' ')" 66
  gate+=("receipt check passed")
fi
if [ "$logset" -eq 1 ]; then
  { [ -f "$log" ] && [ -r "$log" ]; } || refuse gate "cannot read the gate log $log" 66
  # The throttle's log: a first line "SHA <sha>" and a last line "exit <rc>". With a SHA line, ITS sha must be the tip (a mention elsewhere
  # does not count). With no SHA line the full 40-character sha must appear (a prefix does not).
  logsha="$(LC_ALL=C sed -nE 's/^SHA[[:space:]]+([0-9A-Fa-f]+).*/\1/p' "$log" | head -1 | tr 'A-F' 'a-f')"
  if [ -n "$logsha" ]; then
    [ "$logsha" = "$sha" ] || refuse gate "the gate log's SHA line names $logsha, not the tip $sha" 66
  else
    grep -qiF -- "$sha" "$log" || refuse gate "the gate log $log has no SHA line and does not name the full sha $sha" 66
  fi
  lastline="$(LC_ALL=C grep -v '^[[:space:]]*$' "$log" | tail -1)"
  if [[ "$lastline" =~ ^exit[[:space:]]+([0-9]+)[[:space:]]*$ ]] && [ "${BASH_REMATCH[1]}" -ne 0 ]; then
    refuse gate "the gate log ends with exit ${BASH_REMATCH[1]}" 66
  fi
  LC_ALL=C grep -qE '^[^A-Za-z0-9]*(VOID|REFUSED)' "$log" && refuse gate "the gate log holds a VOID or REFUSED line" 66
  LC_ALL=C grep -qiE 'Test Files +[1-9][0-9]* +failed' "$log" && refuse gate "the gate log holds a red line (Test Files failed)" 66
  if LC_ALL=C grep -qiE '^[^A-Za-z0-9]*((GATE|PRECHECK) +RED|Tests?:? +[0-9,]+ +failed)' "$log"; then
    refuse gate "the gate log $log holds a red line" 66
  fi
  LC_ALL=C grep -qiE '^[^A-Za-z0-9]*((GATE|PRECHECK) +GREEN|Tests?:? +[0-9,]+ +passed)' "$log" \
    || refuse gate "the gate log $log holds no green line (GATE GREEN, PRECHECK GREEN or Tests N passed)" 66
  gate+=("log names the sha")
fi
if [ "${#gate[@]}" -eq 0 ]; then gnote="NOT CHECKED (none configured)"
else gnote="$(printf '%s; ' "${gate[@]}")"; gnote="${gnote%; }"; fi

# ── 2. origin ─────────────────────────────────────────────────────────────────
remote="${READ_HANDOFF_REMOTE:-origin}"
out="$(git ls-remote "$remote" "refs/heads/$branch" 2>/dev/null)" || refuse origin "CANNOT ASK origin about $branch (git ls-remote $remote failed); fix the connection and run this again" 68
tip="${out%%[[:space:]]*}"
[ "$tip" = "$sha" ] || refuse origin "origin's $branch is at ${tip:-no such branch}, not at $sha; the builder runs: git push origin $sha:refs/heads/$branch" 67

# ── 3. the contract ───────────────────────────────────────────────────────────
if [ "$briefset" = 1 ]; then
  { [ -f "$briefile" ] && [ -r "$briefile" ]; } || refuse contract "cannot read the brief file $briefile" 65
  # brief.sh reads <repo>/docs/orchestration/briefs/<ROW>.md: give it a scratch repo that holds the file there (read only; removed after)
  bd="$(mktemp -d)" || refuse contract "cannot make a scratch folder for the brief" 65
  mkdir -p "$bd/docs/orchestration/briefs" && cp -- "$briefile" "$bd/docs/orchestration/briefs/$row.md" && git init -q "$bd" >/dev/null 2>&1 \
    || { rm -rf "$bd"; refuse contract "cannot stage the brief file $briefile" 65; }
  cout="$(cd "$bd" && BRIEF_NO_FETCH=1 bash "$brief" --check "$row" 2>&1)"; crc=$?
  rm -rf "$bd"
else
  cout="$(BRIEF_NO_FETCH=1 bash "$brief" --check "$row" 2>&1)"; crc=$?
fi
[ "$crc" -eq 0 ] || refuse contract "$(printf '%s' "$cout" | tr '\n' ' ')" 65

# ── 4. a verdict at this sha ──────────────────────────────────────────────────
vout="$(bash "$brief" --verdict "$row" "$sha" 2>&1)"; vrc=$?
case "$vrc" in
  0) echo "read-handoff: ALREADY READ $row $s10: $vout"; exit 3 ;;
  1) ;;
  *) refuse verdict "brief.sh --verdict exited $vrc: $(printf '%s' "$vout" | tr '\n' ' ')" 65 ;;
esac
echo "read-handoff: OK $row $s10 branch $branch at origin · gate: $gnote · contract clean · no verdict yet"
exit 0
