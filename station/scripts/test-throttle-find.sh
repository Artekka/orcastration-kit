#!/usr/bin/env bash
# Guard for the throttle lookup in scripts/env.sh (obs_throttle, obs_queue): gate.sh and cargo-q.sh find
# gate-throttle.sh in this project's scripts/, or one folder up in the kit's own scripts/ (this project as
# a folder inside the kit repo), or at $OBS_THROTTLE; with none they run UNTHROTTLED (CI, a plain clone).
# Usage: bash scripts/test-throttle-find.sh     Last line: "TEST-THROTTLE-FIND ALL PASS (<n> checks)" or "... FAILED <n>".
# Stand-ins: a throttle that prints "THROTTLE <name>" and runs its command (it marks NOTHING: a child that
# queues again reaches it a second time, prints "THROTTLE AGAIN" and fails), and a cargo that prints
# "CARGO <args>". F12 also queues through the REAL throttle (the one env.sh finds for this tree) under
# another file name, in a private runtime with ONE slot. Writes only under its mktemp dir (removed on exit).
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
BASE=$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/observatory-test-throttle.XXXXXX") || exit 1
trap 'rm -rf "$BASE"' EXIT
np=0; nf=0
ok() { echo "PASS $1"; np=$((np+1)); }
bad() { echo "FAIL $1"; nf=$((nf+1)); }
chk() { if [ "$2" = "$3" ]; then ok "$1 ($2)"; else bad "$1: got '$2' want '$3'"; fi; }
has() { if grep -qxF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: no line '$3' in: $(tr '\n' '|' <<<"$2")"; fi; }
hasnt() { if grep -qF -- "$3" <<<"$2"; then bad "$1: '$3' in: $(tr '\n' '|' <<<"$2")"; else ok "$1"; fi; }

stub_throttle() {  # <file> <name>
  mkdir -p "$(dirname "$1")"
  printf '%s\n' '#!/usr/bin/env bash' '[ -n "${STUB_THROTTLED:-}" ] && { echo "THROTTLE AGAIN"; exit 3; }' \
    "echo \"THROTTLE $2\"" 'export STUB_THROTTLED=1' 'exec "$@"' > "$1"
}
project() {  # <project dir>: the scripts under test, copied from THIS tree
  mkdir -p "$1/scripts"
  for f in env.sh gate.sh cargo-q.sh; do cp "$ROOT/scripts/$f" "$1/scripts/$f"; done
}
mkdir -p "$BASE/rust/cargo/bin"
printf '%s\n' '#!/usr/bin/env bash' 'echo "CARGO $*"' > "$BASE/rust/cargo/bin/cargo"; chmod +x "$BASE/rust/cargo/bin/cargo"

P=$BASE/proj; project "$P"; stub_throttle "$P/scripts/gate-throttle.sh" local    # kit installed into a project
K=$BASE/kit; project "$K/station"; stub_throttle "$K/scripts/gate-throttle.sh" kit  # project inside the kit repo
N=$BASE/none/proj; project "$N"                                                     # no throttle anywhere
O=$BASE/other/gate-throttle.sh; stub_throttle "$O" override

# run <dir> <cmd...>: in <dir>, isolated from the caller's slot, target dir and toolchain
run() { local d=$1; shift
  (cd "$d" && env -u OBS_QUEUE_HELD -u CARGO_TARGET_DIR -u RUSTC_WRAPPER OBSERVATORY_SCCACHE=0 \
    OBSERVATORY_RUST_DIR="$BASE/rust" KIT_RUNTIME_DIR="$BASE/rt" "$@" 2>&1); }
find_in() { run "$1" bash -c '. scripts/env.sh && obs_throttle; echo "rc=$?"'; }

chk "F1 project with its own copy: scripts/gate-throttle.sh" "$(find_in "$P" | tr '\n' ' ')" "$P/scripts/gate-throttle.sh rc=0 "
chk "F2 project inside the kit repo: the kit's scripts/gate-throttle.sh" "$(find_in "$K/station" | tr '\n' ' ')" "$K/scripts/gate-throttle.sh rc=0 "
chk "F3 none anywhere: nothing, rc 0" "$(find_in "$N" | tr '\n' ' ')" "rc=0 "
chk "F4 OBS_THROTTLE wins over the project's copy" "$(OBS_THROTTLE=$O find_in "$P" | tr '\n' ' ')" "$O rc=0 "
out=$(OBS_THROTTLE=$BASE/missing find_in "$P")
has "F5 OBS_THROTTLE that is not a file: refused" "$out" "env.sh: REFUSED OBS_THROTTLE=$BASE/missing is not a file"
has "F5 ... with rc 2" "$out" "rc=2"
# a relative path that EXISTS from the caller's folder ($P/scripts/gate-throttle.sh): still refused
out=$(OBS_THROTTLE=scripts/gate-throttle.sh find_in "$P")
has "F5 a relative OBS_THROTTLE that exists (resolves differently per caller): refused" "$out" "env.sh: REFUSED OBS_THROTTLE=scripts/gate-throttle.sh is not an absolute path"
has "F5 ... with rc 2" "$out" "rc=2"
out=$(OBS_THROTTLE=scripts/gate-throttle.sh run "$P" bash scripts/cargo-q.sh --version); rc=$?
hasnt "F5 ... and cargo-q.sh queues nowhere" "$out" "THROTTLE local"
hasnt "F5 ... and runs no cargo" "$out" "CARGO"
[ $rc -ne 0 ] && ok "F5 ... and exits non-zero ($rc)" || bad "F5 cargo-q.sh exit 0 on a relative override"
out=$(OBS_THROTTLE=$BASE/missing run "$P" bash scripts/cargo-q.sh --version); rc=$?
hasnt "F5 cargo-q.sh does not run cargo when the override is refused" "$out" "CARGO"
[ $rc -ne 0 ] && ok "F5 cargo-q.sh exits non-zero ($rc)" || bad "F5 cargo-q.sh exit 0 on a refused override"

out=$(run "$P" bash scripts/cargo-q.sh --version)
chk "F6 cargo-q.sh queues through the project's copy, then runs cargo" "$(tr '\n' '|' <<<"$out")" "THROTTLE local|CARGO --version|"
out=$(run "$K/station" bash scripts/cargo-q.sh --version)
chk "F7 cargo-q.sh queues through the kit's throttle" "$(tr '\n' '|' <<<"$out")" "THROTTLE kit|CARGO --version|"
out=$(run "$N" bash scripts/cargo-q.sh --version)
chk "F8 cargo-q.sh with no throttle: a note, then cargo, unthrottled" "$(tr '\n' '|' <<<"$out")" \
  "note: no gate-throttle.sh found (OBS_THROTTLE, scripts/, ../scripts/): running unthrottled|CARGO --version|"
out=$(run "$P" env OBS_QUEUE_HELD=1 bash scripts/cargo-q.sh --version)
chk "F9 already in a slot: no second queue" "$(tr '\n' '|' <<<"$out")" "CARGO --version|"

# gate.sh: only whether it gets past the queue ("gate tree:" line) and through which throttle; the rest of
# the gate fails here (no checks, a stand-in cargo) and is not what this test is about.
out=$(run "$N" timeout 20 bash scripts/gate.sh)
has "F10 gate.sh with no throttle: the note" "$out" "note: no gate-throttle.sh found (OBS_THROTTLE, scripts/, ../scripts/): running unthrottled"
grep -q '^gate tree: ' <<<"$out" && ok "F10 gate.sh with no throttle runs (unthrottled)" || bad "F10 gate.sh did not run: $(tr '\n' '|' <<<"$out")"
out=$(run "$K/station" timeout 20 bash scripts/gate.sh)
first=$(grep -m1 -E '^(THROTTLE|gate tree:)' <<<"$out")
chk "F11 gate.sh inside the kit repo queues through the kit's throttle first" "$first" "THROTTLE kit"
grep -q '^gate tree: ' <<<"$out" && ok "F11 ... then runs" || bad "F11 gate.sh did not run after the throttle: $(tr '\n' '|' <<<"$out")"

# F12 the real throttle under another file name: the queued child must not queue again behind its own
# slot (ONE slot: a second queue waits forever; timeout 20 turns that into a red, rc 124)
REAL=$(cd "$ROOT" && env -u OBS_THROTTLE bash -c '. scripts/env.sh >/dev/null && obs_throttle')
if [ -z "$REAL" ]; then echo "SKIP F12 real throttle under another name (no gate-throttle.sh found)"; else
  cp "$REAL" "$BASE/my-throttle.sh"
  # Newer kit throttles source helpers that sit beside them (lib-*.sh): copy those too.
  for l in "$(dirname "$REAL")"/lib-*.sh; do [ -f "$l" ] && cp "$l" "$BASE/"; done
  out=$(OBS_THROTTLE=$BASE/my-throttle.sh run "$P" env GATE_SLOTS=1 GATE_MAX_LOAD=999 GATE_POLL=1 timeout 20 bash scripts/cargo-q.sh --version); rc=$?
  [ $rc -eq 0 ] && grep -qx 'CARGO --version' <<<"$out" && [ "$(grep -c 'slot [0-9] acquired' <<<"$out")" = 1 ] &&
    ok "F12 real throttle named my-throttle.sh: one slot, then cargo" || bad "F12 real throttle named my-throttle.sh (rc=$rc): $(tr '\n' '|' <<<"$out")"
fi

if [ $nf -eq 0 ]; then echo "TEST-THROTTLE-FIND ALL PASS ($np checks)"; else echo "TEST-THROTTLE-FIND FAILED $nf"; exit 1; fi
