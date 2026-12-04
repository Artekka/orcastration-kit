#!/usr/bin/env bash
# Tests for hooks/git-guard.sh. Run: bash tests/git-guard.test.sh
# Part 1 feeds sample commands through the tokenizer (GIT_GUARD_CHECK_ONLY=1) under every awk
# found (gawk, mawk, nawk, busybox). Part 2 checks the opt-in gating end to end in a temp repo.
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux: a suite run in a pane once renamed real windows (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$ROOT/hooks/git-guard.sh"
pass=0; fail=0

json_cmd() {  # <command text> -> hook input JSON
  local esc
  esc="$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' | awk 'NR>1{printf "\\n"} {printf "%s", $0}')"
  printf '{"session_id":"t","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s","description":"x"}}' "$esc"
}
expect() {  # <expected rule or "allow"> <command>
  local got
  got="$(json_cmd "$2" | GIT_GUARD_CHECK_ONLY=1 PATH="$AWKDIR:$PATH" bash "$HOOK")"
  [ -n "$got" ] || got=allow
  if [ "$got" = "$1" ]; then pass=$((pass+1)); else fail=$((fail+1)); printf 'FAIL [%s] want %s got %s: %s\n' "$AWKNAME" "$1" "$got" "$2"; fi
}

cases() {
  # --- blocked ---
  expect stash       'git stash'
  expect stash       'git stash push -m wip'
  expect stash       'git stash pop'
  expect stash       'git stash -u'
  expect stash       'git stash apply stash@{0}'
  expect stash       'git -C ../other stash'
  expect stash       'cd repo && git stash && git pull'
  expect stash       '(cd repo; git stash)'
  expect stash       'FOO=1 git stash'
  expect stash       'bash -c "git stash"'
  expect stash       'echo hi | git stash'
  expect add-all     'git add -A'
  expect add-all     'git add --all'
  expect add-all     'git add .'
  expect add-all     'git add -- .'
  expect add-all     'git add :/'
  expect add-all     'git add -Av'
  expect add-all     'git add -u'
  expect add-all     'git add . && git commit -m "x"'
  expect add-all     "git status
git add -A"
  expect commit-all  'git commit -a'
  expect commit-all  'git commit --all -m x'
  expect commit-all  'git commit -am "fix things"'
  expect commit-all  'git commit -m "x" -a'
  expect commit-all  'git --no-pager commit -a -m x'
  expect pull-rebase 'git pull --rebase'
  expect pull-rebase 'git pull --rebase origin main'
  expect pull-rebase 'git pull -r'
  expect pull-rebase 'git pull --rebase=merges'
  expect pull-rebase 'git fetch && git pull --rebase'
  expect push-force  'git push -f'
  expect push-force  'git push --force origin main'
  expect push-force  'git push --force-with-lease'
  expect push-force  'git push --force-with-lease=main:abc123 origin main'
  expect push-force  'git push origin +HEAD:main'
  expect push-force  'git push origin +feature'
  expect push-force  'git push -uf origin feature'
  expect push-force  'git push --mirror backup'
  expect push-force  'git -C ../wt push -f origin wt'
  expect push-force  'git fetch && git rebase origin/main && git push --force-with-lease'
  expect push-force  'bash -c "git push -f"'
  expect semicolon-commit 'bash tests/run.sh; git commit -m done'
  expect semicolon-commit 'make test ; git -C ../wt commit -m done'
  expect semicolon-commit 'git add a.md; git commit -m x'
  expect reset-soft-remote 'git reset --soft origin/main'
  expect reset-soft-remote 'git -C ../wt reset --soft upstream/main'
  expect reset-soft-remote 'git reset --soft refs/remotes/origin/main'
  expect allow 'bash tests/run.sh && git commit -m done'
  expect allow 'git commit -m "first; second"'
  expect allow 'echo "run; git commit"'
  expect allow 'git reset --soft HEAD~1'
  expect allow 'git reset --soft $(git merge-base HEAD origin/main)'
  expect allow 'git reset --soft feature/origin-fix'
  expect allow 'git reset --hard origin/main'
  expect allow 'git add a.md
git commit -m x'
  # --- allowed ---
  expect allow 'git stash list'
  expect allow 'git stash show -p stash@{0}'
  expect allow 'git stash --help list'          # first non-option word is list
  expect allow 'git add src/a.ts docs/b.md'
  expect allow 'git add -p src/a.ts'
  expect allow 'git add -u src/'
  expect allow 'git add -- -A'
  expect allow 'git commit -m "use git add -A carefully"'
  expect allow 'git commit -m "-a is bad"'
  expect allow 'git commit -F msg.txt'
  expect allow 'git commit --message -a'
  expect allow 'git pull'
  expect allow 'git pull --no-rebase'
  expect allow 'git pull --rebase=false'
  expect allow 'git pull -Xours'
  expect allow 'git fetch origin && git rebase origin/main'
  expect allow 'git push'
  expect allow 'git push -u origin feature'
  expect allow 'git push origin HEAD:feature-r2'
  expect allow 'git push origin main:main'
  expect allow 'git push -o ci.skip origin main'
  expect allow 'git push --push-option +x origin main'
  expect allow 'git push --delete origin old-branch'
  expect allow 'git push --force-if-includes origin main'
  expect allow 'git commit -m "never git push -f"'
  expect allow 'git log --format=%s -1 && git push origin main'
  expect allow 'echo "never git stash"'
  expect allow "echo 'git add -A'"
  expect allow 'grep -n "git commit -a" README.md'
  expect allow 'ls # git stash'
  expect allow 'git log --oneline -5'
  expect allow 'npm test'
  expect allow 'git commit -m "$(cat <<'"'"'EOF'"'"'
Explain why "git add -A" and git stash are banned.
git commit -a too
EOF
)"'
  expect allow "cat > notes.md <<EOF
git stash
git add -A
EOF
git add notes.md"
  expect stash "cat > notes.md <<EOF
harmless
EOF
git stash"
}

AWKS=""
for a in gawk mawk nawk original-awk busybox; do command -v "$a" >/dev/null 2>&1 && AWKS="$AWKS $a"; done
[ -n "$AWKS" ] || AWKS=" awk"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
for a in $AWKS; do
  AWKNAME="$a"; AWKDIR="$TMP/awk-$a"; mkdir -p "$AWKDIR"
  if [ "$a" = busybox ]; then printf '#!/bin/sh\nexec busybox awk "$@"\n' > "$AWKDIR/awk"
  else printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v "$a")" > "$AWKDIR/awk"; fi
  chmod +x "$AWKDIR/awk"
  cases
done

# --- Part 2: opt-in gating, end to end ---
AWKNAME=e2e; AWKDIR="$TMP"
R="$TMP/repo"; mkdir -p "$R" && git -C "$R" init -q
e2e() {  # <want deny|allow> <label> <cwd>
  local out
  out="$(json_cmd 'git stash' | sed "s#^{#{\"cwd\":\"$3\",#" | CLAUDE_PROJECT_DIR=/nonexistent bash "$HOOK")"
  case "$out" in *'"permissionDecision":"deny"'*) out=deny ;; '') out=allow ;; *) out="bad-output:$out" ;; esac
  if [ "$out" = "$1" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL [e2e] $2: want $1 got $out"; fi
}
e2e allow "no marker, no config" "$R"
mkdir -p "$R/docs/orchestration"; printf 'team:\n  git_guard:        on\n' > "$R/docs/orchestration/ORCHESTRATION.md"
e2e allow "config on but no .kit-hooks marker" "$R"
touch "$R/docs/orchestration/.kit-hooks"
e2e deny  "marker + git_guard: on" "$R"
mkdir -p "$R/sub/dir"; e2e deny "from a subdirectory" "$R/sub/dir"
git -C "$R" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$R" worktree add -q "$TMP/wt" -b wt 2>/dev/null
e2e deny  "from a linked worktree (reads the main checkout's setting)" "$TMP/wt"
sed -i.bak 's/git_guard:.*/git_guard:        off/' "$R/docs/orchestration/ORCHESTRATION.md"
e2e allow "git_guard: off" "$R"
e2e allow "outside any repo" "$TMP"
out="$(printf '{"tool_input":{"command":"git stash"},"cwd":"%s"}' "$R" | bash "$HOOK"; echo "exit=$?")"
[ "$out" = "exit=0" ] && pass=$((pass+1)) || { fail=$((fail+1)); echo "FAIL [e2e] off: want silent exit 0, got: $out"; }
sed -i.bak 's/git_guard:.*/git_guard: on/' "$R/docs/orchestration/ORCHESTRATION.md"
out="$(json_cmd 'git stash' | sed "s#^{#{\"cwd\":\"$R\",#" | bash "$HOOK")"
case "$out" in *'"permissionDecisionReason":"Blocked by orcastration-kit git guard. git stash is blocked'*) pass=$((pass+1)) ;;
  *) fail=$((fail+1)); echo "FAIL [e2e] deny reason text: $out" ;; esac

# --- Part 3: a rebase of a pushed branch, against stand-in repos with a bare "origin" ---
# Why: builders rebased a branch they had already pushed, then pushed it again as <branch>-r2 because the
# force-push is refused, leaving two histories (`cd <worktree> && git rebase origin/main`).
g() { git -c user.email=t@t -c user.name=t -c init.defaultBranch=main "$@"; }
O="$TMP/origin.git"; C="$TMP/clone"
g init -q --bare "$O"
g clone -q "$O" "$C" 2>/dev/null
g -C "$C" commit -q --allow-empty -m init && g -C "$C" push -q origin main 2>/dev/null
g -C "$C" remote set-head origin main >/dev/null 2>&1
g -C "$C" switch -q -c pushed && g -C "$C" commit -q --allow-empty -m p1 && g -C "$C" push -q -u origin pushed 2>/dev/null
g -C "$C" switch -q -c local main && g -C "$C" commit -q --allow-empty -m l1          # never pushed
g -C "$C" switch -q -c merged main && g -C "$C" commit -q --allow-empty -m m1 && g -C "$C" push -q origin merged 2>/dev/null
g -C "$C" switch -q main && g -C "$C" merge -q --ff-only merged && g -C "$C" push -q origin main 2>/dev/null
g -C "$C" worktree add -q "$TMP/wt-pushed" pushed 2>/dev/null
g -C "$C" worktree add -q "$TMP/wt-local" local 2>/dev/null
g -C "$C" worktree add -q "$TMP/wt-merged" merged 2>/dev/null
rb() {  # <want rule|allow> <cwd> <command>
  local got
  got="$(json_cmd "$3" | sed "s#^{#{\"cwd\":\"$2\",#" | GIT_GUARD_CHECK_ONLY=1 bash "$HOOK")"
  [ -n "$got" ] || got=allow
  if [ "$got" = "$1" ]; then pass=$((pass+1)); else fail=$((fail+1)); printf 'FAIL [rebase] want %s got %s: (in %s) %s\n' "$1" "$got" "$2" "$3"; fi
}
rb rebase-pushed "$TMP/wt-pushed" 'git rebase origin/main'
rb rebase-pushed "$TMP/wt-pushed" 'git fetch origin && git rebase -i origin/main'
rb rebase-pushed "$C"             "cd $TMP/wt-pushed && git rebase origin/main"
rb rebase-pushed "$C"             'cd ../wt-pushed && git rebase origin/main'
rb rebase-pushed "$C"             "git -C $TMP/wt-pushed rebase origin/main"
rb rebase-pushed "$TMP"           'git -C wt-pushed rebase --onto origin/main HEAD~1'
rb rebase-pushed "$C"             'git rebase origin/main pushed'
rb rebase-pushed "$C"             "bash -c 'cd ../wt-pushed; git rebase origin/main'"
rb allow "$TMP/wt-local"  'git rebase origin/main'                       # never pushed
rb allow "$C"             'cd ../wt-local && git rebase origin/main'
rb allow "$C"             'git rebase origin/main'                       # on main itself
rb allow "$C"             'git fetch && git rebase origin/main'
rb allow "$TMP/wt-merged" 'git rebase origin/main'                       # pushed, but already on main (count 0)
rb allow "$TMP/wt-pushed" 'git rebase --abort'
rb allow "$TMP/wt-pushed" 'git rebase --continue'
rb allow "$TMP/wt-pushed" 'git -C ../clone rebase origin/main'           # -C points at main
rb allow "$C"             '(cd ../wt-pushed; git status); git rebase origin/main'   # the cd stays in its subshell
rb allow "$C"             'cd "$WT" && git rebase origin/main'           # folder unknown: fail open
rb allow "$C"             'cd ../no-such-folder && git rebase origin/main'
rb allow "$TMP/wt-pushed" 'git commit -m "never git rebase after a push"'
rb allow "$TMP"           'git rebase origin/main'                       # not a repo
# end to end: the refusal text names the branch and the way out
sed -i.bak 's/git_guard:.*/git_guard: on/' "$R/docs/orchestration/ORCHESTRATION.md"
out="$(json_cmd "cd $TMP/wt-pushed && git rebase origin/main" | sed "s#^{#{\"cwd\":\"$R\",#" | bash "$HOOK")"
case "$out" in *'"permissionDecision":"deny"'*'git rebase of pushed is blocked'*'git merge origin/main'*'cherry-pick'*) pass=$((pass+1)) ;;
  *) fail=$((fail+1)); echo "FAIL [e2e] rebase deny reason text: $out" ;; esac

echo "git-guard: awks:$AWKS — $pass passed, $fail failed"
[ "$fail" -eq 0 ]
