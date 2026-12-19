#!/usr/bin/env bash
# Tests for scripts/where-to-run.sh: which machine takes the next session or job (this one, or the second
# host of the team block), by CPU load a core first and a memory floor second, with no session cap.
# Every reading comes from a fake /proc (WTR_PROC_ROOT) and a stand-in ssh (WTR_SSH): no network, no real load.
# Run: bash tests/where-to-run.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WTR="$ROOT/scripts/where-to-run.sh"
pass=0; fail=0
ok()   { pass=$((pass+1)); }
bad()  { fail=$((fail+1)); echo "FAIL $1"; }
eq()   { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has()  { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt(){ case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
command -v python3 >/dev/null 2>&1 || { echo "where-to-run: SKIP (no python3)"; exit 0; }

SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
GB=$((1024 * 1024))   # kB

# mkproc <dir> <load1> <cores> <total kB> <avail kB> [D-state tasks] [claude sessions]
mkproc() {
  local d="$1" i
  rm -rf "$d"; mkdir -p "$d"
  printf '%s 0.00 0.00 1/100 999\n' "$2" > "$d/loadavg"
  : > "$d/cpuinfo"; for ((i = 0; i < $3; i++)); do printf 'processor\t: %s\n\n' "$i" >> "$d/cpuinfo"; done
  printf 'MemTotal:       %s kB\nMemFree:        1 kB\nMemAvailable:   %s kB\n' "$4" "$5" > "$d/meminfo"
  for ((i = 0; i < ${6:-0}; i++)); do mkdir -p "$d/$((100 + i))"; printf '%s (stuck (x) y) D 1 1\n' "$((100 + i))" > "$d/$((100 + i))/stat"; done
  for ((i = 0; i < ${7:-0}; i++)); do
    mkdir -p "$d/$((500 + i))"; printf '%s (claude) S 1 1\n' "$((500 + i))" > "$d/$((500 + i))/stat"
    printf 'claude\0--name\0S%s\0' "$i" > "$d/$((500 + i))/cmdline"
  done
}
# The stand-in ssh: counts its calls and answers the probe with the reading in $SB/second.json (or fails).
mkdir -p "$SB/bin"
cat > "$SB/bin/fake-ssh" <<'EOF'
#!/usr/bin/env bash
echo call >> "$FAKE_SSH_DIR/calls"
printf '%s\n' "$*" >> "$FAKE_SSH_DIR/argv"
cat > /dev/null
[ -z "${FAKE_SSH_ERR:-}" ] || printf '%s\n' "$FAKE_SSH_ERR" >&2
[ "${FAKE_SSH_FAIL:-0}" = 0 ] || exit 255
if [ -n "${FAKE_SSH_OUT:-}" ]; then printf '%s\n' "$FAKE_SSH_OUT"; exit 0; fi
cat "$FAKE_SSH_DIR/second.json"
EOF
chmod +x "$SB/bin/fake-ssh"
# second <load1> <cores> <total kB> <avail kB>: what the second machine's probe would print
second() { printf '{"ok": true, "load": %s, "cores": %s, "mem_total_kb": %s, "mem_avail_kb": %s, "sessions": 0}\n' "$1" "$2" "$3" "$4" > "$SB/second.json"; }
calls() { if [ -f "$SB/calls" ]; then wc -l < "$SB/calls" | tr -d ' '; else echo 0; fi; }
fresh() { rm -rf "$SB/rt" "$SB/calls" "$SB/argv"; mkdir -p "$SB/rt"; }
# run <env pairs...> -- <args...>   (sets RC OUT ERR)
run() {
  local envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  OUT="$(env -u KIT_SECOND_HOST WTR_PROC_ROOT="$SB/proc" WTR_DIR="$SB/rt" WTR_SSH="$SB/bin/fake-ssh" FAKE_SSH_DIR="$SB" \
    WTR_DSTATE_GAP=0 WTR_REPO="$SB/repo" "${envs[@]}" bash "$WTR" "$@" 2>"$SB/err")"; RC=$?
  ERR="$(cat "$SB/err")"
}
H=KIT_SECOND_HOST=u@box
mkdir -p "$SB/repo/docs/orchestration"

# ---- one machine: no second host is set
fresh; mkproc "$SB/proc" 2.00 8 $((32 * GB)) $((20 * GB))
run -- session
eq "no second host: exit 0" 0 "$RC"
has "no second host: here" "where-to-run: here (" "$OUT"
has "no second host: says so" "no second machine is set" "$OUT"
eq "no second host: no ssh call" 0 "$(calls)"

# ---- two machines: the lower load a core takes it
fresh; second 1.20 8 $((32 * GB)) $((20 * GB))
run $H -- session
has "second is less loaded: second" "where-to-run: second (" "$OUT"; eq "second less loaded: exit 0" 0 "$RC"
has "the reason names both loads a core" "here 0.25, second 0.15" "$OUT"
fresh; second 6.00 8 $((32 * GB)) $((20 * GB))
run $H -- gate
has "here is less loaded: here" "where-to-run: here (" "$OUT"
fresh; second 2.00 8 $((32 * GB)) $((20 * GB))
run $H -- browser
has "an exact tie goes to this machine" "where-to-run: here (" "$OUT"
# a core, not raw load: 8 on 16 cores (0.50) beats 4 on 4 cores (1.00)
fresh; mkproc "$SB/proc" 8.00 16 $((64 * GB)) $((40 * GB)); second 4.00 4 $((32 * GB)) $((20 * GB))
run $H -- suite
has "load is counted a core" "where-to-run: here (" "$OUT"
# tasks in D state use no CPU: 10.00 with 9 of them is 1.00
fresh; mkproc "$SB/proc" 10.00 8 $((32 * GB)) $((20 * GB)) 9; second 2.00 8 $((32 * GB)) $((20 * GB))
run $H -- session
has "D-state tasks are taken off the load" "where-to-run: here (" "$OUT"

# ---- no session cap: 50 sessions and a low load is still a yes
fresh; mkproc "$SB/proc" 1.00 32 $((128 * GB)) $((60 * GB)) 0 50
run -- session
eq "50 sessions, low load: exit 0" 0 "$RC"; has "50 sessions, low load: here" "where-to-run: here (" "$OUT"

# ---- the memory floor: the larger of 15% and 3072 MB; nothing overrides it
fresh; mkproc "$SB/proc" 0.10 8 $((32 * GB)) $((4 * GB)); second 7.00 8 $((32 * GB)) $((20 * GB))
run $H -- session
has "here under the floor: the second machine takes it" "where-to-run: second (" "$OUT"
has "the reason names the floor" "memory floor" "$OUT"
fresh; second 7.00 8 $((32 * GB)) $((2 * GB))
run $H -- session
eq "both under the floor: exit 4" 4 "$RC"
has "both under the floor: REFUSED" "REFUSED" "$OUT$ERR"
fresh
run -- session
eq "one machine, under the floor: exit 4" 4 "$RC"
# a small machine: 8 GB total, 3.5 GB free is over both 15% (1.2 GB) and 3072 MB
fresh; mkproc "$SB/proc" 0.10 4 $((8 * GB)) $((3584 * 1024))
run -- session
eq "8 GB machine with 3.5 GB free: allowed" 0 "$RC"
fresh; mkproc "$SB/proc" 0.10 4 $((8 * GB)) $((2 * GB))
run -- session
eq "8 GB machine with 2 GB free: refused" 4 "$RC"
fresh
run WTR_N_FLOOR_MB=1024 -- session
eq "the floor is a number the user can change" 0 "$RC"

# ---- the second machine gives no reading: allowed here, with a WARNING; only what was measured can refuse
fresh; mkproc "$SB/proc" 2.00 8 $((32 * GB)) $((20 * GB))
run $H FAKE_SSH_FAIL=1 -- session
eq "no reading of the second machine: exit 0" 0 "$RC"
has "no reading: here" "where-to-run: here (" "$OUT"
has "no reading: a WARNING" "WARNING" "$OUT$ERR"
fresh
run $H FAKE_SSH_OUT="not json" -- session
eq "a reading that is not JSON: exit 0" 0 "$RC"; has "a reading that is not JSON: WARNING" "WARNING" "$OUT$ERR"
hasnt "a reading that is not JSON: no stack trace" "Traceback" "$OUT$ERR"

# ---- the cache: one ssh call a minute, not one a question
fresh; second 1.00 8 $((32 * GB)) $((20 * GB))
run $H WTR_NOW=1000 -- session; run $H WTR_NOW=1030 -- session
eq "a reading 30 s old is reused" 1 "$(calls)"
run $H WTR_NOW=1100 -- session
eq "a reading 100 s old is read again" 2 "$(calls)"
has "the probe is piped to python3 on the second machine" "python3" "$(cat "$SB/argv")"
has "ssh never asks for a password" "BatchMode=yes" "$(cat "$SB/argv")"
has "ssh drops a link that went dead (keepalive), so a probe cannot hang past its timeout" "ServerAliveInterval=5 -o ServerAliveCountMax=3" "$(cat "$SB/argv")"

# ---- WTR_DRY=1 (a dry run of a launcher asks): the answer is the same and nothing is written, not even the state folder
fresh; rm -rf "$SB/rt"; second 1.00 8 $((32 * GB)) $((20 * GB))
run $H WTR_DRY=1 -- session
has "WTR_DRY: still answers" "where-to-run: second (" "$OUT"
[ ! -e "$SB/rt" ] && ok || bad "WTR_DRY: the state folder was made"
run $H WTR_DRY=1 -- note session second
[ ! -e "$SB/rt" ] && ok || bad "WTR_DRY: a note was written"
fresh

# ---- a second machine that does not answer is remembered for a minute: one 5 s wait, not one a launch
fresh
run $H FAKE_SSH_FAIL=1 WTR_NOW=3000 -- session; run $H FAKE_SSH_FAIL=1 WTR_NOW=3020 -- session
eq "a dead second machine is asked once a minute" 1 "$(calls)"
has "a remembered dead machine still warns" "WARNING" "$OUT$ERR"
run $H WTR_NOW=3100 -- session
eq "a dead second machine is asked again after a minute" 2 "$(calls)"
# a cache stamped in the future (a clock that jumped back) is not fresh
fresh; second 1.00 8 $((32 * GB)) $((20 * GB))
run $H WTR_NOW=9000 -- session; run $H WTR_NOW=1000 -- session
eq "a reading stamped in the future is read again" 2 "$(calls)"
# a state folder that cannot be written: one line, no stack trace, the answer still comes
fresh; : > "$SB/blocked"
run $H WTR_DIR="$SB/blocked/sub" -- session
eq "an unwritable state folder: still exit 0" 0 "$RC"; has "an unwritable state folder: still answers" "where-to-run: second (" "$OUT"
hasnt "an unwritable state folder: no stack trace" "Traceback" "$ERR"; has "an unwritable state folder: one line says so" "cannot write" "$ERR"

# ---- --runs-on-second <Name>: does a session of that name run on the second machine? (a recycle must not double it)
fresh
run -- --runs-on-second Sib9; eq "--runs-on-second, no second host: no" "no" "$OUT"
run $H FAKE_SSH_OUT=RUNS -- --runs-on-second Sib9; eq "--runs-on-second: yes" "yes" "$OUT"
has "--runs-on-second asks for exactly that name" "claude --name Sib9( |\$)" "$(cat "$SB/argv")"
run $H FAKE_SSH_OUT=NO -- --runs-on-second Sib9; eq "--runs-on-second: no" "no" "$OUT"
run $H FAKE_SSH_FAIL=1 -- --runs-on-second Sib9; eq "--runs-on-second, no answer: unknown" "unknown" "$OUT"; eq "--runs-on-second, no answer: exit 0" 0 "$RC"
run $H -- --runs-on-second 'a;b'; eq "--runs-on-second with a bad name: exit 64" 64 "$RC"

# ---- --on: may it start THERE?
fresh; mkproc "$SB/proc" 2.00 8 $((32 * GB)) $((20 * GB)); second 7.00 8 $((32 * GB)) $((20 * GB))
run $H -- session --on second
eq "--on the busier machine (0.88 against 0.25): exit 3" 3 "$RC"; has "--on the busier machine: REFUSED" "REFUSED" "$OUT$ERR"
run $H -- session --on here
eq "--on the quieter machine: exit 0" 0 "$RC"
fresh; second 3.50 8 $((32 * GB)) $((20 * GB))
run $H -- session --on second
eq "--on a machine under 0.50 a core: exit 0 (0.44)" 0 "$RC"
fresh; mkproc "$SB/proc" 5.00 8 $((32 * GB)) $((20 * GB)); second 6.00 8 $((32 * GB)) $((20 * GB))
run $H -- session --on second
eq "--on a machine less than 0.25 above the other: exit 0" 0 "$RC"
fresh; mkproc "$SB/proc" 0.10 8 $((32 * GB)) $((2 * GB))
run $H -- session --on here
eq "--on a machine under the floor: exit 4" 4 "$RC"
fresh
run -- session --on second
eq "--on second with no second host: exit 64" 64 "$RC"

# ---- note: a launch counts as load before the load average sees it
fresh; mkproc "$SB/proc" 2.00 8 $((32 * GB)) $((20 * GB)); second 1.50 8 $((32 * GB)) $((20 * GB))
run $H WTR_NOW=2000 -- session
has "before the note: second" "where-to-run: second (" "$OUT"
run $H WTR_NOW=2001 -- note session second; eq "note: exit 0" 0 "$RC"
run $H WTR_NOW=2002 -- session
has "after one noted launch there: here" "where-to-run: here (" "$OUT"
run $H WTR_NOW=2200 -- session
has "a note older than 120 s no longer counts" "where-to-run: second (" "$OUT"

# ---- the second host: team block, env override, a bad target
fresh; second 0.10 8 $((32 * GB)) $((20 * GB))
printf 'team:\n  seat:             Orca\n  second_host:      me@tower\n' > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
run -- --second-host
eq "the team block names the second host" "me@tower" "$OUT"
run KIT_SECOND_HOST=u@other -- --second-host
eq "KIT_SECOND_HOST wins over the team block" "u@other" "$OUT"
run -- session
has "team block host: the pick uses it" "where-to-run: second (" "$OUT"
has "team block host: ssh was given the target" "me@tower" "$(cat "$SB/argv")"
run KIT_SECOND_HOST=-oProxyCommand=x -- session
eq "a target that starts with a dash: exit 64" 64 "$RC"
run KIT_SECOND_HOST=-box -- session
eq "a target of plain letters that starts with a dash (ssh would read it as an option): exit 64" 64 "$RC"
run "KIT_SECOND_HOST=a b;c" -- session
eq "a target with a space or a semicolon: exit 64" 64 "$RC"
printf 'team:\n  seat:             Orca\n  second_host:      <ssh-target>\n' > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
run -- --second-host
eq "a template placeholder is no host" "" "$OUT"
rm -f "$SB/repo/docs/orchestration/ORCHESTRATION.md"

# ---- not Linux or WSL: one plain line, exit 69, no stack trace
fresh; rm -rf "$SB/proc"; mkdir -p "$SB/proc"
run -- session
eq "no /proc/loadavg: exit 69" 69 "$RC"
has "no /proc/loadavg: says Linux and WSL" "Linux and WSL" "$ERR"
eq "no /proc/loadavg: one line" 1 "$(printf '%s\n' "$ERR" | wc -l | tr -d ' ')"
hasnt "no /proc/loadavg: no stack trace" "Traceback" "$ERR"

# ---- --probe and --status
fresh; mkproc "$SB/proc" 2.00 8 $((32 * GB)) $((20 * GB)) 0 3
run -- --probe
has "--probe: load" '"load": 2.0' "$OUT"; has "--probe: cores" '"cores": 8' "$OUT"; has "--probe: sessions" '"sessions": 3' "$OUT"
eq "--probe: one line" 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
second 1.00 8 $((32 * GB)) $((20 * GB))
run $H -- --status
has "--status: this machine" "here" "$OUT"; has "--status: the second machine" "second" "$OUT"
has "--status: sessions are counted, never capped" "3 sessions" "$OUT"

# ---- --check-second: the first run on new hardware names the missing step in plain words
fresh
run -- --check-second
eq "--check-second, no host: exit 1" 1 "$RC"; has "--check-second, no host: names the step" "second_host" "$OUT"
run $H FAKE_SSH_FAIL=1 -- --check-second
eq "--check-second, ssh fails: exit 1" 1 "$RC"
has "--check-second, ssh fails: names the key step" "ssh-copy-id" "$OUT"
run $H FAKE_SSH_FAIL=1 "FAKE_SSH_ERR=u@box: Permission denied (publickey,password)." -- --check-second
has "--check-second, the key is refused: the key step" "ssh-copy-id" "$OUT"; hasnt "--check-second, the key is refused: not a reach problem" "cannot reach" "$OUT"
run $H FAKE_SSH_FAIL=1 "FAKE_SSH_ERR=ssh: connect to host box port 22: Connection refused" -- --check-second
eq "--check-second, connection refused: exit 1" 1 "$RC"
has "--check-second, connection refused: cannot reach" "cannot reach u@box" "$OUT"
has "--check-second, connection refused: names the ssh server" "openssh-server" "$OUT"
hasnt "--check-second, connection refused: not the key step" "ssh-copy-id" "$OUT"
run $H FAKE_SSH_FAIL=1 "FAKE_SSH_ERR=ssh: connect to host box port 22: Connection timed out" -- --check-second
has "--check-second, timed out: cannot reach" "cannot reach u@box" "$OUT"
run $H FAKE_SSH_FAIL=1 "FAKE_SSH_ERR=ssh: Could not resolve hostname box: Name or service not known" -- --check-second
has "--check-second, no such host: cannot reach" "cannot reach u@box" "$OUT"; has "--check-second, no such host: says the address" "address" "$OUT"
run $H FAKE_SSH_OUT="ok python3
ok tmux" -- --check-second
eq "--check-second, an answer cut short: exit 1" 1 "$RC"; hasnt "--check-second, an answer cut short: not ready" "ready:" "$OUT"
run $H FAKE_SSH_OUT="ok python3
ok tmux
ok claude
ok repo
OLD kit" -- --check-second
eq "--check-second, an older kit there: exit 1" 1 "$RC"; has "--check-second, an older kit there: says so" "older than 0.21.0" "$OUT"
# the far side is asked whether its recycle script knows --here, and answers OLD when it does not (the stand-in ssh runs nothing: pin the question)
has "--check-second asks the far recycle script for --here" 'grep -q -e --here' "$(cat "$SB/argv")"
has "--check-second: a far script without --here answers OLD" 'echo "ok kit"; else echo "OLD kit"' "$(cat "$SB/argv")"
run $H FAKE_SSH_OUT="ok python3
MISSING tmux
ok claude
ok repo
ok kit" -- --check-second
eq "--check-second, no tmux there: exit 1" 1 "$RC"
has "--check-second, no tmux there: names tmux" "tmux is not installed on u@box" "$OUT"
hasnt "--check-second: a step that is fine is not called missing" "python3 is not installed" "$OUT"
run $H FAKE_SSH_OUT="ok python3
ok tmux
MISSING claude
MISSING repo
ok kit" -- --check-second
has "--check-second names every missing step: claude" "Claude Code is not installed" "$OUT"
has "--check-second names every missing step: the clone" "no clone of this project" "$OUT"
run $H FAKE_SSH_OUT="ok python3
ok tmux
ok claude
ok repo
ok kit" -- --check-second
eq "--check-second, all there: exit 0" 0 "$RC"; has "--check-second, all there: says ready" "ready" "$OUT"
has "--check-second, all there: the sign-in is the user's to check" "signed in" "$OUT"

# ---- --set-second writes the team-block key (the init walkthrough calls it)
printf 'team:\n  seat:             Orca\n  siblings:         2\n\nText after the block.\n' > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
run -- --set-second me@tower; eq "--set-second: exit 0" 0 "$RC"
run -- --second-host; eq "--set-second: the key is read back" "me@tower" "$OUT"
has "--set-second: the key sits inside the block" "  siblings:         2
  second_host:      me@tower

Text after the block." "$(cat "$SB/repo/docs/orchestration/ORCHESTRATION.md")"
run -- --set-second you@nas; run -- --second-host; eq "--set-second again: the key is replaced" "you@nas" "$OUT"
eq "--set-second again: one key line" 1 "$(grep -c second_host "$SB/repo/docs/orchestration/ORCHESTRATION.md")"
run -- --set-second "-oProxyCommand=x"; eq "--set-second with a bad target: exit 64" 64 "$RC"
# a comment line inside the block does not end it; second_repo with ~ is the far home folder
printf 'team:\n  seat:             Orca\n  # the machines\n  second_host:      me@tower\n  second_repo:      ~/work/proj\n' > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
run -- --second-host; eq "a key after a comment line is read" "me@tower" "$OUT"
run -- --second-repo; eq "second_repo with ~ becomes the far home folder" '$HOME/work/proj' "$OUT"
run -- --set-second you@nas; eq "--set-second past a comment line: one key line" 1 "$(grep -c second_host "$SB/repo/docs/orchestration/ORCHESTRATION.md")"
run -- --second-host; eq "--set-second past a comment line: replaced" "you@nas" "$OUT"
rm -f "$SB/repo/docs/orchestration/ORCHESTRATION.md"
run -- --set-second me@tower; eq "--set-second with no team file: exit 1" 1 "$RC"
has "--set-second with no team file: says to run the init" "init" "$ERR"

# ---- CPU as a percent of the machine's total compute (its BUSY share from /proc/stat), not the load average
# second_busy <busy %> <load1> <cores> <total kB> <avail kB>: a second machine whose kit reads the busy share
second_busy() { printf '{"ok": true, "busy": %s, "load": %s, "cores": %s, "mem_total_kb": %s, "mem_avail_kb": %s, "sessions": 0}\n' "$1" "$2" "$3" "$4" "$5" > "$SB/second.json"; }
# the load average says here is idle (0.40 on 8 cores) but the CPU is 80% busy: the busy share decides
fresh; mkproc "$SB/proc" 0.40 8 $((32 * GB)) $((20 * GB)); second_busy 10 3.00 8 $((32 * GB)) $((20 * GB))
run $H WTR_BUSY_PCT=80 -- session
has "busy share decides, not the load: second" "where-to-run: second (" "$OUT"
has "the reason prints CPU percent" "CPU: here 80%, second 10%" "$OUT"
run $H WTR_BUSY_PCT=80 -- session --on here
eq "--on the machine 70 points busier: exit 3" 3 "$RC"; has "the refusal names both percents" "CPU 80% against 10%" "$OUT$ERR"
fresh; second_busy 40 0.10 8 $((32 * GB)) $((20 * GB))
run $H WTR_BUSY_PCT=60 -- session --on here
eq "--on a machine 20 points busier (under the 25-point gap): exit 0" 0 "$RC"
fresh; second_busy 10 0.10 8 $((32 * GB)) $((20 * GB))
run $H WTR_BUSY_PCT=45 -- session --on here
eq "--on a machine under 50% busy is never refused: exit 0" 0 "$RC"
# tasks waiting on the disk raise the load, not the busy share: load 30 on 8 cores at 5% busy is a quiet machine
fresh; mkproc "$SB/proc" 30.00 8 $((32 * GB)) $((20 * GB)); second_busy 20 1.00 8 $((32 * GB)) $((20 * GB))
run $H WTR_BUSY_PCT=5 -- session --on here
eq "a high load with a low busy share is not busy: exit 0" 0 "$RC"
# an older kit on the second machine sends no busy figure: its load a core is the fallback, and the answer still comes
fresh; mkproc "$SB/proc" 0.40 8 $((32 * GB)) $((20 * GB)); second 0.80 8 $((32 * GB)) $((20 * GB))
run $H WTR_BUSY_PCT=90 -- session
has "a second machine with no busy figure: its load a core is compared" "where-to-run: second (" "$OUT"
has "a second machine with no busy figure: says load a core" "second load a core 0.10" "$OUT"
# noted launches count in the decision but are never printed as CPU: 100% busy reads 100%, not more
fresh; mkproc "$SB/proc" 0.40 8 $((32 * GB)) $((20 * GB))
run WTR_NOW=4000 -- note session here; run WTR_NOW=4001 -- note gate here
run WTR_BUSY_PCT=100 WTR_NOW=4002 -- --status
has "--status prints CPU percent" "here   CPU 100%" "$OUT"; hasnt "a figure over 100% is never printed" "125%" "$OUT"
has "--status names the noted launches in words" "noted: 1 gate, 1 session" "$OUT"
# a full machine with a queue says how many tasks wait for a core
fresh; mkproc "$SB/proc" 20.00 8 $((32 * GB)) $((20 * GB)); printf '20.00 0.00 0.00 20/300 999\n' > "$SB/proc/loadavg"
run WTR_BUSY_PCT=95 -- --status
has "--status: a full machine with a queue" "CPU 95%, 12 tasks wait" "$OUT"
# the reading itself: /proc/stat against the last read kept in the state folder (no sleep when it is 2 to 60 s old)
fresh; mkproc "$SB/proc" 0.40 8 $((32 * GB)) $((20 * GB))
printf 'cpu  1150 0 0 750 100 0 0 0\ncpu0 1 1 1 1 1\n' > "$SB/proc/stat"
printf '{"ts": 990, "total": 1000, "idle": 600}\n' > "$SB/rt/busy-window.json"
run WTR_NOW=1000 -- --probe
has "--probe: busy from /proc/stat over the kept window (dt 1000, idle 250: 75%)" '"busy": 75.0' "$OUT"
has "the new read is kept for the next call" '"total": 2000' "$(cat "$SB/rt/busy-window.json")"
run WTR_NOW=1001 -- --probe
has "a read under 2 s old gives its figure again" '"busy": 75.0' "$OUT"
printf '{"ts": 100, "total": 1000, "idle": 600}\n' > "$SB/rt/busy-window.json"
run WTR_NOW=1000 WTR_BUSY_WINDOW=0 -- --probe
has "a kept read over 60 s old is not a window (counters did not move: no figure)" '"busy": null' "$OUT"
fresh; mkproc "$SB/proc" 0.40 8 $((32 * GB)) $((20 * GB))
run WTR_BUSY_WINDOW=0 -- --probe
has "no /proc/stat: no busy figure, the load rule stays" '"busy": null' "$OUT"
fresh; mkproc "$SB/proc" 0.40 8 $((32 * GB)) $((20 * GB)); printf 'cpu  1150 0 0 750 100 0 0 0\n' > "$SB/proc/stat"
printf '{"ts": 990, "total": 1000, "idle": 600}\n' > "$SB/rt/busy-window.json"
run WTR_DRY=1 WTR_DIR="$SB/rt" WTR_NOW=1000 -- --probe
eq "WTR_DRY: the kept read is not rewritten" '{"ts": 990, "total": 1000, "idle": 600}' "$(cat "$SB/rt/busy-window.json")"

# ---- usage
run -- nonsense; eq "an unknown kind: exit 64" 64 "$RC"
run -- ; eq "no argument: exit 64" 64 "$RC"
run -- session --on mars; eq "an unknown machine: exit 64" 64 "$RC"

echo "where-to-run: $pass passed, $fail failed"; [ "$fail" -eq 0 ]
