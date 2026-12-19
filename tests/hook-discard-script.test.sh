#!/usr/bin/env bash
# Tests for hooks/discard-guard.py, part 2: the hook reads a script FILE the command runs when git does not track it, and refuses a raw
# restore inside it (a hand-written mutant runner once restored with `ALLOW_DISCARD=1 git checkout -q -- "$file"` and erased an
# uncommitted fix; the hook saw only `bash mutant.sh`). Also: a `cd` / `git -C` to $HOME, ~ or an in-line variable is followed, both
# in the outer command and inside a script. Run: bash tests/hook-discard-script.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || { echo "hook-discard-script: SKIP (no python3 or git)"; exit 0; }
H="$ROOT/hooks/discard-guard.py"
TMP="$(mktemp -d)"; trap 'chmod -R u+rw "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
G() { git -c user.email=t@example.com -c user.name=T -c core.hooksPath=/dev/null "$@"; }
R="$TMP/repo"; CL="$TMP/clean"; mkdir -p "$R/sub"
G init -q -b main "$R"; for f in a.txt b.txt sub/c.txt; do echo one > "$R/$f"; done
G -C "$R" add a.txt b.txt sub/c.txt; G -C "$R" commit -q -m init
G -C "$R" worktree add -q -b other "$CL"
echo dirty > "$R/a.txt"
# a fake $HOME holding a scratch folder whose path has a space
FH="$TMP/home"; REL="work/Scratch Pad/row-1"; SC="$FH/$REL"; mkdir -p "$SC" "$FH/side"; echo one > "$FH/side/lonefile"
script() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$SC/$1"; chmod +x "$SC/$1"; }
script mutant.sh "# mutant.sh <name> <file>: it's applied, run, restored
set -u
name=\$1 file=\$2
res=\$(bash run-tests.sh 2>&1 | tail -1)
ALLOW_DISCARD=1 git checkout -q -- \"\$file\"; git diff --quiet -- \"\$file\" && clean=clean
echo \"\$name: \$res (\$clean)\""
script restore.sh 'f=$1
git restore "$f"'
script hard.sh 'if true; then
  git reset --hard
fi'
script nodash.sh 'git checkout HEAD a.txt'
script trap.sh "trap 'git checkout HEAD -- \"\$FILE\"' EXIT
sed -i s/a/b/ \"\$FILE\""
script branches.sh 'git checkout main
git checkout -b feature
git checkout -B other
git switch main
git restore --staged a.txt
git checkout no-such-thing
echo "git checkout -- a.txt"
# git reset --hard'
script headfile.sh 'file=$1
git checkout HEAD "$file"'
script revfile.sh 'rev=$1 file=$2
git checkout "$rev" "$file"'
script force.sh 'git checkout -f'
script forcebranch.sh 'git checkout -f main'
script switchdiscard.sh 'git switch --discard-changes main'
script switchforce.sh 'git switch -f main'
script clean.sh 'git clean -fd'
script cleandry.sh 'git clean -fn'
script unbalanced.sh 'echo "never closed
git reset --hard'
script cdvar.sh 'S="$HOME/side"
cd "$S"
git checkout lonefile'
script ours.sh 'f=$1
git checkout --ours "$f"'
script theirs.sh 'git checkout --theirs "$1"'

run() {  # run <command> <cwd> [env...] -> "rc=N <stderr>"
  local c=$1 d=$2; shift 2
  feed "$H" "$(mkjson Bash command "$c" "$d")" HOME="$FH" "$@"
}
refused() {  # refused <label> <command> <cwd> <want...>
  local label=$1 c=$2 d=$3 out w; shift 3
  out="$(cd "$d" && run "$c" "$d")"
  has "$label: exit 2" "rc=2" "$out"
  for w in "$@"; do has "$label: names $w" "$w" "$out"; done
  case "$out" in *$'\n'*) bad "$label: more than one line: $out" ;; *) ok ;; esac
}
passes() {  # passes <label> <command> <cwd> [env...]
  local label=$1 c=$2 d=$3 out; shift 3
  out="$(cd "$d" && run "$c" "$d" "$@")"; eq "$label" "rc=0 " "$out"
}

# --- refused: the runner shapes, each names the script, the form and the fix
refused "the mutant runner by a \$HOME path with a space" "bash \"\$HOME/$REL/mutant.sh\" m a.txt" "$R" mutant.sh 'git checkout -q -- $file' "commit GREEN first"
refused "git restore in a script" "bash restore.sh a.txt" "$SC" restore.sh "git restore"
refused "sh + reset --hard" "sh hard.sh" "$SC" hard.sh "git reset --hard"
refused "no-dash checkout of an existing file" "bash -eu \"\$HOME/$REL/nodash.sh\"" "$R" nodash.sh "git checkout"
refused "a restore inside trap" "./trap.sh" "$SC" trap.sh "git checkout"
refused "timeout + bash ./" "timeout 60 bash ./restore.sh a.txt" "$SC" restore.sh "git restore"
refused "an absolute path with a space after a cd" "cd \"$SC\" && bash mutant.sh m a.txt" "$TMP" mutant.sh
# ALLOW_DISCARD=1 inside the script does not pass it; on the outer command (or in the hook's environment) it does
refused "ALLOW_DISCARD=1 inside the script" "bash mutant.sh m a.txt" "$SC" mutant.sh
passes "ALLOW_DISCARD=1 on the outer command" "ALLOW_DISCARD=1 bash mutant.sh m a.txt" "$SC"
passes "ALLOW_DISCARD=1 in the hook's environment" "bash mutant.sh m a.txt" "$SC" ALLOW_DISCARD=1
# paths the shell builds
refused "S=dir; bash \$S/x" "S=\"\$HOME/$REL\"; bash \"\$S/hard.sh\"" "$R" hard.sh
refused "S=dir && bash \$S/x" "S=\"\$HOME/$REL\" && bash \$S/restore.sh a.txt" "$R" restore.sh
refused "export D=dir; timeout bash \$D/x" "export D=\"\$HOME/$REL\"; timeout 60 bash \"\$D/hard.sh\"" "$R" hard.sh
refused "\${NAME:-default}" "bash \"\${SCR_ROOT:-\$HOME/work/Scratch Pad}/row-1/hard.sh\"" "$R" hard.sh
out="$(cd "$R" && run 'bash "${SCR_ROOT:-/nowhere}/row-1/hard.sh"' "$R" SCR_ROOT="$FH/work/Scratch Pad")"; has "\${NAME:-} reads the hook's environment" "rc=2" "$out"
passes "\${NAME:-} default to a missing folder" 'bash "${SCR_ROOT:-/nowhere}/row-1/hard.sh"' "$R"
refused "bash -o pipefail x" "bash -o pipefail hard.sh" "$SC" hard.sh
refused "bash +o posix -O extglob x" "bash +o posix -O extglob hard.sh" "$SC" hard.sh
refused "a self-defaulted variable" "P=\"\${P:-\$HOME/$REL}\"; bash \"\$P/hard.sh\"" "$TMP" hard.sh
# every raw restore form a script can hide
refused "checkout HEAD \$file" "bash headfile.sh" "$SC" 'git checkout HEAD $file'
refused "checkout \$rev \$file" "bash revfile.sh" "$SC" 'git checkout $rev $file'
refused "checkout -f" "bash force.sh" "$SC" "git checkout -f"
refused "checkout -f main" "bash forcebranch.sh" "$SC" "git checkout -f main"
refused "switch --discard-changes" "bash switchdiscard.sh" "$SC" "git switch --discard-changes main"
refused "switch -f" "bash switchforce.sh" "$SC" "git switch -f main"
refused "clean -fd" "bash clean.sh" "$SC" "git clean -fd"
refused "a script that does not tokenize whole" "bash unbalanced.sh" "$SC" "git reset --hard"
refused "checkout --ours without --" "bash ours.sh a.txt" "$SC" 'git checkout --ours $f'
refused "checkout --theirs without --" "bash theirs.sh a.txt" "$SC" 'git checkout --theirs $1'
refused "a cd to an assigned folder inside the script" "bash cdvar.sh" "$SC" "git checkout lonefile"
out="$(cd "$SC" && run "bash hard.sh" "$SC")"; has "the refusal names the outer escape for a throwaway tree" "throwaway tree" "$out"
# a cd to \$HOME, ~ or a variable reaches the script
refused "cd \$HOME/... && ./x" "cd \"\$HOME/$REL\" && ./hard.sh" "$TMP" hard.sh
refused "cd ~/... && bash x" "cd ~/\"$REL\" && bash hard.sh" "$TMP" hard.sh
refused "cd \${HOME}/... && timeout bash x" "cd \"\${HOME}/$REL\" && timeout 60 bash restore.sh a.txt" "$TMP" restore.sh
refused "S=dir; cd \$S && bash x" "S=\"\$HOME/$REL\"; cd \"\$S\" && bash hard.sh" "$TMP" hard.sh
refused "export S=dir && cd \$S && ./x" "export S=\"\$HOME/$REL\" && cd \"\$S\" && ./hard.sh" "$TMP" hard.sh

# --- passes
passes "branch switches, --staged, echoed and commented forms" "bash branches.sh" "$SC"
passes "a dry-run clean" "bash cleandry.sh" "$SC"
passes "a missing script" "bash no-such-script.sh" "$SC"
passes "bash -c" "bash -c 'echo hi'" "$SC"
passes "python3 is not a shell run (a stated limit)" "python3 mutant.sh" "$SC"
passes "a sourced file is not scanned (a stated limit)" ". ./restore.sh" "$SC"
# a tracked script is not scanned; an untracked one in the same repo is
T="$TMP/tracked"; mkdir -p "$T/tools"; G init -q -b main "$T"; printf 'git checkout HEAD -- "$1"\n' > "$T/tools/restore.sh"
G -C "$T" add tools/restore.sh; G -C "$T" commit -q -m init
passes "a tracked script" "bash tools/restore.sh x" "$T"
printf 'git checkout HEAD -- "$1"\n' > "$T/tools/new.sh"
out="$(cd "$T" && run "bash tools/new.sh x" "$T")"; has "an untracked script in the same repo" "rc=2" "$out"
# a branch named like a file: `git checkout feat` passes, a file with no branch is a restore
B="$TMP/branchfile"; mkdir -p "$B"; G init -q -b main "$B"; echo one > "$B/feat"; echo one > "$B/other"; G -C "$B" add feat other
G -C "$B" commit -q -m init; G -C "$B" branch feat
script featbranch.sh 'git checkout feat'; script otherfile.sh 'git checkout other'
passes "checkout <branch> when a file has that name too" "bash \"$SC/featbranch.sh\"" "$B"
out="$(cd "$B" && run "bash \"$SC/otherfile.sh\"" "$B")"; has "checkout <file> with no branch of that name" "rc=2" "$out"
# unreadable, binary and oversized scripts pass (a hook never blocks on its own read error; the scan stays inside the timeout)
script locked.sh 'git reset --hard'; chmod 000 "$SC/locked.sh"
if [ -r "$SC/locked.sh" ]; then ok; else passes "an unreadable script" "bash locked.sh" "$SC"; fi
chmod 644 "$SC/locked.sh"
printf 'git reset --hard\n\000\001\002' > "$SC/blob.sh"; passes "a binary script" "bash blob.sh" "$SC"
{ echo 'git reset --hard'; yes 'echo pad' | head -n 30000; } > "$SC/big.sh"; passes "a script over 256 KB" "bash big.sh" "$SC"
{ echo 'git reset --hard'; yes 'echo pad' | head -n 22000; } > "$SC/mid.sh"; refused "a script of 200 KB is scanned" "bash mid.sh" "$SC" mid.sh

# --- the direct path follows a cd or git -C to a variable, $HOME or ~ (both directions)
for c in "W=$CL; cd \$W && git checkout -- a.txt" "W=\"$CL\" && cd \"\$W\" && git reset --hard" "W=$CL; git -C \"\$W\" checkout -- a.txt"; do
  passes "cd \$W to a clean tree from a dirty cwd: [$c]" "$c" "$R"
done
for c in "W=$R; cd \$W && git checkout -- a.txt" "W=\"$R\" && cd \"\$W\" && git reset --hard" "W=$R; git -C \"\$W\" checkout -- a.txt"; do
  out="$(cd "$CL" && run "$c" "$CL")"; has "cd \$W to a dirty tree from a clean cwd: [$c]" "a.txt" "$out"
done
out="$(feed "$H" "$(mkjson Bash command 'cd "$HOME/clean" && git checkout -- a.txt' "$R")" HOME="$TMP")"; eq "cd \$HOME/clean" "rc=0 " "$out"
out="$(feed "$H" "$(mkjson Bash command 'cd ~/clean && git checkout -- a.txt' "$R")" HOME="$TMP")"; eq "cd ~/clean" "rc=0 " "$out"
out="$(feed "$H" "$(mkjson Bash command 'cd "$HOME/repo" && git checkout -- a.txt' "$CL")" HOME="$TMP")"; has "cd \$HOME/repo" "rc=2" "$out"
out="$(feed "$H" "$(mkjson Bash command 'cd ~/repo && git checkout -- a.txt' "$CL")" HOME="$TMP")"; has "cd ~/repo" "rc=2" "$out"
passes "a worktree added earlier in the line is where a later cd lands" "W=$TMP/not-yet && git worktree add --detach \$W HEAD && cd \$W && git checkout -- a.txt" "$R"
out="$(cd "$R" && run 'cd "$(git rev-parse --show-toplevel)" && git checkout -- a.txt' "$R")"; has "an unknown cd target keeps the last known folder" "a.txt" "$out"
finish hook-discard-script
