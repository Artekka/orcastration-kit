#!/usr/bin/env bash
# cargo-q.sh: run ONE cargo command queued in a host-wide slot (env.sh obs_queue; unthrottled when no
# gate-throttle.sh is found), with this
# project's toolchain, target dir, job cap and compile cache (scripts/env.sh). Run it from inside your tree:
#   bash scripts/cargo-q.sh test -p observatory-app --test ui -- some_test
#   bash scripts/cargo-q.sh build --release -p observatory-app --target x86_64-pc-windows-gnu
# Already inside a slot (a queued script, or run by the throttle itself)? Then it runs at once, no second queue.
# Exit code = cargo's.
set -u
[ $# -ge 1 ] || { echo "usage: cargo-q.sh <cargo args...>" >&2; exit 64; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
. "$here/env.sh" || exit 1
obs_queue "$here/cargo-q.sh" "$@" || exit 1
export OBS_QUEUE_HELD=1
exec cargo "$@"
