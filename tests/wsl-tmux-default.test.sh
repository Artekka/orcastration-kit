#!/usr/bin/env bash
# On WSL with tmux installed, the team opens in tmux (a detached session named after the repo), not in Windows Terminal tabs.
# Why: a session in a tmux pane is recycled IN PLACE (same window, its input box read first); a Windows Terminal tab is not, so
# every recycle opens a new tab and leaves the old one for the human. A user whose claude was not started inside tmux got tabs.
# Sandbox: PATH is a farm of the system's tools WITHOUT tmux, plus (per case) a stand-in tmux that only logs; wt.exe is an empty
# file we own. Only detection and --dry-run run: no window, no real tmux. Run: bash tests/wsl-tmux-default.test.sh
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$ROOT/scripts/lib-launch.sh"; ST="$ROOT/scripts/start-team.sh"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
# The WSL launcher refuses a repo path with a space (pinned below), so the dry runs take a repo folder from the sandbox.
NSR="$SB/repo"; mkdir -p "$NSR"
mkdir -p "$SB/farm" "$SB/with-tmux" "$SB/home"
for d in /usr/local/bin /usr/bin /bin; do
  for f in "$d"/*; do n="${f##*/}"; [ "$n" = tmux ] && continue; [ -x "$f" ] && [ ! -e "$SB/farm/$n" ] && ln -s "$f" "$SB/farm/$n"; done
done
printf '#!/usr/bin/env bash\necho "tmux $*" >> "%s/tmux.log"\nexit 0\n' "$SB" > "$SB/with-tmux/tmux"; chmod +x "$SB/with-tmux/tmux"
: > "$SB/fake-wt.exe"
NOTMUX="$SB/farm"; WITHTMUX="$SB/with-tmux:$SB/farm"
# detect <PATH> [env...]: the auto pick on a WSL host (wt.exe present), outside SSH
detect() {
  local p="$1"; shift
  env -i HOME="$SB/home" PATH="$p" WSL_DISTRO_NAME=TestDistro WT_EXE="$SB/fake-wt.exe" "$@" \
    bash -c '. "$1"; launch_detect; printf "%s|%s\n" "$LAUNCH_BACKEND" "$LAUNCH_REASON"' _ "$LIB" 2>&1
}
out="$(detect "$NOTMUX")"; has "WSL without tmux: Windows Terminal tabs" "wsl-wt|" "$out"
out="$(detect "$WITHTMUX")"; has "WSL with tmux installed: a detached tmux session" "tmux-detached|" "$out"
has "the reason says why (WSL, tmux installed)" "WSL" "$out"; has "... and how to attach" "tmux attach -t" "$out"
out="$(detect "$WITHTMUX" TMUX=/tmp/fake,1,0)"; has "inside tmux: new windows in that session (unchanged)" "tmux|" "$out"
out="$(detect "$NOTMUX" WT_EXE="$SB/none.exe" WSL_INTEROP=)"; hasnt "WSL, no tmux, no wt.exe: never tmux" "tmux" "${out%%|*}"
# start-team on WSL with tmux: the dry run names tmux and the attach command; an explicit wsl-wt still opens tabs
st() { env -i HOME="$SB/home" PATH="$1" WSL_DISTRO_NAME=TestDistro WT_EXE="$SB/fake-wt.exe" bash "$ST" --dry-run --repo "$NSR" --seat ZzSeat --prefix ZzSib --siblings 1 "${@:2}" 2>&1; }
out="$(st "$WITHTMUX")"; has "start-team auto on WSL+tmux: tmux-detached" "tmux-detached" "$out"; has "start-team prints the attach command" "tmux attach -t" "$out"
out="$(st "$WITHTMUX" --terminal wsl-wt)"; has "--terminal wsl-wt still opens tabs" "wsl-wt" "$out"
[ -s "$SB/tmux.log" ] && bad "a dry run called tmux: $(cat "$SB/tmux.log")" || ok
# A repo path with a space on the wsl-wt backend is refused by design: exit 64 and the path is named.
SPR="$SB/a b repo"; mkdir -p "$SPR"
out="$(env -i HOME="$SB/home" PATH="$WITHTMUX" WSL_DISTRO_NAME=TestDistro WT_EXE="$SB/fake-wt.exe" bash "$ST" --dry-run --repo "$SPR" --terminal wsl-wt --seat ZzSeat --prefix ZzSib --siblings 1 2>&1; echo "rc=$?")"
has "wsl-wt refuses a repo path with a space: exit 64" "rc=64" "$out"; has "wsl-wt refuses a repo path with a space: names the path" "$SPR" "$out"
echo "wsl-tmux-default: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
