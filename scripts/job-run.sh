#!/usr/bin/env bash
# job-run.sh (orcastration-kit): run ONE long proof, sim or probe that is not a gate, under one host-wide runner.
#   bash scripts/job-run.sh [--row ID] [--timeout S] [--cap N] [--stop-file F] [--results F] [--] <command> [args...]
#   bash scripts/job-run.sh --pause|--resume|--stop [--row ID]     (the jobs on this host; --pause prints limit and used time)
#   bash scripts/job-run.sh --status
# Use it for any proof, sim or probe that runs longer than a minute. A printed CPU reading before a start guards nothing: the
# runner reads the load, the memory floor and the hold files at the start, under one lock, and QUEUES (never fails) until the job fits.
# What it does:
#   1. ADMISSION. A job takes a slot of its own pool (`job_slots:` in the team block, JOB_SLOTS, default 2; the gate slots are
#      never used). It starts only when (a) it is the oldest WAITING job of its row AND its row goes first: among the rows' oldest
#      waiting jobs the row with the FEWEST jobs running goes first; a tie goes to the row whose last START is oldest (a row that
#      never started one counts as oldest), then to arrival, so rows share the slots even at one slot. A RUNNING
#      job never blocks the next job of its row (two jobs of one row with two free slots run side by side), and a waiter that is
#      itself stopped (Ctrl-Z) is skipped until it is continued. (b) the hold list is empty, (c) a slot is
#      free, (d) the load is under the max (the throttle's rule, scripts/lib-load-check.sh: load minus the tasks stuck in D state),
#      (e) a job beyond the first one running has MemAvailable above the floor, (f) the admit command, if any, exits 0.
#   2. HOLD. Read before EACH start and on every wait poll: runtime/hold (the kit's own file), plus the paths in KIT_JOB_HOLD_FILES
#      or the team key `job_hold_files:` (colon separated; a path may hold spaces). Any one present = queue and say which.
#   3. ADMIT COMMAND (the project's own rule, e.g. a memory floor the kit cannot read): KIT_JOB_ADMIT_CMD or the team key
#      `job_admit_cmd:`; run with bash -c; non-zero = queue. A command that cannot run (exit 126 or 127) or takes over 15 s (124)
#      admits with one note (fail open, as the throttle).
#   4. TIME LIMIT = RUNNING time. --timeout S (default JOB_TIMEOUT or 3600) counts only the seconds in which the job's group is
#      NOT stopped: a watchdog samples every JOB_TICK (1 s) and adds the elapsed time only while some member of the group runs. A
#      group frozen by a hold (--pause) or by hand (SIGSTOP) is never killed for the time it spent frozen; a job that RUNS but hangs
#      dies at its limit (exit 124): SIGCONT if stopped, SIGTERM to the whole group, JOB_KILL_GRACE (3 s), SIGKILL. `timeout` is not
#      used: its clock keeps running while the group is stopped (lessons a6e828, BL17c, BL25). A zombie or dead member is not a
#      live member (a stopped parent cannot reap its child). LIMITS: if the RUNNER itself is stopped, nothing counts and nothing
#      ends; a job that STOPS ITSELF (or is stopped by hand) is never ended, by design: its clock pauses and --status says
#      "stopped, not by a pause".
#   5. STOP FILE. <runtime>/jobs/run/<id>/stop (what --stop touches) or --stop-file F: the job ends cleanly (exit 130).
#   6. PROCESS CAP. Every job runs through scripts/capped-run.sh (own group, per-GROUP task cap, --cap N, default 200; exit 125).
#   7. PROGRESS AND RESULTS. The job sees JOB_PROGRESS_FILE (write `rows=N total=M` there) and JOB_RESULTS_FILE (append result
#      lines there; --results F names it; the default is on THIS machine under <runtime>/jobs/results/). After JOB_PROGRESS_AFTER
#      (20 s) the runner prints the rows, the total and the rate, then every JOB_PROGRESS_EVERY (60 s).
# Exit: the job's own; 124 the limit; 125 the cap; 130 the stop file or a TERM/INT/HUP to the runner; 2 usage.
# Known limits (read before trusting a number):
#   - the admit command runs INSIDE the global lock, for up to 15 s: a slow command delays every other start;
#   - a --pause in the moment before a job's group-id file exists misses that job (the file appears within a poll of the start);
#   - the clock adds at most 3 ticks per sample, so a runner that is itself starved (heavy load) UNDER-counts running time: a limit
#     can run late, never early.
# A dead runner's ticket and entry are dropped by the next start (the entry's leftover group is NOT killed: its pid cannot be
# trusted after a crash; the drop line names the group id).
# Env: JOB_SLOTS JOB_POLL (5 s) JOB_TICK (1) JOB_KILL_GRACE (3) JOB_PROGRESS_AFTER JOB_PROGRESS_EVERY KIT_RUNTIME_DIR; the load seams of
# lib-load-check.sh. Needs flock (util-linux), setsid, pgrep.
set -u
unset CDPATH
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-kit-home.sh
. "$HERE/lib-kit-home.sh"
# shellcheck source=lib-load-check.sh
. "$HERE/lib-load-check.sh"
# shellcheck source=lib-mono-clock.sh
. "$HERE/lib-mono-clock.sh"

row="${JOB_ROW:-}"; tmo="${JOB_TIMEOUT:-3600}"; cap=""; stopf=""; resf=""; mode=run
usage() { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --row) row="${2:-}"; shift 2 || exit 2 ;;
    --timeout) tmo="${2:-}"; shift 2 || exit 2 ;;
    --cap) cap="${2:-}"; shift 2 || exit 2 ;;
    --stop-file) stopf="${2:-}"; shift 2 || exit 2 ;;
    --results) resf="${2:-}"; shift 2 || exit 2 ;;
    --progress-file) shift 2 || exit 2 ;;   # accepted; the job always gets one under its run entry
    --pause) mode=pause; shift ;;
    --resume) mode=resume; shift ;;
    --stop) mode=stop; shift ;;
    --status) mode=status; shift ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[[ "$tmo" =~ ^[0-9]{1,6}$ ]] && [ "$tmo" -ge 1 ] || { echo "job-run: --timeout wants whole seconds (>= 1)" >&2; exit 2; }
[ -z "$cap" ] || { [[ "$cap" =~ ^[0-9]{1,6}$ ]] && [ "$cap" -ge 1 ]; } || { echo "job-run: --cap wants a whole number of tasks (>= 1)" >&2; exit 2; }
if [ "$mode" = run ] && [ $# -lt 1 ]; then echo "usage: bash scripts/job-run.sh [--row ID] [--timeout S] [--cap N] [--] <command> [args...]" >&2; exit 2; fi
for c in flock setsid pgrep; do command -v "$c" >/dev/null 2>&1 || { echo "job-run: $c is missing; refusing to run" >&2; exit 2; }; done

if [ -n "${KIT_RUNTIME_DIR:-}" ]; then RT="$KIT_RUNTIME_DIR"; else RT="$(kit_home)" || exit 1; RT="$RT/runtime"; fi
J="$RT/jobs"; QD="$J/queue"; RD="$J/run"
mkdir -p "$QD" "$RD" "$J/results" || exit 1

# ── helpers ──
proc_start() {  # the process's start time in clock ticks (field 22), empty when it is gone
  local s; s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 0
  s="${s##*) }"; set -- $s; echo "${20:-}"
}
alive() { local st; [ -n "$1" ] && kill -0 "$1" 2>/dev/null || return 1; st="$(proc_start "$1")"; [ -z "${2:-}" ] || [ "$st" = "$2" ]; }
group_state() {  # running | stopped | gone  (stopped = every LIVE member is in state T; a zombie or dead member is not live:
                 # a stopped parent cannot reap a child that exited just before the pause, and that "Z" must not read as running)
  local p n=0 t=0 st
  for p in $(pgrep -g "$1" 2>/dev/null); do
    st="$(cat "/proc/$p/stat" 2>/dev/null)" || continue; st="${st##*) }"
    case "${st:0:1}" in Z|X|x) continue ;; esac
    n=$((n+1))
    case "${st:0:1}" in T|t) t=$((t+1)) ;; esac
  done
  if [ "$n" -eq 0 ]; then echo gone; elif [ "$t" -eq "$n" ]; then echo stopped; else echo running; fi
}
fval() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n1; }

# ── hold-line modes: act on this host's jobs, optionally of one row ──
for_runs() {  # for_runs <fn>: call fn <dir> for each run entry (of --row when given) whose runner is alive
  local d
  for d in "$RD"/*/; do
    d="${d%/}"; [ -f "$d/meta" ] || continue
    [ -z "$row" ] || [ "$(fval "$d/meta" row)" = "$row" ] || continue
    alive "$(fval "$d/meta" pid)" "$(fval "$d/meta" start)" || continue
    "$1" "$d"
  done
}
do_pause()  { local g; g="$(cat "$1/pgid" 2>/dev/null)"; [ -n "$g" ] || return 0; kill -STOP -- "-$g" 2>/dev/null; : > "$1/paused"
              printf 'paused %s row=%s limit=%ss used=%ss\n' "$(basename "$1")" "$(fval "$1/meta" row)" "$(fval "$1/meta" limit)" "$(cut -d. -f1 "$1/used" 2>/dev/null || echo 0)"; n=$((n+1)); }
do_resume() { local g; g="$(cat "$1/pgid" 2>/dev/null)"; [ -n "$g" ] || return 0; kill -CONT -- "-$g" 2>/dev/null; rm -f "$1/paused"; echo "resumed $(basename "$1") row=$(fval "$1/meta" row)"; n=$((n+1)); }
do_stop()   { : > "$1/stop"; echo "stop asked $(basename "$1") row=$(fval "$1/meta" row)"; n=$((n+1)); }
do_status() { local g st=""; g="$(cat "$1/pgid" 2>/dev/null)"; [ -z "$g" ] || st="$(group_state "$g")"
              [ "$st" != stopped ] || [ -e "$1/paused" ] || st="stopped, not by a pause"
              printf 'running %s row=%s %s used=%ss limit=%ss cmd=%s\n' "$(basename "$1")" "$(fval "$1/meta" row)" "${st:-starting}" "$(cut -d. -f1 "$1/used" 2>/dev/null || echo 0)" "$(fval "$1/meta" limit)" "$(fval "$1/meta" cmd)"; }
n=0
case "$mode" in
  pause)  for_runs do_pause;  echo "job-run: paused $n job(s)"; exit 0 ;;
  resume) for_runs do_resume; echo "job-run: resumed $n job(s)"; exit 0 ;;
  stop)   for_runs do_stop;   echo "job-run: stop asked of $n job(s)"; exit 0 ;;
  status)
    for_runs do_status
    for t in "$QD"/*; do [ -f "$t" ] || continue; echo "waiting $(basename "$t") row=$(sed -n 1p "$t")"; done
    exit 0 ;;
esac

# ── config: env > team block > default (the team block is read from the MAIN checkout, so a worktree sees the same) ──
main_wt="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
conf="${main_wt:-.}/docs/orchestration/ORCHESTRATION.md"
team_key() { sed -n "s/^[[:space:]]*$1:[[:space:]]*\\(.*[^[:space:]]\\)[[:space:]]*\$/\\1/p" "$conf" 2>/dev/null | head -n1; }
slots="${JOB_SLOTS:-$(team_key job_slots)}"; case "$slots" in ''|*[!0-9]*|0) slots=2 ;; esac
holds="${KIT_JOB_HOLD_FILES:-$(team_key job_hold_files)}"
admit_cmd="${KIT_JOB_ADMIT_CMD:-$(team_key job_admit_cmd)}"
poll="${JOB_POLL:-5}"; tick="${JOB_TICK:-1}"; grace="${JOB_KILL_GRACE:-3}"
p_after="${JOB_PROGRESS_AFTER:-20}"; p_every="${JOB_PROGRESS_EVERY:-60}"
[ -n "$row" ] || row="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)")"
[[ "$row" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "job-run: --row wants letters, digits, dot, dash, underscore" >&2; exit 2; }

# ── ticket and admission ──
me="$$"; me_start="$(proc_start "$$")"; id=""; ticket=""; rundir=""; crpid=""; pgid=""
cleanup() { [ -z "$ticket" ] || rm -f "$ticket"; [ -z "$rundir" ] || rm -rf "$rundir"; }
trap cleanup EXIT
take_ticket() {  # numbered under the lock, so two starts never share a number
  (
    flock 9
    seq="$(cat "$J/seq" 2>/dev/null)"; case "$seq" in ''|*[!0-9]*) seq=0 ;; esac; seq=$((seq+1)); echo "$seq" > "$J/seq"
    id="$(printf '%09d-%s' "$seq" "$me")"
    printf '%s\n%s\n%s\n' "$row" "$me" "$me_start" > "$QD/$id"
    echo "$id"
  ) 9>>"$J/lock"
}
hold_present() {  # prints the first hold file present
  local f; [ -e "$RT/hold" ] && { echo "$RT/hold"; return 0; }
  local IFS=:; for f in $holds; do [ -n "$f" ] && [ -e "$f" ] && { echo "$f"; return 0; }; done
  return 1
}
try_admit() {  # prints "ok" (and has made the run entry) or "wait <reason>"; all under the lock
  (
    flock 9
    local t tp ts d running=0 h runrows="" heads="" seen=" " r name c best="" bestc=999999 bestls=999999999 ls mine_head="" pst
    for t in "$QD"/*; do   # drop a dead waiter's ticket
      [ -f "$t" ] || continue; tp="$(sed -n 2p "$t")"; ts="$(sed -n 3p "$t")"
      alive "$tp" "$ts" || rm -f "$t"
    done
    for d in "$RD"/*/; do  # drop a dead runner's entry (its group is left alone: a recycled pid is not to be trusted)
      d="${d%/}"; [ -f "$d/meta" ] || continue
      if alive "$(fval "$d/meta" pid)" "$(fval "$d/meta" start)"; then running=$((running+1)); runrows="$runrows$(fval "$d/meta" row)
"
      else echo "job-run: dropped the entry of a dead runner ($(basename "$d")); a leftover group $(cat "$d/pgid" 2>/dev/null) may still run" >&2; rm -rf "$d"; fi
    done
    # The line: a waiter that is itself stopped (Ctrl-Z) cannot take a slot, so it is skipped, never blocks; continued, it is back.
    # Each row's HEAD is its oldest waiting ticket. Among the heads, the row with the fewest jobs running goes first; a tie goes to the
    # row whose last START is oldest, then to arrival: rows share the slots, and two jobs of one row still run together once the
    # other rows have had their turn.
    for t in "$QD"/*; do
      [ -f "$t" ] || continue; name="$(basename "$t")"; r="$(sed -n 1p "$t")"
      if [ "$name" != "$id" ]; then pst="$(cat "/proc/$(sed -n 2p "$t")/stat" 2>/dev/null)"; pst="${pst##*) }"; case "${pst:0:1}" in T|t) continue ;; esac; fi
      case "$seen" in *" $r "*) continue ;; esac
      seen="$seen$r "; heads="$heads$name $r
"
      [ "$r" = "$row" ] && mine_head="$name"
    done
    [ "$mine_head" = "$id" ] || { echo "wait an older job of row $row is waiting"; exit 0; }
    while read -r name r; do
      [ -n "$name" ] || continue
      c="$(printf '%s' "$runrows" | grep -cxF -- "$r")"
      # fewest running first; on a tie the row whose last START is oldest (never started = 0); then arrival (the heads are in order).
      # Arrival alone would be FIFO again at one slot: the busy row has 0 running at every decision, so every head ties.
      ls="$(cat "$J/rowstart/$r" 2>/dev/null)"; case "$ls" in ''|*[!0-9]*) ls=0 ;; esac
      if [ "$c" -lt "$bestc" ] || { [ "$c" -eq "$bestc" ] && [ "$ls" -lt "$bestls" ]; }; then bestc="$c"; bestls="$ls"; best="$name"; fi
    done <<<"$heads"
    [ "$best" = "$id" ] || { echo "wait another row goes first (rows share the slots)"; exit 0; }
    if h="$(hold_present)"; then echo "wait hold on: $h"; exit 0; fi
    [ "$running" -lt "$slots" ] || { echo "wait all $slots job slot(s) busy"; exit 0; }
    lc_load_ok || { echo "wait load over the max ($(lc_max_load))"; exit 0; }
    if [ "$running" -ge 1 ] && ! lc_mem_ok; then echo "wait $(lc_mem_avail_mb) MB available is under $(lc_min_free_mb) MB; one job at a time"; exit 0; fi
    if [ -n "$admit_cmd" ]; then
      timeout 15 bash -c "$admit_cmd" >/dev/null 2>&1 9>&-; rc=$?
      case $rc in
        0) ;;
        124|126|127) echo "job-run: the admit command could not run (exit $rc); admitting without it" >&2 ;;
        *) echo "wait the admit command says wait"; exit 0 ;;
      esac
    fi
    mkdir -p "$RD/$id" || exit 1
    printf 'row=%s\npid=%s\nstart=%s\nlimit=%s\ncmd=%s\n' "$row" "$me" "$me_start" "$tmo" "$*" > "$RD/$id/meta"
    rm -f "$QD/$id"
    # the start counter and this row's last start, under the same lock as the decision
    c="$(cat "$J/startseq" 2>/dev/null)"; case "$c" in ''|*[!0-9]*) c=0 ;; esac; c=$((c+1))
    echo "$c" > "$J/startseq"; mkdir -p "$J/rowstart"; echo "$c" > "$J/rowstart/$row"
    echo ok
  ) 9>>"$J/lock"
}

id="$(take_ticket)" || exit 1
ticket="$QD/$id"
trap 'echo "job-run: $id stopped while waiting" >&2; exit 130' INT TERM HUP
last=""
while :; do
  r="$(try_admit "$@")" || { echo "job-run: cannot take the lock" >&2; exit 1; }
  [ "$r" = ok ] && break
  [ "$r" = "$last" ] || { echo "job-run: $id queued: ${r#wait }" >&2; last="$r"; }
  sleep "$poll"
done
ticket=""; rundir="$RD/$id"
[ -n "$resf" ] || resf="$J/results/$id.log"
progf="$rundir/progress"; : > "$progf"
[ "${#last}" -eq 0 ] || echo "job-run: $id started" >&2

# ── run: the job goes through capped-run.sh (own group, task cap); the clock below is ours, never capped-run's ──
term_job() {  # CONT (a stopped group cannot act on TERM), TERM, a grace, KILL; the capped-run wrapper then sweeps
  local i=0 g; g="$(cat "$rundir/pgid" 2>/dev/null)"
  if [ -n "$g" ]; then
    kill -CONT -- "-$g" 2>/dev/null; kill -TERM -- "-$g" 2>/dev/null
    while [ "$i" -lt $(( ${grace%.*} * 10 + 1 )) ] && [ "$(group_state "$g")" != gone ]; do sleep 0.1; i=$((i+1)); done
    kill -KILL -- "-$g" 2>/dev/null
  fi
  [ -z "$crpid" ] || kill -TERM "$crpid" 2>/dev/null
}
trap 'term_job; wait "$crpid" 2>/dev/null; exit 130' INT TERM HUP
capargs=(--timeout 999999); [ -z "$cap" ] || capargs+=(--cap "$cap")
JOB_RESULTS_FILE="$resf" JOB_PROGRESS_FILE="$progf" KIT_CAPPED_PGID_FILE="$rundir/pgid" \
  bash "$HERE/capped-run.sh" "${capargs[@]}" -- "$@" &
crpid=$!
used=0; last_t="$(mono_now)"; why=""; next_p="$p_after"
while kill -0 "$crpid" 2>/dev/null; do
  sleep "$tick"
  now="$(mono_now)"
  dt="$(awk -v a="$last_t" -v b="$now" -v t="$tick" 'BEGIN { d = b - a; if (d < 0) d = 0; if (d > 3 * t) d = 3 * t; printf "%.2f", d }')"
  last_t="$now"
  pgid="$(cat "$rundir/pgid" 2>/dev/null)"
  st=running; [ -z "$pgid" ] || st="$(group_state "$pgid")"
  # the clock pauses with the group: a second is added only while the group is not stopped
  [ "$st" = stopped ] || used="$(awk -v u="$used" -v d="$dt" 'BEGIN { printf "%.2f", u + d }')"
  echo "$used" > "$rundir/used"
  if [ -e "$rundir/stop" ] || { [ -n "$stopf" ] && [ -e "$stopf" ]; }; then why=130; echo "job-run: $id ended by the stop file" >&2; term_job; break; fi
  if awk -v u="$used" -v l="$tmo" 'BEGIN { exit !(u >= l) }'; then
    why=124; echo "job-run: $id passed its ${tmo}s running-time limit: ended the whole group" >&2; term_job; break
  fi
  if awk -v u="$used" -v n="$next_p" 'BEGIN { exit !(u >= n) }'; then
    next_p="$(awk -v n="$next_p" -v e="$p_every" 'BEGIN { print n + e }')"
    rows="$(sed -n 's/.*rows=\([0-9][0-9]*\).*/\1/p' "$progf" | tail -n1)"; total="$(sed -n 's/.*total=\([0-9][0-9]*\).*/\1/p' "$progf" | tail -n1)"
    if [ -n "$rows" ]; then
      echo "job-run: $id rows $rows${total:+ of $total} ($(awk -v r="$rows" -v u="$used" 'BEGIN { printf "%.1f", (u > 0 ? r / u : 0) }')/s over ${used}s of running time)" >&2
    fi
  fi
done
wait "$crpid" 2>/dev/null; own=$?
rc="${why:-$own}"
[ ! -s "$resf" ] || echo "job-run: $id results: $resf" >&2
exit "$rc"
