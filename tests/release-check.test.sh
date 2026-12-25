#!/usr/bin/env bash
# Tests for scripts/release-check.sh: the check run before a release. Fast path ON (default) = release tests + the fast check;
# the strict mode (fast-path.sh off), a toggle nobody can read, or --full = release tests + the full check.
# Run: bash tests/release-check.test.sh
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RC_="$ROOT/scripts/release-check.sh"
pass=0; fail=0; SANDBOXES=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local d; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
sandbox() {  # $1 = the release: block lines
  SB="$(mktemp -d)"; SANDBOXES+=("$SB"); mkdir -p "$SB/home" "$SB/rt" "$SB/repo/docs/orchestration"
  git init -q -b main "$SB/repo" >/dev/null 2>&1
  { echo "release:"; printf '%s\n' "$1"; } > "$SB/repo/docs/orchestration/ORCHESTRATION.md"
}
rc_() { local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  RC=0; env HOME="$SB/home" KIT_RUNTIME_DIR="$SB/rt" "${envs[@]}" bash "$RC_" --repo "$SB/repo" "$@" >"$SB/out" 2>"$SB/err" </dev/null || RC=$?
  OUT="$(cat "$SB/out")"; ERR="$(cat "$SB/err")"; }
FULLCFG='  test_cmd: echo T >> $SB_LOG
  fast_cmd: echo F >> $SB_LOG
  full_cmd: echo FULL >> $SB_LOG'

# default = fast: tests then the fast check; the full check does not run
sandbox "$FULLCFG"; : > "$SB/log"; rc_ SB_LOG="$SB/log" --
eq "R1 exit 0" 0 "$RC"; eq "R1 ran tests then fast" "T F" "$(tr '\n' ' ' < "$SB/log" | sed 's/ $//')"
has "R1 says the mode" "mode FAST" "$OUT"; has "R1 says what it trades" "nightly" "$OUT"
# --full forces the full check
sandbox "$FULLCFG"; : > "$SB/log"; rc_ SB_LOG="$SB/log" -- --full
eq "R2 exit 0" 0 "$RC"; eq "R2 ran tests then full" "T FULL" "$(tr '\n' ' ' < "$SB/log" | sed 's/ $//')"; has "R2 says FULL" "mode FULL" "$OUT"
# the strict mode makes the default full
sandbox "$FULLCFG"; : > "$SB/log"; printf 'strict since 2026-12-03 00:00:00\n' > "$SB/rt/fast-path"; rc_ SB_LOG="$SB/log" --
eq "R3 strict default runs full" "T FULL" "$(tr '\n' ' ' < "$SB/log" | sed 's/ $//')"; has "R3 says strict" "strict" "$OUT"
# a malformed toggle = strict
sandbox "$FULLCFG"; : > "$SB/log"; echo junk > "$SB/rt/fast-path"; rc_ SB_LOG="$SB/log" --
eq "R4 junk toggle runs full" "T FULL" "$(tr '\n' ' ' < "$SB/log" | sed 's/ $//')"
# --fast forces fast even in the strict mode
sandbox "$FULLCFG"; : > "$SB/log"; printf 'strict since 2026-12-03 00:00:00\n' > "$SB/rt/fast-path"; rc_ SB_LOG="$SB/log" -- --fast
eq "R5 --fast under strict" "T F" "$(tr '\n' ' ' < "$SB/log" | sed 's/ $//')"
# a red test_cmd stops before the fast check; exit 1
sandbox '  test_cmd: echo BROKEN >&2; exit 1
  fast_cmd: touch $SB_LOG'; rc_ SB_LOG="$SB/log" --
eq "R6 red tests exit 1" 1 "$RC"; [ ! -e "$SB/log" ] && ok || bad "R6 the fast check ran after red tests"; has "R6 names the stage" "test_cmd" "$ERR"
# a red fast_cmd exit 1
sandbox '  test_cmd: true
  fast_cmd: exit 5'; rc_ --
eq "R7 red fast check exit 1" 1 "$RC"; has "R7 names the stage" "fast_cmd" "$ERR"; has "R7 exit code" "exit 5" "$ERR"
# config problems = exit 2
sandbox '  test_cmd: true'; rc_ --; eq "R8 fast with no fast_cmd runs the tests only, with a note" 0 "$RC"; has "R8 note" "no fast_cmd" "$OUT"
sandbox '  test_cmd: true
  fast_cmd: true'; rc_ -- --full; eq "R9 --full with no full_cmd = exit 2" 2 "$RC"; has "R9 says so" "full_cmd" "$ERR"
sandbox '  test_cmd: true
  fast_cmd: true'; printf 'strict since 2026-12-03 00:00:00\n' > "$SB/rt/fast-path"; rc_ --; eq "R10 strict with no full_cmd = exit 2" 2 "$RC"
sandbox '  other: x'; rc_ --; eq "R11 nothing configured = exit 2" 2 "$RC"; has "R11 says so" "release:" "$ERR"
sandbox "$FULLCFG"; rc_ -- --bogus; eq "R12 bad flag = exit 2" 2 "$RC"
sandbox "$FULLCFG"; rc_ -- --fast --full; eq "R13 both flags = exit 2" 2 "$RC"
# in the kit (a repo that holds scripts/kit-copy-hashes.sh): the manifest check runs first and a red one stops the release; elsewhere no such stage
sandbox "$FULLCFG"; : > "$SB/log"; mkdir -p "$SB/repo/scripts"; printf '#!/usr/bin/env bash\necho STUB-CHECK "$@"; exit 1\n' > "$SB/repo/scripts/kit-copy-hashes.sh"; rc_ SB_LOG="$SB/log" --
eq "R14 a red manifest check stops the release: exit 1" 1 "$RC"; has "R14 names the stage" "RED at kit-copy-hashes" "$ERR"; eq "R14 no test_cmd ran after it" "" "$(cat "$SB/log")"
sandbox "$FULLCFG"; : > "$SB/log"; mkdir -p "$SB/repo/scripts"; printf '#!/usr/bin/env bash\necho STUB-CHECK "$@"\n' > "$SB/repo/scripts/kit-copy-hashes.sh"; rc_ SB_LOG="$SB/log" --
eq "R15 a green manifest check lets the release run" "T F" "$(tr '\n' ' ' < "$SB/log" | sed 's/ $//')"; has "R15 ran it with --check" "STUB-CHECK --check" "$OUT"
sandbox "$FULLCFG"; : > "$SB/log"; rc_ SB_LOG="$SB/log" --; hasnt "R16 no manifest stage outside the kit" "kit-copy-hashes" "$OUT"
echo "release-check.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
