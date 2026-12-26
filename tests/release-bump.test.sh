#!/usr/bin/env bash
# scripts/release-bump.sh: the string edits of a kit release. Every case runs the script on a sandbox git repo that holds the five
# files it edits, in the shape of the kit's own (a version in each, a pin line, a CHANGELOG with an Unreleased block).
# Run: bash tests/release-bump.test.sh
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2' got '$3'"; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
mk() {  # $1 = tree name; $2 = the CHANGELOG head
  local T="$SB/$1"; mkdir -p "$T/scripts" "$T/.claude-plugin" "$T/.github/ISSUE_TEMPLATE" "$T/tests"
  cp "$ROOT/scripts/release-bump.sh" "$T/scripts/"
  printf '{\n  "name": "k",\n  "version": "0.25.24",\n  "x": 1\n}\n' > "$T/.claude-plugin/plugin.json"
  printf '{\n  "plugins": [\n    {\n      "version": "0.25.24"\n    }\n  ]\n}\n' > "$T/.claude-plugin/marketplace.json"
  printf 'body:\n  - attributes:\n      placeholder: "0.25.24"\n' > "$T/.github/ISSUE_TEMPLATE/bug_report.yml"
  printf '%s\n' "grep -q '\"version\": \"0.25.24\"' \"\$ROOT/.claude-plugin/plugin.json\" && ok || bad \"plugin.json is not 0.25.24\"" > "$T/tests/disk-sweep.test.sh"
  printf '%b' "$2" > "$T/CHANGELOG.md"
  git -C "$T" init -q -b main . && git -C "$T" add -A && git -C "$T" commit -q -m base
  echo "$T"
}
run() { local T=$1; shift; OUT="$(cd "$T" && RELEASE_BUMP_DATE=2026-12-27 bash scripts/release-bump.sh "$@" 2>&1)"; RC=$?; }
CH='# Changelog\n\n## Unreleased\n\n- new thing\n\n## 0.25.24 - 2026-12-26\n\n- old\n'

# 1. a bump edits all five files and says what is left by hand
T="$(mk a "$CH")"; run "$T" 0.25.25
eq "1 exit 0" 0 "$RC"
has "1 plugin.json" '"version": "0.25.25"' "$(cat "$T/.claude-plugin/plugin.json")"
has "1 marketplace.json" '"version": "0.25.25"' "$(cat "$T/.claude-plugin/marketplace.json")"
has "1 bug report placeholder" 'placeholder: "0.25.25"' "$(cat "$T/.github/ISSUE_TEMPLATE/bug_report.yml")"
has "1 pin and message" "'\"version\": \"0.25.25\"'" "$(cat "$T/tests/disk-sweep.test.sh")"
has "1 pin message" 'plugin.json is not 0.25.25' "$(cat "$T/tests/disk-sweep.test.sh")"
has "1 CHANGELOG heading" '## 0.25.25 - 2026-12-27' "$(cat "$T/CHANGELOG.md")"
hasnt "1 no Unreleased left" '## Unreleased' "$(cat "$T/CHANGELOG.md")"
has "1 the entry text stays" '- new thing' "$(cat "$T/CHANGELOG.md")"
has "1 the older heading stays" '## 0.25.24 - 2026-12-26' "$(cat "$T/CHANGELOG.md")"
has "1 prints the README line left" "README" "$OUT"
hasnt "1 old version gone from plugin.json" '0.25.24' "$(cat "$T/.claude-plugin/plugin.json")"

# 2. --dry-run prints the edits and writes nothing
T="$(mk b "$CH")"; run "$T" 0.25.25 --dry-run
eq "2 exit 0" 0 "$RC"; has "2 names an edit" 'would edit .claude-plugin/plugin.json' "$OUT"
eq "2 tree still clean" "" "$(git -C "$T" status --porcelain)"

# 3. refusals change nothing
T="$(mk c "$CH")"
run "$T" 0.25.24; eq "3a same version: exit 2" 2 "$RC"; has "3a says why" 'current version' "$OUT"
run "$T" 0.25.9; eq "3b lower version (0.25.9 < 0.25.24 by number, not by text): exit 2" 2 "$RC"; has "3b says why" 'not above' "$OUT"
run "$T" 0.25.100; eq "3c 0.25.100 is above 0.25.24: exit 0" 0 "$RC"
T="$(mk d "$CH")"; echo x >> "$T/CHANGELOG.md"; run "$T" 0.25.25
eq "3d dirty tree: exit 2" 2 "$RC"; has "3d says why" 'uncommitted' "$OUT"; hasnt "3d plugin.json untouched" '0.25.25' "$(cat "$T/.claude-plugin/plugin.json")"
T="$(mk e '# Changelog\n\n## 0.25.24 - 2026-12-26\n')"; run "$T" 0.25.25
eq "3e no Unreleased block: exit 2" 2 "$RC"; has "3e says why" 'Unreleased' "$OUT"; eq "3e tree still clean" "" "$(git -C "$T" status --porcelain)"
run "$T" banana; eq "3f not a version: exit 2" 2 "$RC"

# 4. the maintainer docs name the helper
has "4 CONTRIBUTING names the helper" 'scripts/release-bump.sh <version>' "$(cat "$ROOT/CONTRIBUTING.md")"

echo "release-bump: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
