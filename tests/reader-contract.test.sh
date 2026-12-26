#!/usr/bin/env bash
# Tests for the reader contract (reader and evidence lessons C01 + C03): a reader must never see the builder's results.
# brief.sh --read refuses a contract that holds a result line and prints only the file, the line number and the KIND
# (never the line); brief.sh --check <ROW> is the seat's hand-off check (exit 0 clean, 1 a result line, 2 no brief);
# the builder's evidence file is never printed in any mode. A result line starts a line (after optional spaces and
# markdown marks - * > # |) with RULER, VERDICT:, GATE GREEN/RED, PRECHECK GREEN/RED/INCOMPLETE, Tests N passed or
# Test Files N passed, in any case; a backtick-led line (a quoted output spec) and a sentence that quotes a verdict
# pass on purpose. brief.sh --evidence-dir / --verdict are the ONE path rule for writing and finding a verdict file.
# Run: bash tests/reader-contract.test.sh      (needs bash, git, awk; no network)
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; BS="$ROOT/skills/orient-brief/brief.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
run() {  # <dir> <args...> → OUT (stdout+stderr), RC
  local d="$1"; shift; OUT="$(cd "$d" && bash "$BS" "$@" 2>&1)"; RC=$?
}
ORIGIN="$TMP/origin.git"; SEAT="$TMP/seat"; READER="$TMP/reader"
git init -q --bare -b main "$ORIGIN"; git clone -q "$ORIGIN" "$SEAT" 2>/dev/null
B="$SEAT/docs/orchestration/briefs"; mkdir -p "$B"
printf '## 🎛 ORCHESTRATOR ACTIVE — **era-1 · Seat**\n- r\n## Protocol\n' > "$SEAT/docs/orchestration/AGENT_BOARD.md"
printf '# C-1\nGoal: the contract text\nAcceptance: 1. one\n' > "$B/C-1.md"
printf 'builder notes\nTests 5 passed\nEVIDENCE-ONLY-MARKER\n' > "$B/C-1.evidence.md"
printf '# C-2\nGoal: g\nRULER ------------------ SECRET-RESULT-TEXT\nbuilder result below\n' > "$B/C-2.md"
printf '# C-3\nGoal: g\nTests  1,204 passed SECRET-RESULT-TEXT\n' > "$B/C-3.md"
printf '# C-4\nGoal: g\n✅ GATE GREEN at tip SECRET-RESULT-TEXT\n' > "$B/C-4.md"
printf '# C-5\nGoal: g\nPRECHECK GATE RED (ratchet) SECRET-RESULT-TEXT\n' > "$B/C-5.md"
printf '# C-6\nGoal: g\nVERDICT: PASS DERIVED SECRET-RESULT-TEXT\n' > "$B/C-6.md"
printf '# C-7\nHistory: the row got READ PASS DERIVED from Vali6; its gate row names PRECHECK GREEN and GATE GREEN in a sentence.\nA RULER line is what the old briefs used.\nThe word VERDICT: inside a sentence.\n`Tests 49 passed` is the output spec a builder prints.\n' > "$B/C-7.md"
printf '# C-8\nGoal: g\nGATE GREEN\n' > "$B/C-8.md"
git -C "$SEAT" add -A && git -C "$SEAT" commit -qm briefs && git -C "$SEAT" push -q origin main 2>/dev/null
git clone -q "$ORIGIN" "$READER" 2>/dev/null

# 1. --read on a clean contract prints it, never the evidence file, and exits 0
run "$READER" --read C-1; [ "$RC" = 0 ] && ok || bad "--read clean: exit $RC"
has "--read clean: the contract" "Goal: the contract text" "$OUT"
hasnt "--read clean: no refusal" "CONTRACT REFUSED" "$OUT"
hasnt "--read clean: never the evidence file" "EVIDENCE-ONLY-MARKER" "$OUT"
has "--read keeps the banner" "era-1 · Seat" "$OUT"

# 2. --read refuses each result form, names the file, the line and the kind, and prints NONE of the file or the line
for pair in "C-2:ruler" "C-3:tests" "C-4:gate" "C-5:gate" "C-6:verdict"; do
  row="${pair%%:*}"; kind="${pair#*:}"
  run "$READER" --read "$row"; [ "$RC" = 0 ] && ok || bad "--read $row: exit $RC (injected modes always exit 0)"
  has "--read $row refused" "CONTRACT REFUSED" "$OUT"
  has "--read $row names the file" "docs/orchestration/briefs/$row.md" "$OUT"
  has "--read $row names line 3" "line 3" "$OUT"
  has "--read $row names the kind" "is a $kind line" "$OUT"
  has "--read $row says what to do" "send it to the seat" "$OUT"
  hasnt "--read $row prints none of the contract" "Goal: g" "$OUT"
  hasnt "--read $row does not print the refused text" "SECRET-RESULT-TEXT" "$OUT"
  hasnt "--read $row does not print the refused words" "PASS DERIVED" "$OUT"
  has "--read $row still prints the banner" "era-1 · Seat" "$OUT"
done
run "$READER" --read C-8; has "a bare GATE GREEN line is a result line" "CONTRACT REFUSED" "$OUT"

# 3. false hits: history in a sentence, a mid-line RULER, a backtick-led output spec never refuse
run "$READER" --read C-7
hasnt "history sentences do not refuse" "CONTRACT REFUSED" "$OUT"
has "the history contract is printed" "READ PASS DERIVED" "$OUT"
has "the backtick-led output spec is printed" '`Tests 49 passed`' "$OUT"
run "$READER" --check C-7; [ "$RC" = 0 ] && ok || bad "--check on history text: exit $RC, want 0"

# 3b. the 59 forms (the READ's 33 probes, then the calibration's: the colon form "Gate: GREEN|RED" refuses only when GREEN or RED ends the line or is followed by ( [ at full on scoped or a sha; the instruction "Gate: RED and mid-row" passes; a numbered acceptance item "5. Gate green; ..." passes, a numbered "1. VERDICT: PASS" refuses): R = refused, P = passes on purpose. Each form is a one-line local brief;
#     a refused form carries a payload word that must be absent from BOTH modes' output.
PD="$READER/docs/orchestration/briefs"; mkdir -p "$PD"
forms=(
 'R|Tests 5 passed' 'R|Tests  5108 passed | 1 failed (5109)' 'R|VERDICT: PASS DERIVED' 'R|VERDICT: PASS\r' 'R|✅ GATE GREEN'
 'R|✅ GATE GREEN (repo, 5109 passed)' 'R|RULER' 'R|      Tests  49 passed (49)' 'R| Test Files  1 passed (1)' 'R|- Tests 49 passed'
 'R|**Tests 49 passed**' 'R|**VERDICT:** PASS' 'R|**VERDICT: PASS**' 'R|- VERDICT: PASS' 'R|> VERDICT: PASS'
 'R|## VERDICT: PASS' 'R|| VERDICT: PASS |' 'R|  VERDICT: PASS' 'R|tests 49 passed' 'R|Verdict: PASS'
 'R|verdict: DEVIATES' 'R|Gate green' 'R|ruler ------' 'R|❌ GATE RED' 'R|gate-auto: PRECHECK GREEN (diff-scope green)'
 'R|PRECHECK GREEN abc1234 diff-scope=green' 'R|PRECHECK RED [diff-pins]' 'R|Tests: 49 passed' 'R|PRECHECK INCOMPLETE'
 'R|**GATE GREEN** `abc1234` (from the worktree)' 'R|**Verdict:** the analysis holds' 'R|Verdict: PASS' 'R|Verdict: PASS (1 note)' 'R|Verdict: DEVIATES, 2 faults' 'P|Verdict: PASS (what you saw) or DEVIATES (what differs)' 'P|Verdict: PASS or DEVIATES' 'P|Verdict: PASS/DEVIATES/BROKEN' 'P|Verdict: PASS, DEVIATES or BROKEN' 'R|Verdict: PASS or nothing FAILED' 'R|Verdict: DEVIATES (part A or B is wrong; part C BROKEN)' 'R|Verdict: PASS for parts A and C/D; part E FAIL' 'R|Verdict: DEVIATES: the fix works for one case or two, then part B BROKEN' 'R|Verdict: PASS (see a/b), nothing FAIL' 'P|Verdict: PASS DEVIATES' 'R|VERDICT: PASS (the suite passes at the tip)' 'R|Verdict: PASS DERIVED; every mutant FAILED red' 'R|Verdict: PASS (bypassed nothing)' 'R|Verdict: DEVIATES (1 MEDIUM: the count FAILS to rise)' 'R|**VERDICT:** PASS - nothing failed' 'R|Verdict: PASS, no part BROKEN'
 'R|Verdict: DEVIATES, BROKEN in part C' 'R|VERDICT: FAIL, BROKEN by the rebase' 'R|Verdict: PASS (DERIVED) or DEVIATES if the seat rules the leak in'
 'P|Verdict: PASS or DEVIATES.' 'P|Verdict: PASS / DEVIATES / BROKEN;' 'P|Verdict: PASS or DEVIATES (see below):'
 'R|Verdict: PASS (what you saw) or DEVIATES (see) (again)' 'R|Verdict: PASS or DEVIATES (a (nested) remark)' 'R|Verdict: PASS or DEVIATES, with the reason'
 # KNOWN GAP (a verdict that reads as a format line; the text inside a remark is not read): P pins TODAY'S result, a later change shows as a pin change
 'P|Verdict: PASS (A, C, D, E, F) / DEVIATES (B, G)' 'P|Verdict: DEVIATES (B MEDIUM), FAIL (G LOW)' 'P|Verdict: PASS (1 note), PASS (r2)'
 'P|`Tests 49 passed` is the output spec' 'P|The row got READ PASS DERIVED from Vali6.' 'P|Run it, then say RULER or VERDICT: in the report.'
 'P|READ: PASS (DERIVED)' 'P|- Gate: RED and mid-row, run the touched files directly; GREEN-FINAL, one full gate' 'P|Gate: GREEN-FINAL, one full gate through the throttle' 'P|2. Then say VERDICT: in the report.' 'P|5. Gate green; `FLOW SMOKE PASS` and `ADMIN CHECK PASS` still print.' 'P|6. Gate GREEN at GREEN-FINAL; every new guard falsified.' 'P|3. Verdict: (a) the release covers no more board than live, or only the grip moved'
 'R|GATE: GREEN' 'R|Gate: GREEN full at 4a4d7e2f2d on the gate server' 'R|- Gate: GREEN 4a4d7e2f2d' 'R|Gate: RED scoped to the touched files' 'R|Gate: GREEN (repo-unit 149)' 'R|Gate: RED [diff-pins]' 'R|Gate: GREEN at the tip' 'R|Gate: RED on the gate server' 'R|Gate: RED'
 'R|Tests  1 failed | 48 passed (49)' 'R|Test Files  1 failed (1)' 'R|1. VERDICT: PASS' 'R|1) Verdict: DEVIATES' 'R|+ VERDICT: PASS' 'R|*Verdict*: PASS' 'R|**Verdict**: PASS' 'P|reader-contract: 68 passed, 0 failed' 'P|The gate row names PRECHECK GREEN in a sentence.'
)
n=0
for f in "${forms[@]}"; do
  n=$((n+1)); kind="${f%%|*}"; text="${f#*|}"; id="F-$n"
  if [ "$kind" = R ]; then printf '# %s\n%b\nZZPAYLOAD%d\n' "$id" "$text" "$n" > "$PD/$id.md"; else printf '# %s\n%b\n' "$id" "$text" > "$PD/$id.md"; fi
  run "$READER" --check "$id"; crc=$RC; ckout="$OUT"
  run "$READER" --read "$id"; rdout="$OUT"
  if [ "$kind" = R ]; then
    [ "$crc" = 1 ] && ok || bad "form [$text]: --check exit $crc, want 1"
    has "form [$text]: --read refused" "CONTRACT REFUSED" "$rdout"
    hasnt "form [$text]: --read leaks the payload" "ZZPAYLOAD$n" "$rdout"
    hasnt "form [$text]: --check leaks the payload" "ZZPAYLOAD$n" "$ckout"
    hasnt "form [$text]: --read does not print the contract" "# $id" "$rdout"
    case "$text" in *'\r'*) ;; *) hasnt "form [$text]: --read does not print the refused line" "$text" "$rdout"; hasnt "form [$text]: --check does not print the refused line" "$text" "$ckout" ;; esac
  else
    [ "$crc" = 0 ] && ok || bad "form [$text]: --check exit $crc, want 0 (passes on purpose)"
    hasnt "form [$text]: --read does not refuse" "CONTRACT REFUSED" "$rdout"
    has "form [$text]: --read prints the contract" "# $id" "$rdout"
  fi
done
[ "$n" = 90 ] && ok || bad "the form table has $n forms, want 90"

# 4. without --read the builder's start is unchanged: the whole brief, result lines included
run "$READER" C-2; has "builder start prints the file as before" "builder result below" "$OUT"
hasnt "builder start never refuses" "CONTRACT REFUSED" "$OUT"

# 5. --check: 0 clean, 1 a result line (file:line and kind only), 2 no brief or a bad row
run "$READER" --check C-1; [ "$RC" = 0 ] && ok || bad "--check clean: exit $RC"
has "--check clean says so" "contract clean" "$OUT"
run "$READER" --check C-2; [ "$RC" = 1 ] && ok || bad "--check RULER: exit $RC, want 1"
has "--check names the line and kind" "docs/orchestration/briefs/C-2.md:3: ruler line" "$OUT"
hasnt "--check does not print the result text" "SECRET-RESULT-TEXT" "$OUT"
run "$READER" --check C-3; [ "$RC" = 1 ] && ok || bad "--check Tests line: exit $RC, want 1"
run "$READER" --check C-404; [ "$RC" = 2 ] && ok || bad "--check no brief: exit $RC, want 2"
has "--check no brief names the places searched" "origin/main" "$OUT"
run "$READER" --check "../x"; [ "$RC" = 2 ] && ok || bad "--check bad row: exit $RC, want 2"
run "$READER" --check; [ "$RC" = 2 ] && ok || bad "--check without a row: exit $RC, want 2"

# 6. --check never prints the evidence file; a local-only brief is judged too
run "$READER" --check C-1; hasnt "--check never prints the evidence file" "EVIDENCE-ONLY-MARKER" "$OUT"
printf 'RULER x\n' > "$READER/docs/orchestration/briefs/L-1.md"
run "$READER" --check L-1; [ "$RC" = 1 ] && ok || bad "--check local-only brief: exit $RC, want 1"
run "$READER" --read L-1; has "--read judges a local-only brief" "CONTRACT REFUSED" "$OUT"

# 7. bad or missing row ids under --read still exit 0 with the usual line
for r in "" "../etc/passwd" "x;id"; do
  run "$READER" --read "$r"; [ "$RC" = 0 ] && ok || bad "--read row [$r]: exit $RC"
  has "--read row [$r] refused" "NO BRIEF: bad or missing row id" "$OUT"
done

# 8. the reader skill passes --read, the template and README state the convention
SK="$ROOT/skills/orient-read/SKILL.md"
grep -qF -- 'brief.sh" --read '"'"'$0'"'"'' "$SK" && ok || bad "orient-read does not inject brief.sh --read"
grep -qF -- 'evidence.md' "$ROOT/templates/briefs/_TEMPLATE.md" && ok || bad "the brief template does not name the evidence file"
grep -qF -- 'evidence.md' "$ROOT/templates/briefs/README.md" && ok || bad "the briefs README does not name the evidence file"
grep -qF -- 'brief.sh --check' "$ROOT/skills/orchestrate/SKILL.md" && ok || bad "orchestrate does not name brief.sh --check in the hand-off check"

# 9. C03: ONE path rule for writing and finding a verdict, from the project's "evidence dir:" key
#    (orient-read step 8 writes to --evidence-dir, step 7 and the seat look with --verdict).
YEAR="$(date +%Y)"; MONTH="$(date +%B)"; export HOME_REAL="$HOME"
H="$TMP/home"; mkdir -p "$H"
hrun() { local d="$1"; shift; OUT="$(cd "$d" && HOME="$H" bash "$BS" "$@" 2>&1)"; RC=$?; }
# 9a. no ORCHESTRATION.md: the kit default, with the row once (the key already ends in <row>/)
NOKEY="$TMP/nokey"; git init -q -b main "$NOKEY"
hrun "$NOKEY" --evidence-dir S9-1; [ "$RC" = 0 ] && ok || bad "--evidence-dir default: exit $RC"
eq() { [ "$2" = "$3" ] && ok || bad "$1: want [$2] got [$3]"; }
eq "default evidence dir (the row once)" "$H/.orcastration-kit/scratch/$YEAR/$MONTH/S9-1/" "$OUT"
# 9b. a project whose key differs from the kit default, with a space in the path and a trailing comment
PROJ="$TMP/proj"; git init -q -b main "$PROJ"; mkdir -p "$PROJ/docs/orchestration"
printf 'x\nevidence dir: ~/ev space/<YYYY>/<Month>/<row>/   (probe scripts, run logs)\ny\n' > "$PROJ/docs/orchestration/ORCHESTRATION.md"
hrun "$PROJ" --evidence-dir S9-1; eq "project evidence dir (a space, a comment cut off)" "$H/ev space/$YEAR/$MONTH/S9-1/" "$OUT"
# 9b2. a comment with no parenthesis after two or more spaces is cut too (the space inside the path is not)
printf 'evidence dir: ~/ev space/<YYYY>/<Month>/<row>/   probe scripts and run logs, one per row\n' > "$PROJ/docs/orchestration/ORCHESTRATION.md"
hrun "$PROJ" --evidence-dir S9-1; eq "a plain trailing comment is cut off" "$H/ev space/$YEAR/$MONTH/S9-1/" "$OUT"
# 9c. a key with no <row> token gets the row appended once
printf 'evidence dir: ~/ev2/\n' > "$PROJ/docs/orchestration/ORCHESTRATION.md"
hrun "$PROJ" --evidence-dir S9-1; eq "a key without <row>: the row is appended once" "$H/ev2/S9-1/" "$OUT"
printf 'evidence dir: ~/ev space/<YYYY>/<Month>/<row>/   (probe scripts, run logs)\n' > "$PROJ/docs/orchestration/ORCHESTRATION.md"
# 9d. the write path and the lookup are the same rule: a verdict written where --evidence-dir says is found
SHA=0123456789abcdef0123456789abcdef01234567
hrun "$PROJ" --verdict S9-1 "$SHA"; [ "$RC" = 1 ] && ok || bad "--verdict with no file: exit $RC, want 1"
has "no verdict says where it looked" "$H/ev space/*/*/S9-1/verdict-0123456789ab.md" "$OUT"
has "no verdict names the host" "on $(hostname)" "$OUT"
hrun "$PROJ" --evidence-dir S9-1; W="${OUT}verdict-0123456789ab.md"
case "$OUT" in "$H"/*) mkdir -p "$(dirname "$W")"; printf 'PASS\n' > "$W"
  hrun "$PROJ" --verdict S9-1 "$SHA"; [ "$RC" = 0 ] && ok || bad "--verdict after a write: exit $RC, want 0"
  eq "the lookup returns the path the write used" "$W" "$OUT" ;;
  *) bad "--evidence-dir did not print a path under HOME: $OUT" ;;   # never write outside the test's own HOME
esac
# 9e. a verdict written in an earlier month is found (the lookup globs the dated parts)
mkdir -p "$H/ev space/2026/January/S9-2"; printf 'DEVIATES\n' > "$H/ev space/2026/January/S9-2/verdict-0123456789ab.md"
hrun "$PROJ" --verdict S9-2 "$SHA"; eq "an earlier month's verdict is found" "$H/ev space/2026/January/S9-2/verdict-0123456789ab.md" "$OUT"
# 9f. a verdict at ANOTHER sha is not a hit; the kit default is not searched when the project sets a key
hrun "$PROJ" --verdict S9-1 "fedcba9876543210"; [ "$RC" = 1 ] && ok || bad "--verdict at another sha: exit $RC, want 1"
mkdir -p "$H/.orcastration-kit/scratch/$YEAR/$MONTH/S9-3"; printf 'PASS\n' > "$H/.orcastration-kit/scratch/$YEAR/$MONTH/S9-3/verdict-0123456789ab.md"
hrun "$PROJ" --verdict S9-3 "$SHA"; [ "$RC" = 1 ] && ok || bad "--verdict: the kit default dir is searched although the project sets a key (exit $RC)"
hrun "$NOKEY" --verdict S9-3 "$SHA"; [ "$RC" = 0 ] && ok || bad "--verdict in a project with no key finds the kit default (exit $RC)"
# 9f2. a sha of 7 to 11 characters matches as a prefix of the 12-character file name; a wrong prefix does not
hrun "$PROJ" --verdict S9-1 "0123456"; [ "$RC" = 0 ] && ok || bad "--verdict with a 7-character sha: exit $RC, want 0"
hrun "$PROJ" --verdict S9-1 "0123456789a"; [ "$RC" = 0 ] && ok || bad "--verdict with an 11-character sha: exit $RC, want 0"
hrun "$PROJ" --verdict S9-1 "0123457"; [ "$RC" = 1 ] && ok || bad "--verdict with a wrong 7-character prefix: exit $RC, want 1"
# 9g. usage errors exit 2
hrun "$PROJ" --verdict S9-1; [ "$RC" = 2 ] && ok || bad "--verdict without a sha: exit $RC, want 2"
hrun "$PROJ" --verdict S9-1 "zz"; [ "$RC" = 2 ] && ok || bad "--verdict with a bad sha: exit $RC, want 2"
hrun "$PROJ" --evidence-dir "../x"; [ "$RC" = 2 ] && ok || bad "--evidence-dir with a bad row: exit $RC, want 2"
# 9h. the skills use the helper for BOTH the write and the lookup
grep -qF -- 'brief.sh --evidence-dir' "$SK" && ok || bad "orient-read step 8 does not write through --evidence-dir"
grep -qF -- 'brief.sh --verdict' "$SK" && ok || bad "orient-read step 7 does not look through --verdict"
grep -qF -- 'brief.sh --verdict' "$ROOT/skills/orchestrate/SKILL.md" && ok || bad "orchestrate does not look through --verdict"
grep -qF -- 'scratch/*/*' "$SK" && bad "orient-read still names a fixed scratch glob" || ok

echo "reader-contract: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
