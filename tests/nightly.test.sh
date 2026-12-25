#!/usr/bin/env bash
# Tests for scripts/nightly-main.sh (the nightly full run on main) and scripts/nightly-schedule.sh (the cron entry).
# Run: bash tests/nightly.test.sh
# Safety: every repo is a throwaway under mktemp; HOME and the kit's nightly folder are temp; `crontab` is a fake on PATH that
# keeps its table in a temp file; no network.
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NM="$ROOT/scripts/nightly-main.sh"; NS="$ROOT/scripts/nightly-schedule.sh"
pass=0; fail=0; SANDBOXES=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local d; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }

# sandbox <seat_merge block lines>: SB/origin.git, SB/repo (the project's main checkout, on main), SB/home, SB/bin (fake crontab).
sandbox() {
  SB="$(mktemp -d)"; SANDBOXES+=("$SB"); mkdir -p "$SB/home" "$SB/bin" "$SB/nl"
  git init -q --bare -b main "$SB/origin.git"
  git clone -q "$SB/origin.git" "$SB/repo" 2>/dev/null; G -C "$SB/repo" checkout -q -b main
  mkdir -p "$SB/repo/docs/orchestration"
  { echo "seat_merge:"; printf '%s\n' "$1"; } > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
  echo base > "$SB/repo/f.txt"
  G -C "$SB/repo" add -A; G -C "$SB/repo" commit -q -m seed; G -C "$SB/repo" push -q origin main
  SHA10=$(git -C "$SB/repo" rev-parse --short=10 HEAD)
  cat > "$SB/bin/crontab" <<'FAKE'
#!/usr/bin/env bash
t="${FAKE_CRONTAB_FILE:?}"
case "${1:-}" in -l) [ -n "${FAKE_CRONTAB_FAIL:-}" ] && { echo "crontab: error reading the spool" >&2; exit 1; }; [ -n "${FAKE_CRONTAB_WARN:-}" ] && echo "crontab: warning: spool is slow today" >&2; [ -f "$t" ] && { cat "$t"; exit 0; }; echo "no crontab for test" >&2; exit 1 ;; -) cat > "$t" ;; *) exit 2 ;; esac
FAKE
  chmod +x "$SB/bin/crontab"
}
nm() {  # env pairs... -- args...  -> RC OUT ERR
  local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  RC=0
  env HOME="$SB/home" PATH="$SB/bin:$PATH" KIT_NIGHTLY_DIR="$SB/nl" FAKE_CRONTAB_FILE="$SB/cron.tab" "${envs[@]}" bash "$NM" --repo "$SB/repo" "$@" >"$SB/out" 2>"$SB/err" </dev/null || RC=$?
  OUT="$(cat "$SB/out")"; ERR="$(cat "$SB/err")"
  REPORT=$(ls "$SB"/nl/*/reports/*.txt 2>/dev/null | head -n1); REP="$( [ -n "$REPORT" ] && cat "$REPORT" )"
}
ns() {  # args... -> RC OUT ERR
  RC=0
  env HOME="$SB/home" PATH="$SB/bin:$PATH" KIT_NIGHTLY_DIR="$SB/nl" FAKE_CRONTAB_FILE="$SB/cron.tab" bash "$NS" "$@" >"$SB/out" 2>"$SB/err" </dev/null || RC=$?
  OUT="$(cat "$SB/out")"; ERR="$(cat "$SB/err")"
}

# ---- nightly-main: green
sandbox '  check: unit | * | echo unit ok
  check: full gate [slow] | * | echo gate ok'
nm --
eq "M1 exit 0" 0 "$RC"; has "M1 report path in output" "report:" "$OUT"
has "M1 report header names the sha" "main @ $SHA10" "$REP"; has "M1 verdict GREEN" "verdict: GREEN" "$REP"; hasnt "M1 no RED lines" "RED " "$REP"
eq "M1 file named date-sha" 1 "$(ls "$SB"/nl/*/reports/ | grep -c "^$(date +%Y-%m-%d)-$SHA10.txt$")"
eq "M1 latest.txt is the report" "$REP" "$(cat "$SB"/nl/*/latest.txt)"
tree=$(ls -d "$SB"/nl/*/tree); eq "M1 the tree is detached at origin/main" "$(git -C "$SB/repo" rev-parse HEAD)" "$(git -C "$tree" rev-parse HEAD)"
eq "M1 the project checkout is untouched" "main" "$(git -C "$SB/repo" symbolic-ref --short HEAD)"

# ---- red: both checks run (keep going), one RED line each, exit 1
sandbox '  check: unit | * | echo "FAIL unit.test > case one"; exit 3
  check: full gate [slow] | * | echo noise; echo "  FAIL  a.test > b"; exit 1'
nm --
eq "M2 exit 1" 1 "$RC"; has "M2 verdict RED" "verdict: RED (2 of 2 checks red)" "$REP"
has "M2 unit line" "RED unit (exit 3): FAIL unit.test > case one" "$REP"; has "M2 gate line" "RED full gate (exit 1): FAIL  a.test > b" "$REP"
has "M2 evidence folder named" "evidence:" "$REP"

# ---- a fix lands: a new origin/main sha runs again and goes green
G -C "$SB/repo" pull -q --rebase origin main
sed -i 's/exit 3/true/; s/exit 1/true/' "$SB/repo/docs/orchestration/ORCHESTRATION.md"; G -C "$SB/repo" commit -qam fix; G -C "$SB/repo" push -q origin main
rm -rf "$SB"/nl/*/reports; nm --
eq "M3 exit 0 after the fix" 0 "$RC"; has "M3 GREEN" "verdict: GREEN" "$REP"

# ---- a check that hangs is stopped and reported
sandbox '  check: slow one [slow] | * | sleep 30'
nm NIGHTLY_CHECK_TIMEOUT_S=1 --
eq "M4 exit 1" 1 "$RC"; has "M4 names the timeout" "RED slow one" "$REP"; has "M4 says timed out" "timed out" "$REP"

# ---- harness faults exit 2
sandbox '  format_cmd: true'
nm --
eq "M5 no checks = exit 2" 2 "$RC"; has "M5 says what to do" "[slow]" "$ERR"
sandbox '  check: unit | * | true'
echo dirty > "$SB/repo/untracked.txt"; nm --; eq "M6 first run fine with a dirty PROJECT checkout" 0 "$RC"
tree=$(ls -d "$SB"/nl/*/tree); echo dirty >> "$tree/f.txt"; rm -rf "$SB"/nl/*/reports; nm --
eq "M7 a dirty nightly tree = exit 2" 2 "$RC"; has "M7 says dirty" "not clean" "$ERR"
sandbox '  check: unit | * | true'
RC=0; env HOME="$SB/home" KIT_NIGHTLY_DIR="$SB/nl" bash "$NM" --repo "$SB/nowhere" >/dev/null 2>&1 </dev/null || RC=$?; eq "M8 not a repo = exit 2" 2 "$RC"

# ---- install_cmd runs first; a failed install is a RED line
sandbox '  install_cmd: test -f f.txt && touch installed.flag
  check: unit | * | test -f installed.flag'
nm --; eq "M9 install ran before the check" 0 "$RC"
sandbox '  install_cmd: exit 4
  check: unit | * | true'
nm --; eq "M10 failed install = exit 1" 1 "$RC"; has "M10 RED install" "RED install (exit 4)" "$REP"

# ---- nightly-schedule
sandbox '  check: unit | * | true'
ns status --repo "$SB/repo"; eq "C1 not scheduled = exit 1" 1 "$RC"; has "C1 says so" "not scheduled" "$OUT"
ns install --repo "$SB/repo"; eq "C2 dry install exit 0" 0 "$RC"; has "C2 prints the cron line" "nightly-main.sh" "$OUT"; has "C2 says how to apply" "--apply" "$OUT"; [ ! -f "$SB/cron.tab" ] && ok || bad "C2 a dry install wrote the crontab"
ns install --repo "$SB/repo" --apply; eq "C3 apply exit 0" 0 "$RC"; has "C3 cron table has the entry" "nightly-main.sh" "$(cat "$SB/cron.tab")"
eq "C3 default time 03:15" 1 "$(grep -c '^15 3 \* \* \* ' "$SB/cron.tab")"
ns status --repo "$SB/repo"; eq "C4 scheduled = exit 0" 0 "$RC"; has "C4 says scheduled" "scheduled" "$OUT"
ns status --repo "$SB/repo" --quiet; eq "C4 quiet exit 0" 0 "$RC"; eq "C4 quiet prints nothing" "" "$OUT"
ns install --repo "$SB/repo" --apply --hour 4 --minute 5; eq "C5 reinstall exit 0" 0 "$RC"
eq "C5 still ONE entry" 1 "$(grep -c 'orcastration-kit-nightly' "$SB/cron.tab")"; eq "C5 new time" 1 "$(grep -c '^5 4 \* \* \* ' "$SB/cron.tab")"
echo '0 1 * * * echo mine' >> "$SB/cron.tab"; ns remove --repo "$SB/repo"; eq "C6 remove exit 0" 0 "$RC"
hasnt "C6 entry gone" "orcastration-kit-nightly" "$(cat "$SB/cron.tab")"; has "C6 other entries stay" "echo mine" "$(cat "$SB/cron.tab")"
ns status --repo "$SB/repo"; eq "C6 status exit 1 after remove" 1 "$RC"
ns install --repo "$SB/repo" --hour 25; eq "C7 bad hour = exit 2" 2 "$RC"
KIT_CRONTAB_CMD=/nonexistent/crontab ns install --repo "$SB/repo" --apply; eq "C8 no crontab binary + --apply = exit 2" 2 "$RC"; has "C8 says so" "crontab" "$ERR"
KIT_CRONTAB_CMD=/nonexistent/crontab ns status --repo "$SB/repo"; eq "C8 status without crontab = exit 1" 1 "$RC"

# ---- review round: the tag is matched as the EXACT end of a line (a project whose path is a prefix of another's)
sandbox '  check: unit | * | true'
git clone -q "$SB/origin.git" "$SB/repo2" 2>/dev/null
ns install --repo "$SB/repo2" --apply; eq "C9 install the longer path" 0 "$RC"
ns status --repo "$SB/repo"; eq "C9 the shorter path is NOT scheduled by its longer sibling" 1 "$RC"
ns install --repo "$SB/repo" --apply; eq "C10 install the shorter path" 0 "$RC"
eq "C10 install kept the other project's line (two lines)" 2 "$(grep -c 'orcastration-kit-nightly' "$SB/cron.tab")"
ns remove --repo "$SB/repo"; eq "C11 remove the shorter path" 0 "$RC"
eq "C11 the longer path's line stays" 1 "$(grep -c "orcastration-kit-nightly $SB/repo2\$" "$SB/cron.tab")"
ns status --repo "$SB/repo2"; eq "C11 the longer path is still scheduled" 0 "$RC"
ns status --repo "$SB/repo"; eq "C11 the shorter path is not" 1 "$RC"
# a failed crontab read is NOT an empty table: nothing is written
sandbox '  check: unit | * | true'
printf '%s\n' '0 1 * * * echo mine' > "$SB/cron.tab"; cp "$SB/cron.tab" "$SB/cron.before"
FAKE_CRONTAB_FAIL=1 ns install --repo "$SB/repo" --apply; eq "C12 a failed read refuses install" 2 "$RC"; has "C12 says why" "could not read" "$ERR"
eq "C12 the table is untouched" "$(cat "$SB/cron.before")" "$(cat "$SB/cron.tab")"
FAKE_CRONTAB_FAIL=1 ns remove --repo "$SB/repo"; eq "C13 a failed read refuses remove" 2 "$RC"; eq "C13 the table is untouched" "$(cat "$SB/cron.before")" "$(cat "$SB/cron.tab")"
FAKE_CRONTAB_FAIL=1 ns status --repo "$SB/repo"; eq "C14 status on a failed read = exit 1" 1 "$RC"
# cron reads % as a newline: a project path with % is refused
sandbox '  check: unit | * | true'
git clone -q "$SB/origin.git" "$SB/p%q" 2>/dev/null
ns install --repo "$SB/p%q" --apply; eq "C15 a % in the path = exit 2" 2 "$RC"; has "C15 says %" "%" "$ERR"; [ ! -f "$SB/cron.tab" ] && ok || bad "C15 wrote the crontab"

# ---- review round: a harness fault writes a FAULT report to latest.txt (an old GREEN must not stay)
sandbox '  check: unit | * | true'
nm --; eq "X1 green first" 0 "$RC"; has "X1 latest GREEN" "verdict: GREEN" "$(cat "$SB"/nl/*/latest.txt)"
tree=$(ls -d "$SB"/nl/*/tree); echo dirty >> "$tree/f.txt"; nm --; eq "X2 dirty tree = exit 2" 2 "$RC"
has "X2 latest is now a FAULT" "verdict: FAULT" "$(cat "$SB"/nl/*/latest.txt)"; has "X2 names the cause" "not clean" "$(cat "$SB"/nl/*/latest.txt)"
git -C "$tree" checkout -q -- f.txt; git -C "$SB/repo" remote set-url origin "$SB/gone.git"; nm --; eq "X3 fetch failure = exit 2" 2 "$RC"
has "X3 latest is a FAULT" "verdict: FAULT" "$(cat "$SB"/nl/*/latest.txt)"
sandbox '  format_cmd: true'; nm --; eq "X4 no checks = exit 2" 2 "$RC"; has "X4 latest is a FAULT" "verdict: FAULT" "$(cat "$SB"/nl/*/latest.txt)"
# blank-only check lines are no checks
sandbox '  check: unit | * | true'; nm SEAT_MERGE_CHECKS=$'\n   \n' --; eq "X5 only blank check lines = exit 2" 2 "$RC"
# the latest subcommand: path, age, verdict
sandbox '  check: unit | * | true'
ns latest --repo "$SB/repo"; eq "X6 no report yet = exit 1" 1 "$RC"
nm --; ns latest --repo "$SB/repo"; eq "X7 latest exit 0" 0 "$RC"; has "X7 verdict" "GREEN" "$OUT"
ns latest --repo "$SB/repo" --path; has "X7 --path prints the file" "latest.txt" "$OUT"

# ---- delta round
# a backslash in the project path: the tag reaches awk as data, never as escapes
sandbox '  check: unit | * | true'
git clone -q "$SB/origin.git" "$SB/re\\po" 2>/dev/null
ns install --repo "$SB/re\\po" --apply; eq "B1 install" 0 "$RC"; ns install --repo "$SB/re\\po" --apply; eq "B1 second install" 0 "$RC"
eq "B1 ONE line after two installs" 1 "$(grep -c 'orcastration-kit-nightly' "$SB/cron.tab")"
ns status --repo "$SB/re\\po"; eq "B2 status sees it" 0 "$RC"
ns remove --repo "$SB/re\\po"; eq "B3 remove removes it" 0 "$RC"; eq "B3 no kit line left" 0 "$(grep -c 'orcastration-kit-nightly' "$SB/cron.tab")"
# a stderr warning on a SUCCESSFUL crontab read is not a line of the table
sandbox '  check: unit | * | true'
printf '%s\n' '0 1 * * * echo mine' > "$SB/cron.tab"
FAKE_CRONTAB_WARN=1 ns install --repo "$SB/repo" --apply; eq "W1 install exit 0" 0 "$RC"
hasnt "W1 the warning is not in the table" "spool is slow" "$(cat "$SB/cron.tab")"; has "W1 the user's line is kept" "echo mine" "$(cat "$SB/cron.tab")"
# status prints its OWN time, not a longer sibling's
sandbox '  check: unit | * | true'
git clone -q "$SB/origin.git" "$SB/repo2" 2>/dev/null
ns install --repo "$SB/repo2" --apply --hour 4 --minute 5; ns install --repo "$SB/repo" --apply
ns status --repo "$SB/repo"; has "S1 the shorter path shows its own time" "3:15" "$OUT"; hasnt "S1 not the sibling's time" "4:5" "$OUT"
# `latest` creates nothing (a fresh HOME stays empty), and exits 1 with no report
sandbox '  check: unit | * | true'
RC=0; env HOME="$SB/home" PATH="$SB/bin:$PATH" bash "$NS" latest --repo "$SB/repo" >"$SB/out" 2>&1 </dev/null || RC=$?
eq "L1 no report = exit 1" 1 "$RC"; [ -z "$(ls -A "$SB/home")" ] && ok || bad "L1 latest created something under HOME: $(ls -A "$SB/home")"
# install stamps the schedule time; remove deletes the stamp; latest with a stamp and no report says NONE with the age since the stamp
sandbox '  check: unit | * | true'
ns install --repo "$SB/repo" --apply; stamp=$(dirname "$(ns latest --repo "$SB/repo" --path; echo "$OUT")")
lf=$(bash -c 'cd "$1" && env HOME="$2" KIT_NIGHTLY_DIR="$3" PATH="$4" bash "$5" latest --repo "$1" --path' _ "$SB/repo" "$SB/home" "$SB/nl" "$SB/bin:$PATH" "$NS"); st="$(dirname "$lf")/scheduled"
[ -f "$st" ] && ok || bad "L2 install wrote no schedule stamp ($st)"
touch -d '40 hours ago' "$st"; ns latest --repo "$SB/repo"; eq "L2 stamp, no report = exit 0" 0 "$RC"; has "L2 says NONE" "verdict: NONE" "$OUT"
ns remove --repo "$SB/repo"; [ ! -e "$st" ] && ok || bad "L3 remove left the stamp"


# ---- port round (0.23.0): run order, REPEAT, NOT RUN lines, a stopped run, a run that died, a stale tree registration
nmbg() {  # env pairs... -- : starts nightly-main in the background; NMPID
  local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  env HOME="$SB/home" PATH="$SB/bin:$PATH" KIT_NIGHTLY_DIR="$SB/nl" FAKE_CRONTAB_FILE="$SB/cron.tab" "${envs[@]}" bash "$NM" --repo "$SB/repo" >"$SB/out" 2>"$SB/err" </dev/null &
  NMPID=$!
}
waitfile() { local i; for i in $(seq 1 100); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
newest_report() { ls -t "$SB"/nl/*/reports/*.txt 2>/dev/null | head -n1; }
# R1: last run's reds go first, then its NOT RUN checks, then the rest (each group in config order); the report says why
sandbox '  check: alpha | * | echo alpha >> "$ORDER_LOG"
  check: beta | * | echo beta >> "$ORDER_LOG"; exit 1
  check: gamma | * | echo gamma >> "$ORDER_LOG"'
nm ORDER_LOG="$SB/order1" --; eq "R1 first run order is config order" "alpha beta gamma" "$(tr '\n' ' ' <"$SB/order1" | sed 's/ $//')"
nm ORDER_LOG="$SB/order2" --; eq "R1 the red check goes first next run" "beta alpha gamma" "$(tr '\n' ' ' <"$SB/order2" | sed 's/ $//')"
has "R1 the report says why" "order: 1 check(s) red in the last report went first" "$(cat "$(newest_report)")"
# R2: a red seen on the runs before is marked REPEAT with its count
has "R2 second red run is a REPEAT" "REPEAT (red 2 runs in a row)" "$(cat "$(newest_report)")"
nm ORDER_LOG="$SB/order3" --; has "R2 third run counts 3" "REPEAT (red 3 runs in a row)" "$(cat "$(newest_report)")"
# R3: a failed install lists every check it kept from running as NOT RUN, and the verdict counts them
sandbox '  install_cmd: exit 4
  check: unit | * | true
  check: e2e | * | true'
nm --; eq "R3 exit 1" 1 "$RC"; has "R3 NOT RUN unit" "NOT RUN unit (the install failed)" "$REP"; has "R3 NOT RUN e2e" "NOT RUN e2e (the install failed)" "$REP"
has "R3 verdict counts the not-run checks" "verdict: RED (1 of 3 checks red, 2 not run)" "$REP"
# R4: a TERM during a check: the check is stopped, the report is still written (STOPPED, what ran, what did not), exit 2
sandbox '  check: first | * | true
  check: hang | * | echo $$ > "$HANG_MARK.tmp"; mv "$HANG_MARK.tmp" "$HANG_MARK"; sleep 60 && touch "$HANG_MARK.done"
  check: last | * | true'
nmbg HANG_MARK="$SB/hang" --
if waitfile "$SB/hang"; then ok; else bad "R4 the hanging check never started"; fi
# No clock number: the hung check sleeps a finite 60 s and then writes "$HANG_MARK.done". A stop that waited for the check to end by itself
# returns only after that file exists, so the test goes red (not hangs) when the stop does not end the check.
kill -TERM "$NMPID"; RC=0; wait "$NMPID" || RC=$?
eq "R4 a stopped run exits 2" 2 "$RC"; [ ! -e "$SB/hang.done" ] && ok || bad "R4 the stop waited for the hung check to end by itself"
REP=$(cat "$(newest_report)"); has "R4 verdict STOPPED" "verdict: STOPPED (TERM during 'hang')" "$REP"
has "R4 the stopped check is not run" "NOT RUN hang (stopped)" "$REP"; has "R4 the next check is not run" "NOT RUN last (stopped)" "$REP"
hasnt "R4 the green check is not listed red" "RED first" "$REP"; eq "R4 latest.txt is the STOPPED report" "$REP" "$(cat "$SB"/nl/*/latest.txt)"
hp=$(cat "$SB/hang"); if kill -0 "$hp" 2>/dev/null; then bad "R4 the hanging check (pid $hp) survived the stop"; pkill -KILL -P "$hp"; kill -KILL "$hp"; else ok; fi
# R5: a run that died with no report (SIGKILL) gets a DIED report at the next start, and the new run names it
sandbox '  check: first | * | true
  check: hang | * | [ -e "$SB_HANG_OFF" ] || { echo $$ > "$HANG_MARK.tmp"; mv "$HANG_MARK.tmp" "$HANG_MARK"; sleep 20; }
  check: last | * | true'
nmbg HANG_MARK="$SB/hang" SB_HANG_OFF="$SB/off" --
waitfile "$SB/hang" || bad "R5 the hanging check never started"
kill -KILL "$NMPID"; wait "$NMPID" 2>/dev/null
# the check's own processes live on (a SIGKILL runs no handler): the next run must not be blocked by them (they never hold the lock)
died_name=$(basename "$(ls -d "$SB"/nl/*/reports/*/ | head -n1)")
touch "$SB/off"; G -C "$SB/repo" commit -q --allow-empty -m next; G -C "$SB/repo" push -q origin main
nm SB_HANG_OFF="$SB/off" HANG_MARK="$SB/hang" --
eq "R5 the next run is green" 0 "$RC"
dr="$(ls "$SB"/nl/*/reports/"$died_name".txt 2>/dev/null)"; [ -n "$dr" ] && ok || bad "R5 no DIED report for $died_name"
DREP=$(cat "$dr" 2>/dev/null); has "R5 verdict DIED" "verdict: DIED" "$DREP"; has "R5 what never finished" "NOT RUN hang (the run died)" "$DREP"
has "R5 later checks" "NOT RUN last (the run died)" "$DREP"; hasnt "R5 the check that finished is not listed" "NOT RUN first" "$DREP"
has "R5 the new report names the DIED one" "a DIED report was written for $died_name" "$(cat "$(newest_report)")"
hp=$(cat "$SB/hang" 2>/dev/null); [ -n "$hp" ] && { pkill -KILL -P "$hp" 2>/dev/null; kill -KILL "$hp" 2>/dev/null; }
# R6: a nightly tree folder deleted by hand (git still lists it) is made again, not a fault
sandbox '  check: unit | * | true'
nm --; tree=$(ls -d "$SB"/nl/*/tree); rm -rf "$tree"; nm --
eq "R6 a deleted tree is made again" 0 "$RC"; [ -e "$tree/.git" ] && ok || bad "R6 the tree was not made again"
# R7: a time budget: checks that cannot start in time are NOT RUN, the run is STOPPED
sandbox '  check: slow | * | sleep 2
  check: later | * | true'
nm NIGHTLY_BUDGET_S=1 --; eq "R7 a run over its budget exits 2" 2 "$RC"
has "R7 verdict names the budget" "verdict: STOPPED (the time budget of 1 s ran out" "$REP"; has "R7 the later check is not run" "NOT RUN later (the time budget ran out)" "$REP"

echo "nightly.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
