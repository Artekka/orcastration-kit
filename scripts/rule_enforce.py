"""rule_enforce (orcastration-kit): the logic of "a rule needs its check". Used by the PreToolUse hook
hooks/rule-needs-check-guard.py (one write at a time) and by scripts/rule_census.py (the whole project, the census).

THE RULE. A write that ADDS an order (must, never, always, only, do not, don't, "no <noun> without") to a rule source (the
project's CLAUDE.md, its rules folder, a skill, a handover or take file, a memory file of kind feedback) is REFUSED unless the same
write names the check that will enforce it: `enforced by: <path>` (every listed path is a file that exists, under a folder the
config names, by default scripts/ tests/ hooks/) or `enforcement row: <id>` (the row is on the project's board, or has a brief; a
project with no board passes by the id pattern alone, so a task or issue id such as ABC-12 or #34 is enough). Text that holds no
order passes. Without a check the rule is a wish; this is how the kit stops a project from writing rules that nothing holds.

ONE CONFIG. Nothing project-specific lives in this file. Every value that differs between projects (which files hold rules, the
order words, the tag labels, the row id pattern, where the board is, where the memory folder is, which sources are off) comes from
ONE optional file, docs/orchestration/rule-checks.config.json (override: $RULE_CHECKS_CONFIG). The built-in DEFAULTS below fit a
project that has only a CLAUDE.md and Claude Code's memory folder. A key the file leaves out keeps its default; a broken file
means all defaults. `sourcesOff` is a list of source ids that are not judged at all (for example ["memory"]).

HOW A CALL IS JUDGED (judge)
  1. The target path is matched against the sources (include/exclude globs relative to the repo root, to the source's own root
     such as $KIT_SCRATCH, or to a memory folder for type "memory"). No match, or a source that is off = not judged.
  2. The file as it will be after the write is compared with the file as it is now: a line that is in the new text and not in the
     old (as a multiset) is ADDED. A reworded order is added. Headings, fenced code and a leading frontmatter block are not judged.
  3. An added line is an ORDER when it matches orderRegex (after the quoted words that follow an owner name are removed); in a
     "linePrefix" source a line that starts with a prefix is an order with no order word needed.
  4. No order added = pass. A reworded order passes only when it differs from a removed order line by case, punctuation or
     spacing. Else the added text must hold a valid tag, else the write is refused.
STATED LIMITS: a write by Bash (cat >>, sed -i, a heredoc) is not seen; one valid tag covers every order of the same write (a
reader checks that the tag fits the orders); a tag proves a file exists, not that it enforces the rule; memory files live outside
the repo, so the census (a repo file) cannot list them: the hook sees them by path. FAIL OPEN: any crash or bad input passes.
"""
import json
import os
import re
import sys

sys.dont_write_bytecode = True

CONFIG_REL = os.path.join("docs", "orchestration", "rule-checks.config.json")
HANDOVER_GLOBS = ["**/handover*.md", "**/handover*.txt", "**/HANDOVER*.md", "**/HANDOVER*.txt", "**/take-*.md", "**/take-*.txt"]
LABEL_PREFIXES = ["RULE:", "RULES:", "RULES THAT WIN", "SEAT RULING", "SEAT RULINGS"]
DEFAULTS = {
    "orderRegex": r"\b(must|never|always|only|do not|don['\u2019]t)\b|\bno\s+\w+(\s+\w+){0,2}\s+without\b",
    "quotePattern": "[\"\u201c][^\"\u201d]*[\"\u201d]",
    "ownerNames": [],
    "enforcedByLabels": ["enforced by:"],
    "enforcedByRoots": ["scripts/", "tests/", "test/", "hooks/", ".claude/hooks/", ".github/workflows/", "tools/"],
    "rowLabels": ["enforcement row:"],
    "rowIdPattern": r"(?:[A-Z][A-Za-z0-9]*-\d+[a-z]?(?:-\d+[a-z]?)*|#\d+)",
    "rowSearch": {"files": ["docs/orchestration/AGENT_BOARD.md"], "briefDirs": ["docs/orchestration/briefs"], "briefSuffix": ".md"},
    "rootDefaults": {"KIT_SCRATCH": "~/.orcastration-kit/scratch"},
    "memoryDir": [],
    "sourcesOff": [],
    "sources": [
        {"id": "project-rules", "type": "markdown", "include": ["CLAUDE.md"]},
        {"id": "rule-docs", "type": "markdown", "include": ["docs/rules/*.md"], "exclude": ["docs/rules/*_20[0-9][0-9]-[0-9][0-9]-[0-9][0-9].md"]},
        {"id": "skills", "type": "markdown", "include": [".claude/skills/*/SKILL.md"]},
        {"id": "handover", "type": "linePrefix", "include": HANDOVER_GLOBS, "prefixes": LABEL_PREFIXES},
        {"id": "take", "type": "linePrefix", "root": "$KIT_SCRATCH", "include": HANDOVER_GLOBS, "prefixes": LABEL_PREFIXES},
        {"id": "memory", "type": "memory", "include": ["feedback_*.md"]},
    ],
    "census": {
        "files": ["docs/orchestration/RULE_CHECKS.tsv"],
        "unrowedBaseline": "docs/orchestration/rule-unrowed-baseline.txt",
        "ownGuard": [],
    },
    "refusal": "a rule needs its check: build the hook or check first, or name the row that will build it",
}


# ---------------------------------------------------------------- paths and config
def find_root(path):
    """The repo root of a path: the nearest parent that holds .git (a dir, or a file for a worktree). None when there is none."""
    d = os.path.dirname(os.path.abspath(path)) if not os.path.isdir(path) else os.path.abspath(path)
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            return d
        up = os.path.dirname(d)
        if up == d:
            return None
        d = up


def main_root(root):
    """The main checkout of a worktree root (.git is a file 'gitdir: <main>/.git/worktrees/<name>'); the root itself otherwise."""
    g = os.path.join(root, ".git")
    if os.path.isfile(g):
        try:
            with open(g, encoding="utf8") as f:
                m = re.match(r"gitdir:\s*(.+)", f.read().strip())
            if m:
                gd = os.path.realpath(os.path.join(root, m.group(1).strip()))
                cand = os.path.dirname(os.path.dirname(os.path.dirname(gd)))
                if os.path.isdir(cand):
                    return cand
        except OSError:
            pass
    return root


def load_config(root):
    """The config dict: the file, with the built-in DEFAULTS under every key it leaves out. A missing or broken file = DEFAULTS."""
    candidates = []
    env = os.environ.get("RULE_CHECKS_CONFIG")
    if env:
        candidates.append(env)
    if root:
        candidates.append(os.path.join(root, CONFIG_REL))
        mr = main_root(root)
        if mr != root:
            candidates.append(os.path.join(mr, CONFIG_REL))
    for p in candidates:
        try:
            with open(p, encoding="utf8") as f:
                data = json.load(f)
            if isinstance(data, dict):
                merged = dict(DEFAULTS)
                merged.update(data)
                return merged
        except (OSError, ValueError):
            continue
    return dict(DEFAULTS)


def active_sources(cfg):
    off = set(cfg.get("sourcesOff") or [])
    return [s for s in cfg.get("sources") or [] if isinstance(s, dict) and s.get("id") not in off]


def glob_to_re(pat):
    """A glob as a regex: ** = any characters including /, * = any but /, ? = one but /, [..] a class."""
    out, i = [], 0
    while i < len(pat):
        c = pat[i]
        if pat.startswith("**/", i):
            out.append("(?:.*/)?")
            i += 3
        elif pat.startswith("**", i):
            out.append(".*")
            i += 2
        elif c == "*":
            out.append("[^/]*")
            i += 1
        elif c == "?":
            out.append("[^/]")
            i += 1
        elif c == "[":
            j = pat.find("]", i + 1)
            if j == -1:
                out.append(re.escape(c))
                i += 1
            else:
                out.append("[" + pat[i + 1:j] + "]")
                i = j + 1
        else:
            out.append(re.escape(c))
            i += 1
    return re.compile("^" + "".join(out) + "$")


def _globs(rel, patterns):
    return any(glob_to_re(p).match(rel) for p in patterns or [])


def _expand_root(spec_root, cfg):
    """A source root such as "$KIT_SCRATCH": the env var, else the config's rootDefaults (with ~ expanded)."""
    def sub(m):
        name = m.group(1)
        val = os.environ.get(name) or (cfg.get("rootDefaults") or {}).get(name) or ""
        return os.path.expanduser(val)
    out = re.sub(r"\$(\w+)", sub, spec_root)
    return os.path.realpath(out) if out else None


def project_slug(path):
    """Claude Code's name for a project folder under <config>/projects: every character that is not a letter or digit becomes '-'."""
    return re.sub(r"[^A-Za-z0-9]", "-", path)


def auto_memory_dirs(repo, cfgdir):
    """The `autoMemoryDirectory` of Claude Code's settings: the project's .claude/settings.local.json and settings.json (repo root
    and main checkout) and the user settings in the config dir. `~` is expanded; a path that is still relative after that is
    ignored (it would mean a folder under whatever the cwd is). A missing or broken file is skipped."""
    files = []
    for r in (repo, main_root(repo) if repo else None):
        if r:
            files += [os.path.join(r, ".claude", "settings.local.json"), os.path.join(r, ".claude", "settings.json")]
    files.append(os.path.join(cfgdir, "settings.json"))
    out = []
    for p in files:
        try:
            with open(p, encoding="utf8") as f:
                val = json.load(f).get("autoMemoryDirectory")
        except (OSError, ValueError, AttributeError):
            continue
        if isinstance(val, str) and val:
            d = os.path.expanduser(val)
            if os.path.isabs(d):
                out.append(d)
    return out


def memory_dirs(repo, cfg):
    """The memory folders of this project (realpath): $MEMORY_DIR (path separator between several), the config's memoryDir (a path
    or a list), Claude Code's `autoMemoryDirectory` setting (auto_memory_dirs), and Claude Code's own folder
    <config dir>/projects/<slug of the project path>/memory for the repo root and the main checkout. The folders need not exist
    yet."""
    vals = []
    env = os.environ.get("MEMORY_DIR")
    if env:
        vals += [v for v in env.split(os.pathsep) if v]
    conf = cfg.get("memoryDir")
    vals += [conf] if isinstance(conf, str) and conf else [v for v in (conf or []) if isinstance(v, str) and v]
    cfgdir = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    vals += auto_memory_dirs(repo, cfgdir)
    for r in (repo, main_root(repo) if repo else None):
        if r:
            vals.append(os.path.join(cfgdir, "projects", project_slug(os.path.realpath(r)), "memory"))
    out = []
    for v in vals:
        d = os.path.realpath(os.path.expanduser(v))
        if d not in out:
            out.append(d)
    return out


def frontmatter_kind(text):
    """The `type:` of a leading --- frontmatter block (top level or under metadata:), lowercased; '' when there is none."""
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        return ""
    for ln in lines[1:]:
        if ln.strip() == "---":
            break
        m = re.match(r"^\s*type:\s*['\"]?([A-Za-z]+)", ln)
        if m:
            return m.group(1).lower()
    return ""


def match_source(abs_path, cfg, cwd=None, texts=()):
    """(source dict, path relative to its root, repo root or None) for a rule-source path, else None. `texts` are the file as it is
    and as it will be: a memory file whose name is not in the source's include list still counts when its frontmatter says
    `type: feedback`."""
    real = os.path.realpath(abs_path)
    repo = find_root(real if os.path.exists(real) else abs_path) or (find_root(cwd) if cwd else None)
    for src in active_sources(cfg):
        typ = src.get("type")
        if typ == "memory":
            base = os.path.basename(real)
            if base == "MEMORY.md" or os.path.dirname(real) not in memory_dirs(repo, cfg):
                continue
            if _globs(base, src.get("include")) or any(frontmatter_kind(t) == "feedback" for t in texts):
                return src, base, repo
            continue
        base = None
        if src.get("root"):
            base = _expand_root(src["root"], cfg)
        elif repo:
            base = os.path.realpath(repo)
        if not base:
            continue
        prefix = base.rstrip("/") + "/"
        if not real.startswith(prefix):
            continue
        rel = real[len(prefix):]
        if _globs(rel, src.get("include")) and not _globs(rel, src.get("exclude")):
            return src, rel, repo
    return None


# ---------------------------------------------------------------- the added orders
def strip_owner_quotes(line, cfg):
    """Remove quoted words that follow an owner's name ('Sam 12-30: "never ask twice"'): they are the owner's, not an order of ours."""
    names = cfg.get("ownerNames") or []
    if not names:
        return line
    m = re.search(r"\b(" + "|".join(re.escape(n) for n in names) + r")\b", line, re.I)
    if not m:
        return line
    return line[: m.end()] + re.sub(cfg["quotePattern"], "", line[m.end():])


def _body_start(lines):
    """Index of the first line after a leading --- frontmatter block (0 when there is none)."""
    if lines and lines[0].strip() == "---":
        for j in range(1, len(lines)):
            if lines[j].strip() == "---":
                return j + 1
    return 0


def new_text(tool, ti, current):
    """The file text as it will be after the call; None when it cannot be told (the call itself would fail)."""
    if tool == "Write":
        c = ti.get("content")
        return c if isinstance(c, str) else None
    edits = [ti] if tool == "Edit" else [e for e in (ti.get("edits") or []) if isinstance(e, dict)]
    text = current
    for e in edits:
        old, new = e.get("old_string"), e.get("new_string")
        if not (isinstance(old, str) and isinstance(new, str)) or old == "":
            return None
        n = text.count(old)
        if n == 0 or (n > 1 and e.get("replace_all") is not True):
            return None
        text = text.replace(old, new) if e.get("replace_all") is True else text.replace(old, new, 1)
    return text


def added_lines(pre, post, judge_frontmatter=False):
    """(line, fenced, in_frontmatter) for every line of post that is not in pre (multiset difference), in order."""
    have = {}
    for ln in pre.split("\n"):
        k = ln.rstrip()
        have[k] = have.get(k, 0) + 1
    plines = post.split("\n")
    fm_end = 0 if judge_frontmatter else _body_start(plines)
    out, fenced = [], False
    for i, raw in enumerate(plines):
        ln = raw.rstrip()
        if ln.startswith("```"):
            fenced = not fenced
            continue
        if have.get(ln, 0) > 0:
            have[ln] -= 1
            continue
        out.append((ln, fenced, i < fm_end))
    return out


def find_orders(added, src, cfg):
    """The added lines that are orders of this source type."""
    order = re.compile(cfg["orderRegex"], re.I)
    typ = src.get("type")
    prefixes = list(src.get("prefixes") or [])
    out = []
    for ln, fenced, in_fm in added:
        s = ln.strip()
        if not s or fenced or in_fm:
            continue
        if typ in ("markdown", "memory"):
            if s.startswith("#"):
                continue
            if order.search(strip_owner_quotes(s, cfg)):
                out.append(s)
        elif typ == "paragraphPrefix":
            if any(s.startswith(p) for p in prefixes) and order.search(strip_owner_quotes(s, cfg)):
                out.append(s)
        elif typ == "linePrefix":
            if any(s.startswith(p) for p in prefixes):
                out.append(s)
        elif typ == "lineMarker":
            # a note line holds its marker later in the line (a time, a name, then "RULE: ..."); markers are labels, and the
            # owner's quoted words are not ours
            line = strip_owner_quotes(s, cfg)
            if any(re.search(m, line) for m in (src.get("markers") or [])):
                out.append(s)
    return out


# ---------------------------------------------------------------- the tags
_PATHISH = re.compile(r"/|\.[A-Za-z0-9]{1,5}$")


def _label_tails(text, labels):
    for ln in text.split("\n"):
        low = ln.lower()
        for lab in labels:
            i = low.find(lab.lower())
            while i != -1:
                yield ln[i + len(lab):]
                i = low.find(lab.lower(), i + 1)


def _clean_token(t):
    t = re.sub(r"^[`'\"(\[<{]+|[`'\"()\]>}.,;:]+$", "", t.strip())
    t = re.sub(r"#.*$", "", t)
    t = re.sub(r"::.*$", "", t)
    t = re.sub(r":\d+(-\d+)?$", "", t)
    return t


def parse_enforced_by(text, cfg):
    """[(paths, raw tail)] for every `enforced by:` tag of the text. paths = the leading path-like tokens after the label."""
    out = []
    for tail in _label_tails(text, cfg.get("enforcedByLabels") or []):
        paths = []
        for tok in re.split(r"[,;\s]+", tail.strip()):
            if not tok:
                continue
            raw = tok.strip().strip("`'\"()[]{}.,;")
            if not _PATHISH.search(raw.split("#")[0].split("::")[0]):
                break
            paths.append(_clean_token(tok))
        out.append((paths, tail.strip()[:80]))
    return out


def path_exists(p, roots, cfg=None):
    """A tag path is valid when it is a FILE of the repo under one of the config's enforcedByRoots (default scripts/, tests/, hooks/
    and the like: a hook, a test or a script). './', '..', an absolute path, a directory, a doc and CLAUDE.md are refused."""
    if not p or "<" in p or ">" in p or "*" in p or os.path.isabs(p) or p.startswith("./") or ".." in p.split("/"):
        return False
    allowed = (cfg or DEFAULTS).get("enforcedByRoots") or DEFAULTS["enforcedByRoots"]
    if not any(p.startswith(a) for a in allowed):
        return False
    return any(r and os.path.isfile(os.path.join(r, p)) for r in roots)


def board_exists(cfg, roots):
    """True when the project has a board at all: a configured board file, or a configured brief folder, exists in a root."""
    rs = cfg.get("rowSearch") or {}
    for r in roots:
        if not r:
            continue
        if any(os.path.isfile(os.path.join(r, f)) for f in rs.get("files") or []):
            return True
        if any(os.path.isdir(os.path.join(r, d)) for d in rs.get("briefDirs") or []):
            return True
    return False


def row_on_board(row, cfg, roots):
    rs = cfg.get("rowSearch") or {}
    pat = re.compile(r"(?<![A-Za-z0-9-])" + re.escape(row) + r"(?![A-Za-z0-9-])")
    for r in roots:
        if not r:
            continue
        for f in rs.get("files") or []:
            try:
                with open(os.path.join(r, f), encoding="utf8", errors="replace") as fh:
                    if pat.search(fh.read()):
                        return True
            except OSError:
                pass
        for d in rs.get("briefDirs") or []:
            if os.path.exists(os.path.join(r, d, row + (rs.get("briefSuffix") or ".md"))):
                return True
    return False


def check_tags(added_text, cfg, roots):
    """(ok, why). ok when at least one tag of the text is valid; why says what was wrong with the tags present ('' = none present)."""
    problems = []
    for paths, tail in parse_enforced_by(added_text, cfg):
        if not paths:
            problems.append("`enforced by:` names no path")
            continue
        missing = [p for p in paths if not path_exists(p, roots, cfg)]
        if not missing:
            return True, ""
        problems.append("`enforced by:` names %s, which does not exist (a file under %s)" % (
            ", ".join(missing), " ".join((cfg.get("enforcedByRoots") or DEFAULTS["enforcedByRoots"])[:3])))
    idpat = re.compile(cfg["rowIdPattern"])
    no_board = not board_exists(cfg, roots)
    for tail in _label_tails(added_text, cfg.get("rowLabels") or []):
        m = idpat.search(tail)
        if not m:
            problems.append("`enforcement row:` names no row id")
            continue
        if no_board or row_on_board(m.group(0), cfg, roots):  # a project with no board accepts an id of the right shape
            return True, ""
        problems.append("row %s is not on the board" % m.group(0))
    return False, "; ".join(problems)


# ---------------------------------------------------------------- the census view (rule_census.py)
PRUNE_DIRS = {".git", "node_modules", ".worktrees", ".work", "dist", "build", ".next", "coverage", "__pycache__"}


def repo_order_items(root, cfg):
    """{repo-relative path: [distinct order lines]} for every in-repo rule source file (a source with no root of its own), as the
    hook would judge a brand-new file. Tabs become spaces so a line can sit in a TSV cell. Sources in config census.ownGuard (a
    list of paths) are left out."""
    own = set((cfg.get("census") or {}).get("ownGuard") or [])
    srcs = [s for s in active_sources(cfg) if s.get("type") in ("markdown", "linePrefix", "paragraphPrefix", "lineMarker") and not s.get("root")]
    out = {}
    for d, dirs, files in os.walk(root):
        dirs[:] = sorted(x for x in dirs if x not in PRUNE_DIRS)
        for fn in sorted(files):
            full = os.path.join(d, fn)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            if rel in own:
                continue
            for src in srcs:
                if _globs(rel, src.get("include")) and not _globs(rel, src.get("exclude")):
                    try:
                        with open(full, encoding="utf8") as f:
                            text = f.read()
                    except (OSError, UnicodeDecodeError):
                        break
                    seen, lines = set(), []
                    for ln in find_orders(added_lines("", text), src, cfg):
                        ln = ln.replace("\t", " ")
                        if ln not in seen:
                            seen.add(ln)
                            lines.append(ln)
                    if lines:
                        out[rel] = lines
                    break
    return out


# ---------------------------------------------------------------- a rewording is not a new rule
def order_sentences(line, cfg):
    order = re.compile(cfg["orderRegex"], re.I)
    return sum(1 for part in re.split(r"(?<=[.;!?])\s+", strip_owner_quotes(line, cfg)) if order.search(part))


def reword_key(line):
    """The line lowercased, with punctuation dropped and whitespace runs made one space: a case or punctuation fix keeps the key,
    any changed letter does not ("orchestator" to "orchestrator", "should" to "shouldn't"). A mark with a digit beside it is part of
    a number and stays ("1.5" is not "15", "1-5" is not "15", "-5" is not "5")."""
    return " ".join(re.sub(r"(?<!\d)[^\w\s](?!\d)", "", line.lower()).split())


def only_rewords(added_orders, removed_orders, cfg):
    """True when every added order line equals its OWN removed order line after reword_key (each removed line is used once) and
    holds no more order sentences than it (a period that splits one order into two is a packed line). A reword with no tag is a
    case or punctuation fix only; every other change to an order line, a one-letter typo included, needs its tag."""
    pool = list(removed_orders)
    for o in added_orders:
        key = reword_key(o)
        hit = next(
            (i for i, r in enumerate(pool) if reword_key(r) == key and order_sentences(o, cfg) <= order_sentences(r, cfg)),
            None,
        )
        if hit is None:
            return False
        pool.pop(hit)
    return bool(added_orders)


# ---------------------------------------------------------------- one tool call
FILE_TOOLS = ("Write", "Edit", "MultiEdit")


def judge(hook):
    """The refusal line for this hook input, or None when the call passes."""
    if not isinstance(hook, dict) or hook.get("tool_name") not in FILE_TOOLS:
        return None
    tool = hook["tool_name"]
    ti = hook.get("tool_input") or {}
    path = ti.get("file_path")
    if not isinstance(path, str) or not path:
        return None
    cwd = hook.get("cwd") if isinstance(hook.get("cwd"), str) else None
    if not os.path.isabs(path):
        path = os.path.join(cwd or os.getcwd(), path)
    probe_root = find_root(path) or (find_root(cwd) if cwd else None)
    cfg = load_config(probe_root or (find_root(cwd) if cwd else None))
    try:
        with open(path, encoding="utf8") as f:
            current = f.read()
    except (OSError, UnicodeDecodeError):
        current = ""
    post = new_text(tool, ti, current)
    if post is None:
        return None
    hit = match_source(path, cfg, cwd, texts=(current, post))
    if not hit:
        return None
    src, rel, repo = hit
    added = added_lines(current, post, judge_frontmatter=False)
    orders = find_orders(added, src, cfg)
    if not orders:
        return None
    # an order that only changes the case or punctuation of an existing order needs no new check: each added order line must
    # equal (reword_key) ONE removed order line (used once), with no more order sentences than that line had
    if only_rewords(orders, find_orders(added_lines(post, current), src, cfg), cfg):
        return None
    added_text = "\n".join(a[0] for a in added if not a[1])  # a tag inside a code fence does not count
    cwd_root = find_root(cwd) if cwd else None
    roots = []
    for r in (repo, main_root(repo) if repo else None, cwd_root, main_root(cwd_root) if cwd_root else None):
        if r and r not in roots:
            roots.append(r)
    ok, why = check_tags(added_text, cfg, roots)
    if ok:
        return None
    return (
        'rule-needs-check-guard: REFUSED, this write adds an order to %s (%s: "%s")%s. %s. Add `%s <path of a hook, test or '
        "script that exists>` or `%s <a row id>` to the same write."
        % (
            src.get("id", "a rule source"),
            rel,
            orders[0][:70],
            (" and its check tag is no good: " + why) if why else " and holds no check tag",
            cfg.get("refusal") or DEFAULTS["refusal"],
            (cfg.get("enforcedByLabels") or ["enforced by:"])[0],
            (cfg.get("rowLabels") or ["enforcement row:"])[0],
        )
    )
