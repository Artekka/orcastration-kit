#!/usr/bin/env bash
# nightly-main.sh (orcastration-kit): the nightly full run. Runs EVERY check of the seat_merge: block (the [slow] ones the fast
# path skipped at merge time, and the fast ones too) on a fresh checkout of origin/main, keeps going past a red so every red shows
# in one run, and writes ONE report with one line per red. Run it by hand or from the cron entry nightly-schedule.sh installs.
#   bash scripts/nightly-main.sh [--repo DIR]
# Where things live (kit state, never inside your project, never /tmp): "$KIT_NIGHTLY_DIR" or ~/.orcastration-kit/nightly/<project>-<hash>/
#   tree/                  a private git worktree, detached at origin/main (made on the first run; tracked edits in it refuse the run,
#                          untracked leftovers are cleaned; your own checkout is never touched)
#   reports/<date>-<sha10>.txt   the report; reports/<date>-<sha10>/<check>.log  the evidence; latest.txt = the newest report
# Report: a header (sha, start and end times, the verdict), then ONE line per red:  RED <check> (exit N): <the first failing line>
# Config (read from the tree, so it tests what main holds): the seat_merge: block of docs/orchestration/ORCHESTRATION.md:
#   install_cmd:   run once first (a failed install is a RED install line; no check runs)
#   check:         name | globs | command   (globs are ignored here: the nightly runs every check; a name may end in " [slow]")
# Env: SEAT_MERGE_CHECKS / SEAT_MERGE_INSTALL_CMD (same meaning as in seat-merge.sh), NIGHTLY_BRANCH (default main),
#   NIGHTLY_CHECK_TIMEOUT_S (per check, default 7200), KIT_NIGHTLY_DIR.
# Exit: 0 no red · 1 at least one red (fix rows) · 2 harness fault (not a repo, no checks configured, fetch failed, dirty tree, run already going).
set -uo pipefail
unset CDPATH
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-kit-home.sh
. "$HERE/lib-kit-home.sh"
die() { echo "nightly-main: $*" >&2; exit 2; }
repo="."
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || die "usage: bash scripts/nightly-main.sh [--repo DIR]"; repo=$2; shift 2 ;;
    *) die "usage: bash scripts/nightly-main.sh [--repo DIR]" ;;
  esac
done
common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || die "$repo is not a git repository"
main=$(dirname "$common")
branch="${NIGHTLY_BRANCH:-main}"
if [ -n "${KIT_NIGHTLY_DIR:-}" ]; then ND="$KIT_NIGHTLY_DIR"; else KH=$(kit_home) || exit 2; ND="$KH/nightly"; fi
key="$(basename "$main")-$(printf %s "$main" | sha256sum | cut -c1-8)"
dir="$ND/$key"; tree="$dir/tree"; reports="$dir/reports"
mkdir -p "$reports" || die "cannot make $dir"
# From here on a harness fault (exit 2) also writes a FAULT report to latest.txt, so an old GREEN never stands in for a night that did not run.
fault() {
  { echo "nightly full run · $branch · FAULT · $(date '+%Y-%m-%d %H:%M:%S')"; echo "project: $main"; echo "verdict: FAULT: $*"; } >"$dir/latest.txt" 2>/dev/null
  die "$*"
}

# One run per project at a time (the kernel holds the flock; a lock file left by a dead run blocks nobody).
if command -v flock >/dev/null 2>&1; then
  exec 9>"$dir/lock" || fault "cannot open the lock file"
  flock -n 9 || fault "another nightly run for $main is going; nothing started"
fi

git -C "$main" fetch -q origin 2>/dev/null || { sleep 2; git -C "$main" fetch -q origin 2>/dev/null; } || fault "git fetch origin failed in $main"
git -C "$main" rev-parse -q --verify "origin/$branch" >/dev/null || fault "origin/$branch does not exist"
if [ ! -e "$tree/.git" ]; then
  git -C "$main" worktree add -q --detach "$tree" "origin/$branch" || fault "cannot make the nightly tree $tree"
else
  [ -z "$(git -C "$tree" status --porcelain --untracked-files=no)" ] || fault "the nightly tree $tree is not clean (tracked edits); look at them, or remove it with: git -C '$main' worktree remove --force '$tree'"
  git -C "$tree" clean -fdq   # untracked leftovers of last night's install: the tree is the nightly's own
  git -C "$tree" checkout -q --detach "origin/$branch" || fault "cannot move the nightly tree to origin/$branch"
fi
sha=$(git -C "$tree" rev-parse HEAD); sha10=$(git -C "$tree" rev-parse --short=10 HEAD)
day=$(date +%Y-%m-%d); started=$(date '+%Y-%m-%d %H:%M:%S')
name="$day-$sha10"; evid="$reports/$name"; report="$reports/$name.txt"
rm -rf "$evid"; mkdir -p "$evid" || fault "cannot make $evid"

# ---- config, read from the tree
conf="$tree/docs/orchestration/ORCHESTRATION.md"
conf_get() {
  [ -f "$conf" ] || return 0
  awk -v want="$1" '
    /^seat_merge:[[:space:]]*$/ { on=1; next }
    on && /^[[:space:]]+[a-z_]+:/ {
      line=$0; sub(/^[[:space:]]+/, "", line); k=line; sub(/:.*/, "", k)
      if (k == want) { v=line; sub(/^[a-z_]+:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); print v }
      next }
    on { on=0 }' "$conf"
}
CHECKS="${SEAT_MERGE_CHECKS:-$(conf_get check)}"
CHECKS=$(grep -v '^[[:space:]]*$' <<<"$CHECKS" || true)   # blank lines are no checks
INSTALL_CMD="${SEAT_MERGE_INSTALL_CMD:-$(conf_get install_cmd | tail -n1)}"
[ -n "$CHECKS" ] || fault "no check: line in the seat_merge: block of docs/orchestration/ORCHESTRATION.md on origin/$branch; add your full gate there and mark it [slow]"
timeout_s="${NIGHTLY_CHECK_TIMEOUT_S:-7200}"; [[ "$timeout_s" =~ ^[1-9][0-9]{0,6}$ ]] || timeout_s=7200
tmo=(); command -v timeout >/dev/null 2>&1 && tmo=(timeout -k 10 "$timeout_s")

reds=(); total=0
# run_one <label> <command>: runs in the tree, log in the evidence folder; a red adds one line to $reds.
run_one() {
  local label="$1" cmd="$2" safe log rc detail
  safe=$(printf %s "$label" | tr -c 'A-Za-z0-9._-' '_'); log="$evid/$safe.log"
  echo "nightly-main: running '$label'"
  ( cd "$tree" && SEAT_MERGE_CHECK="$label" NIGHTLY=1 "${tmo[@]}" bash -c "$cmd" ) >"$log" 2>&1 </dev/null; rc=$?
  if [ "$rc" -eq 0 ]; then echo "nightly-main: '$label' green"; return 0; fi
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then detail="timed out after ${timeout_s}s"
  else
    detail=$(grep -E 'FAIL|✖|✗|Error|error|not ok' "$log" | tail -n1 | sed 's/^[[:space:]]*//')
    [ -n "$detail" ] || detail=$(grep -v '^[[:space:]]*$' "$log" | tail -n1 | sed 's/^[[:space:]]*//')
    [ -n "$detail" ] || detail="(no output; see $log)"
  fi
  reds+=("RED $label (exit $rc): ${detail:0:200}"); echo "nightly-main: '$label' RED (exit $rc)"
}

install_failed=0
if [ -n "$INSTALL_CMD" ]; then
  total=1
  run_one install "$INSTALL_CMD"; [ "${#reds[@]}" -eq 0 ] || install_failed=1
fi
if [ "$install_failed" = 0 ]; then
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    cname=$(sed -E 's/^[[:space:]]*([^|]*[^|[:space:]])?[[:space:]]*\|.*/\1/' <<<"$line")
    ccmd=$(sed -E 's/^[^|]*\|[^|]*\|[[:space:]]*//;s/[[:space:]]*$//' <<<"$line")
    cname="${cname% \[slow\]}"
    if [ -z "$cname" ] || [ -z "$ccmd" ]; then reds+=("RED (malformed check line) (exit 2): '$line' must be: name | globs | command"); total=$((total+1)); continue; fi
    total=$((total+1)); run_one "$cname" "$ccmd"
  done <<<"$CHECKS"
fi

ended=$(date '+%Y-%m-%d %H:%M:%S')
if [ "${#reds[@]}" -eq 0 ]; then verdict="GREEN ($total checks)"; rc=0; else verdict="RED (${#reds[@]} of $total checks red)"; rc=1; fi
{
  echo "nightly full run · $branch @ $sha10 · started $started · ended $ended"
  echo "project: $main"
  echo "verdict: $verdict"
  [ "${#reds[@]}" -eq 0 ] || printf '%s\n' "${reds[@]}"
  echo "evidence: $evid"
} >"$report"
cp -f -- "$report" "$dir/latest.txt"
echo "nightly-main: $verdict; report: $report"
exit "$rc"
