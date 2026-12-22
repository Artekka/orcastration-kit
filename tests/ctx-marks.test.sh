#!/usr/bin/env bash
# Tests for scripts/ctx_marks.py: the ONE parser of the team block's `context_marks: <report>/<handover>` key, shared by
# hooks/ctx-guard.py and scripts/ctx-fill.py (ORCA340-2398). Run: bash tests/ctx-marks.test.sh   (needs bash, python3)
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; M="$ROOT/scripts/ctx_marks.py"
command -v python3 >/dev/null 2>&1 || { echo "ctx-marks: skipped (no python3)"; exit 0; }
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $*"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1: want '$2' got '$3'"; }
# <block text> -> "<report>/<handover>|<warning or ->"   (the module is loaded by path, as the hook and the script load it)
parse() {
  python3 - "$M" "$1" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ctx_marks", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
marks, warn = m.read_key(sys.argv[2])
print(("%d/%d" % marks if marks else "none") + "|" + (warn or "-"))
PY
}
[ -f "$M" ] && ok || bad "scripts/ctx_marks.py is missing"
eq "defaults are 350K/400K" "350000/400000" "$(python3 -c 'import importlib.util,sys;s=importlib.util.spec_from_file_location("c",sys.argv[1]);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);print("%d/%d"%m.DEFAULT_LARGE)' "$M" 2>&1)"
eq "no key: none, no warning" "none|-" "$(parse $'team:\n  seat: Orca')"
eq "500k/600k" "500000/600000|-" "$(parse $'team:\n  context_marks: 500k/600k')"
eq "upper-case K" "500000/600000|-" "$(parse $'team:\n  context_marks: 500K/600K')"
eq "plain token counts" "500000/600000|-" "$(parse $'team:\n  context_marks: 500000/600000')"
eq "spaces around the slash" "500000/600000|-" "$(parse $'team:\n  context_marks: 500k / 600k')"
eq "trailing comment" "500000/600000|-" "$(parse $'team:\n  context_marks: 500k/600k    # report / handover')"
eq "an indented key inside the block" "450000/550000|-" "$(parse $'team:\n    context_marks:   450k/550k')"
eq "a commented-out key is no key" "none|-" "$(parse $'team:\n  # context_marks: 500k/600k')"
eq "the first key wins" "500000/600000|-" "$(parse $'team:\n  context_marks: 500k/600k\n  context_marks: 300k/400k')"
for v in "banana" "600k/500k" "500k/500k" "500k/1100k" "500k" "20k/600k" "50k/600k" "500/600" "-5k/600k" "500k/600k/700k" ""; do
  r="$(parse "team:
  context_marks: $v")"
  case "$r" in "none|context_marks"*) ok ;; *) bad "bad value '$v': want none plus a warning starting 'context_marks', got: $r" ;; esac
done
eq "handover exactly at the 1M wall is allowed" "500000/1000000|-" "$(parse $'team:\n  context_marks: 500k/1000k')"
eq "report 51K is allowed (warn = 1K)" "51000/60000|-" "$(parse $'team:\n  context_marks: 51k/60k')"
echo "ctx-marks: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
