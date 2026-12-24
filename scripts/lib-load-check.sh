# shellcheck shell=bash
# lib-load-check.sh (orcastration-kit): the throttle's admission inputs for a job that is NOT a gate. Sourced, never executed.
# The same rule as scripts/gate-throttle.sh (it keeps its own copy: that script is long and other rows edit it), pinned by the
# parity cases in tests/job-run.test.sh, which run both on the same stand-in files:
#   lc_load_ok   0 = the effective load is under the max: the 1-minute load average minus the tasks STILL in uninterruptible
#                sleep (D state) a second sample later, floored at 0, strictly below GATE_MAX_LOAD (default 0.9 x CPUs).
#                Unreadable load = admit. A hung driver's D-state tasks use no CPU yet count in loadavg; they must not hold a job.
#   lc_mem_ok    0 = MemAvailable is at least GATE_MIN_FREE_MB (default 3072); unreadable = ok. Callers ask it only for a job
#                BEYOND the first one running (one job always runs).
# Seams: KIT_LOADAVG_FILE, KIT_PROC_DIR, KIT_DSTATE_COUNT_FILE, KIT_DSTATE_GAP, KIT_MEMINFO_FILE (the throttle's names).

lc_cpus() { getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4; }
lc_max_load() { echo "${GATE_MAX_LOAD:-$(awk -v n="$(lc_cpus)" 'BEGIN { printf "%.2f", n * 0.9 }')}"; }
lc_load_now() {
  if [ -n "${KIT_LOADAVG_FILE:-}" ]; then cut -d' ' -f1 "$KIT_LOADAVG_FILE" 2>/dev/null
  elif [ -r /proc/loadavg ]; then cut -d' ' -f1 /proc/loadavg
  else sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{print $1}'; fi
}
# the state is the first field after the LAST ")" of /proc/<pid>/stat (comm may hold spaces and parens)
lc_dstate_pids() {
  local t=""; command -v timeout >/dev/null 2>&1 && t="timeout 3"
  $t awk 'FNR==1 { s=$0; sub(/^.*\) /, "", s); if (substr(s,1,1)=="D") { n=split(FILENAME, a, "/"); print a[n-1] } }' \
    "${KIT_PROC_DIR:-/proc}"/[0-9]*/stat 2>/dev/null | sort
}
lc_dstate_count() {
  local n a b
  if [ -n "${KIT_DSTATE_COUNT_FILE:-}" ]; then
    n="$(head -n1 "$KIT_DSTATE_COUNT_FILE" 2>/dev/null)"
  else
    a="$(lc_dstate_pids)"
    if [ -z "$a" ]; then n=0; else
      sleep "${KIT_DSTATE_GAP:-1}"
      b="$(lc_dstate_pids)"
      n="$(comm -12 <(printf '%s\n' "$a") <(printf '%s\n' "$b") 2>/dev/null | wc -l)"
    fi
  fi
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  echo "$n"
}
lc_load_ok() {
  local l d; l="$(lc_load_now)"
  [ -z "$l" ] && return 0
  d="$(lc_dstate_count)"
  awk -v l="$l" -v d="$d" -v m="$(lc_max_load)" 'BEGIN { e = l - d; if (e < 0) e = 0; exit !(e < m) }'
}
lc_min_free_mb() { local m="${GATE_MIN_FREE_MB:-3072}"; case "$m" in ''|*[!0-9]*) m=3072 ;; esac; echo "$m"; }
lc_mem_avail_mb() {  # available memory in MB; empty when unreadable
  local f="${KIT_MEMINFO_FILE:-/proc/meminfo}"
  [ -r "$f" ] || return 0
  awk '/^MemAvailable:/ { printf "%d", $2 / 1024 }' "$f" 2>/dev/null
}
lc_mem_ok() {
  local m; m="$(lc_mem_avail_mb)"
  [ -z "$m" ] && return 0
  [ "$m" -ge "$(lc_min_free_mb)" ]
}
