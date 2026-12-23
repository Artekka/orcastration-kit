#!/usr/bin/env bash
# no-prompt-report.sh (orcastration-kit 0.26.0) — count the refusals of hooks/no-prompt.py by command SHAPE, so the shapes that
# prompt get cured (a rule, a skill line, a hook) and not approved one at a time.
#
#   scripts/no-prompt-report.sh [--log FILE] [--top N] [--since 'YYYY-MM-DD[ HH:MM:SS]']
#
# The log is <kit home>/scratch/hooks/no-prompt.log (KIT_NO_PROMPT_LOG moves it), one JSON line per refusal.
# ONE refusal is one (session, tool, command) within 2 seconds of the last one counted: when the hook is wired twice (a hand-wired
# entry beside the plugin's) each refusal logs twice, a moment apart (possibly across a second boundary), and it is counted once here.
# Limit: a session that really repeats the same refused command within 2 seconds counts once.
# A shape is the tool, the command's first word, and the marks that make a shell form prompt: heredoc, chain (`;` `&&` `||`),
# redirect, pipe, subst ($( or backtick), rm-glob, sed-N-p ('N,$p'), python-inline, cd-first. A file tool's shape is the tool and
# the first two folders of its path.
# Prints: total refusals (after the de-duplication), then the top N shapes (default 15) with a count and one example each.
set -uo pipefail
log="${KIT_NO_PROMPT_LOG:-$HOME/.orcastration-kit/scratch/hooks/no-prompt.log}"; top=15; since=""
while [ $# -gt 0 ]; do
  case "$1" in
    --log) [ $# -ge 2 ] || { echo "no-prompt-report: --log needs a file" >&2; exit 64; }; log="$2"; shift 2 ;;
    --top) [ $# -ge 2 ] || { echo "no-prompt-report: --top needs a number" >&2; exit 64; }; top="$2"; shift 2 ;;
    --since) [ $# -ge 2 ] || { echo "no-prompt-report: --since needs a date" >&2; exit 64; }; since="$2"; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "no-prompt-report: unknown argument '$1' (flags: --log FILE, --top N, --since DATE)" >&2; exit 64 ;;
  esac
done
case "$top" in ''|*[!0-9]*) echo "no-prompt-report: --top must be a number" >&2; exit 64 ;; esac
[ -f "$log" ] || { echo "no-prompt-report: no log at $log (no refusal yet, or the hook is not wired)"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "no-prompt-report: python3 is needed" >&2; exit 64; }
python3 -I - "$log" "$top" "$since" <<'PY'
import collections, json, re, sys
log, top, since = sys.argv[1], int(sys.argv[2]), sys.argv[3]
def shape(tool, what):
    if tool != "Bash":
        parts = [p for p in re.split(r"/+", what.strip()) if p]
        return f"{tool}:/" + "/".join(parts[:2]) if parts else tool
    marks = []
    if "<<" in what: marks.append("heredoc")
    if re.search(r";|&&|\|\|", what): marks.append("chain")
    if re.search(r"(^|[^<>=&|0-9])>{1,2}", what): marks.append("redirect")
    if re.search(r"(?<!\|)\|(?!\|)", what): marks.append("pipe")
    if "$(" in what or "`" in what: marks.append("subst")
    if re.search(r"\brm\b[^;&|]*[*?\[]", what): marks.append("rm-glob")
    if re.search(r"sed\s+-n\s+'[0-9]+,\$p'", what): marks.append("sed-N-p")
    if re.search(r"\bpython3?\s+(-c|-)\b", what): marks.append("python-inline")
    if re.match(r"\s*cd\s", what): marks.append("cd-first")
    words = what.split()
    first = words[0] if words else ""
    for w in words:
        if "=" in w and not w.startswith(("-", "/")) and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", w):
            continue
        first = w; break
    first = first.rsplit("/", 1)[-1]
    return "Bash:" + first + ("+" + "+".join(marks) if marks else "")
import datetime
def secs(t):
    try: return datetime.datetime.strptime(t, "%Y-%m-%d %H:%M:%S").timestamp()
    except Exception: return None
# Two copies of the hook log the same refusal a moment apart, and the clock has whole seconds: a refusal that straddles a second
# is logged at 10:00:00 by one copy and 10:00:01 by the other. So the same (session, command) within WINDOW seconds of the last
# one COUNTED is one refusal. The limit: a session that really repeats the same refused command within WINDOW seconds counts once.
WINDOW = 2
last = {}; counts = collections.Counter(); example = {}
for raw in open(log, encoding="utf-8", errors="replace"):
    raw = raw.strip()
    if not raw: continue
    try: d = json.loads(raw)
    except Exception: continue
    if not isinstance(d, dict): continue
    t = str(d.get("t", "")); what = str(d.get("what", ""))
    if since and t < since: continue
    key = (d.get("session"), d.get("tool"), what); ts = secs(t)
    prev = last.get(key)
    if prev is not None and ts is not None and 0 <= ts - prev <= WINDOW: continue   # the second copy's line of the same refusal
    if prev is not None and ts is None and t == prev: continue
    last[key] = ts if ts is not None else t
    s = shape(str(d.get("tool", "")), what)
    counts[s] += 1; example.setdefault(s, what.replace("\n", " ")[:100])
print(f"no-prompt refusals: {sum(counts.values())} (the same command in one session within 2 seconds counts once)")
for s, n in counts.most_common(top):
    print(f"{n:5d}  {s}   e.g. {example[s]}")
PY
