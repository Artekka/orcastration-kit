#!/usr/bin/env bash
# Tests for the reader contract (ORCA340-2414, lesson C01): a reader must never see the builder's results.
# brief.sh --read refuses a contract that holds a result line; brief.sh --check <ROW> is the seat's hand-off check
# (exit 0 clean, 1 a result line, 2 no brief); the builder's evidence file is never printed in any mode.
# A result line is anchored at the START of a line in its result form only: a sentence that quotes "READ PASS DERIVED"
# or "PRECHECK GREEN" is plain history and must not refuse.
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
printf '# C-2\nGoal: g\nRULER ------------------\nbuilder result below\n' > "$B/C-2.md"
printf '# C-3\nGoal: g\nTests  1,204 passed\n' > "$B/C-3.md"
printf '# C-4\nGoal: g\n✅ GATE GREEN at tip\n' > "$B/C-4.md"
printf '# C-5\nGoal: g\nPRECHECK GATE RED (ratchet)\n' > "$B/C-5.md"
printf '# C-6\nGoal: g\nVERDICT: PASS DERIVED\n' > "$B/C-6.md"
printf '# C-7\nHistory: the row got READ PASS DERIVED from Vali6; its gate row names PRECHECK GREEN and GATE GREEN in a sentence.\n  Tests 5 passed (indented quote)\nA RULER line is what the old briefs used.\nThe word VERDICT: inside a sentence.\n' > "$B/C-7.md"
printf '# C-8\nGoal: g\nGATE GREEN\n' > "$B/C-8.md"
git -C "$SEAT" add -A && git -C "$SEAT" commit -qm briefs && git -C "$SEAT" push -q origin main 2>/dev/null
git clone -q "$ORIGIN" "$READER" 2>/dev/null

# 1. --read on a clean contract prints it, never the evidence file, and exits 0
run "$READER" --read C-1; [ "$RC" = 0 ] && ok || bad "--read clean: exit $RC"
has "--read clean: the contract" "Goal: the contract text" "$OUT"
hasnt "--read clean: no refusal" "CONTRACT REFUSED" "$OUT"
hasnt "--read clean: never the evidence file" "EVIDENCE-ONLY-MARKER" "$OUT"
has "--read keeps the banner" "era-1 · Seat" "$OUT"

# 2. --read refuses each result form, names the file and the line, and prints none of the file
for pair in "C-2:3" "C-3:3" "C-4:3" "C-5:3" "C-6:3"; do
  row="${pair%%:*}"; line="${pair#*:}"
  run "$READER" --read "$row"; [ "$RC" = 0 ] && ok || bad "--read $row: exit $RC (injected modes always exit 0)"
  has "--read $row refused" "CONTRACT REFUSED" "$OUT"
  has "--read $row names the file" "docs/orchestration/briefs/$row.md" "$OUT"
  has "--read $row names line $line" "line $line" "$OUT"
  has "--read $row says what to do" "send it to the seat" "$OUT"
  hasnt "--read $row prints none of the contract" "Goal: g" "$OUT"
  has "--read $row still prints the banner" "era-1 · Seat" "$OUT"
done
run "$READER" --read C-8; has "a bare GATE GREEN line is a result line" "CONTRACT REFUSED" "$OUT"

# 3. false hits: history in a sentence, an indented quote, a mid-line RULER never refuse
run "$READER" --read C-7
hasnt "history sentences do not refuse" "CONTRACT REFUSED" "$OUT"
has "the history contract is printed" "READ PASS DERIVED" "$OUT"
run "$READER" --check C-7; [ "$RC" = 0 ] && ok || bad "--check on history text: exit $RC, want 0"

# 4. without --read the builder's start is unchanged: the whole brief, result lines included
run "$READER" C-2; has "builder start prints the file as before" "builder result below" "$OUT"
hasnt "builder start never refuses" "CONTRACT REFUSED" "$OUT"

# 5. --check: 0 clean, 1 a result line (with line numbers), 2 no brief or a bad row
run "$READER" --check C-1; [ "$RC" = 0 ] && ok || bad "--check clean: exit $RC"
has "--check clean says so" "contract clean" "$OUT"
run "$READER" --check C-2; [ "$RC" = 1 ] && ok || bad "--check RULER: exit $RC, want 1"
has "--check names the line" "docs/orchestration/briefs/C-2.md:3" "$OUT"
run "$READER" --check C-3; [ "$RC" = 1 ] && ok || bad "--check Tests line: exit $RC, want 1"
run "$READER" --check C-404; [ "$RC" = 2 ] && ok || bad "--check no brief: exit $RC, want 2"
has "--check no brief names the places searched" "origin/main" "$OUT"
run "$READER" --check "../x"; [ "$RC" = 2 ] && ok || bad "--check bad row: exit $RC, want 2"
run "$READER" --check; [ "$RC" = 2 ] && ok || bad "--check without a row: exit $RC, want 2"

# 6. --check never prints the evidence file; a local-only brief is judged too
run "$READER" --check C-1; hasnt "--check never prints the evidence file" "EVIDENCE-ONLY-MARKER" "$OUT"
mkdir -p "$READER/docs/orchestration/briefs"; printf 'RULER x\n' > "$READER/docs/orchestration/briefs/L-1.md"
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

echo "reader-contract: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
