#!/usr/bin/env bash
# Tests for scripts/seat-merge.sh (+ lib-builder-worktree.sh, lib-waiting-tickets.sh): ported from the project that grew the script,
# with its fix history. Run: bash tests/seat-merge.test.sh
# Safety: every repo is a throwaway under mktemp (a bare "origin", a builder clone, a merge clone); HOME and the runtime dir are
# temp; git config is isolated; no network. Processes are killed only by exact pid.
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SM="$ROOT/scripts/seat-merge.sh"
pass=0; fail=0; SANDBOXES=(); PIDS=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local p d; for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null || true; done; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }

# sandbox: SB/origin.git (bare), SB/builder (clone), SB/merge (clone = the merge worktree under test), SB/other (a second pusher).
sandbox() {
  SB="$(mktemp -d)"; SANDBOXES+=("$SB"); mkdir -p "$SB/home" "$SB/rt" "$SB/bin"
  git init -q --bare -b main "$SB/origin.git"
  git clone -q "$SB/origin.git" "$SB/builder" 2>/dev/null; G -C "$SB/builder" checkout -q -b main
  mkdir -p "$SB/builder/docs/orchestration" "$SB/builder/src"
  echo base > "$SB/builder/src/a.txt"; echo board > "$SB/builder/docs/orchestration/BOARD.md"
  extra_seed
  G -C "$SB/builder" add -A; G -C "$SB/builder" commit -q -m seed; G -C "$SB/builder" push -q origin main
  git clone -q "$SB/origin.git" "$SB/merge" 2>/dev/null; git clone -q "$SB/origin.git" "$SB/other" 2>/dev/null
}
extra_seed() { :; }
# branch NAME FILE CONTENT: a branch off origin/main with one commit, pushed; BSHA = its sha.
branch() {
  G -C "$SB/builder" fetch -q origin; G -C "$SB/builder" checkout -q -B "$1" origin/main
  mkdir -p "$(dirname "$SB/builder/$2")"; printf '%s\n' "$3" > "$SB/builder/$2"
  G -C "$SB/builder" add "$2"; G -C "$SB/builder" commit -q -m "feat: $1"; G -C "$SB/builder" push -q -f origin "$1"
  BSHA=$(git -C "$SB/builder" rev-parse HEAD)
}
# sm <env pairs...> -- <args...>  -> RC OUT ERR
sm() {
  local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  RC=0
  env HOME="$SB/home" PATH="$SB/bin:$PATH" SEAT_MERGE_REPO="$SB/merge" SEAT_MERGE_RUNTIME_DIR="$SB/rt" SEAT_MERGE_ALLOW_SHARED_CHECKOUT=1 \
    SEAT_MERGE_FORMAT_CMD=true SEAT_MERGE_NIGHTLY_CMD=true "${envs[@]}" bash "$SM" "$@" >"$SB/out" 2>"$SB/err" </dev/null || RC=$?
  OUT="$(cat "$SB/out")"; ERR="$(cat "$SB/err")"
}
omain() { git -C "$SB/origin.git" rev-parse main; }

# 1. usage
sandbox; sm -- onlyone; eq "T1 usage exit" 2 "$RC"; has "T1 usage text" "usage:" "$ERR"

# 2. the happy path: a --no-ff merge whose second parent is the READ sha, pushed, confirmed; nothing else on main
sandbox; branch feat src/b.txt new; before=$(omain)
sm -- feat "$BSHA" "merge: feat"
eq "T2 exit 0" 0 "$RC"; has "T2 says what it merges" "merging origin/feat ${BSHA:0:9} \"feat: feat\"" "$OUT"; has "T2 pushed line" "(origin/main contains it) · 0 retries" "$OUT"
eq "T2 second parent is the READ sha" "$BSHA" "$(git -C "$SB/origin.git" rev-parse "main^2")"; eq "T2 first parent is the old main" "$before" "$(git -C "$SB/origin.git" rev-parse "main^1")"
eq "T2 merge message" "merge: feat" "$(git -C "$SB/origin.git" log -1 --format=%s main)"

# 3. only origin/<branch> is ever merged: a stale local branch of the same name in the merge clone is ignored
sandbox; branch feat src/b.txt new
G -C "$SB/merge" checkout -q -b feat; echo evil > "$SB/merge/src/evil.txt"; G -C "$SB/merge" add -A; G -C "$SB/merge" commit -q -m "local only"; G -C "$SB/merge" checkout -q main
sm -- feat "$BSHA" "merge: feat"
eq "T3 exit 0" 0 "$RC"; eq "T3 the local-only commit never reached main" "" "$(git -C "$SB/origin.git" ls-tree -r --name-only main | grep evil || true)"
eq "T3 the pushed file did" src/b.txt "$(git -C "$SB/origin.git" ls-tree -r --name-only main | grep 'b.txt')"

# 4. refusals before any merge
sandbox; branch feat src/b.txt new; before=$(omain)
sm -- feat 0000000000000000000000000000000000000000 "m"; eq "T4 unknown expected sha" 1 "$RC"; has "T4 says so" "is not a commit here" "$ERR"
sm -- nosuch "$BSHA" "m"; eq "T4 no origin branch" 1 "$RC"; has "T4 says only origin" "no origin/nosuch" "$ERR"
branch feat src/b.txt newer
sm -- feat "$(git -C "$SB/merge" rev-parse origin/main)" "m"; eq "T4 tip moved from the reviewed sha" 1 "$RC"; has "T4 names both" "not the reviewed" "$ERR"
eq "T4 main untouched by every refusal" "$before" "$(omain)"

# 5. already in origin/main = nothing to merge, exit 0
sandbox; branch feat src/b.txt new; sm -- feat "$BSHA" "m"; sm -- feat "$BSHA" "m"
eq "T5 exit 0" 0 "$RC"; has "T5 nothing to merge" "nothing to merge" "$OUT"

# 6. a dirty (tracked) tree is refused; an untracked file in the way and a conflict each get their own refusal; nothing pushed
sandbox; branch feat src/b.txt new; before=$(omain)
echo dirty >> "$SB/merge/src/a.txt"; sm -- feat "$BSHA" "m"; eq "T6 dirty" 1 "$RC"; has "T6 dirty text" "tracked changes" "$ERR"; G -C "$SB/merge" checkout -- src/a.txt
echo mine > "$SB/merge/src/b.txt"; sm -- feat "$BSHA" "m"; eq "T6 untracked in the way" 1 "$RC"; has "T6 own message" "untracked file is in the way (not a conflict)" "$ERR"; rm "$SB/merge/src/b.txt"
sandbox; branch feat src/a.txt "feature side"; G -C "$SB/other" pull -q; echo "main side" > "$SB/other/src/a.txt"; G -C "$SB/other" commit -qam "main edit"; G -C "$SB/other" push -q origin main; before=$(omain)
sm -- feat "$BSHA" "m"; eq "T6 conflict" 1 "$RC"; has "T6 conflict text" "merge conflict" "$ERR"; eq "T6 main untouched" "$before" "$(omain)"; eq "T6 the conflict was aborted (clean tree)" "" "$(git -C "$SB/merge" status --porcelain)"

# 7. the format check runs on the MERGED tree; red = nothing pushed, the worktree is left detached with a reset hint
sandbox; branch feat src/b.txt new; before=$(omain)
sm SEAT_MERGE_FORMAT_CMD='echo "[warn] src/b.txt"; echo "[warn] Code style issues found"; exit 1' -- feat "$BSHA" "m"
eq "T7 exit 1" 1 "$RC"; has "T7 refused" "The format check failed on the merged tree. NOT pushed." "$ERR"; has "T7 lists the file" "Files: src/b.txt" "$ERR"; has "T7 reset hint" "git checkout --detach origin/main" "$ERR"
eq "T7 main untouched" "$before" "$(omain)"; eq "T7 worktree detached on the merge" "" "$(git -C "$SB/merge" symbolic-ref -q HEAD || true)"
# the format command sees the merged tree (after the red above the worktree needs the printed reset first)
G -C "$SB/merge" checkout -q --detach origin/main
sm SEAT_MERGE_FORMAT_CMD='test -f src/b.txt' -- feat "$BSHA" "m"; eq "T7 the check ran on the merged tree" 0 "$RC"
# no format check configured = a note, not a failure
sandbox; branch feat src/b.txt new; sm SEAT_MERGE_FORMAT_CMD= -- feat "$BSHA" "m"; eq "T7 no format check: exit 0" 0 "$RC"; has "T7 says skipped" "no format check configured" "$OUT"

# 8. the default format check refuses BEFORE git is touched when the formatter is not installed
sandbox
extra_seed() { printf '{"scripts":{"format:check":"true"}}\n' > "$SB/builder/package.json"; }
sandbox; extra_seed() { :; }
branch feat src/b.txt new; head0=$(git -C "$SB/merge" rev-parse HEAD)
printf '{"scripts":{"format:check":"true"}}\n' > "$SB/builder/package.json"; G -C "$SB/builder" add package.json; G -C "$SB/builder" commit -qm pkg; G -C "$SB/builder" push -q origin HEAD:main
G -C "$SB/merge" pull -q; head0=$(git -C "$SB/merge" rev-parse HEAD); branch feat2 src/c.txt c
sm SEAT_MERGE_FORMAT_CMD= -- feat2 "$BSHA" "m"; eq "T8 refused" 1 "$RC"; has "T8 says why" "no node_modules/.bin/prettier" "$ERR"; eq "T8 HEAD unchanged (git untouched)" "$head0" "$(git -C "$SB/merge" rev-parse HEAD)"
mkdir -p "$SB/merge/node_modules/.bin"; : > "$SB/merge/node_modules/.bin/prettier"
printf '#!/usr/bin/env bash\necho "npm $*" >> "%s/npm.log"\n' "$SB" > "$SB/bin/npm"; chmod +x "$SB/bin/npm"
sm SEAT_MERGE_FORMAT_CMD= -- feat2 "$BSHA" "m"; eq "T8 with the install it merges" 0 "$RC"; has "T8 ran the project's own script via npm" "npm run format:check" "$(cat "$SB/npm.log" 2>/dev/null)"

# 9. checks: selected by touched path, rerun once on red, refuse on red twice, get the env, install runs only when one applies
sandbox; branch feat src/b.txt new; G -C "$SB/merge" fetch -q
sm SEAT_MERGE_CHECKS=$'srcs | src/* | echo "$SEAT_MERGE_CHECK:$SEAT_MERGE_TOUCHED:${SEAT_MERGE_MERGED:0:7}" > '"$SB"$'/env.out\ndocsonly | docs/* | touch '"$SB"'/docs-ran' SEAT_MERGE_INSTALL_CMD="touch $SB/installed" -- feat "$BSHA" "m"
eq "T9 exit 0" 0 "$RC"; has "T9 the src check ran with its env" "srcs:src/b.txt:" "$(cat "$SB/env.out")"; eq "T9 the docs check did not (no docs path touched)" no "$([ -e "$SB/docs-ran" ] && echo yes || echo no)"; eq "T9 install ran" yes "$([ -e "$SB/installed" ] && echo yes || echo no)"
sandbox; branch feat src/b.txt new
sm SEAT_MERGE_CHECKS="docsonly | docs/* | touch $SB/docs-ran" SEAT_MERGE_INSTALL_CMD="touch $SB/installed" -- feat "$BSHA" "m"; eq "T9 no check applies: install skipped" no "$([ -e "$SB/installed" ] && echo yes || echo no)"; has "T9 says none apply" "none apply" "$OUT"
sandbox; branch feat src/b.txt new; before=$(omain)
sm SEAT_MERGE_CHECKS="flaky | * | [ -f $SB/n ] || { touch $SB/n; exit 1; }" -- feat "$BSHA" "m"; eq "T9 red once = rerun, then green" 0 "$RC"; has "T9 says it reran" "was red; rerunning once" "$OUT"
sandbox; branch feat src/b.txt new; before=$(omain)
sm SEAT_MERGE_CHECKS="broken | * | echo boom; exit 1" -- feat "$BSHA" "m"; eq "T9 red twice refuses" 1 "$RC"; has "T9 names the check" "the check 'broken' is red on the merged tree (twice)" "$ERR"; eq "T9 main untouched" "$before" "$(omain)"
G -C "$SB/merge" checkout -q --detach origin/main   # the red above left the worktree on its merge
sm SEAT_MERGE_CHECKS="no-pipes-here" -- feat "$BSHA" "m"; eq "T9 a malformed check line refuses" 1 "$RC"; has "T9 malformed text" "malformed" "$ERR"
sandbox; branch feat src/b.txt new; sm -- feat "$BSHA" "m"; has "T9 no checks configured is said, not silent" "no checks configured" "$OUT"

# 10. config from the seat_merge: block in ORCHESTRATION.md; the environment wins
sandbox
mkdir -p "$SB/builder/docs/orchestration"
printf 'team:\n  seat: Orca\n\nseat_merge:\n  format_cmd: touch %s/fmt-ran\n  check: blk | src/* | touch %s/blk-ran\n' "$SB" "$SB" > "$SB/builder/docs/orchestration/ORCHESTRATION.md"
G -C "$SB/builder" add -A; G -C "$SB/builder" commit -qm conf; G -C "$SB/builder" push -q origin main; G -C "$SB/merge" pull -q
branch feat src/b.txt new
sm SEAT_MERGE_FORMAT_CMD= -- feat "$BSHA" "m"
eq "T10 exit 0" 0 "$RC"; eq "T10 format_cmd from the block" yes "$([ -e "$SB/fmt-ran" ] && echo yes || echo no)"; eq "T10 check from the block" yes "$([ -e "$SB/blk-ran" ] && echo yes || echo no)"
rm -f "$SB/fmt-ran" "$SB/blk-ran"; branch feat2 src/c.txt c
sm SEAT_MERGE_FORMAT_CMD="touch $SB/env-fmt" SEAT_MERGE_CHECKS="envchk | * | touch $SB/env-chk" -- feat2 "$BSHA" "m"
eq "T10 env format wins" yes "$([ -e "$SB/env-fmt" ] && echo yes || echo no)"; eq "T10 env format: block's did not run" no "$([ -e "$SB/fmt-ran" ] && echo yes || echo no)"; eq "T10 env checks replace the block's" no "$([ -e "$SB/blk-ran" ] && echo yes || echo no)"

# 11. the shared checkout is refused (a linked worktree is required)
sandbox; branch feat src/b.txt new
sm SEAT_MERGE_ALLOW_SHARED_CHECKOUT= -- feat "$BSHA" "m"; eq "T11 shared checkout refused" 1 "$RC"; has "T11 says why" "is the shared checkout, not a linked worktree" "$ERR"
G -C "$SB/merge" worktree add -q --detach "$SB/lw" origin/main
sm SEAT_MERGE_ALLOW_SHARED_CHECKOUT= SEAT_MERGE_REPO="$SB/lw" -- feat "$BSHA" "m"; eq "T11 a linked worktree is accepted" 0 "$RC"

# 12. one run per worktree: a second run is refused with the holder's pid; a lock left by a dead run does not block
sandbox; branch feat src/b.txt new
( sm SEAT_MERGE_FORMAT_CMD="echo \$\$ > $SB/fmtpid; exec sleep 60" -- feat "$BSHA" "m"; echo "$RC" > "$SB/first.rc" ) &
first=$!
for _ in $(seq 1 100); do [ -s "$SB/fmtpid" ] && break; sleep 0.1; done
holder=$(cat "$SB/rt/seat-merge/"*.lock 2>/dev/null | tr -dc '0-9')
PIDS+=("$(cat "$SB/fmtpid" 2>/dev/null)")
RC=0; env HOME="$SB/home" SEAT_MERGE_REPO="$SB/merge" SEAT_MERGE_RUNTIME_DIR="$SB/rt" SEAT_MERGE_ALLOW_SHARED_CHECKOUT=1 SEAT_MERGE_FORMAT_CMD=true bash "$SM" feat "$BSHA" m >"$SB/out2" 2>"$SB/err2" || RC=$?
eq "T12 second run refused" 1 "$RC"; has "T12 names the holder pid" "another seat-merge is running" "$(cat "$SB/err2")"; has "T12 with its pid" "(pid $holder)" "$(cat "$SB/err2")"
kill "$(cat "$SB/fmtpid")" 2>/dev/null; wait "$first" 2>/dev/null
eq "T12 the first run ended refused (format red), not pushed" 1 "$(cat "$SB/first.rc" 2>/dev/null)"
G -C "$SB/merge" checkout -q --detach origin/main
sm -- feat "$BSHA" "m"; eq "T12 a dead holder's lock file never blocks" 0 "$RC"

# 13. yield to a waiting ticket, bounded
sandbox; branch feat src/b.txt new
mkdir -p "$SB/rt/seat-merge"
bash -c 'exec -a docs-push-fake sleep 120' & pp=$!; PIDS+=("$pp"); sleep 0.2
st=$(sed -n 's/.*) //p' "/proc/$pp/stat" | awk '{print $20}'); echo "$pp $st" > "$SB/rt/seat-merge/docs-push-$pp.waiting"
sm SEAT_MERGE_YIELD_MAX_S=2 SEAT_MERGE_YIELD_POLL_S=1 -- feat "$BSHA" "m"
eq "T13 exit 0 after the bound" 0 "$RC"; has "T13 announces the yield" "yielding to pusher pid $pp" "$OUT"; has "T13 warns at the bound and proceeds" "waited 2s for pusher pid $pp" "$ERR"
# a ticket whose owner is gone (or whose pid is another program) is ignored and removed, with no wait
sandbox; branch feat src/b.txt new; mkdir -p "$SB/rt/seat-merge"; echo "999999 1" > "$SB/rt/seat-merge/docs-push-999999.waiting"
start=$SECONDS; sm SEAT_MERGE_YIELD_MAX_S=30 -- feat "$BSHA" "m"
eq "T13 dead ticket: exit 0" 0 "$RC"; hasnt "T13 dead ticket: no yield" "yielding" "$OUT"; eq "T13 dead ticket removed" no "$([ -e "$SB/rt/seat-merge/docs-push-999999.waiting" ] && echo yes || echo no)"
sandbox; branch feat src/b.txt new; mkdir -p "$SB/rt/seat-merge"
sleep 120 & rp=$!; PIDS+=("$rp"); echo "$rp 1" > "$SB/rt/seat-merge/docs-push-$rp.waiting"
sm SEAT_MERGE_YIELD_MAX_S=30 -- feat "$BSHA" "m"; hasnt "T13 a reused pid (wrong command, wrong start time) is no owner" "yielding" "$OUT"
# bad bounds fall back to the defaults with a warning
sandbox; branch feat src/b.txt new; sm SEAT_MERGE_YIELD_MAX_S=1h SEAT_MERGE_YIELD_POLL_S=0 -- feat "$BSHA" "m"
has "T13 bad max warned" "ignoring yield_max_s='1h'" "$ERR"; has "T13 bad poll warned" "ignoring yield_poll_s='0'" "$ERR"

# 14. a push lost to commits that touch only the allowed paths is redone without re-running the checks; a foreign path refuses
race() {  # <path>: a commit to origin/main from the second clone, run as a check
  printf '#!/usr/bin/env bash\ncd "%s" && git pull -q && mkdir -p "$(dirname "%s")" && echo r >> "%s" && git add -A && git commit -qm race && git push -q origin HEAD:main\n' "$SB/other" "$1" "$1" > "$SB/bin/race.sh"; chmod +x "$SB/bin/race.sh"
}
sandbox; branch feat src/b.txt new; race docs/orchestration/BOARD.md
sm SEAT_MERGE_CHECKS="race | * | bash $SB/bin/race.sh; echo ran >> $SB/checkruns" -- feat "$BSHA" "m"
eq "T14 exit 0" 0 "$RC"; has "T14 says it redid the merge" "merge redone" "$OUT"; has "T14 one retry" "· 1 retry" "$OUT"; eq "T14 the checks ran once (not re-run on the redo)" 1 "$(wc -l < "$SB/checkruns")"
eq "T14 the redone merge keeps the READ sha as 2nd parent" "$BSHA" "$(git -C "$SB/origin.git" rev-parse main^2)"; eq "T14 the racer's board commit is on main" r "$(git -C "$SB/origin.git" show main:docs/orchestration/BOARD.md | tail -1)"
sandbox; branch feat src/b.txt new; race src/foreign.txt; G -C "$SB/merge" fetch -q
sm SEAT_MERGE_CHECKS="race | * | bash $SB/bin/race.sh" -- feat "$BSHA" "m"
eq "T14 foreign path refuses" 1 "$RC"; has "T14 says outside the allowed paths" "outside the allowed paths (src/foreign.txt" "$ERR"; has "T14 nothing forced" "NOT pushed" "$ERR"
eq "T14 main is the racer's, our merge is not on it" "" "$(git -C "$SB/origin.git" log main --format=%H | grep -x "$BSHA" || true)"
sandbox; branch feat src/b.txt new; race src/foreign.txt
sm SEAT_MERGE_ALLOWED_PATHS="src/ docs/orchestration/" SEAT_MERGE_CHECKS="race | * | bash $SB/bin/race.sh" -- feat "$BSHA" "m"; eq "T14 allowed_paths is configurable" 0 "$RC"

# 15. the merged row's builder worktree: removed when provably idle, kept (with the reason) otherwise
sandbox; branch feat src/b.txt new
G -C "$SB/merge" fetch -q; G -C "$SB/merge" worktree add -q "$SB/bw" -b feat origin/feat
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; eq "T15 exit 0" 0 "$RC"; has "T15 removed the idle worktree" "removed builder worktree" "$OUT"; eq "T15 it is gone" no "$([ -d "$SB/bw" ] && echo yes || echo no)"
sandbox; branch feat src/b.txt new; G -C "$SB/merge" fetch -q; G -C "$SB/merge" worktree add -q "$SB/bw" -b feat origin/feat; echo wip > "$SB/bw/untracked.txt"
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; has "T15 dirty worktree kept with the reason" "kept builder worktree" "$OUT"; has "T15 reason" "uncommitted or untracked" "$OUT"; eq "T15 still there" yes "$([ -d "$SB/bw" ] && echo yes || echo no)"
sandbox; branch feat src/b.txt new; G -C "$SB/merge" fetch -q; G -C "$SB/merge" worktree add -q "$SB/bw" -b feat origin/feat
sm -- feat "$BSHA" "m"; has "T15 a file changed in the last 30 min keeps it" "a file changed in the last 30 min" "$OUT"

# 16. the CHECKED merge sha is what is pushed, never HEAD: a commit made in the worktree after the merge must not ride along
sandbox; branch feat src/b.txt new
sm SEAT_MERGE_CHECKS="sneaky | * | git commit --allow-empty -qm sneaky" -- feat "$BSHA" "m"
eq "T16 exit 0" 0 "$RC"; eq "T16 the sneaky commit is not on main" "" "$(git -C "$SB/origin.git" log main --format=%s | grep -x sneaky || true)"; eq "T16 main's tip is the checked merge" "m" "$(git -C "$SB/origin.git" log -1 --format=%s main)"

# 17. a rejected push with NO race (origin/main did not move) is a plain refusal, not a retry loop (READ LOW-1: mutant S14,
#     deleting that guard, used to survive because only the race paths were tested).
sandbox; branch feat src/b.txt new
printf '#!/bin/sh\nexit 1\n' > "$SB/origin.git/hooks/pre-receive"; chmod +x "$SB/origin.git/hooks/pre-receive"
sm SEAT_MERGE_CHECKS="count | * | echo ran >> $SB/checkruns" -- feat "$BSHA" "m"
eq "T17 exit 1" 1 "$RC"; has "T17 says the push failed" "push failed" "$ERR"; has "T17 says origin/main did not move" "did not move" "$ERR"
hasnt "T17 no retry" "retry" "$OUT"; eq "T17 the checks ran once" 1 "$(wc -l < "$SB/checkruns")"
has "T17 nothing forced, the reset hint is the last line" "git checkout --detach origin/main" "$(tail -n1 "$SB/err")"

# 18. the runtime dir follows KIT_RUNTIME_DIR like gate-throttle.sh and quiet-mode.sh (READ LOW-3); SEAT_MERGE_RUNTIME_DIR wins
sandbox; branch feat src/b.txt new
sm SEAT_MERGE_RUNTIME_DIR= KIT_RUNTIME_DIR="$SB/kitrt" -- feat "$BSHA" "m"
eq "T18 exit 0" 0 "$RC"; eq "T18 the lock lives under KIT_RUNTIME_DIR" 1 "$(ls "$SB/kitrt/seat-merge"/*.lock 2>/dev/null | wc -l | tr -d ' ')"
eq "T18 and not under HOME" no "$([ -d "$SB/home/.orcastration-kit" ] && echo yes || echo no)"
sandbox; branch feat src/b.txt new
sm KIT_RUNTIME_DIR="$SB/kitrt" -- feat "$BSHA" "m"
eq "T18 SEAT_MERGE_RUNTIME_DIR beats KIT_RUNTIME_DIR" 0 "$(ls "$SB/kitrt/seat-merge" 2>/dev/null | wc -l | tr -d ' ')"

# 19. config is read from THIS worktree's checkout BEFORE the merge (READ LOW-2): a branch that adds a red check does not
#     gate its own merge; the next run, from the merged tree, does. The header says so.
sandbox
extra_seed() { :; }
branch feat docs/orchestration/ORCHESTRATION.md "$(printf 'seat_merge:\n  check: boom | * | false')"
sm SEAT_MERGE_CHECKS= -- feat "$BSHA" "m"
eq "T19 the branch's own new check does not gate its merge" 0 "$RC"
branch feat2 src/c.txt new; G -C "$SB/merge" checkout -q --detach origin/main
sm SEAT_MERGE_CHECKS= -- feat2 "$BSHA" "m2"
eq "T19 from the merged tree the new check applies and is red" 1 "$RC"; has "T19 names the check" "boom" "$ERR"
has "T19 the header says the config is read before the merge" "read BEFORE the merge" "$(sed -n 1,60p "$SM")"

# 20. templates/ORCHESTRATION.md documents the seat_merge: block: every hook, a recommended `*` check, and the block parses
T="$ROOT/templates/ORCHESTRATION.md"
tb="$(awk '/^seat_merge:[[:space:]]*$/{on=1;print;next} on&&/^[[:space:]]+[a-z_]+:/{print;next} on{exit}' "$T")"
for k in format_cmd install_cmd check allowed_paths yield_max_s yield_poll_s idle_minutes marker_exempt; do
  has "T20 template seat_merge: block carries $k" "  $k:" "$tb"
done
has "T20 the recommended check runs on every merge (globs *)" "| * |" "$tb"
for k in format_cmd install_cmd allowed_paths yield_max_s yield_poll_s idle_minutes marker_exempt SEAT_MERGE_LOG_DIR SEAT_MERGE_RUNTIME_DIR; do
  has "T20 the template prose explains $k" "$k" "$(cat "$T")"
done
sandbox; branch feat src/b.txt new
mkdir -p "$SB/merge/docs/orchestration"
sed -E 's/<[^>]*>/true/g' "$T" > "$SB/merge/docs/orchestration/ORCHESTRATION.md"
sm SEAT_MERGE_FORMAT_CMD= SEAT_MERGE_CHECKS= SEAT_MERGE_ALLOWED_PATHS= -- feat "$BSHA" "m"
eq "T20 the template's block runs as written (placeholders filled)" 0 "$RC"; has "T20 its * check ran" "check '" "$OUT"


# ---- ported fixes (kit 0.16.1) ----
reset_wt() { G -C "$SB/merge" checkout -q --detach origin/main; }
lockfile_of() { printf '%s/rt/seat-merge/%s.lock' "$SB" "$(printf %s "$(cd "$SB/merge" && git rev-parse --show-toplevel)" | sha256sum | cut -c1-16)"; }
M7='<<<<<<<'; M8='======='; M9='>>>>>>>'

# 21. committed conflict markers in the merged tree are listed and refused BEFORE the format check; nothing is pushed
sandbox; branch feat src/b.txt "$(printf 'x\n%s HEAD\nmine\n%s\ntheirs\n%s other\n' "$M7" "$M8" "$M9")"; before=$(omain)
sm SEAT_MERGE_FORMAT_CMD="touch $SB/fmt-ran" -- feat "$BSHA" "m"
eq "T21 exit 1" 1 "$RC"; has "T21 says markers" "committed conflict markers" "$ERR"; has "T21 lists file and line" "src/b.txt:2: $M7 HEAD" "$ERR"
eq "T21 refused before the format check" no "$([ -e "$SB/fmt-ran" ] && echo yes || echo no)"; eq "T21 main untouched" "$before" "$(omain)"; has "T21 reset hint" "git checkout --detach origin/main" "$ERR"
# a lone ======= (a setext underline) is not a conflict
sandbox; branch feat src/b.txt "$(printf 'Title\n%s\nbody\n' "$M8")"; sm -- feat "$BSHA" "m"; eq "T21 a lone rule line merges" 0 "$RC"
# markdown is scanned; an exempt prefix (config line or env) is skipped
sandbox; branch feat docs/n.md "$(printf '%s a\nb\n%s\nc\n%s z\n' "$M7" "$M8" "$M9")"; sm -- feat "$BSHA" "m"; eq "T21 markdown is scanned" 1 "$RC"; reset_wt
sm SEAT_MERGE_MARKER_EXEMPT=$'# quoted on purpose\ndocs/n.md' -- feat "$BSHA" "m"; eq "T21 an exempt prefix is skipped" 0 "$RC"
# the exempt list comes from the tree BEFORE the merge: a branch that adds its own exemption does not get it
sandbox; mkdir -p "$SB/builder/docs/orchestration"; printf 'seat_merge:\n  check: ok | docs/none/* | true\n' > "$SB/builder/docs/orchestration/ORCHESTRATION.md"
G -C "$SB/builder" add -A; G -C "$SB/builder" commit -qm conf; G -C "$SB/builder" push -q origin main; G -C "$SB/merge" pull -q
G -C "$SB/builder" fetch -q origin; G -C "$SB/builder" checkout -q -B feat origin/main
printf 'seat_merge:\n  marker_exempt: src/\n  check: ok | docs/none/* | true\n' > "$SB/builder/docs/orchestration/ORCHESTRATION.md"; mkdir -p "$SB/builder/src"; printf '%s a\nb\n%s\nc\n%s z\n' "$M7" "$M8" "$M9" > "$SB/builder/src/q.txt"
G -C "$SB/builder" add -A; G -C "$SB/builder" commit -qm "feat: self-exempt"; G -C "$SB/builder" push -q -f origin feat; BSHA=$(git -C "$SB/builder" rev-parse HEAD)
sm -- feat "$BSHA" "m"; eq "T21 a branch cannot exempt its own markers" 1 "$RC"; has "T21 names the file" "src/q.txt" "$ERR"

# 22. TERM, INT and HUP end the run at once as 128+n, end the running check, and keep the check log
# SEAT_MERGE_T22_REPEAT=N repeats this block N times and SEAT_MERGE_T22_SIGNALS="HUP:129" narrows it, SEAT_MERGE_T22_ONLY=1 ends the suite after it:
# knobs for looping the block under load; every default leaves the suite as it was.
for _rep in $(seq 1 "${SEAT_MERGE_T22_REPEAT:-1}"); do
for sg in ${SEAT_MERGE_T22_SIGNALS:-TERM:143 INT:130 HUP:129}; do
  name=${sg%%:*}; want=${sg##*:}
  sandbox; branch feat src/b.txt new; before=$(omain)
  # The launcher is python so the status is Python's returncode: a normal exit by the trap is +143 (130, 129), while death BY the signal is
  # -15 (-2, -1). A bash subshell's $? shows 143 for both and could not tell the trap from no trap. The launcher also restores SIGINT (a
  # background job of a non-interactive shell starts with it ignored, and an ignored signal cannot be trapped) and writes the script's pid.
  rm -f "$SB/rc" "$SB/scr.pid"
  # SEAT_MERGE_T22_PKILL_DELAY=S widens the window between the script's two kills (its direct children first, then the job) by S seconds, so
  # a check that goes on after its sleep is ended shows at once instead of once in many runs on a busy machine.
  if [ -n "${SEAT_MERGE_T22_PKILL_DELAY:-}" ]; then printf '#!/bin/sh\n%s "$@"; rc=$?; sleep %s; exit $rc\n' "$(command -v pkill)" "$SEAT_MERGE_T22_PKILL_DELAY" > "$SB/bin/pkill"; chmod +x "$SB/bin/pkill"; fi
  ( env HOME="$SB/home" PATH="$SB/bin:$PATH" SEAT_MERGE_REPO="$SB/merge" SEAT_MERGE_RUNTIME_DIR="$SB/rt" SEAT_MERGE_ALLOW_SHARED_CHECKOUT=1 SEAT_MERGE_FORMAT_CMD=true \
      SEAT_MERGE_CHECKS="slow | * | echo 'FAIL-line from the check'; echo \$\$ > $SB/chk.pid; sleep 60 && touch $SB/chk.done" \
      python3 -c 'import signal, subprocess, sys
p = subprocess.Popen(["bash"] + sys.argv[3:], stdin=subprocess.DEVNULL, preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
open(sys.argv[1], "w").write(str(p.pid))
open(sys.argv[2], "w").write(str(p.wait()))' "$SB/scr.pid" "$SB/rc" "$SM" feat "$BSHA" "m" >"$SB/out" 2>"$SB/err" ) & smpid=$!; PIDS+=("$smpid")
  for _ in $(seq 1 50); do [ -s "$SB/chk.pid" ] && break; sleep 0.1; done
  chkpid=$(cat "$SB/chk.pid" 2>/dev/null); scr=$(cat "$SB/scr.pid")
  [ -n "$chkpid" ] && [ -n "$scr" ] && ok || bad "T22 $name: the check or the script never wrote its pid (check='$chkpid' script='$scr'): the cases below would pass for nothing"
  # The done file is written only when the sleep ENDS ON ITS OWN ("sleep 60 && touch"): the script ends a check by killing its direct children
  # first (the sleep) and the job itself a moment later, and a plain "sleep 60; touch" went on to write the file in that gap (found by looping
  # this block with SEAT_MERGE_T22_PKILL_DELAY; the file was written 56 ms after the signal, not 60 s later).
  # Markers, printed only on a red: the time the signal was sent, whether the script had the signal caught (SigCgt) and its state, and
  # (below) when the script ended and when the check wrote its done file. A done file written within a moment of the signal means the
  # check's sleep was ended by the signal and the shell went on, not that the run waited 60 s.
  grep -E '^(State|SigBlk|SigIgn|SigCgt)' "/proc/$scr/status" > "$SB/mark.status" 2>/dev/null || true
  date +%s.%N > "$SB/mark.sent"; kill -s "$name" "$scr"; wait "$smpid" 2>/dev/null; date +%s.%N > "$SB/mark.waited"
  eq "T22 $name exits $want by the trap (a death by the signal would read -$((want - 128)))" "$want" "$(cat "$SB/rc")"; if [ ! -e "$SB/chk.done" ]; then ok; else bad "T22 $name: the run waited for the check to end by itself [sent $(cat "$SB/mark.sent") waited $(cat "$SB/mark.waited") done-file $(stat -c %.9Y "$SB/chk.done") rc-file $(stat -c %.9Y "$SB/rc"); script before the signal: $(tr '\n' ' ' < "$SB/mark.status")]"; fi
  sleep 0.3; eq "T22 $name: the check is gone" no "$(kill -0 "$chkpid" 2>/dev/null && echo yes || echo no)"
  has "T22 $name: the log is kept" "check log kept:" "$(cat "$SB/err")"; has "T22 $name: its failure line is shown" "FAIL-line from the check" "$(cat "$SB/err")"
  eq "T22 $name: main untouched" "$before" "$(omain)"
done
done
# 22c. the job is ended BEFORE its children: a check whose next command follows a killed one must never get to run it. The old order killed the
# job's direct children first (pkill -P) and the job a moment later, so the job's shell went on to its next command in the gap (found with
# SEAT_MERGE_T22_PKILL_DELAY). Here the pkill shim holds the gap open for 2 s on EVERY run: the old order writes next.done inside it, the
# new order has no pkill call and no gap. The check logs a line, then `sleep 60; touch next.done` (a `;`, so a killed sleep lets the shell go on).
# Mutant: swap the two kills back in seat_merge_end_job. The case waits for the run to END (an event), then reads the file; no clock bound.
sandbox; branch feat src/b.txt new
printf '#!/bin/sh\n%s "$@"; rc=$?; sleep 2; exit $rc\n' "$(command -v pkill)" > "$SB/bin/pkill"; chmod +x "$SB/bin/pkill"
rm -f "$SB/rc" "$SB/scr.pid" "$SB/chk.pid" "$SB/next.done"
( env HOME="$SB/home" PATH="$SB/bin:$PATH" SEAT_MERGE_REPO="$SB/merge" SEAT_MERGE_RUNTIME_DIR="$SB/rt" SEAT_MERGE_ALLOW_SHARED_CHECKOUT=1 SEAT_MERGE_FORMAT_CMD=true \
    SEAT_MERGE_CHECKS="slow | * | echo \$\$ > $SB/chk.pid; sleep 60; touch $SB/next.done" \
    python3 -c 'import signal, subprocess, sys
p = subprocess.Popen(["bash"] + sys.argv[3:], stdin=subprocess.DEVNULL)
open(sys.argv[1], "w").write(str(p.pid))
open(sys.argv[2], "w").write(str(p.wait()))' "$SB/scr.pid" "$SB/rc" "$SM" feat "$BSHA" "m" >"$SB/out" 2>"$SB/err" ) & smpid=$!; PIDS+=("$smpid")
for _ in $(seq 1 50); do [ -s "$SB/chk.pid" ] && break; sleep 0.1; done
chkpid=$(cat "$SB/chk.pid" 2>/dev/null); scr=$(cat "$SB/scr.pid" 2>/dev/null)
[ -n "$chkpid" ] && [ -n "$scr" ] && ok || bad "T22c the check or the script never wrote its pid (check='$chkpid' script='$scr')"
kill -s TERM "$scr"; wait "$smpid" 2>/dev/null
eq "T22c exits 143 by the trap" 143 "$(cat "$SB/rc" 2>/dev/null)"
if [ ! -e "$SB/next.done" ]; then ok; else bad "T22c the check's NEXT command ran after the signal (the job was ended after its children)"; fi
sleep 0.3; eq "T22c the check is gone" no "$(kill -0 "$chkpid" 2>/dev/null && echo yes || echo no)"

[ -z "${SEAT_MERGE_T22_ONLY:-}" ] || { echo "seat-merge (T22 only): $pass passed, $fail failed"; [ "$fail" -eq 0 ]; exit; }

# 22b. a GREEN run keeps no check log (the log is for a refused run only)
sandbox; branch feat src/b.txt new
sm SEAT_MERGE_LOG_DIR="$SB/keptlogs" SEAT_MERGE_CHECKS="loud | * | echo 'FAIL-looking line from a green check'" -- feat "$BSHA" "m"
eq "T22b green run: exit 0" 0 "$RC"; eq "T22b a green run leaves the log dir empty" 0 "$(ls -A "$SB/keptlogs" 2>/dev/null | wc -l | tr -d ' ')"; hasnt "T22b no 'check log kept' line" "check log kept" "$ERR"

# 23. every origin fetch and push retries a TRANSIENT denial, never a rejection by the remote
sandbox; branch feat src/b.txt new; real_git=$(command -v git)
cat > "$SB/bin/git" <<EOF
#!/usr/bin/env bash
case "\$1" in fetch|push) n=\$(cat "$SB/n.\$1" 2>/dev/null || echo 0); echo \$((n+1)) > "$SB/n.\$1"
  lim=0; [ "\$1" = fetch ] && lim=\${FAIL_fetch:-0}; [ "\$1" = push ] && lim=\${FAIL_push:-0}
  if [ "\$n" -lt "\$lim" ]; then echo "git@host: Permission denied (publickey)." >&2; echo "fatal: Could not read from remote repository." >&2; exit 128; fi ;; esac
exec "$real_git" "\$@"
EOF
chmod +x "$SB/bin/git"
sm GIT_NET_BACKOFF_S=0 FAIL_fetch=2 FAIL_push=1 -- feat "$BSHA" "m"
eq "T23 exit 0 after transient denials" 0 "$RC"; has "T23 says it retried the fetch" "transient git failure, retry 1/7" "$ERR"; eq "T23 the push ran twice (one denial)" 2 "$(cat "$SB/n.push")"
# all denied: gives up, the caller's refusal runs, nothing pushed
sandbox; branch feat src/b.txt new; cp "$SB/../$(basename "$SB")/bin/git" "$SB/bin/git" 2>/dev/null
cat > "$SB/bin/git" <<EOF
#!/usr/bin/env bash
case "\$1" in fetch) echo "ssh: connect to host h port 22: Connection timed out" >&2; exit 128 ;; esac
exec "$real_git" "\$@"
EOF
chmod +x "$SB/bin/git"; before=$(omain)
sm GIT_NET_BACKOFF_S=0 GIT_NET_TRIES=3 -- feat "$BSHA" "m"; eq "T23 gives up: exit 1" 1 "$RC"; has "T23 says gave up" "gave up after 3 tries" "$ERR"; has "T23 the refusal runs" "fetch failed" "$ERR"; eq "T23 main untouched" "$before" "$(omain)"
# a rejection by the remote is never retried (one push call, then the plain refusal)
sandbox; branch feat src/b.txt new
cat > "$SB/bin/git" <<EOF
#!/usr/bin/env bash
[ "\$1" = push ] && echo x >> "$SB/pushes"
exec "$real_git" "\$@"
EOF
chmod +x "$SB/bin/git"; printf '#!/bin/sh\necho "remote: denied by hook" >&2\nexit 1\n' > "$SB/origin.git/hooks/pre-receive"; chmod +x "$SB/origin.git/hooks/pre-receive"
sm GIT_NET_BACKOFF_S=0 -- feat "$BSHA" "m"; eq "T23 rejected push: exit 1" 1 "$RC"; eq "T23 rejected push ran once" 1 "$(wc -l < "$SB/pushes")"; hasnt "T23 no retry line" "transient" "$ERR"

# 24. HEAD must be on origin/main at the start: a re-run after a red needs the printed reset first
sandbox; branch feat src/b.txt new; before=$(omain)
sm SEAT_MERGE_CHECKS="red | * | exit 1" -- feat "$BSHA" "m"; eq "T24 the first run is red" 1 "$RC"
sm -- feat "$BSHA" "m"; eq "T24 a re-run without the reset is refused" 1 "$RC"; has "T24 says HEAD is not on origin/main" "is not on origin/main" "$ERR"; has "T24 prints the reset" "git checkout --detach origin/main" "$ERR"; eq "T24 main untouched" "$before" "$(omain)"
reset_wt; sm -- feat "$BSHA" "m"; eq "T24 after the reset it merges" 0 "$RC"
# a local commit on the merge worktree is refused too, and nothing is touched
sandbox; branch feat src/b.txt new; echo local > "$SB/merge/src/loc.txt"; G -C "$SB/merge" add src/loc.txt; G -C "$SB/merge" commit -qm "local commit"; h0=$(git -C "$SB/merge" rev-parse HEAD)
sm -- feat "$BSHA" "m"; eq "T24 local commit: refused" 1 "$RC"; eq "T24 HEAD untouched" "$h0" "$(git -C "$SB/merge" rev-parse HEAD)"

# 25. stage time comes from the monotonic clock ($MONO_CLOCK_FILE is the seam), never $SECONDS
sandbox; branch feat src/b.txt new; echo "100.00 5.00" > "$SB/mono"
sm MONO_CLOCK_FILE="$SB/mono" SEAT_MERGE_CHECKS="clk | * | echo 107.60 1.0 > $SB/mono" -- feat "$BSHA" "m"
eq "T25 exit 0" 0 "$RC"; has "T25 the check time is the clock's span" "checks took 7s" "$OUT"
sandbox; branch feat src/b.txt new; echo "100.00 5.00" > "$SB/mono"
sm MONO_CLOCK_FILE="$SB/mono" SEAT_MERGE_CHECKS="clk | * | echo 90.00 1.0 > $SB/mono" -- feat "$BSHA" "m"; has "T25 a clock that went back prints 0, not a negative" "checks took 0s" "$OUT"

# 26. an orphan holding the lock is named with the command that clears it; a live seat-merge is still "another seat-merge"
sandbox; branch feat src/b.txt new; mkdir -p "$SB/rt/seat-merge"; lk=$(lockfile_of)
bash -c 'exec 8<>"$0"; flock -n 8 || exit 9; exec sleep 120' "$lk" & orph=$!; PIDS+=("$orph"); sleep 0.3
sm -- feat "$BSHA" "m"; eq "T26 orphan: exit 1" 1 "$RC"; has "T26 names the orphan pid" "held only by orphan pid $orph" "$ERR"; has "T26 gives the clearing command" "kill $orph" "$ERR"
kill "$orph" 2>/dev/null; wait "$orph" 2>/dev/null
bash -c 'exec 8<>"$0"; flock -n 8 || exit 9; exec -a seat-merge.sh sleep 120' "$lk" & live=$!; PIDS+=("$live"); sleep 0.3
sm -- feat "$BSHA" "m"; eq "T26 live holder: exit 1" 1 "$RC"; has "T26 live holder: another seat-merge" "another seat-merge is running" "$ERR"; hasnt "T26 not called an orphan" "orphan" "$ERR"

# 27. after a pushed merge the main checkout is moved on (sync-main-checkout.sh runs; it never fails the merge)
sandbox; branch feat src/b.txt new; sm -- feat "$BSHA" "m"
eq "T27 exit 0" 0 "$RC"; has "T27 the sync line is printed" "main-checkout:" "$OUT"


# 28. the builder-worktree removal check: an untracked node_modules SYMLINK is rebuildable (and unlinked, never its target),
#     python bytecode is rebuildable output, and a cone sparse tree's hidden files outside its set do not keep it forever
. "$ROOT/scripts/lib-builder-worktree.sh"
bw_new() {  # <name>: a clean builder worktree on its own branch at origin/main; sets W
  sandbox; G -C "$SB/merge" fetch -q; W="$SB/$1"; G -C "$SB/merge" worktree add -q "$W" -b "br-$1" origin/main
}
blocker() { ( cd "$SB/merge" && SEAT_MERGE_IDLE_MINUTES=0 worktree_removal_blocker "$W" "br-$1" "" ); }
bw_new a; mkdir "$SB/realnm"; echo keep > "$SB/realnm/x"; ln -s "$SB/realnm" "$W/node_modules"
eq "T28 an untracked node_modules symlink is not work" "" "$(blocker a)"
( cd "$SB/merge" && worktree_remove_clean "$W" ) >/dev/null 2>&1; eq "T28 remove_clean removes the tree" no "$([ -d "$W" ] && echo yes || echo no)"; eq "T28 the link's target is untouched" keep "$(cat "$SB/realnm/x")"
bw_new b; mkdir "$W/node_modules"; echo mine > "$W/node_modules/x"
has "T28 a real untracked node_modules directory is work" "uncommitted or untracked" "$(blocker b)"
bw_new c; ln -s "$SB/rl" "$W/node_modules"; echo wip > "$W/notes.txt"
( cd "$SB/merge" && worktree_remove_clean "$W" ) >"$SB/o" 2>&1; rc=$?; eq "T28 remove_clean refuses another untracked file" 1 "$rc"; has "T28 says which" "notes.txt" "$(cat "$SB/o")"; eq "T28 and unlinks nothing" yes "$([ -L "$W/node_modules" ] && echo yes || echo no)"
bw_new d; printf '__pycache__/\nsecret.env\n' >> "$SB/merge/.git/info/exclude"; mkdir -p "$W/src/__pycache__"; : > "$W/src/__pycache__/m.pyc"
eq "T28 ignored python bytecode is rebuildable output" "" "$(blocker d)"
: > "$W/secret.env"; has "T28 another ignored file keeps the tree" "ignored file that is not rebuildable output (secret.env)" "$(blocker d)"
bw_new e; G -C "$W" sparse-checkout init --cone; G -C "$W" sparse-checkout set src
eq "T28 a cone tree: hidden files outside its set do not keep it" "" "$(blocker e)"
G -C "$W" update-index --assume-unchanged src/a.txt; has "T28 a lowercase assume-unchanged tag keeps it, sparse or not" "skip-worktree or assume-unchanged file (h src/a.txt)" "$(blocker e)"
G -C "$W" update-index --no-assume-unchanged src/a.txt
# with sparse.expectFilesOutsideOfPatterns a PRESENT file outside the set keeps its S bit and status hides it: that may be work
G -C "$W" config sparse.expectFilesOutsideOfPatterns true; mkdir -p "$W/docs/orchestration"; echo work > "$W/docs/orchestration/BOARD.md"
has "T28 a present file outside the set is kept" "skip-worktree or assume-unchanged file (S docs/orchestration/BOARD.md)" "$(blocker e)"
bw_new f; G -C "$W" update-index --skip-worktree src/a.txt; has "T28 a non-sparse tree keeps a skip-worktree file" "skip-worktree or assume-unchanged file" "$(blocker f)"

# 29. the merged row's builder worktree with only a node_modules symlink extra is removed by seat-merge itself
sandbox; branch feat src/b.txt new; G -C "$SB/merge" fetch -q; G -C "$SB/merge" worktree add -q "$SB/bw" -b feat origin/feat; mkdir "$SB/shared-nm"; ln -s "$SB/shared-nm" "$SB/bw/node_modules"
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; has "T29 removed the worktree that held a node_modules link" "removed builder worktree" "$OUT"; eq "T29 it is gone" no "$([ -d "$SB/bw" ] && echo yes || echo no)"; eq "T29 the install behind the link stays" yes "$([ -d "$SB/shared-nm" ] && echo yes || echo no)"


# 29b. the removal log and the work_layout key. Key off: the output is the same line as before and ONE log line is written
#      in the runtime override's parent; a kept tree writes none. Key on (work_layout: enforced, committed on main): the row's other trees
#      are named, never removed; the last tree of a row takes its empty row folder with it.
sandbox; branch feat src/b.txt new; G -C "$SB/merge" fetch -q; G -C "$SB/merge" worktree add -q "$SB/bw" -b feat origin/feat
tipbw=$(git -C "$SB/bw" rev-parse HEAD); bwp="$(cd "$SB/bw" && pwd -P)"
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"
eq "T29b key off: the removal line, exactly as before" "seat-merge: removed builder worktree $bwp (clean: no tracked, untracked or non-rebuildable ignored file; no commit beyond origin/main; no file changed in 0 min; no process cwd inside)" "$(grep '^seat-merge: removed builder worktree' "$SB/out")"
eq "T29b key off: no layout line" "" "$(grep 'other trees of this row' "$SB/out")"
eq "T29b one log line" 1 "$(wc -l < "$SB/work-tree-removals.log" | tr -d ' ')"
eq "T29b log: path, branch, tip, who" "$(printf '%s\tfeat\t%s\tseat-merge' "$bwp" "$tipbw")" "$(cut -f2- "$SB/work-tree-removals.log")"
sandbox; branch feat src/b.txt new; G -C "$SB/merge" fetch -q; G -C "$SB/merge" worktree add -q "$SB/bw" -b feat origin/feat; echo wip > "$SB/bw/untracked.txt"
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; eq "T29b a kept tree writes no log line" no "$([ -f "$SB/work-tree-removals.log" ] && echo yes || echo no)"
# key on
keyon_sandbox() {
  sandbox; G -C "$SB/builder" fetch -q origin; G -C "$SB/builder" checkout -q -B main origin/main
  mkdir -p "$SB/builder/docs/orchestration"; printf 'work_layout: enforced\n' > "$SB/builder/docs/orchestration/ORCHESTRATION.md"
  G -C "$SB/builder" add docs/orchestration/ORCHESTRATION.md; G -C "$SB/builder" commit -q -m "docs: key"; G -C "$SB/builder" push -q origin main
  branch feat src/b.txt new; G -C "$SB/merge" fetch -q
}
keyon_sandbox; mkdir -p "$SB/x/trees/rows/R1"; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s1" -b feat origin/feat; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s2" -b other origin/main
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"
has "T29b key on: the merged tree is removed" "removed builder worktree" "$OUT"; has "T29b key on: the row's other tree is named" "other trees of this row still stand: $(cd "$SB/x/trees/rows/R1/s2" && pwd -P)" "$OUT"
eq "T29b key on: the other tree is NOT removed" yes "$([ -d "$SB/x/trees/rows/R1/s2" ] && echo yes || echo no)"
keyon_sandbox; mkdir -p "$SB/x/trees/rows/R1"; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s1" -b feat origin/feat
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"
eq "T29b key on: the last tree of the row takes its empty row folder" no "$([ -d "$SB/x/trees/rows/R1" ] && echo yes || echo no)"; eq "T29b key on: the parent folders stay" yes "$([ -d "$SB/x/trees/rows" ] && echo yes || echo no)"
keyon_sandbox; G -C "$SB/merge" worktree add -q "$SB/bw" -b feat origin/feat; sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"
eq "T29b key on, a tree outside trees/rows: no layout line" "" "$(grep 'other trees of this row' "$SB/out")"; has "T29b and it is removed as before" "removed builder worktree" "$OUT"
# T29c : the last tree of a row is gone and the row has a folder of its own: ONE hint line names the archive command and never runs it
keyon_sandbox; mkdir -p "$SB/x/trees/rows/R1" "$SB/x/rows/R1"; echo v > "$SB/x/rows/R1/verdict.md"; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s1" -b feat origin/feat
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"
eq "T29c key on: ONE hint line" 1 "$(grep -c 'work-archive.sh' "$SB/out")"
has "T29c the hint names the row and the command" "seat-merge: row R1 has no tree left: when it is closed, bash scripts/work-archive.sh R1 moves its folder to archive/ (a dry run first)" "$OUT"
eq "T29c it is never run: the row folder is where it was, whole" "v" "$(cat "$SB/x/rows/R1/verdict.md" 2>/dev/null)"; eq "T29c and no archive folder was made" no "$([ -e "$SB/x/archive" ] && echo yes || echo no)"
# T29c "never run": a copy of the scripts folder where work-archive.sh is a tracer that records any call (any arguments). The hint prints (the file is
# beside the copy of seat-merge.sh) and the tracer must stay untouched: a seat-merge that calls the command leaves its mark.
keyon_sandbox; mkdir -p "$SB/x/trees/rows/R1" "$SB/x/rows/R1"; echo v > "$SB/x/rows/R1/verdict.md"; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s1" -b feat origin/feat
cp -r "$ROOT/scripts" "$SB/kc"; printf '#!/usr/bin/env bash\necho "called $*" >> "%s/archive-called"\n' "$SB" > "$SB/kc/work-archive.sh"; SM_SAVE=$SM; SM="$SB/kc/seat-merge.sh"
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; SM=$SM_SAVE
has "T29c tracer: the hint printed (the copy of the command sits beside seat-merge.sh)" "bash scripts/work-archive.sh R1" "$OUT"
eq "T29c tracer: seat-merge never called work-archive.sh (no mark)" no "$([ -e "$SB/archive-called" ] && echo yes || echo no)"
keyon_sandbox; mkdir -p "$SB/x/trees/rows/R1" "$SB/x/rows/R1"; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s1" -b feat origin/feat; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s2" -b other origin/main
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; eq "T29c another tree of the row still stands: no hint" 0 "$(grep -c 'work-archive.sh' "$SB/out")"
keyon_sandbox; mkdir -p "$SB/x/trees/rows/R1"; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s1" -b feat origin/feat
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; eq "T29c no row folder of its own: no hint" 0 "$(grep -c 'work-archive.sh' "$SB/out")"
sandbox; branch feat src/b.txt new; G -C "$SB/merge" fetch -q; mkdir -p "$SB/x/trees/rows/R1" "$SB/x/rows/R1"; G -C "$SB/merge" worktree add -q "$SB/x/trees/rows/R1/s1" -b feat origin/feat
sm SEAT_MERGE_IDLE_MINUTES=0 -- feat "$BSHA" "m"; eq "T29c key off: no hint" 0 "$(grep -c 'work-archive.sh' "$SB/out")"

# 30. a conflict ONLY on generated paths (the `generated:` list, read before the merge) is resolved: main's copy, then the generator
# rebuilds it in its own commit; the checks run on that tree. Anything else conflicting, a generator that fails or writes an unlisted
# path, or a generated path one side deleted, is refused as before.
gen_seed() {  # gen.sh concatenates src/*.txt into gen/out.txt; seed it, then main and the branch each add a source and regenerate
  sandbox
  printf '#!/usr/bin/env bash\ncat src/*.txt > gen/out.txt\n%s\n' "${1:-}" > "$SB/builder/gen.sh"; mkdir -p "$SB/builder/gen"
  (cd "$SB/builder" && bash gen.sh); G -C "$SB/builder" add -A; G -C "$SB/builder" commit -qm "gen seed"; G -C "$SB/builder" push -q origin main
  G -C "$SB/builder" checkout -q -B feat origin/main; echo bee > "$SB/builder/src/b.txt"; (cd "$SB/builder" && bash gen.sh)
  G -C "$SB/builder" add -A; G -C "$SB/builder" commit -qm "feat: b"; G -C "$SB/builder" push -q -f origin feat; BSHA=$(git -C "$SB/builder" rev-parse HEAD)
  G -C "$SB/other" pull -q; echo sea > "$SB/other/src/c.txt"; (cd "$SB/other" && bash gen.sh); G -C "$SB/other" add -A; G -C "$SB/other" commit -qm "main: c"; G -C "$SB/other" push -q origin main
  G -C "$SB/merge" pull -q
}
GEN='gen/out.txt | bash gen.sh'
gen_seed; before=$(omain)
sm "SEAT_MERGE_GENERATED=$GEN" 'SEAT_MERGE_CHECKS=fresh | * | test "$(cat gen/out.txt)" = "$(cat src/*.txt)"' -- feat "$BSHA" "merge: feat"
eq "T30 a generated-only conflict merges" 0 "$RC"; has "T30 says what it resolved" "conflict on generated paths only (gen/out.txt)" "$OUT"
eq "T30 the generated file is rebuilt from both sides" "$(printf 'base\nbee\nsea')" "$(git -C "$SB/origin.git" show main:gen/out.txt)"
eq "T30 the top commit is the regenerate commit" "chore: regenerate gen/out.txt after merging origin/feat" "$(git -C "$SB/origin.git" log -1 --format=%s main)"
eq "T30 under it the merge: second parent is the READ sha" "$BSHA" "$(git -C "$SB/origin.git" rev-parse main~1^2)"
eq "T30 the merge's first parent is the old main" "$before" "$(git -C "$SB/origin.git" rev-parse main~1^1)"
eq "T30 the merge message" "merge: feat" "$(git -C "$SB/origin.git" log -1 --format=%s main~1)"
gen_seed; before=$(omain)
sm -- feat "$BSHA" "m"; eq "T31 without a generated: list it is a conflict" 1 "$RC"; has "T31 says conflict" "merge conflict" "$ERR"; eq "T31 main untouched" "$before" "$(omain)"
gen_seed; before=$(omain)
G -C "$SB/builder" checkout -q feat; echo "feature side" > "$SB/builder/src/a.txt"; (cd "$SB/builder" && bash gen.sh); G -C "$SB/builder" commit -qam "feat: a"; G -C "$SB/builder" push -q origin feat; BSHA=$(git -C "$SB/builder" rev-parse HEAD)
G -C "$SB/other" pull -q; echo "main side" > "$SB/other/src/a.txt"; (cd "$SB/other" && bash gen.sh); G -C "$SB/other" commit -qam "main: a"; G -C "$SB/other" push -q origin main; before=$(omain)
sm "SEAT_MERGE_GENERATED=$GEN" -- feat "$BSHA" "m"; eq "T32 a mixed conflict is refused" 1 "$RC"; has "T32 names the path that is not generated" "not generated: src/a.txt" "$ERR"
eq "T32 main untouched" "$before" "$(omain)"; eq "T32 the merge was aborted (clean tree)" "" "$(git -C "$SB/merge" status --porcelain)"
gen_seed '[ -z "${STRAY:-}" ] || echo stray > src/stray.txt'; before=$(omain)
sm STRAY=1 "SEAT_MERGE_GENERATED=$GEN" -- feat "$BSHA" "m"; eq "T33 a generator that writes an unlisted path is refused" 1 "$RC"; has "T33 names it" "src/stray.txt" "$ERR"; eq "T33 main untouched" "$before" "$(omain)"
gen_seed
sm "SEAT_MERGE_GENERATED=gen/out.txt | exit 7" -- feat "$BSHA" "m"; eq "T34 a failing generator is refused" 1 "$RC"; has "T34 says the generator failed" "generator failed" "$ERR"
gen_seed
G -C "$SB/other" pull -q; G -C "$SB/other" rm -q gen/out.txt; G -C "$SB/other" commit -qm "main: drop out"; G -C "$SB/other" push -q origin main; G -C "$SB/merge" pull -q; before=$(omain)
sm "SEAT_MERGE_GENERATED=$GEN" -- feat "$BSHA" "m"; eq "T35 a generated path one side deleted is refused" 1 "$RC"; has "T35 says deleted" "gen/out.txt (deleted on one side)" "$ERR"; eq "T35 main untouched" "$before" "$(omain)"

# T36: a push lost to a board-only commit is redone, generated conflict included: the redo takes main's copy and regenerates again
gen_seed; race docs/orchestration/BOARD.md
sm "SEAT_MERGE_GENERATED=$GEN" SEAT_MERGE_CHECKS="race | * | bash $SB/bin/race.sh" -- feat "$BSHA" "merge: feat"
eq "T36 exit 0" 0 "$RC"; has "T36 redone" "merge redone" "$OUT"
eq "T36 the redone merge keeps the READ sha" "$BSHA" "$(git -C "$SB/origin.git" rev-parse main~1^2)"
eq "T36 the generated file is rebuilt" "$(printf 'base\nbee\nsea')" "$(git -C "$SB/origin.git" show main:gen/out.txt)"

echo "seat-merge: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
