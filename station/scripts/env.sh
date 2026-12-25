# Orcastration Station's own Rust toolchain. Source before any cargo command:  . scripts/env.sh
# Toolchain root: $OBSERVATORY_RUST_DIR, default ~/observatory-rust (written <rust dir> below). It holds
# rustup, cargo and the per-tree target dirs; keep it apart from any other project's toolchain.
#
# Target dir: ONE PER TREE. Worktrees must never share a cargo target dir: cargo's unit hash does not
# include the workspace path and freshness is by mtime, so a tree whose sources are older than another
# tree's build silently runs THAT tree's binaries (repro: main's 12-test fixtures_test ran a sibling's
# 14-test binary). The dir is derived from the git toplevel of the CURRENT directory (any subdir works;
# outside a repo, the tree this file lives in):
#   <rust dir>/targets/station-<tree basename>-<first 8 hex of sha256(toplevel path)>
# (the station- prefix names this project in a shared rust dir; the toplevel is the whole kit checkout, whose
# folder name says nothing about Station)
#
# Override: a CARGO_TARGET_DIR the caller already set is RESPECTED (it survives scripts/gate.sh, which
# sources this file, and gate-throttle) when it lies OUTSIDE <rust dir>; it is normalized
# (realpath -m: symlinks, `..`, `//`, relative paths) and exported absolute. Any value that resolves
# INSIDE <rust dir> other than this tree's own dir is REFUSED (the old shared target, another
# tree's dir, anything else there), as is a literal unexpanded `~`. On refusal CARGO_TARGET_DIR is
# unset and env.sh fails: exit 1 in a script, return 1 in an interactive shell (gate.sh stops either
# way). Usual cause: a shell that sourced this in another tree. Fix: `unset CARGO_TARGET_DIR`.
# The resolved dir is created (mkdir -p), so callers may write into it before cargo runs.
#
# Disk: each tree pays one full build (~2.7 GB debug for the workspace on 2026-11-23).
# Cleanup after removing a worktree:  ls <rust dir>/targets  then  rm -rf <rust dir>/targets/station-<name>-<hash>
_obs_rust=${OBSERVATORY_RUST_DIR:-$HOME/observatory-rust}
export RUSTUP_HOME=$_obs_rust/rustup
export CARGO_HOME=$_obs_rust/cargo
export PATH=$CARGO_HOME/bin:$PATH

_obs_tree=$(git rev-parse --show-toplevel 2>/dev/null) ||
  _obs_tree=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
_obs_base=$(realpath -m -- "$_obs_rust")
_obs_own=$(realpath -m -- "$_obs_base/targets/station-$(basename "$_obs_tree")-$(printf %s "$_obs_tree" | sha256sum | cut -c1-8)")
_obs_why=
if [ -z "${CARGO_TARGET_DIR:-}" ]; then
  CARGO_TARGET_DIR=$_obs_own
else
  case "$CARGO_TARGET_DIR" in
    "~"*) _obs_why="it starts with a literal ~ (not expanded)" ;;
    *)
      _obs_norm=$(realpath -m -- "$CARGO_TARGET_DIR")
      if [ "$_obs_norm" = "$_obs_own" ]; then
        CARGO_TARGET_DIR=$_obs_own
      else
        case "$_obs_norm/" in
          "$_obs_base/"*) _obs_why="it resolves to $_obs_norm, inside $_obs_base but not this tree's own dir ($_obs_own)" ;;
          *) CARGO_TARGET_DIR=$_obs_norm ;;
        esac
      fi
      ;;
  esac
fi
if [ -n "$_obs_why" ]; then
  echo "env.sh: REFUSED CARGO_TARGET_DIR=$CARGO_TARGET_DIR: $_obs_why. Run: unset CARGO_TARGET_DIR" >&2
  unset CARGO_TARGET_DIR _obs_why _obs_tree _obs_base _obs_own _obs_norm _obs_rust
  case $- in *i*) return 1 ;; *) exit 1 ;; esac
fi
export CARGO_TARGET_DIR
mkdir -p "$CARGO_TARGET_DIR"

# Job cap: at most this many parallel compile jobs per cargo run. THE one place the default is set.
# Knob: OBSERVATORY_BUILD_JOBS. A CARGO_BUILD_JOBS the caller already set wins over both.
# Measured 2026-11-24 (one cold `cargo test --workspace --no-run`, 16 CPUs / 15 GB):
#   6 jobs: wall 40.7 s, whole-tree peak +2.3 GB (MemTotal-MemAvailable), largest single rustc 1.7 GB
#  16 jobs: wall 22.4 s, whole-tree peak +3.4 GB,                          largest single rustc 1.7 GB
# So 6 buys ~1.2 GB per build for ~18 s cold; with 2 throttle slots that is ~4.7 GB worst case vs ~7 GB.
_obs_jobs_default=6
export CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS:-${OBSERVATORY_BUILD_JOBS:-$_obs_jobs_default}}

# Shared compile cache for third-party libraries (sccache, local disk only), installed under the rust dir:
#   cargo install sccache --locked --no-default-features --root <rust dir>/sccache
# Only non-incremental compiles are cached, i.e. the registry libraries; the workspace's own crates build
# incrementally in each tree's OWN target dir above, so a tree never runs another tree's binaries.
# Used only when installed and the caller set no RUSTC_WRAPPER. Off switch: OBSERVATORY_SCCACHE=0.
if [ -z "${RUSTC_WRAPPER:-}" ] && [ "${OBSERVATORY_SCCACHE:-1}" != 0 ] && [ -x "$_obs_base/sccache/bin/sccache" ]; then
  export RUSTC_WRAPPER=$_obs_base/sccache/bin/sccache
  export SCCACHE_DIR=${SCCACHE_DIR:-$_obs_base/sccache-cache}
  export SCCACHE_CACHE_SIZE=${SCCACHE_CACHE_SIZE:-20G}
fi

# Queue: every compile runs inside a host-wide slot of gate-throttle.sh (obs_throttle below). obs_in_slot says whether
# THIS process already runs inside one, so a queued script does not queue again (2 slots: a slot holder
# queueing again holds one and waits for another; two of those wait forever and block every compile).
# Either OBS_QUEUE_HELD is set (a queued script exports it to its children), or an ANCESTOR is the throttle
# holding a slot for us. The walk goes up the parents (/proc/<pid>/stat field 4), so wrappers between the
# throttle and us (timeout, /usr/bin/time, bash -c 'cd x && ...') still count. When the throttle takes a
# slot it writes "<runtime>/running/<its pid>" = "<slot>\t<dir>\t<its command>", then starts the command.
# Such files outlive a killed throttle or a crash and pids are reused, so a file alone proves nothing.
# An ancestor counts only when its own command line names gate-throttle.sh AND the file's command is
# exactly what it runs (its argv after gate-throttle.sh). No clock is compared: WSL's boot time (btime,
# what `ps` start times derive from) was seen jumping by seconds.
_obs_throttle_holds() {  # <runtime dir> <pid>: that pid is a gate-throttle.sh holding a slot (its running file is its own)
  local f="$1/running/$2" a seen=0 tail= want
  [ -f "$f" ] && [ -r "/proc/$2/cmdline" ] || return 1
  while IFS= read -r -d '' a; do
    if [ $seen = 1 ]; then tail="${tail:+$tail }$a"; continue; fi
    case "$a" in gate-throttle.sh|*/gate-throttle.sh) seen=1 ;; esac
  done < "/proc/$2/cmdline"
  [ $seen = 1 ] || return 1
  want=$(cut -s -f3- "$f" 2>/dev/null) || return 1   # -s: a line without the tab format gives nothing
  [ -n "$tail" ] && [ "$want" = "$tail" ]
}
obs_in_slot() {
  [ -n "${OBS_QUEUE_HELD:-}" ] && return 0
  local rt="${KIT_RUNTIME_DIR:-$HOME/.orcastration-kit/runtime}" pid=$PPID n=0 st   # rt: the kit throttle's default
  while [ "${pid:-0}" -gt 1 ] && [ $n -lt 64 ]; do
    _obs_throttle_holds "$rt" "$pid" && return 0
    st=$(cat "/proc/$pid/stat" 2>/dev/null) || return 1
    pid=$(printf '%s' "${st##*) }" | cut -d' ' -f2)   # after "(comm) ": state, then ppid (field 4)
    n=$((n + 1))
  done
  return 1
}
# The throttle (gate-throttle.sh) comes from the orchestration kit; it is not part of this project.
# obs_throttle prints the one to use, first match wins:
#   1. $OBS_THROTTLE, when set: an ABSOLUTE path to a throttle (any file name); relative or not a file =
#      refused, returns 2;
#   2. <this project>/scripts/gate-throttle.sh (a project the kit was installed into);
#   3. <this project>/../scripts/gate-throttle.sh (this project as a folder inside the kit's own repo).
# None found: prints nothing and returns 0; obs_queue then runs the command unthrottled, with a note.
obs_throttle() {
  local here
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 2
  if [ -n "${OBS_THROTTLE:-}" ]; then
    case "$OBS_THROTTLE" in /*) ;; *) echo "env.sh: REFUSED OBS_THROTTLE=$OBS_THROTTLE is not an absolute path" >&2; return 2 ;; esac
    [ -f "$OBS_THROTTLE" ] || { echo "env.sh: REFUSED OBS_THROTTLE=$OBS_THROTTLE is not a file" >&2; return 2; }
    printf '%s\n' "$OBS_THROTTLE"; return 0
  fi
  local c
  for c in "$here/gate-throttle.sh" "$here/../../scripts/gate-throttle.sh"; do
    [ -f "$c" ] && { realpath -- "$c"; return 0; }
  done
  return 0
}
# obs_queue <script> [args...]: unless this process already runs in a slot, re-run `bash <script> args`
# inside one (exec: it does not return). The child is marked OBS_QUEUE_HELD=1 by us, not left to the
# ancestor walk above, which knows a throttle only by the name gate-throttle.sh (an OBS_THROTTLE under
# another name would make the child queue again behind its own slot and wait forever). Returns 0 when the caller should go on here: already in a slot,
# or no throttle found (unthrottled). Returns 2 when OBS_THROTTLE is refused.
obs_queue() {
  obs_in_slot && return 0
  local t
  t=$(obs_throttle) || return 2
  if [ -z "$t" ]; then
    echo "note: no gate-throttle.sh found (OBS_THROTTLE, scripts/, ../scripts/): running unthrottled" >&2
    return 0
  fi
  exec bash "$t" env OBS_QUEUE_HELD=1 bash "$@"
}
unset _obs_why _obs_tree _obs_base _obs_own _obs_norm _obs_rust _obs_jobs_default
