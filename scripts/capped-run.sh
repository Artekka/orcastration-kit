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
#   3. After the command ends, whatever is left in the group is killed: no orphan outlives the run. LIMIT: a case that starts its
#      own session escapes the group sweep (setsid, set -m): the watchdog cannot see such a process, nor count it against the cap.
#      Scope mode closes it: the scope is named (--unit) and killed by its unit name at the end, which kills by cgroup. Use scope
#      mode (a user systemd) for any case that may start its own session.
# Exit code: the command's own; 124 = timeout (default 60 s; --timeout or KIT_CAPPED_TIMEOUT); 125 = the cap was passed; 2 = usage.
set -u
unset CDPATH
cap="${KIT_CAPPED_CAP:-200}"; tmo="${KIT_CAPPED_TIMEOUT:-60}"
# The group-id seam is taken out of the environment AT ONCE: the command must never see it. A job that runs capped-run.sh itself
# (LESSON 62 orders that for a probe) would otherwise overwrite its parent's file, and the runner would pause the INNER group.
pgfile="${KIT_CAPPED_PGID_FILE:-}"; unset KIT_CAPPED_PGID_FILE
usage_help() {
  cat <<'H'
usage: bash scripts/capped-run.sh [--cap N] [--timeout S] [--] <command> [args...]
Runs ONE command that may fork without end in its own process group, with a per-GROUP task cap (default 200) and a timeout
(default 60 s) that kills the whole group. Exit: the command's own; 124 timeout; 125 cap passed; 2 usage.
Scope mode (systemd-run --user --scope, TasksMax): the kernel enforces the cap and the scope is killed by its unit name at the end.
Watchdog mode (KIT_CAPPED_NO_SYSTEMD=1, or no user systemd): counts the group's members every 0.1 s and kills the group past the cap.
LIMIT: a case that starts its own session escapes the group sweep (setsid, set -m). Only scope mode kills it (by cgroup); the
watchdog cannot see it. Use scope mode for such a case.
H
}
while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) usage_help; exit 0 ;;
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

wrap=(); scope_unit=""
if [ "${KIT_CAPPED_NO_SYSTEMD:-}" != 1 ] && command -v systemd-run >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 \
   && systemd-run --user --scope -q -p "TasksMax=$cap" true >/dev/null 2>&1; then
  scope_unit="capped-run-$$-$RANDOM"
  wrap=(systemd-run --user --scope -q -p "TasksMax=$cap" --unit="$scope_unit")
  scope_unit="$scope_unit.scope"
fi

# KIT_CAPPED_NO_SETSID=1 is a test seam (inert unset): run without setsid, so the own-group refusal below can be forced.
if [ "${KIT_CAPPED_NO_SETSID:-}" = 1 ]; then ${wrap[@]+"${wrap[@]}"} "$@" & else setsid ${wrap[@]+"${wrap[@]}"} "$@" & fi
pid=$!
# setsid execs in place when it is not a group leader, so pid is the group id; verify, never assume.
pgid="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')"
[ -n "$pgid" ] || pgid="$pid"
# KIT_CAPPED_PGID_FILE is a seam (inert unset): the command's group id is written there, so a caller that pauses, resumes or
# inspects the group (scripts/job-run.sh) signals the group and never guesses it from the pid.
[ -z "$pgfile" ] || printf '%s\n' "$pgid" > "$pgfile" 2>/dev/null
mine="$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')"
# never kill our OWN group (a setsid that did not make a new group would make that the caller's group)
[ "$pgid" != "$mine" ] || { echo "capped-run: the command did not get its own process group; refusing to continue" >&2; kill -KILL "$pid" 2>/dev/null; exit 2; }
kill_group() {
  kill -KILL -- "-$pgid" 2>/dev/null
  # scope mode: kill by cgroup, which also reaches a child that started its own session (the group kill cannot)
  [ -n "$scope_unit" ] && systemctl --user kill --signal=KILL --kill-whom=all "$scope_unit" >/dev/null 2>&1
  return 0
}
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
