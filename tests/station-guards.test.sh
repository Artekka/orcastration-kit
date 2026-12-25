#!/usr/bin/env bash
# The Station's own script guards that need no Rust: each must end with its ALL PASS line.
#   station/scripts/test-throttle-find.sh   gate.sh / cargo-q.sh find the kit's gate-throttle.sh, or run without one
#   station/scripts/test-clean-tree.sh      clean-tree.py: plain and whole-word denylist terms, row-id shapes
# Stand-ins only (a fake cargo and throttle, a private throttle runtime); no cargo, network or tmux.
# Run: bash tests/station-guards.test.sh   (needs bash, git, python3)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
export HOME="$SB/home" XDG_CACHE_HOME="$SB/cache" KIT_RUNTIME_DIR="$SB/rt"; mkdir -p "$HOME" "$XDG_CACHE_HOME"
unset OBS_THROTTLE OBS_QUEUE_HELD CARGO_TARGET_DIR

# guard <script> <pass-line prefix>
guard() {
  local out rc last
  out="$(cd "$ROOT/station" && bash "scripts/$1" 2>&1)"; rc=$?
  last="$(printf '%s\n' "$out" | tail -1)"
  case "$last" in
    "$2 ALL PASS ("*) [ "$rc" -eq 0 ] && { pass=$((pass+1)); return; } ;;
  esac
  fail=$((fail+1)); echo "FAIL $1 (exit $rc): $last"; printf '%s\n' "$out" | grep '^FAIL' | head -5
}
guard test-throttle-find.sh TEST-THROTTLE-FIND
guard test-clean-tree.sh TEST-CLEAN-TREE

# gate.sh fetches the locked crates before it tests: build_features.rs runs `cargo metadata --offline`, which needs every package in the
# lock file (also the ones only other platforms use). The fetch soft-fails (an offline machine runs as before) but says so in one line.
G="$ROOT/station/scripts/gate.sh"
fetchn="$(grep -n 'cargo fetch --locked' "$G" | head -1 | cut -d: -f1)"; testn="$(grep -n 'cargo test --locked' "$G" | head -1 | cut -d: -f1)"
if [ -n "$fetchn" ] && [ -n "$testn" ] && [ "$fetchn" -lt "$testn" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL gate.sh does not run cargo fetch --locked before cargo test (fetch line '${fetchn:-none}', test line '${testn:-none}')"; fi
grep -q 'the next test may fail for missing packages' "$G" && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL gate.sh fetch note does not say the next test may fail for missing packages"; }
grep 'cargo fetch --locked' "$G" | grep -q '||' && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL gate.sh cargo fetch does not soft-fail"; }

echo "station-guards: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
