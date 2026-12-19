#!/usr/bin/env bash
# branch-ledger.sh (orcastration-kit): no pushed branch off the default branch sits without a state.
# Ported from a project where a sweep found hundreds of unmerged branches nobody owned, each with a worktree taking disk.
# Usage:
#   branch-ledger.sh report                    one line per branch with NO STATE, a STALE state (a fix round or merging older than
#                                              24 h), a DEFECT (parked on a ref the check command says is closed) or an UNCHECKED
#                                              ref; at most 15 lines (BRANCH_LEDGER_MAX), worst kind first, oldest tip first; then
#                                              one "branch-ledger: N off main · ..." count line. ALWAYS exit 0 (it runs inside the
#                                              seat's poll; an error is a line). It does not fetch: the poll fetches first.
#   branch-ledger.sh list [--stateless]        every off-main branch with its class or state
#   branch-ledger.sh set <branch> fix <owner> "<note>"          a fix round, owner named, dated now
#   branch-ledger.sh set <branch> merging <who> "<note>"        queued to merge (a train, a merge queue)
#   branch-ledger.sh set <branch> parked <ref> "<note>"         waits on something named by <ref> (a board row, a question)
#   branch-ledger.sh set --all-stateless parked <ref> "<note>"  every branch with NO state, parked on one ref (a backlog)
#   branch-ledger.sh drop <branch> "<reason>" [--apply] [--yes] the one way a branch leaves, with a logged reason (dry run default)
#   branch-ledger.sh drop --class landed|tool "<reason>" [--apply] [--yes]
# Classes needing no state: "landed" (every commit's patch is on the default branch: cherry-pick or squash) and "tool" (a branch
# name pattern: built-in defaults for mutant, verdict, read, probe and wip branches, plus one regex per line in
# docs/orchestration/branch-ledger-classes.txt, "#" starts a comment).
# Parked refs: BRANCH_LEDGER_PARK_CHECK=<command> is run as `<command> <ref>`: exit 0 = still open, 1 = closed (a DEFECT), any
#   other = UNCHECKED. Unset = refs are not checked.
# Drop: a keep ref refs/kit-keep/dropped/<branch> is written and read back first, then a drops.tsv line, then the origin branch
#   (leased on the sha this run saw), every worktree on the branch (the shared removal check; never --force), the local branch.
#   Refused: the default branch, an unmerged tip younger than 24 h (unless --yes), a worktree the removal check keeps (--yes does
#   not override), a local branch ahead of origin, a reason under 10 characters.
# Files: ~/.orcastration-kit/branch-ledger/<project>/ (ledger.tsv append-only, newest line per branch wins; drops.tsv; cache.json).
# Test seams: BRANCH_LEDGER_DIR, BRANCH_LEDGER_NOW, BRANCH_LEDGER_MAIN (default: origin's HEAD, else main), BRANCH_LEDGER_MAX.
set -uo pipefail
unset CDPATH
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
command -v python3 >/dev/null 2>&1 || { echo "branch-ledger: ERROR python3 is not installed"; [ "${1:-}" = report ] && exit 0; exit 2; }
if [ -z "${BRANCH_LEDGER_DIR:-}" ]; then
  # shellcheck source=lib-kit-home.sh
  . "$HERE/lib-kit-home.sh"
  # one folder per project: the main checkout's name plus a number from its path (the disk sweep's key), so two checkouts
  # named alike never share a ledger
  if kh=$(kit_home 2>/dev/null) && c=$(git -C "${BRANCH_LEDGER_REPO:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
     && main=$(cd "$(dirname "$c")" && pwd -P); then
    export BRANCH_LEDGER_DIR="$kh/branch-ledger/$(basename "$main")-$(printf '%s' "$main" | cksum | awk '{print $1 % 100000}')"
  fi
fi
export BRANCH_LEDGER_HERE="$HERE"
exec python3 -I "$HERE/branch_ledger.py" "$@"
