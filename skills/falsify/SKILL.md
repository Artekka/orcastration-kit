---
name: falsify
description: Prove a guard or test CAN fail, by mutation — commit GREEN first, apply a diff-verified mutant, write the prediction BEFORE the run, observe the predicted red unfiltered, restore byte-clean, re-green. Use whenever a new guard/test lands ("prove it red", "falsify the guard", "mutation-test this"), when a verifier asks for red proofs, or before calling any check load-bearing. A check that cannot fail is not a check.
---

# falsify

One pass per mutant. Test command = the project's gate from `docs/orchestration/ORCHESTRATION.md` (or the narrowest command that runs the guard). Mutants are transient: never committed, never left applied.

## Steps

```bash
# 0. COMMIT GREEN FIRST — refuse, don't just look. A restore to HEAD deletes uncommitted work.
git diff HEAD --quiet || { echo 'UNCOMMITTED — commit GREEN first'; exit 1; }
# RED PROOF of a fix already written: in a THROWAWAY worktree at the commit that has the tests and not the fix. Never a commit +
# soft reset, a stash, or a hand-reverted fix in your own tree. Remove the throwaway tree after.
# Where the tree goes: with `work_layout: enforced` in docs/orchestration/ORCHESTRATION.md the project's work folder (the helper prints the path;
# no project holds scripts/work-path.sh until it adopts the work folder, so the line finds the plugin's own copy); otherwise <evidence dir>/red-tree.
WP=$(for c in scripts/work-path.sh "${CLAUDE_PLUGIN_ROOT:-/nonexistent}/scripts/work-path.sh"; do [ -f "$c" ] && { echo "$c"; exit; }; done; printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/plugins/cache/*/orcastration-kit/*/scripts/work-path.sh | sort -rV | while IFS= read -r c; do [ -f "$c" ] && { echo "$c"; break; }; done)
KEYF="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")/docs/orchestration/ORCHESTRATION.md"
TREE=<evidence dir>/red-tree; grep -qE '^[[:space:]]*work_layout:[[:space:]]*enforced([[:space:]]|#|$)' "$KEYF" 2>/dev/null && { [ -n "$WP" ] || { echo "STOP: work-path.sh not found (no project copy, CLAUDE_PLUGIN_ROOT unset, no cached orcastration-kit copy): tell the seat, make no tree" >&2; exit 1; }; TREE="$(bash "$WP" --make tree row <row> <session> red)" && [ -n "$TREE" ] || { echo "STOP: work-path.sh made no tree path (an older plugin copy without this kind?): tell the seat, make no tree" >&2; exit 1; }; }
git worktree add --detach "$TREE" <red-commit>   # run the tests there; then: git worktree remove "$TREE"
# A file of YOUR OWN tree to put back (a mutant left by a killed run, a probe edit): save, then discard. Never a raw `git checkout --`:
bash scripts/worktree-discard.sh <your tree> -- <file>...   # refuses the main checkout and a tree another session is in; prints the undo

# 1. BASELINE — run the exact command you will use per mutant; read the pass COUNT, not "it passed".
<test command>            # same command, flags and directory for every mutant
#    Prove the instrument SEES the subject: the file is collected by the runner, derived artifacts
#    are built, the filter matches ≥1 test. A blind instrument scores every mutant as a survivor.

# 2. PREDICT — write it down BEFORE running (in the row, a file in the evidence dir, or your reply):
#    tests that must go RED (names + count) AND tests that must stay GREEN (incl. a positive control).
#    First list every check and fixture that reads the state the mutant changes (plants included); each is in it.
#    Before predicting red, name every second path doing the same work (fallback, later pass) and the input that defeats it.

# 3. APPLY — anchored, with a match-count assert. Never a bare sed you hope matched. Save the original bytes first (step 6 restores them).
python3 - <<'EOF'   # or any tool that can assert the count
P, OLD, NEW, ORIG = "<file>", "<exact old text>", "<mutant text>", "<evidence dir>/mutant-N.orig"
b = open(P, "rb").read(); open(ORIG, "wb").write(b); s = b.decode()
assert s.count(OLD) == 1, s.count(OLD); open(P, "w").write(s.replace(OLD, NEW))
EOF

# 4. DIFF-VERIFY — the mutant is exactly the intended change, nothing else.
git diff --numstat; git diff | grep '^[-+]' | grep -v '^[-+][-+]'

# 5. RUN + OBSERVE UNFILTERED — read the FAIL names and counts in the raw output.
#    Run in the tree you mutated (steps 3-6 edit the working tree and restore it byte-clean), never in a `cp` of it that is not the tree the gate reads; after any killed run, `git status` the tree and restore before anything else.
<test command> > <evidence dir>/mutant-N.log 2>&1   # the FULL log; same flags, env and mode as the gate
grep -c '<fail marker>' <evidence dir>/mutant-N.log  # count reds from the whole file, then read them
#    never score from tail/head, a summary list, or the exit code: a cut hides reds past it

# 6. RESTORE byte-clean + RE-GREEN. Copy the saved bytes back: no git command, so it cannot discard an edit you did not make
#    (the kit's discard guard refuses a raw `git checkout -- <file>` on the dirty file, and it should).
cp <evidence dir>/mutant-N.orig <file> && git diff HEAD --quiet && echo CLEAN
<test command>                     # back to the exact baseline count
```

## Scoring

| Check | Pass condition |
|---|---|
| Prediction | Written before the run. Reds match names + count AND predicted greens stay green. A red-only prediction can't tell a real kill from a broken build |
| Evidence | FAIL lines observed in output — never inferred from exit code or a filtered pipe |
| Applied | `git diff --numstat` non-empty before scoring. A pass with no applied diff is an UNAPPLIED mutant, never a survivor |
| Valid | Zero tests collected / parse error / anchor matched 0 or ≥2 times = broken mutant or ANCHOR MISS — fix it, don't score it |
| Breadth | Reds in tests that cannot depend on the mutated behavior = a broken mutant (e.g. it compiles but corrupts something unrelated). Fix, don't score |
| Restore | Tree clean (`git diff HEAD --quiet`) AND the fix still present AND suite back to the baseline count. Clean alone can't tell "restored" from "deleted" |
| Survivor | Indicts the INSTRUMENT before it exonerates the code: re-check baseline + visibility first. A confirmed survivor is a finding — a hole in the guard |
| Base already red | Score by SET, not exit: mutant's failing set minus the unmutated base's failing set |

## Before a result counts

A falsify that skips one of these has proved nothing, in either direction:

- [ ] **The diff removes or changes the guarded line.** A diff with only `+` lines leaves the guard running.
- [ ] **The mutant moved what the check reads, when it reads it.** Print the planted or measured value at the moment the check reads it (code elsewhere can overwrite a plant first), before and after, next to the verdict. A plant that never reached the read is a non-result, for a pass or a fail.
- [ ] **A staged act is asserted to have done something** before a mutant proves anything.
- [ ] **The selection was not empty.** A mutant or probe that alters "every item matching X" counts what it picked and aborts on zero.
- [ ] **The prediction names the guard's own failure line**, the exact message or value the guard emits, and which checks still run after the first failure. A red that arrives through another check is an unclean falsify, not a pass.
- [ ] **A refusal case is refused for its own reason.** It asserts the message names the bad input, not only the exit code; its input reaches the guard (a real target every later check accepts, the case under test placed first). Otherwise it passes on the old code through another check's refusal.
- [ ] **It ran in the gate's mode.** Same flags, environment and mode the gate uses; a quick or default mode the gate never runs can't go red where it matters.
- [ ] **Two fixes that cover for each other are stacked.** Switch them off in steps from one saved state (A off; A and B off), and predict which step reds which check.
- [ ] **A green mutant sends you to the second path.** Find the other code that reaches the same result, mutate both, and state what the check proves: at least one path works.
- [ ] **Stderr stays visible and one target tree is named.** No `2>/dev/null` on anything that edits files; after restore, diff-verify every tree the command could have reached.
- [ ] **The check was calibrated before it judged anything.** It passed a null edit (no change) and the output already accepted, failed a known-bad change, and ran over the whole real corpus with its refusals counted; a fail without that may be the check's own floor.
- [ ] **A zero needs a counter or a control arm.** A count of 0 faults says nothing until a counter shows the case came (0 faults while no foe had fallen) or a control arm that must find it did; a rare case is counted with two players, one at random and one that seeks it.
- [ ] **A meter that gives every pair the same difference is suspect.** Play one tree against ITSELF in two starts: it must give 0.
- [ ] **A reader's own model is tested with planted faults** and a count of how many it reached, beside the count the tests reached.
- [ ] **The cure's own mutant goes through your own walk before you quote its zero.** A walk that stays green with the cure out proves nothing.
- [ ] **A green mutant is "without effect" only after a play of the other way to move the thing.** Then say which it is: dead code, a weak mutant or a missing test; a mutant no test can turn red after a cure may mean the line is not needed.
- [ ] **A "never" line is tried by every input that reaches it.** A test written for a found hole is green on the old code, so its proof is the mutant.
- [ ] **A clean-up puts back what the FILE says, never a typed value** (the mutant "shipped ON" for every row that adds a switch).
- [ ] **A control is built before the subject** (a control built after it may reset a global); a check that waits between two events is played with zero distance too.
- [ ] **A helper that ends in `grep -c` returns 1 when the count is 0**; read its result as an exit code only after you have run it on an empty case.
- [ ] **A guard on a git subcommand starts from the table of every spelling git accepts for the refused form** (stdin form, flag order, a unique flag prefix, a wrapper such as printf or echo); a mutant that turns an old pin red is a signal that the pin asserted the old behavior.
- [ ] **A replay of the cases that met the fault runs before and after the cure** (the same seeds, the same order), and the report names what changed.
- [ ] **A switch-off arm needs a case where the arms differ.** A case that gives the same result on both arms proves nothing about the switch.
- [ ] **A test asserts the state it made before it asks the rule.** A plant that never took effect makes the rule's answer a coincidence.
- [ ] **A probe that reads a git ref freezes the ref first** (a sha, not a branch name): the branch moves while you read.
- [ ] **A new refusal exit is played against every caller that prints a count.** One caller that reads the exit code as a count reports a wrong number.
- [ ] **A check where "absent" passes has a case with the thing absent** and a case with it present, so the pass is not a blind pass.

## Mutant design

| Mutant | Purpose |
|---|---|
| **Wide first** — strip the whole mechanism | If the guard survives this, it's inert and every narrow mutant told you nothing |
| **Neuter the mechanism** (`false &&`, delete a registry entry) | The guard's core assertion must red |
| **Both directions** (make the condition always-true AND always-false) | Catches guards with an inert leg |
| **Mutate the writers, not just the readers** | Every site that SETS the value; a set scoped to where you were already looking re-tests your belief |
| **Mutate the guard's own machinery** (its collector, regex, scanner) | A guard green with a broken scanner isn't checking what you think |
| **Decompose, don't replay** — channel × population × layer × site | Replaying the spec's named mutants passes by construction |
| **Discriminating mutant** — kills the new test, old one stays green | Proves the new test earns its place, not just that it can fail |
| **Old-guard survival** — run the PRE-fix test against the same mutant | The only proof of a claim that "the old guard was blind" |
| **Changed guard: replay old and new** — run the old guard and the new guard over the recorded real calls, in both directions; the report names each new refusal and each new miss | A replay with no new refusal measures false alarms only; say so |
| **One mutant per side and per path** — break the lower and the upper limit separately; one mutant per trigger path, per list entry, per "only when" clause and per fallback (a plant the primary path cannot handle) | An inert side or path hides behind the one you broke |
| **Mutate the guarded value itself** — edit the constant, ruled value, list entry or recorded value the check guards, not only the code path; for a record, make a recorder write a wrong but self-consistent value for real | A test that reads its expected value from that constant, list or record moves with it and stays green; this mutant must go red |
| **Mutate the shipped read of a feature switch** — rename the key it reads, or flip its shipped default, so the read is dead | Tests that set the switch through an override stay green with a dead read; one test must read the SHIPPED value, and this mutant must go red |
| **Break the play, not only a computed value** - a test that plays a case needs a mutant that breaks the play itself | Mutants of a computed value alone can all go red while the played case never reaches the check that matters |
| **The fix under test** - put the fix of the branch under test among the mutants | A plain mutant shows a pin can fail; undoing the fix shows it fails for the right reason |
| **One mutant per caller** - a helper with several callers gets a mutant for each caller; a list of tests gets a mutant for EVERY test | One caller or one test that stays green hides behind the others |
| **Flip the policy constant once** — change the tuned value and see which pins go red | Finds pins bound to today's scenario instead of the rule |
| **Paste the guard onto the other kind** — copy it to a different kind of object, nest it away from the use, make it a no-op (`if G: pass`), join it with `and not G` | A guard counts only where it controls the use; each of these must go red |

## Rules

- **Anchor by line or a unique block, never first grep match.** A wrong anchor gives a false survivor; an escaped char gives an unapplied mutant. Print the resolved line.
- **Probe the fixtures before predicting.** On the unmutated tree, count how many runs reach the mutated line with a non-trivial input; zero reach ⇒ predict SURVIVOR. Keep probes out of the tree (the evidence dir from ORCHESTRATION.md, never `/tmp`) so they can't inflate counts and survive a reboot.
- **A probe that EXECUTES generated shell never runs bare.** Run each case as `bash scripts/capped-run.sh [--cap N] [--timeout S] -- <command>`: its own process group, a per-group task cap, a timeout that kills the whole group (LESSON 62). A plain `timeout` orphans the children; `ulimit -u` counts the whole user and false-reds.
- **A probe, sim or mutant battery over a minute starts through `bash scripts/job-run.sh --row <ROW> [--timeout S] -- <command>`** (LESSON 63): it queues on the load, the memory floor and the hold files (a printed CPU reading before a start guards nothing), its time limit counts running time only, and it runs under `capped-run.sh`.
- **Re-run the battery after adding any default/fallback.** A fixture whose value equals the fallback makes forwarding and defaulting indistinguishable.
- **Count reds per case, never per file.** A case that is red under mutants that cannot touch it hides the live ones; a batch lists each case with the mutants that can reach it.
- **A fix that loosens a check names it to the seat, with its own mutant.** The loosened limit, tolerance or list entry is the guarded value: mutate it and show the red.
- **A mutant of a seam inside a race window keeps the seam inside the window.** A fix that only lengthens a wait means re-running the pins' own mutants against it.
- **A text pin's mutant counts its needle first.** Needle count 1 or more on the unmutated file; a "survived" with needle count 0 is no result, and a mutant deletes exactly one match.
- **A mutant harness copies .git with the tree.** A pin that reads history SKIPS without it, and the mutant survives for the wrong reason.
- **Replacing `cmd args` by `: args > file` still runs the redirection.** Mutate the redirection's target, or remove the whole line.
- **A probe that switches a product setting off measures a case the product never meets.** Play it once with the project's own value.
- **A live mutant is a question to the product first.** Ask whether the behavior is wanted before adding a pin; the pin may be the wrong fix.
- **Measure the noise before setting a tolerance.** Run the unchanged tree several times first; a gap under twice the run-to-run noise cannot be enforced.
- **A negative case fails for ONE reason.** Remove the other reasons from its fixture, or the mutant of that one check survives.
- **A reader lists the contract's rules first, then counts the rules with no test.** "N mutants, each red" says nothing of a rule that has none.
- **A scan for undefined VALUES can't see ABSENT keys.** State the guard as an obligation: what each variant owes, asserted present, tied to the live registry.

## Batteries (3+ mutants)

- **A runner script starts on an empty `git status --porcelain` and must end on one.** It refuses a dirty or untracked target before it mutates anything, and a non-empty status at the end is a failed run, not a result.
- **Never put a raw restore in a scratch runner script** (`git checkout -- <file>`, `git restore`, `git reset --hard`), not even with `ALLOW_DISCARD=1` inside it. A hook sees only the outer `bash runner.sh`; in the project this kit came from, such a runner erased the uncommitted GREEN change it was meant to test. Restore from the saved bytes (step 6) or through `scripts/worktree-discard.sh`.
- **A mutant judged through a build output** (the check reads a built bundle, not the source): a failed build scores VOID, never RED or GREEN. A build that fails can leave the previous output in place, and the check then judges the wrong build. On a failed build, restore the source FIRST, then go to the next mutant; a bare `continue` leaves the mutant applied. A mutant that did not start (a parse, a missing harness) prints NOT STARTED, counts as open and is played again; a summary that says all red with one open is wrong.

- **Where the language reloads a script in memory,** run the mutants in one process with the base first and last, and stop the run on a mutant whose text does not stand exactly once (no restore step, no discard guard).
- **Foreground, chunked to the command timeout. Never background** — a killed run skips the per-mutant restore and leaves a mutant applied.
- After ANY killed or timed-out battery, before trusting the tree: `git diff HEAD --stat`.
- Per mutant: print `git diff --numstat` BEFORE its run, write its result to disk as it completes, restore + assert clean before the next. A driver that writes results only at the end loses everything on a kill.
- Use a machine-readable reporter (JSON / verbose per-test) per mutant so both halves of the prediction are checkable by test id; first assert on the unmutated tree that every id resolves to exactly one test.
- Parameterize the driver's worktree path and echo it per mutant — a reused driver pointing at the old tree scores everything as a miss.
