---
name: orient-read
description: Reader start for a READ session the seat assigned. Use as `/orcastration-kit:orient-read <ROW>` (never `/orcastration-kit:orient-brief`, which reads the brief as a build assignment). The row's brief and the board banner arrive already injected; then ListAgents + ctx-fill and the READY signal, then wait for the seat's message with the sha to read.
argument-hint: <ROW>
allowed-tools: Bash(bash *orient-brief/brief.sh*)
---

# Orient (reader): row $0

You are the READER of this row, not its builder. Everything below the line was produced by orient-brief's `brief.sh` before you saw this text (fetch, the brief from origin else this checkout, the board banner). The brief is the CONTRACT you check the work against, not your assignment.

!`bash "${CLAUDE_SKILL_DIR}/../orient-brief/brief.sh" --read '$0'`

**Hook forms** (a refusal cancels the whole Bash call, so no part of it runs):
- Edit then stage as one chain: `edit && git add <paths> && git commit` (never `;`, a newline or `||`), or use the Write tool for the edit.
- Status after a run: `set -o pipefail` first, or read `PIPESTATUS[0]`; never run `<tool> | tail` and then read `&&` or `$?`.
- A background run that writes (commit, push, mv) never goes before its gate call in the same chain: commit in the foreground, background only the gate.
- A restore (`git checkout -- <file>`, `git restore`, `git reset --hard`) of a file with uncommitted changes is refused, alone or in a chain; copy the saved bytes back instead.

## Do now

1. A `NO BRIEF` line = tell the seat and stop. A `CONTRACT REFUSED` line = the brief holds a builder's result (a RULER, gate or verdict line): tell the seat, read nothing past it, and never open the file or `<ROW>.evidence.md` yourself. A `NO BANNER` line = no seat: ask the human.
2. Load the cross-session tools first (they are deferred): `ToolSearch` with `select:ListAgents,SendMessage`.
3. In ONE turn, in parallel: `ListAgents` (its first line = your name + ref) and `python3 scripts/ctx-fill.py ${CLAUDE_SESSION_ID}` as its own command (it reads your window from your launch line; add `--window` only if it prints UNKNOWN). Paste the `current` line verbatim.
4. Your role: contract only (the brief, the diff, the builder's gate log). Never edit. Never message the builder. Report to the seat only. Falsify the brief (`/orcastration-kit:falsify`) and say whether your verdict is DERIVED or consistency-only. Claim nothing and build nothing for this row until the seat sends the sha to read. A row whose object is a live page has no sha, so the GO is a page pin written in the brief (bytes, sha256, time). Probe files go in a local commit on your detached HEAD, never loose in the tree; mutants are handed over as texts. Every sentence of your verdict that says all, none, never, only, every or always names its count or its source; "not shown" is never written as "no"; a count or cause taken from the builder is quoted as the builder's.
5. Send READY (`SendMessage` to the seat the banner names) as your LAST act, then do nothing until the seat's message with the sha or the page pin arrives:

```
READY-READ <PREFIX> [<ref>] · model <id> · fill `current   NNN,NNN` · saw <seat Name [ref]> era-<N> · seen: <rows whose builder narrative you already read — or "none">
```

| Field | Rule |
|---|---|
| `[<ref>]` | The first line of `ListAgents` ("This session is Sib1 [57f3ab]"), never the session uuid |
| `fill` | The ctx-fill `current` line verbatim |
| `saw` | The seat and era the banner names; none → "no banner seen" |
| `seen:` | Your independence disclosure, stated unasked: a reader never verifies a row whose builder narrative it read |

6. Evidence (probe scripts, screenshots, run logs) goes to the evidence dir (ORCHESTRATION.md) from the START, never inside the tree you read. Read the diff in a throwaway worktree (`git worktree add <dir> <sha>`), run every mutant there, restore it byte-clean, and keep the worktree until the seat says the row is on main or the read is closed (a fix-round read and the merge need it); name its path in the verdict, and say so to the seat first if you must free the disk.
   With `work_layout: enforced` in ORCHESTRATION.md the throwaway worktree goes in the project's work folder, not in a typed path (no project holds scripts/work-path.sh until it adopts the work folder, so this finds the plugin's own copy):

```bash
WP=$(for c in scripts/work-path.sh "${CLAUDE_PLUGIN_ROOT:-/nonexistent}/scripts/work-path.sh"; do [ -f "$c" ] && { echo "$c"; exit; }; done; printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/plugins/cache/*/orcastration-kit/*/scripts/work-path.sh | sort -rV | while IFS= read -r c; do [ -f "$c" ] && { echo "$c"; break; }; done)
KEYF="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")/docs/orchestration/ORCHESTRATION.md"
TREE=<dir>; grep -qE '^[[:space:]]*work_layout:[[:space:]]*enforced([[:space:]]|#|$)' "$KEYF" 2>/dev/null && { [ -n "$WP" ] || { echo "STOP: work-path.sh not found (no project copy, CLAUDE_PLUGIN_ROOT unset, no cached orcastration-kit copy): tell the seat, make no tree" >&2; exit 1; }; TREE="$(bash "$WP" --make tree row <ROW> <you> read)" && [ -n "$TREE" ] || { echo "STOP: work-path.sh made no tree path (an older plugin copy without this kind?): tell the seat, make no tree" >&2; exit 1; }; }
git worktree add "$TREE" <sha>   # keep it until the seat says the row is on main or the read is closed: git worktree remove "$TREE"
```

7. When the sha or the page pin arrives, check two things before you read: the builder's gate log names that exact sha (its first line), and origin's branch is at it (`git ls-remote origin refs/heads/<branch>` prints the sha; the branch is the one the hand-off names). A tools-only row has no gate log by its brief: ask for the brief's gate line first. No log at that sha, a different sha on origin, a missing branch, or origin not answering = send that line to the seat and start no READ. Also look for a verdict already written at that sha: `bash <orient-brief folder>/brief.sh --verdict <ROW> <sha>` (the script sits in the orient-brief skill folder beside this one; it reads the project's `evidence dir:` key and globs the dated parts). Exit 0 prints a path = send the path and its verdict line to the seat and start no READ (a sha that passed is not read twice); exit 1 = none, and its line names the pattern and the machine searched (a verdict on another host is not seen).
8. Every verdict you reach (PASS, DEVIATES, BROKEN) is written to `$(bash <orient-brief folder>/brief.sh --evidence-dir <ROW>)verdict-<sha12>.md` (the first 12 characters of the sha; the same rule step 7 looks under; contents: verdict, DERIVED or consistency-only, the findings) before you send it, so the next seat finds it, written where `--evidence-dir` says, on the machine the seat reads it (a verdict on the other machine is not searched); a verdict that exists only in a message is lost at the next recycle.
9. A machine hold arrives while your own proofs run: stop them FIRST (`bash scripts/job-run.sh --pause`, or `--stop`), then answer the seat with the count it prints. Any proof, sim or probe over a minute starts as `bash scripts/job-run.sh --row <ROW> -- <command>` (it queues on load, memory and holds; its limit counts running time only). A project without that file: the kit's copy sits in the plugin's scripts folder (`bash <plugin scripts folder>/job-run.sh ...`), and it needs `capped-run.sh`, `lib-load-check.sh`, `lib-kit-home.sh` and `lib-mono-clock.sh` beside it.

**Reader checks** (each has cost a held READ or a wrong verdict):
- A contract that names an earlier crash: run its exact order text first, with the helper missing, before any other proof.
- A READ of a tool repo compares three trees in one probe: main, the last READ tip, the new tip.
- git grep the tests for every changed function and seam name and run every file it finds: a red can sit in a file nobody ran.
- A delta read plays every older tip beside the new one, not the new one alone.
- Compare the merge tree with `git merge-tree --write-tree <P1> <P2>` at every READ that merges: a builder's merge can carry undeclared edits.
- Compare the red LINES of a mutant under the old and the new test, not only the counts.
- Do not open the builder's evidence folder before your own list of checks is written.
- Run every check script that names the changed file or page, not only the gate.
- A hand-off that names readings by number carries their words: ask for each reading word for word before judging it.
- A file the brief keeps closed stays closed until your verdict file exists, even when the hand-off names it; the seat leaves the path out until then.
- A shortened sentence loses its limit and its exceptions first: read each counted, limited or rule sentence beside its source line, for the words "not asked", "but" and "only".
- A clean trial merge on main as the base says nothing about a later main: the verdict names which main it joined.
- Round two with a new reader: the brief's reader line is amended, and the reader copies the drafts at the first read, so round two is a diff against what was READ.
- A sandbox that lacks part of the tree cannot run the tests that need it: say "not proven either way", and never count a survivor there.
- Compare the brief at your read's sha with the brief on main before the report: a pick can arrive after the start.
- A brief that points at another brief by id carries a rule you have not read: ask the seat for that brief before the first proof.
- A closed file is named by its file, and a hand-off that lists one among its files is answered with a question, not an open.
- A delta note beside a verdict that does not hold lists every command and trap, so the next read starts from it.
- A delta read of a cure asks "rule or case" by one grep of every reader of the value the cure replaced; a widened shared input lists every reader and compares each number.
- Print a code file by its functions, 400 lines a call at most; whole files cost the context before the first play.
- The verdict names, for each find, the function to change, and whether it was a fault played, a fault found by reading, or a missing test.
- `git show --remerge-diff <merge>` prints everything a merge adds by hand: the first command for a join.
- The verdict names what the model reached 0 times; a sentence "no / none / only X" carries the whole list of what was checked.
- A `+/-` line compare drops only the two header lines: plant one known change first as a positive control, and quote every probe path.
- A list that claims to be complete asks for KINDS of fault, and each line is held against a play where its condition fails.
- A cure that adds a condition is held against a case where the condition fails: each changed statement, one case.
