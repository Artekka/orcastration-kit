#!/usr/bin/env bash
# kit-copy-hashes.sh (orcastration-kit): the manifest of released copies of the scripts a project holds (scripts/kit-copy-hashes.txt).
#   bash scripts/kit-copy-hashes.sh --check         exit 1 and name each script whose bytes are in no manifest line (release-check runs it in the kit)
#   bash scripts/kit-copy-hashes.sh --add-current   append the current bytes of every listed script under the version of .claude-plugin/plugin.json
#   bash scripts/kit-copy-hashes.sh --generate      maintainer, at a release: rebuild the manifest from every v* tag plus the current tree (needs the tags)
# Why: kit-init and bootstrap copy scripts into a project and never overwrite. scripts/work-init.sh (--refresh-old) may replace a project's
# copy ONLY when its bytes are exactly a released kit version; this file is the list of those bytes (sha256, one line per script and version).
# The list of copied scripts is the `for f in lib-launch.sh ...` line of skills/kit-init/SKILL.md (the larger of the two install lists).
# Line format: <sha256>  <path under scripts/>  <kit version>. Lines starting with # are comments. The file only grows (a hash is never removed).
set -uo pipefail
unset CDPATH
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
MAN="$KIT/scripts/kit-copy-hashes.txt"
usage() { echo "usage: bash scripts/kit-copy-hashes.sh --check | --add-current | --generate" >&2; exit 2; }
[ $# -eq 1 ] || usage
list() { grep -h 'for f in lib-launch.sh' "$KIT/skills/kit-init/SKILL.md" | head -n1 | sed 's/.*for f in //; s/; do.*//' | tr ' ' '\n' | grep -v '^$'; }
ver() { sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$KIT/.claude-plugin/plugin.json" | head -n1; }
hashof() { sha256sum "$1" | cut -d' ' -f1; }
files="$(list)"; [ -n "$files" ] || { echo "kit-copy-hashes: no copy list found in skills/kit-init/SKILL.md" >&2; exit 2; }
header() {
  echo "# kit-copy-hashes.txt: released bytes of the scripts a project may hold (sha256, script under scripts/, kit version)."
  echo "# Maintained by scripts/kit-copy-hashes.sh (--add-current at a change, --generate at a release). Append only."
}
case "$1" in
  --check)
    rc=0
    for f in $files; do
      [ -f "$KIT/scripts/$f" ] || continue
      h="$(hashof "$KIT/scripts/$f")"
      grep -qE "^$h  $f  " "$MAN" 2>/dev/null || { echo "kit-copy-hashes: scripts/$f has no line for its current bytes in scripts/kit-copy-hashes.txt (run: bash scripts/kit-copy-hashes.sh --generate)" >&2; rc=1; }
    done
    [ "$rc" = 0 ] && echo "kit-copy-hashes: every listed script is in the manifest"
    exit "$rc" ;;
  --add-current)
    [ -f "$MAN" ] || header > "$MAN"
    v="$(ver)"
    for f in $files; do
      [ -f "$KIT/scripts/$f" ] || continue
      h="$(hashof "$KIT/scripts/$f")"
      grep -qE "^$h  $f  " "$MAN" || { printf '%s  %s  %s\n' "$h" "$f" "$v" >> "$MAN"; echo "added $f $v"; }
    done ;;
  --generate)
    git -C "$KIT" rev-parse --git-dir >/dev/null 2>&1 || { echo "kit-copy-hashes: --generate needs the kit's git repository" >&2; exit 2; }
    tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
    [ -f "$MAN" ] && grep -v '^#' "$MAN" | grep -v '^$' >> "$tmp"
    for t in $(git -C "$KIT" tag -l 'v*' | sort -V); do
      for f in $files; do
        h="$(git -C "$KIT" show "$t:scripts/$f" 2>/dev/null | sha256sum | cut -d' ' -f1)" || continue
        git -C "$KIT" cat-file -e "$t:scripts/$f" 2>/dev/null && printf '%s  %s  %s\n' "$h" "$f" "${t#v}" >> "$tmp"
      done
    done
    v="$(ver)"
    for f in $files; do [ -f "$KIT/scripts/$f" ] && printf '%s  %s  %s\n' "$(hashof "$KIT/scripts/$f")" "$f" "$v" >> "$tmp"; done
    # one line per (hash, script): the lowest version that held it
    { header; awk '{print $1, $2, $3}' "$tmp" | LC_ALL=C sort -k3,3V -s | awk '!seen[$1 FS $2]++' | LC_ALL=C sort -k2,2 -k3,3V -s | awk '{printf "%s  %s  %s\n", $1, $2, $3}'; } > "$MAN.new" && mv "$MAN.new" "$MAN"
    echo "kit-copy-hashes: $(grep -vc '^#' "$MAN") lines in scripts/kit-copy-hashes.txt" ;;
  *) usage ;;
esac
