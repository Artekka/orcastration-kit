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
rm -f "$SB/tests/z.test.sh"
# 6. the HUD suite follows the skip side: ONLY never runs it, a plain run and SKIP do
run KIT_TEST_ONLY="a.test.sh"; printf '%s\n' "$OUT" | grep -q 'hud stub' && bad "6 ONLY ran the HUD suite" || ok
run KIT_TEST_SKIP="a.test.sh"; printf '%s\n' "$OUT" | grep -q 'hud stub' && ok || bad "6 SKIP did not run the HUD suite"

# 6b. forms that name nothing runnable never give a green empty run; a leading ./ is the same file
run KIT_TEST_ONLY="./a.test.sh"; eq "6b ONLY ./a: runs a" "ran-a " "$(ran)"; eq "6b ONLY ./a: exit 0" 0 "$RC"
run KIT_TEST_SKIP="./a.test.sh"; eq "6b SKIP ./a: skips a" "ran-b ran-c " "$(ran)"
refused() {  # refused <label> <env assignment>: exit nonzero, the offending text is in the message, nothing ran
  run "$2"; [ "$RC" -ne 0 ] && ok || bad "6b $1: exit $RC (a green empty run)"
  eq "6b $1: nothing ran" "" "$(ran)"
}
refused "ONLY glob" KIT_TEST_ONLY='*.test.sh'; printf '%s\n' "$OUT" | grep -qF '*.test.sh' && ok || bad "6b ONLY glob: the name is not in the message: $OUT"
printf '%s\n' "$OUT" | grep -q 'a path or a pattern' && ok || bad "6b ONLY glob: the message does not say path or pattern: $OUT"
refused "SKIP glob" KIT_TEST_SKIP='?.test.sh'; printf '%s\n' "$OUT" | grep -qF '?.test.sh' && ok || bad "6b SKIP glob: the name is not in the message: $OUT"
refused "ONLY bracket glob" KIT_TEST_ONLY='[ab].test.sh'
refused "ONLY path" KIT_TEST_ONLY='sub/a.test.sh'; printf '%s\n' "$OUT" | grep -qF 'sub/a.test.sh' && ok || bad "6b ONLY path: the name is not in the message: $OUT"
printf '%s\n' "$OUT" | grep -qF 'give the bare file name, for example recycle-safety.test.sh' && ok || bad "6b ONLY path: the message does not name the form wanted: $OUT"
refused "ONLY parent path" KIT_TEST_ONLY='../tests/a.test.sh'
refused "ONLY a lone space" KIT_TEST_ONLY=' '
run KIT_TEST_ONLY="a.test.sh" KIT_TEST_SKIP="a.test.sh"; [ "$RC" -ne 0 ] && ok || bad "6b ONLY and SKIP naming the same file: exit $RC (a green empty run)"
eq "6b ONLY and SKIP naming the same file: nothing ran" "" "$(ran)"
printf '%s\n' "$OUT" | grep -qi 'no test file' && ok || bad "6b an empty selection does not say so: $OUT"
# the HUD suite: the ONLY job prints the same SKIP line as a run without the CLI, never silently
run KIT_TEST_ONLY="a.test.sh"; printf '%s\n' "$OUT" | grep -q '^== SKIP status-hud' && ok || bad "6b the ONLY run does not print a SKIP status-hud line: $OUT"

# 7. the workflow. wf_problems <file> prints one line per problem: exactly two run.sh invocations, each with a selector; the second
# job runs exactly what the first skips (the WHOLE quoted value of each selector, so two skipped names with one run cannot leave a
# file unrun); every named file exists; neither run.sh job carries `if:` or `continue-on-error` (a switched-off or allowed-to-fail
# job leaves a file unrun or unchecked); the measured minutes are a comment.
wf_problems() {
  local wf="$1" sk on n
  val() { grep -E "$1=" "$wf" | sed -E "s/.*$1=(\"([^\"]*)\"|'([^']*)'|([^ ]*)).*/\2\3\4/" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' '; }
  sk="$(val KIT_TEST_SKIP)"; on="$(val KIT_TEST_ONLY)"
  [ -n "$sk" ] || echo "no KIT_TEST_SKIP"
  [ "$sk" = "$on" ] || echo "the second job runs [$on], the first skips [$sk]"
  [ "$(grep -cE 'bash tests/run\.sh' "$wf")" = 2 ] || echo "not two run.sh invocations"
  [ "$(grep -E 'bash tests/run\.sh' "$wf" | grep -cE 'KIT_TEST_(SKIP|ONLY)=')" = 2 ] || echo "a run.sh invocation has no selector"
  for n in $sk $on; do [ -f "$ROOT/tests/$n" ] || echo "names $n, which is not a test file"; done
  grep -qE '#.*[0-9]+ min' "$wf" || echo "no measured minutes comment"
  awk '/^jobs:/ {inj=1; next} inj && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { if (blk ~ /tests\/run\.sh/ && blk ~ /(^|\n)[[:space:]]+(if|continue-on-error):/) bad=1; blk=""; next } inj { blk = blk "\n" $0 } END { if (blk ~ /tests\/run\.sh/ && blk ~ /(^|\n)[[:space:]]+(if|continue-on-error):/) bad=1; exit !bad }' "$wf" && echo "a run.sh job carries if: or continue-on-error"
}
WF="$ROOT/.github/workflows/test.yml"
eq "7 the real workflow has no problem" "" "$(wf_problems "$WF")"
# mutants of the real workflow: each must be reported
mutant() {  # mutant <label> <python expression body editing variable s>
  python3 - "$WF" "$SB/wf-mut.yml" "$2" <<'PY'
import sys
s=open(sys.argv[1]).read(); exec(sys.argv[3]); open(sys.argv[2],'w').write(s)
PY
  [ -n "$(wf_problems "$SB/wf-mut.yml")" ] && ok || bad "7 mutant '$1' of the workflow is not reported"
}
mutant "the first job skips two files, the second runs one" "assert s.count('KIT_TEST_SKIP=no-real-tmux.test.sh')==1; s=s.replace('KIT_TEST_SKIP=no-real-tmux.test.sh','KIT_TEST_SKIP=\"no-real-tmux.test.sh recycle-brief.test.sh\"')"
mutant "the second job switched off with if: false" "o='  test-no-real-tmux:\n    runs-on: ubuntu-latest\n'; assert s.count(o)==1; s=s.replace(o,o+'    if: false\n')"
mutant "the second job allowed to fail" "o='  test-no-real-tmux:\n    runs-on: ubuntu-latest\n'; assert s.count(o)==1; s=s.replace(o,o+'    continue-on-error: true\n')"
mutant "the first job gets an if:" "o='  test:\n    runs-on: ubuntu-latest\n'; assert s.count(o)==1; s=s.replace(o,o+'    if: github.ref == \"refs/heads/main\"\n')"
mutant "a third run.sh invocation" "s=s.rstrip('\\n')+'\\n      - run: bash tests/run.sh\\n'"
mutant "the second job runs another file" "assert s.count('KIT_TEST_ONLY=no-real-tmux.test.sh')==1; s=s.replace('KIT_TEST_ONLY=no-real-tmux.test.sh','KIT_TEST_ONLY=recycle-brief.test.sh')"

echo "run-select: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
