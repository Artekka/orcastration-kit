#!/usr/bin/env python3
"""branch_ledger.py (orcastration-kit): the worker of scripts/branch-ledger.sh; usage and rules are there.

Every branch on origin that is not an ancestor of origin's default branch and not patch-equal to it carries exactly ONE state:
  merging    queued to merge (`set <branch> merging <who> <note>`)
  fix        a fix round, an owner and a date (`set <branch> fix <owner> <note>`)
  parked     waits on a ref (`set <branch> parked <ref> <note>`); with BRANCH_LEDGER_PARK_CHECK a closed ref is a DEFECT
  dropped    gone (`drop`, which logs the reason); a dropped branch is no longer on origin, so it is not listed
Tool and scratch refs are classed by name patterns and need no state.

Patch-equal ("landed"): every non-merge commit the branch has beyond main has a patch id that a main commit has (git cherry's
rule, so a cherry-pick counts; an empty commit has no work and counts as landed, as in git cherry), or the branch's whole diff
(merge base to tip) has the patch id of one main commit (a squash), or the branch holds merge commits only and its three-dot diff
against main is empty. Any git fault while deciding raises: no verdict is guessed (fail closed).

Speed: the patch ids of each branch tip are computed ONCE and cached by tip sha; main's patch ids are cached by main tip and
extended with only the new main commits on the next run.
"""
import json
import os
import re
import subprocess
import sys
import time

sys.dont_write_bytecode = True
HERE = os.environ.get("BRANCH_LEDGER_HERE") or os.path.dirname(os.path.realpath(__file__))
DAY = 86400
STALE_AFTER = DAY
MIN_REASON = 10
KEEP_PREFIX = "refs/kit-keep/dropped/"
# Built-in tool classes: branches whose work is evidence or plumbing, never meant to merge. A project adds its own in
# docs/orchestration/branch-ledger-classes.txt (one regex per line, searched in the branch name; "#" starts a comment).
DEFAULT_CLASSES = [
    r"(^|/)mutants?[0-9]*$|-mutant",      # mutant runs (falsify): red on purpose
    r"-falsification|falsify-",            # falsification records
    r"verdict",                            # verifier verdict records
    r"-(re)?read([-0-9a-z]*)?$",           # reader record branches
    r"-(probe|wip)$",                      # probes and scratch work, named so on purpose
]


def now():
    v = os.environ.get("BRANCH_LEDGER_NOW", "")
    return int(v) if v.isdigit() else int(time.time())


def state_dir():
    d = os.environ.get("BRANCH_LEDGER_DIR", "")
    if not d:
        raise RuntimeError("no state folder (the kit's state home could not be used)")
    return d


def ledger_file():
    return os.path.join(state_dir(), "ledger.tsv")


def drops_file():
    return os.path.join(state_dir(), "drops.tsv")


def cache_file():
    return os.path.join(state_dir(), "cache.json")


class Repo:
    def __init__(self, path):
        self.path = path
        self.main = self._main()
        self.main_name = self.main[len("refs/remotes/origin/"):]

    def git(self, *args, check=True):
        r = subprocess.run(["git", "-C", self.path, *args], capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if check and r.returncode != 0:
            raise RuntimeError("git %s: %s" % (" ".join(args[:3]), ((r.stderr or "").strip().splitlines() or [""])[0]))
        return r.stdout

    def ok(self, *args):
        return subprocess.run(["git", "-C", self.path, *args], capture_output=True, stdin=subprocess.DEVNULL).returncode == 0

    def _main(self):
        name = os.environ.get("BRANCH_LEDGER_MAIN", "")
        if name:
            return "refs/remotes/origin/" + name
        r = subprocess.run(["git", "-C", self.path, "symbolic-ref", "-q", "refs/remotes/origin/HEAD"], capture_output=True, text=True)
        ref = r.stdout.strip()
        return ref if r.returncode == 0 and ref.startswith("refs/remotes/origin/") else "refs/remotes/origin/main"


def find_repo():
    p = os.environ.get("BRANCH_LEDGER_REPO") or os.getcwd()
    r = subprocess.run(["git", "-C", p, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError("not a git checkout: %s" % p)
    repo = Repo(r.stdout.strip())
    if not repo.ok("rev-parse", "--verify", "-q", repo.main):
        raise RuntimeError("no %s (fetch first?)" % repo.main)
    return repo


def load_classes(repo):
    pats = [re.compile(p) for p in DEFAULT_CLASSES]
    f = os.path.join(repo.path, "docs", "orchestration", "branch-ledger-classes.txt")
    try:
        for ln in open(f, encoding="utf-8"):
            s = ln.split("#", 1)[0].strip()
            if s:
                pats.append(re.compile(s.split()[0]))
    except OSError:
        pass
    return pats


def read_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".%d.tmp" % os.getpid()
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f)
    os.replace(tmp, path)


def patch_ids(repo, log_args):
    """{commit: patch id} for the non-merge commits of `git log <log_args>` (git cherry's --stable hash). Fails closed."""
    p = subprocess.Popen(["git", "-C", repo.path, "log", "--no-merges", "-p", "--format=commit %H", *log_args],
                         stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
    q = subprocess.run(["git", "-C", repo.path, "patch-id", "--stable"], stdin=p.stdout, capture_output=True, text=True)
    p.stdout.close()
    if p.wait() != 0 or q.returncode != 0:
        raise RuntimeError("git log -p | git patch-id failed (exit %d, %d); no landed verdict this run" % (p.returncode, q.returncode))
    out = {}
    for ln in q.stdout.splitlines():
        pid, c = ln.split()
        out[c] = pid
    return out


def diff_patch_id(repo, base, tip):
    p = subprocess.Popen(["git", "-C", repo.path, "diff", base, tip], stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
    q = subprocess.run(["git", "-C", repo.path, "patch-id", "--stable"], stdin=p.stdout, capture_output=True, text=True)
    p.stdout.close()
    if p.wait() != 0 or q.returncode != 0:
        raise RuntimeError("git diff | git patch-id failed (exit %d, %d); no landed verdict this run" % (p.returncode, q.returncode))
    return q.stdout.split()[0] if q.stdout.strip() else ""


def off_main(repo):
    """[(branch, sha, tip epoch)] of origin branches that are not ancestors of main (HEAD and main left out)."""
    merged = set(repo.git("for-each-ref", "--merged", repo.main, "--format=%(refname)", "refs/remotes/origin").split())
    out = []
    for ln in repo.git("for-each-ref", "--format=%(refname)\t%(objectname)\t%(committerdate:unix)", "refs/remotes/origin").splitlines():
        ref, sha, t = ln.split("\t")
        b = ref[len("refs/remotes/origin/"):]
        if not b or b in ("HEAD", repo.main_name) or ref in merged:
            continue
        out.append((b, sha, int(t or 0)))
    return out


class Landed:
    """The patch-equal test, cached by tip (see the module docstring)."""

    def __init__(self, repo):
        self.repo = repo
        self.cache = read_json(cache_file())
        self.tips = self.cache.setdefault("tips", {})
        self.main_tip = repo.git("rev-parse", repo.main).strip()

    def no_pid(self, c):
        """'' (no work: landed, as in git cherry) ONLY when the commit changes nothing; else a value no main commit has."""
        r = subprocess.run(["git", "-C", self.repo.path, "diff-tree", "--quiet", "--root", "-r", c], stdin=subprocess.DEVNULL)
        if r.returncode == 0:
            return ""
        if r.returncode == 1:
            return "no-patch-id:" + c
        raise RuntimeError("git diff-tree %s failed (exit %d)" % (c[:10], r.returncode))

    def tip_info(self, sha):
        info = self.tips.get(sha)
        if info is None:
            base = self.repo.git("merge-base", self.repo.main, sha, check=False).strip()
            excl = ["^" + base] if base else []
            pids = patch_ids(self.repo, [sha, *excl])
            commits = self.repo.git("rev-list", "--no-merges", sha, *excl).split()
            dates = [int(x) for x in self.repo.git("log", "--no-walk=unsorted", "--format=%at", *commits).split()] if commits else []
            info = {"base": base, "pids": [pids.get(c) or self.no_pid(c) for c in commits],
                    "squash": diff_patch_id(self.repo, base, sha) if base else "",
                    "floor": min(dates) if dates else 0}
            self.tips[sha] = info
        return info

    def main_pids(self, floor):
        m = self.cache.get("main") or {}
        have = m.get("tip")
        ok = have and m.get("main") == self.repo.main and m.get("floor", 1 << 62) <= floor and \
            self.repo.ok("merge-base", "--is-ancestor", have, self.main_tip)
        if not ok:
            pids = set(patch_ids(self.repo, ["--since=%d" % max(floor - DAY, 0), self.repo.main]).values())
            m = {"main": self.repo.main, "tip": self.main_tip, "floor": floor, "pids": sorted(pids)}
        elif have != self.main_tip:
            pids = set(m["pids"]) | set(patch_ids(self.repo, [self.main_tip, "^" + have]).values())
            m = {"main": self.repo.main, "tip": self.main_tip, "floor": m["floor"], "pids": sorted(pids)}
        self.cache["main"] = m
        return set(m["pids"])

    def classify(self, shas, prune=True):
        """{sha: True when landed} for the given tips."""
        infos = {s: self.tip_info(s) for s in shas}
        floors = [i["floor"] for i in infos.values() if i["floor"]]
        main = self.main_pids(min(floors) if floors else now())
        out = {}
        for s, i in infos.items():
            if not i["pids"]:
                out[s] = self.repo.ok("diff", "--quiet", "%s...%s" % (self.repo.main, s))
            else:
                out[s] = all(not p or p in main for p in i["pids"]) or bool(i["squash"] and i["squash"] in main)
        if prune:  # keep only the tips still on origin, so the cache does not grow without end
            self.cache["tips"] = {s: self.tips[s] for s in shas if s in self.tips}
        write_json(cache_file(), self.cache)
        return out


def ledger_states():
    """{branch: (state, who, epoch, note)}: the newest line per branch wins."""
    out = {}
    try:
        for ln in open(ledger_file(), encoding="utf-8"):
            parts = ln.rstrip("\n").split("\t")
            if len(parts) == 5 and parts[3].isdigit():
                out[parts[0]] = (parts[1], parts[2], int(parts[3]), parts[4])
    except OSError:
        pass
    return out


def ref_status(ref):
    """'open' | 'closed' | 'unchecked:<why>' | '' (no check command)."""
    cmd = os.environ.get("BRANCH_LEDGER_PARK_CHECK", "")
    if not cmd:
        return ""
    try:
        r = subprocess.run([cmd, ref], capture_output=True, text=True, timeout=8, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired) as e:
        return "unchecked:%s" % e
    return {0: "open", 1: "closed"}.get(r.returncode, "unchecked:the check exited %d" % r.returncode)


def hours(s):
    return "%dh" % (s // 3600) if s >= 7200 else "%dm" % (s // 60)


def age(t):
    s = max(now() - t, 0)
    return "%dd" % (s // DAY) if s >= 2 * DAY else hours(s)


def evaluate(repo):
    """[(branch, sha, tip epoch, kind, problem or None, text)] for every off-main branch."""
    pats = load_classes(repo)
    rows = off_main(repo)
    tool = {b for b, _, _ in rows if any(p.search(b) for p in pats)}
    landed = Landed(repo).classify([s for b, s, _ in rows if b not in tool])
    states = ledger_states()
    out = []
    for b, s, t in rows:
        if b in tool:
            out.append((b, s, t, "tool", None, "tool"))
            continue
        if landed.get(s):
            out.append((b, s, t, "landed", None, "landed (patch-equal to main)"))
            continue
        led = states.get(b)
        if not led:
            out.append((b, s, t, "none", "NO STATE", "no state"))
            continue
        st, who, when, note = led
        if st == "parked":
            text = "parked on %s, set %s ago: %s" % (who, age(when), note)
            rs = ref_status(who)
            if rs.startswith("unchecked:"):
                out.append((b, s, t, "parked", "UNCHECKED", text + " · the ref could not be checked (%s)" % rs[10:]))
            elif rs == "closed":
                out.append((b, s, t, "parked", "DEFECT", text + " · the ref is closed"))
            else:
                out.append((b, s, t, "parked", None, text))
            continue
        label = "fix round by" if st == "fix" else "merging, set by"
        text = "%s %s, set %s ago: %s" % (label, who, age(when), note)
        out.append((b, s, t, st, "STALE" if now() - when > STALE_AFTER else None, text))
    return out


ORDER = {"DEFECT": 0, "UNCHECKED": 1, "STALE": 2, "NO STATE": 3}


def cmd_report(_args):
    try:
        rows = evaluate(find_repo())
    except Exception as e:  # the poll must never break: say it and exit 0
        print("branch-ledger: ERROR %s" % e)
        return 0
    probs = sorted((r for r in rows if r[4]), key=lambda r: (ORDER[r[4]], r[2], r[0]))
    cap = int(os.environ.get("BRANCH_LEDGER_MAX", "15") or 15)
    for b, s, t, kind, prob, text in probs[:cap]:
        detail = "" if prob == "NO STATE" else " · " + text
        print("ledger: %s: %s @ %s tip %s old%s" % (prob, b, s[:7], age(t), detail))

    def n(pred):
        return sum(1 for r in rows if pred(r))
    print("branch-ledger: %d off main · no state %d · stale %d · defect %d · unchecked %d · merging %d · fix %d · parked %d"
          " · tool %d · landed %d · shown %d" % (
              len(rows), n(lambda r: r[4] == "NO STATE"), n(lambda r: r[4] == "STALE"), n(lambda r: r[4] == "DEFECT"),
              n(lambda r: r[4] == "UNCHECKED"), n(lambda r: r[3] == "merging"), n(lambda r: r[3] == "fix"),
              n(lambda r: r[3] == "parked"), n(lambda r: r[3] == "tool"), n(lambda r: r[3] == "landed"), min(len(probs), cap)))
    return 0


def cmd_list(args):
    rows = evaluate(find_repo())
    only = "--stateless" in args
    for b, s, t, kind, prob, text in sorted(rows, key=lambda r: (r[2], r[0])):
        if only and kind != "none":
            continue
        print("%s %s %s %s%s" % (b, s[:7], age(t), text, " [%s]" % prob if prob else ""))
    return 0


def die(msg, code=2):
    print("branch-ledger: %s" % msg, file=sys.stderr)
    return code


def clean(s):
    return re.sub(r"[\t\r\n]+", " ", s).strip()


def append_ledger(lines):
    os.makedirs(state_dir(), exist_ok=True)
    with open(ledger_file(), "a", encoding="utf-8") as f:
        for b, st, who, note in lines:
            f.write("%s\t%s\t%s\t%d\t%s\n" % (b, st, clean(who), now(), clean(note)))


def check_parkable(ref):
    rs = ref_status(ref)
    if rs.startswith("unchecked:"):
        return die("%s could not be checked (%s)" % (ref, rs[10:]), 3)
    if rs == "closed":
        return die("%s is not open: park on an open ref" % ref, 3)
    return 0


def cmd_set(args):
    usage = "usage: branch-ledger.sh set <branch> fix|merging|parked <owner or ref> \"<note>\""
    if len(args) != 4 or not all(a.strip() for a in args):
        return die(usage)
    b, state, who, note = args
    if b == "--all-stateless":
        if state != "parked":
            return die("--all-stateless takes parked <ref> only (a fix round names its own owner per branch)")
        rc = check_parkable(who)
        if rc:
            return rc
        todo = [r[0] for r in evaluate(find_repo()) if r[3] == "none"]
        append_ledger([(x, "parked", who, note) for x in todo])
        print("branch-ledger: parked %d branches on %s" % (len(todo), clean(who)))
        return 0
    if state in ("dropped", "drop"):
        return die("to drop a branch, use drop <branch> \"<reason>\"")
    if state not in ("fix", "merging", "parked"):
        return die("state is fix, merging or parked, not %r" % state)
    repo = find_repo()
    if not repo.ok("rev-parse", "--verify", "-q", "refs/remotes/origin/" + b):
        return die("%s is not a branch on origin (fetch first?)" % b)
    if state == "parked":
        rc = check_parkable(who)
        if rc:
            return rc
    append_ledger([(b, state, who, note)])
    word = {"fix": "a fix round", "merging": "merging", "parked": "parked"}[state]
    print("branch-ledger: %s is %s (%s)" % (b, word, clean(who)))
    return 0


# ── drop ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
def say(msg):
    print("branch-ledger: %s" % msg)


def rev(repo, ref):
    return repo.git("rev-parse", "--verify", "-q", ref, check=False).strip()


def worktrees_of(repo, branch):
    out, path = [], None
    for ln in repo.git("worktree", "list", "--porcelain").splitlines():
        if ln.startswith("worktree "):
            path = ln[len("worktree "):]
        elif ln == "branch refs/heads/" + branch and path:
            out.append(path)
    return out


def lib_call(repo, fn, *args):
    lib = os.path.join(HERE, "lib-builder-worktree.sh")
    return subprocess.run(["bash", "-c", '. "$1"; shift; "$@"', "_", lib, fn, *args], cwd=repo.path,
                          capture_output=True, text=True, stdin=subprocess.DEVNULL)


def blocker(repo, path, branch):
    """The shared removal check; '' when the tree may go. A failure to run it keeps the tree."""
    r = lib_call(repo, "worktree_removal_blocker", path, branch, "", "detached")
    if r.returncode != 0:
        return "the removal check failed (exit %d)" % r.returncode
    return r.stdout.strip()


def plan(repo, branch, yes, landed_of):
    """(sha or '', [worktree paths], refusal or '')."""
    if branch in (repo.main_name, "HEAD"):
        return "", [], "%s (the default branch) is never dropped" % branch
    sha = rev(repo, "refs/remotes/origin/" + branch)
    loc = rev(repo, "refs/heads/" + branch)
    if not sha and not loc:
        return "", [], "no branch %s on origin or here" % branch
    tip = sha or loc
    if loc and sha and loc != sha and not repo.ok("merge-base", "--is-ancestor", loc, sha):
        return sha, [], "local %s has commits origin lacks (%s): push or drop them by hand" % (branch, loc[:7])
    if not repo.ok("merge-base", "--is-ancestor", tip, repo.main) and not yes:
        t = int(repo.git("log", "-1", "--format=%ct", tip).strip() or 0)
        if now() - t < STALE_AFTER and not landed_of(tip):
            return sha, [], "%s has work main lacks and its tip is younger than 24 h (%s): add --yes to drop it anyway" % (
                branch, age(t))
    trees = worktrees_of(repo, branch)
    for p in trees:
        why = blocker(repo, p, branch)
        if why:
            return sha, trees, "worktree %s keeps it: %s" % (p, why)
    return sha, trees, ""


def keep_ref(repo, branch, sha):
    ref = KEEP_PREFIX + branch
    have = rev(repo, ref)
    if have and have != sha:
        ref = "%s-%s" % (ref, sha[:8])
    repo.git("update-ref", ref, sha, check=False)
    return ref if rev(repo, ref) == sha else ""  # read back: a write that did not land keeps the branch


def log_drop(branch, sha, ref, reason):
    os.makedirs(state_dir(), exist_ok=True)
    with open(drops_file(), "a", encoding="utf-8") as f:
        f.write("%d\t%s\t%s\t%s\t%s\n" % (int(time.time()), branch, sha, ref, clean(reason)))


def apply_one(repo, branch, sha, trees, reason):
    tip = sha or rev(repo, "refs/heads/" + branch)
    ref = keep_ref(repo, branch, tip)
    if not ref:
        say("could not write a keep ref for %s; nothing deleted" % branch)
        return 1
    log_drop(branch, tip, ref, reason)
    if sha:
        r = subprocess.run(["git", "-C", repo.path, "push", "-q", "--force-with-lease=refs/heads/%s:%s" % (branch, sha),
                            "origin", ":refs/heads/" + branch], capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if r.returncode != 0:
            log_drop(branch, tip, "-", "FAILED: origin refused the delete")
            say("origin refused the delete of %s (it moved since the fetch?): %s" % (
                branch, (r.stderr.strip().splitlines() or [""])[-1]))
            return 1
        repo.git("update-ref", "-d", "refs/remotes/origin/" + branch, sha, check=False)
        say("deleted origin/%s @ %s" % (branch, sha[:7]))
    for p in trees:
        r = lib_call(repo, "worktree_remove_clean", p)
        if r.returncode != 0:
            say("could not remove worktree %s: %s" % (p, r.stderr.strip()))
            return 1
        say("removed worktree %s" % p)
    if rev(repo, "refs/heads/" + branch):
        # -D is safe here: the keep ref holds the tip, and plan() refused a local branch with commits origin lacks.
        r = subprocess.run(["git", "-C", repo.path, "branch", "-q", "-D", branch], capture_output=True, text=True)
        if r.returncode != 0:
            say("could not delete local branch %s: %s" % (branch, r.stderr.strip()))
            return 1
        say("deleted local branch %s" % branch)
    say("undo: git push origin %s:refs/heads/%s" % (ref, branch))
    return 0


def cmd_drop(args):
    flags = {a for a in args if a in ("--apply", "--yes")}
    rest = [a for a in args if a not in flags]
    usage = 'usage: drop <branch> "<reason>" [--apply] [--yes] | drop --class landed|tool "<reason>" [--apply] [--yes]'
    cls = None
    if rest[:1] == ["--class"]:
        if len(rest) != 3:
            return die(usage)
        cls, reason = rest[1], rest[2]
        if cls not in ("landed", "tool"):
            return die("class is landed or tool, not %r" % cls)
    elif len(rest) == 2:
        branch, reason = rest
    else:
        return die(usage)
    if len(reason.strip()) < MIN_REASON:
        return die("give a reason of at least %d characters (it is the log's only record of why)" % MIN_REASON)
    apply, yes = "--apply" in flags, "--yes" in flags
    repo = find_repo()
    land = Landed(repo)

    def landed_of(sha):
        return land.classify([sha], prune=False).get(sha, False)
    branches = [r[0] for r in evaluate(repo) if r[3] == cls] if cls else [branch]
    code, refused = 0, False
    for b in branches:
        sha, trees, refusal = plan(repo, b, yes, landed_of)
        if refusal:
            say("refused: %s" % refusal)
            refused = True
            continue
        if not apply:
            if sha:
                say("would delete origin/%s @ %s" % (b, sha[:7]))
            for p in trees:
                say("would remove worktree %s" % p)
            if rev(repo, "refs/heads/" + b):
                say("would delete local branch %s" % b)
            continue
        if apply_one(repo, b, sha, trees, reason) != 0:
            code = 1
    if not apply:
        say("dry run: nothing deleted (%d branch%s); add --apply" % (len(branches), "" if len(branches) == 1 else "es"))
    return code or (3 if refused else 0)


def main(argv):
    cmds = {"report": cmd_report, "list": cmd_list, "set": cmd_set, "drop": cmd_drop}
    if not argv or argv[0] not in cmds:
        return die("usage: branch-ledger.sh report | list [--stateless] | set ... | drop <branch> \"<reason>\" [--apply] [--yes]")
    try:
        return cmds[argv[0]](argv[1:])
    except RuntimeError as e:
        return die(str(e))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
