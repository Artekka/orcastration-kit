#!/usr/bin/env bash
# kit-copy-hashes.sh (orcastration-kit): the manifest of released copies of the scripts a project holds (scripts/kit-copy-hashes.txt).
#   bash scripts/kit-copy-hashes.sh --check         exit 1 and name each script whose bytes are in no manifest line (release-check runs it in the kit)
#   bash scripts/kit-copy-hashes.sh --add-current   append the current bytes of every listed script under the version of .claude-plugin/plugin.json
#   bash scripts/kit-copy-hashes.sh --generate      maintainer, at a release: rebuild the manifest from every v* tag AND every release commit (a commit that
#                                                   changes the plugin.json version; no tag is made) plus the current tree as `unreleased` (needs full history)
#   bash scripts/kit-copy-hashes.sh --print         the manifest --generate would write, on stdout (writes nothing)
#   bash scripts/kit-copy-hashes.sh --check-history exit 1 when a release commit holds bytes the manifest lacks, or a versioned line is not true (exit 3: no full history)
# Why: kit-init and bootstrap copy scripts into a project and never overwrite. scripts/work-init.sh (--refresh-old) may replace a project's
# copy ONLY when its bytes are exactly a released kit version; this file is the list of those bytes (sha256, one line per script and version).
# The list of copied scripts is the `for f in lib-launch.sh ...` line of skills/kit-init/SKILL.md (the larger of the two install lists).
# Line format: <sha256>  <path under scripts/>  <kit version>. Lines starting with # are comments. The file only grows (a hash is never removed).
set -uo pipefail
unset CDPATH
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
MAN="$KIT/scripts/kit-copy-hashes.txt"
usage() { echo "usage: bash scripts/kit-copy-hashes.sh --check | --add-current | --generate | --print | --check-history" >&2; exit 2; }
[ $# -eq 1 ] || usage
list() { grep -h 'for f in lib-launch.sh' "$KIT/skills/kit-init/SKILL.md" | head -n1 | sed 's/.*for f in //; s/; do.*//' | tr ' ' '\n' | grep -v '^$'; }
ver() { sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$KIT/.claude-plugin/plugin.json" | head -n1; }
hashof() { sha256sum "$1" | cut -d' ' -f1; }
files="$(list)"; [ -n "$files" ] || { echo "kit-copy-hashes: no copy list found in skills/kit-init/SKILL.md" >&2; exit 2; }
header() {
  echo "# kit-copy-hashes.txt: released bytes of the scripts a project may hold (sha256, script under scripts/, kit version)."
  echo "# Maintained by scripts/kit-copy-hashes.sh (--add-current at a change, --generate at a release). Append only."
}
# truth: "<sha256> <script> <version>" for every v* tag and every release commit (the first commit that holds a plugin.json version).
truth() {
  local t c v f h
  for t in $(git -C "$KIT" tag -l 'v*' | sort -V); do
    for f in $files; do git -C "$KIT" cat-file -e "$t:scripts/$f" 2>/dev/null && { h="$(git -C "$KIT" show "$t:scripts/$f" | sha256sum | cut -d' ' -f1)"; printf '%s %s %s\n' "$h" "$f" "${t#v}"; }; done
  done
  git -C "$KIT" log --reverse --format=%H -- .claude-plugin/plugin.json | while read -r c; do
    v="$(git -C "$KIT" show "$c:.claude-plugin/plugin.json" 2>/dev/null | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' | head -n1)"; [ -n "$v" ] && echo "$v $c"
  done | awk '!s[$1]++' | while read -r v c; do
    for f in $files; do git -C "$KIT" cat-file -e "$c:scripts/$f" 2>/dev/null && { h="$(git -C "$KIT" show "$c:scripts/$f" | sha256sum | cut -d' ' -f1)"; printf '%s %s %s\n' "$h" "$f" "$v"; }; done
  done
}
fullhist() { [ "$(git -C "$KIT" rev-parse --is-shallow-repository 2>/dev/null)" = false ]; }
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
    for f in $files; do
      [ -f "$KIT/scripts/$f" ] || continue
      h="$(hashof "$KIT/scripts/$f")"
      grep -qE "^$h  $f  " "$MAN" || { printf '%s  %s  unreleased\n' "$h" "$f" >> "$MAN"; echo "added $f unreleased"; }
    done ;;
  --generate|--print)
    fullhist || { echo "kit-copy-hashes: --generate needs the kit's full git history (a shallow clone cannot rebuild the manifest)" >&2; exit 2; }
    tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
    truth > "$tmp"
    for f in $files; do [ -f "$KIT/scripts/$f" ] && printf '%s %s unreleased\n' "$(hashof "$KIT/scripts/$f")" "$f" >> "$tmp"; done
    # one line per (hash, script): the lowest version that held it (a version sorts before "unreleased")
    gen() { header; LC_ALL=C sort -k3,3V -s "$tmp" | awk '!seen[$1 FS $2]++' | LC_ALL=C sort -k2,2 -k3,3V -s | awk '{printf "%s  %s  %s\n", $1, $2, $3}'; }
    if [ "$1" = --print ]; then gen; exit 0; fi   # the manifest --generate would write, on stdout; writes nothing
    gen > "$MAN.new" && mv "$MAN.new" "$MAN"
    echo "kit-copy-hashes: $(grep -vc '^#' "$MAN") lines in scripts/kit-copy-hashes.txt" ;;
  --check-history)
    fullhist || { echo "kit-copy-hashes: no full git history here: skipped" >&2; exit 3; }
    tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
    truth > "$tmp"; rc=0
    while read -r h f v; do grep -qE "^$h  $f  " "$MAN" || { echo "kit-copy-hashes: release $v: scripts/$f is in no manifest line (run: bash scripts/kit-copy-hashes.sh --generate)" >&2; rc=1; }; done < "$tmp"
    while read -r h f v; do
      [ "$v" = unreleased ] && continue
      grep -qxF "$h $f $v" "$tmp" || { echo "kit-copy-hashes: the manifest line for $f labeled $v is not true: no tag or release commit of $v holds those bytes" >&2; rc=1; }
    done < <(grep -v '^#' "$MAN" | grep -v '^$' | awk '{print $1, $2, $3}')
    [ "$rc" = 0 ] && echo "kit-copy-hashes: $(awk '{print $3}' "$tmp" | sort -u | wc -l | tr -d ' ') releases (tags and release commits) checked, every line true"
    exit "$rc" ;;
  *) usage ;;
esac
