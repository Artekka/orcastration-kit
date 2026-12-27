# <ROW> — <one-line title>

> Copy to `docs/orchestration/briefs/<ROW>.md`, fill every section, commit + push BEFORE the assign
> message. The builder runs `/orcastration-kit:orient-brief <ROW>`, which injects ONLY this file + the
> board banner. Contract only: no reasoning, no history of how you got here, and NO results: a RULER, gate or
> verdict line makes a reader's start refuse the file. The builder's gate lines, counts and notes go in
> `<ROW>.evidence.md` (the evidence dir, or beside this file), which no start ever prints. A banner line never names a builder's result for a row whose READ is not back.

| field | value |
|---|---|
| row | `<ROW>` (the seat's prefix) · severity · tracker/issue id or `—` |
| seat | `<Name> [<ref>]` (era-<N>): the READY goes here, and the builder's READY names it |
| model / effort | `opus[1m]` · `sonnet[1m]` · `haiku` (orchestrate skill, "Model per lane") · `--effort <level>` or default |
| base branch | `origin/main` or `origin/<train-branch>` @ `<sha>` (the sha is the base; the ref is only its name) |
| branch / worktree | `<prefix>/<row-lowercase>` in its own worktree (with `work_layout: enforced`: `bash scripts/work-path.sh tree row <row> <session>`, under `.work/trees/rows/`) |
| builds on | earlier rows this one depends on, each with where to read it (`docs/orchestration/briefs/<ROW>.md`, merge `<sha>`), or `none`. The builder's start carries no board history: a row not named here is never seen |

## Goal

One paragraph: what is wrong or missing, for whom, and what "done" looks like. State the ruling it
rests on (the human or the seat, with the date). A brief that retells a question card quotes the card's literal words with its id, never a paraphrase.

A find keeps its qualifier through every hand-over (made case or shipped case, check or product, who can meet it).
A list line without a qualifier says "reach not known".
A measure of a new thing plays today's shipped state as an arm of its own and names its command ("the arm as shipped today").
A brief with two parts for two models has the launch line name the part.
A brief that names a place names only commands that run there.
An option on a decision card holds ONE case: "if X, then this, else that" is two options.
A table row with two examples is two claims; an example the drafter did not look up is marked "not checked".
A rule that says "true until he picks" gives the shipped value of its switch (OFF) in the table of open questions.
Each acceptance point is held against the fence before the brief goes out; one the fence forbids is a contradiction to fix.
A brief that asks a reader to judge a thing and closes the file that holds it quotes the thing.
A line "rebuild it from file X" names the file AND the lines, and is tried once.
A gate brief names the merge base, never the remote ref: the remote moved.
A fix round names the class of the find and asks for every member of it before the first cure.
A superlative in a contract ("the strongest", "every") names the search that finds it.
A brief that asks for a test the code cannot run gives the smallest input the code accepts, and says so.

## Acceptance (numbered, each checkable)

1. …
2. …
3. A `/orcastration-kit:falsify` record (at least one mutant per new guard) in the commit body.

## Fence

Files the row may touch (globs ok). Everything else is out of fence: stop and message the seat.

## Seam map (file:line, as measured at the base sha — verify upward)

- `path/to/file:123` — what lives there and why it matters
- …

Every fact stated here names the grep or command that showed it; a count carries its source.
A value the brief says something has today is looked up first, and the brief names where.
A brief that names a memory by its slug says which machine holds it.

## Data and size

- Raw data: who may read which (a closed builder folder also closes the raw data; say so, or name who may open it).
- Open question cards: which ones read this row's data ("needs no answer" is wrong for a row that records data).
- Size: size the row again after the first count.
- Population: the set THIS row touches, not the set the fault lives in; say the count and how it was counted.

## Gate

The class and command from `ORCHESTRATION.md` → Gate, run from INSIDE the worktree. Expected delta:
`<stage> +N tests`. Name any extra suites the change needs.
A proof, sim or probe that runs longer than a minute is not a gate: start it as `bash scripts/job-run.sh --row <ROW> -- <command>` (job slots, load, memory and hold checks, a running-time limit).
Waits on: <a train | a slot | nothing>   (every "run the gate" line says what it waits on: a train landing, a gate slot, or nothing)

## Report protocol

- To the seat (SendMessage), never to a verifier or to the builder of another row.
- At RED (the failing guard, with numbers) and at GREEN-FINAL (sha · per-stage counts · falsify
  record · fill from `python3 scripts/ctx-fill.py <uuid> --window <1m|200k>`, window from YOUR env block).
- Every sentence that says all, none, never, only, every or always names its count or its source; "not shown" (with the error, window and sample size) is never written as "no"; a count or cause taken from the builder is quoted as the builder's.
- Questions and permission prompts → stop and message the seat. No deploy, no merge to main.
- A READ writes its verdict to `$(bash <orient-brief folder>/brief.sh --evidence-dir <ROW>)verdict-<sha12>.md` (first 12 characters of the sha), the one path the seat's `brief.sh --verdict <ROW> <sha>` looks under, on the machine the seat reads it. Other evidence files (mutant logs, probes) go in the same folder.
- The READ message for a kit row names `bash <plugin scripts folder>/read-handoff.sh <branch> <sha> <ROW>` (add `--brief <file>` when the row's brief lives in another repo); run that, not the project's receipt script (it knows no kit sha and exits 66).
- To read a tip in a fresh clone, make a branch at it (`git switch -c read-<row> <sha>`) or add a work tree (`git worktree add <dir> <sha>`); a detached checkout in a clone's first work tree can be refused by a project hook.
- A kit row builds in a fresh worktree off the kit origin branch; the local kit clone may be far behind its origin, so never build in it.
- A handover or board line about a card copies its id, not its title.
- Rebase FIRST, then run the precheck once: a receipt on the old tip is void.
- Squash your own commits before a rebase that will conflict, and take a new branch name so the READ-PASS tip stays.
- One sentence a line: read each changed line aloud for a full stop in the middle.
- A repro script starts with `set -euo pipefail` and quotes every scratch path; fixtures come from the test helper.
- Measure a test file alone, then write its timeout from the measurement.
- A STEP 0 with a reproduction per part drops a part that does not reproduce before any code.
- A guard row writes the table of every spelling git accepts for the refused form BEFORE the first build; a ruling that flips a pass to a refuse greps the existing pin lists for the old form in the same commit.
- A hand-off lists its files from `git show --stat <tip>`, never from memory.
- Before the first edit of a PAUSED row, run `git branch -r --contains <tip>`: another row may have taken the work.
- A cloud launch needs a contract file on the branch; the brief names every file the launcher asks for.
- Scratch and evidence (probes, logs, mutant outputs) → the evidence dir (ORCHESTRATION.md), never `/tmp`; with `work_layout: enforced` the evidence dir is `.work/rows/<row>/`.
