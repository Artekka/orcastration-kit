#!/usr/bin/env python3
"""rule_census (orcastration-kit): the rule census of a project, and the one-line count the start skills print.

A rule with no check is a wish. The census lists every rule (every order line) of the project's rule sources, says how far each
one is enforced today, and forces an unenforced rule to name the row that will build its check.

  rule_census.py [check]     the gate command. Splits the in-repo rule sources (the config's `sources`: CLAUDE.md, docs/rules/*.md,
                             skills, handover files) into rule items and compares them with the census file. Prints the counts. Exit 1
                             and one line a problem when: a rule has no row; a row's anchor matches no rule or two; a row names a
                             check file that does not exist; a part or text row (not a drop) names no `enforce_row` and is not on the
                             waiting list; the waiting list names a row that has its row now or is gone (the list may only SHRINK).
                             FIRST RUN, no census file yet: it WRITES the first census (every rule marked `text`, kind `todo`, the
                             waiting list = all of them), prints the count and exits 0. It never blocks the first run.
  rule_census.py count       one line for a session start: how many rules are not fully enforced, how many of those wait for a row.
                             Read-only; exit 0 always (a project with no census says so).
  rule_census.py add --row <id>   append a `text` row for every rule that has none, each naming build row <id> (the way to
                             satisfy `check` after a rule was added with its row named).
  rule_census.py --items     JSON {rule source path: [its distinct order lines]} (what `check` compares with).
  --root <dir>               the project root (default: the repository that holds the current directory).

The judging code is rule_enforce.py (next to this file in a project, else the kit's scripts/): the same code the write hook uses, so
the hook and this command never disagree about what an order is. Every project-specific value is the optional config file
docs/orchestration/rule-checks.config.json (docs/RULE-CHECKS.md): the census file(s) `census.files`, the waiting list
`census.unrowedBaseline`, the sources, the row id pattern.
LIMIT (by design): memory files and files outside the repository (take files) cannot be read by a gate that may run on another
machine; the write hook sees them by path. A census row whose source starts `memory:` or `take:` is checked for structure only.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))

STATES = ("full", "part", "text")
ENFORCE = ("hook", "timed", "script", "model", "drop", "todo")
COLUMNS = ["id", "source", "anchor", "rule", "cover", "cover_by", "note", "enforce", "enforce_row", "alt"]


def load_enforce():
    """rule_enforce.py: the copy next to this script (a project's scripts/ folder), else the plugin's (CLAUDE_PLUGIN_ROOT)."""
    for d in (HERE, os.path.join(os.environ.get("CLAUDE_PLUGIN_ROOT", "/nonexistent"), "scripts")):
        p = os.path.join(d, "rule_enforce.py")
        if os.path.isfile(p):
            spec = importlib.util.spec_from_file_location("rule_enforce", p)
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            return mod
    raise SystemExit("rule_census: rule_enforce.py not found next to this script or under CLAUDE_PLUGIN_ROOT/scripts")


# ---------------------------------------------------------------- the census file
HEADER = """\
# Rule census (orcastration-kit, scripts/rule_census.py). One row per rule: every order line of a rule source (CLAUDE.md, the rules
# folder, skills, handover files). A rule that no row anchors, a row that anchors nothing or two rules, and an unenforced rule that
# names no build row fail `python3 scripts/rule_census.py check`.
# source    = the repo path of the rule source (memory:<name> or take:<name> = a source outside the repo: structure checked only).
# anchor    = an exact piece of the rule's line (8 characters or more, or the whole line): it matches exactly ONE line.
# cover     = full (a check refuses or flags every way of breaking the rule; cover_by lists it) | part (a check covers some; the note
#             says what) | text (no check yet).
# cover_by  = comma separated repo files of the checks (a hook, a test, a script); `-` for text.
# enforce   = how the rule will be enforced: hook | timed | script | model | drop | todo. A full row has none. todo = not decided yet.
#             drop is for a text rule that is retired: the note says why (8 characters or more).
# enforce_row = the id of the build row (a board row or a task or issue id) that will build the check. A part or text row that is not
#             a drop needs one, or its id must stay on the waiting list (the unrowed baseline file).
# The waiting list is the baseline file: it may only shrink. A new unenforced rule names its row the day it is written; a row that
# gets its enforce_row (or becomes full, or is dropped) leaves the list in the same change. Rules outside the repository (memory
# files) are not listed here: the write hook sees them by path.
"""
BASELINE_HEADER = """\
# Census rows that are part or text, are not a drop, and name no enforce_row yet (scripts/rule_census.py). The list may only SHRINK:
# a new unenforced rule names its row the day it is written. Remove an id here in the same change that gives its row an enforce_row.
"""


def parse_table(path):
    """[dict] rows of a census TSV, by header names (the header line starts `id<TAB>`)."""
    rows, cols = [], None
    with open(path, encoding="utf8") as f:
        text = f.read()
    for line in text.split("\n"):
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        if parts[0] == "id":
            cols = parts
            continue
        if cols is None:
            continue
        d = {c: (parts[i].strip() if i < len(parts) else "") for i, c in enumerate(cols)}
        d.setdefault("source", "")
        by = d.get("cover_by", "")
        d["coverBy"] = [s.strip() for s in by.split(",") if s.strip()] if by and by != "-" else []
        alt = d.get("alt", "")
        d["altList"] = [s.strip() for s in alt.split(" ;; ") if s.strip()] if alt and alt != "-" else []
        rows.append(d)
    return rows


def is_external(source):
    return source.startswith("memory:") or source.startswith("take:")


def anchor_hits(lines, anchor):
    """The order lines an anchor matches: the lines equal to it when there are any, else the lines that contain it."""
    exact = [l for l in lines if l == anchor]
    return exact if exact else [l for l in lines if anchor in l]


def analyze(rows, items, own_guard, file_exists, baseline, row_id_re):
    """(problems, covered {source: set of covered lines}). The census's own rules, one line a problem."""
    out = []
    ids = set()
    covered = {}

    def hits(rid, source, anchor):
        lines = items.get(source)
        if lines is None:
            out.append("%s: source %s has no order lines in the repo (a renamed or removed file?): update the row or delete it" % (rid, source))
            return
        if len(anchor) < 8 and anchor not in lines:
            out.append('%s: anchor "%s" is shorter than 8 characters and is not a whole rule line' % (rid, anchor))
            return
        found = anchor_hits(lines, anchor)
        if not found:
            out.append('%s: anchor "%s" matches no order line of %s: the rule was reworded; update the anchor (or delete the row if the rule is gone)' % (rid, anchor, source))
        elif len(found) > 1:
            out.append('%s: anchor "%s" matches %d order lines of %s; an anchor matches exactly one' % (rid, anchor, len(found), source))
        else:
            covered.setdefault(source, set()).add(found[0])

    for r in rows:
        rid = r["id"]
        if rid in ids:
            out.append("duplicate census id %s" % rid)
        ids.add(rid)
        cover, enforce, by = r.get("cover", ""), r.get("enforce", ""), r["coverBy"]
        if cover not in STATES:
            out.append('%s: cover must be full, part or text, got "%s"' % (rid, cover))
        if cover == "full" and enforce:
            out.append("%s: a full row needs no enforcement kind" % rid)
        if cover != "full" and enforce not in ENFORCE:
            out.append('%s: a %s row needs enforce = hook, timed, script, model, drop or todo, got "%s"' % (rid, cover, enforce))
        if enforce == "drop" and cover != "text":
            out.append("%s: drop is for a text row (no check), not %s" % (rid, cover))
        if enforce == "drop" and len(r.get("note", "")) < 8:
            out.append("%s: a drop row says why in its note" % rid)
        if cover == "text" and by:
            out.append("%s: a text-only row names no check" % rid)
        if cover in ("full", "part") and not by:
            out.append("%s: %s row names no cover_by file" % (rid, cover))
        for p in by:
            if not file_exists(p):
                out.append("%s: cover_by file %s does not exist" % (rid, p))
        er = r.get("enforce_row", "")
        if er and not row_id_re.match(er):
            out.append('%s: enforce_row "%s" is not a row id' % (rid, er))
        if er and cover == "full":
            out.append("%s: a full row needs no enforce_row" % rid)
        waiting = cover in ("part", "text") and enforce != "drop" and not er
        if waiting and rid not in baseline:
            out.append(
                "%s: a %s rule with no check needs an enforcement row: fill enforce_row (a row id) or build its check first; the waiting list may only shrink" % (rid, cover)
            )
        if not waiting and rid in baseline:
            out.append("%s: is on the waiting list but no longer waits for a row (full, dropped or rowed): remove it from the waiting list" % rid)
        src = r.get("source", "")
        if src not in own_guard and not is_external(src):
            hits(rid, src, r.get("anchor", ""))
        for a in r["altList"]:
            at = a.find("::")
            s, anc = (a[:at], a[at + 2:]) if at > 0 else ("", "")
            if not s or not anc:
                out.append('%s: alt "%s" is not <source>::<anchor>' % (rid, a))
            elif is_external(s) or s in own_guard:
                continue
            else:
                hits(rid, s, anc)
    for b in sorted(baseline):
        if b not in ids:
            out.append("the waiting list names %s, which is no census row: remove it" % b)
    for source, lines in items.items():
        if source in own_guard:
            continue
        for l in lines:
            if l not in covered.get(source, set()):
                out.append(
                    "%s holds an order with no census row: add its check, or its row (`python3 scripts/rule_census.py add --row <build row id>` adds a text row that names its build row): %s"
                    % (source, l[:90])
                )
    return out, covered


def counts(rows):
    c = {"full": 0, "part": 0, "text": 0, "drop": 0, "waiting": 0}
    for r in rows:
        cv = r.get("cover", "")
        if cv in ("full", "part", "text"):
            c[cv] += 1
        if r.get("enforce") == "drop":
            c["drop"] += 1
        if cv in ("part", "text") and r.get("enforce") != "drop" and not r.get("enforce_row"):
            c["waiting"] += 1
    return c


def counts_line(rows):
    c = counts(rows)
    return "rule census: %d rules: full %d, part %d, text %d (of those %d dropped); %d not fully enforced, %d of them wait for an enforcement row" % (
        len(rows), c["full"], c["part"], c["text"], c["drop"], c["part"] + c["text"] - c["drop"], c["waiting"])


# ---------------------------------------------------------------- reading the project
def repo_root(argv):
    if "--root" in argv:
        return os.path.realpath(argv[argv.index("--root") + 1])
    try:
        out = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=10)
        if out.returncode == 0 and out.stdout.strip():
            return os.path.realpath(out.stdout.strip())
    except (OSError, subprocess.SubprocessError):
        pass
    return os.path.realpath(os.getcwd())


def census_paths(root, cfg):
    return [os.path.join(root, f) for f in (cfg.get("census") or {}).get("files") or []]


def load_rows(paths):
    rows = []
    for p in paths:
        if os.path.exists(p):
            rows.extend(parse_table(p))
    return rows


def load_baseline(root, cfg):
    rel = (cfg.get("census") or {}).get("unrowedBaseline")
    if not rel:
        return set()
    p = os.path.join(root, rel)
    if not os.path.exists(p):
        return set()
    with open(p, encoding="utf8") as f:
        return {l.strip() for l in f.read().split("\n") if l.strip() and not l.startswith("#")}


def row_line(r):
    return "\t".join(str(r.get(c, "")) for c in COLUMNS)


def new_row(rid, source, line, enforce_row=""):
    rule = line if len(line) <= 100 else line[:97] + "..."
    return {"id": rid, "source": source, "anchor": line, "rule": rule, "cover": "text", "cover_by": "-", "note": "",
            "enforce": "todo", "enforce_row": enforce_row, "alt": "-"}


def next_id(rows, extra=0):
    nums = [int(m.group(1)) for r in rows for m in [re.match(r"^R(\d+)$", r["id"])] if m]
    return "R%03d" % (max(nums, default=0) + 1 + extra)


# ---------------------------------------------------------------- the commands
def cmd_check(root, cfg, enf):
    paths = census_paths(root, cfg)
    items = enf.repo_order_items(root, cfg)
    if paths and not any(os.path.exists(p) for p in paths):
        total = sum(len(v) for v in items.values())
        if not total:
            print("rule census: no rule source of this project holds an order (sources: %s); no census written, nothing to check" % ", ".join(s.get("id", "?") for s in enf.active_sources(cfg) if not s.get("root")))
            return 0
        rows = []
        for src, lines in items.items():
            for l in lines:
                rows.append(new_row(next_id(rows), src, l))
        os.makedirs(os.path.dirname(paths[0]), exist_ok=True)
        with open(paths[0], "w", encoding="utf8") as f:
            f.write(HEADER + "\n" + "\t".join(COLUMNS) + "\n" + "\n".join(row_line(r) for r in rows) + "\n")
        bl = (cfg.get("census") or {}).get("unrowedBaseline")
        if bl:
            os.makedirs(os.path.dirname(os.path.join(root, bl)), exist_ok=True)
            with open(os.path.join(root, bl), "w", encoding="utf8") as f:
                f.write(BASELINE_HEADER + "\n".join(r["id"] for r in rows) + "\n")
        print("rule census: first run: wrote %s with %d rules from %d rule sources, every rule marked `text` (kind `todo`); the waiting list holds all %d" % (
            os.path.relpath(paths[0], root), len(rows), len(items), len(rows)))
        print(counts_line(rows))
        print("Next: give each rule its check or its build row (`enforce_row`); the waiting list may only shrink.")
        return 0
    rows = load_rows(paths)
    row_id_re = re.compile("^" + cfg["rowIdPattern"] + "$")
    problems, _ = analyze(rows, items, set((cfg.get("census") or {}).get("ownGuard") or []),
                          lambda p: os.path.isfile(os.path.join(root, p)), load_baseline(root, cfg), row_id_re)
    print(counts_line(rows))
    for p in problems:
        print("rule census: " + p)
    if problems:
        print("rule census: %d problem(s)" % len(problems))
        return 1
    return 0


def cmd_count(root, cfg, enf):
    paths = census_paths(root, cfg)
    if paths and any(os.path.exists(p) for p in paths):
        rows = load_rows(paths)
        c = counts(rows)
        print("rule census: %d rules are not fully enforced (part %d, text %d, %d dropped excluded); %d of them wait for an enforcement row" % (
            c["part"] + c["text"] - c["drop"], c["part"], c["text"] - c["drop"], c["drop"], c["waiting"]))
        return 0
    items = enf.repo_order_items(root, cfg)
    total = sum(len(v) for v in items.values())
    if total:
        print("rule census: none yet; the rule sources hold %d rules and none has a check on record: run `python3 scripts/rule_census.py check` to write the first census" % total)
    else:
        print("rule census: no rule source of this project holds an order yet")
    return 0


def cmd_add(root, cfg, enf, argv):
    if "--row" not in argv or argv.index("--row") + 1 >= len(argv):
        print("rule_census: add needs --row <the build row id that will build the checks>", file=sys.stderr)
        return 2
    rid = argv[argv.index("--row") + 1]
    if not re.match("^" + cfg["rowIdPattern"] + "$", rid):
        print("rule_census: %s is not a row id (the pattern is %s)" % (rid, cfg["rowIdPattern"]), file=sys.stderr)
        return 2
    paths = census_paths(root, cfg)
    existing = [p for p in paths if os.path.exists(p)]
    if not existing:
        print("rule_census: no census yet: run `python3 scripts/rule_census.py check` first", file=sys.stderr)
        return 2
    rows = load_rows(paths)
    items = enf.repo_order_items(root, cfg)
    own = set((cfg.get("census") or {}).get("ownGuard") or [])
    _, covered = analyze(rows, items, own, lambda p: True, set(), re.compile(".*"))
    added = []
    for src, lines in items.items():
        if src in own:
            continue
        for l in lines:
            if l not in covered.get(src, set()):
                added.append(new_row(next_id(rows, len(added)), src, l, rid))
    if not added:
        print("rule census: every rule already has a row; nothing added")
        return 0
    with open(existing[0], "a", encoding="utf8") as f:
        f.write("\n".join(row_line(r) for r in added) + "\n")
    print("rule census: added %d text row(s) naming %s in %s" % (len(added), rid, os.path.relpath(existing[0], root)))
    return 0


def main(argv):
    enf = load_enforce()
    root = repo_root(argv)
    cfg = enf.load_config(root)
    cmd = next((a for a in argv if a in ("check", "count", "add")), "check")
    if "--items" in argv:
        json.dump(enf.repo_order_items(root, cfg), sys.stdout)
        sys.stdout.write("\n")
        return 0
    if cmd == "count":
        return cmd_count(root, cfg, enf)
    if cmd == "add":
        return cmd_add(root, cfg, enf, argv)
    return cmd_check(root, cfg, enf)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
    except Exception as e:  # `count` runs at every session start and must never fail it; `check` fails loud
        if "count" in sys.argv[1:]:
            print("rule census: count failed: %s" % e)
            sys.exit(0)
        print("rule census: failed: %s" % e, file=sys.stderr)
        sys.exit(2)
