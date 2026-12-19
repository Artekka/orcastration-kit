#!/usr/bin/env python3
"""pkill -f guard: a Claude Code PreToolUse hook (Bash) that refuses `pkill -f` / `pkill --full`.

Why: sibling sessions share one host and often one command line (a gate, a test run, a tmux pane), so a pattern kill takes down
another session's work. A text rule ("never pkill -f by pattern") kept being broken; a rule that keeps being broken needs a
mechanism, so this hook refuses the command before it runs. NO-OP unless the kit's safety guards are on (hooks/lib/kitgate.py).

Refused (exit 2, ONE stderr line naming the rule and the safe form): a `pkill` command with `--full`, or a short flag cluster that holds
`f`, in any position: `-f`, `-9f`, `-fi`, `-u x -f`, `-TERM -f`, `pkill pat -f`. The command is found inside `;`/`&&`/`|` chains, subshells,
`bash -c`/`eval`, `$(...)`, backticks, env prefixes and wrappers (sudo, timeout, nohup ...).
Allowed: pkill by exact name or with -x, `pkill -u f` (f is the user name), `pkill -uf` (-u takes `f` as its value), `pgrep -f` alone (read-only),
`kill <pid>`, `killall`, and any text that only MENTIONS pkill -f (echo, grep, a commit message, a heredoc body, a comment).
Parsing is hooks/lib/shellscan.py. Anything unreadable FAILS OPEN (exit 0).
No override: the rule has no legitimate exception, the safe form always exists (find the exact pid, `kill <pid>`).

ALSO covered: the remote command of `ssh` (plain, quoted, after `sudo`/`sh -c`, options before or after the host): every word after `ssh` is
looked at, a word named pkill starts a pkill command, a quoted remote string is judged like `bash -c`. Cost: a host or option value
literally named "pkill" followed by -f is refused (harmless direction). ssh's own options are not modeled. Also `--f`, `--fu`, `--ful` (getopt_long takes any
unique prefix of --full).

ALSO refused: the same pattern kill without the word pkill, a `kill` fed from a PATTERN SOURCE. A pattern source is `pgrep` with
-f/--full (flags parsed as for pkill; -d also takes a value) or `ps` together with grep/egrep/fgrep/awk in one command line.
  R1: a `kill` argument holds a $(...) or backtick substitution that runs a pattern source (`kill $(pgrep -f x)`).
  R2: a `kill` target expands a variable the command line filled from a pattern source (`P=$(pgrep -f x); kill $P`, `Q=$P`, `for p in
      $(pgrep -f x); do kill $p; done`, `read p` in a line that holds a source: `pgrep -f x | while read p; do kill $p; done`), or xargs runs
      a target-less kill in such a line (`pgrep -f x | xargs kill`, `ps aux | grep x | awk '{print $2}' | xargs kill`). A `case` filter on
      the loop does not lift it: the candidates still came from a pattern.
Allowed: `kill -0` / `kill -s 0` (an existence probe, no signal: wait loops), a literal pid after a look (`pgrep -f x; kill 4321`), a pid
from elsewhere in a line that also looks (`kill $(cat pidfile)`, `P=$!; ...; kill $P`), `kill $(pgrep -x name)` and `kill $(pgrep name)`
(by name, as pkill by name is), `kill $(pidof name)`, a pattern source with no kill.
A `ps` that selects by exact name or pid (-C, -p, -q, --pid, --ppid) is no pattern source.
Also: a double-quoted `bash -c` / `eval` string (its $(...) and an escaped dollar sign as the inner shell sees them), xargs with a
replace string (-I{}, -i, --replace), GNU parallel, `set -- $(...)` ($1 ... $@), mapfile/readarray, declare/local/typeset/export assignments.
Limits: a pid carried through a file, an earlier separate command, a variable derived by another command (`pp=$(ps -o ppid= -p $p)`),
or a kill inside a function or alias, is not followed.

STATED LIMITS (a guard against accidents, not a sandbox). NOT modeled, so these pass: aliases and wrapper functions, a flag built by
substitution (`pkill $F x`), a script file that runs pkill -f internally, `find -exec pkill -f`, `watch pkill -f`, `coproc`,
`bash <<EOF` bodies (heredoc bodies are dropped), nesting deeper than 6, `python -c` / `node -e` that shell out, ssh through a
ProxyCommand or a config alias that runs a command, a remote command whose pkill name is built by the remote shell, and ssh options
that carry a command (`-o RemoteCommand=...`, `-o LocalCommand=...`).
"""
import importlib.util
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MAX_DEPTH = 6
# pkill short options whose value is the NEXT word (or the rest of the cluster): letters after one of these are a value, not flags.
# Checked against `pkill --help` (procps-ng 4.0.4): -q -g -G -O -P -s -t -u -U -F -r take a value; -c (--count) does not.
VALUE_SHORT = set("qgGOPstuUFr")
# pkill long options whose value is the NEXT word when not attached with `=` (`--ns 1`, `--signal TERM`).
VALUE_LONG = {
    "--ns", "--nslist", "--cgroup", "--signal", "--queue", "--pgroup", "--group", "--session", "--terminal",
    "--euid", "--uid", "--pidfile", "--runstates", "--older", "--parent",
}
# pgrep shares pkill's options and adds -d/--delimiter (a value) for its output.
PGREP_VALUE_SHORT = VALUE_SHORT | {"d"}
PGREP_VALUE_LONG = VALUE_LONG | {"--delimiter"}
# `ps` piped through one of these is a pattern match over every command line, like pgrep -f.
PS_FILTERS = {"grep", "egrep", "fgrep", "awk", "gawk", "mawk"}
# ps options that select by exact command name or by pid (`-C tail`, `-p 12`, `--ppid=3`): such a ps is no pattern source.
PS_SELECT = re.compile(r"-[Cpq]\S*$|--(?:pid|ppid|quick-pid)(?:=\S*)?$")
# kill options whose value is the next word (`kill -s KILL 12`, `kill -n 9 12`).
KILL_VALUE_OPTS = {"-s", "-n", "--signal"}
LITERAL_TARGET = re.compile(r"-?\d+|%\S*")
KILL_MSG = (
    "pkill-full-guard: REFUSED `kill` fed from `{src}`: a pattern (pgrep -f, ps | grep) matches every session's command line, and sibling sessions share the host "
    "(never pkill -f by pattern; a kill fed from a pattern is the same kill). Look with `pgrep -af <pattern>` (read-only), "
    "then `kill <pid>` with the exact pid."
)
MSG = (
    "pkill-full-guard: REFUSED `pkill {form}`: a pattern kill matches every session's command line, and sibling sessions share the host "
    "(never pkill -f by pattern). Find the exact pid (`pgrep -f <pattern>` to look, it is read-only), then `kill <pid>`."
)


def load_lib(name):
    """A sibling module under hooks/lib, loaded by path (python3 -I keeps this script's directory off sys.path)."""
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, "lib", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def full_flag(args, value_short=VALUE_SHORT, value_long=VALUE_LONG):
    """The offending flag of a pkill argument list (`-9f`, `--full`), or None. Stops at `--`; skips the value of -u/-U/..."""
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--":
            return None
        if a in value_long:
            i += 2
            continue
        if a.startswith("--") and "--full".startswith(a):
            return a  # getopt_long takes any unique prefix; `--f` is the only long option starting with f (checked on this host)
        if a.startswith("-") and not a.startswith("--") and len(a) > 1:
            for k, ch in enumerate(a[1:]):
                if ch == "f":
                    return a
                if ch in value_short:
                    if k == len(a) - 2:
                        i += 1  # value is the next word (`-u x`); attached (`-uf`) is consumed by the rest of this cluster
                    break
        i += 1
    return None


def pattern_source(sweep, command, depth=0):
    """`pgrep -f` / `ps | grep` when `command` (its substitutions and nested shells included) runs a pattern source, else None."""
    text, subs, _ = sweep.scan(sweep.strip_heredocs(command))
    if depth < MAX_DEPTH:
        for body in subs:
            src = pattern_source(sweep, body, depth + 1)
            if src:
                return src
    names = set()
    for words in map(sweep.strip_redirects, sweep.simple_commands(text)):
        if depth < MAX_DEPTH:
            for inner in sweep.nested_commands(words):
                src = pattern_source(sweep, inner, depth + 1)
                if src:
                    return src
        start, _ = sweep.command_start(words)
        if start >= len(words):
            continue
        name = words[start].rsplit("/", 1)[-1]
        if name == "ps" and any(PS_SELECT.match(a) for a in words[start + 1 :]):
            continue  # `ps -C name` / `ps -p pid` selects by exact name or pid, like pkill by name: not a pattern source
        names.add(name)
        if name == "pgrep":
            flag = full_flag(words[start + 1 :], PGREP_VALUE_SHORT, PGREP_VALUE_LONG)
            if flag:
                return "pgrep " + flag
    if "ps" in names and names & PS_FILTERS:
        return "ps | " + sorted(names & PS_FILTERS)[0]
    return None


def kill_targets(args):
    """The target words of a `kill` argument list (options and their values dropped; everything after `--` is a target)."""
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if a == "--":
            return out + list(args[i + 1 :])
        if a in KILL_VALUE_OPTS:
            i += 2
            continue
        if a.startswith("-") and not LITERAL_TARGET.fullmatch(a) and not any(c in a for c in "$`") and "__SUB__" not in a:
            i += 1  # -9, -TERM, -l, -L, --signal=X (a `-$P` or `-$(...)` is a process-group target, not an option)
            continue
        if a.startswith("-") and a[1:].isdigit() and not out:
            i += 1  # a leading -9 is a signal; `kill -- -1234` (a group) is handled at `--`
            continue
        out.append(a)
        i += 1
    return out


def sub_source(sweep, word, subs):
    """The pattern source a $(...) / backtick placeholder in `word` runs, else None."""
    for k in re.findall(re.escape(sweep.SUB) + r"(\d+)__", word):
        src = pattern_source(sweep, subs[int(k)]) if int(k) < len(subs) else None
        if src:
            return src
    return None


def tainted_ref(word, tainted):
    """The tainted variable `word` expands (`$p`, `${p}`, `-$p`), else None."""
    for name in re.findall(r"\$\{?([A-Za-z_][A-Za-z0-9_]*|[0-9@*])", word):
        if name in tainted:
            return name
    return None


def signal_zero(args):
    """True for `kill -0` / `kill -s 0` / `kill -n 0`: an existence probe that sends no signal (wait loops use it)."""
    for i, a in enumerate(args):
        if a == "--":
            return False
        if a in ("-0", "-SIG0"):
            return True
        if a in KILL_VALUE_OPTS and i + 1 < len(args) and args[i + 1] in ("0", "SIG0"):
            return True
    return False


def kill_feed(sweep, words, start, subs, tainted, line_src):
    """The pattern source that feeds this `kill`, else None. R1: an argument holds a substitution that runs one. R2: a target expands a
    variable the command line filled from one (an assignment, a `for` list, a `read` in a piped line), or xargs runs the kill with no
    target in a line that holds one. `kill -0` sends nothing and passes."""
    args = words[start + 1 :]
    if signal_zero(args):
        return None
    for w in args:  # every argument, not only targets: `kill -9 -$(pgrep -f x)` reads like an option
        src = sub_source(sweep, w, subs)
        if src:
            return src
    targets = kill_targets(args)
    for w in targets:
        name = tainted_ref(w, tainted)
        if name:
            return tainted[name]
    if line_src and any(w.rsplit("/", 1)[-1] == "xargs" for w in words[:start]):
        return line_src  # xargs feeds stdin to the kill: as extra targets, or through -I{} / -i / --replace whatever the kill's own words say
    return None


def taint(sweep, words, start, subs, tainted, line_src):
    """Record the variables this simple command fills from a pattern source (NAME=$(pgrep -f x), for NAME in $(...), read NAME)."""
    for w in words[:start]:
        if sweep.ASSIGN.match(w):
            name, value = w.split("=", 1)
            src = sub_source(sweep, value, subs) or tainted.get(tainted_ref(value, tainted) or "")
            if src:
                tainted[name] = src
    if start >= len(words):
        return
    name = words[start].rsplit("/", 1)[-1]
    if name == "for" and start + 1 < len(words):
        rest = words[start + 2 :]
        for w in rest[1:] if rest[:1] == ["in"] else []:
            src = sub_source(sweep, w, subs) or tainted.get(tainted_ref(w, tainted) or "")
            if src:
                tainted[words[start + 1]] = src
                break
    elif name in ("declare", "local", "typeset", "export", "readonly"):
        taint(sweep, words[start + 1 :], len(words) - start - 1, subs, tainted, line_src)  # `declare P=$(...)`: its words are assignments
    elif name == "set":
        for w in words[start + 1 :]:  # `set -- $(pgrep -f x)` fills $1, $2 ... and $@
            if sub_source(sweep, w, subs) or tainted_ref(w, tainted):
                src = sub_source(sweep, w, subs) or tainted[tainted_ref(w, tainted)]
                for k in "123456789@*":
                    tainted[k] = src
                break
    elif name in ("read", "readarray", "mapfile") and line_src:
        for w in words[start + 1 :]:
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", w):
                tainted[w] = line_src


def nested_text(sweep, inner, subs):
    """The text a `bash -c` / `eval` string runs: put back each $(...) the outer scan replaced inside double quotes (the outer shell
    expands it), and drop the backslash of an escaped dollar sign or backtick (the outer shell removes it, the inner shell then expands)."""
    inner = re.sub(re.escape(sweep.SUB) + r"(\d+)__", lambda m: "$(" + subs[int(m.group(1))] + ")" if int(m.group(1)) < len(subs) else "", inner)
    return inner.replace("\\$", "$").replace("\\`", "`")


def judge(sweep, command, depth=0):
    """The refusal message of the first pattern kill in `command` (`pkill -f`, or a kill fed from a pattern source), else None."""
    text, subs, _ = sweep.scan(sweep.strip_heredocs(command))
    line_src = pattern_source(sweep, command, depth)  # computed once per level: the read and xargs rules need it
    tainted = {}  # variable name -> the pattern source that filled it, in command order
    # Both are coarse in the harmless direction: the source counts for the whole line, and a taint is never cleared by a reassignment.
    if depth < MAX_DEPTH:
        for body in subs:
            hit = judge(sweep, body, depth + 1)
            if hit:
                return hit
    for words in map(sweep.strip_redirects, sweep.simple_commands(text)):
        if depth < MAX_DEPTH:
            for inner in sweep.nested_commands(words):
                hit = judge(sweep, nested_text(sweep, inner, subs), depth + 1)
                if hit:
                    return hit
        start, _ = sweep.command_start(words)
        taint(sweep, words, start, subs, tainted, line_src)
        if start >= len(words):
            continue
        # `$(true)pkill` is a command word that expands to `pkill`: the scan leaves a placeholder in front of the name, so drop it
        # (an empty or unknown substitution reads as pkill: a refusal in the harmless direction)
        name = re.sub(r"^(?:__SUB__\d+__)+", "", words[start].rsplit("/", 1)[-1])
        if name == "pkill":
            flag = full_flag(words[start + 1 :])
            if flag:
                return MSG.format(form=flag + " ...")
        elif name == "kill":
            src = kill_feed(sweep, words, start, subs, tainted, line_src)
            if src:
                return KILL_MSG.format(src=src)
        elif name == "parallel" and line_src and "kill" in [w.rsplit("/", 1)[-1] for w in words[start + 1 :]]:
            return KILL_MSG.format(src=line_src)  # GNU parallel runs its command once per stdin line, like xargs
        elif name == "ssh" and depth < MAX_DEPTH:
            # ssh takes options after the host too, so its options are NOT modeled: every later word is looked at. A word whose
            # basename is pkill starts a pkill command; a word with a space is a quoted remote command, judged like `bash -c`.
            for k in range(start + 1, len(words)):
                w = words[k]
                # the remote shell RE-JOINS the words after the host with spaces and parses the result, so a word can end a command that
                # another word starts (`ssh h "x=1;pkill" -f y`, `ssh h true\;pkill -f x`): judge the joined tail as shell text too
                hit = judge(sweep, " ".join(words[k:]), depth + 1)
                if hit:
                    return hit
                if w.rsplit("/", 1)[-1] == "pkill":
                    flag = full_flag(words[k + 1 :])
                    if flag:
                        return MSG.format(form=flag + " ...")
                elif any(c.isspace() for c in w):
                    hit = judge(sweep, w, depth + 1)
                    if hit:
                        return hit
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
        hit = judge(load_lib("shellscan"), command)
    except Exception:  # fail open: a broken hook must never block all work
        return 0
    if hit:
        print(hit, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    try:  # one line in the shared block log per block (hooks/lib/blocklog.py); a logger that cannot load changes nothing
        _run = load_lib("blocklog").run
    except Exception:
        _run = None
    sys.exit(_run(main, "pkill-full-guard") if _run else main())
