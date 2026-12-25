#!/usr/bin/env bash
# Tests for scripts/bottleneck-watch.sh: the seat's outlier poll. The process list is a FAKE (BOTTLENECK_PS_FILE) whose pids are
# real idle `sleep` processes started inside the sandbox worktrees, so the script's cwd checks see the right trees. The repo is a
# throwaway (bare origin + clone + worktrees). tmux is a fake script (BOTTLENECK_TMUX). Nothing real is signaled.
# Run: bash tests/bottleneck-watch.test.sh
set -u
unset TMUX TMUX_PANE RECYCLE_TMUX_SESSION   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BW="$ROOT/scripts/bottleneck-watch.sh"
TMP="$(mktemp -d)"
# alive() runs in a command substitution, so the pids are recorded in a file, not an array
cleanup() { for p in $(cat "$TMP/pids" 2>/dev/null); do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
# The nightly report reader (nightly-schedule.sh latest) is a fake: by default a fresh GREEN report, so the other cases judge nothing
# about the nightly. The nightly cases below point BOTTLENECK_NIGHTLY_LATEST at their own fakes. The fast-path state lives in KIT_RUNTIME_DIR.
nl_fake() {  # <file> <exit> <age s> <verdict line> <report body file or "">: a fake `nightly-schedule.sh latest`
  local f=$1 rc=$2 age=$3 v=$4 body=${5:-}
  if [ -n "$body" ]; then printf '#!/usr/bin/env bash\nprintf "%%s\\t%%s\\t%%s\\n" %q %q %q\nexit %s\n' "$age" "$v" "$body" "$rc" > "$f"
  else printf '#!/usr/bin/env bash\nexit %s\n' "$rc" > "$f"; fi
  chmod +x "$f"
}
mkdir -p "$TMP/nl" "$TMP/rt"; printf 'verdict: GREEN (2 checks)\n' > "$TMP/nl/green.txt"
nl_fake "$TMP/nl/latest-green" 0 3600 "verdict: GREEN (2 checks)" "$TMP/nl/green.txt"
export BOTTLENECK_NIGHTLY_LATEST="$TMP/nl/latest-green" KIT_RUNTIME_DIR="$TMP/rt" BOTTLENECK_BOARD_FILE="$TMP/board.md"
: > "$TMP/board.md"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()    { [ "$3" = "$2" ] && ok || bad "$1: want [$2] got [$3]"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
G() { git -c user.email=t@example.com -c user.name=T -c core.hooksPath=/dev/null "$@"; }

# repo: origin.git, MAIN (the clone, on main), a recent merge commit on main, worktree W1 on branch b1 (cut at main's tip)
O="$TMP/origin.git"; M="$TMP/main"
G init -q --bare -b main "$O"; G clone -q "$O" "$M" 2>/dev/null; G -C "$M" checkout -q -b main 2>/dev/null
echo a > "$M/a.txt"; G -C "$M" add a.txt; G -C "$M" commit -q -m seed
G -C "$M" checkout -q -b feat; echo f > "$M/f.txt"; G -C "$M" add f.txt; G -C "$M" commit -q -m feat
G -C "$M" checkout -q main; G -C "$M" merge -q --no-ff feat -m "merge feat"; G -C "$M" push -q origin main
G -C "$M" worktree add -q -b b1 "$TMP/w1" main
alive() {  # <dir>: a real idle process whose cwd is <dir>; prints its pid
  ( cd "$1" && exec sleep 600 ) </dev/null >/dev/null 2>&1 & local p=$!; echo "$p" >> "$TMP/pids"; echo "$p"
}
P_W1="$(alive "$TMP/w1")"; P_OUT="$(alive "$TMP")"
run() {  # <ps lines...> then env in $ENVV: runs the script against the fake list
  printf '%s\n' "$@" > "$TMP/ps.txt"
  (cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE="$TMP/ps.txt" BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=500 BOTTLENECK_TMUX=/nonexistent $ENVV bash "$BW" 2>&1; echo "rc=$?")
}
ENVV="BUDGET_NO_MERGE=100000"
min() { echo $(( $1 * 60 )); }   # minutes → etimes seconds

out="$(run)"; has "an empty list is clean" "bottleneck-watch: 0 outlier(s)" "$out"; has "exit 0" "rc=0" "$out"
has "tmux missing is one warning, not an outlier" "WARNING: tmux not found" "$out"

# ---- seat-merge ----
out="$(run "$P_W1 1 S+ $(min 56) bash scripts/seat-merge.sh b1 $(G -C "$M" rev-parse main)")"
has "a seat-merge past its budget is flagged" "OUTLIER: seat-merge pid $P_W1 (b1) at 56 min, budget 55." "$out"; has "exit 3" "rc=3" "$out"
out="$(run "$P_W1 1 S+ $(min 54) bash scripts/seat-merge.sh b1 $(G -C "$M" rev-parse main)")"; has "inside its budget is quiet" "0 outlier(s)" "$out"
out="$(run "$P_W1 1 S+ $(min 54) /usr/bin/bash /home/u/x/scripts/seat-merge.sh b1 $(G -C "$M" rev-parse main)")"; has "an absolute-path start is read the same" "0 outlier(s)" "$out"
out="$(run "$P_OUT 1 S+ $(min 99) bash scripts/seat-merge.sh b1 $(G -C "$M" rev-parse main)")"; has "a process outside this repo's worktrees is ignored" "0 outlier(s)" "$out"
out="$(run "$P_W1 1 S+ $(min 99) bash scripts/seat-merge.sh trial-x $(G -C "$M" rev-parse main)")"; has "a trial-* replay is not a queue row" "0 outlier(s)" "$out"
out="$(run "$P_W1 1 S+ $(min 99) bash scripts/seat-merge.sh b1 $(G -C "$M" rev-parse main)" "$((P_W1+1)) $P_W1 S $(min 99) bash scripts/seat-merge.sh b1 x")"; has "the child of a merge wrapper is judged once" "bottleneck-watch: 1 outlier(s)" "$out"
# a branch that conflicts with main
G -C "$M" checkout -q -b c1 main~1 2>/dev/null; echo X > "$M/f.txt"; G -C "$M" add f.txt; G -C "$M" commit -q -m clash; CS="$(G -C "$M" rev-parse HEAD)"; G -C "$M" checkout -q main
out="$(run "$P_W1 1 S+ $(min 3) bash scripts/seat-merge.sh c1 $CS")"; has "a merge that conflicts with main is an OUTLIER line (not just text)" "OUTLIER: seat-merge pid $P_W1 (c1, 3 min) conflicts with main on f.txt" "$out"; has "and exits 3" "rc=3" "$out"
out="$(run "$P_W1 1 S+ $(min 3) bash scripts/seat-merge.sh c1 0000000000000000000000000000000000000000")"; has "an unknown sha is a warning, not a verdict" "WARNING: git merge-tree could not judge" "$out"

# ---- gate-throttle: running, queued, stale ----
out="$(run "$P_W1 1 S+ $(min 71) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 71) bash -c gate")"
has "a running gate past its budget is flagged" "OUTLIER: gate pid $P_W1 at 71 min, budget 70" "$out"
out="$(run "$P_W1 1 S+ $(min 5) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 5) bash -c gate")"; has "a young running gate is quiet" "0 outlier(s)" "$out"
out="$(run "$P_W1 1 S+ $(min 71) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 71) sleep 1")"
has "a throttle whose child only sleeps is QUEUED, and an old one is an OUTLIER line" "OUTLIER: 1 gate(s) queued in the throttle; the oldest (pid $P_W1) has waited 71 min, budget 70." "$out"; has "and exits 3" "rc=3" "$out"
out="$(run "$P_W1 1 S+ $(min 5) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 5) sleep 1")"; has "a young queued gate is an info line" "1 gate(s) queued in the throttle; oldest 5 min." "$out"; has "and not an outlier" "0 outlier(s)" "$out"
# stale: a branch whose tip is on main (merged) but not on the first-parent line, in a tree
G -C "$M" worktree add -q -b done1 "$TMP/w2" feat 2>/dev/null; P_W2="$(alive "$TMP/w2")"
out="$(run "$P_W2 1 S+ $(min 5) bash scripts/gate-throttle.sh pnpm gate" "$((P_W2+1)) $P_W2 S $(min 5) bash -c gate")"
has "a gate on a branch already merged into main looks stale" "looks stale: done1 is already on main" "$out"
out="$(run "$P_W1 1 S+ $(min 5) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 5) bash -c gate")"; hasnt "a branch cut at main's tip is not stale" "stale" "$out"
# origin/<branch> moved past the tree's head
G -C "$M" checkout -q -b mv1 main 2>/dev/null; G -C "$M" worktree add -q "$TMP/w3" -b mv2 main 2>/dev/null; echo m > "$TMP/w3/m.txt"; G -C "$TMP/w3" add m.txt; G -C "$TMP/w3" commit -q -m m1
H3="$(G -C "$TMP/w3" rev-parse HEAD)"; echo n > "$TMP/w3/n.txt"; G -C "$TMP/w3" add n.txt; G -C "$TMP/w3" commit -q -m m2; G -C "$TMP/w3" push -q origin mv2; G -C "$TMP/w3" reset -q --hard "$H3"; G -C "$M" checkout -q main
G -C "$M" fetch -q origin; P_W3="$(alive "$TMP/w3")"
out="$(run "$P_W3 1 S+ $(min 5) bash scripts/gate-throttle.sh pnpm gate" "$((P_W3+1)) $P_W3 S $(min 5) bash -c gate")"; has "origin/<branch> past the tree's head looks stale" "looks stale: origin/mv2 moved past it" "$out"

# ---- zombies ----
out="$(run "50 1 T $(min 10) bash scripts/chain1.sh" "51 50 Z 5 [sleep] <defunct>" "52 50 Z 9 [python3] <defunct>")"
has "a poll-sleep zombie is only counted" "1 poll-sleep zombie(s)" "$out"; has "another zombie under a stopped parent is an outlier" "OUTLIER: zombie pid 52" "$out"

# ---- no merge on main ----
out="$(cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=500 BOTTLENECK_TMUX=/nonexistent BUDGET_NO_MERGE=0 bash "$BW" 2>&1; echo "rc=$?")"
sleep 1; out="$(cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=500 BOTTLENECK_TMUX=/nonexistent BUDGET_NO_MERGE=-1 bash "$BW" 2>&1; echo "rc=$?")"
has "no recent merge on main is flagged" "OUTLIER: no merge on main for" "$out"

# ---- permission prompts (fake tmux) ----
FT="$TMP/faketmux"; cat > "$FT" <<'F'
#!/usr/bin/env bash
case "$1" in
  has-session) [ "${FAKE_SESSION:-yes}" = yes ] ;;
  list-panes) printf '%%1\t@1\tSib9\n%%2\t@2\tSib8\n' ;;
  capture-pane) case "$4" in %1) cat "$FAKE_SCREEN1" ;; *) echo "just working" ;; esac ;;
  display-message) echo kit ;;
esac
F
chmod +x "$FT"
printf 'Bash command\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n' > "$TMP/screen1"
runt() { (cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=500 BUDGET_NO_MERGE=100000 BOTTLENECK_TMUX="$FT" RECYCLE_TMUX_SESSION=kit FAKE_SCREEN1="$TMP/screen1" "$@" bash "$BW" 2>&1; echo "rc=$?"); }
out="$(runt)"; has "a pane showing a permission dialog is flagged" "OUTLIER: window 'Sib9' (@1, pane %1) shows a permission prompt" "$out"; hasnt "a quiet pane is not" "Sib8" "$out"; has "it says nothing was sent" "Nothing was sent." "$out"
printf 'the report quotes "Do you want to proceed" in prose only\n' > "$TMP/screen1"
out="$(runt)"; has "prose that quotes the phrase is not a dialog" "0 outlier(s)" "$out"
out="$(runt FAKE_SESSION=no)"; has "no such session: a warning" "WARNING: no tmux session 'kit'" "$out"; has "and no outlier" "0 outlier(s)" "$out"

# ---- disk, fetch, unreadable list ----
out="$(ENVV="BUDGET_NO_MERGE=100000 BOTTLENECK_FREE_GB=3" run | head -3)"; out="$(cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=3 BOTTLENECK_TMUX=/nonexistent BUDGET_NO_MERGE=100000 bash "$BW" 2>&1; echo "rc=$?")"
has "low free space is flagged" "OUTLIER: free space is 3 GB (limit 20 GB)" "$out"
out="$(cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=lots BOTTLENECK_TMUX=/nonexistent BUDGET_NO_MERGE=100000 bash "$BW" 2>&1; echo "rc=$?")"; has "an unreadable free-space value is a warning" "WARNING: free space could not be read" "$out"
out="$(cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE="$TMP/does-not-exist" BOTTLENECK_NO_FETCH=1 BOTTLENECK_TMUX=/nonexistent bash "$BW" 2>&1; echo "rc=$?")"; has "an unreadable process list exits 1" "rc=1" "$out"
out="$(cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_FREE_GB=500 BOTTLENECK_TMUX=/nonexistent BUDGET_NO_MERGE=100000 bash -c 'cd "$1" && git remote set-url origin /nonexistent/x && bash "$2"' _ "$M" "$BW" 2>&1; echo "rc=$?")"
has "a failed fetch is a warning, not a silent judgment" "WARNING: git fetch origin failed" "$out"


# ---- every budget bound, exactly: quiet AT the bound, an OUTLIER one minute past it (default budgets, no override) ----
# A budget shifted by one, or a `-le` turned into `-lt`, turns exactly one of these pairs red.
ENVV="BUDGET_NO_MERGE=100000"
MSHA="$(G -C "$M" rev-parse main)"
bound() {  # <label> <quiet-out> <flagged-out> <want-text>
  has "$1: quiet AT the bound" "0 outlier(s)" "$2"; has "$1: quiet AT the bound exits 0" "rc=0" "$2"
  has "$1: an OUTLIER one minute past" "OUTLIER: $4" "$3"; has "$1: one past exits 3" "rc=3" "$3"
}
bound "seat-merge budget 55" \
  "$(run "$P_W1 1 S+ $(min 55) bash scripts/seat-merge.sh b1 $MSHA")" \
  "$(run "$P_W1 1 S+ $(min 56) bash scripts/seat-merge.sh b1 $MSHA")" "seat-merge pid $P_W1 (b1) at 56 min, budget 55."
bound "running gate budget 70" \
  "$(run "$P_W1 1 S+ $(min 70) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 70) bash -c gate")" \
  "$(run "$P_W1 1 S+ $(min 71) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 71) bash -c gate")" "gate pid $P_W1 at 71 min, budget 70"
bound "queued gate budget 70" \
  "$(run "$P_W1 1 S+ $(min 70) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 70) sleep 1")" \
  "$(run "$P_W1 1 S+ $(min 71) bash scripts/gate-throttle.sh pnpm gate" "$((P_W1+1)) $P_W1 S $(min 71) sleep 1")" "1 gate(s) queued in the throttle; the oldest (pid $P_W1) has waited 71 min, budget 70."
fgb() { (cd "$M" && env BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB="$1" BOTTLENECK_TMUX=/nonexistent BUDGET_NO_MERGE=100000 bash "$BW" 2>&1; echo "rc=$?"); }
bound "free space limit 20 GB" "$(fgb 20)" "$(fgb 19)" "free space is 19 GB (limit 20 GB)."
# no merge on main: a throwaway repo whose only merge commit has a known age (committer date), default budget 90
aged() {  # <seconds old> -> prints the repo dir; origin/main exists, fetch is skipped by the run
  local d="$TMP/aged$1"; rm -rf "$d" "$d.git"; G init -q --bare -b main "$d.git"; G clone -q "$d.git" "$d" 2>/dev/null; G -C "$d" checkout -q -b main 2>/dev/null
  echo a > "$d/a.txt"; G -C "$d" add a.txt; G -C "$d" commit -q -m seed; G -C "$d" checkout -q -b f; echo f > "$d/f.txt"; G -C "$d" add f.txt; G -C "$d" commit -q -m f
  G -C "$d" checkout -q main; GIT_COMMITTER_DATE="@$(( $(date +%s) - $1 )) +0000" G -C "$d" merge -q --no-ff f -m "merge f"; G -C "$d" push -q origin main 2>/dev/null; echo "$d"
}
nom() { (cd "$1" && env BOTTLENECK_REPO="$1" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=500 BOTTLENECK_TMUX=/nonexistent bash "$BW" 2>&1; echo "rc=$?"); }
bound "no-merge clock 90" "$(nom "$(aged 5410)")" "$(nom "$(aged 5470)")" "no merge on main for 91 min, budget 90."

# ---- tmux is bounded: a stopped server must not hang the poll ----
# The proof is the ORDER of events, not a clock (a bound on the poll's seconds is a bound on machine speed). The fake tmux logs "start PID",
# would log "done PID" only after a finite 30 s sleep (so a poll without the bound ends by itself and the test goes red instead of hanging),
# and has its TERM trap on the first line, so a TERM that lands early still ends the call. A `timeout` shim first on PATH logs the seconds
# it was given and then runs the real one: every limit must be BOTTLENECK_TMUX_TIMEOUT (1), with no clock. Counts compare with >=, never ==,
# because a TERM can land before the fake writes "start". The outer `timeout 120` is only a backstop, never a pass criterion.
HBIN="$TMP/hbin"; mkdir -p "$HBIN"; HLOG="$TMP/hang.log"; HTO="$TMP/hang.timeout"; HPIDS="$TMP/hang.pids"
printf '#!/usr/bin/env bash\necho "$*" >> "$HANG_TO"\nexec "%s" "$@"\n' "$(command -v timeout)" > "$HBIN/timeout"; chmod +x "$HBIN/timeout"
hang_proof() {  # <label> <the fake tmux> <the tmux subcommand that hangs>
  local fake="$2" out nstart ndone nunkilled=0 orphans=0 w hp sp
  : > "$HLOG"; : > "$HTO"; : > "$HPIDS"
  out="$(cd "$M" && timeout 120 env PATH="$HBIN:$PATH" HANG_LOG="$HLOG" HANG_TO="$HTO" HANG_PIDS="$HPIDS" BOTTLENECK_REPO="$M" BOTTLENECK_PS_FILE=/dev/null BOTTLENECK_NO_FETCH=1 BOTTLENECK_FREE_GB=500 BUDGET_NO_MERGE=100000 BOTTLENECK_TMUX="$fake" BOTTLENECK_TMUX_TIMEOUT=1 RECYCLE_TMUX_SESSION=kit bash "$BW" 2>&1; echo "rc=$?")"
  nstart="$(grep -c '^start ' "$HLOG")"; ndone="$(grep -c '^done ' "$HLOG")"
  while read -r w hp; do [ "$w" = start ] && { grep -qx "term $hp" "$HLOG" || nunkilled=$((nunkilled+1)); }; done < "$HLOG"
  # The shim logs a call BEFORE it starts tmux, so this needs no "start" line: a TERM that lands before the fake writes one cannot redden it.
  [ "$(grep -cF " $fake $3" "$HTO")" -ge 1 ] && ok || bad "$1: the poll never called the hanging subcommand '$3' (shim lines=0)"
  eq "$1: every hung call was killed by the poll's timeout (a term line for each start)" 0 "$nunkilled"
  eq "$1: no hung call ran to its end" 0 "$ndone"
  eq "$1: every tmux call got the bound BOTTLENECK_TMUX_TIMEOUT (1 s, after the -k 1 grace)" 0 "$(grep -F " $fake " "$HTO" | awk '$1 != "-k" || $2 != 1 || $3 != 1' | grep -c .)"
  [ "$(grep -cF " $fake " "$HTO")" -ge "$nstart" ] && ok || bad "$1: fewer limits logged ($(grep -cF " $fake " "$HTO")) than calls started ($nstart)"
  while read -r sp; do kill -0 "$sp" 2>/dev/null && orphans=$((orphans+1)); done < "$HPIDS"
  eq "$1: a killed hung call leaves no sleep behind" 0 "$orphans"
  HANG_OUT="$out"
}
SLOW="$TMP/slowtmux"
cat > "$SLOW" <<'F'
#!/usr/bin/env bash
sp=
trap 'echo "term $$" >> "$HANG_LOG"; [ -n "$sp" ] && kill "$sp" 2>/dev/null; exit 143' TERM
echo "start $$" >> "$HANG_LOG"
sleep 30 & sp=$!; echo "$sp" >> "$HANG_PIDS"
wait "$sp"; echo "done $$" >> "$HANG_LOG"
F
chmod +x "$SLOW"
hang_proof "a hung tmux" "$SLOW" has-session; out="$HANG_OUT"
has "a hung tmux: one warning that names the timeout" "WARNING: tmux did not answer within 1s" "$out"; has "a hung tmux is no outlier and exit 0" "rc=0" "$out"
# a server that answers has-session and list-panes but hangs on capture-pane (one pane stuck): the poll still ends
HANG="$TMP/hangtmux"; cat > "$HANG" <<'F'
#!/usr/bin/env bash
sp=
trap 'echo "term $$" >> "$HANG_LOG"; [ -n "$sp" ] && kill "$sp" 2>/dev/null; exit 143' TERM
case "$1" in
  has-session) exit 0 ;;
  list-panes) printf '%%1\t@1\tSib9\n' ;;
  capture-pane) echo "start $$" >> "$HANG_LOG"; sleep 30 & sp=$!; echo "$sp" >> "$HANG_PIDS"; wait "$sp"; echo "done $$" >> "$HANG_LOG" ;;
esac
F
chmod +x "$HANG"
hang_proof "a hung capture-pane" "$HANG" capture-pane; out="$HANG_OUT"
has "a hung capture-pane: the poll still finishes clean" "0 outlier(s)" "$out"


# ---- the nightly report, judged while the fast path is ON (its full checks run only at night)
printf 'nightly full run · main @ abcdef1234\nverdict: RED (1 of 2 checks red)\nRED full gate (exit 1): FAIL a.test > b\nevidence: /x/reports/2026-12-18-abcdef1234\n' > "$TMP/nl/red.txt"
nl_fake "$TMP/nl/latest-red" 0 3600 "verdict: RED (1 of 2 checks red)" "$TMP/nl/red.txt"
nl_fake "$TMP/nl/latest-old" 0 $((31 * 3600)) "verdict: GREEN (2 checks)" "$TMP/nl/green.txt"
nl_fake "$TMP/nl/latest-none" 1 0 "" ""
out="$(run)"; has "N0 a fresh GREEN nightly is quiet" "0 outlier(s)" "$out"
ENVV="BUDGET_NO_MERGE=100000 BOTTLENECK_NIGHTLY_LATEST=$TMP/nl/latest-red"
out="$(run)"; has "N1 a RED nightly no row names is an OUTLIER" "OUTLIER: the newest nightly report (2026-12-18-abcdef1234) says RED (1 of 2 checks red)" "$out"
has "N1 it shows the red line" "RED full gate (exit 1)" "$out"; has "N1 exit 3" "rc=3" "$out"
echo "| S3-4 | fix the nightly red 2026-12-18-abcdef1234 | OPEN |" > "$TMP/board.md"
out="$(run)"; has "N2 a board row that names the report silences it" "0 outlier(s)" "$out"; : > "$TMP/board.md"
ENVV="BUDGET_NO_MERGE=100000 BOTTLENECK_NIGHTLY_LATEST=$TMP/nl/latest-old"
out="$(run)"; has "N3 a report older than 30 h is an OUTLIER" "OUTLIER: the newest nightly report ended 31 h ago (budget 30 h)" "$out"
ENVV="BUDGET_NO_MERGE=100000 BUDGET_NIGHTLY_H=40 BOTTLENECK_NIGHTLY_LATEST=$TMP/nl/latest-old"
out="$(run)"; has "N3 the budget is an env value" "0 outlier(s)" "$out"
ENVV="BUDGET_NO_MERGE=100000 BOTTLENECK_NIGHTLY_LATEST=$TMP/nl/latest-none"
out="$(run)"; has "N4 no nightly report and none scheduled is an OUTLIER" "OUTLIER: the fast path is ON and this project has no nightly report" "$out"
printf 'strict since 2026-12-18 10:00:00\n' > "$TMP/rt/fast-path"
ENVV="BUDGET_NO_MERGE=100000 BOTTLENECK_NIGHTLY_LATEST=$TMP/nl/latest-red"
out="$(run)"; has "N5 strict mode: the nightly is not judged" "0 outlier(s)" "$out"; rm -f "$TMP/rt/fast-path"
ENVV="BUDGET_NO_MERGE=100000"

echo "bottleneck-watch: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
