"""bashrules (orcastration-kit): the Bash command rules of hooks/bash-rules-guard.py, one function per rule.

Why: in the project this was ported from, an audit of broken rules found these written only as text, and each was broken at
least once. A PreToolUse hook reads the command before it runs, so the rule holds without anyone remembering it.

refusals(tool_input, session_name=None) -> a list of refusal lines (empty = allowed). tool_input is the Bash tool input
({"command": ..., "run_in_background": ...}); session_name is the caller's session name, or None when unknown.

Rules (each line names the rule and the fix; each has an escape variable for a stated case: `NAME="<why>" <command>`
anywhere in the command, a non-empty value):
  B30 background-chain   (BG_CHAIN_REASON) a background run (run_in_background, or an and-or list ended by `&`) that holds
                         a gate call (a gate*.sh script, `npm|pnpm|yarn [run] gate`) AND a write before it (git commit/push/add/merge/rebase/..., mv, cp, rm): the next
                         command may see the tree before the write. Commit in the foreground, background only the gate.
  B31 edit-semicolon     (CHAIN_REASON) an edit step (python/node/perl/ruby/sed -i/perl -i) and a later git add/commit/
                         `--continue` joined by `;`, a newline or `||` anywhere between them, with no `set -e` before: a
                         failed edit still commits. Join with `&&`.
  B39 pipe-status        (PIPE_REASON) a pipeline that runs a tool (vitest, npx, pnpm, npm, node, tsc, eslint, bash or sh
                         <script>, a *.sh, python3 <file>, make, cargo, pytest, go, mvn, gradle) into a filter (tail, head, tee,
                         cut, sort, uniq, wc, sed, awk, cat) and then READS a status: `&&` or `||` right after it, or
                         `$?` in the next command, with no `set -o pipefail` before and no PIPESTATUS read. The status
                         read is the filter's, not the tool's. Use PIPESTATUS[0] or set -o pipefail.
                         Passes: `cmd | tail -15` alone, `cmd | tail; echo ${PIPESTATUS[0]}`, a pipe into grep.

STATED LIMITS: one shell level is judged (the top-level text plus `bash -c` bodies); a substitution body is not; aliases,
functions and scripts that do these things inside are not seen.
"""
import os
import re
import shlex
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OPS = "();<>|&\n"
SEPS = {";", "\n", "&&", "||", "|", "&", ";;"}

GATE_RE = re.compile(r"(?:^|/)gate(?:-[\w-]+)?\.sh$")
WRITE_GIT = {"commit", "push", "add", "merge", "rebase", "cherry-pick", "am", "mv", "rm", "reset", "checkout", "switch", "tag"}
WRITE_CMDS = {"mv", "cp", "rm", "install"}
EDIT_INTERP = {"python", "python3", "node", "ruby", "perl"}
CONTINUE_GIT = {"rebase", "cherry-pick", "merge", "am", "revert"}
FILTERS = {"tail", "head", "tee", "cut", "sort", "uniq", "wc", "sed", "awk", "cat"}
TOOLS = {"vitest", "npx", "pnpm", "npm", "yarn", "node", "tsc", "eslint", "make", "cargo", "pytest", "prettier", "go", "mvn", "gradle"}
ESCAPE = r"(?:^|[\s;&|(])(?:export\s+|env\s+)?{name}=(?:\"[^\"]+\"|'[^']+'|[^\s\"';&|]+)"


def escaped(command, name):
    return re.search(ESCAPE.format(name=name), command) is not None


def load_sweep():
    """hooks/lib/shellscan.py's heredoc stripper and substitution scanner (one parser for every hook)."""
    import importlib.util

    spec = importlib.util.spec_from_file_location("shellscan", os.path.join(HERE, "shellscan.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def segments(text):
    """[(words, op_after)] for a shell text whose substitutions are already placeholders. op_after is the separator
    that ends the simple command (`;`, newline, `&&`, `||`, `|`, `&`) or '' at the end. Redirect tokens stay as words."""
    lex = shlex.shlex(text, posix=True, punctuation_chars=OPS)
    lex.whitespace = " \t\r"
    lex.whitespace_split = True
    lex.commenters = ""
    out, cmd = [], []
    for tok in lex:
        if tok and all(c in OPS for c in tok) and any(c in ";|&\n" for c in tok) and tok not in (">&", "&>", ">|", "2>&", "&>>"):
            # a run like `;\n` or `&&\n`: the first separator decides the op; ( ) are dropped
            core = tok.replace("(", "").replace(")", "")
            op = "&&" if core.startswith("&&") else "||" if core.startswith("||") else core[:1] if core else ""
            if cmd or op:
                out.append((cmd, op))
            cmd = []
        elif tok in ("(", ")", "((", "))"):
            continue
        else:
            cmd.append(tok)
    if cmd:
        out.append((cmd, ""))
    return [(w, op) for w, op in out if w or op]


ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
PREFIX = {"sudo", "env", "time", "nohup", "timeout", "nice", "then", "do", "else", "{", "!", "exec"}


def start(words):
    """Index of the command word (after assignments and wrappers such as env/timeout/time)."""
    i = 0
    while i < len(words):
        w = words[i]
        if ASSIGN.match(w) or w in PREFIX:
            i += 1
            if w == "timeout" and i < len(words) and re.match(r"^[\d.]+[smhd]?$", words[i]):
                i += 1
            continue
        if w.startswith("-") and i > 0 and words[i - 1] in ("env", "timeout", "nice", "sudo"):
            i += 1
            continue
        break
    return i


def name_of(words):
    i = start(words)
    return (words[i].rsplit("/", 1)[-1] if i < len(words) else ""), i


def is_gate(words):
    n, i = name_of(words)
    rest = words[i:]
    if n in ("bash", "sh") and len(rest) > 1 and GATE_RE.search(rest[1]):
        return True
    if GATE_RE.search(rest[0] if rest else ""):
        return True
    if n in ("npm", "pnpm", "yarn") and len(rest) > 1:
        return rest[1] == "gate" or (rest[1] == "run" and len(rest) > 2 and rest[2] == "gate")
    return False


def git_sub(words):
    n, i = name_of(words)
    if n != "git":
        return None
    k = i + 1
    while k < len(words) and words[k].startswith("-"):
        k += 2 if words[k] in ("-C", "-c") else 1
    return words[k] if k < len(words) else None


def is_write(words):
    n, _ = name_of(words)
    return n in WRITE_CMDS or git_sub(words) in WRITE_GIT


def is_edit(words):
    n, i = name_of(words)
    args = words[i + 1 :]
    if n == "sed":
        return any(a == "-i" or (a.startswith("-") and not a.startswith("--") and "i" in a[1:]) or a.startswith("--in-place") for a in args)
    if n in ("python", "python3", "node", "ruby"):
        return bool(args) and args[0] not in ("--version", "-V", "--help")
    if n == "perl":
        return any(a.startswith("-") and "i" in a[1:] for a in args) or bool(args)
    return False


def is_commit_step(words):
    sub = git_sub(words)
    if sub in ("add", "commit"):
        return True
    return sub in CONTINUE_GIT and "--continue" in words


def has_set_e(words):
    n, i = name_of(words)
    if n != "set":
        return False
    return any(re.match(r"^-[a-z]*e", a) for a in words[i + 1 :]) or ("-o" in words and "errexit" in words)


def has_pipefail(words):
    n, i = name_of(words)
    return n == "set" and "pipefail" in words[i + 1 :]


def is_tool(words):
    n, i = name_of(words)
    rest = words[i + 1 :]
    if n in TOOLS:
        return True
    if n in ("bash", "sh") and rest and not rest[0].startswith("-"):
        return True
    if n.endswith(".sh"):
        return True
    return n in ("python", "python3") and bool(rest) and rest[0].endswith(".py")


# ---- the rules -------------------------------------------------------------------------------------------------------


def b30_background_chain(segs, background):
    """A list of segments that run in the background together: the whole command (run_in_background) or each and-or list
    ended by `&`."""
    groups = []
    if background:
        groups.append([w for w, _ in segs])
    cur = []
    for w, op in segs:
        cur.append(w)
        if op == "&":
            groups.append(cur)
            cur = []
        elif op in (";", "\n", ""):
            cur = []
    for g in groups:
        wrote = False
        for w in g:
            if is_gate(w) and wrote:
                return (
                    "bash-rules-guard B30 background-chain: REFUSED a background run that writes (commit, push, mv ...) before its gate "
                    "call: the next command can see the tree before the write lands. "
                    'Run the write in the foreground, read its result, then background ONLY the gate. Escape: BG_CHAIN_REASON="<why>".'
                )
            if is_write(w):
                wrote = True
    return None


def b31_edit_semicolon(segs):
    edit_at = None
    loose = False
    for idx, (w, op) in enumerate(segs):
        if has_set_e(w):
            return None
        if edit_at is not None and is_commit_step(w) and loose:
            return (
                "bash-rules-guard B31 edit-semicolon: REFUSED an edit step and a later git add/commit/--continue joined by `;`, a newline "
                "or `||`: when the edit fails, the commit still runs and lands a half-applied change. "
                "Join every step with `&&` (or start with `set -e`). "
                'Escape: CHAIN_REASON="<why>".'
            )
        if loose and op == "&&" and any("$?" in x for x in w):
            loose = False  # `[ $? -eq 0 ] && ...` checks the edit's own status
        if is_edit(w):
            edit_at, loose = idx, False
        if edit_at is not None and op in (";", "\n", "||", "&"):
            loose = True
    return None


def b39_pipe_status(segs):
    pipefail = False
    i = 0
    while i < len(segs):
        if has_pipefail(segs[i][0]):
            pipefail = True
        # gather one pipeline
        j = i
        while j < len(segs) and segs[j][1] == "|":
            j += 1
        if j > i and not pipefail:
            first, last = segs[i][0], segs[j][0]
            ln, _ = name_of(last)
            if is_tool(first) and ln in FILTERS:
                op = segs[j][1]
                nxt = " ".join(segs[j + 1][0]) if j + 1 < len(segs) else ""
                reads = op in ("&&", "||") or (op in (";", "\n") and "$?" in nxt and "PIPESTATUS" not in nxt)
                if reads:
                    return (
                        "bash-rules-guard B39 pipe-status: REFUSED reading a status after `<tool> | %s`: `&&`, `||` and `$?` see the "
                        "LAST command of a pipe (%s), not the tool, so a red run reads green. "
                        "Read ${PIPESTATUS[0]}, or start with `set -o pipefail`, or send the output to a file and read the tool's own "
                        'exit. Escape: PIPE_REASON="<why>".' % (ln, ln)
                    )
        i = j + 1
    return None


def judge_text(text, background, sweep, out, depth=0):
    text = sweep.strip_heredocs(text)
    scanned, _subs, _ = sweep.scan(text)
    segs = segments(scanned)
    rules = [
        ("BG_CHAIN_REASON", lambda: b30_background_chain(segs, background)),
        ("CHAIN_REASON", lambda: b31_edit_semicolon(segs)),
        ("PIPE_REASON", lambda: b39_pipe_status(segs)),
    ]
    for _esc, fn in rules:
        line = fn()
        if line and line not in out:
            out.append((_esc, line))
    if depth < 3:
        for w, _ in segs:
            n, i = name_of(w)
            if n in ("bash", "sh") and len(w) > i + 2 and w[i + 1] == "-c":
                judge_text(w[i + 2], False, sweep, out, depth + 1)


def refusals(tool_input, session_name=None):
    command = tool_input.get("command")
    if not isinstance(command, str) or not command.strip():
        return []
    background = tool_input.get("run_in_background") is True
    found = []
    judge_text(command, background, load_sweep(), found)
    return [line for esc, line in found if not escaped(command, esc)]


if __name__ == "__main__":  # a manual probe: python3 hooks/lib/bashrules.py '<command>'
    sys.dont_write_bytecode = True
    print("\n".join(refusals({"command": sys.argv[1]})) or "allowed")
