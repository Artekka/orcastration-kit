# Rule checks: a rule needs its check

A rule that nothing enforces is a wish. From 0.26.0 the kit refuses to let a project write one without saying what will hold it.
It is on by default in every project that carries the kit marker (`docs/orchestration/.kit-hooks`, written by `kit-init`).

## What the hook refuses

`hooks/rule-needs-check-guard.py` (PreToolUse on Write, Edit and MultiEdit). A write is refused when it ADDS an order to a rule
source and carries no check. An order is a line with `must`, `never`, `always`, `only`, `do not`, `don't`, or `no <noun> without`.
The rule sources (default):

| Source id | Files | Judged |
|---|---|---|
| `project-rules` | `CLAUDE.md` | every added order line |
| `rule-docs` | `docs/rules/*.md` (not dated archives) | every added order line |
| `skills` | `.claude/skills/*/SKILL.md` | every added order line |
| `handover` | `handover*`, `HANDOVER*`, `take-*` (`.md`, `.txt`) in the repo | a line that starts `RULE:`, `RULES:`, `RULES THAT WIN` or `SEAT RULING` |
| `take` | the same names under `$KIT_SCRATCH` (default `~/.orcastration-kit/scratch`) | the same lines |
| `memory` | `feedback_*.md` in the project's memory folder, and any memory file there whose frontmatter says `type: feedback`. The folders are Claude Code's own (`<config dir>/projects/<project path>/memory`), the one the `autoMemoryDirectory` setting names (project or local settings, or the user settings; `~` works), `$MEMORY_DIR` and the config's `memoryDir` | every added order line |

Not judged: headings, fenced code, a leading frontmatter block, a line that was already in the file, and a reword of an order that
changes only case, punctuation or spacing. The owner's own words in quotes after their name (`ownerNames` in the config) are not
an order of ours. A write by `Bash` (`cat >>`, `sed -i`) is not seen. Only the `CLAUDE.md` at the project root is judged: a `CLAUDE.md`
below the root (`packages/x/CLAUDE.md`) is not, unless the config adds it as a source. The hook fails open on any crash.

## The two ways to pass

Add one tag to the same write:

- `enforced by: scripts/check-foo.sh` : a file that exists, under `scripts/`, `tests/`, `test/`, `hooks/`, `.claude/hooks/`,
  `.github/workflows/` or `tools/` (the config's `enforcedByRoots`). Several paths separated by commas must all exist.
- `enforcement row: ABC-12` : a row id that is on the board (`docs/orchestration/AGENT_BOARD.md`) or has a brief
  (`docs/orchestration/briefs/<id>.md`). A project with no board accepts any id of the right shape: `ABC-12` or `#34`.

The tag goes in the written text (a tag inside a code fence does not count). One tag covers every order of the same write.

## The census

`python3 scripts/rule_census.py check` is the gate command. It splits the in-repo rule sources into rules and compares them with
`docs/orchestration/RULE_CHECKS.tsv`:

- The first run, with no census file, WRITES the first census (every rule `text`, kind `todo`) and a waiting list
  (`docs/orchestration/rule-unrowed-baseline.txt`) holding all of them, prints the count and exits 0. It never blocks.
- Later runs exit 1 on: a rule with no row; a row whose anchor matches no rule or two; a `cover_by` file that does not exist; a
  `part` or `text` rule (not a `drop`) with no `enforce_row` that is not on the waiting list; a waiting-list id that has its row now
  or is gone (the list may only shrink).
- `python3 scripts/rule_census.py add --row ABC-12` adds a `text` row, naming ABC-12, for every rule that has none.
- `python3 scripts/rule_census.py count` prints one line (rules not fully enforced, how many wait for a row). `orient` and the seat's
  take step print it at every start.

Put `python3 scripts/rule_census.py check` on the gate or on a `check:` line of the `seat_merge:` block. Memory files live outside
the repo, so the census does not list them; the hook sees them by path.

## Turn it off, or one source off

- All of it: `rule_checks: off` in the `team:` block of `docs/orchestration/ORCHESTRATION.md`.
- One source: `{"sourcesOff": ["memory"]}` in `docs/orchestration/rule-checks.config.json`.

## Add a rule source, change a word

`docs/orchestration/rule-checks.config.json` is the ONE config (override file: `$RULE_CHECKS_CONFIG`). Every key is optional; a key
it leaves out keeps its default, and a broken file means all defaults. A source is
`{"id": "policy", "type": "markdown", "include": ["docs/POLICY.md"]}` (types: `markdown`, `memory`, `linePrefix` with `prefixes`,
`paragraphPrefix`, `lineMarker`; `root` puts the source outside the repo, such as `"$KIT_SCRATCH"`; `exclude` takes globs). Other keys:
`orderRegex`, `ownerNames`, `enforcedByLabels`, `enforcedByRoots`, `rowLabels`, `rowIdPattern`, `rowSearch` (`files`, `briefDirs`),
`memoryDir` (a path or a list; `$MEMORY_DIR` also works), `census` (`files`, `unrowedBaseline`, `ownGuard`), `refusal`.
