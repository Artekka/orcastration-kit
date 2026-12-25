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
#   and one per check that did not run:  NOT RUN <check> (<why>)   (a failed install, a stop, the time budget). A check that did not
#   run counts against the verdict like a red. A red that was also red in the runs before gets " · REPEAT (red N runs in a row)".
# Order: the checks RED in the newest earlier report run first, then the ones it did NOT RUN, then the rest, each group in config
#   order (a "note: order: ..." line says so). A slow suite that a stop or budget cut short is judged first the next night.
# Stopped: TERM, INT or HUP (or NIGHTLY_BUDGET_S running out) stops the running check, and the report is still written: verdict
#   STOPPED, the reds so far, a NOT RUN line for the rest. A run that died with no report (a SIGKILL, a reboot, a power cut) is found
#   by the next run, which first writes a DIED report for it (verdict DIED, what never finished as NOT RUN) and names it in a note.
# Report names: <date>-<sha10>.txt; a second run on the same day and sha is <date>-<sha10>-r2.txt (and so on), so history is kept.
# Config (read from the tree, so it tests what main holds): the seat_merge: block of docs/orchestration/ORCHESTRATION.md:
#   install_cmd:   run once first (a failed install is a RED install line; no check runs)
#   check:         name | globs | command   (globs are ignored here: the nightly runs every check; a name may end in " [slow]")
# Env: SEAT_MERGE_CHECKS / SEAT_MERGE_INSTALL_CMD (same meaning as in seat-merge.sh), NIGHTLY_BRANCH (default main),
#   NIGHTLY_CHECK_TIMEOUT_S (per check, default 7200), NIGHTLY_BUDGET_S (the whole run; default 0 = none), KIT_NIGHTLY_DIR.
# Exit: 0 no red · 1 at least one red or check not run (fix rows) · 2 harness fault (not a repo, no checks configured, fetch failed,
#   dirty tree, run already going) or a STOPPED run (a signal or the time budget; its report is written).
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
# The tree follows the project's work folder when the project turned the layout on (team key `work_layout: enforced`, default off):
# <work root>/trees/nightly. The lock, the reports and latest.txt stay in the state home above: it is shared by every project on the
# machine and never moves. A project copy with no lib-work.sh beside this script (kit-init copies it with the work folder adoption)
# keeps today's tree, whatever the key says (the 0.16 lesson in lib-kit-home.sh).
if [ -r "$HERE/lib-work.sh" ]; then
  . "$HERE/lib-work.sh"
  if work_layout_key_in "$main/docs/orchestration/ORCHESTRATION.md"; then
    tree="$(cd "$main" && work_path tree nightly)" || die "work_layout is enforced but the nightly tree path cannot be made (see the line above)"
  fi
fi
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
  # A tree folder deleted by hand is still listed by git, and `worktree add` refuses a listed path: drop such stale entries first.
  git -C "$main" worktree prune 2>/dev/null
  git -C "$main" worktree add -q --detach "$tree" "origin/$branch" || fault "cannot make the nightly tree $tree"
else
  [ -z "$(git -C "$tree" status --porcelain --untracked-files=no)" ] || fault "the nightly tree $tree is not clean (tracked edits); look at them, or remove it with: git -C '$main' worktree remove --force '$tree'"
  git -C "$tree" clean -fdq   # untracked leftovers of last night's install: the tree is the nightly's own
  git -C "$tree" checkout -q --detach "origin/$branch" || fault "cannot move the nightly tree to origin/$branch"
fi
sha=$(git -C "$tree" rev-parse HEAD); sha10=$(git -C "$tree" rev-parse --short=10 HEAD)
day=$(date +%Y-%m-%d); started=$(date '+%Y-%m-%d %H:%M:%S'); t_start=$(date +%s)
notes=()

# ---- a run that died with no report: its run-state file is still here (the lock above proves that run is gone). Write its DIED
# report from what it left (the check order it planned, the checks that finished) before anything else, so no night goes unseen.
state="$dir/run-state"
if [ -f "$state" ]; then
  d_name=$(sed -n 's/^name=//p' "$state" | head -n1); d_started=$(sed -n 's/^started=//p' "$state" | head -n1)
  d_head=$(sed -n 's/^head=//p' "$state" | head -n1)
  if [[ "$d_name" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9a-f]{10}(-r[0-9]+)?$ ]] && [ ! -e "$reports/$d_name.txt" ]; then
    d_evid="$reports/$d_name"; d_reds=(); d_not=(); d_total=0
    while IFS= read -r l; do
      [ -n "$l" ] || continue; d_total=$((d_total + 1))
      rcl=$(awk -F'\t' -v n="$l" '$1 == n { r = $2 } END { print r }' "$d_evid/.done" 2>/dev/null)
      if [ -z "$rcl" ]; then d_not+=("NOT RUN $l (the run died)")
      elif [ "$rcl" != 0 ]; then d_reds+=("RED $l (exit $rcl): see $d_evid")
      fi
    done < "$d_evid/.order" 2>/dev/null
    {
      echo "${d_head:-nightly full run · $branch @ ${d_name:11:10} · started ${d_started:-?}} · ended with no report"
      echo "project: $main"
      echo "verdict: DIED (the run started ${d_started:-?} ended with no report: a kill, a reboot or a power cut; found $started): ${#d_reds[@]} red, ${#d_not[@]} not run of $d_total checks"
      [ "${#d_reds[@]}" -eq 0 ] || printf '%s\n' "${d_reds[@]}"
      [ "${#d_not[@]}" -eq 0 ] || printf '%s\n' "${d_not[@]}"
      echo "evidence: $d_evid"
    } >"$reports/$d_name.txt" && notes+=("a DIED report was written for $d_name (it had no report)")
    cp -f -- "$reports/$d_name.txt" "$dir/latest.txt" 2>/dev/null
  fi
  rm -f -- "$state"
fi

# ---- the newest earlier reports (newest first): the run order and the REPEAT marks read them
prev_reports=()
while IFS= read -r f; do [ -n "$f" ] && prev_reports+=("$f"); done < <(ls -t -- "$reports"/*.txt 2>/dev/null)

name="$day-$sha10"; n=1
while [ -e "$reports/$name.txt" ] || [ -e "$reports/$name" ]; do n=$((n + 1)); name="$day-$sha10-r$n"; done
evid="$reports/$name"; report="$reports/$name.txt"
mkdir -p "$evid" || fault "cannot make $evid"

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
budget_s="${NIGHTLY_BUDGET_S:-0}"; [[ "$budget_s" =~ ^[0-9]{1,7}$ ]] || budget_s=0
have_timeout=0; command -v timeout >/dev/null 2>&1 && have_timeout=1

# finish: writes the report (also on a stop) and exits. Called once: at the end, or by the stop handler.
finish() {
  local ended verdict rc nr nn
  # a check the stop cut short, and every check after it, did not run
  if [ -n "$STOPPED" ] && [ "${1:-}" != done ]; then
    local l
    while IFS= read -r l; do
      [ -n "$l" ] || continue
      awk -F'\t' -v n="$l" '$1 == n { f = 1 } END { exit !f }' "$evid/.done" 2>/dev/null && continue
      printf '%s\n' ${nots[@]+"${nots[@]}"} | grep -qF -- "NOT RUN $l (" && continue
      nots+=("NOT RUN $l (stopped)")
    done < "$evid/.order"
  fi
  ended=$(date '+%Y-%m-%d %H:%M:%S'); nr=${#reds[@]}; nn=${#nots[@]}
  if [ -n "$STOPPED" ]; then verdict="STOPPED ($STOPPED): $nr red, $nn not run of $total checks"; rc=2
  elif [ "$nr" -eq 0 ] && [ "$nn" -eq 0 ]; then verdict="GREEN ($total checks)"; rc=0
  elif [ "$nn" -eq 0 ]; then verdict="RED ($nr of $total checks red)"; rc=1
  else verdict="RED ($nr of $total checks red, $nn not run)"; rc=1; fi
  {
    echo "nightly full run · $branch @ $sha10 · started $started · ended $ended"
    echo "project: $main"
    echo "verdict: $verdict"
    [ "$nr" -eq 0 ] || printf '%s\n' "${reds[@]}"
    [ "$nn" -eq 0 ] || printf '%s\n' "${nots[@]}"
    [ "${#notes[@]}" -eq 0 ] || printf 'note: %s\n' "${notes[@]}"
    echo "evidence: $evid"
  } >"$report"
  cp -f -- "$report" "$dir/latest.txt"
  rm -f -- "$state"
  echo "nightly-main: $verdict; report: $report"
  exit "$rc"
}

reds=(); nots=(); total=0; job=""; STOPPED=""; current=""
# ---- the check list: parsed once, then ordered by the newest earlier report
names=(); cmds=()
while IFS= read -r line; do
  [ -n "$line" ] || continue
  cname=$(sed -E 's/^[[:space:]]*([^|]*[^|[:space:]])?[[:space:]]*\|.*/\1/' <<<"$line")
  ccmd=$(sed -E 's/^[^|]*\|[^|]*\|[[:space:]]*//;s/[[:space:]]*$//' <<<"$line")
  cname="${cname% \[slow\]}"
  if [ -z "$cname" ] || [ -z "$ccmd" ]; then reds+=("RED (malformed check line) (exit 2): '$line' must be: name | globs | command"); total=$((total+1)); continue; fi
  names+=("$cname"); cmds+=("$ccmd")
done <<<"$CHECKS"
# report_names <file> <RED|NOT RUN>: the check names of that kind in a report, one per line (never install)
report_names() {
  if [ "$2" = RED ]; then sed -nE 's/^RED (.*) \(exit [0-9]+\):.*/\1/p' "$1" 2>/dev/null
  else sed -nE 's/^NOT RUN (.*) \([^()]*\)$/\1/p' "$1" 2>/dev/null; fi
}
in_list() { local x="$1"; shift; printf '%s\n' "$@" | grep -qxF -- "$x"; }
order=()
if [ "${#prev_reports[@]}" -gt 0 ] && [ "${#names[@]}" -gt 0 ]; then
  pr="${prev_reports[0]}"; prev_red=(); prev_not=(); g1=(); g2=(); g3=()
  while IFS= read -r x; do [ -n "$x" ] && prev_red+=("$x"); done < <(report_names "$pr" RED)
  while IFS= read -r x; do [ -n "$x" ] && prev_not+=("$x"); done < <(report_names "$pr" NOT)
  for i in "${!names[@]}"; do
    if [ "${#prev_red[@]}" -gt 0 ] && in_list "${names[$i]}" "${prev_red[@]}"; then g1+=("$i")
    elif [ "${#prev_not[@]}" -gt 0 ] && in_list "${names[$i]}" "${prev_not[@]}"; then g2+=("$i")
    else g3+=("$i"); fi
  done
  order=(${g1[@]+"${g1[@]}"} ${g2[@]+"${g2[@]}"} ${g3[@]+"${g3[@]}"})
  [ "${#g1[@]}" -eq 0 ] || notes+=("order: ${#g1[@]} check(s) red in the last report went first (${pr##*/})")
  [ "${#g2[@]}" -eq 0 ] || notes+=("order: ${#g2[@]} check(s) the last report did not run went next (${pr##*/})")
else
  for i in "${!names[@]}"; do order+=("$i"); done
fi

# ---- the run-state file: present while this run lives; a later run that finds it writes this run's DIED report
{ echo "name=$name"; echo "started=$started"; echo "head=nightly full run · $branch @ $sha10 · started $started"; } >"$state" 2>/dev/null
{ [ -z "$INSTALL_CMD" ] || echo install; for i in ${order[@]+"${order[@]}"}; do echo "${names[$i]}"; done; } >"$evid/.order"
: >"$evid/.done"

# ---- stopping: every process under the running check, read from ONE ps listing (by parent pid, never a name pattern); the list is
# read up to 3 times, so a child forked between a read and the TERM is stopped too. KILL after a short grace.
tree_pids() {
  local root=$1 all; all=$(ps -eo pid=,ppid= 2>/dev/null) || return 0
  awk -v r="$root" '{ kids[$2] = kids[$2] " " $1 } END { q[1] = r; h = 1; t = 1; while (h <= t) { p = q[h++]; print p; n = split(kids[p], a, " "); for (i = 1; i <= n; i++) q[++t] = a[i] } }' <<<"$all"
}
stop_job() {
  [ -n "$job" ] || return 0
  local pass p pids
  for pass in 1 2 3; do
    pids=$(tree_pids "$job"); [ -n "$pids" ] || break
    for p in $pids; do kill -STOP "$p" 2>/dev/null; done
    for p in $pids; do kill -TERM "$p" 2>/dev/null; kill -CONT "$p" 2>/dev/null; done
  done
  for p in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$job" 2>/dev/null || break; sleep 0.5; done
  for p in $(tree_pids "$job"); do kill -KILL "$p" 2>/dev/null; done
  wait "$job" 2>/dev/null; job=""
}
on_stop() {  # $1 = the signal name. A second signal during the stop is ignored; the report is still written.
  trap '' TERM INT HUP
  STOPPED="$1 during '${current:-the setup}'"
  stop_job
  finish
}
trap 'on_stop TERM' TERM; trap 'on_stop INT' INT; trap 'on_stop HUP' HUP

# run_one <label> <command> [<cap seconds>]: runs in the tree as a background job (so a signal is handled at once), log in the
# evidence folder. The job never inherits the run lock (fd 9): a check process left behind by a killed run must not hold the lock and
# block the next night; a red adds one line to $reds. Returns 3 when the time budget cut it short (no verdict: it did not finish).
run_one() {
  local label="$1" cmd="$2" cap="${3:-$timeout_s}" safe log rc detail
  safe=$(printf %s "$label" | tr -c 'A-Za-z0-9._-' '_'); log="$evid/$safe.log"
  echo "nightly-main: running '$label'"
  current="$label"
  if [ "$have_timeout" = 1 ]; then
    ( cd "$tree" && SEAT_MERGE_CHECK="$label" NIGHTLY=1 exec timeout -k 10 "$cap" bash -c "$cmd" ) >"$log" 2>&1 </dev/null 9>&- &
  else
    ( cd "$tree" && SEAT_MERGE_CHECK="$label" NIGHTLY=1 exec bash -c "$cmd" ) >"$log" 2>&1 </dev/null 9>&- &
  fi
  job=$!; wait "$job"; rc=$?; job=""; current=""
  if [ "$rc" -eq 0 ]; then printf '%s\t0\n' "$label" >>"$evid/.done"; echo "nightly-main: '$label' green"; return 0; fi
  if { [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; } && [ "$cap" -lt "$timeout_s" ]; then return 3; fi
  printf '%s\t%s\n' "$label" "$rc" >>"$evid/.done"
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then detail="timed out after ${timeout_s}s"
  else
    detail=$(grep -E 'FAIL|✖|✗|Error|error|not ok' "$log" | tail -n1 | sed 's/^[[:space:]]*//')
    [ -n "$detail" ] || detail=$(grep -v '^[[:space:]]*$' "$log" | tail -n1 | sed 's/^[[:space:]]*//')
    [ -n "$detail" ] || detail="(no output; see $log)"
  fi
  reds+=("RED $label (exit $rc): ${detail:0:200}$(repeat_mark "$label")"); echo "nightly-main: '$label' RED (exit $rc)"
}
# repeat_mark <label>: " · REPEAT (red N runs in a row)" when the earlier reports, newest first, were red on it too
repeat_mark() {
  local c=1 f
  for f in ${prev_reports[@]+"${prev_reports[@]}"}; do
    report_names "$f" RED | grep -qxF -- "$1" || break
    c=$((c + 1))
  done
  [ "$c" -lt 2 ] || printf ' · REPEAT (red %s runs in a row)' "$c"
}
budget_left() {  # prints the seconds left in the budget (a large number when there is none)
  if [ "$budget_s" -eq 0 ]; then echo 999999999; return; fi
  echo $(( budget_s - ($(date +%s) - t_start) ))
}

install_failed=0
if [ -n "$INSTALL_CMD" ]; then
  total=1
  run_one install "$INSTALL_CMD"; [ "${#reds[@]}" -eq 0 ] || install_failed=1
fi
for k in "${!order[@]}"; do
  i=${order[$k]}; total=$((total+1))
  if [ "$install_failed" = 1 ]; then nots+=("NOT RUN ${names[$i]} (the install failed)"); continue; fi
  if [ -n "$STOPPED" ]; then nots+=("NOT RUN ${names[$i]} (the time budget ran out)"); continue; fi
  left=$(budget_left)
  if [ "$left" -le 0 ]; then
    STOPPED="the time budget of $budget_s s ran out before '${names[$i]}'"; nots+=("NOT RUN ${names[$i]} (the time budget ran out)"); continue
  fi
  cap=$timeout_s; [ "$left" -ge "$cap" ] || cap=$left
  run_one "${names[$i]}" "${cmds[$i]}" "$cap"
  if [ $? -eq 3 ]; then STOPPED="the time budget of $budget_s s ran out during '${names[$i]}'"; nots+=("NOT RUN ${names[$i]} (the time budget ran out)"); fi
done
finish
exit 0  # not reached: finish exits
