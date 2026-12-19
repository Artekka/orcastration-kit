#!/usr/bin/env bash
# Tests for scripts/branch-ledger.sh: every branch on origin that is not on the default branch carries ONE state (merging, fix,
# parked) or shows in the report; drop is the one logged way out (keep ref first, leased origin delete, never a dirty worktree).
# Safety: every repo is a throwaway under mktemp (a bare origin plus a clone); HOME and git config are temp; no network, no tmux.
# Run: bash tests/branch-ledger.test.sh
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BL="$ROOT/scripts/branch-ledger.sh"
pass=0; fail=0; SANDBOXES=(); HOLDERS=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local p d; for p in ${HOLDERS[@]+"${HOLDERS[@]}"}; do kill "$p" 2>/dev/null; done; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }
command -v python3 >/dev/null 2>&1 || { echo "branch-ledger: SKIP (no python3)"; exit 0; }

# sandbox: SB/origin.git (bare), SB/work (the main checkout), SB/home (HOME)
sandbox() {
  SB="$(cd "$(mktemp -d)" && pwd -P)"; SANDBOXES+=("$SB")
  git init -q --bare -b main "$SB/origin.git"
  git clone -q "$SB/origin.git" "$SB/work" 2>/dev/null; G -C "$SB/work" checkout -q -b main
  echo hi > "$SB/work/README.md"; G -C "$SB/work" add README.md; G -C "$SB/work" commit -q -m seed; G -C "$SB/work" push -q origin main
  G -C "$SB/work" remote set-head origin main; mkdir -p "$SB/home"
}
# branch NAME FILE [DAYS]: a pushed branch off main with one commit that adds FILE, dated DAYS days back (default 3)
branch() {
  local d="${3:-3}" when; when="$(date -d "$d days ago" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -v-"$d"d '+%Y-%m-%d %H:%M:%S')"
  G -C "$SB/work" checkout -q -b "$1" main
  echo "$1" > "$SB/work/$2"; G -C "$SB/work" add "$2"
  GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$SB/work" commit -q -m "work on $1" >/dev/null
  G -C "$SB/work" push -q origin "$1"; G -C "$SB/work" checkout -q main; G -C "$SB/work" branch -q -D "$1"
}
bl() { (cd "$SB/work" && env HOME="$SB/home" "$@" 2>&1; echo "rc=$?"); }
run() { bl bash "$BL" "$@"; }
fetch() { G -C "$SB/work" fetch -q --prune origin; }

# ── A. classes: landed (ancestry, cherry-pick, squash), tool, no state ───────────────────────────────────────────────────────────
sandbox
branch feat/picked a.txt; branch feat/squashed b.txt; branch feat/open c.txt; branch feat/x-mutant d.txt
# feat/merged: merged by ancestry (its tip is on main) is not "off main" at all
branch feat/merged m.txt; G -C "$SB/work" merge -q --ff-only origin/feat/merged 2>/dev/null || G -C "$SB/work" merge -q origin/feat/merged
G -C "$SB/work" cherry-pick origin/feat/picked
G -C "$SB/work" merge -q --squash origin/feat/squashed; G -C "$SB/work" commit -q -m "squash of feat/squashed"
G -C "$SB/work" push -q origin main; fetch
out="$(run list)"
has "a cherry-picked branch is landed" "feat/picked" "$out"; has "... with the landed text" "landed (patch-equal to main)" "$(printf '%s\n' "$out" | grep feat/picked)"
has "a squash-merged branch is landed" "landed" "$(printf '%s\n' "$out" | grep feat/squashed)"
has "a mutant branch is a tool ref" "tool" "$(printf '%s\n' "$out" | grep feat/x-mutant)"
has "an open branch has no state" "no state" "$(printf '%s\n' "$out" | grep feat/open)"
hasnt "a branch merged by ancestry is not listed" "feat/merged" "$out"
out="$(run report)"
has "report: the open branch is a NO STATE line" "ledger: NO STATE: feat/open" "$out"
hasnt "report: landed branches print no line" "ledger: NO STATE: feat/picked" "$out"
has "report: the count line" "branch-ledger: 4 off main · no state 1" "$out"; has "report: landed counted" "landed 2" "$out"; has "report: tool counted" "tool 1" "$out"
has "report exits 0" "rc=0" "$out"
out="$(cd "$SB/home" && env HOME="$SB/home" bash "$BL" report 2>&1; echo "rc=$?")"
has "report outside a repo: an ERROR line" "branch-ledger: ERROR" "$out"; has "... and still exit 0" "rc=0" "$out"
# a project pattern file adds tool classes
mkdir -p "$SB/work/docs/orchestration"; printf '%s\n' '^feat/open$   # this project parks nothing here' > "$SB/work/docs/orchestration/branch-ledger-classes.txt"
out="$(run list)"; has "a project pattern file adds a tool class" "tool" "$(printf '%s\n' "$out" | grep feat/open)"
rm -f "$SB/work/docs/orchestration/branch-ledger-classes.txt"

# ── B. set: fix, merging, parked (with and without a check command); stale after 24 h ──────────────────────────────────────────
out="$(run set feat/open fix alice "second round after review")"; has "set fix" "feat/open is a fix round (alice)" "$out"
out="$(run list)"; has "list shows the fix round" "fix round by alice" "$(printf '%s\n' "$out" | grep feat/open)"
out="$(bl env BRANCH_LEDGER_NOW=$(( $(date +%s) + 2*86400 )) bash "$BL" report)"; has "a fix round older than 24 h is STALE" "ledger: STALE: feat/open" "$out"
out="$(run set feat/open merging seat "queued for the merge train")"; has "set merging" "feat/open is merging (seat)" "$out"
out="$(run set feat/open parked ROW-12 "waits for a design answer")"; has "set parked without a check command" "feat/open is parked (ROW-12)" "$out"
out="$(run report)"; hasnt "a parked branch prints no report line" "feat/open" "$(printf '%s\n' "$out" | grep '^ledger:')"
printf '#!/usr/bin/env bash\ncase "$1" in OPEN-*) exit 0 ;; CLOSED-*) exit 1 ;; *) exit 9 ;; esac\n' > "$SB/check"; chmod +x "$SB/check"
out="$(bl env BRANCH_LEDGER_PARK_CHECK="$SB/check" bash "$BL" set feat/open parked CLOSED-1 "a closed question")"
has "parking on a closed ref is refused" "is not open" "$out"; has "... exit 3" "rc=3" "$out"
out="$(bl env BRANCH_LEDGER_PARK_CHECK="$SB/check" bash "$BL" set feat/open parked OPEN-1 "an open question")"; has "parking on an open ref" "parked (OPEN-1)" "$out"
printf '#!/usr/bin/env bash\nexit 1\n' > "$SB/check2"; chmod +x "$SB/check2"
out="$(bl env BRANCH_LEDGER_PARK_CHECK="$SB/check2" bash "$BL" report)"; has "a parked ref that closed later is a DEFECT" "ledger: DEFECT: feat/open" "$out"
printf '#!/usr/bin/env bash\nexit 7\n' > "$SB/check3"; chmod +x "$SB/check3"
out="$(bl env BRANCH_LEDGER_PARK_CHECK="$SB/check3" bash "$BL" report)"; has "a check that cannot answer is UNCHECKED" "ledger: UNCHECKED: feat/open" "$out"
out="$(run set feat/open dropped x "nope nope nope")"; has "set dropped is refused (use drop)" "use drop" "$out"; has "... exit 2" "rc=2" "$out"
out="$(run set feat/open bogus x "nope nope nope")"; has "an unknown state is refused" "rc=2" "$out"
out="$(run set feat/none fix bob "a branch origin lacks")"; has "a branch not on origin is refused" "not a branch on origin" "$out"
branch feat/two e.txt; branch feat/three f.txt; fetch
out="$(run set --all-stateless parked ROW-99 "backlog triage")"; has "--all-stateless parks every stateless branch" "parked 2 branches on ROW-99" "$out"
out="$(run set --all-stateless fix bob "bulk fix")"; has "--all-stateless takes parked only" "rc=2" "$out"

# ── C. drop: dry run, refusals, apply, undo ──────────────────────────────────────────────────────────────────────────────────
sandbox; branch feat/old g.txt 5; branch feat/young h.txt 0; fetch
out="$(run drop feat/old "short")"; has "a short reason is refused" "reason of at least" "$out"; has "... exit 2" "rc=2" "$out"
out="$(run drop main "never the default branch")"; has "the default branch is refused" "never dropped" "$out"
out="$(run drop feat/none "a branch that does not exist")"; has "a missing branch is refused" "no branch feat/none" "$out"; has "... exit 3" "rc=3" "$out"
out="$(run drop feat/young "abandoned approach, superseded")"; has "an unmerged tip younger than 24 h is refused" "younger than 24 h" "$out"
out="$(run drop feat/old "abandoned approach, superseded")"
has "dry run by default" "would delete origin/feat/old" "$out"; has "dry run line" "dry run: nothing deleted" "$out"
[ -n "$(git -C "$SB/work" rev-parse -q --verify refs/remotes/origin/feat/old)" ] && ok || bad "the dry run deleted something"
# a worktree on the branch with uncommitted work keeps it, even with --yes
G -C "$SB/work" worktree add -q "$SB/wt-old" -b feat/old origin/feat/old; echo dirty > "$SB/wt-old/dirty.txt"
out="$(run drop feat/old "abandoned approach, superseded" --apply --yes)"; has "a dirty worktree refuses the drop" "keeps it" "$out"
[ -n "$(git -C "$SB/origin.git" rev-parse -q --verify refs/heads/feat/old)" ] && ok || bad "a refused drop deleted the origin branch"
rm -f "$SB/wt-old/dirty.txt"; find "$SB/wt-old" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} +
# a local branch with commits origin lacks is refused
echo more > "$SB/wt-old/more.txt"; G -C "$SB/wt-old" add more.txt; G -C "$SB/wt-old" commit -q -m local
out="$(run drop feat/old "abandoned approach, superseded" --apply)"; has "a local branch ahead of origin is refused" "commits origin lacks" "$out"
G -C "$SB/wt-old" reset -q --hard origin/feat/old; find "$SB/wt-old" -type f -not -path '*/.git/*' -exec touch -d '3 hours ago' {} +
sha="$(git -C "$SB/work" rev-parse origin/feat/old)"
out="$(run drop feat/old "abandoned approach, superseded" --apply)"
has "apply: origin delete" "deleted origin/feat/old" "$out"; has "apply: the worktree goes" "removed worktree" "$out"
has "apply: the local branch goes" "deleted local branch feat/old" "$out"; has "apply: the undo line" "undo: git push origin refs/kit-keep/dropped/feat/old:refs/heads/feat/old" "$out"
[ -z "$(git -C "$SB/origin.git" rev-parse -q --verify refs/heads/feat/old)" ] && ok || bad "origin still has feat/old"
[ "$(git -C "$SB/work" rev-parse -q --verify refs/kit-keep/dropped/feat/old)" = "$sha" ] && ok || bad "the keep ref is missing or wrong"
[ ! -d "$SB/wt-old" ] && ok || bad "the worktree is still there"
dl="$(cat "$SB"/home/.orcastration-kit/branch-ledger/*/drops.tsv 2>/dev/null)"; has "drops.tsv logs the reason" "abandoned approach, superseded" "$dl"
has "drops.tsv logs the sha" "$sha" "$dl"
# a leased delete: origin moved since the fetch → refused, keep ref stays
sandbox; branch feat/moved i.txt 5; fetch
G -C "$SB/work" checkout -q -b tmp origin/feat/moved; echo z > "$SB/work/z.txt"; G -C "$SB/work" add z.txt; G -C "$SB/work" commit -q -m z
G -C "$SB/work" push -q origin tmp:feat/moved; G -C "$SB/work" checkout -q main; G -C "$SB/work" branch -q -D tmp
git -C "$SB/work" update-ref refs/remotes/origin/feat/moved "$(git -C "$SB/work" rev-parse origin/feat/moved~1)"
out="$(run drop feat/moved "abandoned approach, superseded" --apply)"; has "origin moved: the leased delete is refused" "origin refused the delete" "$out"; has "... exit 1" "rc=1" "$out"
[ -n "$(git -C "$SB/origin.git" rev-parse -q --verify refs/heads/feat/moved)" ] && ok || bad "a moved branch was deleted"
# drop --class landed: every landed branch, one by one
sandbox; branch feat/p1 j.txt 5; branch feat/p2 k.txt 5; branch feat/keep l.txt 5; fetch
G -C "$SB/work" cherry-pick origin/feat/p1 origin/feat/p2; G -C "$SB/work" push -q origin main; fetch
out="$(run drop --class landed "landed by cherry-pick" --apply)"
has "class landed drops p1" "deleted origin/feat/p1" "$out"; has "class landed drops p2" "deleted origin/feat/p2" "$out"; hasnt "class landed keeps open work" "feat/keep" "$out"

echo "branch-ledger: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
