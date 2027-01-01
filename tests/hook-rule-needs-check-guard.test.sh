#!/usr/bin/env bash
# Tests for hooks/rule-needs-check-guard.py (logic: scripts/rule_enforce.py): a rule needs its check. A write that adds an order to a
# rule source (CLAUDE.md, a rules folder, a skill, a handover or take file, a feedback memory) is refused unless the same write names
# `enforced by: <existing file>` or `enforcement row: <id>`. Fixtures: a bare project (CLAUDE.md only), a project with a rules folder
# and a board, a project with its memory folder outside the repo. Fake repos only. Run: bash tests/hook-rule-needs-check-guard.test.sh
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
. "$(dirname "$0")/lib-hook-test.sh"
command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || { echo "hook-rule-needs-check-guard: SKIP (no python3 or git)"; exit 0; }
H="$ROOT/hooks/rule-needs-check-guard.py"
while IFS= read -r line; do if [ "$line" = ok ]; then ok; else bad "$line"; fi; done < <(python3 -I - "$H" <<'PY'
import json, os, re, subprocess, sys, tempfile
H = sys.argv[1]
root = os.path.realpath(tempfile.mkdtemp(prefix="rule-needs-check-"))
scratch = os.path.join(root, "scratch"); mem = os.path.join(root, "mem"); cfgdir = os.path.join(root, "claudecfg")
for d in (scratch, mem, cfgdir): os.makedirs(d)
def put(path, text=""):
    os.makedirs(os.path.dirname(path), exist_ok=True); open(path, "w").write(text); return path
def repo(name, board=False):
    r = os.path.join(root, name); os.makedirs(r); subprocess.run(["git", "init", "-q", r], check=True)
    put(os.path.join(r, "scripts", "check.sh"), "# a check\n"); put(os.path.join(r, "tests", "t.test.sh"), "# a test\n")
    if board:
        put(os.path.join(r, "docs", "orchestration", "AGENT_BOARD.md"), "| S2E10-3 | open | a row |\n")
    return r
def run(payload, env_extra=None, check_only=True, proc_cwd=None):
    env = {"PATH": os.environ["PATH"], "HOME": root, "KIT_SCRATCH": scratch, "MEMORY_DIR": mem, "CLAUDE_CONFIG_DIR": cfgdir}
    if check_only: env["KIT_HOOKS_CHECK_ONLY"] = "1"
    env.update(env_extra or {})
    return subprocess.run(["python3", "-I", H], input=payload if isinstance(payload, str) else json.dumps(payload), capture_output=True, text=True, env=env, timeout=30, cwd=proc_cwd)
def edit(r, f, old, new): return run({"tool_name": "Edit", "tool_input": {"file_path": f, "old_string": old, "new_string": new}, "cwd": r})
def write(r, f, content): return run({"tool_name": "Write", "tool_input": {"file_path": f, "content": content}, "cwd": r})
def want(label, res, rc, text=None):
    one = rc != 2 or len([x for x in res.stderr.split("\n") if x]) == 1
    good = res.returncode == rc and (text is None or text in res.stderr) and one
    print("ok" if good else f"FAIL {label}: rc {res.returncode} {res.stderr.strip()[:220]}")
REFUSED = "a rule needs its check"

# ---- 1. a bare project: CLAUDE.md only, no board
R1 = repo("bare"); C1 = put(os.path.join(R1, "CLAUDE.md"), "# P\n\nOne rule here.\n")
want("bare: an added 'Never ...' is refused, one line", edit(R1, C1, "One rule here.", "One rule here.\nNever push to main."), 2, REFUSED)
want("bare: enforced by an existing script passes", edit(R1, C1, "One rule here.", "One rule here.\nNever push to main. enforced by: scripts/check.sh"), 0)
want("bare: enforced by an existing test passes", edit(R1, C1, "One rule here.", "One rule here.\nNever push to main. enforced by: tests/t.test.sh"), 0)
want("bare: a path that does not exist is refused and named", edit(R1, C1, "One rule here.", "One rule here.\nNever x. enforced by: scripts/gone.sh"), 2, "scripts/gone.sh")
want("bare: one good and one missing path is refused", edit(R1, C1, "One rule here.", "One rule here.\nNever x. enforced by: scripts/check.sh, tests/gone.sh"), 2, "tests/gone.sh")
want("bare: no board, so an id of the right shape passes (ABC-12)", edit(R1, C1, "One rule here.", "One rule here.\nAlways x. enforcement row: ABC-12"), 0)
want("bare: an issue number passes (#34)", edit(R1, C1, "One rule here.", "One rule here.\nAlways x. enforcement row: #34"), 0)
want("bare: a row label with no id is refused", edit(R1, C1, "One rule here.", "One rule here.\nAlways x. enforcement row: soon"), 2, "names no row id")
for bad in ["CLAUDE.md", "./scripts/check.sh", "scripts/../CLAUDE.md", "scripts", "/etc/hostname", "docs/notes.md"]:
    want(f"bare: enforced by {bad} is no valid tag", edit(R1, C1, "One rule here.", "One rule here.\nNever x. enforced by: " + bad), 2)
want("bare: a tag inside a code fence does not count", edit(R1, C1, "One rule here.", "One rule here.\nNever x.\n\n```\nenforced by: scripts/check.sh\n```"), 2)
want("bare: a line with no order word, a heading and a fenced block pass", edit(R1, C1, "One rule here.", "One rule here.\n\n## Never a heading\n\nPlain.\n\n```\nnever in code\n```"), 0)
want("bare: a line already in the file is not new", write(R1, C1, "# P\n\nOne rule here.\nA plain new line.\n"), 0)
want("bare: a file that is not a rule source is not judged", edit(R1, put(os.path.join(R1, "README.md"), "# R\n"), "# R", "# R\nNever x."), 0)
want("bare: MultiEdit, an order in the second item", run({"tool_name": "MultiEdit", "tool_input": {"file_path": C1, "edits": [{"old_string": "# P", "new_string": "# Q"}, {"old_string": "One rule here.", "new_string": "One rule here. You must x."}]}, "cwd": R1}), 2)
for w, line in [("must", "You must run it."), ("never", "Never run it."), ("always", "Always run it."), ("only", "Run it only on main."), ("do not", "Do not run it."), ("don't", "Don't run it."), ("curly apostrophe", "Don\u2019t run it."), ("no X without", "No merge without a check."), ("no X Y Z without", "No bad merge ships without a check.")]:
    want(f"bare: the order word '{w}' is detected", edit(R1, C1, "One rule here.", "One rule here.\n" + line), 2)
want("bare: words inside other words are no order", edit(R1, C1, "One rule here.", "One rule here.\nNevertheless, mustard and alwaysbeing are plain."), 0)
OLD = put(os.path.join(R1, "docs", "rules", "OLD.md"), "Never do the old thing.\n")
want("bare: a case fix of an order passes", edit(R1, OLD, "Never do the old thing.", "NEVER do the old thing!"), 0)
want("bare: a one-letter typo fix needs its tag", edit(R1, OLD, "Never do the old thing.", "Never do the olde thing."), 2)
want("bare: a flipped order is refused", edit(R1, OLD, "Never do the old thing.", "Always do the old thing."), 2)
want("bare: a swapped number is refused", edit(R1, put(os.path.join(R1, "docs", "rules", "N.md"), "The limit must stay at 400.\n"), "400", "900"), 2)
PACK = put(os.path.join(R1, "docs", "rules", "PACK.md"), "Never do a, always do b.\n")
want("bare: a period that splits one packed line into two orders is refused", edit(R1, PACK, "Never do a, always do b.", "Never do a. Always do b."), 2)
want("bare: a case fix of a packed line passes", edit(R1, PACK, "Never do a, always do b.", "NEVER do a, always do b."), 0)
want("bare: a new order beside a reword is refused", edit(R1, OLD, "Never do the old thing.", "NEVER do the old thing.\nAlways add a second order."), 2)

# ---- 2. a project with a rules folder, skills, a board and a brief folder
R2 = repo("full", board=True); put(os.path.join(R2, "docs", "orchestration", "briefs", "T9-6.md"), "brief\n")
want("full: docs/rules/*.md is a source", write(R2, os.path.join(R2, "docs", "rules", "GATE.md"), "Never run the thing.\n"), 2)
want("full: a dated archive in docs/rules is not", write(R2, os.path.join(R2, "docs", "rules", "FULL_2026-10-02.md"), "Never run the thing.\n"), 0)
S2 = os.path.join(R2, ".claude", "skills", "demo", "SKILL.md"); body = "---\nname: demo\n---\n\n1. You must run the check.\n"
want("full: a skill with an order is refused", write(R2, S2, body), 2)
want("full: a skill with the tag passes", write(R2, S2, body + "enforced by: scripts/check.sh\n"), 0)
want("full: a skill's frontmatter is not judged", write(R2, S2, "---\nname: never-do\ndescription: you must read this\n---\n\nPlain.\n"), 0)
C2 = put(os.path.join(R2, "CLAUDE.md"), "# P\n")
want("full: a row on the board passes", edit(R2, C2, "# P", "# P\nAlways x. enforcement row: S2E10-3"), 0)
want("full: a row with a brief file passes", edit(R2, C2, "# P", "# P\nAlways x. enforcement row: T9-6"), 0)
want("full: a row that is on no board is refused and named", edit(R2, C2, "# P", "# P\nAlways x. enforcement row: ZZ9-9"), 2, "ZZ9-9")
want("full: a row that only CONTAINS the id is not on the board", edit(R2, C2, "# P", "# P\nAlways x. enforcement row: S2E10"), 2)
HO = os.path.join(R2, "docs", "orchestration", "HANDOVER.md")
want("full: a handover line that starts with RULE: is an order", write(R2, HO, "status line\nRULE: the board lists rows.\n"), 2)
want("full: a handover status line is not judged", write(R2, HO, "never mind, this is a status line\n"), 0)
want("full: a handover rule with a row passes", write(R2, HO, "RULE: the board lists rows. enforcement row: S2E10-3\n"), 0)
TK = os.path.join(scratch, "2026", "seat", "take-1.txt")
want("full: a take file under the kit scratch folder, RULES THAT WIN", write(R2, TK, "RULES THAT WIN: x\n"), 2)
want("full: a take file with the tag passes", write(R2, TK, "RULES THAT WIN: x enforced by: scripts/check.sh\n"), 0)
# owner quotes: the owner's own words are not an order of ours
put(os.path.join(R2, "docs", "orchestration", "rule-checks.config.json"), json.dumps({"ownerNames": ["Sam"]}))
want("full: the owner's quoted words pass", write(R2, os.path.join(R2, "docs", "rules", "Q.md"), 'Sam 12-30: "never ask twice, always check".\n'), 0)
want("full: an order outside the owner's quotes still fails", write(R2, os.path.join(R2, "docs", "rules", "Q.md"), 'Sam 12-30: "never ask twice". The seat must obey.\n'), 2)
want("full: a quote that does not follow the owner's name is not exempt", write(R2, os.path.join(R2, "docs", "rules", "Q.md"), 'The doc says "never ask twice".\n'), 2)
# the one config: turn ONE source off, add a source, use another order word and tag label
put(os.path.join(R2, "docs", "orchestration", "rule-checks.config.json"), json.dumps({"sourcesOff": ["rule-docs"]}))
want("full: sourcesOff turns one source off", write(R2, os.path.join(R2, "docs", "rules", "GATE.md"), "Never run the thing.\n"), 0)
want("full: the other sources still judge", edit(R2, C2, "# P", "# P\nNever x."), 2)
put(os.path.join(R2, "docs", "orchestration", "rule-checks.config.json"), json.dumps({"orderRegex": "\\bshall\\b", "enforcedByLabels": ["covered by:"], "rowLabels": ["ticket:"], "rowIdPattern": "TKT-\\d+", "rowSearch": {"files": ["TICKETS.txt"], "briefDirs": []}, "sources": [{"id": "policy", "type": "markdown", "include": ["docs/POLICY.md"]}]}))
put(os.path.join(R2, "TICKETS.txt"), "TKT-77 open\n"); P2 = put(os.path.join(R2, "docs", "POLICY.md"), "# P\n")
want("config: another order word is judged", edit(R2, P2, "# P", "# P\nStaff shall badge in."), 2)
want("config: another tag label passes", edit(R2, P2, "# P", "# P\nStaff shall badge in. covered by: scripts/check.sh"), 0)
want("config: another row pattern and board", edit(R2, P2, "# P", "# P\nStaff shall badge in. ticket: TKT-77"), 0)
want("config: a row not on that board is refused", edit(R2, P2, "# P", "# P\nStaff shall badge in. ticket: TKT-78"), 2)
want("config: the default source means nothing now", edit(R2, C2, "# P", "# P\nNever x."), 0)
os.remove(os.path.join(R2, "docs", "orchestration", "rule-checks.config.json"))
put(os.path.join(R2, "docs", "orchestration", "rule-checks.config.json"), "{ not json")
want("config: a broken config falls back to the defaults", edit(R2, C2, "# P", "# P\nNever x."), 2)
other = put(os.path.join(root, "other.json"), json.dumps({"orderRegex": "\\bshall\\b", "sources": [{"id": "p", "type": "markdown", "include": ["NOTES.md"]}]}))
want("config: RULE_CHECKS_CONFIG names a file outside the repo", run({"tool_name": "Edit", "tool_input": {"file_path": put(os.path.join(R2, "NOTES.md"), "# N\n"), "old_string": "# N", "new_string": "# N\nWe shall x."}, "cwd": R2}, {"RULE_CHECKS_CONFIG": other}), 2)

# ---- 3. a project whose memory folder is outside the repo
R3 = repo("memproj")
FB = os.path.join(mem, "feedback_demo.md"); mbody = "---\nname: demo\n---\n\nA rule.\n\n**How to apply:** Never ask twice.\n"
want("memory: a feedback_ file with an order is refused", write(R3, FB, mbody), 2)
want("memory: with the tag it passes", write(R3, FB, mbody + "enforced by: scripts/check.sh\n"), 0)
want("memory: a file named otherwise, kind project, is not judged", write(R3, os.path.join(mem, "project_demo.md"), "---\nname: x\n---\n\nNever ask twice.\n"), 0)
want("memory: a file named otherwise with `type: feedback` in its frontmatter is judged", write(R3, os.path.join(mem, "lesson_demo.md"), "---\nname: x\nmetadata:\n  type: feedback\n---\n\nNever ask twice.\n"), 2)
want("memory: the MEMORY.md index is not judged", write(R3, os.path.join(mem, "MEMORY.md"), "---\ntype: feedback\n---\nNever ask twice.\n"), 0)
want("memory: the same file outside the memory folder is not judged", write(R3, os.path.join(root, "elsewhere", "feedback_demo.md"), mbody), 0)
slug = re.sub(r"[^A-Za-z0-9]", "-", R3); derived = os.path.join(cfgdir, "projects", slug, "memory")
want("memory: Claude Code's own folder (config dir/projects/<slug>/memory) is found with no variable", run({"tool_name": "Write", "tool_input": {"file_path": os.path.join(derived, "feedback_d.md"), "content": mbody}, "cwd": R3}, {"MEMORY_DIR": ""}), 2)
put(os.path.join(R3, "docs", "orchestration", "rule-checks.config.json"), json.dumps({"sourcesOff": ["memory"]}))
want("memory: sourcesOff memory turns the memory source off", write(R3, FB, mbody), 0)
os.remove(os.path.join(R3, "docs", "orchestration", "rule-checks.config.json"))
put(os.path.join(R3, "docs", "orchestration", "rule-checks.config.json"), json.dumps({"memoryDir": os.path.join(root, "mem2")}))
want("memory: the config's memoryDir names another folder", write(R3, os.path.join(root, "mem2", "feedback_z.md"), mbody), 2)

# ---- 3b. Claude Code's own autoMemoryDirectory setting (project settings, local settings, user settings; ~ expanded) names a memory folder
R5 = repo("automem")
put(os.path.join(R5, ".claude", "settings.local.json"), json.dumps({"autoMemoryDirectory": "~/automem-local"}))
def mwrite(r, folder, content=mbody): return run({"tool_name": "Write", "tool_input": {"file_path": os.path.join(folder, "feedback_a.md"), "content": content}, "cwd": r}, {"MEMORY_DIR": ""})
want("automem: settings.local.json autoMemoryDirectory (with ~) is a memory folder", mwrite(R5, os.path.join(root, "automem-local")), 2, REFUSED)
want("automem: with the tag it passes", mwrite(R5, os.path.join(root, "automem-local"), mbody + "enforced by: scripts/check.sh\n"), 0)
want("automem: a folder the setting does not name is not judged", mwrite(R5, os.path.join(root, "automem-other")), 0)
put(os.path.join(R5, ".claude", "settings.json"), json.dumps({"autoMemoryDirectory": os.path.join(root, "automem-proj")}))
want("automem: settings.json autoMemoryDirectory is a memory folder too", mwrite(R5, os.path.join(root, "automem-proj")), 2)
put(os.path.join(cfgdir, "settings.json"), json.dumps({"autoMemoryDirectory": os.path.join(root, "automem-user")}))
want("automem: the user settings (CLAUDE_CONFIG_DIR/settings.json) name a memory folder", mwrite(R5, os.path.join(root, "automem-user")), 2)
os.remove(os.path.join(cfgdir, "settings.json"))
subprocess.run(["git", "-C", R5, "-c", "user.email=t@example.com", "-c", "user.name=T", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "i"], check=True)
subprocess.run(["git", "-C", R5, "worktree", "add", "-q", "-b", "wt5", os.path.join(root, "automem-wt")], check=True)
want("automem: a linked worktree follows the main checkout's settings", mwrite(os.path.join(root, "automem-wt"), os.path.join(root, "automem-local")), 2)
R6 = repo("automem-broken"); put(os.path.join(R6, ".claude", "settings.local.json"), "{ not json")
want("automem: a broken settings file is skipped and the derived folder still judges", mwrite(R6, os.path.join(cfgdir, "projects", re.sub(r"[^A-Za-z0-9]", "-", R6), "memory")), 2)
put(os.path.join(R6, ".claude", "settings.local.json"), json.dumps({"autoMemoryDirectory": "relative/dir"}))
# the hook's own process cwd is a plain folder outside any repo: a relative setting would resolve to <plain>/relative/dir
plain = os.path.join(root, "plain"); os.makedirs(plain)
want("automem: a relative path in a setting is ignored (no folder under the hook's cwd)", run({"tool_name": "Write", "tool_input": {"file_path": os.path.join(plain, "relative", "dir", "feedback_a.md"), "content": mbody}, "cwd": R6}, {"MEMORY_DIR": ""}, proc_cwd=plain), 0)

# ---- 4. the switch: ON by default with the kit marker, off with `rule_checks: off`, silent without the marker
R4 = repo("gate"); C4 = put(os.path.join(R4, "CLAUDE.md"), "# P\n")
def gated(r, c=C4): return edit(r, c, "# P", "# P\nNever x.")
subprocess.run(["git", "-C", R4, "add", "-A"], check=True); subprocess.run(["git", "-C", R4, "-c", "user.email=t@example.com", "-c", "user.name=T", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "i"], check=True)
def gate(r, c=C4):
    return run({"tool_name": "Edit", "tool_input": {"file_path": c, "old_string": "# P", "new_string": "# P\nNever x."}, "cwd": r}, check_only=False)
want("gate: no marker, the kit is not adopted: allowed", gate(R4), 0)
put(os.path.join(R4, "docs", "orchestration", ".kit-hooks"), "marker\n")
want("gate: marker and no ORCHESTRATION.md: ON by default", gate(R4), 2, REFUSED)
put(os.path.join(R4, "docs", "orchestration", "ORCHESTRATION.md"), "team:\n  safety_guards:    off\n")
want("gate: safety_guards off does not switch it off", gate(R4), 2)
put(os.path.join(R4, "docs", "orchestration", "ORCHESTRATION.md"), "team:\n  rule_checks:      off   # comment\n")
want("gate: rule_checks: off switches it off", gate(R4), 0)
put(os.path.join(R4, "docs", "orchestration", "ORCHESTRATION.md"), "team:\n  rule_checks:      on\n")
want("gate: rule_checks: on is on", gate(R4), 2)
subprocess.run(["git", "-C", R4, "worktree", "add", "-q", "-b", "wt", os.path.join(root, "gate-wt")], check=True)
wt_c = os.path.join(root, "gate-wt", "CLAUDE.md")
want("gate: a linked worktree follows the main checkout", gate(os.path.join(root, "gate-wt"), wt_c), 2)
put(os.path.join(R4, "docs", "orchestration", "ORCHESTRATION.md"), "team:\n  rule_checks:      off\n")
want("gate: a linked worktree follows the main checkout's off", gate(os.path.join(root, "gate-wt"), wt_c), 0)

# ---- 5. fail open
for raw in ["not json", "[1,2]", "{}", json.dumps({"tool_name": "Bash", "tool_input": {"command": "ls"}}), json.dumps({"tool_name": "Write", "tool_input": {}})]:
    want(f"fail open on {raw[:30]!r}", run(raw), 0)
want("fail open: an Edit whose old_string is not in the file", edit(R1, C1, "not there", "Never x."), 0)
want("fail open: a crash inside the hook", run({"tool_name": "Edit", "tool_input": {"file_path": C1, "old_string": "# P", "new_string": "# P\nNever x."}, "cwd": R1}, {"RULE_NEEDS_CHECK_TEST_CRASH": "1"}), 0)
PY
)
# the hook never names a project: no project word, row id or home path in the shipped files (tests/leak-guard.test.sh scans the rest)
grep -q 'load_lib("blocklog")' "$H" && ok || bad "the hook does not run through blocklog"
finish hook-rule-needs-check-guard
