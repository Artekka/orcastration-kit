#!/usr/bin/env bash
# release-bump.sh (orcastration-kit): the string edits of a kit release, in one command.
#   bash scripts/release-bump.sh <version> [--dry-run]
# A release commit used to touch six places by hand (0.25.22, 0.25.23 and 0.25.24 each touched the same six). This edits five of them:
#   .claude-plugin/plugin.json and .claude-plugin/marketplace.json  the "version" value
#   .github/ISSUE_TEMPLATE/bug_report.yml                           the Kit version placeholder
#   tests/disk-sweep.test.sh                                        the version pin and its failure message
#   CHANGELOG.md                                                    "## Unreleased" becomes "## <version> - <today>"
# It prints the sixth, the README "What's new" line, as a reminder: that line is prose, so the builder writes it.
# Refuses (exit 2, nothing edited): a version that is not above the current plugin.json version (sort -V), a tree with uncommitted
# changes (a release commit holds only these edits), a CHANGELOG with no "## Unreleased" line, a file or pattern it cannot find.
# --dry-run prints each edit and changes nothing. Run it from the kit tree; it works on the tree this script sits in.
set -u
unset CDPATH
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
usage() { echo "usage: bash scripts/release-bump.sh <version> [--dry-run]" >&2; exit 2; }
refuse() { echo "release-bump: REFUSED: $*" >&2; exit 2; }
ver=""; dry=0
for a in "$@"; do
  case "$a" in
    --dry-run) dry=1 ;;
    -*) usage ;;
    *) [ -z "$ver" ] || usage; ver="$a" ;;
  esac
done
[ -n "$ver" ] || usage
[[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "'$ver' is not a version like 0.25.25"
today="${RELEASE_BUMP_DATE:-$(date +%F)}"

plugin="$ROOT/.claude-plugin/plugin.json"
market="$ROOT/.claude-plugin/marketplace.json"
issue="$ROOT/.github/ISSUE_TEMPLATE/bug_report.yml"
pin="$ROOT/tests/disk-sweep.test.sh"
chlog="$ROOT/CHANGELOG.md"
for f in "$plugin" "$market" "$issue" "$pin" "$chlog"; do [ -f "$f" ] || refuse "missing file ${f#"$ROOT"/}"; done

cur="$(sed -nE 's/^[[:space:]]*"version":[[:space:]]*"([0-9.]+)".*/\1/p' "$plugin" | head -1)"
[ -n "$cur" ] || refuse "no version in .claude-plugin/plugin.json"
[ "$ver" != "$cur" ] || refuse "$ver is the current version"
[ "$(printf '%s\n%s\n' "$cur" "$ver" | sort -V | tail -1)" = "$ver" ] || refuse "$ver is not above the current version $cur"
if [ -n "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ]; then refuse "the tree has uncommitted changes (a release commit holds only the version edits)"; fi
grep -q '^## Unreleased[[:space:]]*$' "$chlog" || refuse "CHANGELOG.md has no '## Unreleased' block (add the release's entry under it first)"

# one edit: <file> <sed expression> <what it must now hold>; the file is rewritten only when the expression changed something
edit() {
  local f=$1 expr=$2 want=$3 rel new
  rel="${f#"$ROOT"/}"
  new="$(sed -E "$expr" "$f"; printf x)"; new="${new%x}"
  grep -qF -- "$want" <<<"$new" || refuse "$rel: could not find the old version $cur to replace"
  if [ "$dry" = 1 ]; then echo "would edit $rel: $want"; return; fi
  printf '%s' "$new" > "$f"; echo "edited $rel: $want"
}
c="${cur//./\\.}"
edit "$plugin" "s/(\"version\":[[:space:]]*\")$c\"/\1$ver\"/" "\"version\": \"$ver\""
edit "$market" "s/(\"version\":[[:space:]]*\")$c\"/\1$ver\"/" "\"version\": \"$ver\""
edit "$issue" "s/(placeholder:[[:space:]]*\")$c\"/\1$ver\"/" "placeholder: \"$ver\""
edit "$pin" "s/(\"version\": \")$c(\"' )/\1$ver\2/; s/(is not )$c\"/\1$ver\"/" "plugin.json is not $ver"
edit "$chlog" "s/^## Unreleased[[:space:]]*\$/## $ver - $today/" "## $ver - $today"
echo "release-bump: $cur -> $ver$([ "$dry" = 1 ] && echo ' (dry run: nothing written)')"
echo "still by hand: the README \"What's new\" line, newest first: v$ver: <what this release changes>"
