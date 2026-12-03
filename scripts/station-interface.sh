#!/usr/bin/env bash
# kit-init's interface question: CLI (the default) or the Orcastration Station window.
# Usage: bash scripts/station-interface.sh <cli|station> [--overlay FILE] [--install-root DIR]    (run from the plugin, never copied into a project)
#   cli      the default. Writes NOTHING when the overlay has no `interface:` line; when it holds `station`, sets it back to `cli`.
#   station  sets `interface: station` in the team block (adds the line under `terminal:` if missing) and PRINTS the two
#            install paths (prebuilt, the default, and build from source), naming --install-root DIR when one is given: the
#            folder is the human's choice, asked by kit-init, never a default here. It runs nothing: no cargo, curl, gh, git or wsl.
# The overlay is docs/orchestration/ORCHESTRATION.md unless --overlay says otherwise. Exit 0 done, 64 bad usage, 2 no overlay.
set -u
CHOICE="${1:-}"; [ $# -gt 0 ] && shift
OVERLAY=docs/orchestration/ORCHESTRATION.md
FOLDER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --overlay) OVERLAY="${2:?--overlay needs a file}"; shift ;;
    --install-root) FOLDER="${2:?--install-root needs a folder}"; shift ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
  shift
done
case "$CHOICE" in cli|station) ;; *) echo "usage: station-interface.sh <cli|station> [--overlay FILE]" >&2; exit 64 ;; esac
[ -f "$OVERLAY" ] || { echo "no overlay at $OVERLAY (run kit-init's copy step first)" >&2; exit 2; }

has_line() { grep -qE '^[[:space:]]+interface:' "$OVERLAY"; }
set_line() {  # replace the value of the existing line, or add the line under `terminal:` in the team block
  local tmp; tmp="$(mktemp)"
  if has_line; then
    sed -E "s/^([[:space:]]+interface:[[:space:]]*)[A-Za-z]*/\1$1/" "$OVERLAY" > "$tmp"
  else
    awk -v v="$1" '{print} /^[[:space:]]+terminal:/ && !done {match($0,/^[[:space:]]+/); printf "%sinterface:        %s\n", substr($0,1,RLENGTH), v; done=1}' "$OVERLAY" > "$tmp"
  fi
  cat "$tmp" > "$OVERLAY"; rm -f "$tmp"
}

if [ "$CHOICE" = cli ]; then
  cur="$(sed -nE 's/^[[:space:]]+interface:[[:space:]]*([A-Za-z]*).*/\1/p' "$OVERLAY" | head -n1)"
  if has_line && [ "$cur" != cli ]; then
    set_line cli
    echo "interface: cli (the line said ${cur:-nothing}; set to cli)"
  else echo "interface: cli (the default; nothing changed)"; fi
  exit 0
fi
grep -qE '^[[:space:]]+terminal:' "$OVERLAY" || { echo "the overlay has no team block with a terminal: line; add 'interface: station' by hand" >&2; exit 2; }
set_line station
# The folder is quoted for the shell, so a path with a space or a quote prints as one safe word.
if [ -n "$FOLDER" ]; then ROOT_ARG="$(printf '%q' "$FOLDER")"; else ROOT_ARG="<the Windows folder you choose, as a WSL path under /mnt>"; fi
cat <<TXT
interface: station (written to the overlay)

Orcastration Station, adapted from Omar's Observatory: a Windows window (plus a WSL bridge) for watching and typing to your agents.
Nothing was installed or started. There are two ways to get it, equal options; the README section "Orcastration Station" has the full steps:
  1. Prebuilt binaries (the default, no Rust needed), from this kit's GitHub release:
       bash station/scripts/install-prebuilt.sh --dry-run --install-root $ROOT_ARG
     then the same command without --dry-run. It checks every file against SHA256SUMS before installing anything.
     Limit: a Windows x86_64 window and a Linux x86_64 bridge (WSL); no Linux desktop window yet, no arm64.
  2. Build from source, in WSL, from a checkout of the kit repository (a plugin cache copy is not one):
       cd station && bash scripts/deploy.sh --dry-run --install-root $ROOT_ARG
     then the same command without --dry-run. It needs rustup, the x86_64-pc-windows-gnu target and MinGW.
Either script asks for the folder in a terminal when you give none; neither assumes a drive.
TXT
