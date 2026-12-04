#!/usr/bin/env python3
"""The worker behind scripts/where-to-run.sh (read that file's header for the contract and the numbers).

This file is ALSO the program the probe pipes to `python3 - --probe` on the second machine, so it imports nothing of
the kit and its probe path reads no number of where-to-run.sh: the second machine needs no kit at the caller's version.
"""
import json
import os
import re
import subprocess
import sys
import time

PROC = os.environ.get("WTR_PROC_ROOT") or "/proc"
MACHINES = ("here", "second")
KINDS = ("session", "gate", "browser", "suite")
TARGET_RE = re.compile(r"^[A-Za-z0-9._@:-]+$")  # a plain ssh target; never starts with a dash (checked apart)
REPO_RE = re.compile(r"^[A-Za-z0-9._/$~ -]+$")
DEFAULTS = {
    "WTR_N_FLOOR_PCT": 15.0,   # the memory floor: this share of the machine's memory ...
    "WTR_N_FLOOR_MB": 3072.0,  # ... or this many MB, whichever is larger, must be available
    "WTR_N_BUSY": 0.50,        # --on refuses a machine at this load a core or more ...
    "WTR_N_GAP": 0.25,         # ... when it is also this much above the other machine
    "WTR_N_STALE_S": 60.0,     # a reading of the second machine older than this is read again
    "WTR_N_PENDING_S": 120.0,  # a noted launch counts as load for this long
    "WTR_N_NOTE_LOAD": 1.0,    # how much load one noted launch counts as
    "WTR_N_SSH_S": 5.0,        # the ssh connect timeout of a probe
}


class Stop(Exception):
    def __init__(self, code, text):
        super().__init__(text)
        self.code = code


def n(name):
    try:
        return float(os.environ[name])
    except (KeyError, ValueError):
        return DEFAULTS[name]


def now():
    try:
        return int(os.environ["WTR_NOW"])
    except (KeyError, ValueError):
        return int(time.time())


def read(path):
    with open(path, "r", errors="replace") as f:
        return f.read()


# ---------------------------------------------------------------- this machine


def d_state():
    """How many tasks sit in uninterruptible sleep. The state is the first field after the LAST ')': comm may hold both."""
    count = 0
    try:
        names = os.listdir(PROC)
    except OSError:
        return 0
    for name in names:
        if not name.isdigit():
            continue
        try:
            stat = read(os.path.join(PROC, name, "stat"))
        except OSError:
            continue
        if stat.rpartition(")")[2].split()[:1] == ["D"]:
            count += 1
    return count


def sessions():
    """Claude sessions the kit's launchers started (`claude --name <Name> ...`). Counted for the status line, never capped."""
    count = 0
    try:
        names = os.listdir(PROC)
    except OSError:
        return 0
    for name in names:
        if not name.isdigit():
            continue
        try:
            with open(os.path.join(PROC, name, "cmdline"), "rb") as f:
                argv = f.read().split(b"\0")
        except OSError:
            continue
        if len(argv) >= 2 and os.path.basename(argv[0]) == b"claude" and argv[1] == b"--name":
            count += 1
    return count


def cores():
    try:
        c = len(re.findall(r"(?m)^processor\s*:", read(os.path.join(PROC, "cpuinfo"))))
    except OSError:
        c = 0
    return c or os.cpu_count() or 1


def probe():
    """This machine's reading. Stop(69) on a system with no /proc (not Linux, not WSL)."""
    try:
        raw = float(read(os.path.join(PROC, "loadavg")).split()[0])
        mem = dict(re.findall(r"(?m)^(MemTotal|MemAvailable):\s+(\d+) kB", read(os.path.join(PROC, "meminfo"))))
        total, avail = int(mem["MemTotal"]), int(mem["MemAvailable"])
    except (OSError, ValueError, IndexError, KeyError):
        raise Stop(69, "where-to-run: this system gives no load reading (no %s/loadavg or meminfo): placement by load "
                       "works on Linux and WSL only; sessions still start on this machine" % PROC)
    # A task stuck in D state uses no CPU but counts in the load average (gate-throttle.sh's own rule): take off the
    # tasks that are still in D state a moment later.
    d = d_state()
    try:
        gap = float(os.environ.get("WTR_DSTATE_GAP", "1"))
    except ValueError:
        gap = 1.0
    if d and gap > 0:
        time.sleep(gap)
        d = min(d, d_state())
    return {"ok": True, "load": round(max(0.0, raw - d), 2), "cores": cores(), "mem_total_kb": total,
            "mem_avail_kb": avail, "sessions": sessions()}


# ---------------------------------------------------------------- the second machine


def repo_dir():
    for key in ("WTR_REPO", "REPO_DIR"):
        if os.environ.get(key):
            return os.environ[key]
    try:
        out = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=10)
        if out.returncode == 0 and out.stdout.strip():
            return out.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    return os.getcwd()


def team_conf():
    return os.path.join(repo_dir(), "docs", "orchestration", "ORCHESTRATION.md")


def team_value(key):
    """One value of the `team:` block (the same shape scripts/lib-launch.sh reads). '' when absent or a <placeholder>."""
    try:
        lines = read(team_conf()).splitlines()
    except OSError:
        return ""
    start, end = team_block(lines)
    for line in lines[start:end]:
        m = re.match(r"^\s+([a-z_]+):\s*(\S*)", line)
        if m and m.group(1) == key:
            return "" if m.group(2).startswith("<") else m.group(2)
    return ""


def team_block(lines):
    """(first line after `team:`, one past the block's last key line). An indented comment line, or blank lines that
    more keys follow, do not end the block; (0, 0) when there is no block."""
    start = next((i + 1 for i, line in enumerate(lines) if re.match(r"^team:\s*$", line)), None)
    if start is None:
        return 0, 0
    end = i = start
    while i < len(lines):
        if re.match(r"^\s+[a-z_]+:", lines[i]):
            end = i + 1
        elif not re.match(r"^\s*(#.*)?$", lines[i]):
            break
        i += 1
    return start, end


def check_target(host, source):
    if host.startswith("-") or not TARGET_RE.match(host):
        raise Stop(64, "where-to-run: the second host from %s is not a plain ssh target (letters, digits, . _ @ : -), "
                       "for example you@192.168.1.20" % source)
    return host


def second_host():
    env = os.environ.get("KIT_SECOND_HOST", "")
    if env:
        return check_target(env, "KIT_SECOND_HOST")
    team = team_value("second_host")
    return check_target(team, "the team block (second_host)") if team else ""


def second_repo():
    """Where the project lives on the second machine: KIT_SECOND_REPO, the team block's second_repo, else the same
    place under the home folder as here (a clone at the same path is the documented setup)."""
    path = os.environ.get("KIT_SECOND_REPO") or team_value("second_repo")
    if not path:
        here, home = os.path.realpath(repo_dir()), os.path.realpath(os.path.expanduser("~"))
        path = "$HOME/" + os.path.relpath(here, home) if here.startswith(home + os.sep) else here
    if path == "~" or path.startswith("~/"):
        path = "$HOME" + path[1:]   # the far shell expands $HOME inside double quotes; it would not expand a quoted ~
    if not REPO_RE.match(path) or path.startswith("-"):
        raise Stop(64, "where-to-run: the second machine's project folder is not a plain path: %r" % path)
    return path


def ssh(host, remote, stdin_text, timeout):
    """Run one command on the second machine. Returns (exit code, stdout, stderr). No password prompt (BatchMode)."""
    prog = os.environ.get("WTR_SSH") or "ssh"
    argv = [prog, "-o", "BatchMode=yes", "-o", "ConnectTimeout=%d" % n("WTR_N_SSH_S"), host, remote]
    try:
        out = subprocess.run(argv, input=stdin_text, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return 255, "", "Connection timed out"
    except (OSError, subprocess.SubprocessError) as err:
        return 255, "", str(err)
    return out.returncode, out.stdout, out.stderr


def state_dir():
    d = os.environ.get("WTR_DIR")
    if not d:
        raise Stop(70, "where-to-run: no state folder (WTR_DIR); run this through scripts/where-to-run.sh")
    return d


def dry():
    """WTR_DRY=1: a launcher's dry run asks. The answer is the same; nothing is written, not even the state folder."""
    return os.environ.get("WTR_DRY") == "1"


def write_state(name, text):
    if dry():
        return
    d = state_dir()
    try:
        os.makedirs(d, exist_ok=True)
        tmp = os.path.join(d, name + ".%d.tmp" % os.getpid())
        with open(tmp, "w") as f:
            f.write(text)
        os.replace(tmp, os.path.join(d, name))
    except OSError as err:
        # The answer does not depend on the state folder: say it once and go on.
        print("where-to-run: cannot write %s in the state folder %s (%s); the answer below does not use it" % (
            name, d, err.strerror or err), file=sys.stderr)


def valid(reading):
    try:
        return (reading.get("ok") is True and float(reading["load"]) >= 0 and int(reading["cores"]) >= 1
                and int(reading["mem_total_kb"]) > 0 and int(reading["mem_avail_kb"]) >= 0)
    except (AttributeError, KeyError, TypeError, ValueError):
        return False


def second_reading(host):
    """The second machine's reading, or None. ONE ssh call when the cached reading is older than WTR_N_STALE_S."""
    cache = os.path.join(state_dir(), "second.json")
    try:
        c = json.loads(read(cache))
        if c.get("host") == host and 0 <= now() - int(c["at"]) <= n("WTR_N_STALE_S"):
            if c.get("dead") is True:
                return None   # it did not answer less than a minute ago: no second 5 s wait on every launch
            if valid(c["reading"]):
                return c["reading"]
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        pass
    try:
        source = read(os.path.realpath(__file__))
    except (OSError, NameError):
        return None
    code, out, _err = ssh(host, "python3 - --probe", source, n("WTR_N_SSH_S") + 15)
    reading = None
    if code == 0:
        try:
            reading = json.loads(out.strip().splitlines()[-1])
        except (ValueError, IndexError):
            reading = None
    if not valid(reading):
        write_state("second.json", json.dumps({"host": host, "at": now(), "reading": None, "dead": True}))
        return None
    write_state("second.json", json.dumps({"host": host, "at": now(), "reading": reading}))
    return reading


# ---------------------------------------------------------------- the rule


def pending(machine):
    """Launches noted on a machine in the last WTR_N_PENDING_S seconds: load the load average has not seen yet."""
    count = 0
    try:
        for line in read(os.path.join(state_dir(), "notes")).splitlines():
            parts = line.split()
            if len(parts) == 2 and parts[1] == machine and 0 <= now() - int(parts[0]) <= n("WTR_N_PENDING_S"):
                count += 1
    except (OSError, ValueError):
        pass
    return count


def note(machine):
    path = os.path.join(state_dir(), "notes")
    keep = []
    try:
        for line in read(path).splitlines():
            parts = line.split()
            if len(parts) == 2 and parts[0].isdigit() and 0 <= now() - int(parts[0]) <= n("WTR_N_PENDING_S"):
                keep.append(line)
    except OSError:
        pass
    keep.append("%d %s" % (now(), machine))
    write_state("notes", "\n".join(keep) + "\n")


def per_core(reading, machine):
    return (float(reading["load"]) + pending(machine) * n("WTR_N_NOTE_LOAD")) / int(reading["cores"])


def floor_kb(reading):
    return max(int(reading["mem_total_kb"]) * n("WTR_N_FLOOR_PCT") / 100.0, n("WTR_N_FLOOR_MB") * 1024)


def under_floor(reading):
    return int(reading["mem_avail_kb"]) < floor_kb(reading)


def gb(kb):
    return "%.1f" % (int(kb) / 1048576.0)


def floor_text(name, reading):
    return "%s is under the memory floor: %s GB available, the floor is %s GB" % (
        name, gb(reading["mem_avail_kb"]), gb(floor_kb(reading)))


def readings():
    """(here, second or None, host or '')."""
    host = second_host()
    here = probe()
    return here, (second_reading(host) if host else None), host


def warn_no_reading(host):
    print("where-to-run: WARNING: no reading of the second machine (%s): it did not answer over ssh. "
          "Check it with: scripts/where-to-run.sh --check-second" % host, file=sys.stderr)


def pick(kind):
    here, second, host = readings()
    if not host:
        if under_floor(here):
            raise Stop(4, "where-to-run: REFUSED: %s, and no second machine is set" % floor_text("this machine", here))
        print("where-to-run: here (no second machine is set; load a core %.2f)" % per_core(here, "here"))
        return
    if second is None:
        warn_no_reading(host)
        if under_floor(here):
            raise Stop(4, "where-to-run: REFUSED: %s, and the second machine gives no reading" % floor_text("this machine", here))
        print("where-to-run: here (the second machine gives no reading; load a core here %.2f)" % per_core(here, "here"))
        return
    lh, ls = per_core(here, "here"), per_core(second, "second")
    loads = "load a core: here %.2f, second %.2f" % (lh, ls)
    fh, fs = under_floor(here), under_floor(second)
    if fh and fs:
        raise Stop(4, "where-to-run: REFUSED: both machines are under the memory floor (%s; %s). Close a session or "
                      "wait for a job to end." % (floor_text("this machine", here), floor_text("the second machine", second)))
    if fh:
        print("where-to-run: second (%s; %s)" % (floor_text("this machine", here), loads))
    elif fs:
        print("where-to-run: here (%s; %s)" % (floor_text("the second machine", second), loads))
    elif ls < lh:
        print("where-to-run: second (the lower %s)" % loads)
    else:
        print("where-to-run: here (%s%s)" % ("a tie, " if ls == lh else "the lower ", loads))


def may(kind, machine):
    here, second, host = readings()
    if machine == "second" and not host:
        raise Stop(64, "where-to-run: no second machine is set (second_host in the team block, or KIT_SECOND_HOST)")
    mine, other = (here, second) if machine == "here" else (second, here)
    label = "this machine" if machine == "here" else "the second machine"
    if host and second is None:
        warn_no_reading(host)
    if mine is None:
        print("where-to-run: %s allowed (no reading of it, so nothing refuses)" % machine)
        return
    if under_floor(mine):
        raise Stop(4, "where-to-run: REFUSED: %s. Nothing overrides the memory floor." % floor_text(label, mine))
    lm = per_core(mine, machine)
    if other is not None and not under_floor(other):
        lo = per_core(other, "second" if machine == "here" else "here")
        if lm >= n("WTR_N_BUSY") and lm - lo >= n("WTR_N_GAP"):
            raise Stop(3, "where-to-run: REFUSED: %s is the busier machine (load a core %.2f against %.2f); "
                          "start the %s on the other one" % (label, lm, lo, kind))
    print("where-to-run: %s allowed (load a core %.2f)" % (machine, lm))


def status():
    here, second, host = readings()

    def line(name, r, machine):
        return "%-6s load a core %.2f (%s cores) · memory %s of %s GB available%s · %d sessions" % (
            name, per_core(r, machine), r["cores"], gb(r["mem_avail_kb"]), gb(r["mem_total_kb"]),
            " · UNDER THE FLOOR" if under_floor(r) else "", int(r.get("sessions", 0)))

    print(line("here", here, "here"))
    if not host:
        print("second no second machine is set (second_host in the team block)")
    elif second is None:
        print("second no reading of %s (check: scripts/where-to-run.sh --check-second)" % host)
    else:
        print(line("second", second, "second") + " · " + host)
    print("no session cap: load a core decides where a launch goes, the memory floor decides whether it may start")


# ---------------------------------------------------------------- setup of the second machine

CHECK_STEPS = (
    ("python3", "python3 is not installed on {host}. On it, run: sudo apt install python3 (or your system's own installer)"),
    ("tmux", "tmux is not installed on {host}. On it, run: sudo apt install tmux. Sessions on a second machine run inside tmux."),
    ("claude", "Claude Code is not installed on {host}, or it is not on the PATH of a login shell. Install it there the "
               "same way as on this machine, then run `claude` once on it and sign in."),
    ("repo", "there is no clone of this project on {host} at {repo}. On it, run: git clone <your project's git address> {repo}"),
    ("kit", "the project on {host} has no kit scripts ({repo}/scripts/recycle-sibling.sh). On it, pull the newest "
            "commit of the project (the kit's scripts are committed with it)."),
)
OLD_KIT = ("the kit scripts in the project on {host} are older than 0.21.0 (their recycle-sibling.sh does not know --here). "
           "On it, pull the newest commit of the project.")
NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")


def runs_on_second(name):
    """yes | no | unknown: does a session of this name run on the second machine? One ssh call."""
    if not NAME_RE.match(name) or name.startswith("-"):
        raise Stop(64, "where-to-run: --runs-on-second needs a session name (letters, digits, . _ -)")
    host = second_host()
    if not host:
        return "no"
    code, out, _err = ssh(host, "if pgrep -f '^claude --name %s( |$)' >/dev/null 2>&1; then echo RUNS; else echo NO; fi" % name,
                          "", n("WTR_N_SSH_S") + 10)
    answer = out.strip().splitlines()[-1:] if code == 0 else []
    return {"RUNS": "yes", "NO": "no"}.get(answer[0] if answer else "", "unknown")


def check_second():
    host = second_host()
    if not host:
        print("MISSING: no second machine is set. Add `second_host: you@address` to the team block of "
              "docs/orchestration/ORCHESTRATION.md, or run: scripts/where-to-run.sh --set-second you@address")
        return 1
    repo = second_repo()
    remote = ("bash -lc 'for c in python3 tmux claude; do if command -v $c >/dev/null 2>&1; then echo \"ok $c\"; "
              "else echo \"MISSING $c\"; fi; done; if [ -d \"%s/.git\" ] || [ -f \"%s/.git\" ]; then echo \"ok repo\"; "
              "else echo \"MISSING repo\"; fi; if [ ! -f \"%s/scripts/recycle-sibling.sh\" ]; then echo \"MISSING kit\"; "
              "elif grep -q -e --here \"%s/scripts/recycle-sibling.sh\"; then echo \"ok kit\"; else echo \"OLD kit\"; fi'"
              % (repo, repo, repo, repo))
    code, out, err = ssh(host, remote, "", n("WTR_N_SSH_S") + 20)
    found = dict((parts[1], parts[0]) for parts in (line.split() for line in out.splitlines())
                 if len(parts) == 2 and parts[0] in ("ok", "MISSING", "OLD"))
    if code != 0 or not found:
        if re.search(r"(?i)refused|timed out|could not resolve|no route|unreachable|name or service", err):
            print("MISSING: this machine cannot reach %s (%s). Check the address (on that machine: `hostname -I` shows "
                  "it), that the machine is on and on the same network, and that it runs an ssh server. On it, run: "
                  "sudo apt install -y openssh-server && sudo systemctl enable --now ssh" % (host, err.strip().splitlines()[-1][:160]))
        else:
            print("MISSING: this machine cannot log in to %s over ssh without a password. On THIS machine run: "
                  "ssh-keygen -t ed25519 (only if you have no key yet), then: ssh-copy-id %s, then test: ssh %s true" % (host, host, host))
        return 1
    missing = 0
    for key, text in CHECK_STEPS:
        state = found.get(key)   # a step line that is absent (an answer cut short) is NOT ok
        if state == "ok":
            print("ok: %s" % key)
        else:
            missing += 1
            print("MISSING: " + (OLD_KIT if (key, state) == ("kit", "OLD") else text).format(host=host, repo=repo))
    if missing:
        return 1
    print("ready: %s can take sessions and jobs. One thing this check cannot see: Claude Code must be signed in on "
          "that machine (run `claude` there once)." % host)
    return 0


def set_second(target):
    host = check_target(target, "--set-second")
    conf = team_conf()
    try:
        lines = read(conf).splitlines()
    except OSError:
        raise Stop(1, "where-to-run: %s does not exist; run the kit's init first" % conf)
    start, end = team_block(lines)
    if start == 0:
        raise Stop(1, "where-to-run: %s has no `team:` block; run the kit's init first" % conf)
    for i in range(start, end):
        if re.match(r"^\s+second_host:", lines[i]):
            lines[i] = "  second_host:      " + host
            break
    else:
        lines.insert(max(end, start), "  second_host:      " + host)
    text = "\n".join(lines) + "\n"
    tmp = conf + ".%d.tmp" % os.getpid()
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, conf)
    print("where-to-run: second_host is now %s in %s. Next: scripts/where-to-run.sh --check-second" % (host, conf))


USAGE = ("usage: where-to-run.sh <session|gate|browser|suite> [--on <here|second>] | note <kind> <here|second> | "
         "--status | --probe | --second-host | --second-repo | --runs-on-second <Name> | --set-second <ssh target> | "
         "--check-second")


def main(argv):
    if argv == ["--probe"]:
        print(json.dumps(probe()))
        return 0
    if argv == ["--status"]:
        status()
        return 0
    if argv == ["--second-host"]:
        print(second_host())
        return 0
    if argv == ["--second-repo"]:
        print(second_repo())
        return 0
    if argv == ["--check-second"]:
        return check_second()
    if len(argv) == 2 and argv[0] == "--runs-on-second":
        print(runs_on_second(argv[1]))
        return 0
    if len(argv) == 2 and argv[0] == "--set-second":
        set_second(argv[1])
        return 0
    if len(argv) == 3 and argv[0] == "note" and argv[1] in KINDS and argv[2] in MACHINES:
        note(argv[2])
        return 0
    if len(argv) == 1 and argv[0] in KINDS:
        pick(argv[0])
        return 0
    if len(argv) == 3 and argv[0] in KINDS and argv[1] == "--on" and argv[2] in MACHINES:
        may(argv[0], argv[2])
        return 0
    raise Stop(64, USAGE)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Stop as stop:
        print(str(stop), file=sys.stdout if stop.code in (3, 4) else sys.stderr)
        sys.exit(stop.code)
