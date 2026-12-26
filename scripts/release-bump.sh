#!/usr/bin/env bash
# release-bump.sh (orcastration-kit): the string edits of a kit release, in one command.
#   bash scripts/release-bump.sh <version> [--dry-run]
# A release commit used to touch six places by hand (0.25.22, 0.25.23 and 0.25.24 each touched the same six). This edits five of them:
#   .claude-plugin/plugin.json and .claude-plugin/marketplace.json  the "version" value
#   .github/ISSUE_TEMPLATE/bug_report.yml                           the Kit version placeholder
#   tests/disk-sweep.test.sh                                        the version pin and its failure message
#   CHANGELOG.md                                                    "## Unreleased" becomes "## <version> - <today>"
# It prints the sixth, the README "What's new" line, as a reminder: that line is prose, so the builder writes it. Its LAST line names the
# `kit-copy-hashes.sh --generate` step a release needs when the manifest holds an `unreleased` line (this script does not run it): AFTER the release commit
# (--generate reads release commits, so before the commit the line stays `unreleased`), and the manifest is then its own commit.
# Refuses (exit 2, nothing edited: every pattern is checked before the first file is written): a version that is not above the current plugin.json version (sort -V), a tree with uncommitted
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
[[ "$ver" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || refuse "'$ver' is not a version like 0.25.25 (three numbers, no leading zero)"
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

# one edit: <file> <sed expression> <what it must now hold>...; every edit is computed first, and the files are written only when ALL of
# them took (a refusal at the fifth pattern leaves the first four files as they were)
ed_f=(); ed_new=(); ed_msg=()
edit() {
  local f=$1 expr=$2 rel new w; shift 2
  rel="${f#"$ROOT"/}"
  new="$(sed -E "$expr" "$f"; printf x)"; new="${new%x}"
  for w in "$@"; do grep -qF -- "$w" <<<"$new" || refuse "$rel: could not find the old version $cur to replace (no '$w' after the edit); nothing was edited"; done
  ed_f+=("$f"); ed_new+=("$new"); ed_msg+=("$rel: $*")
}
c="${cur//./\\.}"
edit "$plugin" "s/(\"version\":[[:space:]]*\")$c\"/\1$ver\"/" "\"version\": \"$ver\""
edit "$market" "s/(\"version\":[[:space:]]*\")$c\"/\1$ver\"/" "\"version\": \"$ver\""
edit "$issue" "s/(placeholder:[[:space:]]*\")$c\"/\1$ver\"/" "placeholder: \"$ver\""
edit "$pin" "s/(\"version\": \")$c(\"' )/\1$ver\2/; s/(is not )$c\"/\1$ver\"/" "'\"version\": \"$ver\"' " "plugin.json is not $ver"
edit "$chlog" "s/^## Unreleased[[:space:]]*\$/## $ver - $today/" "## $ver - $today"
for i in "${!ed_f[@]}"; do
  if [ "$dry" = 1 ]; then echo "would edit ${ed_msg[$i]}"; else printf '%s' "${ed_new[$i]}" > "${ed_f[$i]}"; echo "edited ${ed_msg[$i]}"; fi
done
echo "release-bump: $cur -> $ver$([ "$dry" = 1 ] && echo ' (dry run: nothing written)')"
echo "still by hand: the README \"What's new\" line, newest first: v$ver: <what this release changes>"
# the manifest of released script bytes: a release that changed a script a project copies holds an `unreleased` line, and the release commit
# needs `kit-copy-hashes.sh --generate` AFTER the release commit, the manifest in its own commit (this script does not run it). Always the LAST line.
if grep -q '[[:space:]]unreleased[[:space:]]*$' "$ROOT/scripts/kit-copy-hashes.txt" 2>/dev/null; then
  echo "still by hand, last: AFTER the release commit run bash scripts/kit-copy-hashes.sh --generate (it reads release commits; before the commit it keeps the line unreleased), then commit the manifest as its own commit"
else
  echo "kit-copy-hashes: no unreleased line in the manifest, so no --generate step"
fi
