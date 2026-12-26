#!/usr/bin/env bash
# run-all-suites.sh (orcastration-kit): every kit suite on the tree this script stands in, for the seat's merge.
#   bash scripts/run-all-suites.sh <logdir>
# One log a suite (<logdir>/<suite file>.log; the HUD suite is <logdir>/status-hud.log), one `<name> rc=<n> <secs>s` line a suite, the
# same lines in <logdir>/summary.txt, and a LAST line the caller can wait on:
#   ALL SUITES GREEN <n> of <n>              exit 0
#   SUITES RED <k> of <n>: <name>, <name>    exit 1   (a red suite, a suite whose log holds "command not found" though it exited 0, the HUD suite, or `leftover-processes`)
# Exit 2 = usage, or a selection that runs nothing (as tests/run.sh: a green empty run is never printed).
# What a full `bash tests/run.sh` covers, this covers: every tests/*.test.sh (each through `KIT_TEST_ONLY=<file> bash tests/run.sh`,
# so run.sh's own checks and its `env -u TMUX` stay in one place) and the status HUD's own suite, run the way run.sh runs it
# (`claude plugin test ../plugins/status-hud` from tests/, skipped with a SKIP line without the claude CLI or under KIT_TEST_ONLY).
# KIT_TEST_ONLY / KIT_TEST_SKIP work as in run.sh (file names, space separated).
# A suite that prints nothing for KIT_SUITE_QUIET_S seconds (default 300) gets `still running <name> <minutes> min` in the summary, again
# for every further quiet stretch, so a wait on the summary sees progress. No suite is ended by this script for being slow. Only a
# TERM, INT or HUP to this script ends the running suite (its whole process tree) and prints a RED last line.
# After the last suite the script lists every process a suite started and left alive, found by an environment marker
# (KIT_SUITE_RUN=<random>, exported to every suite): `leftover pid <pid> age <secs>s: <command line>`. Any such process makes the run RED.
# It never ends one: the caller decides. The marker is exact, so another session's process on the same host is never listed. The leftover
# check counts as one more entry in `<k> of <n>` when it finds a process. Limit: a process whose environment was emptied (`env -i`) carries
# no marker and is not listed.
# Knobs (tests): KIT_SUITE_QUIET_S, KIT_SUITE_TICK_S (poll, default 2), KIT_SUITE_MINUTE_S (seconds per "min", default 60).
set -u
unset CDPATH
usage() { echo "usage: bash scripts/run-all-suites.sh <logdir>   (KIT_TEST_ONLY / KIT_TEST_SKIP as in tests/run.sh)" >&2; exit 2; }
logdir=""
for a in "$@"; do
  case "$a" in
    -h|--help) usage ;;
    -*) echo "run-all-suites: unknown option '$a'" >&2; usage ;;
    *) [ -z "$logdir" ] || usage; logdir="$a" ;;
  esac
done
[ -n "$logdir" ] || usage
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TESTS="$ROOT/tests"
[ -f "$TESTS/run.sh" ] || { echo "run-all-suites: $TESTS/run.sh not found" >&2; exit 2; }
mkdir -p "$logdir" || { echo "run-all-suites: cannot create $logdir" >&2; exit 2; }
logdir="$(cd "$logdir" && pwd -P)"
quiet_s="${KIT_SUITE_QUIET_S:-300}"; tick="${KIT_SUITE_TICK_S:-2}"; minute_s="${KIT_SUITE_MINUTE_S:-60}"

# ---- the selection, validated as run.sh validates it (a name that matches no file, a path or a pattern, or nothing left = exit 2)
set -f
only=" "; skip=" "
for v in KIT_TEST_ONLY KIT_TEST_SKIP; do
  for n in ${!v:-}; do
    n="${n#./}"
    case "$n" in */*|*[\*\?\[]*) echo "run-all-suites: $v names a path or a pattern, not a test file name: $n (give the bare file name, for example recycle-safety.test.sh)" >&2; exit 2 ;; esac
    [ -f "$TESTS/$n" ] || { echo "run-all-suites: $v names no test file: $n" >&2; exit 2; }
    if [ "$v" = KIT_TEST_ONLY ]; then only="$only$n "; else skip="$skip$n "; fi
  done
done
set +f
suites=()
for t in "$TESTS"/*.test.sh; do
  n="${t##*/}"
  [ -z "${KIT_TEST_ONLY:-}" ] || case "$only" in *" $n "*) ;; *) continue ;; esac
  case "$skip" in *" $n "*) continue ;; esac
  suites+=("$n")
done
[ "${#suites[@]}" -gt 0 ] || { echo "run-all-suites: the selection leaves no test file to run (KIT_TEST_ONLY='${KIT_TEST_ONLY:-}' KIT_TEST_SKIP='${KIT_TEST_SKIP:-}')" >&2; exit 2; }

marker="$(date +%s)-$$-$RANDOM$RANDOM"
export KIT_SUITE_RUN="$marker"
summary="$logdir/summary.txt"; : > "$summary"
say() { printf '%s\n' "$*" | tee -a "$summary"; }

# ---- the process tree under a pid, for a stop of the running suite (a TERM to this script)
tree_pids() {
  local root=$1
  ps -eo pid=,ppid= 2>/dev/null | awk -v r="$root" '{ kids[$2] = kids[$2] " " $1 } END { q[1] = r; h = 1; t = 1; while (h <= t) { p = q[h++]; print p; n = split(kids[p], a, " "); for (i = 1; i <= n; i++) q[++t] = a[i] } }'
}
n_run=0; reds=(); cur=""; cur_name=""
verdict() {
  if [ "${#reds[@]}" -eq 0 ]; then say "ALL SUITES GREEN $n_run of $n_run"; return 0; fi
  local IFS=,; local list="${reds[*]}"; say "SUITES RED ${#reds[@]} of $n_run: ${list//,/, }"; return 1
}
on_signal() {  # $1 = exit code
  trap '' TERM INT HUP
  if [ -n "$cur" ]; then
    local p; for p in $(tree_pids "$cur"); do kill -STOP "$p" 2>/dev/null; done
    for p in $(tree_pids "$cur"); do kill -TERM "$p" 2>/dev/null; kill -CONT "$p" 2>/dev/null; done
    wait "$cur" 2>/dev/null
  fi
  reds+=("interrupted during ${cur_name:-the setup}"); verdict >/dev/null
  exit "$1"
}
trap 'on_signal 143' TERM; trap 'on_signal 130' INT; trap 'on_signal 129' HUP

# run_entry <name> <command...>: one entry in the background, its output to <logdir>/<name>.log, the rc line when it ends
run_entry() {
  local name=$1 log rc start size last_size=-1 last_change noted=0 now
  shift
  log="$logdir/$name.log"
  start=$SECONDS; last_change=$SECONDS; cur_name="$name"
  "$@" >"$log" 2>&1 </dev/null &
  cur=$!
  while kill -0 "$cur" 2>/dev/null; do
    sleep "$tick" & wait $!   # a signal while waiting is handled now, not after the sleep
    size=$(wc -c < "$log" 2>/dev/null | tr -d ' ')
    now=$SECONDS
    if [ "$size" != "$last_size" ]; then last_size=$size; last_change=$now; noted=$now
    elif [ $((now - last_change)) -ge "$quiet_s" ] && [ $((now - noted)) -ge "$quiet_s" ]; then
      say "still running $name $(( (now - start) / minute_s )) min"; noted=$now
    fi
  done
  wait "$cur"; rc=$?
  cur=""; n_run=$((n_run+1))
  if [ "$rc" -ne 0 ]; then say "$name rc=$rc $((SECONDS - start))s"; reds+=("$name")
  elif grep -qF -- 'command not found' "$log" 2>/dev/null; then
    # a helper the suite never defined prints this and counts nothing, so its checks never ran and the suite still ends green (a vacuous green):
    # the suite's own summary line says RED, so a reader of the summary alone never sees a plain "rc=0" for it
    say "$name rc=$rc $((SECONDS - start))s RED: its log holds 'command not found' (a helper the suite never defined counts nothing, so a check never ran): $log"; reds+=("$name")
  else say "$name rc=$rc $((SECONDS - start))s"
  fi
}

say "run-all-suites: ${#suites[@]} suites, logs in $logdir"
for n in "${suites[@]}"; do
  run_entry "$n" env KIT_TEST_ONLY="$n" KIT_TEST_SKIP= bash "$TESTS/run.sh"
done
# ---- the status HUD's own suite, as run.sh runs it
if [ -n "${KIT_TEST_ONLY:-}" ]; then
  say "SKIP status-hud: KIT_TEST_ONLY selects test files only (the HUD's suite runs with: claude plugin test plugins/status-hud)"
elif command -v claude >/dev/null 2>&1; then
  run_entry status-hud bash -c 'cd "$1" && exec claude plugin test ../plugins/status-hud' _ "$TESTS"
else
  say "SKIP status-hud: the claude CLI is not on PATH (the HUD's suite runs with: claude plugin test plugins/status-hud)"
fi
# ---- leftovers: every live process that carries this run's marker, minus this script and its own subshells
if [ -r /proc/self/environ ]; then
  left=0
  # the list is read to its end FIRST: the grep and tr that make it carry the marker too, and are gone when the loop starts
  found="$(grep -alzsx -- "KIT_SUITE_RUN=$marker" /proc/[0-9]*/environ 2>/dev/null | tr '\0' '\n')"
  while IFS= read -r f; do
    pid="${f#/proc/}"; pid="${pid%/environ}"
    case "$pid" in ''|*[!0-9]*|"$$") continue ;; esac
    [ -r "/proc/$pid/cmdline" ] || continue
    [ "$(ps -o stat= -p "$pid" 2>/dev/null | cut -c1)" = Z ] && continue
    age="$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d ' ')"
    say "leftover pid $pid age ${age:-?}s: $(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | cut -c1-200)"
    left=$((left+1))
  done <<< "$found"
  [ "$left" -eq 0 ] || { say "leftover-processes: $left process(es) a suite started are still alive (listed above, none ended by this script)"; reds+=("leftover-processes"); n_run=$((n_run+1)); }   # the leftover check is an entry: k is never more than n
else
  say "SKIP leftover check: no /proc on this host"
fi
trap - TERM INT HUP
verdict; exit $?
