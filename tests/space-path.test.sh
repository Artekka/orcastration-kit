#!/usr/bin/env bash
# Pin: the kit's suites run (and pass) when the kit's path holds a space. A suite once printed SKIP and exited 0 on such a
# path, and three more went red on unquoted paths in command strings, so a run from a folder like "Agent Scratchpad" tested
# nothing or failed for a reason that was not the code. This suite gives work-makers (it prints helper commands with a path
# in them, and it was red at a spaced path) a kit path with a space: a copy of the kit tree (a symlink does not do: the scripts
# resolve it to the real path). It asserts the suite RAN (its own "passed" line, no SKIP) and passed.
# Run: bash tests/space-path.test.sh   (KIT_SPACE_PIN_SUITE=<file> names another suite for the case, used by the red proof)
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/with space"
LINK="$TMP/with space/kit copy"
mkdir -p "$LINK" && tar -C "$ROOT" --exclude=.git -cf - . | tar -C "$LINK" -xf -
SUITE="${KIT_SPACE_PIN_SUITE:-work-makers.test.sh}"
OUT="$(cd "$TMP" && env -u TMUX -u TMUX_PANE bash "$LINK/tests/$SUITE" 2>&1)"; RC=$?
case "$LINK" in *" "*) ok ;; *) bad "the pin path has no space: $LINK" ;; esac
[ "$RC" -eq 0 ] && ok || bad "$SUITE from a path with a space: exit $RC, last lines: $(printf '%s\n' "$OUT" | tail -5)"
case "$OUT" in *SKIP*) bad "$SUITE from a path with a space printed SKIP: $(printf '%s\n' "$OUT" | grep SKIP | head -2)" ;; *) ok ;; esac
case "$OUT" in *" passed, 0 failed"*) ok ;; *) bad "$SUITE from a path with a space has no 'N passed, 0 failed' line: $(printf '%s\n' "$OUT" | tail -3)" ;; esac
echo "space-path: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
