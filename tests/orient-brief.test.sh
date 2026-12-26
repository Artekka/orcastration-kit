#!/usr/bin/env bash
# Tests for skills/orient-brief: brief.sh against real fixtures (a bare origin, a STALE clone that has not
# pulled the brief yet, a local-only brief, missing brief, bad row ids, no banner, no origin at all), and the
# skill's injected command, rendered with a row argument the way the loader renders it, then run.
# brief.sh must ALWAYS exit 0: the loader drops the whole skill on a non-zero exit.
# Run: bash tests/orient-brief.test.sh      (needs bash, git, awk, python3; no network)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; BS="$ROOT/skills/orient-brief/brief.sh"; SK="$ROOT/skills/orient-brief/SKILL.md"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
has()   { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
run() {  # <dir> <row> → stdout+stderr; sets RC
  OUT="$(cd "$1" && bash "$BS" "$2" 2>&1)"; RC=$?
}

ORIGIN="$TMP/origin.git"; SEAT="$TMP/seat"; BUILDER="$TMP/builder"
git init -q --bare -b main "$ORIGIN"
git clone -q "$ORIGIN" "$SEAT" 2>/dev/null
mkdir -p "$SEAT/docs/orchestration/briefs"
cat > "$SEAT/docs/orchestration/AGENT_BOARD.md" <<'BOARD'
# Board
## Archives
| a | b |
## (era-2 header, superseded) ORCHESTRATOR ACTIVE — **era-2 · Old**
- stale row
## 🎛 ORCHESTRATOR ACTIVE — **era-3 · Seat `[abc123]`** · prefix `S3-`
- row S3-1 → Sib1
## Protocol
- not part of the banner
BOARD
git -C "$SEAT" add -A && git -C "$SEAT" commit -qm board && git -C "$SEAT" push -q origin main 2>/dev/null
git clone -q "$ORIGIN" "$BUILDER" 2>/dev/null          # cloned BEFORE the brief exists: stale
printf '# S3-1 brief\nacceptance: the brief text\n' > "$SEAT/docs/orchestration/briefs/S3-1.md"
git -C "$SEAT" add -A && git -C "$SEAT" commit -qm brief && git -C "$SEAT" push -q origin main 2>/dev/null

# 1. a stale clone still gets the brief from origin, plus the live banner only
run "$BUILDER" S3-1
[ "$RC" = 0 ] && ok || bad "exit $RC on the happy path"
has "stale clone: the brief comes from origin" "acceptance: the brief text" "$OUT"
has "the live banner" "era-3 · Seat" "$OUT"
hasnt "never the superseded banner" "stale row" "$OUT"
hasnt "the banner stops at the next ## " "not part of the banner" "$OUT"
hasnt "no failure lines on the happy path" "NO B" "$OUT"
[ ! -e "$BUILDER/docs/orchestration/briefs/S3-1.md" ] && ok || bad "brief.sh changed the builder's working tree"

# 2. a brief only in this checkout (not pushed yet) is read from the working tree
printf 'local only brief\n' > "$BUILDER/local.md"; mkdir -p "$BUILDER/docs/orchestration/briefs"
cp "$BUILDER/local.md" "$BUILDER/docs/orchestration/briefs/L-1.md"
run "$BUILDER" L-1; has "local-only brief is read" "local only brief" "$OUT"

# 2b. the fix-round case: this checkout holds an OLDER copy of a brief that origin has since updated. Origin
#     must win (a local-first read would hand the builder the stale contract).
mkdir -p "$BUILDER/docs/orchestration/briefs"
printf '# S3-1 brief\nacceptance: STALE LOCAL COPY\n' > "$BUILDER/docs/orchestration/briefs/S3-1.md"
run "$BUILDER" S3-1
has "older local brief: origin's copy wins" "acceptance: the brief text" "$OUT"
hasnt "older local brief: the stale local text is not served" "STALE LOCAL COPY" "$OUT"
rm -f "$BUILDER/docs/orchestration/briefs/S3-1.md"

# 3. no brief anywhere: NO BRIEF, exit 0, banner still shown
run "$BUILDER" S3-404; [ "$RC" = 0 ] && ok || bad "missing brief: exit $RC"
has "missing brief says so" "NO BRIEF for S3-404" "$OUT"; has "missing brief: banner still shown" "era-3 · Seat" "$OUT"

# 3b. C07 (reader and evidence lessons): NO BRIEF names every place it looked and the host
has "NO BRIEF names the origin path" "not on origin/main at docs/orchestration/briefs/S3-404.md" "$OUT"
has "NO BRIEF names the checkout path" "not in this checkout at $BUILDER/docs/orchestration/briefs/S3-404.md" "$OUT"
has "NO BRIEF names the host" "host $(hostname)" "$OUT"

# 4. bad row ids never reach git, exit 0
for r in "" "../etc/passwd" "a b" "x;id" "-rf" "'q"; do
  run "$BUILDER" "$r"; [ "$RC" = 0 ] && ok || bad "row [$r]: exit $RC"
  has "row [$r] refused" "NO BRIEF: bad or missing row id" "$OUT"
  hasnt "row [$r] printed no banner section" "=== BOARD BANNER" "$OUT"
done

# 5. a board with no live banner: NO BANNER
sed -i 's/^## 🎛 ORCHESTRATOR ACTIVE/## 🎛 (era-3 header, superseded) ORCHESTRATOR ACTIVE/' "$SEAT/docs/orchestration/AGENT_BOARD.md"
git -C "$SEAT" commit -qam retire && git -C "$SEAT" push -q origin main 2>/dev/null
run "$BUILDER" S3-1; has "only superseded banners: NO BANNER" "NO BANNER" "$OUT"; [ "$RC" = 0 ] && ok || bad "no banner: exit $RC"

# 6. no origin at all: FETCH FAILED, local brief + local board still served, exit 0
LONE="$TMP/lone"; git init -q -b main "$LONE"; mkdir -p "$LONE/docs/orchestration/briefs"
printf 'lone brief\n' > "$LONE/docs/orchestration/briefs/Z-1.md"
printf '## 🎛 ORCHESTRATOR ACTIVE — **era-1 · Lone**\n- r\n' > "$LONE/docs/orchestration/AGENT_BOARD.md"
run "$LONE" Z-1; [ "$RC" = 0 ] && ok || bad "no origin: exit $RC"
has "no origin: says the fetch failed" "FETCH FAILED" "$OUT"; has "no origin: local brief" "lone brief" "$OUT"
has "no origin: local board banner" "era-1 · Lone" "$OUT"

# 6b. history kept UNDER the banner (older seats' handover notes, old rows as `### ` subsections) is not
#     served, and a banner made of very long lines is cut by characters (60 lines of 1,500-character rows
#     would otherwise hand the builder ~90K characters of old status as if it were current)
DEEP="$TMP/deep"; git init -q -b main "$DEEP"; mkdir -p "$DEEP/docs/orchestration/briefs"
printf 'deep brief\n' > "$DEEP/docs/orchestration/briefs/D-1.md"
printf '%s\n' "## 🎛 ORCHESTRATOR ACTIVE — **era-4 · Deep**" "- live line" "### Previous seat — Old" "- old handover note" \
  "### Backlog rows" "| D-0 | MERGED | old row |" "## Protocol" > "$DEEP/docs/orchestration/AGENT_BOARD.md"
run "$DEEP" D-1; [ "$RC" = 0 ] && ok || bad "deep board: exit $RC"
has "deep board: the live banner" "era-4 · Deep" "$OUT"; has "deep board: the banner's own lines" "- live line" "$OUT"
hasnt "deep board: an older seat's handover note under the banner is not served" "old handover note" "$OUT"
hasnt "deep board: old rows under the banner are not served" "old row" "$OUT"
long="$(printf 'x%.0s' $(seq 1 1500))"
{ echo "## 🎛 ORCHESTRATOR ACTIVE — **era-5 · Long**"; for i in $(seq 1 20); do echo "- row $i $long"; done; echo "## Protocol"; } \
  > "$DEEP/docs/orchestration/AGENT_BOARD.md"
run "$DEEP" D-1; banner_part="${OUT#*=== BOARD BANNER ===}"
has "long banner: still shows the banner" "era-5 · Long" "$banner_part"
has "long banner: says it was cut" "banner cut at 6000 characters" "$banner_part"
[ "${#banner_part}" -le 6300 ] && ok || bad "long banner: ${#banner_part} characters served, want at most ~6000"

# 7. outside a git repo: NO BRIEF, exit 0
mkdir -p "$TMP/plain"; run "$TMP/plain" S3-1; [ "$RC" = 0 ] && ok || bad "outside git: exit $RC"
has "outside git says so" "not inside a git repository" "$OUT"

# 8. the skill's injected line, rendered with a row the way the loader does ($0 → the first argument,
#    ${CLAUDE_SKILL_DIR} → the skill's folder), then run from the stale clone after the board is restored
git -C "$SEAT" revert --no-edit HEAD >/dev/null && git -C "$SEAT" push -q origin main 2>/dev/null
inj="$(python3 - "$SK" "$ROOT/skills/orient-brief" <<'PY'
import re, sys
text, d = open(sys.argv[1], encoding="utf8").read(), sys.argv[2]
text = re.sub(r"\$(\d+)(?!\w)", lambda m: ["S3-1"][int(m.group(1))] if int(m.group(1)) < 1 else "", text)
text = text.replace("${CLAUDE_SKILL_DIR}", d)
m = re.search(r"^!`(.+)`$", text, re.M)
print(m.group(1) if m else "")
PY
)"
has "the skill has one injected command" "brief.sh" "$inj"
OUT="$(cd "$BUILDER" && bash -c "$inj" 2>&1)"
has "rendered skill: injects the brief" "acceptance: the brief text" "$OUT"
has "rendered skill: injects the live banner" "era-3 · Seat" "$OUT"
# allowed-tools must cover the injected command, or the loader's permission check blocks it
grep -q '^allowed-tools: Bash(bash \*orient-brief/brief.sh\*)' "$SK" && ok || bad "allowed-tools does not cover the injected brief.sh call"

# 9. the path modes keep their refusal text OFF stdout: a caller that takes the output as a path (E=$(brief.sh --evidence-dir R))
#    must get nothing, not a sentence it would make a folder of. The text goes to stderr; the exit codes stay.
pm() {  # <dir> <args...> -> SO (stdout only), SE (stderr only), RC
  local d="$1"; shift
  SO="$(cd "$d" && bash "$BS" "$@" 2>"$TMP/pm.err")"; RC=$?; SE="$(cat "$TMP/pm.err")"
}
pm "$BUILDER" --evidence-dir "bad row"; [ "$RC" = 2 ] && ok || bad "9 --evidence-dir bad row: exit $RC"
[ -z "$SO" ] && ok || bad "9 --evidence-dir bad row: stdout not empty: $SO"; has "9 --evidence-dir bad row: the text is on stderr" "NO BRIEF: bad or missing row id" "$SE"
pm "$BUILDER" --verdict "bad row" aaaaaaaaaaaa; [ "$RC" = 2 ] && ok || bad "9 --verdict bad row: exit $RC"
[ -z "$SO" ] && ok || bad "9 --verdict bad row: stdout not empty: $SO"; has "9 --verdict bad row: the text is on stderr" "NO BRIEF: bad or missing row id" "$SE"
pm "$TMP/plain" --evidence-dir S3-1; [ "$RC" = 2 ] && ok || bad "9 --evidence-dir outside git: exit $RC"
[ -z "$SO" ] && ok || bad "9 --evidence-dir outside git: stdout not empty: $SO"; has "9 --evidence-dir outside git: the text is on stderr" "not inside a git repository" "$SE"
pm "$TMP/plain" --verdict S3-1 aaaaaaaaaaaa; [ "$RC" = 2 ] && ok || bad "9 --verdict outside git: exit $RC"
[ -z "$SO" ] && ok || bad "9 --verdict outside git: stdout not empty: $SO"
pm "$BUILDER" --verdict S3-1 "zz"; [ "$RC" = 2 ] && ok || bad "9 --verdict bad sha: exit $RC"
[ -z "$SO" ] && ok || bad "9 --verdict bad sha: stdout not empty: $SO"; has "9 --verdict bad sha: the usage is on stderr" "usage: brief.sh --verdict" "$SE"
pm "$BUILDER" --verdict S3-1 aaaaaaaaaaaa; [ "$RC" = 1 ] && ok || bad "9 --verdict miss: exit $RC"
[ -z "$SO" ] && ok || bad "9 --verdict miss: stdout not empty: $SO"; has "9 --verdict miss: NO VERDICT is on stderr" "NO VERDICT for S3-1 at aaaaaaaaaaaa" "$SE"
pm "$BUILDER" --evidence-dir S3-1; [ "$RC" = 0 ] && ok || bad "9 --evidence-dir happy: exit $RC"
[ -n "$SO" ] && [ -z "$SE" ] && ok || bad "9 --evidence-dir happy: want a path on stdout and nothing on stderr (got '$SO' / '$SE')"
# --check keeps its text on stdout (the seat reads it as a report, not as a path)
OUT="$(cd "$TMP/plain" && bash "$BS" --check S3-1 2>/dev/null)"; has "9 --check outside git: stdout keeps the text" "not inside a git repository" "$OUT"

# 10. the branches that hold a sha the brief names (a brief, a resume file and a board row once named an old tip while another
#     row had taken the work on): after the banner, one line per remote branch with the date of its last commit.
git -C "$SEAT" switch -q -c side-a main 2>/dev/null; echo side > "$SEAT/side.txt"; git -C "$SEAT" add side.txt
git -C "$SEAT" commit -qm "side work" && SIDE="$(git -C "$SEAT" rev-parse HEAD)"; SIDE10="${SIDE:0:10}"
git -C "$SEAT" branch side-b "$SIDE"; git -C "$SEAT" push -q origin side-a side-b 2>/dev/null
git -C "$SEAT" switch -q main
printf '# S3-23 brief\nthe old tip is %s, a hex word that is no object: deadbeefdeadbeef\n' "$SIDE10" > "$SEAT/docs/orchestration/briefs/S3-23.md"
printf '# S3-24 brief\nno sha here, and the word deadbeefcafe is no object\n' > "$SEAT/docs/orchestration/briefs/S3-24.md"
git -C "$SEAT" add docs/orchestration/briefs/S3-23.md docs/orchestration/briefs/S3-24.md && git -C "$SEAT" commit -qm briefs && git -C "$SEAT" push -q origin main 2>/dev/null
run "$BUILDER" S3-23; [ "$RC" = 0 ] && ok || bad "10 sha brief: exit $RC"
has "10 the heading" "=== BRANCHES HOLDING THE SHAS THE BRIEF NAMES ===" "$OUT"
has "10 names the first branch" "$SIDE10 origin/side-a" "$OUT"
has "10 names the second branch" "$SIDE10 origin/side-b" "$OUT"
case "$OUT" in *"$SIDE10 origin/side-a "[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]*) ok ;; *) bad "10 the line carries the date of the last commit: $OUT" ;; esac
hasnt "10 main does not hold it" "$SIDE10 origin/main" "$OUT"
hasnt "10 a hex word that is no object is not listed" "deadbeef" "${OUT#*=== BOARD BANNER ===}"
run "$BUILDER" S3-24; [ "$RC" = 0 ] && ok || bad "10 no-sha brief: exit $RC"
hasnt "10 a brief with no sha prints no heading" "BRANCHES HOLDING" "$OUT"
OUT="$(cd "$BUILDER" && bash "$BS" --read S3-23 2>&1)"; has "10 the reader's start prints it too" "$SIDE10 origin/side-a" "$OUT"
# a git error never changes the exit code: a broken object store still ends in exit 0 with no heading
mkdir -p "$TMP/brokengit" && cp -r "$BUILDER/." "$TMP/brokengit/" && git -C "$TMP/brokengit" remote set-url origin "$TMP/no-such-origin.git"
for r in $(git -C "$TMP/brokengit" for-each-ref --format='%(refname)' refs/remotes); do git -C "$TMP/brokengit" update-ref -d "$r"; done
mkdir -p "$TMP/brokengit/docs/orchestration/briefs"; printf '# S3-23 brief\nthe old tip is %s\n' "$SIDE10" > "$TMP/brokengit/docs/orchestration/briefs/S3-23.md"
run "$TMP/brokengit" S3-23; [ "$RC" = 0 ] && ok || bad "10 a git error: exit $RC"
hasnt "10 a git error prints no heading" "BRANCHES HOLDING" "$OUT"
# the reader's start refuses a contract that holds a result line: it prints no list either (the list would show a builder's tips)
printf '# S3-25 brief\nthe old tip is %s\nGATE GREEN at 0123456789ab\n' "$SIDE10" > "$SEAT/docs/orchestration/briefs/S3-25.md"
git -C "$SEAT" add docs/orchestration/briefs/S3-25.md && git -C "$SEAT" commit -qm "brief with a result" && git -C "$SEAT" push -q origin main 2>/dev/null
OUT="$(cd "$BUILDER" && bash "$BS" --read S3-25 2>&1)"; has "10 --read on a contract with a result line is refused" "CONTRACT REFUSED" "$OUT"; hasnt "10 --read refused: no branch list" "BRANCHES HOLDING" "$OUT"
# the other modes print no list
OUT="$(cd "$BUILDER" && bash "$BS" --check S3-23 2>&1)"; hasnt "10 --check prints no list" "BRANCHES HOLDING" "$OUT"

echo "orient-brief: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
