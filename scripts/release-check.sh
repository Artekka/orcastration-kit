#!/usr/bin/env bash
# release-check.sh (orcastration-kit): the check run on a release tree before it ships.
#   bash scripts/release-check.sh [--repo DIR] [--fast | --full]
# Config: a `release:` block in docs/orchestration/ORCHESTRATION.md (an unindented `release:` line, then indented `key: value`):
#   test_cmd:  always runs first (the tests that guard the release itself: version, notes, changelog)
#   fast_cmd:  the fast check: typically typecheck + the production build. Runs after test_cmd on the fast path.
#   full_cmd:  the full check: typically the full gate. Runs after test_cmd in the strict mode, or with --full.
# Which one: --fast / --full say it; with neither, the fast-path setting decides (scripts/fast-path.sh): ON (the default) = the
# fast check, the strict mode (off) or a toggle file nobody can read = the full check. Trade, in plain words: the fast check
# ships a release sooner and relies on the NIGHTLY full run (scripts/nightly-main.sh) to find what it missed; the full check
# answers before the release goes out and can take much longer.
# A red stage stops the run: exit 1, the stage's name on stderr. Exit 2 = config or usage problem. Env: KIT_RUNTIME_DIR.
set -uo pipefail
unset CDPATH
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-kit-home.sh
. "$HERE/lib-kit-home.sh"
# shellcheck source=lib-fast-path.sh
. "$HERE/lib-fast-path.sh"
usage() { echo "usage: bash scripts/release-check.sh [--repo DIR] [--fast | --full]" >&2; exit 2; }
repo="."; force=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
    --fast|--full) [ -z "$force" ] || { echo "release-check: --fast and --full exclude each other" >&2; exit 2; }; force=${1#--}; shift ;;
    *) usage ;;
  esac
done
wt=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || { echo "release-check: $repo is not a git repository" >&2; exit 2; }
conf="$wt/docs/orchestration/ORCHESTRATION.md"
conf_one() {
  [ -f "$conf" ] || return 0
  awk -v want="$1" '
    /^release:[[:space:]]*$/ { on=1; next }
    on && /^[[:space:]]+[a-z_]+:/ {
      line=$0; sub(/^[[:space:]]+/, "", line); k=line; sub(/:.*/, "", k)
      if (k == want) { v=line; sub(/^[a-z_]+:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); print v }
      next }
    on { on=0 }' "$conf" | tail -n1
}
test_cmd=$(conf_one test_cmd); fast_cmd=$(conf_one fast_cmd); full_cmd=$(conf_one full_cmd)
if [ -z "$test_cmd$fast_cmd$full_cmd" ]; then echo "release-check: no release: block with test_cmd / fast_cmd / full_cmd in $conf" >&2; exit 2; fi
if [ -n "${KIT_RUNTIME_DIR:-}" ]; then RT="$KIT_RUNTIME_DIR"; else RT="$(kit_home)" || exit 2; RT="$RT/runtime"; fi
state=$(fast_path_state "$RT/fast-path")
if [ -n "$force" ]; then mode=$force; why="by --$force"
elif [ "$state" = FAST ]; then mode=fast; why="fast path ON"
elif [ "$state" = STRICT ]; then mode=full; why="strict mode"
else mode=full; why="toggle file $RT/fast-path is INVALID, so the strict mode"; fi
if [ "$mode" = full ] && [ -z "$full_cmd" ]; then echo "release-check: the full check needs full_cmd in the release: block ($why)" >&2; exit 2; fi
if [ "$mode" = fast ]; then echo "release-check: mode FAST ($why): release tests + the fast check; the full run is the nightly one (scripts/nightly-main.sh)"
else echo "release-check: mode FULL ($why): release tests + the full check before the release"; fi
stage() {  # <label> <command>
  [ -n "$2" ] || return 0
  echo "release-check: $1: $2"
  ( cd "$wt" && bash -c "$2" ) || { rc=$?; echo "release-check: RED at $1 (exit $rc)" >&2; exit 1; }
}
# In the kit itself: the manifest of released script copies (scripts/kit-copy-hashes.txt) must hold the bytes of every copied script.
[ -f "$wt/scripts/kit-copy-hashes.sh" ] && { echo "release-check: kit-copy-hashes: bash scripts/kit-copy-hashes.sh --check"; ( cd "$wt" && bash scripts/kit-copy-hashes.sh --check ) || { echo "release-check: RED at kit-copy-hashes" >&2; exit 1; }; }
stage test_cmd "$test_cmd"
if [ "$mode" = fast ]; then
  [ -n "$fast_cmd" ] || echo "release-check: no fast_cmd in the release: block; only test_cmd ran"
  stage fast_cmd "$fast_cmd"
else stage full_cmd "$full_cmd"; fi
echo "release-check: GREEN ($mode)"
