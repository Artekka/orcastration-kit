#!/usr/bin/env bash
# Run every kit test script: bash tests/run.sh   (no network; needs bash, git, awk; python3 for ctx tests)
cd "$(dirname "$0")" || exit 1
rc=0
# KIT_TEST_ONLY / KIT_TEST_SKIP: test file names (space separated) to run only / to leave out. Unset = every file, as always. CI runs
# the suite as two parallel jobs this way. A name that matches no test file stops the run (a typo must never give a green empty run).
for n in ${KIT_TEST_ONLY:-} ${KIT_TEST_SKIP:-}; do
  [ -f "./$n" ] || { echo "run.sh: KIT_TEST_ONLY/KIT_TEST_SKIP names no test file: $n" >&2; exit 2; }
done
for t in ./*.test.sh; do
  n="${t#./}"
  [ -z "${KIT_TEST_ONLY:-}" ] || case " $KIT_TEST_ONLY " in *" $n "*) ;; *) continue ;; esac
  case " ${KIT_TEST_SKIP:-} " in *" $n "*) continue ;; esac
  echo "== $t"
  env -u TMUX -u TMUX_PANE bash "$t" || rc=1   # a test never reaches the caller's tmux (no-real-tmux.test.sh)
done
# ---- status-hud: the optional HUD's own suite (TypeScript, run by the claude CLI; skipped without it)
if [ -n "${KIT_TEST_ONLY:-}" ]; then
  :   # a selected part of the suite: the HUD suite belongs to the full or the skip-side run
elif command -v claude >/dev/null 2>&1; then
  echo "== status-hud (claude plugin test)"
  claude plugin test ../plugins/status-hud || rc=1
else
  echo "== SKIP status-hud: the claude CLI is not on PATH (the HUD's suite runs with: claude plugin test plugins/status-hud)"
fi
# ----
[ "$rc" -eq 0 ] && echo "ALL TESTS PASSED" || echo "SOME TESTS FAILED"
exit "$rc"
