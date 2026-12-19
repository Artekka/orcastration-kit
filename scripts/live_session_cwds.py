#!/usr/bin/env python3
"""live_session_cwds.py (orcastration-kit): print "<pid>\t<folder>" for every LIVE Claude Code session on this host, its folder being where the session
stands NOW (the folder its Bash tool runs the next command in).

Why: scripts/lib-builder-worktree.sh keeps a worktree that a process has as its cwd, but a Claude session is not such a process between
two commands: its own process stays in the folder it was launched from (the main checkout), and its Bash shell lives only while a
command runs. A merge's cleanup removed an idle builder's tree (a builder waiting on a READ), and the session's shell fell back to the
main checkout. The session's folder is recorded in its transcript: every entry carries "cwd".

Sources, per config dir ($CLAUDE_CONFIG_DIR, ~/.claude, and every ~/.claude-* folder that holds a sessions/ folder, one per
account, found by its <pid>.json records; see docs/MULTI-ACCOUNT.md):
  <config>/sessions/<pid>.json         the live registry: pid, sessionId, procStart, cwd (the launch folder)
  <config>/projects/*/<sessionId>.jsonl the transcript; its LAST "cwd" is the session's folder now
Live = <proc root>/<pid> exists and, when both are known, its start time (field 22 of <proc root>/<pid>/stat) equals the record's
procStart (a reused pid is not the session). No transcript yet: the record's launch "cwd". A transcript whose WHOLE text holds no "cwd" yet (launch metadata only: no tool has run) gives the record's launch "cwd".
A LIVE session that cannot be read (its
record torn, its transcript unreadable or holding no "cwd", no folder at all) prints "<pid>\t?": it may stand in any tree.
An unreadable record or transcript is skipped (one line on stderr); it never stops the others. A sessions folder that is there and cannot
be listed is exit 3 (the caller keeps every tree: a session it cannot see might stand in one). Exit 0 otherwise, 2 on a usage error.

Seams (tests): BW_PROC_ROOT (default /proc), BW_CLAUDE_CONFIG_DIRS (":"-separated; default the folders above that exist).
No /proc (macOS): no session reads as live, so nothing is printed and the caller falls back to its other checks.
Reads only; never signals or writes anything.
"""
import glob
import json
import os
import re
import sys

sys.dont_write_bytecode = True

CWD_RE = re.compile(rb'"cwd":"((?:[^"\\]|\\.)*)"')
TAIL_STEP = 256 * 1024
TAIL_MAX = 16 * 1024 * 1024  # one tool result can be large; stop looking after this much of the file's end
UNKNOWN = "?"  # the folder of a live session that cannot be read: the caller keeps every tree for it


def has_pid_records(d):
    try:
        return any(re.fullmatch(r"[0-9]+\.json", n) for n in os.listdir(os.path.join(d, "sessions")))
    except OSError:
        return False


def config_dirs():
    env = os.environ.get("BW_CLAUDE_CONFIG_DIRS")
    if env is not None:
        cands = [d for d in env.split(":") if d]
    else:
        home = os.path.expanduser("~")
        cands = [os.environ.get("CLAUDE_CONFIG_DIR") or "", os.path.join(home, ".claude")]
        # an account folder holds <pid>.json records; another tool's folder that happens to have a sessions/ folder does not
        cands += sorted(d for d in glob.glob(os.path.join(home, ".claude-*")) if has_pid_records(d))
    out = []
    for d in cands:
        if d and os.path.isdir(d):
            r = os.path.realpath(d)
            if r not in out:
                out.append(r)
    return out


def start_time(proc_root, pid):
    """Field 22 (starttime) of <proc root>/<pid>/stat, or None when it cannot be read."""
    try:
        with open(os.path.join(proc_root, str(pid), "stat"), "rb") as fh:
            text = fh.read().decode("utf-8", "replace")
    except OSError:
        return None
    rest = text.rsplit(")", 1)[-1].split()
    # rest[0] is field 3 (state), so field 22 is rest[19]
    return rest[19] if len(rest) > 19 else None


def last_cwd(path):
    """(read, cwd, whole): the last "cwd" value in a transcript, read from its end. read=False when the file cannot be read;
    cwd=None when the scanned end holds none; whole=True when the scan covered the WHOLE file (so it holds no "cwd" at all)."""
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as fh:
            span = min(TAIL_STEP, size)
            while True:
                fh.seek(size - span)
                found = CWD_RE.findall(fh.read(span))
                if found:
                    return True, json.loads(b'"' + found[-1] + b'"'), span >= size
                if span >= size or span >= TAIL_MAX:
                    return True, None, span >= size
                span = min(span * 4, size, TAIL_MAX)
    except (OSError, ValueError) as e:
        print(f"live-session-cwds: cannot read {path}: {type(e).__name__}", file=sys.stderr)
        return False, None, False


def transcript(config, session_id):
    paths = glob.glob(os.path.join(config, "projects", "*", f"{session_id}.jsonl"))
    if not paths:
        return None
    return max(paths, key=lambda p: os.path.getmtime(p))


def main():
    if len(sys.argv) > 1:
        print("usage: live-session-cwds.py   (seams: BW_PROC_ROOT, BW_CLAUDE_CONFIG_DIRS)", file=sys.stderr)
        return 2
    proc_root = os.environ.get("BW_PROC_ROOT") or "/proc"
    seen = set()
    for config in config_dirs():
        reg = os.path.join(config, "sessions")
        if not os.path.isdir(reg):
            continue
        try:
            names = os.listdir(reg)
        except OSError as e:
            print(f"live-session-cwds: cannot list {reg}: {type(e).__name__}", file=sys.stderr)
            return 3
        for n in sorted(n for n in names if n.endswith(".json")):
            rec_path = os.path.join(reg, n)
            stem = n[: -len(".json")]
            named_pid = int(stem) if stem.isdigit() else None
            try:
                with open(rec_path, "rb") as fh:
                    rec = json.load(fh)
                pid = int(rec["pid"])
            except (OSError, ValueError, KeyError, TypeError) as e:
                # a LIVE pid (its file name) whose record cannot be read may stand in any tree: cannot tell.
                if named_pid is not None and named_pid not in seen and os.path.isdir(os.path.join(proc_root, str(named_pid))):
                    print(f"live-session-cwds: cannot read the record of live pid {named_pid}: {type(e).__name__}", file=sys.stderr)
                    seen.add(named_pid)
                    print(f"{named_pid}\t{UNKNOWN}")
                else:
                    print(f"live-session-cwds: skipped {rec_path}: {type(e).__name__}", file=sys.stderr)
                continue
            if pid in seen or not os.path.isdir(os.path.join(proc_root, str(pid))):
                continue
            want = rec.get("procStart")
            have = start_time(proc_root, pid)
            if want is not None and have is not None and str(want) != have:
                continue  # the pid was reused: the recorded session is gone
            cwd = None
            sid = rec.get("sessionId")
            t = transcript(config, sid) if isinstance(sid, str) and sid else None
            if t:
                read, cwd, whole = last_cwd(t)
                if read and not cwd and whole:
                    # the WHOLE transcript holds no "cwd" (only launch metadata lines: a
                    # session in its first seconds). No tool has run, so the session still stands where it was launched: the
                    # record's launch folder. Before, this was "?" and kept EVERY tree while any session launched or recycled.
                    cwd = rec.get("cwd")
                if not read or not cwd:
                    # never the launch folder for a session whose transcript holds a "cwd" we cannot reach or that
                    # cannot be read: it may have moved (the whole-transcript-without-cwd case above is the one exception).
                    seen.add(pid)
                    print(f"{pid}\t{UNKNOWN}")
                    continue
            else:
                cwd = rec.get("cwd")  # no transcript yet: a fresh session still stands where it was launched
            if isinstance(cwd, str) and cwd and "\t" not in cwd and "\n" not in cwd:
                seen.add(pid)
                print(f"{pid}\t{cwd}")
            else:
                seen.add(pid)
                print(f"{pid}\t{UNKNOWN}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
