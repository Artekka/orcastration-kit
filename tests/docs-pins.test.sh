#!/usr/bin/env bash
# Pins for rules that live in skill/template text (no script to execute): the evidence dir, the question
# modes, permission asks as a command, the ToolSearch preload before ListAgents/SendMessage, the tested
# Claude Code version, and the troubleshooting rows for this release's mechanisms.
# Run: bash tests/docs-pins.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
pin() {  # <label> <file> <fixed string>
  grep -qF -- "$3" "$ROOT/$2" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL $1: '$3' not in $2"; }
}
T=templates/ORCHESTRATION.md; O=skills/orchestrate/SKILL.md; G=docs/GETTING-STARTED.md
pin "evidence dir in the overlay" $T "evidence dir:   ~/.orcastration-kit/scratch/<YYYY>/<Month>/<row>/"
grep -n 'evidence dir:' "$ROOT/$T" | grep -q '/tmp' && { fail=$((fail+1)); echo "FAIL the evidence dir names /tmp"; } || pass=$((pass+1))
pin "evidence dir in the brief template" templates/briefs/_TEMPLATE.md "the evidence dir (ORCHESTRATION.md), never \`/tmp\`"
pin "secrets: list files, not folders" $T "**List the credential FILES, not the folders they live in.**"
pin "secrets: the human runs the ssh step" $T "runs in their own terminal; a session asks for it and never reads the key itself"
pin "secrets: the guard is off until uncommented" $T "the guard stays OFF until the human removes the \`#\`"
pin "questions key, default blocking" $T "questions:      blocking"
pin "question modes table" $O "| \`blocking\` (default) |"
pin "non-blocking keeps a HUMAN QUEUE" $O "\`HUMAN QUEUE\` line"
pin "permission asks are a command" $O "Permission requests are a command, not prose."
for f in skills/orient/SKILL.md $O skills/orient-brief/SKILL.md skills/orient-read/SKILL.md skills/assemble-train/SKILL.md; do pin "ToolSearch preload in $f" "$f" "select:ListAgents,SendMessage"; done
pin "ToolSearch preload in retro" skills/retro/SKILL.md "select:SendMessage"
pin "tested Claude Code version" $G "Tested on Claude Code 2.1.322."
for row in "recycle-sibling.sh\` exits 3" "prints \`NO BANNER\`" "Gates never start" "The hooks do nothing" "SendMessage / ListAgents is not available"; do pin "troubleshooting: $row" $G "$row"; done
pin "kit-init platform check" skills/kit-init/SKILL.md "**Platform check"
pin "second_host in the overlay" $T "second_host:      <ssh-target>"
# Reader and evidence lessons (C03, C04, C07): the reader's verdict lookup, the shipped-switch test and the "not found" rule.
R=skills/orient-read/SKILL.md
pin "C03: orient-read looks for a verdict at the sha first" $R "brief.sh --verdict <ROW> <sha>"
pin "C03: a verdict found = no READ" $R "a sha that passed is not read twice"
pin "C03: every verdict is written to a file" $R "a verdict that exists only in a message is lost at the next recycle"
pin "C03: the seat's hand-off check looks for a verdict" $O "finds no verdict at that sha"
pin "C01: the seat's hand-off check runs brief.sh --check" $O "brief.sh --check <ROW>"
pin "C04: falsify has the shipped-switch mutant" skills/falsify/SKILL.md "Mutate the shipped read of a feature switch"
pin "C04: the verifier checks the shipped switch" agents/verifier.md "A feature switch needs one test that reads the shipped value."
pin "C07: the verifier's not-found rule" agents/verifier.md "\"Not found\" names its search."
pin "C07: the lesson" docs/LESSONS.md "\"Not found\" is a claim about a search; say what was searched."
# One way to run the kit (0.10.0): Team is the only mode. The start question's FIRST option is the team start; the
# practice (Solo) mode is gone and must not come back in the README, kit-init, the guide or the glossary.
K=skills/kit-init/SKILL.md; R=README.md
row="$(grep -F 'Start the team now?' "$ROOT/$K" | head -1)"
case "$row" in *"| **Seat + 2 siblings (Recommended)** ·"*) pass=$((pass+1));; *) fail=$((fail+1)); echo "FAIL kit-init start question: first option is not '**Seat + 2 siblings (Recommended)**'";; esac
pin "kit-init writes both guards on, on every path (manual backend included)" $K "KEY=git_guard VAL=on setkey; KEY=ctx_guard VAL=on setkey"
pin "every start turns the guards on" $K "every start (seat + 1–9 siblings) → \`git_guard: on\` and \`ctx_guard: on\`"
# The README keeps its dated "What's new" history lines (v0.9.0, v0.5.0) as they were; they are the only exception.
RH="$(mktemp)"; grep -vE '^v0\.(9\.0|5\.0):' "$ROOT/$R" > "$RH"
for stale in "team mode" "team-mode" "(the default)" "Two sessions:" "Pick your size" "solo mode" "Practice mode" "practice (Solo)" "Solo (practice)" "Solo practice" "Solo** (start here)" "recommended first time" "recommended start" "Team** (Advanced)" "Not now" "The way to begin" "Start solo"; do
  for f in README.md $G docs/GLOSSARY.md HOW-IT-WORKS.md docs/how-it-works.html .claude-plugin/plugin.json $K $T; do
    src="$ROOT/$f"; [ "$f" = README.md ] && src="$RH"
    grep -qiF -- "$stale" "$src" && { fail=$((fail+1)); echo "FAIL removed wording '$stale' is back in $f"; } || pass=$((pass+1))
  done
done
rm -f "$RH"
# The README has no "choose a mode" step: no mode table and no second mode heading.
grep -qE '^## (Two modes|Practice mode)' "$ROOT/$R" && { fail=$((fail+1)); echo "FAIL README has a mode-choice heading again"; } || pass=$((pass+1))
# 0.17.0: the plugin id is orcastration-kit, one spelling everywhere it is the id (install, enabledPlugins key,
# /orcastration-kit:<skill>, the state folder). The 0.16 id may appear only where it is history or the upgrade path:
# CHANGELOG entries (not its title), the README "Upgrading from 0.16" section, the marketplace renames map, the
# recorded Station fixture, kit-init's two upgrade lines (the copied-scripts note and step 4), and the lines tagged
# "the 0.16 folder" in lib-kit-home.sh and ctx-guard.py, where the id may appear only as the folder name (.<id>).
# A line that merely mentions "0.16" elsewhere is a stray.
OLD="orch""estration-kit"
pin "plugin.json name is the new id" .claude-plugin/plugin.json '"name": "orcastration-kit"'
pin "README install command" README.md "claude plugin install orcastration-kit@artekka-kits"
pin "GETTING-STARTED install command" $G "claude plugin install orcastration-kit@artekka-kits"
pin "README command prefix" README.md "/orcastration-kit:kit-init"
pin "README upgrade block" README.md "## Upgrading from 0.16"
pin "README upgrade: the one install step" README.md "/plugin install orcastration-kit@artekka-kits"
pin "README upgrade: the old-Claude-Code fallback" README.md "claude plugin uninstall $OLD --scope project"
pin "CHANGELOG upgrade block" CHANGELOG.md "Upgrading from 0.16"
# kit-init only creates missing files, so launch scripts copied on 0.16 keep the old prefix: kit-init must offer the refresh
pin "kit-refresh detects the 0.16 prefix and folder" scripts/kit-refresh.sh 'grep -qF -e "$OLD_PREFIX" -e "$OLD_FOLDER"'
pin "kit-init runs the refresh" skills/kit-init/SKILL.md 'bash "$K/scripts/kit-refresh.sh" --apply'
pin "kit-init refresh dry run first" skills/kit-init/SKILL.md 'bash "$K/scripts/kit-refresh.sh"`'
# kit-refresh's written limits (713b r4), one line each in the README and the CHANGELOG
for lim in \
  "kit-refresh limit: a bind mount at or above scripts/ is not seen (it compares paths only)." \
  "kit-refresh limit: do not edit scripts/ while it runs; an edit made between its check and its write is lost, and a folder or link put at a name between its check and its move is LEFT (a folder, or a link to one) or replaced (any other link)." \
  "kit-refresh limit: on a case-folding file system (macOS, Windows) it knows only the exact file names; rename a copy whose name differs in case first." \
  "kit-refresh limit: a read-only copy in a writable scripts/ is LEFT by the shell's \`-w\` test, which root always passes."; do
  pin "README: $lim" README.md "$lim"; pin "CHANGELOG: $lim" CHANGELOG.md "$lim"
done
# the written limit of the one-folder rule (713b r2), in the README and the CHANGELOG
LIMIT="one folder unless the 0.16 name's link is deleted while a 0.16 copy runs first, or HOME cannot hold links; kit-init's refresh closes it"
pin "README one-folder limit" README.md "$LIMIT"
pin "CHANGELOG one-folder limit" CHANGELOG.md "$LIMIT"
pin "CHANGELOG fresh-install link" CHANGELOG.md "a fresh install makes ~/.orcastration-kit and links the 0.16 name to it"
pin "README upgrade: re-run kit-init for the copied scripts" README.md "In each project adopted on 0.16, run \`/orcastration-kit:kit-init\` once more"
grep -qF "plugin id is \`$OLD\`" "$ROOT/README.md" && { fail=$((fail+1)); echo "FAIL the 0.16.3 two-spellings note is still in the README"; } || pass=$((pass+1))
# marketplace: entry name = plugin.json name, and the renames map sends the 0.16 id to it (Claude Code rewrites the keys)
rn="$(python3 -c "
import json,sys
m=json.load(open(sys.argv[1])); old=sys.argv[2]
names=[p['name'] for p in m['plugins']]
print('ok' if 'orcastration-kit' in names and old not in names and m.get('renames',{}).get(old)=='orcastration-kit' else 'bad %r %r'%(names,m.get('renames')))
" "$ROOT/.claude-plugin/marketplace.json" "$OLD")"
[ "$rn" = ok ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL marketplace entry or renames map: $rn"; }
# `claude plugin validate .` checks the renames chain; it runs only where the claude CLI is on PATH
if command -v claude >/dev/null 2>&1; then
  vout="$(cd "$ROOT" && timeout 60 claude plugin validate . 2>&1)" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL claude plugin validate .: $vout"; }
else
  echo "SKIP claude plugin validate: the claude CLI is not on PATH (the JSON-shape pin above still runs)"
fi
# the sweep: every other line naming the 0.16 id fails. stray_lines <tree root> prints each stray line as path:line:text,
# so the probes below can run it on a small temp tree (a stray line in a doc must turn it red).
stray_lines() {
  local root="$1" st up
  st="$(cd "$root" && grep -rnIF --exclude-dir=.git --exclude-dir=target --exclude-dir=node_modules -- "$OLD" . | awk -v old="$OLD" '
  { split($0, a, ":"); f=a[1]; sub(/^\.\//, "", f); line=$0; sub(/^[^:]*:[^:]*:/, "", line) }
  f == "CHANGELOG.md" && line !~ /^# / { next }
  f == "station/crates/core/tests/fixtures/synthetic_session.jsonl" || f == "station/crates/core/tests/fixtures/README.md" || f == "station/crates/core/tests/fixtures_test.rs" { next }
  f == ".claude-plugin/marketplace.json" && line ~ /^ *"[a-z-]+": "orcastration-kit"/ { next }
  f == "skills/kit-init/SKILL.md" && (line ~ /^   \*\*Scripts copied on 0\.16 / || line ~ /^4\. \*\*CLAUDE\.md section\*\* /) { next }
  (f == "scripts/lib-kit-home.sh" || f == "hooks/ctx-guard.py") && index(line, "the 0.16 folder") { rest = line; gsub("\\." old, "", rest); if (!index(rest, old)) next }
  { sub(/^\.\//, ""); print }')"
  up="$(awk '/^## Upgrading from 0\.16/{on=1;next} on && /^## /{on=0} on' "$root/README.md" 2>/dev/null)"
  printf '%s\n' "$st" | while IFS= read -r l; do
    [ -z "$l" ] && continue
    case "$l" in README.md:*) t="${l#README.md:}"; t="${t#*:}"; printf '%s\n' "$up" | grep -qxF -- "$t" && continue;; esac
    printf '%s\n' "$l"; done
}
stray="$(stray_lines "$ROOT")"
[ -z "$stray" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL the 0.16 id outside history/upgrade lines ($(printf '%s\n' "$stray" | wc -l) lines):"; printf '%s\n' "$stray" | cut -c1-160 | head -20; }
# Probes (0.17.0 READ): the allowlist is the named places only. A line that merely mentions "0.16" is no pass.
PT="$(mktemp -d)"; trap 'rm -rf "$PT"' EXIT
PROBE="Run /$OLD:orient after 0.16."
probe_tree() {  # a temp tree holding the real copies of every file with allowed 0.16-id lines
  local f
  rm -rf "$PT/t"; mkdir -p "$PT/t"
  for f in README.md CHANGELOG.md .claude-plugin/marketplace.json skills/kit-init/SKILL.md scripts/lib-kit-home.sh hooks/ctx-guard.py docs/GETTING-STARTED.md; do
    mkdir -p "$PT/t/$(dirname "$f")"; cp "$ROOT/$f" "$PT/t/$f"
  done
}
probe_tree; out="$(stray_lines "$PT/t")"
[ -z "$out" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL probe control: the copied files alone are not clean: $(printf '%s' "$out" | head -3)"; }
for f in docs/GETTING-STARTED.md README.md skills/kit-init/SKILL.md scripts/lib-kit-home.sh hooks/ctx-guard.py CHANGELOG.md; do
  probe_tree
  case "$f" in CHANGELOG.md) printf '# %s\n' "$PROBE" >> "$PT/t/$f";; *) printf '%s\n' "$PROBE" >> "$PT/t/$f";; esac
  out="$(stray_lines "$PT/t")"
  case "$out" in *"$f:"*"$PROBE"*) pass=$((pass+1));; *) fail=$((fail+1)); echo "FAIL probe: '$PROBE' appended to $f is not a stray line";; esac
done
# A line tagged "the 0.16 folder" may name the 0.16 id only as the folder (.<id>); a command on it is a stray (READ r1, LOW-2).
for f in scripts/lib-kit-home.sh hooks/ctx-guard.py; do
  probe_tree; TAGGED="# the 0.16 folder ~/.$OLD: run /$OLD:orient after it"
  printf '%s\n' "$TAGGED" >> "$PT/t/$f"; out="$(stray_lines "$PT/t")"
  case "$out" in *"$f:"*"/$OLD:orient"*) pass=$((pass+1));; *) fail=$((fail+1)); echo "FAIL probe: a tagged line in $f carrying /$OLD:orient is not a stray line";; esac
done
# README: the renames map migrates USER settings only (Claude Code's marketplace schema: "migrates user settings to the
# new name"); project and local settings get the manual step. Never claim the CLI rewrites them.
pin "README upgrade: renames migrates user settings" README.md "migrates the \`enabledPlugins\` key in your user settings"
pin "README upgrade: project and local settings by hand" README.md "Project and local settings (\`.claude/settings.json\`, \`.claude/settings.local.json\`) may keep the old key"
grep -qF "user, project and local settings" "$ROOT/README.md" && { fail=$((fail+1)); echo "FAIL README still says the CLI rewrites user, project and local settings"; } || pass=$((pass+1))
# kit-init step 4 names BOTH 0.16 markers, the opening and the closing one
pin "kit-init: the 0.16 opening marker" skills/kit-init/SKILL.md "opening \`<!-- $OLD vX -->\`"
pin "kit-init: the 0.16 closing marker" skills/kit-init/SKILL.md "closing \`<!-- /$OLD -->\`"
# Version: plugin.json, marketplace.json and the newest CHANGELOG heading must agree (0.10.0 shipped as one number).
pv="$(grep -m1 '"version"' "$ROOT/.claude-plugin/plugin.json" | sed 's/.*"version": *"\([^"]*\)".*/\1/')"
# The orcastration-kit entry BY NAME: the status-hud entry (or any other) can never satisfy this pin.
mv="$(python3 -c "import json,sys; print(next((p.get('version','') for p in json.load(open(sys.argv[1]))['plugins'] if p['name']=='orcastration-kit'), ''))" "$ROOT/.claude-plugin/marketplace.json")"
cv="$(grep -m1 -E '^## [0-9]+\.[0-9]+\.[0-9]+' "$ROOT/CHANGELOG.md" | sed -E 's/^## ([0-9]+\.[0-9]+\.[0-9]+).*/\1/')"
[ -n "$pv" ] && [ "$pv" = "$mv" ] && [ "$pv" = "$cv" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL version mismatch: plugin.json=$pv marketplace.json=$mv newest CHANGELOG heading=$cv"; }
# The bug-report placeholder and the first line under README "What's new" name the same version.
bv="$(grep -m1 -E 'placeholder: "[0-9]' "$ROOT/.github/ISSUE_TEMPLATE/bug_report.yml" | sed -E 's/.*"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/')"
[ "$bv" = "$pv" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL bug-report placeholder is '$bv', plugin.json is '$pv'"; }
rv="$(awk '/^## What.s new/{on=1;next} on && /^v[0-9]+\.[0-9]+\.[0-9]+/{sub(/^v/,"");sub(/:.*/,"");print;exit}' "$ROOT/README.md")"
[ "$rv" = "$pv" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL README What's new starts at '$rv', plugin.json is '$pv'"; }
# the orchestrate skill lists the seat's poll, and every script it names ships
for sc in pending-work.sh bottleneck-watch.sh main-checkout-sync.sh; do
  pin "orchestrate poll names $sc" $O "bash scripts/$sc"
  [ -f "$ROOT/scripts/$sc" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL the poll names scripts/$sc but it does not ship"; }
done
pin "falsify: mutate the guarded value itself" skills/falsify/SKILL.md "| **Mutate the guarded value itself** —"
pin "falsify: a refusal case is refused for its own reason" skills/falsify/SKILL.md "**A refusal case is refused for its own reason.** It asserts the message names the bad input"
pin "falsify: print the plant at the moment of the read" skills/falsify/SKILL.md "Print the planted or measured value at the moment the check reads it"
pin "falsify: one rule, the mutant runs in the tree it mutated" skills/falsify/SKILL.md "Run in the tree you mutated (steps 3-6 edit the working tree and restore it byte-clean)"
pin "falsify: name the second paths before predicting red" skills/falsify/SKILL.md "Before predicting red, name every second path doing the same work"
# 0.23.0 skills port: falsify restores without a raw git restore, proves a written fix red in a throwaway tree, and scores a
# failed build VOID; the seat and the reader check origin's branch before a READ; an answer needs a row; long jobs run detached.
F=skills/falsify/SKILL.md
pin "falsify: red proof of a written fix in a throwaway worktree" $F "RED PROOF of a fix already written: in a THROWAWAY worktree"
pin "falsify: put back a file of your own tree with worktree-discard" $F "bash scripts/worktree-discard.sh <your tree> -- <file>"
[ -f "$ROOT/scripts/worktree-discard.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL falsify names scripts/worktree-discard.sh but it does not ship"; }
pin "falsify: restore from the saved bytes" $F "cp <evidence dir>/mutant-N.orig <file>"
grep -qF -- 'git checkout -- <file> &&' "$ROOT/$F" && { fail=$((fail+1)); echo "FAIL falsify still restores with a raw git checkout (the discard guard refuses it on the dirty file)"; } || pass=$((pass+1))
pin "falsify: a runner starts and ends on an empty status" $F "starts on an empty \`git status --porcelain\` and must end on one"
pin "falsify: no raw restore inside a scratch runner" $F "Never put a raw restore in a scratch runner script"
pin "falsify: a failed build scores VOID" $F "a failed build scores VOID"
pin "orchestrate: READ hand-off checks origin's branch" $O "git ls-remote origin refs/heads/<branch>"
pin "orient-read: the reader checks origin's branch" skills/orient-read/SKILL.md "git ls-remote origin refs/heads/<branch>"
pin "orchestrate: an answer is not applied until a row builds it" $O "An answer is not applied until a row builds it."
pin "orchestrate: long background jobs run detached" $O "setsid nohup <command> > <log> 2>&1 < /dev/null &"
pin "orchestrate: where-to-run names the machine" $O "bash scripts/where-to-run.sh session"
# Kit lessons: a train merge takes the priority slot; a brief's gate line names its wait; fuzz runs go through capped-run.sh;
# the orient-brief READY table reads the project's marks, never a number.
AT=skills/assemble-train/SKILL.md; BT=templates/briefs/_TEMPLATE.md
pin "assemble-train: the train worktree takes the priority slot" $AT 'bash scripts/gate-priority.sh set <train worktree>'
pin "assemble-train: the slot is dropped at the end, also on a stop or a red" $AT 'bash scripts/gate-priority.sh drop <train worktree>'
pin "assemble-train: a long train renews the line before its 2 h limit" $AT "renew the line before 2 h"
pin "assemble-train: no train-started knob, the priority slot IS the hold" $AT "never a new hold knob in gate-throttle.sh"
pin "orchestrate: the train step names the priority slot" $O 'gate-priority.sh set <train worktree>'
pin "brief template: a gate line names its wait" $BT 'Waits on: <a train | a slot | nothing>'
pin "briefs README: a gate line names its wait" templates/briefs/README.md '`Waits on:`'
pin "falsify: a probe that executes generated shell goes through capped-run.sh" $F 'bash scripts/capped-run.sh [--cap N] [--timeout S] -- <command>'
pin "verifier: a probe that executes generated shell goes through capped-run.sh" agents/verifier.md 'scripts/capped-run.sh'
pin "lesson: a plain timeout orphans the children, ulimit -u counts the whole user" docs/LESSONS.md 'ulimit -u` counts EVERY process of the user'
pin "lesson: a case that starts its own session escapes the group sweep" docs/LESSONS.md "a case that starts its own session escapes the group sweep"
[ -x "$ROOT/scripts/capped-run.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL scripts/capped-run.sh does not ship (executable)"; }
pin "falsify: a probe over a minute goes through job-run.sh" $F 'bash scripts/job-run.sh --row <ROW>'
pin "orchestrate: a machine hold stops your own jobs first" $O 'stops YOUR OWN running jobs first, then you answer'
pin "orient-read: a machine hold stops your own jobs first" skills/orient-read/SKILL.md 'stop them FIRST'
pin "brief template: a minute-long proof starts through job-run.sh" $BT 'bash scripts/job-run.sh --row <ROW>'
pin "lesson 63: a limit that counts running time only" docs/LESSONS.md 'a limit that counts RUNNING time'
pin "lesson 63: a job that stops itself is named, never ended" docs/LESSONS.md 'ITSELF (or is stopped by hand) is never ended'
pin "lesson 63: rows share the slots" docs/LESSONS.md 'rows share the slots'
[ -x "$ROOT/scripts/job-run.sh" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL scripts/job-run.sh does not ship (executable)"; }
pin "orient-brief: READY marks come from the project's context_marks" skills/orient-brief/SKILL.md "the project's marks (\`context_marks\`, as the ctx guard reads them)"
grep -F '`fill` / `marks`' "$ROOT/skills/orient-brief/SKILL.md" | grep -q '350K\|120K' && { fail=$((fail+1)); echo "FAIL orient-brief READY table prints a fixed mark again"; } || pass=$((pass+1))
# 0.25.5 triage delta 4 (C06, C02, C08, C17, C16): each pin holds the rule's operative words, so a softened line turns it red.
pinabsent() {  # <label> <file> <fixed string that must NOT be there>
  grep -qF -- "$3" "$ROOT/$2" && { fail=$((fail+1)); echo "FAIL $1: '$3' is still in $2"; } || pass=$((pass+1))
}
BT2=templates/briefs/_TEMPLATE.md; V=skills/verify-feature/SKILL.md; VA=agents/verifier.md; AT=skills/assemble-train/SKILL.md; RD=skills/orient-read/SKILL.md; FA=skills/falsify/SKILL.md
for f in $V $VA $RD $BT2; do pin "C06: a cover-all word names its count or its source in $f" "$f" 'names its count or its source'; done
pin "C06: not shown names the error, the window and the sample size" $VA '"not shown" with the error, the window and the sample size'
for f in $V $VA $RD $BT2; do pin "C06: not shown is never written as no in $f" "$f" 'is never written as "no"'; pin "C06: a builder's count or cause is quoted as the builder's in $f" "$f" "is quoted as the builder's"; done
pin "C02: the pre-landing probe is required for every train" $AT 'Pre-landing probe** (REQUIRED; no train lands without it)'
pinabsent "C02: the pre-landing probe is not optional" $AT 'Pre-landing probe** (optional'
pin "C02: the probe also re-runs every test with recorded expected values" $AT 'The probe also: re-runs every test with RECORDED expected values after a clean merge'
pin "C02: the probe also shows a rider with its own new value failing beside its sibling" $AT 'shows a rider with its own new value FAILING beside the sibling rider it was built without'
pinabsent "C02: the two checks are not conditions of the only-proof list" $AT 'a test with RECORDED expected values is run again'
pin "C08: the replay runs the old guard and the new guard" $FA 'run the old guard and the new guard'
pin "C17: orient-read waits for the sha or the page pin (READY step)" $RD "message with the sha or the page pin arrives"
pin "C17: orient-read checks the sha or the page pin when it arrives" $RD "When the sha or the page pin arrives"
pin "C08: a changed guard replays old and new over the recorded calls in both directions" $FA 'over the recorded real calls, in both directions'
pin "C08: each new refusal and each new miss is named" $FA 'names each new refusal and each new miss'
pin "C08: a replay with no new refusal measures false alarms only" $FA 'measures false alarms only'
pin "C17: a live-page row has a page pin as its GO" $RD 'has no sha, so the GO is a page pin written in the brief (bytes, sha256, time)'
pin "C17: probe files go in a local commit on the detached HEAD" $RD 'local commit on your detached HEAD, never loose in the tree'
pin "C17: mutants are handed over as texts" $RD 'mutants are handed over as texts'
pin "C16: a closed builder folder closes the raw data" $BT2 'a closed builder folder also closes the raw data'
pin "C16: a row that records data is read by open question cards" $BT2 '"needs no answer" is wrong for a row that records data'
pin "C16: size the row again after the first count" $BT2 'size the row again after the first count'
# The .work/ layout texts (piece 6 B of the work folder line). Each pin names the text a project reads; the key-off words above stay pinned too.
pin "2436 overlay: evidence default names .work/rows with the key on" $T "with \`work_layout: enforced\` this default is the project's \`.work/rows/<row>/\`"
pin "2436 overlay: work_layout is documented" $T "\`work_layout\` is \`off\` or \`enforced\` (default \`off\`"
pin "2436 overlay: work_root is documented" $T "\`work_root: <folder>\` moves it"
pin "2436 overlay: work-init adopts, prints the key line" $T "\`bash <kit>/scripts/work-init.sh\` adopts the layout in one step"
pin "2436 overlay: no step writes the key" $T "no step writes the key"
pin "2436 overlay: team block shows the key" $T "# work_layout:    enforced"
pin "2436 overlay: evidence key text with the key on" $T "an \`evidence dir:\` line that is missing or is the kit default above"
pin "2436 brief template: the tree place" templates/briefs/_TEMPLATE.md "bash scripts/work-path.sh tree row <row> <session>"
pin "2436 brief template: the evidence place" templates/briefs/_TEMPLATE.md "the evidence dir is \`.work/rows/<row>/\`"
pin "2436 board template: the tree place" templates/AGENT_BOARD.md "\`.work/trees/rows/<row>/<session>\`"
pin "2436 orchestrate: the tree place" $O "\`.work/trees/rows/<row>/<session>\` with \`work_layout: enforced\`"
pin "2436 orient-brief: the tree place" skills/orient-brief/SKILL.md "\`.work/trees/rows/<row>/<session>\` with the key on"
pin "2436 kit-init: points at the key text" skills/kit-init/SKILL.md "ORCHESTRATION.md, \`work_layout\`"
pin "2436 assemble-train: the evidence place" skills/assemble-train/SKILL.md "\`bash scripts/work-path.sh row <row>\` (\`.work/rows/<row>/\`)"
pin "2436 audit-train: the evidence place" skills/audit-train/SKILL.md "\`bash scripts/work-path.sh row <row>\` (\`.work/rows/<row>/\`)"
pin "2436 verifier: the work trees are siblings too" agents/verifier.md "\`.work/trees/rows/*/*\` under \`work_layout: enforced\`"
pin "2436 GETTING-STARTED: a work folder section" $G "**Work folder: \`.work/\` (optional)**"
pin "2436 GETTING-STARTED: the key and the adoption command" $G "\`bash <kit>/scripts/work-init.sh\`"
pin "2436 GETTING-STARTED: builders place" $G "(\`.work/trees/rows/<row>/<session>\` when the work folder is on)"
pin "2436 README: a work folder section" README.md "## The work folder (\`.work/\`, optional)"
pin "2436 README: key off is today's behavior" README.md "default \`off\`: every place is where it was"
pin "2436 HOW-IT-WORKS: the knob names the key" HOW-IT-WORKS.md "\`work_layout\` (\`off\` | \`enforced\`:"
pin "2436 EXAMPLE-SESSION: where the worktrees live" docs/EXAMPLE-SESSION.md "with \`work_layout: enforced\` they sit under \`.work/trees/rows/<row>/<session>\`"
pin "2436 GLOSSARY: a Work folder entry" docs/GLOSSARY.md "| **Work folder** |"
pin "2436 LESSONS: the lesson" docs/LESSONS.md "Give a project one folder for its own work"
# The hook sentence, per hook, with its own keys and scope (each checked against hooks/discard-guard.py and hooks/worktree-guard.sh).
nopin() {  # <label> <file> <fixed string that must be gone>
  grep -qF -- "$3" "$ROOT/$2" && { fail=$((fail+1)); echo "FAIL $1: '$3' is still in $2"; } || pass=$((pass+1))
}
pin "2436 hooks: the tree guard needs safety_guards" $T "\`discard-guard\` also needs \`safety_guards: on\`"
pin "2436 hooks: the file guard refuses only what is new beside the project" $T "something NEW directly in the folder that holds the project"
pin "2436 hooks: both take the escape" $T "Both take the escape \`ALLOW_WORK_LAYOUT=1\`"
pin "2435 hooks: the escape, per hook (discard-guard: prefix or environment)" $T "\`discard-guard\` takes it as a command prefix or from the hook's environment"
pin "2435 hooks: the escape, per hook (worktree-guard: environment only)" $T "\`worktree-guard\` only from the hook's environment"
pin "2435 install: kit-init copies work-archive.sh (the manifest takes its file list from this line)" skills/kit-init/SKILL.md "work-tree-remove.sh work-archive.sh live_session_cwds.py"
pin "2435 install: kit-init makes work-archive.sh executable" skills/kit-init/SKILL.md "scripts/work-archive.sh"
pin "2435 install: bootstrap copies work-archive.sh" scripts/bootstrap.sh "work-tree-remove.sh work-archive.sh live_session_cwds.py"
pin "2435 install: bootstrap makes work-archive.sh executable" scripts/bootstrap.sh "work-tree-remove.sh,work-archive.sh"
pin "2436 hooks: README says what each hook refuses" README.md "the tree guard refuses a \`git worktree add\` outside \`trees/\`"
pin "2436 hooks: LESSONS says what each hook refuses" docs/LESSONS.md "a new file or folder directly beside the project"
nopin "2436 hooks: the worktrees key does not gate the layout hooks" $T "With \`worktrees: enforced\` and \`safety_guards: on\` the hooks refuse"
# Four small faults of a project's first READs: the hand-off check path, the verdict name, the stale-entry text, the fresh-clone checkout.
nopin "hand-off check: no bare skills/ path (a project has none)" $O "bash skills/orient-brief/brief.sh"
bare="$(grep -rlF "bash skills/orient-brief/brief.sh" "$ROOT/skills" "$ROOT/templates" "$ROOT/docs" "$ROOT/README.md" "$ROOT/agents" 2>/dev/null | sed "s#^$ROOT/##" | tr '\n' ' ')"
[ -z "$bare" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL no skill, template, doc or agent file names the bare skills/ path (a project has none): $bare"; }
pin "hand-off check: names the plugin folder form" $O "bash <orient-brief folder>/brief.sh --check <ROW>"
pin "READ template: the verdict is written through --evidence-dir" templates/briefs/_TEMPLATE.md 'brief.sh --evidence-dir <ROW>)verdict-<sha12>.md'
pin "READ template: other evidence goes in the same folder" templates/briefs/_TEMPLATE.md "Other evidence files (mutant logs, probes) go in the same folder."
pin "READ template: a tip in a fresh clone" templates/briefs/_TEMPLATE.md 'git switch -c read-<row> <sha>'
pin "READ template: a detached checkout can be refused" templates/briefs/_TEMPLATE.md "a detached checkout in a clone's first work tree can be refused by a project hook"
pin "brief.sh: a verdict miss names the expected file" skills/orient-brief/brief.sh "expected file verdict-"
pin "disk-sweep: a gone directory says who prunes" scripts/disk-sweep.sh 'its directory is gone; the entry is stale (the seat or Art runs \`git worktree prune\`; a builder or reader leaves it)'  # escaped: a bare backtick in a double-quoted message runs the command
pin "worktree lib: a gone directory says who prunes" scripts/lib-builder-worktree.sh 'its directory is gone; the entry is stale (the seat or Art runs \`git worktree prune\`; a builder or reader leaves it)'  # escaped: a bare backtick in a double-quoted message runs the command
# Text batch (lessons of a project's train, falsify, reader and brief work): one pin per added line; the needle is a phrase of the line.
pin "train: the next train's first trial starts on the prior train's tip" skills/assemble-train/SKILL.md "the first trial of a next train starts on the tip of the train before it"
pin "train: a merge message draws every fact from the rider's whole chain" skills/assemble-train/SKILL.md "from the contracts of the rider's whole chain"
pin "train: a rider that waits for a pick goes last" skills/assemble-train/SKILL.md "A rider that waits for a human pick goes last"
pin "audit: a union is proved against the right one of two merge bases" skills/audit-train/SKILL.md "prove the union against the right one"
pin "audit: a text proof of a union says nothing of two rules together" skills/audit-train/SKILL.md "A text proof of a union says nothing of the two rules together"
pin "audit: not wired needs two searches" skills/audit-train/SKILL.md "needs two searches with different words"
pin "audit: one read can judge two rows, the full gate waits for it" skills/audit-train/SKILL.md "One read can judge two rows"
pin "falsify: a mutant that did not start prints NOT STARTED" skills/falsify/SKILL.md "prints NOT STARTED"
pin "falsify: count reds per case" skills/falsify/SKILL.md "Count reds per case, never per file"
pin "falsify: a fix that loosens a check gets its own mutant" skills/falsify/SKILL.md "A fix that loosens a check names it to the seat"
pin "falsify: a race-window seam stays in the window" skills/falsify/SKILL.md "keeps the seam inside the window"
pin "falsify: a text pin's mutant counts its needle first" skills/falsify/SKILL.md "counts its needle"
pin "falsify: a mutant harness copies .git" skills/falsify/SKILL.md "copies .git with the tree"
pin "falsify: a redirection swap still runs the redirection" skills/falsify/SKILL.md "still runs the redirection"
pin "falsify: a probe plays the product's own setting" skills/falsify/SKILL.md "switches a product setting off"
pin "falsify: a live mutant is a question to the product" skills/falsify/SKILL.md "A live mutant is a question to the product first"
pin "reader: the heading of the reader checks" skills/orient-read/SKILL.md "Reader checks"
pin "reader: an earlier crash's exact order text first" skills/orient-read/SKILL.md "run its exact order text first"
pin "reader: three trees in one probe" skills/orient-read/SKILL.md "compares three trees in one probe"
pin "reader: git grep the tests for each changed name" skills/orient-read/SKILL.md "git grep the tests for every changed function"
pin "reader: a delta read plays every older tip" skills/orient-read/SKILL.md "plays every older tip beside the new one"
pin "reader: the merge tree is compared at every merging READ" skills/orient-read/SKILL.md "at every READ that merges"
pin "reader: compare the red lines of a mutant under old and new test" skills/orient-read/SKILL.md "red LINES of a mutant under the old and the new test"
pin "reader: the evidence folder stays closed until your own list is written" skills/orient-read/SKILL.md "before your own list of checks is written"
pin "reader: run every check that names the changed file" skills/orient-read/SKILL.md "every check script that names the changed file"
pin "template: a retold card carries its literal words and id" templates/briefs/_TEMPLATE.md "quotes the card's literal words with its id"
pin "template: a fact names the grep that showed it" templates/briefs/_TEMPLATE.md "names the grep or command that showed it"
pin "template: the population is what this row touches" templates/briefs/_TEMPLATE.md "the set THIS row touches"
pin "template: a card line copies the id, not the title" templates/briefs/_TEMPLATE.md "copies its id, not its title"
pin "template: a paused row checks who has the work" templates/briefs/_TEMPLATE.md "another row may have taken the work"
pin "template: a cloud launch brief names every file the launcher asks for" templates/briefs/_TEMPLATE.md "names every file the launcher asks for"
pin "template: a banner line never names a result before its READ is back" templates/briefs/_TEMPLATE.md "never names a builder's result for a row whose READ is not back"
pin "orchestrate: the READ waiver goes in the first message of the assignment" skills/orchestrate/SKILL.md "keeps no receipt for it says so in that message"
pin "orchestrate: a hook's text does not lift the seat's rule" skills/orchestrate/SKILL.md "does not lift a rule the seat ruled in the brief"
pin "orchestrate: a hand-over carries standing approvals and spend" skills/orchestrate/SKILL.md "standing approvals and spend"
pin "lessons 64: a count proves only what its stages hold" docs/LESSONS.md "64. **A count proves only what its stages hold.**"
pin "lessons 65: a near run plays the files together" docs/LESSONS.md "65. **A near run plays the row's files together in the gate's order"
pin "lessons 66: a new gate branch per sha" docs/LESSONS.md "66. **A new gate branch for each new sha, never a forced push.**"
pin "lessons 67: a cited file:line table is script-written" docs/LESSONS.md "67. **A cited file:line table is written by a script"
pin "lessons 68: a cloud time guess comes from block 1" docs/LESSONS.md "68. **A time guess for a cloud run comes from its first block"
pin "lessons 69: a grep-made test list names the configuration" docs/LESSONS.md "69. **A list of tests made by grep says in which configuration"
# The hand-off and brief scripts (a lessons triage): the verdict is written where --evidence-dir says, on the machine the seat reads it;
# the reader's job-run line says where the kit's copy is; the seat's hand-off check is one script; a project's own receipt check is a key.
pin "verdict machine: the reader skill" skills/orient-read/SKILL.md "on the machine the seat reads it"
pin "verdict machine: the brief template" templates/briefs/_TEMPLATE.md "on the machine the seat reads it"
pin "verdict machine: the seat's hand-off text" $O "on the machine the seat reads it"
pin "job-run: the reader skill says where the kit's copy is" skills/orient-read/SKILL.md "the kit's copy sits in the plugin's scripts folder"
pin "hand-off: the seat's text names the one script" $O "read-handoff.sh <branch> <sha> <ROW>"
pin "hand-off: the seat's text keeps the by-hand steps" $O "git ls-remote origin refs/heads/<branch>"
pin "hand-off: the overlay documents the receipt check key" $T "receipt check:"
pin "hand-off: the README lists the script" README.md "scripts/read-handoff.sh"
pin "hand-off: NOT CHECKED is said in the line" scripts/read-handoff.sh "NOT CHECKED (none configured)"
pin "lessons 68: the cloud machine" docs/LESSONS.md "the pace of the cloud machine"
nopin "lessons 68: no 'real one'" docs/LESSONS.md "the pace of the real one"
pin "falsify: a build that did not start is named once (VOID)" skills/falsify/SKILL.md "A mutant that did not start (a parse, a missing harness) prints NOT STARTED"
nopin "falsify: 'a build' is not in the NOT STARTED list" skills/falsify/SKILL.md "did not start (a build, a parse"

pin "job-run: the reader skill names all four helpers (capped-run)" skills/orient-read/SKILL.md "capped-run.sh"
pin "job-run: the reader skill names all four helpers (lib-load-check)" skills/orient-read/SKILL.md "lib-load-check.sh"
pin "job-run: the reader skill names all four helpers (lib-kit-home)" skills/orient-read/SKILL.md "lib-kit-home.sh"
pin "job-run: the reader skill names all four helpers (lib-mono-clock)" skills/orient-read/SKILL.md "lib-mono-clock.sh"
pin "2451 hook forms orient-brief: a refusal cancels the whole call" skills/orient-brief/SKILL.md "a refusal cancels the whole Bash call, so no part of it runs"
pin "2451 hook forms orient-brief: edit then stage with &&" skills/orient-brief/SKILL.md "\`edit && git add <paths> && git commit\` (never \`;\`, a newline or \`||\`)"
pin "2451 hook forms orient-brief: no pipe before a status read" skills/orient-brief/SKILL.md "never run \`<tool> | tail\` and then read \`&&\` or \`\$?\`"
pin "2451 hook forms orient-brief: no background write before its gate" skills/orient-brief/SKILL.md "never goes before its gate call in the same chain"
pin "2451 hook forms orient-brief: no restore chained with other work" skills/orient-brief/SKILL.md "of a file with uncommitted changes is refused, alone or in a chain"
pin "2451 hook forms orient-read: a refusal cancels the whole call" skills/orient-read/SKILL.md "a refusal cancels the whole Bash call, so no part of it runs"
pin "2451 hook forms orient-read: edit then stage with &&" skills/orient-read/SKILL.md "\`edit && git add <paths> && git commit\` (never \`;\`, a newline or \`||\`)"
pin "2451 hook forms orient-read: no pipe before a status read" skills/orient-read/SKILL.md "never run \`<tool> | tail\` and then read \`&&\` or \`\$?\`"
pin "2451 hook forms orient-read: no background write before its gate" skills/orient-read/SKILL.md "never goes before its gate call in the same chain"
pin "2451 hook forms orient-read: no restore chained with other work" skills/orient-read/SKILL.md "of a file with uncommitted changes is refused, alone or in a chain"
pin "2451 A1 clash kept as both terms" skills/assemble-train/SKILL.md "**A clash solved by keeping both terms:**"
pin "2451 A2 rows inside a rider" skills/assemble-train/SKILL.md "\`git log --first-parent <main>..<rider>\`"
pin "2451 A3 rider that moves by test files alone" skills/assemble-train/SKILL.md "say the green is a sum"
pin "2451 A5 merge-message checks on the trial tip" skills/assemble-train/SKILL.md "Run the project's merge-message checks on the trial tip"
pin "2451 A6 auditor's own chain first" skills/audit-train/SKILL.md "**Build your own chain first:**"
pin "2451 A7 standing control for tree_eq=NO" skills/audit-train/SKILL.md "standing control for \`tree_eq=NO\`"
pin "2451 A8 a pin player gets its own control" skills/audit-train/SKILL.md "**A pin player gets its own control:**"
pin "2451 F1 staged act asserted" skills/falsify/SKILL.md "**A staged act is asserted to have done something**"
pin "2451 F2 break the play" skills/falsify/SKILL.md "**Break the play, not only a computed value**"
pin "2451 F3 the cure of the arm" skills/falsify/SKILL.md "**The fix under test**"
pin "2451 F4 a negative case fails for one reason" skills/falsify/SKILL.md "**A negative case fails for ONE reason.**"
pin "2451 F6 rules counted before mutants" skills/falsify/SKILL.md "**A reader lists the contract's rules first, then counts the rules with no test.**"
pin "2451 F7 one-process mutants" skills/falsify/SKILL.md "**Where the language reloads a script in memory,**"
pin "2451 R1 readings by number carry their words" skills/orient-read/SKILL.md "carries their words: ask for each reading word for word"
pin "2451 R2 a closed file stays closed" skills/orient-read/SKILL.md "stays closed until your verdict file exists"
pin "2451 R3 a shortened sentence loses its limit" skills/orient-read/SKILL.md "A shortened sentence loses its limit and its exceptions first"
pin "2451 R4 which main" skills/orient-read/SKILL.md "the verdict names which main it joined"
pin "2451 R5 round two" skills/orient-read/SKILL.md "round two is a diff against what was READ"
pin "2451 R6 gate line first" skills/orient-read/SKILL.md "ask for the brief's gate line first"
pin "2451 R7 sparse sandbox" skills/orient-read/SKILL.md "say \"not proven either way\""
pin "2451 R8 brief at the read's sha" skills/orient-read/SKILL.md "Compare the brief at your read's sha with the brief on main"
pin "2451 B1 a find keeps its qualifier" templates/briefs/_TEMPLATE.md "A find keeps its qualifier through every hand-over"
pin "2451 B1b a line without a qualifier says reach not known" templates/briefs/_TEMPLATE.md "A list line without a qualifier says"
pin "2451 B3 the shipped-today arm" templates/briefs/_TEMPLATE.md "the arm as shipped today"
pin "2451 B5 two parts name the part" templates/briefs/_TEMPLATE.md "has the launch line name the part"
pin "2451 B4 a memory slug names its machine" templates/briefs/_TEMPLATE.md "says which machine holds it"
pin "2451 value it has today is looked up" templates/briefs/_TEMPLATE.md "A value the brief says something has today is looked up first"
pin "2451 hand-off files from git show --stat" templates/briefs/_TEMPLATE.md "never from memory"
pin "2451 B2 main holds the file" skills/orchestrate/SKILL.md "check that main holds the file"
pin "2451 B6 one round one part" skills/orchestrate/SKILL.md "**One round, one part.**"
pin "2451 lessons 70" docs/LESSONS.md "70. **A check that only prints is no gate."
pin "2451 lessons 71" docs/LESSONS.md "71. **A count takes its condition from the script that made it,"
pin "2451 lessons 72" docs/LESSONS.md "72. **A launch is proven by a run, not by the launch command."
pin "2451 lessons 73" docs/LESSONS.md "73. **A fuzz oracle's first loss is a claim about the oracle."
pin "2451 lessons 74" docs/LESSONS.md "74. **Play the human's example under the picked option before you build."
pin "2451 lessons 75" docs/LESSONS.md "75. **A board state cell is not the row's state."
pin "2457 falsify: a zero needs a counter or a control" skills/falsify/SKILL.md "**A zero needs a counter or a control arm.**"
pin "2457 falsify: a meter is run against itself" skills/falsify/SKILL.md "Play one tree against ITSELF in two starts: it must give 0."
pin "2457 falsify: a green mutant is played before it is without effect" skills/falsify/SKILL.md "is \"without effect\" only after a play"
pin "2457 falsify: one mutant per caller" skills/falsify/SKILL.md "**One mutant per caller**"
pin "2457 falsify: a grep -c helper returns 1 at count 0" skills/falsify/SKILL.md "returns 1 when the count is 0"
pin "2457 falsify: a git-subcommand guard starts from the spelling table" skills/falsify/SKILL.md "starts from the table of every spelling git accepts"
pin "2457 reader: keep the tree until the row is on main (step 6)" skills/orient-read/SKILL.md "keep the worktree until the seat says the row is on main or the read is closed"
pin "2457 reader: keep the tree (the command comment)" skills/orient-read/SKILL.md "# keep it until the seat says the row is on main or the read is closed"
pin "2457 reader: a pointer to another brief" skills/orient-read/SKILL.md "points at another brief by id"
pin "2457 reader: remerge-diff for a join" skills/orient-read/SKILL.md "git show --remerge-diff <merge>"
pin "2457 reader: rule or case" skills/orient-read/SKILL.md "asks \"rule or case\" by one grep"
pin "2457 reader: the model reached 0 times" skills/orient-read/SKILL.md "what the model reached 0 times"
pin "2457 reader: a positive control for a line compare" skills/orient-read/SKILL.md "plant one known change first as a positive control"
pin "2457 brief: a place names only commands that run there" templates/briefs/_TEMPLATE.md "names only commands that run there"
pin "2457 brief: an option holds one case" templates/briefs/_TEMPLATE.md "holds ONE case"
pin "2457 brief: a row with two examples is two claims" templates/briefs/_TEMPLATE.md "is two claims"
pin "2457 brief: the merge base, never the remote ref" templates/briefs/_TEMPLATE.md "names the merge base, never the remote ref"
pin "2457 brief: rebase first, then the precheck" templates/briefs/_TEMPLATE.md "Rebase FIRST, then run the precheck once"
pin "2457 brief: a guard row's spelling table" templates/briefs/_TEMPLATE.md "table of every spelling git accepts for the refused form BEFORE the first build"
pin "2457 orchestrate: a no-open-branch claim is asked again" skills/orchestrate/SKILL.md "is true for the minute it was written"
pin "2457 orchestrate: who loops over the old places" skills/orchestrate/SKILL.md "who loops over the old places"
pin "2457 orchestrate: cost past the mark goes to a fresh session" skills/orchestrate/SKILL.md "goes to a fresh session;** the builder says so in STEP 0"
pin "2457 orchestrate: the READ message names branch and tip" skills/orchestrate/SKILL.md "names the branch AND the tip"
pin "2457 orchestrate: riders trial-merged against each other" skills/orchestrate/SKILL.md "trial-merged against each other"
pin "2457 lessons 76" docs/LESSONS.md "76. **A zero needs a counter or a control."
pin "2457 lessons 77" docs/LESSONS.md "77. **A check first proves its instrument."
pin "2457 lessons 78" docs/LESSONS.md "78. **A check that skips a case names the case and the reason."
pin "2457 lessons 79" docs/LESSONS.md "79. **The first start of a new probe gets a short limit, alone."
pin "2457 lessons 80" docs/LESSONS.md "80. **A claim in a message is checked against the code, like any other claim."
pin "2457 lessons 81" docs/LESSONS.md "81. **A rule that hides entries from a list is read by two questions:** what does it hide, and which hidden entry does nothing name."
pin "2457 lessons 82" docs/LESSONS.md "82. **Do not commit while a check run plays in the same tree:** the run ends VOID."
pin "2457 lessons 83" docs/LESSONS.md "83. **One matcher that reads 0 may be right or broken."
pin "2457 lessons 84" docs/LESSONS.md "84. **Each reason in an exceptions list is a claim."
pin "2457 lessons 85" docs/LESSONS.md "85. **\"X never happens\" looks in the raw rows,** and a screen of numbers is proved by a count over the states the program can reach, run again on fresh seeds."
pin "2457 lessons 86" docs/LESSONS.md "86. **Count how often a rare case comes before a page is planned for it."
pin "2457 lessons 87" docs/LESSONS.md "87. **A program killed for memory: name the cause and shorten the run."
pin "2457 lessons 88" docs/LESSONS.md "88. **A long-line file is searched with a fixed string."
pin "2457 lessons 89" docs/LESSONS.md "89. **A find is held against the brief's acceptance points, not its title."
pin "2457 lessons 90" docs/LESSONS.md "90. **A brief may ask for a test the code cannot run: build the smallest input the code accepts, and say so."
pin "2457 falsify: a reader's own model is tested with planted faults" skills/falsify/SKILL.md "**A reader's own model is tested with planted faults**"
pin "2457 falsify: the cure's own mutant through your own walk" skills/falsify/SKILL.md "The cure's own mutant goes through your own walk"
pin "2457 falsify: a never line is tried by every input" skills/falsify/SKILL.md "**A \"never\" line is tried by every input that reaches it.**"
pin "2457 falsify: a clean-up puts back what the file says" skills/falsify/SKILL.md "A clean-up puts back what the FILE says, never a typed value"
pin "2457 falsify: a control is built before the subject" skills/falsify/SKILL.md "**A control is built before the subject**"
pin "2457 falsify: a replay of the met cases before and after the cure" skills/falsify/SKILL.md "A replay of the cases that met the fault runs before and after the cure"
pin "2457 falsify: a switch-off arm needs a case where the arms differ" skills/falsify/SKILL.md "**A switch-off arm needs a case where the arms differ.**"
pin "2457 falsify: a test asserts the state it made" skills/falsify/SKILL.md "**A test asserts the state it made before it asks the rule.**"
pin "2457 falsify: a git ref read freezes the ref" skills/falsify/SKILL.md "**A probe that reads a git ref freezes the ref first**"
pin "2457 falsify: a new refusal exit is played against every counting caller" skills/falsify/SKILL.md "**A new refusal exit is played against every caller that prints a count.**"
pin "2457 falsify: absent passes needs an absent case" skills/falsify/SKILL.md "**A check where \"absent\" passes has a case with the thing absent**"
pin "2457 reader: a closed file is named by its file" skills/orient-read/SKILL.md "A closed file is named by its file"
pin "2457 reader: a delta note lists every command and trap" skills/orient-read/SKILL.md "A delta note beside a verdict that does not hold"
pin "2457 reader: print code by its functions" skills/orient-read/SKILL.md "Print a code file by its functions"
pin "2457 reader: the verdict names the function to change" skills/orient-read/SKILL.md "names, for each find, the function to change"
pin "2457 reader: a complete list asks for kinds of fault" skills/orient-read/SKILL.md "asks for KINDS of fault"
pin "2457 reader: a cure that adds a condition is held against a case without it" skills/orient-read/SKILL.md "A cure that adds a condition is held against a case where the condition fails"
pin "2457 brief: an unchecked example is not checked" templates/briefs/_TEMPLATE.md "an example the drafter did not look up is marked \"not checked\""
pin "2457 brief: true until he picks gives OFF" templates/briefs/_TEMPLATE.md "gives the shipped value of its switch (OFF)"
pin "2457 brief: acceptance held against the fence" templates/briefs/_TEMPLATE.md "Each acceptance point is held against the fence"
pin "2457 brief: a brief that closes a file quotes the thing" templates/briefs/_TEMPLATE.md "closes the file that holds it quotes the thing"
pin "2457 brief: rebuild from file X names the lines" templates/briefs/_TEMPLATE.md "names the file AND the lines, and is tried once"
pin "2457 brief: a fix round names the class" templates/briefs/_TEMPLATE.md "A fix round names the class of the find"
pin "2457 brief: a superlative names its search" templates/briefs/_TEMPLATE.md "names the search that finds it"
pin "2457 brief: a test the code cannot run gets the smallest input" templates/briefs/_TEMPLATE.md "gives the smallest input the code accepts"
pin "2457 brief: the base sha is the base, the ref its name" templates/briefs/_TEMPLATE.md "the sha is the base; the ref is only its name"
pin "2457 orchestrate: finds checked against rows minted since" skills/orchestrate/SKILL.md "checked against the rows minted since it was written, by their words"
pin "2457 orchestrate: who else hears the event" skills/orchestrate/SKILL.md "list who else hears it"
pin "2457 orchestrate: the spaced-path recipe" skills/orchestrate/SKILL.md "A path with a space gets its worktree recipe"
pin "2457 brief: squash your own commits before a conflicting rebase" templates/briefs/_TEMPLATE.md "Squash your own commits before a rebase that will conflict"
pin "2457 brief: one sentence a line" templates/briefs/_TEMPLATE.md "One sentence a line: read each changed line aloud"
pin "2457 brief: a repro script starts with set -euo pipefail" templates/briefs/_TEMPLATE.md "A repro script starts with \`set -euo pipefail\`"
pin "2457 brief: measure a test file alone" templates/briefs/_TEMPLATE.md "Measure a test file alone, then write its timeout"
pin "2457 brief: a STEP 0 reproduction per part" templates/briefs/_TEMPLATE.md "A STEP 0 with a reproduction per part drops a part"
pin "2457 orchestrate: the fill limit is checked before the next read" skills/orchestrate/SKILL.md "the seat checks the brief's fill limit for a second read"
pin "2459 the READ message for a kit row, orchestrate" $O "**The READ message for a kit row names the kit's command**, \`bash <plugin scripts folder>/read-handoff.sh <branch> <sha> <ROW>\` (add \`--brief <file>\` when the row's brief lives in another repo)"
pin "2459 the READ message for a kit row, brief template" templates/briefs/_TEMPLATE.md "The READ message for a kit row names \`bash <plugin scripts folder>/read-handoff.sh <branch> <sha> <ROW>\` (add \`--brief <file>\` when the row's brief lives in another repo)"
pin "2461 the seam list names KIT_DM_PAUSE_START" scripts/gate-throttle.sh "KIT_DM_PAUSE_START   seconds the monitor waits before it first looks for"
pin "2461 CHANGELOG: the startup wait ends with its folder" CHANGELOG.md "the deploy monitor's startup wait ends when its state folder is gone"
pin "2461 CHANGELOG: the seam is inert unless set" CHANGELOG.md "inert unless set"
pin "2461 CHANGELOG: release-bump's last line, generate after the release commit" CHANGELOG.md "runs AFTER the release commit"
pin "2461 CHANGELOG: a format line ends at its last result word" CHANGELOG.md "refuses a verdict with text after its last result word"
pin "2461 brief.sh names the known gap" skills/orient-brief/brief.sh "KNOWN GAP (kept, not fixed): the text INSIDE"
pin "2461 CHANGELOG: the header names all three subjects" CHANGELOG.md "the release helper's last line, and the end of a verdict format line.**"
pin "2461 CHANGELOG: one trailing period, colon or semicolon" CHANGELOG.md "One trailing period, colon or semicolon is allowed"
# Recycle and the launcher: a kit row builds off the kit origin, the local kit clone may be far behind.
pin "2463 CHANGELOG A: the form that works is printed, never run" CHANGELOG.md "It is printed, never run."
pin "2463 CHANGELOG A: no second machine, the refusal is unchanged" CHANGELOG.md "With no second machine set, the refusal text is unchanged."
pin "2463 CHANGELOG C: three refusals name their allowed form" CHANGELOG.md "each add an \`Allowed form:\` line."
pin "2463 kit-init: the local kit clone may be far behind" skills/kit-init/SKILL.md "A local clone of the kit may be far behind its origin. To change the kit itself, build in a fresh worktree off the kit origin branch, never in that clone."
pin "2463 brief template: a kit row builds in a fresh worktree off the kit origin" templates/briefs/_TEMPLATE.md "A kit row builds in a fresh worktree off the kit origin branch; the local kit clone may be far behind its origin, so never build in it."
pin "2463 read-handoff: the behind note is on stderr" scripts/read-handoff.sh "commits behind its origin; read and build in a fresh worktree off the origin, not here\" >&2"
pin "2463 CHANGELOG F: the behind note, stdout stays one line" CHANGELOG.md "(stdout stays the one OK line) when the checkout is over 20 commits behind its upstream"
# 0.26.0: a rule needs its check. The start skills print the count, the overlay names the switch, kit-init copies both scripts.
pin "rule census: orient prints the count" skills/orient/SKILL.md "python3 scripts/rule_census.py count"
pin "rule census: the seat's take step prints the count" $O "python3 scripts/rule_census.py count"
pin "rule census: the overlay names the switch" $T "rule_checks:      on"
pin "rule census: kit-init copies the census script" $K "rule_census.py rule_enforce.py; do SRC="
pin "rule census: kit-init says the hook is on by default" $K "is on by default there (\`rule_checks: off\` turns it off"
pin "rule census: the docs page names both tags" docs/RULE-CHECKS.md "\`enforcement row: ABC-12\`"
echo "docs-pins: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
