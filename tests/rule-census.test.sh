#!/usr/bin/env bash
# Tests for scripts/rule_census.py: the census command a project puts in its gate (`check`), the one-line count the start skills print
# (`count`) and `add --row`. A first run on a project with no census WRITES the first census (every rule `text`) and never blocks.
# Fixtures: a bare project (CLAUDE.md only), a project with a rules folder, skills and a board, a project with no rule at all.
# Run: bash tests/rule-census.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || { echo "rule-census: SKIP (no python3 or git)"; exit 0; }
C="$ROOT/scripts/rule_census.py"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mk() {  # mk <name> -> a fresh git repo with a check script
  local d="$TMP/$1"; mkdir -p "$d/scripts" && git init -q "$d" && printf '# a check\n' > "$d/scripts/check.sh"; printf '%s' "$d"
}
cen() { (cd "$1" && shift && env -u CLAUDE_PLUGIN_ROOT python3 -I "$C" "$@" 2>&1); }   # cen <dir> <args...> -> output (rc in $?)
rc_of() { (cd "$1" && shift && env -u CLAUDE_PLUGIN_ROOT python3 -I "$C" "$@" >/dev/null 2>&1; echo $?); }
TSV=docs/orchestration/RULE_CHECKS.tsv; BASE=docs/orchestration/rule-unrowed-baseline.txt

# ---- 1. a bare project: the first run writes the census and never blocks
B="$(mk bare)"; printf '# P\n\nNever push to main.\nAlways run the checks; never skip one.\nWe like tea.\n' > "$B/CLAUDE.md"
out="$(cen "$B" count)"; has "count before any census says none yet" "none yet; the rule sources hold 2 rules" "$out"
eq "count exits 0" 0 "$(rc_of "$B" count)"
out="$(cen "$B")"; rc=$?; eq "first run exits 0" 0 "$rc"
has "first run says so and counts" "first run: wrote docs/orchestration/RULE_CHECKS.tsv with 2 rules from 1 rule sources" "$out"
has "first run: every rule is text" "text 2 (of those 0 dropped); 2 not fully enforced, 2 of them wait" "$out"
eq "the census has two rows, all text and todo" "2" "$(grep -c "	text	-		todo	" "$B/$TSV")"
eq "the waiting list holds both ids" "R001 R002" "$(grep -v '^#' "$B/$BASE" | tr '\n' ' ' | sed 's/ $//')"
eq "the second run is green" 0 "$(rc_of "$B" check)"
out="$(cen "$B" count)"; has "count after the census" "2 rules are not fully enforced (part 0, text 2, 0 dropped excluded); 2 of them wait for an enforcement row" "$out"
# a new rule with no row fails; its row is added by `add --row`
printf 'Do not merge a red build.\n' >> "$B/CLAUDE.md"
out="$(cen "$B" check)"; rc=$?; eq "a new rule with no row exits 1" 1 "$rc"; has "names the rule" "CLAUDE.md holds an order with no census row" "$out"; has "names the add command" "rule_census.py add --row" "$out"
eq "add without --row exits 2" 2 "$(rc_of "$B" add)"
eq "add with a bad id exits 2" 2 "$(rc_of "$B" add --row soon)"
out="$(cen "$B" add --row ABC-12)"; has "add reports the row" "added 1 text row(s) naming ABC-12" "$out"
eq "after add the census is green (the new row names its row)" 0 "$(rc_of "$B" check)"
out="$(cen "$B" add --row ABC-12)"; has "add twice adds nothing" "every rule already has a row; nothing added" "$out"
# a reworded rule: its anchor matches nothing
sed -i 's/Never push to main\./Never push to the main branch./' "$B/CLAUDE.md"
out="$(cen "$B" check)"; rc=$?; eq "a reworded rule exits 1" 1 "$rc"; has "the anchor matches no order line" "matches no order line of CLAUDE.md" "$out"
sed -i 's/Never push to the main branch\./Never push to main./' "$B/CLAUDE.md"; eq "restored: green again" 0 "$(rc_of "$B" check)"
# a part/text row with no enforce_row that is not on the waiting list fails; one on the list passes
printf 'Never ship a bad build.\n' >> "$B/CLAUDE.md"
printf 'R009\tCLAUDE.md\tNever ship a bad build.\tr\ttext\t-\t\thook\t\t-\n' >> "$B/$TSV"
out="$(cen "$B" check)"; has "a text rule with no enforce_row and off the waiting list" "R009: a text rule with no check needs an enforcement row" "$out"
printf 'R009\n' >> "$B/$BASE"; eq "on the waiting list: green" 0 "$(rc_of "$B" check)"
# the waiting list only shrinks: a row that has its row must leave it; a gone row must leave it
sed -i 's/^\(R009\tCLAUDE.md\t[^\t]*\t[^\t]*\ttext\t-\t\thook\t\)\t/\1ABC-13\t/' "$B/$TSV"
out="$(cen "$B" check)"; has "a rowed rule still on the waiting list" "R009: is on the waiting list but no longer waits for a row" "$out"
sed -i '/^R009$/d' "$B/$BASE"; eq "removed from the waiting list: green" 0 "$(rc_of "$B" check)"
printf 'R077\n' >> "$B/$BASE"; out="$(cen "$B" check)"; has "a waiting-list id that is no row" "names R077, which is no census row" "$out"
sed -i '/^R077$/d' "$B/$BASE"
# cover_by must exist; a full row needs a check file; drop needs a reason
printf 'Never ship a bad build.\n' > /dev/null
sed -i 's/^\(R009\tCLAUDE.md\t[^\t]*\t[^\t]*\t\)text\t-\t\thook\tABC-13/\1full\tscripts\/gone.sh\t\t\t/' "$B/$TSV"
out="$(cen "$B" check)"; has "a cover_by file that does not exist" "R009: cover_by file scripts/gone.sh does not exist" "$out"
sed -i 's#scripts/gone.sh#scripts/check.sh#' "$B/$TSV"; eq "a full row with an existing check: green" 0 "$(rc_of "$B" check)"
sed -i 's/^\(R009\tCLAUDE.md\t[^\t]*\t[^\t]*\t\)full\tscripts\/check.sh\t\t\t/\1text\t-\t\tdrop\t/' "$B/$TSV"
out="$(cen "$B" check)"; has "a drop row says why" "R009: a drop row says why in its note" "$out"
sed -i 's/^\(R009\tCLAUDE.md\t[^\t]*\t[^\t]*\ttext\t-\t\)\tdrop/\1the rule is retired\tdrop/' "$B/$TSV"; eq "a drop row with a reason: green, never waits" 0 "$(rc_of "$B" check)"
# an anchor that is also the start of a second line: R009's anchor "Never ship a bad build." sits inside the new line; the exact line wins
printf 'Never ship a bad build. Never retry it.\n' >> "$B/CLAUDE.md"
out="$(cen "$B" check)"; rc=$?; eq "an anchor inside a longer new line: only the new line lacks a row" 1 "$rc"
has "the new line has no row" "CLAUDE.md holds an order with no census row" "$out"
has "and the line named is the new one" "): Never ship a bad build. Never retry it." "$out"
eq "no row's anchor matches two lines (the exact line wins)" 0 "$(printf '%s' "$out" | grep -c 'matches 2 order lines')"
out="$(cen "$B" add --row ABC-14)"; has "add gives the longer line its row" "added 1 text row(s) naming ABC-14" "$out"
eq "both lines now have a row: green" 0 "$(rc_of "$B" check)"

# an anchor that is the whole of one rule line and a piece of another matches the whole line only
S="$(mk exact)"; printf 'Never ship it today\nNever ship it today, always.\n' > "$S/CLAUDE.md"; cen "$S" >/dev/null
eq "two rules, one the start of the other: both anchors match once" 0 "$(rc_of "$S" check)"

# ---- 2. a project with a rules folder, a skill and a board: every in-repo source is censused; archives and non-sources are not
F="$(mk full)"; mkdir -p "$F/docs/rules" "$F/docs/orchestration/briefs" "$F/.claude/skills/demo"
printf '# G\n\nNever run two gates at once.\n' > "$F/docs/rules/GATE.md"
printf 'Never read this archive.\n' > "$F/docs/rules/FULL_2026-10-02.md"
printf -- '---\nname: demo\n---\n\n1. You must write a test first.\n' > "$F/.claude/skills/demo/SKILL.md"
printf '# P\n\nPlain text here.\n' > "$F/CLAUDE.md"; printf 'Never mind this readme.\n' > "$F/README.md"
printf '| S2E10-3 | open | a row |\n' > "$F/docs/orchestration/AGENT_BOARD.md"
printf 'RULE: the board lists rows.\nplain status line\n' > "$F/docs/orchestration/HANDOVER.md"
out="$(cen "$F")"; has "the first census reads the rules folder, the skill and the handover file" "wrote docs/orchestration/RULE_CHECKS.tsv with 3 rules from 3 rule sources" "$out"
eq "the archive and the readme are not sources" "0" "$(grep -c 'FULL_2026\|README' "$F/$TSV")"
eq "items lists the three sources" "3" "$(cen "$F" --items | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))')"
# the config moves the census file and the waiting list, and names a source off
mkdir -p "$F/ci"; printf '%s' '{"sourcesOff":["handover"],"census":{"files":["ci/rules.tsv"],"unrowedBaseline":"ci/waiting.txt"}}' > "$F/docs/orchestration/rule-checks.config.json"
out="$(cen "$F")"; has "the config's census file is written" "wrote ci/rules.tsv with 2 rules from 2 rule sources" "$out"
eq "the waiting list moved too" "2" "$(grep -vc '^#' "$F/ci/waiting.txt")"

# ---- 3. a project with no rule at all writes no census; a project with no git still answers
E="$(mk empty)"; printf '# P\n\nPlain text here.\n' > "$E/CLAUDE.md"
out="$(cen "$E")"; rc=$?; eq "no rule: exit 0" 0 "$rc"; has "says there is nothing to check" "no census written, nothing to check" "$out"
eq "no census file is written" "no" "$([ -e "$E/$TSV" ] && echo yes || echo no)"
has "count says no rule yet" "no rule source of this project holds an order yet" "$(cen "$E" count)"
# --root names the project from anywhere
# the census of $B now: R001 and R002 (text, waiting), ABC-12 and ABC-14 rows (text, rowed), R009 (dropped): 4 not fully enforced, 2 wait
has "--root names the project" "rule census: 4 rules are not fully enforced (part 0, text 4, 1 dropped excluded); 2 of them wait for an enforcement row" "$(cd "$TMP" && python3 -I "$C" count --root "$B" 2>&1)"
# no git at all: the cwd is the project; the first run writes the census and count reads it
N="$TMP/nogit"; mkdir -p "$N"; printf '# P\n\nNever push to main.\n' > "$N/CLAUDE.md"
out="$(cen "$N")"; rc=$?; eq "no git: the first run exits 0" 0 "$rc"; has "no git: the first run writes the census in the cwd" "first run: wrote docs/orchestration/RULE_CHECKS.tsv with 1 rules from 1 rule sources" "$out"
has "no git: count reads it" "rule census: 1 rules are not fully enforced (part 0, text 1, 0 dropped excluded); 1 of them wait for an enforcement row" "$(cen "$N" count)"
eq "no git: the census file is in the cwd" "yes" "$([ -e "$N/$TSV" ] && echo yes || echo no)"
# a project copy of the scripts runs on its own copy of the logic
P="$(mk copy)"; printf 'Never x.\n' > "$P/CLAUDE.md"; cp "$ROOT/scripts/rule_census.py" "$ROOT/scripts/rule_enforce.py" "$P/scripts/"
out="$(cd "$P" && env -u CLAUDE_PLUGIN_ROOT python3 -I scripts/rule_census.py 2>&1)"; has "a copy in scripts/ finds its sibling logic" "first run: wrote" "$out"
rm "$P/scripts/rule_enforce.py"
out="$(cd "$P" && env -u CLAUDE_PLUGIN_ROOT python3 -I scripts/rule_census.py count 2>&1)"; has "no logic anywhere: a clear error, not a trace" "rule_enforce.py not found" "$out"
out="$(cd "$P" && CLAUDE_PLUGIN_ROOT="$ROOT" python3 -I scripts/rule_census.py count 2>&1)"; has "the plugin's copy is the fallback" "rule census:" "$out"
finish rule-census
