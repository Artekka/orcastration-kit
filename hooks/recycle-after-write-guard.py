#!/usr/bin/env python3
"""recycle-after-write-guard: a Claude Code PreToolUse hook (Bash). NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py).

Refuses ONE Bash command that writes a file and then calls scripts/recycle-sibling.sh.
Why: the recycle ends a session (the caller's own, for a self-recycle). When the write before it failed (a handover, a
brief, a board line, a commit or a push), its error is printed into a session that no longer exists, and the next
session starts from a file that was never written. The write runs as its own command, its result is read, and the
recycle follows in a second command.

A WRITE, in a part of the command that comes BEFORE the recycle call:
  a redirect to a file (>, >>, >|, &>, >& with a file; not /dev/null, not an fd such as 2>&1), tee, cp, mv, install, dd,
  truncate, touch, sed -i, and git add / commit / push / mv / rm / merge / rebase / reset / checkout / restore /
  cherry-pick / revert / tag. Also behind sudo and xargs (`sudo tee f`, `xargs git add`).
A RECYCLE CALL: recycle-sibling.sh as the command word of a part, also behind bash / sh, exec, nohup, env, setsid,
  timeout, command, sudo, xargs, as the file of `source` / `.`, inside a `bash -c "<text>"` string, in the text of
  `eval`, and in the remote command of `ssh <host> ...`. Not a call: the name as an argument (grep, sed, git add),
  `bash -n` (a syntax check), and a call with DRY_RUN=<value> in front (it launches nothing).
Shell reserved words ({ } ! if then else elif do while until) in front of a command are skipped, so the command behind
  them is judged like any other: `{ git commit -m x; } && bash recycle-sibling.sh X` is refused.
A heredoc BODY is text, never commands: it is cut out before the split (the `<<WORD` operator stays, and the redirect
  on its line still counts as a write). A body that names the launcher passes; a quote in a body breaks nothing.
A # comment is cut line by line before the lines are joined (a # at the start of a word, outside quotes), so a comment
  never hides the next line. Arithmetic ($(( )) and (( ))) is cut too: a << in it is a shift, not a heredoc. Operators
  with no space between them (");", ">f&&") are read one by one, so an unquoted $(...) is judged like a subshell.
Passes: the recycle's own output redirect (`recycle-sibling.sh X > log`), and a write that comes AFTER the call.

Residuals, stated: a write by a program this list does not name (python, node, a script) is not seen; a heredoc fed to
a shell (`bash <<EOF`) is not read as a script; a write or a call inside backticks, or inside a $(...) that stands in
double quotes, is not judged (an unquoted $(...) is); two subshells opened as "((" with a "))" later are read as
arithmetic, as bash first reads them; a write on the far side of ssh is judged like a local one; a `case`
pattern or a function body is not unwrapped. A command the shell lexer cannot split (unbalanced quotes) is not seen
either: the hook fails OPEN (exit 0) on every parse problem, because a broken hook must never block all work.
Exit 2 + one stderr line refuses.
"""
import importlib.util
import json
import os
import re
import shlex
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

TARGET = "recycle-sibling.sh"
MSG = (
    "recycle-after-write-guard: REFUSED: this command writes a file ({write}) and then calls recycle-sibling.sh. "
    "The recycle ends a session, so a failed write is lost with nobody left to read the error. Run the write as "
    "its own command, check its result, then run the recycle in a second command."
)
SEPARATORS = {";", "&&", "||", "|", "&", "|&", "(", ")", ";;"}
OUT_REDIRECTS = {">", ">>", ">|", "&>", "&>>", ">&"}
IN_REDIRECTS = {"<", "<<", "<<<", "<&", "<>", "<<-"}
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
SHELLS = {"bash", "sh", "dash", "zsh"}
PREFIXES = {"exec", "nohup", "command", "env", "time", "setsid", "timeout", "nice", "stdbuf", "sudo", "xargs"}
# Reserved words that stand in front of a command word. `fi`, `done` and `esac` stand alone and need no entry.
RESERVED = {"{", "}", "!", "if", "then", "else", "elif", "do", "while", "until"}
# Flags of a prefix command that take a value as the next word (so the value is not read as the command).
VALUE_FLAGS = {
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-D", "-R", "-T", "-U"},
    "xargs": {"-n", "-I", "-P", "-d", "-L", "-s", "-E", "-a"},
    "ssh": set("-B -b -c -D -E -e -F -I -i -J -L -l -m -O -o -P -p -Q -R -S -W -w".split()),
}
# Every operator the lexer can hand over in one run of punctuation, longest first: ");" is ")" and ";".
OPERATORS = sorted(
    {"&>>", "<<<", "<<-", ";;", "&&", "||", "|&", ">>", ">|", "&>", ">&", "<<", "<&", "<>", ";", "&", "|", "(", ")", "<", ">"},
    key=len, reverse=True,
)
WORD_START = " \t\n;&|()"
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([A-Za-z0-9_.:+-]+))")
WRITE_CMDS = {"tee", "cp", "mv", "install", "dd", "truncate", "touch"}
GIT_WRITES = {"add", "commit", "push", "mv", "rm", "merge", "rebase", "reset", "checkout", "restore", "cherry-pick", "revert", "tag"}
MAX_DEPTH = 3


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def base(word):
    return word.rsplit("/", 1)[-1]


def strip_text(cmd):
    """cmd without its heredoc bodies, its # comments and its arithmetic. Quotes are tracked, so `echo "a << b"` opens
    no heredoc and `echo "# x"` holds no comment."""
    out, pending, quote, i, n = [], [], None, 0, len(cmd)
    while i < n:
        ch = cmd[i]
        if quote:
            if ch == "\\" and quote == '"' and i + 1 < n:
                out.append(cmd[i:i + 2])
                i += 2
                continue
            if ch == quote:
                quote = None
        elif ch == "\\" and i + 1 < n:
            out.append(cmd[i:i + 2])
            i += 2
            continue
        elif ch in "'\"":
            quote = ch
        elif ch == "#" and (i == 0 or cmd[i - 1] in WORD_START):
            end = cmd.find("\n", i)
            i = n if end < 0 else end  # the newline stays: it ends the command and starts a pending heredoc body
            continue
        elif cmd.startswith("((", i) and (i == 0 or cmd[i - 1] in WORD_START + "$") and cmd.find("))", i + 2) >= 0:
            out.append("0")  # the value does not matter; what stood in it is numbers, never a command
            i = cmd.find("))", i + 2) + 2
            continue
        elif cmd.startswith("<<<", i):
            out.append("<<<")
            i += 3
            continue
        elif cmd.startswith("<<", i):
            m = HEREDOC.match(cmd, i)
            if m:
                pending.append((m.group(2) or m.group(3) or m.group(4) or "", bool(m.group(1))))
                out.append(m.group(0))
                i = m.end()
                continue
        elif ch == "\n" and pending:
            i += 1
            for word, dash in pending:  # the bodies follow in the order of their operators
                while i < n:
                    end = cmd.find("\n", i)
                    line = cmd[i:n if end < 0 else end]
                    i = n if end < 0 else end + 1
                    if (line.lstrip("\t") if dash else line) == word:
                        break
            pending = []
            out.append("\n")
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def split(cmd):
    lex = shlex.shlex(strip_text(cmd).replace("\n", " ; "), posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""  # strip_text cut the comments line by line; the lexer would cut to the end of the JOINED line
    toks = []
    for tok in lex:
        if len(tok) > 1 and tok not in OPERATORS and all(c in "();<>|&" for c in tok):
            while tok:  # a run of operators with no space between them
                op = next(o for o in OPERATORS if tok.startswith(o))
                toks.append(op)
                tok = tok[len(op):]
        else:
            toks.append(tok)
    return toks


def judge(cmd, wrote=None, depth=0):
    """(hit, wrote): hit = the write that a later recycle call follows, or None; wrote = the first write seen so far."""
    parts, cur = [], []
    for tok in split(cmd):
        if tok in SEPARATORS:
            parts.append(cur)
            cur = []
        else:
            cur.append(tok)
    parts.append(cur)
    for part in parts:
        words, redirect, i = [], None, 0
        while i < len(part):
            tok = part[i]
            if tok in OUT_REDIRECTS:
                target = part[i + 1] if i + 1 < len(part) else None
                if target and target != "/dev/null" and target != "-" and not (tok == ">&" and target.isdigit()):
                    redirect = redirect or "%s %s" % (tok, target)
                i += 2
            elif tok in IN_REDIRECTS:
                i += 2
            else:
                words.append(tok)
                i += 1
        while words and words[0] in RESERVED:
            words.pop(0)
        dry = False
        while words and ASSIGN.match(words[0]):
            dry = dry or (words[0].startswith("DRY_RUN=") and len(words[0]) > len("DRY_RUN="))
            words.pop(0)
        noexec = False
        while words:
            name = base(words[0])
            if name in SHELLS:
                words.pop(0)
                while words and words[0].startswith("-"):
                    flag = words.pop(0)
                    if flag == "-n":
                        noexec = True
                    elif flag.endswith("c") and not flag.startswith("--") and words:
                        if depth < MAX_DEPTH:
                            hit, wrote = judge(words.pop(0), wrote, depth + 1)
                            if hit:
                                return hit, wrote
                        words = []
            elif name in PREFIXES:
                words.pop(0)
                while words and (words[0].startswith("-") or ASSIGN.match(words[0]) or (name == "timeout" and re.match(r"^[0-9.]+[smhd]?$", words[0]))):
                    if words[0].startswith("DRY_RUN=") and len(words[0]) > len("DRY_RUN="):
                        dry = True
                    if words[0] in VALUE_FLAGS.get(name, ()):
                        words.pop(0)
                    if words:
                        words.pop(0)
            else:
                break
        if not words:
            wrote = wrote or redirect
            continue
        name = base(words[0])
        inner = None  # a command text this part runs: the words of eval, or the remote command of ssh
        if name == "eval":
            inner = " ".join(words[1:])
        elif name == "ssh":
            k = 1
            while k < len(words) and words[k].startswith("-"):
                k += 2 if words[k] in VALUE_FLAGS["ssh"] else 1
            inner = " ".join(words[k + 1:])  # words[k] is the host
        elif name in ("source", ".") and len(words) > 1:
            name = base(words[1])  # sourcing the launcher runs it
        if inner is not None:
            if depth < MAX_DEPTH and not noexec and not dry:
                hit, wrote = judge(inner, wrote, depth + 1)
                if hit:
                    return hit, wrote
            wrote = wrote or redirect
            continue
        if name == TARGET:
            if wrote and not noexec and not dry:
                return wrote, wrote
            continue  # its own redirect is the launcher's log, not a write before it
        if name in WRITE_CMDS:
            wrote = wrote or name
        elif name == "sed" and any(w == "--in-place" or w.startswith("--in-place=") or re.match(r"^-[A-Za-z]*i", w) for w in words[1:]):
            wrote = wrote or "sed -i"
        elif name == "git":
            rest, k = words[1:], 0
            while k < len(rest) and rest[k].startswith("-"):
                k += 2 if rest[k] in ("-C", "-c") else 1
            if k < len(rest) and rest[k] in GIT_WRITES:
                wrote = wrote or "git %s" % rest[k]
        wrote = wrote or redirect
    return None, wrote


def main():
    try:
        hook = json.load(sys.stdin)
        if hook.get("tool_name") != "Bash":
            return 0
        command = hook.get("tool_input", {}).get("command")
        if not isinstance(command, str) or TARGET not in command:
            return 0
        cwd = hook.get("cwd") if isinstance(hook.get("cwd"), str) else None
        if not load_lib("kitgate").enabled(cwd):
            return 0
        hit, _ = judge(command)
    except Exception:  # fail open: a broken hook must never block all work
        return 0
    if hit:
        print(MSG.format(write=hit), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "recycle-after-write-guard") if _run else main())
