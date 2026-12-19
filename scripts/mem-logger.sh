#!/usr/bin/env bash
# mem-logger.sh (orcastration-kit): host memory evidence, one sample a minute. Ported from a project whose WSL VM was killed
# twice by Windows hitting its commit limit while the Linux side looked fine; only a log taken BEFORE the crash showed which
# processes and how many sessions held the memory. Optional: start it on a host that runs many sessions.
# Usage: mem-logger.sh start|stop|status|once     (MEM_LOGGER_INTERVAL seconds between samples, default 60)
#        mem-logger.sh --unit-command             print ONE command that installs and starts the logger as a systemd user unit
#                                                 (it then survives a closed terminal and starts after a reboot); changes nothing
# A sample: free -m, Cached/Shmem/AnonPages/Committed_AS, the load, RSS by command (top 10), the top 15 processes, the claude
# process count, `docker stats` when docker answers, and on WSL the top Windows processes and the Windows commit numbers (read
# through powershell.exe; absent elsewhere). No GPU query on purpose: a hung GPU link once froze a loop that read it.
# Log: ~/.orcastration-kit/mem-log/<date>.log (MEM_LOGGER_ROOT overrides the folder); logs older than 14 days are removed at start.
# Every external call is bounded by timeout, so a hung tool never stalls the loop. Linux or WSL only (it reads /proc).
# Test seams: MEM_LOGGER_ROOT, MEM_LOGGER_PIDFILE, MEM_LOGGER_LOCK, MEM_LOGGER_PS_EXE, MEM_LOGGER_DOCKER.
set -euo pipefail
unset CDPATH
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
[ -r /proc/meminfo ] || { echo "mem-logger: needs Linux or WSL (/proc/meminfo); nothing to do here" >&2; exit 69; }
if [ -z "${MEM_LOGGER_ROOT:-}" ] || [ -z "${MEM_LOGGER_PIDFILE:-}" ] || [ -z "${MEM_LOGGER_LOCK:-}" ]; then
  # shellcheck source=lib-kit-home.sh
  . "$(dirname "$SELF")/lib-kit-home.sh"
  KH=$(kit_home) || exit 2
fi
ROOT="${MEM_LOGGER_ROOT:-$KH/mem-log}"
PIDFILE="${MEM_LOGGER_PIDFILE:-$KH/mem-logger.pid}"
LOCK="${MEM_LOGGER_LOCK:-$KH/mem-logger.lock}"
INTERVAL="${MEM_LOGGER_INTERVAL:-60}"; [[ "$INTERVAL" =~ ^[0-9]+$ ]] && [ "$INTERVAL" -gt 0 ] || INTERVAL=60
PS_EXE="${MEM_LOGGER_PS_EXE:-/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe}"
DOCKER="${MEM_LOGGER_DOCKER:-docker}"

log_file() { echo "$ROOT/$(date +%F).log"; }

sample() {
  mkdir -p "$ROOT"
  {
    echo "=== $(date '+%Y-%m-%dT%H:%M:%S%z') ==="
    echo "--- free -m"; timeout 5 free -m | timeout 5 grep -E '^(Mem|Swap):' || true
    echo "--- meminfo"; timeout 5 grep -E '^(Cached|Shmem|AnonPages|Committed_AS):' /proc/meminfo || true
    echo "--- loadavg"; timeout 5 cat /proc/loadavg || true
    local ps_out; ps_out="$(timeout 10 ps -eo pid=,rss=,comm=,args= --sort=-rss 2>/dev/null || true)"
    echo "--- RSS by command (top 10, MB)"
    # awk 'NR<=10' reads to the end where `head` would close the pipe early: with thousands of names sort then dies of
    # SIGPIPE (141), and under pipefail and set -e that stopped the sample.
    awk '{a[$3]+=$2} END{for(k in a) printf "%8.0f %s\n", a[k]/1024, k}' <<<"$ps_out" | sort -rn | awk 'NR<=10'
    echo "--- top 15 processes (pid rssMB args)"
    awk 'NR<=15 {pid=$1; rss=$2; $1=$2=$3=""; printf "%7d %7.0f %s\n", pid, rss/1024, substr($0,4,120)}' <<<"$ps_out"
    echo "--- claude process count: $(awk '$3=="claude"' <<<"$ps_out" | wc -l | tr -d ' ')"
    if command -v "$DOCKER" >/dev/null 2>&1; then
      local d; d="$(timeout 10 "$DOCKER" stats --no-stream --format '{{.Name}} {{.MemUsage}}' 2>/dev/null || true)"
      if [ -n "$d" ]; then echo "--- docker stats"; echo "$d"; fi
    fi
    if [ -x "$PS_EXE" ]; then
      local w
      w="$(timeout 20 "$PS_EXE" -NoProfile -Command "Get-Process | Sort-Object PM -Descending | Select-Object -First 8 Name,Id,@{n='PM_GB';e={[math]::Round(\$_.PM/1GB,2)}} | Format-Table -HideTableHeaders; Get-CimInstance Win32_OperatingSystem | ForEach-Object { 'commit_total_KB=' + \$_.TotalVirtualMemorySize + ' commit_free_KB=' + \$_.FreeVirtualMemory }" 2>/dev/null | tr -d '\r' | sed '/^$/d' || true)"
      if [ -n "$w" ]; then echo "--- windows top PM (Name Id PM_GB) + commit"; echo "$w"; fi
    fi
    echo
  } >> "$(log_file)"
}

# Exact identity: argv[1] is this script and argv[2] the internal "loop" word, so an unrelated process (or a reused pid) in the
# pidfile is never signalled.
running_pid() {
  [ -f "$PIDFILE" ] || return 1
  local p; p="$(cat "$PIDFILE")"
  [[ "$p" =~ ^[0-9]+$ ]] && [ -r "/proc/$p/cmdline" ] || return 1
  local a1 a2
  a1="$(tr '\0' '\n' < "/proc/$p/cmdline" | sed -n 2p)"; a2="$(tr '\0' '\n' < "/proc/$p/cmdline" | sed -n 3p)"
  [[ "$a1" == *mem-logger.sh && "$a2" == loop ]] || return 1
  echo "$p"
}

case "${1:-}" in
  --unit-command)
    case "$SELF" in *'#'*|*'%'*|*'$'*|*'"'*|*'\'*) echo "mem-logger: $SELF holds a character a unit file cannot carry" >&2; exit 64 ;; esac
    q() { printf '%q' "$1"; }
    unit="[Unit]\nDescription=orcastration-kit host memory logger\n\n[Service]\nExecStart=/bin/bash \"$SELF\" loop\nRestart=on-failure\nRestartSec=30\n\n[Install]\nWantedBy=default.target\n"
    echo "# One command: it stops a hand-started logger and runs the logger as a systemd user unit from now on."
    echo "bash $(q "$SELF") stop; mkdir -p ~/.config/systemd/user && printf $(q "$unit") > ~/.config/systemd/user/orcastration-mem-logger.service && systemctl --user daemon-reload && systemctl --user enable --now orcastration-mem-logger && systemctl --user is-active orcastration-mem-logger"
    exit 0 ;;
  once) sample ;;
  loop)  # internal: holds the flock for its whole life, so a second start fails fast
    mkdir -p "$(dirname "$PIDFILE")" "$(dirname "$LOCK")"
    exec 8>"$LOCK"; flock -n 8 || exit 0
    echo $$ > "$PIDFILE"
    # fd 8 (the flock) is closed for children: an orphaned sleep holding it would block the next start
    while :; do sample 8>&- || true; sleep "$INTERVAL" 8>&-; done ;;
  start)
    timeout 30 find "$ROOT" -maxdepth 1 -name '*.log' -mtime +14 -delete 2>/dev/null || true
    if p="$(running_pid)"; then echo "already running pid $p; log $(log_file)"; exit 0; fi
    rm -f "$PIDFILE"; mkdir -p "$ROOT" "$(dirname "$PIDFILE")" "$(dirname "$LOCK")"
    setsid nohup bash "$SELF" loop >/dev/null 2>&1 < /dev/null &
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      sleep 0.5
      if p="$(running_pid)"; then echo "started pid $p; log $(log_file)"; exit 0; fi
    done
    echo "mem-logger: start FAILED (the loop did not come up; is the lock $LOCK held by something else?)" >&2; exit 1 ;;
  stop)
    if p="$(running_pid)"; then
      # setsid made the loop a group leader: kill the group, so an in-flight sleep or sample dies with it
      g="$(timeout 5 ps -o pgid= -p "$p" | tr -d ' ')"
      if [ "$g" = "$p" ]; then kill -- "-$g"; else kill "$p"; fi
      rm -f "$PIDFILE"; echo "stopped pid $p"
    else echo "not running"; fi ;;
  status)
    if p="$(running_pid)"; then echo "running pid $p"; else echo "not running"; fi
    f="$(log_file)"; echo "log: $f"
    if [ -f "$f" ]; then echo "last sample: $(timeout 5 grep '^=== ' "$f" | tail -1)"; else echo "last sample: none today"; fi ;;
  *) echo "usage: mem-logger.sh start|stop|status|once|--unit-command" >&2; exit 2 ;;
esac
