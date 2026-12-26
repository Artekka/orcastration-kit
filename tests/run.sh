#!/usr/bin/env bash
# Run every kit test script: bash tests/run.sh   (no network; needs bash, git, awk; python3 for ctx tests)
cd "$(dirname "$0")" || exit 1
rc=0
# KIT_TEST_ONLY / KIT_TEST_SKIP: test file names (space separated) to run only / to leave out. Unset = every file, as always. CI runs
# the suite as two parallel jobs this way. A selection that would run nothing never gives a green empty run: a name that matches no
# test file, holds a "/" or a glob character, or a selection that leaves zero files, stops the run with exit 2. A leading ./ is the same file.
set -f   # no glob expansion of the names below
only=" "; skip=" "
for v in KIT_TEST_ONLY KIT_TEST_SKIP; do
  for n in ${!v:-}; do
    n="${n#./}"
    case "$n" in */*|*[\*\?\[]*) echo "run.sh: $v names a path or a pattern, not a test file name: $n (give the bare file name, for example recycle-safety.test.sh)" >&2; exit 2 ;; esac
    [ -f "./$n" ] || { echo "run.sh: $v names no test file: $n" >&2; exit 2; }
    if [ "$v" = KIT_TEST_ONLY ]; then only="$only$n "; else skip="$skip$n "; fi
  done
done
set +f
ran=0
for t in ./*.test.sh; do
  n="${t#./}"
  [ -z "${KIT_TEST_ONLY:-}" ] || case "$only" in *" $n "*) ;; *) continue ;; esac
  case "$skip" in *" $n "*) continue ;; esac
  ran=$((ran+1))
  echo "== $t"
  env -u TMUX -u TMUX_PANE bash "$t" || rc=1   # a test never reaches the caller's tmux (no-real-tmux.test.sh)
done
if [ "$ran" -eq 0 ] && [ -n "${KIT_TEST_ONLY:-}${KIT_TEST_SKIP:-}" ]; then
  echo "run.sh: the selection leaves no test file to run (KIT_TEST_ONLY='${KIT_TEST_ONLY:-}' KIT_TEST_SKIP='${KIT_TEST_SKIP:-}')" >&2; exit 2
fi
# ---- status-hud: the optional HUD's own suite (TypeScript, run by the claude CLI; skipped without it)
if [ -n "${KIT_TEST_ONLY:-}" ]; then
  # a selected part of the suite: the HUD suite belongs to the full or the skip-side run; say so, never silently
  if command -v claude >/dev/null 2>&1; then echo "== SKIP status-hud: KIT_TEST_ONLY selects test files only (the HUD's suite runs with: claude plugin test plugins/status-hud)"
  else echo "== SKIP status-hud: the claude CLI is not on PATH (the HUD's suite runs with: claude plugin test plugins/status-hud)"; fi
elif command -v claude >/dev/null 2>&1; then
  echo "== status-hud (claude plugin test)"
  claude plugin test ../plugins/status-hud || rc=1
else
  echo "== SKIP status-hud: the claude CLI is not on PATH (the HUD's suite runs with: claude plugin test plugins/status-hud)"
fi
# ----
[ "$rc" -eq 0 ] && echo "ALL TESTS PASSED" || echo "SOME TESTS FAILED"
exit "$rc"
