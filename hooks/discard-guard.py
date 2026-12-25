#!/usr/bin/env python3
"""Discard guard: a Claude Code PreToolUse hook that refuses a git command which would throw away uncommitted edits.

Why: `git checkout -- <path>`, `git checkout <ref> -- <path>`, `git restore <path>` and `git reset --hard` overwrite the working tree
with no way back, and a worktree often holds edits this session did not make (a sibling's WIP, a half-done file). A text rule
("don't revert a dirty tree you didn't cause") kept failing, so this hook refuses the command when the paths it would overwrite have
uncommitted edits IN THAT WORKTREE, and names them.

It reads the PreToolUse JSON on stdin, splits the Bash command into simple commands (hooks/lib/shellscan.py: heredoc bodies dropped,
quotes kept, `bash -c`/`eval`/`$(...)` checked recursively, `cd`/`git -C` followed), and judges each git command. A `cd <dir>` /
`git -C <dir>` target may be a literal path, $HOME, ${HOME}, ~ or a variable assigned earlier in the same line (`W=<tree>; cd $W &&
git checkout -- x` judges <tree>, not the cwd); a folder a `git worktree add` of the same line creates counts as existing; a target
the hook cannot know (a substitution) keeps the last known folder (usually the same tree, and a wrong refusal can be overridden
where a miss loses edits). Refused = exit 2
with ONE stderr line naming the form, the dirty paths and the fix. Anything it cannot read (malformed JSON, a non-Bash tool, an
unbalanced quote, no repo, git failing or timing out, a path only a substitution reveals) FAILS OPEN: a broken hook must never block
all work. NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py: marker docs/orchestration/.kit-hooks and
`safety_guards: on` in ORCHESTRATION.md).

Refused, when `git diff --name-only HEAD -- <paths>` (staged or unstaged edits against HEAD, in the worktree the command runs in)
is not empty:
  - `git checkout [<ref>] -- <path>...`
  - `git checkout <path>...`, `git checkout <ref> <path>...`   (no `--`: the first word is a ref only when `git rev-parse --verify
                                                  -q <word>^{commit}` succeeds AND no path of that name exists; the rest are pathspecs)
  - `git checkout -f|--force [<ref>]`, `git switch -f|--force|--discard-changes`   (a "branch switch" that throws edits away:
                                                  judged against every tracked edit in the worktree)
  - `git restore [options] <path>...`             unless it is `--staged` alone (the index only; the working tree is kept)
  - `git reset --hard [<ref>]`                    every tracked edit in the worktree
Never refused: a clean path, an untracked path (git refuses those itself), a dirty file in ANOTHER worktree, `reset --soft/--mixed`,
`git restore --staged`, `git checkout <branch>`, `git switch <branch>`.
Override: `ALLOW_DISCARD=1 git checkout -- x` (a prefix assignment of the command) or ALLOW_DISCARD=1 in the hook's own environment.
Known gaps (deliberate-evasion shapes): aliases and wrapper functions, a path list built by substitution, `git checkout -p`,
`git stash`-style cousins (the kit's git-guard.sh owns those), and `git clean`.

Untracked scripts: a hand-written scratch runner restored its mutant with `ALLOW_DISCARD=1 git checkout -q -- "$file"` and erased
the builder's uncommitted GREEN change; this hook saw only the outer `bash mutant.sh`. So when a simple
command runs a script FILE (`bash|sh|... [options] <file>`, `./file`, `/abs/file`; $HOME, ~, quotes with spaces, a preceding `cd`,
a variable assigned earlier in the same command line (`S=<dir>; bash "$S/x.sh"`, `export D=...`, `D="${D:-<dir>}"`), a `cd`
to any of those (`cd "$HOME/..." && ./x.sh`, `S=<dir>; cd "$S" && bash x.sh`) and `${NAME:-default}` (the in-line value, else
the hook's environment, else the default) resolved; a shell option's value (`-o pipefail`) is skipped) that
git does not track, the hook reads it and refuses the command when the script holds a raw restore, whatever the state of its
paths (they are usually variables) and whatever ALLOW_DISCARD=1 the script itself carries:
  - `git checkout [<rev>] -- <path>...`; `git checkout --ours|--theirs <path>` (with or without `--`); `git checkout <rev> <path>` (two or more words: always a path restore); `git checkout
    <path>` when <path> exists (from the cwd or a `cd` in the script) and no branch or commit has that name; `git checkout -f`,
    `git switch -f|--discard-changes`; `git restore` of worktree files (not `--staged` alone); `git reset --hard`; `git clean -f`
    (not `-n`); a restore inside `trap '...'`, `bash -c`, `eval` or `$(...)` in the script counts.
    A `git checkout <branch>` / `-b <new>` passes.
The fix it names: commit GREEN first and restore with a runner that refuses a dirty target (the falsify skill), or ALLOW_DISCARD=1
on the OUTER command (a visible, deliberate choice). Comments are dropped before the scan; a script the tokenizer
cannot read whole is scanned line by line.
Not scanned (stated limits): a script git tracks (read and tested in review); a script over SCRIPT_MAX_BYTES (256 KB: the scan
must end well inside the hook timeout; an 800 KB nested script took about 5 s); a script that cannot be read, is binary,
or does not exist (the hook never blocks on its own read error: it passes); python/node or other interpreters that shell out
(`python3 x.py`); sourced files (`. file`, `source file`); scripts called from inside another script (one level only).
"""
import importlib.util
import json
import re
import shlex
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
GIT_TIMEOUT_S = 3
MAX_LISTED = 20


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# git restore options that take the NEXT word as their value (`--source=<ref>` is one word and needs nothing).
RESTORE_VALUE_OPTS = {"-s", "--source"}


def restore_target(args):
    """(touches the working tree, pathspecs) for `git restore <args>`."""
    staged = worktree = False
    paths, i, rest = [], 0, False
    while i < len(args):
        a = args[i]
        if rest:
            paths.append(a)
        elif a == "--":
            rest = True
        elif a in ("--staged", "-S"):
            staged = True
        elif a in ("--worktree", "-W"):
            worktree = True
        elif a in RESTORE_VALUE_OPTS:
            i += 1  # `-s <ref>` / `--source <ref>`: the ref is not a path
        elif a.startswith("-") and len(a) > 1:
            if not a.startswith("--"):  # combined short flags (`-SW`)
                staged = staged or "S" in a[1:]
                worktree = worktree or "W" in a[1:]
        else:
            paths.append(a)
        i += 1
    return (worktree or not staged), paths


# git checkout / switch options that take the NEXT word as their value (a new branch name, not a path or a ref).
CHECKOUT_VALUE_OPTS = {"-b", "-B", "--orphan"}
SWITCH_VALUE_OPTS = {"-c", "-C", "--create", "--force-create", "--orphan"}


def is_force(a):
    """True for `-f`, `--force`, or a combined short flag holding f (`-fq`)."""
    return a == "--force" or (a.startswith("-") and not a.startswith("--") and "f" in a[1:])


def is_ref(directory, word):
    """True when `word` names a commit and no file of that name exists; None = git could not answer (fail open)."""
    if os.path.lexists(os.path.join(directory, word)):
        return False
    try:
        out = subprocess.run(
            ["git", "-C", directory, "rev-parse", "--verify", "-q", word + "^{commit}"],
            capture_output=True, text=True, timeout=GIT_TIMEOUT_S,
        )
    except Exception:
        return None
    return out.returncode == 0


def checkout_target(args, directory):
    """(form, pathspecs) for a `git checkout <args>` that can discard edits, else None.

    With `--`: everything after it is a pathspec. Without: the first word is a ref only when it names a commit and no path of that
    name exists (`git checkout .`, `a.ts`, `HEAD a.ts` discard; `git checkout main` switches); `-f` makes even a plain switch a discard.
    """
    if "--" in args:
        paths = args[args.index("--") + 1 :]
        return "git checkout " + ("<ref> " if args and args[0] != "--" else "") + "-- " + " ".join(paths), paths
    force, words, i = False, [], 0
    while i < len(args):
        a = args[i]
        if a in CHECKOUT_VALUE_OPTS:
            i += 1
        elif a.startswith("-") and len(a) > 1:
            force = force or is_force(a)
        else:
            words.append(a)
        i += 1
    ref = False
    if words:
        ref = is_ref(directory, words[0])
        if ref is None:
            return None
    paths = words[1:] if ref else words
    if paths:
        return "git checkout " + " ".join(words), paths
    if force:
        return "git checkout -f" + (" " + words[0] if words else ""), []
    return None


def switch_discards(args):
    """`git switch -f|--force|--discard-changes` throws away tracked edits; returns its form or None."""
    i = 0
    while i < len(args):
        a = args[i]
        if a in SWITCH_VALUE_OPTS:
            i += 1
        elif a == "--discard-changes" or is_force(a):
            return "git switch " + a
        i += 1
    return None


def dirty_paths(sweep, directory, paths):
    """Tracked paths with edits against HEAD (staged or unstaged) under `paths` ([] = the whole worktree), or None to fail open."""
    if any(sweep.SUB in p or "$" in p or "`" in p for p in paths):
        return None  # only a substitution reveals the path: cannot judge
    try:
        out = subprocess.run(
            ["git", "-C", directory, "diff", "--name-only", "HEAD", "--", *paths],
            capture_output=True, text=True, timeout=GIT_TIMEOUT_S,
        )
    except Exception:
        return None
    if out.returncode != 0:
        return None  # not a repo, no HEAD yet, a bad pathspec: git will say so itself
    return [p for p in out.stdout.split("\n") if p]


SCRIPT_MAX_BYTES = 256 * 1024
SCRIPT_FIX = (
    "commit GREEN first, then restore with a runner that refuses a dirty target (the falsify skill). "
    "For a throwaway tree where the loss is intended, prefix the OUTER command with ALLOW_DISCARD=1"
)
SHELL_VALUE_OPTS = {"-o", "+o", "-O", "+O"}  # `bash -o pipefail x.sh`: the next word is the option's value, not the script
DEFAULT_REF = re.compile(r"\$\{(\w+):?-([^}]*)\}")


def expand_path(sweep, word, assigns):
    """`word` with ${NAME:-default} resolved (the in-line value, else the hook's environment, else the default), then the shared
    parser's expansion ($HOME, ~, in-line assignments); None when a part cannot be known from the text."""
    def sub(m):
        name, default = m.group(1), m.group(2)
        if assigns.get(name) is not None:
            return assigns[name]
        if name in assigns:  # assigned in-line to something unknown
            return "\x00"
        return os.environ.get(name) or default
    word = DEFAULT_REF.sub(sub, word)
    return None if "\x00" in word else sweep.expand_word(word, assigns)


def script_path(sweep, words, start, here, assigns):
    """The script file this simple command runs (`bash|sh [options] <file>`, `./file`, `/abs/file`), resolved, else None."""
    if start >= len(words):
        return None
    w = words[start]
    if w.rsplit("/", 1)[-1] in sweep.SHELLS:
        cand, skip = None, False
        for x in words[start + 1 :]:
            if skip:
                skip = False
                continue
            if x in SHELL_VALUE_OPTS:
                skip = True
                continue
            if x[:1] in "-+" and len(x) > 1:
                if x.startswith("-") and not x.startswith("--") and "c" in x[1:]:
                    return None  # `bash -c STR`: nested_commands judges STR
                continue
            cand = x
            break
        if cand is None:
            return None
    elif "/" in w:
        cand = w
    else:
        return None
    path = expand_path(sweep, cand, assigns)
    if not path:
        return None
    path = path if os.path.isabs(path) else os.path.join(here, path)
    return path if os.path.isfile(path) else None


ASSIGNING = ("export", "local", "declare", "typeset", "readonly")
WORKTREE_ADD_VALUE_OPTS = {"-b", "-B", "--reason"}


def note_assignments(sweep, words, start, base, assigns):
    """The shared parser's note_assignments, with each value read by expand_path, so `D="${D:-<dir>}"` (a self-defaulted variable)
    resolves too. Value None = unknown."""
    if start >= len(words):
        pairs = [w for w in words if sweep.ASSIGN.match(w)]
    elif base in ASSIGNING:
        pairs = [w for w in words[start + 1 :] if sweep.ASSIGN.match(w)]
    else:
        return
    for w in pairs:
        name, val = w.split("=", 1)
        assigns[name] = expand_path(sweep, val, assigns)


def step_cd(sweep, words, start, here, assigns, planned=()):
    """Where `cd <dir>` moves the shell : $HOME, ~, ${HOME} and in-line assigned variables expanded, and a
    worktree an earlier `git worktree add` of this line names counts as existing (sweep.step_dir). A target the hook cannot
    know keeps the last known folder: usually the same tree (`cd "$(git rev-parse --show-toplevel)"`), and a wrong refusal can
    be overridden where a miss loses edits."""
    args = [w for w in words[start + 1 :] if w != "--" and not (w.startswith("-") and len(w) > 1)]
    if not args or here is None:
        return here
    return sweep.step_dir(here, args[0], assigns, planned) or here


def worktree_positionals(sub, args):
    """The positional words of `git worktree add|move [opts] ...` (args[0] is the subcommand): options, the values of -b/-B/--reason
    (add only) and a `--` dropped. The ONE parser of these commands: the planned-folder note and the work-layout check both use it."""
    out, i, opts = [], 1, True
    while i < len(args):
        a = args[i]
        if opts and a == "--":
            opts = False
        elif opts and sub == "add" and a in WORKTREE_ADD_VALUE_OPTS:
            i += 1
        elif opts and a.startswith("-"):
            pass
        else:
            out.append(a)
        i += 1
    return out


def worktree_target(sweep, args, where, assigns):
    """The folder `git worktree add <path> ...` will create, or `git worktree move <tree> <new-path>` will move to (absolute,
    normalized), or None when the word cannot be known."""
    pos = worktree_positionals(args[0], args)
    idx = 1 if args[0] == "move" else 0
    word = expand_path(sweep, pos[idx], assigns) if len(pos) > idx else None
    if word and (os.path.isabs(word) or where):
        return os.path.normpath(word if os.path.isabs(word) else os.path.join(where, word))
    return None


def discard_allowed(words, start):
    """ALLOW_DISCARD=1 as a prefix of the command or in the hook's environment: it allows a discard only, never the work layout."""
    return os.environ.get("ALLOW_DISCARD") == "1" or any(w == "ALLOW_DISCARD=1" for w in words[:start])


def outside_work_trees(target, where):
    """The work trees root (physical) when `work_layout: enforced` is set for the project holding `where` and `target` lies outside
    <work_root>/trees, else None. The root comes from hooks/lib/work_paths.py (the one rule), looked at from `where`."""
    wp = load_lib("work_paths")
    if not where or not wp.layout_enforced(where):
        return None
    root = wp.work_root(where)
    trees = os.path.join(os.path.realpath(root), "trees")
    real = os.path.realpath(target)
    return None if real == trees or real.startswith(trees + os.sep) else trees


# The shapes scripts/work-path.sh makes below <work_root>/trees (the parts after it): a tree anywhere else inside trees/ is a loose tree.
TREE_SHAPES = {("rows", 3), ("trains", 2), ("cloud", 2), ("export", 1), ("nightly", 1)}


def loose_in_work_trees(target, where):
    """The work trees root (physical) when `work_layout: enforced` is set for the project holding `where` and `target` lies INSIDE
    <work_root>/trees but is not a shape the helper makes (trees/rows/<row>/<session>[-kind], trees/trains/<n>, trees/cloud/<row>-<kind>,
    trees/export, trees/nightly): a loose tree, a row folder with no session, a tree inside another one. Else None."""
    wp = load_lib("work_paths")
    if not where or not wp.layout_enforced(where):
        return None
    trees = os.path.join(os.path.realpath(wp.work_root(where)), "trees")
    real = os.path.realpath(target)
    if real != trees and not real.startswith(trees + os.sep):
        return None  # outside trees: outside_work_trees' business
    parts = [x for x in real[len(trees):].split(os.sep) if x]
    if not parts or (parts[0], len(parts)) not in TREE_SHAPES:
        return trees
    # trees/cloud/<row>-<kind>: the helper always joins the two names with a dash
    return trees if parts[0] == "cloud" and "-" not in parts[1] else None


def is_tracked(path):
    """True when git tracks `path` (or cannot answer: fail open); False for a file outside any repo or untracked in one."""
    d, b = os.path.split(path)
    try:
        r = subprocess.run(["git", "-C", d, "ls-files", "--error-unmatch", "--", b], capture_output=True, timeout=GIT_TIMEOUT_S)
    except Exception:
        return True
    return r.returncode == 0


def read_script(path):
    """The script's text, or None when it cannot be read or is binary (fail open: no refusal)."""
    try:
        if os.path.getsize(path) > SCRIPT_MAX_BYTES:
            return None  # over the cap: not scanned (a stated limit), so the hook stays inside its timeout
        with open(path, "rb") as fh:
            raw = fh.read(SCRIPT_MAX_BYTES)
    except Exception:
        return None
    if b"\0" in raw[:8192]:
        return None
    return raw.decode("utf-8", errors="replace")


def strip_comments(text):
    """Drop shell comments (a # at a word start, outside quotes) so an apostrophe in one cannot break the tokenizer."""
    out, i, quote, n = [], 0, None, len(text)
    while i < n:
        c = text[i]
        if quote:
            out.append(c)
            if c == "\\" and quote == '"' and i + 1 < n:
                out.append(text[i + 1])
                i += 1
            elif c == quote:
                quote = None
        elif c == "\\" and i + 1 < n:
            out.append(text[i : i + 2])
            i += 1
        elif c in "'\"":
            quote = c
            out.append(c)
        elif c == "#" and (i == 0 or text[i - 1] in " \t\n;&|()"):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        else:
            out.append(c)
        i += 1
    return "".join(out)


def names_commit(directory, word):
    """True when `word` names a branch or commit in `directory`'s repo (False when git cannot say: judge it as a path)."""
    try:
        out = subprocess.run(
            ["git", "-C", directory, "rev-parse", "--verify", "-q", word + "^{commit}"],
            capture_output=True, text=True, timeout=GIT_TIMEOUT_S,
        )
    except Exception:
        return False
    return out.returncode == 0


def raw_restore(sweep, text, here, depth=0):
    """The first raw restore form in a script's text (its paths' state ignored), else None."""
    text, subs, _ = sweep.scan(text)
    assigns = {}  # NAME -> value from the script's own `S=...` lines, for a later `cd "$S"`
    if depth < 6:
        for body in subs:
            hit = raw_restore(sweep, body, here, depth + 1)
            if hit:
                return hit
    for words in map(sweep.strip_redirects, sweep.simple_commands(text)):
        start, _ = sweep.command_start(words)
        if depth < 6:
            inner = sweep.nested_commands(words)
            if start + 1 < len(words) and words[start] == "trap":
                inner = inner + [words[start + 1]]
            for body in inner:
                hit = raw_restore(sweep, body, here, depth + 1)
                if hit:
                    return hit
        base = words[start].rsplit("/", 1)[-1] if start < len(words) else ""
        note_assignments(sweep, words, start, base, assigns)
        if base == "cd":
            here = step_cd(sweep, words, start, here, assigns)
            continue
        sub = sweep.git_subcommand(words)
        if not sub:
            continue
        name, args = sub
        if name == "checkout":
            # --ours / --theirs exist only for paths (`git checkout --ours "$f"` has no `--`)
            if "--" in args or any(a in ("--ours", "--theirs") for a in args):
                return "git checkout " + " ".join(args)
            words_, force, i = [], False, 0
            while i < len(args):
                if args[i] in CHECKOUT_VALUE_OPTS:
                    i += 1  # `-b <new branch>`: a name, not a path
                elif args[i].startswith("-") and len(args[i]) > 1:
                    force = force or is_force(args[i])
                else:
                    words_.append(args[i])
                i += 1
            # A branch switch takes one word; two or more (`<rev> <path>`) is always a path restore. One word is a restore
            # when it is an existing path that no branch or commit names (git reads it as the branch otherwise).
            if force or len(words_) >= 2:
                return "git checkout " + " ".join(args)
            w = words_[0] if words_ else None
            if w and "$" not in w and os.path.lexists(os.path.join(here, w)) and not names_commit(here, w):
                return "git checkout " + " ".join(args)
        elif name == "switch":
            if switch_discards(args):
                return "git switch " + " ".join(args)
        elif name == "clean":
            if any(a == "--force" or (a.startswith("-") and not a.startswith("--") and "f" in a[1:]) for a in args) and not any(
                a in ("-n", "--dry-run") or (a.startswith("-") and not a.startswith("--") and "n" in a[1:]) for a in args
            ):
                return "git clean " + " ".join(args)
        elif name == "restore":
            touches, _paths = restore_target(args)
            if touches:
                return "git restore " + " ".join(args)
        elif name == "reset" and "--hard" in args:
            return "git reset " + " ".join(args)
    return None


def script_restore(sweep, path, here):
    """The raw restore form an untracked script at `path` holds, else None (tracked, unreadable, or none found)."""
    if is_tracked(path):
        return None
    text = read_script(path)
    if text is None:
        return None
    text = strip_comments(sweep.strip_heredocs(text))
    try:
        return raw_restore(sweep, text, here)
    except Exception:  # the whole text does not tokenize: judge it line by line
        for line in text.split("\n"):
            try:
                hit = raw_restore(sweep, line, here)
            except Exception:
                continue
            if hit:
                return hit
    return None


def judge(sweep, command, here, depth=0):
    """(form, directory, dirty paths) for the first discarding git command in `command` that would lose edits, else None."""
    text, subs, _ = sweep.scan(sweep.strip_heredocs(command))
    if depth < 6:
        for body in subs:
            hit = judge(sweep, body, here, depth + 1)
            if hit:
                return hit
    assigns = {}  # NAME -> value (None = unknown) from `S=...` / `export S=...` earlier in this command line
    planned = set()  # folders an earlier `git worktree add` of this line will have created
    for words in map(sweep.strip_redirects, sweep.simple_commands(text)):
        if depth < 6:
            for inner in sweep.nested_commands(words):
                hit = judge(sweep, inner, here, depth + 1)
                if hit:
                    return hit
        start, _ = sweep.command_start(words)
        base = words[start].rsplit("/", 1)[-1] if start < len(words) else ""
        if base == "cd":
            here = step_cd(sweep, words, start, here, assigns, planned)
            continue
        note_assignments(sweep, words, start, base, assigns)
        if not discard_allowed(words, start):
            path = script_path(sweep, words, start, here, assigns)
            form = script_restore(sweep, path, here) if path else None
            if form:
                return "SCRIPT", path, form
        sub = sweep.git_subcommand(words)
        if not sub:
            continue
        name, args = sub
        # `git -C "$W"` expands like `cd` ; a target it cannot know keeps the last known folder, as before
        where = sweep.git_where(words, here, assigns, strict=True, planned=planned) or sweep.git_where(words, here)
        if name == "worktree" and args[:1] in (["add"], ["move"]):
            target = worktree_target(sweep, args, where, assigns)
            if target:
                planned.add(target)
                if not any(w == "ALLOW_WORK_LAYOUT=1" for w in words[:start]) and os.environ.get("ALLOW_WORK_LAYOUT") != "1":
                    trees = outside_work_trees(target, where)
                    if trees:
                        return "LAYOUT", target, trees, args[0]
                    trees = loose_in_work_trees(target, where)
                    if trees:
                        return "LAYOUT-SHAPE", target, trees, args[0]
            continue
        if name == "checkout":
            target = checkout_target(args, where)
            paths, form = (target[1], target[0]) if target else (None, None)
        elif name == "switch":
            form = switch_discards(args)
            paths = [] if form else None
        elif name == "restore":
            touches, paths = restore_target(args)
            if not touches:
                continue
            form = "git restore " + " ".join(paths)
        elif name == "reset" and "--hard" in args:
            paths, form = [], "git reset --hard"
        else:
            continue
        if paths is None:
            continue
        if discard_allowed(words, start):
            continue
        dirty = dirty_paths(sweep, where, paths)
        if dirty:
            return form.strip(), where, dirty
    return None


def main():
    try:
        hook = json.load(sys.stdin)
        if hook.get("tool_name") != "Bash":
            return 0
        command = hook.get("tool_input", {}).get("command")
        if not isinstance(command, str):
            return 0
        cwd = hook.get("cwd") if isinstance(hook.get("cwd"), str) else None
        if not load_lib("kitgate").enabled(cwd):
            return 0
        hit = judge(load_lib("shellscan"), command, cwd or os.getcwd())
    except Exception:  # fail open: a broken hook must never block all work
        return 0
    if hit and hit[0] == "LAYOUT":
        _, target, trees, verb = hit
        wp = load_lib("work_paths")
        helper = shlex.quote(os.path.normpath(os.path.join(HERE, "..", "scripts", "work-path.sh")))  # the kit's own copy: a project may hold none
        print(
            f"discard-guard: refused `git worktree {verb}` to {wp.escape_name(target)}: this project keeps its work trees under "
            f"{wp.escape_name(trees)} (work_layout: enforced). Make the path with: "
            f'"$(bash {helper} --make tree row <row> <session>)" '
            "(then `git worktree add <that path> -b <branch>`, or `git worktree move <tree> <that path>`); "
            "or prefix the command with ALLOW_WORK_LAYOUT=1 if the place is intended.",
            file=sys.stderr,
        )
        return 2
    if hit and hit[0] == "LAYOUT-SHAPE":
        _, target, trees, verb = hit
        wp = load_lib("work_paths")
        helper = shlex.quote(os.path.normpath(os.path.join(HERE, "..", "scripts", "work-path.sh")))
        print(
            f"discard-guard: refused `git worktree {verb}` to {wp.escape_name(target)}: it is inside {wp.escape_name(trees)} but not a shape "
            "the helper makes (work_layout: enforced): trees/rows/<row>/<session>, trees/trains/<n>, trees/cloud/<row>-<kind>, trees/export "
            f'or trees/nightly. Make the path with: "$(bash {helper} --make tree row <row> <session>)" '
            "(then `git worktree add <that path> -b <branch>`, or `git worktree move <tree> <that path>`); "
            "or prefix the command with ALLOW_WORK_LAYOUT=1 if the place is intended.",
            file=sys.stderr,
        )
        return 2
    if hit and hit[0] == "SCRIPT":
        _, path, form = hit
        print(
            f"discard-guard: refused running the untracked script {path}: it holds a raw restore `{form.strip()}` and this hook "
            f"cannot see which uncommitted edits it would discard; {SCRIPT_FIX}.",
            file=sys.stderr,
        )
        return 2
    if hit:
        form, where, dirty = hit
        listed = ", ".join(dirty[:MAX_LISTED]) + (f" (+{len(dirty) - MAX_LISTED} more)" if len(dirty) > MAX_LISTED else "")
        print(
            f"discard-guard: refused `{form}`: uncommitted edits in {where} would be lost: {listed}. "
            "Commit or copy them first, or save and discard your OWN tree with the kit's scripts/worktree-discard.sh <tree> "
            "(or prefix the command with ALLOW_DISCARD=1 if the loss is intended).",
            file=sys.stderr,
        )
        return 2
    return 0


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "discard-guard") if _run else main())
