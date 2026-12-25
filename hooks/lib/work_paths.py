"""work_paths: where a project keeps its OWN work (orcastration-kit); the Python twin of scripts/lib-work.sh.

Same layout, same rules, same answers and same messages as `bash scripts/work-path.sh` (tests/work-paths.test.sh runs both over one
table and compares stdout, stderr and the exit status). A hook loads it by path (python3 -I keeps its folder off sys.path):
    spec = importlib.util.spec_from_file_location("work_paths", os.path.join(HERE, "lib", "work_paths.py"))

    <root>/trees/rows/<row>/<session>[-kind]   trees/trains/<n>   trees/cloud/<row>-<kind>   trees/export   trees/nightly
    <root>/rows/<row>[/<file>]   <root>/seat/<ref>   <root>/logs[/<date>]   <root>/archive/<yyyy-mm>

<root> = the MAIN checkout (git's common dir, the same from a linked tree) + `work_root:` of docs/orchestration/ORCHESTRATION.md
(default `.work`); env KIT_WORK_ROOT first. Nothing here makes a folder except `make_dir` (the command's --make flag). Used by no
hook yet (work folder row, R1). Errors raise WorkPathError(status, line): status 64 = refused name, length or bad call; 1 = no git repo.
"""
import os
import re
import subprocess
import sys

USAGE = ("usage: work-path.sh [--make|--find] --root | tree row <row> <session> [kind] | tree train <n> | tree cloud <row> <kind> | "
         "tree export | tree nightly | row <row> [file] | seat <ref> | logs [date] | archive <yyyy-mm>")
CAP = 200
GIT_TIMEOUT_S = 5  # a git that hangs gives "no repository" (None) instead of holding a hook


class WorkPathError(Exception):
    def __init__(self, status, line):
        super().__init__(line)
        self.status = status
        self.line = line


def _usage():
    return WorkPathError(64, USAGE)


def escape_name(n):
    """A name as one safe printable piece for a message: bytes 0x20 to 0x7E stay (a backslash does not), every other byte becomes
    \\xNN (two upper-case hex digits), so a newline or an escape byte never reaches the terminal raw. The shell twin does the same."""
    return "".join(chr(b) if 0x20 <= b <= 0x7E and b != 0x5C else "\\x%02X" % b for b in os.fsencode(n))


def check_name(n):
    """One path part: refused when empty, '.', holding '..' or a slash, holding any byte outside printable ASCII (0x21 to 0x7E), or
    starting with '-'. Judged on the BYTES (os.fsencode round-trips an undecodable byte), so it never depends on the locale."""
    why = ""
    if n == "":
        why = "empty"
    elif n == ".":
        why = "is '.'"
    elif ".." in n:
        why = "holds '..'"
    elif "/" in n:
        why = "holds a slash"
    elif any(not 0x21 <= b <= 0x7E for b in os.fsencode(n)):
        why = "holds a byte outside printable ASCII (white space, control and non-ASCII bytes are refused)"
    elif n.startswith("-"):
        why = "starts with '-'"
    if why:
        raise WorkPathError(64, "refused name '%s': %s" % (escape_name(n), why))


def check_cap(p):
    """Refuse a path over CAP BYTES."""
    n = len(os.fsencode(p))
    if n > CAP:
        raise WorkPathError(64, "refused: the path is %d characters, over the %d cap" % (n, CAP))


def _git(args, cwd=None):
    try:
        r = subprocess.run(["git"] + args, capture_output=True, text=True, cwd=cwd, timeout=GIT_TIMEOUT_S)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.strip() if r.returncode == 0 else None


def main_checkout(cwd=None):
    """The MAIN checkout's physical path, or None. `cwd`: look from that folder (a hook judges the folder a command runs in)."""
    cd = _git(["rev-parse", "--path-format=absolute", "--git-common-dir"], cwd)
    if not cd:
        return None
    if os.path.basename(cd) == ".git":
        main = os.path.dirname(cd)
    else:
        out = _git(["worktree", "list", "--porcelain"], cwd) or ""
        first = out.splitlines()[0] if out else ""
        main = first[len("worktree "):] if first.startswith("worktree ") else ""
    if not main or not os.path.isdir(main):
        return None
    return os.path.realpath(main)


def layout_enforced(cwd=None):
    """True when the team key `work_layout: enforced` is set in the MAIN checkout's docs/orchestration/ORCHESTRATION.md (default off)."""
    main = main_checkout(cwd)
    if main is None:
        return False
    try:
        with open(os.path.join(main, "docs", "orchestration", "ORCHESTRATION.md"), encoding="utf-8", errors="replace") as f:
            return bool(re.search(r"^[ \t]*work_layout:[ \t]*enforced([ \t]|#|$)", f.read(), re.M))
    except OSError:
        return False


def work_root(cwd=None):
    main = main_checkout(cwd)
    if main is None:
        raise WorkPathError(1, "not inside a git repository")
    v = os.environ.get("KIT_WORK_ROOT", "")
    if not v:
        try:
            with open(os.path.join(main, "docs", "orchestration", "ORCHESTRATION.md"), encoding="utf-8", errors="replace") as f:
                text = f.read()
        except OSError:
            text = ""
        m = re.search(r"^[ \t\r\f\v]*work_root:[ \t\r\f\v]*(.*\S)[ \t\r\f\v]*$", text, re.M)
        v = m.group(1) if m else ""
        v = re.sub(r"\s+#.*$", "", v)
        v = re.sub(r"\s+$", "", v)
        for q in ('"', "'", "`"):
            if len(v) >= 2 and v.startswith(q) and v.endswith(q):
                v = v[1:-1]
                break
    if v == "" or v.startswith("<"):
        v = ".work"
    if v.startswith("~/"):
        v = os.environ.get("HOME", "") + "/" + v[2:]
    elif not v.startswith("/"):
        v = main + "/" + (v[2:] if v.startswith("./") else v)
    while len(v) > 1 and v.endswith("/"):
        v = v[:-1]
    return v


def work_path(kind, *a):
    a = list(a)
    if kind == "tree":
        sub = a.pop(0) if a else ""
        if sub == "row":
            if not 2 <= len(a) <= 3:
                raise _usage()
            for x in a:
                check_name(x)
            p = "trees/rows/%s/%s%s" % (a[0], a[1], "-" + a[2] if len(a) == 3 and a[2] != "" else "")
        elif sub == "train":
            if len(a) != 1:
                raise _usage()
            check_name(a[0])
            p = "trees/trains/" + a[0]
        elif sub == "cloud":
            if len(a) != 2:
                raise _usage()
            for x in a:
                check_name(x)
            p = "trees/cloud/%s-%s" % (a[0], a[1])
        elif sub == "export":
            if a:
                raise _usage()
            p = "trees/export"
        elif sub == "nightly":
            if a:
                raise _usage()
            p = "trees/nightly"
        else:
            raise _usage()
    elif kind == "row":
        if not 1 <= len(a) <= 2:
            raise _usage()
        for x in a:
            check_name(x)
        p = "rows/" + a[0] + ("/" + a[1] if len(a) == 2 and a[1] != "" else "")
    elif kind == "seat":
        if len(a) != 1:
            raise _usage()
        check_name(a[0])
        p = "seat/" + a[0]
    elif kind == "logs":
        if len(a) > 1:
            raise _usage()
        if a:
            check_name(a[0])
            p = "logs/" + a[0]
        else:
            p = "logs"
    elif kind == "archive":
        if len(a) != 1:
            raise _usage()
        check_name(a[0])
        p = "archive/" + a[0]
    else:
        raise _usage()
    p = work_root() + "/" + p
    check_cap(p)
    return p


def work_find(kind, *a):
    """row <row> [file] | seat <ref>: the new path if it exists, else (a row) its archived folder, else the old scratch path, else the new path."""
    scratch = os.environ.get("HOME", "") + "/.orcastration-kit/scratch"
    a = list(a)
    fil = None
    if kind == "row":
        if not 1 <= len(a) <= 2:
            raise _usage()
        fil = a[1] if len(a) == 2 else None
        new = work_path("row", a[0])
        if fil is not None:
            check_name(fil)
            check_cap(new + "/" + fil)
        if not os.path.exists(new):
            # a row the seat archived (scripts/work-archive.sh): <root>/archive/<yyyy-mm>/<row>, the newest month first (names sort by month)
            arch = os.path.join(work_root(), "archive")
            try:
                months = sorted(os.listdir(arch))
            except OSError:
                months = []
            for mo in months:
                if mo.startswith("."):
                    continue  # a hidden folder holds no month (the shell glob skips dot names too)
                c = os.path.join(arch, mo, a[0])
                if os.path.isdir(c):
                    new = c
        if not os.path.exists(new):
            best = None
            try:
                years = sorted(os.listdir(scratch))
            except OSError:
                years = []
            for y in years:
                try:
                    months = sorted(os.listdir(os.path.join(scratch, y)))
                except OSError:
                    continue
                for mo in months:
                    c = os.path.join(scratch, y, mo, a[0])
                    if os.path.isdir(c) and (best is None or os.stat(c).st_mtime_ns > os.stat(best).st_mtime_ns):
                        best = c
            if best:
                new = best
    elif kind == "seat":
        if len(a) != 1:
            raise _usage()
        new = work_path("seat", a[0])
        if not os.path.exists(new) and os.path.isdir(scratch + "/seat/" + a[0]):
            new = scratch + "/seat/" + a[0]
    else:
        return work_path(kind, *a)
    if fil is not None:
        new = new + "/" + fil
    return new


def make_target(kind, path, nargs):
    """The folder --make makes: for a tree only the parent (git makes the tree); for a row file the row folder."""
    if kind == "tree" or (kind == "row" and nargs == 2):
        return os.path.dirname(path)
    return path


def make_dir(kind, path, nargs):
    d = make_target(kind, path, nargs)
    os.makedirs(d, exist_ok=True)
    return d


def _emit(stream, line):
    """One line as raw bytes (a refused name may hold an undecodable byte that a text stream would crash on)."""
    stream.flush()
    stream.buffer.write(os.fsencode(line) + b"\n")
    stream.buffer.flush()


def main(argv):
    make = find = False
    args = list(argv)
    while args and args[0] in ("--make", "--find"):
        if args.pop(0) == "--make":
            make = True
        else:
            find = True
    try:
        if make and find:
            raise _usage()
        if args[:1] == ["--root"]:
            if len(args) != 1 or make or find:
                raise _usage()
            _emit(sys.stdout, work_root())
            return 0
        if not args:
            raise _usage()
        p = work_find(*args) if find else work_path(*args)
        if make:
            d = make_target(args[0], p, len(args) - 1)
            try:
                os.makedirs(d, exist_ok=True)
            except OSError:
                raise WorkPathError(1, "cannot make " + d)
        _emit(sys.stdout, p)
        return 0
    except WorkPathError as e:
        _emit(sys.stderr, "work-path: %s" % e.line)
        return e.status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
