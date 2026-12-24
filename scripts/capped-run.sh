#!/usr/bin/env bash
# capped-run.sh (orcastration-kit): run ONE command that may fork without end (a fuzz case that EXECUTES generated shell, a mutant
# run, a probe) so that it cannot fork-bomb the host. The safe form is the short form:
#   bash scripts/capped-run.sh [--cap N] [--timeout S] [--] <command> [args...]
# What it guarantees:
#   1. The command runs in its OWN process group (setsid). A timeout kills the whole group (kill -- -pgid), never only the parent:
#      a plain `timeout` kills the parent and orphans every child it forked.
#   2. The group has a TASK CAP (default 200; --cap or KIT_CAPPED_CAP), counted per GROUP, never per user. `ulimit -u` is NOT used:
#      RLIMIT_NPROC counts every process of the user (hundreds on a busy host), so a cap of 200 made every fork in the case fail
#      and the case read as a false red.
#        - when `systemd-run --user --scope` works, the kernel enforces it (-p TasksMax=N; a fork past the cap fails with EAGAIN);
#        - always, a watchdog counts the group's members every 0.1 s and kills the whole group past the cap (exit 125).
#        KIT_CAPPED_NO_SYSTEMD=1 forces the watchdog alone (the tests use it).
#   3. After the command ends, whatever is left in the group is killed: no orphan outlives the run.
# Exit code: the command's own; 124 = timeout (default 60 s; --timeout or KIT_CAPPED_TIMEOUT); 125 = the cap was passed; 2 = usage.
set -u
unset CDPATH
cap="${KIT_CAPPED_CAP:-200}"; tmo="${KIT_CAPPED_TIMEOUT:-60}"
while [ $# -gt 0 ]; do
  case "$1" in
    --cap) cap="${2:-}"; shift 2 || exit 2 ;;
    --timeout) tmo="${2:-}"; shift 2 || exit 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[[ "$cap" =~ ^[0-9]{1,6}$ ]] && [ "$cap" -ge 1 ] || { echo "capped-run: --cap wants a whole number of tasks (>= 1)" >&2; exit 2; }
[[ "$tmo" =~ ^[0-9]{1,6}$ ]] && [ "$tmo" -ge 1 ] || { echo "capped-run: --timeout wants whole seconds (>= 1)" >&2; exit 2; }
[ $# -ge 1 ] || { echo "usage: bash scripts/capped-run.sh [--cap N] [--timeout S] [--] <command> [args...]" >&2; exit 2; }
command -v setsid >/dev/null 2>&1 || { echo "capped-run: setsid is missing (util-linux); refusing to run without a process group" >&2; exit 2; }
command -v pgrep >/dev/null 2>&1 || { echo "capped-run: pgrep is missing (procps); refusing to run without the cap watchdog" >&2; exit 2; }

wrap=()
if [ "${KIT_CAPPED_NO_SYSTEMD:-}" != 1 ] && command -v systemd-run >/dev/null 2>&1 \
   && systemd-run --user --scope -q -p "TasksMax=$cap" true >/dev/null 2>&1; then
  wrap=(systemd-run --user --scope -q -p "TasksMax=$cap")
fi

# KIT_CAPPED_NO_SETSID=1 is a test seam (inert unset): run without setsid, so the own-group refusal below can be forced.
if [ "${KIT_CAPPED_NO_SETSID:-}" = 1 ]; then ${wrap[@]+"${wrap[@]}"} "$@" & else setsid ${wrap[@]+"${wrap[@]}"} "$@" & fi
pid=$!
# setsid execs in place when it is not a group leader, so pid is the group id; verify, never assume.
pgid="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')"
[ -n "$pgid" ] || pgid="$pid"
mine="$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')"
# never kill our OWN group (a setsid that did not make a new group would make that the caller's group)
[ "$pgid" != "$mine" ] || { echo "capped-run: the command did not get its own process group; refusing to continue" >&2; kill -KILL "$pid" 2>/dev/null; exit 2; }
kill_group() { kill -KILL -- "-$pgid" 2>/dev/null; }
trap 'kill_group; exit 130' INT TERM HUP

rc=""; t0=$SECONDS
while kill -0 "$pid" 2>/dev/null; do
  members="$(pgrep -g "$pgid" 2>/dev/null | wc -l)"
  if [ "$members" -gt "$cap" ]; then
    echo "capped-run: the group passed $cap tasks ($members): killed the whole group" >&2; rc=125; break
  fi
  if [ $(( SECONDS - t0 )) -ge "$tmo" ]; then
    echo "capped-run: timeout after ${tmo}s: killed the whole group" >&2; rc=124; break
  fi
  sleep 0.1
done
kill_group   # the group's leftovers, also after a clean exit: nothing outlives the run
wait "$pid" 2>/dev/null; own=$?
[ -n "$rc" ] || rc=$own
exit "$rc"
