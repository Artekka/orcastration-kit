#!/usr/bin/env bash
# Tests for scripts/mem-logger.sh: the host memory logger (one sample a minute, kept 14 days). Every path is a sandbox under
# mktemp (MEM_LOGGER_ROOT, the pid and lock files), powershell.exe and docker are stand-ins, so no real logger is touched.
# Run: bash tests/mem-logger.test.sh   (Linux or WSL: it reads /proc)
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ML="$ROOT/scripts/mem-logger.sh"
pass=0; fail=0; SANDBOXES=(); KILL=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local p d; for p in ${KILL[@]+"${KILL[@]}"}; do kill "$p" 2>/dev/null; done; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
[ -r /proc/meminfo ] || { echo "mem-logger: SKIP (no /proc/meminfo: Linux or WSL only)"; exit 0; }
SB="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$SB")
export HOME="$SB/home"; mkdir -p "$HOME"
export MEM_LOGGER_ROOT="$SB/logs" MEM_LOGGER_PIDFILE="$SB/run/ml.pid" MEM_LOGGER_LOCK="$SB/run/ml.lock" MEM_LOGGER_PS_EXE="$SB/no-powershell"
export MEM_LOGGER_DOCKER="$SB/no-docker"
day="$(date +%F)"

# ── once: one sample with the Linux sections; no Windows section without powershell.exe ──────────────────────────────────────
out="$(bash "$ML" once 2>&1; echo "rc=$?")"; has "once exits 0" "rc=0" "$out"
f="$SB/logs/$day.log"; [ -f "$f" ] && ok || bad "once wrote no log at $f"
log="$(cat "$f" 2>/dev/null)"
has "a sample header" "=== " "$log"; has "free -m" "--- free -m" "$log"; has "meminfo" "--- meminfo" "$log"; has "load" "--- loadavg" "$log"
has "RSS by command" "--- RSS by command" "$log"; has "top processes" "--- top 15 processes" "$log"
hasnt "no Windows section without powershell.exe" "windows" "$log"; hasnt "no docker section without docker" "docker stats" "$log"
# a stand-in powershell.exe (WSL) adds the Windows commit numbers; a stand-in docker adds its section
printf '#!/usr/bin/env bash\necho "vmmem 123 40.5"\necho "commit_total_KB=1000 commit_free_KB=250"\n' > "$SB/ps.exe"; chmod +x "$SB/ps.exe"
printf '#!/usr/bin/env bash\necho "web 1.2GiB / 8GiB"\n' > "$SB/docker"; chmod +x "$SB/docker"
out="$(MEM_LOGGER_PS_EXE="$SB/ps.exe" MEM_LOGGER_DOCKER="$SB/docker" bash "$ML" once 2>&1)"
log="$(cat "$f")"; has "a Windows section with powershell.exe" "--- windows top" "$log"; has "the commit numbers" "commit_free_KB=250" "$log"
has "a docker section with docker" "web 1.2GiB" "$log"
# a sample survives thousands of process names (a closed pipe must not stop it: pipefail + set -e)
out="$(bash "$ML" once 2>&1; echo "rc=$?")"; has "a second sample exits 0" "rc=0" "$out"
[ "$(grep -c '^=== ' "$f")" -ge 3 ] && ok || bad "three samples should be in the log"

# ── start / status / stop: one loop, identity checked before any signal ───────────────────────────────────────────────────────
mkdir -p "$SB/logs"; old="$SB/logs/2000-01-01.log"; young="$SB/logs/2000-01-02.log"; : > "$old"; : > "$young"
touch -d '20 days ago' "$old"; touch -d '3 days ago' "$young"
out="$(MEM_LOGGER_INTERVAL=1 bash "$ML" start 2>&1; echo "rc=$?")"; has "start" "started pid" "$out"; has "start exits 0" "rc=0" "$out"
[ ! -e "$old" ] && ok || bad "start keeps a log older than 14 days"; [ -e "$young" ] && ok || bad "start removed a 3-day-old log"
pid="$(cat "$SB/run/ml.pid" 2>/dev/null)"; [ -n "$pid" ] && KILL+=("$pid")
out="$(bash "$ML" status 2>&1)"; has "status: running" "running pid $pid" "$out"; has "status names the log" "log: $SB/logs/" "$out"
out="$(bash "$ML" start 2>&1)"; has "a second start finds the first" "already running pid $pid" "$out"
out="$(bash "$ML" stop 2>&1)"; has "stop" "stopped pid $pid" "$out"
sleep 0.5; kill -0 "$pid" 2>/dev/null && bad "the loop is still alive after stop" || ok
out="$(bash "$ML" status 2>&1)"; has "status after stop" "not running" "$out"
# a pidfile holding an unrelated process is never signalled
sleep 60 & other=$!; KILL+=("$other"); mkdir -p "$SB/run"; echo "$other" > "$SB/run/ml.pid"
out="$(bash "$ML" stop 2>&1)"; has "an unrelated pid: not running" "not running" "$out"
kill -0 "$other" 2>/dev/null && ok || bad "stop signalled an unrelated process"

# ── --unit-command prints one install command and changes nothing; usage ─────────────────────────────────────────────────────
out="$(bash "$ML" --unit-command 2>&1; echo "rc=$?")"
has "unit command: systemd user unit" "systemctl --user enable --now orcastration-mem-logger" "$out"; has "unit command names the script (shell-quoted)" "$(printf %q "$ML")" "$out"
has "unit command exits 0" "rc=0" "$out"; [ ! -e "$HOME/.config/systemd" ] && ok || bad "--unit-command changed something"
out="$(bash "$ML" bogus 2>&1; echo "rc=$?")"; has "unknown verb: usage" "usage:" "$out"; has "unknown verb: exit 2" "rc=2" "$out"

echo "mem-logger: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
