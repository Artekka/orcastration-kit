#!/usr/bin/env bash
# tests/run.sh can run a part of the suite: KIT_TEST_ONLY and KIT_TEST_SKIP name test files (space separated). The CI test job
# skips no-real-tmux.test.sh and a second job runs only it, so the two halves run in parallel. Run: bash tests/run-select.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2' got '$3'"; }
# the CI test job exports KIT_TEST_SKIP for the whole job, and this file runs inside it: a leaked selector must not reach the sandbox runs
export KIT_TEST_SKIP="no-real-tmux.test.sh" KIT_TEST_ONLY=""
SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
mkdir -p "$SB/tests" "$SB/bin"; cp "$ROOT/tests/run.sh" "$SB/tests/run.sh"
for n in a b c; do printf '#!/usr/bin/env bash\necho "ran-%s"\nexit 0\n' "$n" > "$SB/tests/$n.test.sh"; done
printf '#!/usr/bin/env bash\necho "hud stub"\nexit 0\n' > "$SB/bin/claude"; chmod +x "$SB/bin/claude"
run() {  # run <env assignments...>: sets OUT and RC; the sandbox suite has a, b, c (z.test.sh, a red file, is added in case 5)
  OUT="$(cd "$SB" && env -u KIT_TEST_ONLY -u KIT_TEST_SKIP PATH="$SB/bin:$PATH" "$@" bash tests/run.sh 2>&1)"; RC=$?
}
ran() { printf '%s\n' "$OUT" | grep -o '^ran-[a-z]*' | tr '\n' ' '; }

# 1. neither variable set: every file runs, exactly as before
run A=1; eq "1 no selector: every file runs" "ran-a ran-b ran-c " "$(ran)"; eq "1 no selector: exit 0" 0 "$RC"
# 2. ONLY runs just the named files
run KIT_TEST_ONLY="b.test.sh"; eq "2 ONLY b" "ran-b " "$(ran)"; eq "2 ONLY: exit 0" 0 "$RC"
run KIT_TEST_ONLY="a.test.sh c.test.sh"; eq "2 ONLY a and c" "ran-a ran-c " "$(ran)"
# 3. SKIP runs everything else
run KIT_TEST_SKIP="b.test.sh"; eq "3 SKIP b" "ran-a ran-c " "$(ran)"
# 4. a name that matches no test file: nonzero, names the typo, and nothing runs (never a green empty run)
run KIT_TEST_ONLY="typo.test.sh"; [ "$RC" -ne 0 ] && ok || bad "4 ONLY typo: exit $RC"
printf '%s\n' "$OUT" | grep -q 'typo.test.sh' && ok || bad "4 ONLY typo: the name is not in the message: $OUT"
eq "4 ONLY typo: nothing ran" "" "$(ran)"
run KIT_TEST_SKIP="a.test.sh typo.test.sh"; [ "$RC" -ne 0 ] && ok || bad "4 SKIP typo: exit $RC"
printf '%s\n' "$OUT" | grep -q 'typo.test.sh' && ok || bad "4 SKIP typo: the name is not in the message: $OUT"
eq "4 SKIP typo: nothing ran" "" "$(ran)"
# 5. a red file still makes the run red when selected, and a skipped red file does not
printf '#!/usr/bin/env bash\necho "ran-z"\nexit 1\n' > "$SB/tests/z.test.sh"
run KIT_TEST_ONLY="z.test.sh"; [ "$RC" -ne 0 ] && ok || bad "5 a selected red file gave exit 0"
run KIT_TEST_SKIP="z.test.sh"; eq "5 a skipped red file: exit 0" 0 "$RC"
# 6. the HUD suite follows the skip side: ONLY never runs it, a plain run and SKIP do
run KIT_TEST_ONLY="a.test.sh"; printf '%s\n' "$OUT" | grep -q 'hud stub' && bad "6 ONLY ran the HUD suite" || ok
run KIT_TEST_SKIP="a.test.sh"; printf '%s\n' "$OUT" | grep -q 'hud stub' && ok || bad "6 SKIP did not run the HUD suite"

# 7. the workflow: exactly two run.sh jobs, and the file the second runs is the file the first skips (a renamed file, or a third
# job, cannot leave a test unrun). The names are read from the workflow itself.
WF="$ROOT/.github/workflows/test.yml"
skip_names="$(grep -E 'KIT_TEST_SKIP=' "$WF" | sed -E 's/.*KIT_TEST_SKIP="?([^" ]*)"?.*/\1/' | tr ' ' '\n' | sort -u | tr '\n' ' ')"
only_names="$(grep -E 'KIT_TEST_ONLY=' "$WF" | sed -E 's/.*KIT_TEST_ONLY="?([^" ]*)"?.*/\1/' | tr ' ' '\n' | sort -u | tr '\n' ' ')"
[ -n "$skip_names" ] && ok || bad "7 the workflow has no KIT_TEST_SKIP"
eq "7 the second job runs exactly what the first skips" "$skip_names" "$only_names"
eq "7 two run.sh invocations in the workflow" 2 "$(grep -cE 'bash tests/run\.sh' "$WF")"
eq "7 every run.sh invocation carries a selector" 2 "$(grep -E 'bash tests/run\.sh' "$WF" | grep -cE 'KIT_TEST_(SKIP|ONLY)=')"
for n in $skip_names; do [ -f "$ROOT/tests/$n" ] && ok || bad "7 the workflow names $n, which is not a test file"; done
# the measured minutes sit beside each job as a comment
grep -qE '#.*[0-9]+ min' "$WF" && ok || bad "7 the workflow carries no measured minutes"

echo "run-select: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
