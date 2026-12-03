#!/usr/bin/env bash
# Tests for the fast path: scripts/fast-path.sh (the toggle), scripts/lib-fast-path.sh, and how scripts/seat-merge.sh uses it
# (a `[slow]` check is skipped with a warning while the fast path is ON; a check that runs and is RED always refuses; a toggle
# file that is not one the CLI wrote runs as the strict mode). Run: bash tests/fast-path.test.sh
# Safety: every repo is a throwaway under mktemp; HOME and the runtime dir are temp; no network.
set -u
unset TMUX TMUX_PANE
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SM="$ROOT/scripts/seat-merge.sh"; FP="$ROOT/scripts/fast-path.sh"
pass=0; fail=0; SANDBOXES=()
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
eq()  { if [ "$3" = "$2" ]; then ok; else bad "$1: want [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1: want '$2' in: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: did not want '$2' in: $3" ;; *) ok ;; esac; }
cleanup() { local d; for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git "$@" >/dev/null 2>&1; }

# sandbox: SB/origin.git (bare), SB/builder (clone), SB/merge (the merge clone). $1 = the seat_merge: block's check lines.
sandbox() {
  SB="$(mktemp -d)"; SANDBOXES+=("$SB"); mkdir -p "$SB/home" "$SB/rt" "$SB/bin"
  git init -q --bare -b main "$SB/origin.git"
  git clone -q "$SB/origin.git" "$SB/builder" 2>/dev/null; G -C "$SB/builder" checkout -q -b main
  mkdir -p "$SB/builder/docs/orchestration" "$SB/builder/src"
  echo base > "$SB/builder/src/a.txt"
  { echo "seat_merge:"; printf '%s\n' "$1"; } > "$SB/builder/docs/orchestration/ORCHESTRATION.md"
  G -C "$SB/builder" add -A; G -C "$SB/builder" commit -q -m seed; G -C "$SB/builder" push -q origin main
  git clone -q "$SB/origin.git" "$SB/merge" 2>/dev/null
  G -C "$SB/builder" checkout -q -b feat; echo new > "$SB/builder/src/b.txt"; G -C "$SB/builder" add src/b.txt
  G -C "$SB/builder" commit -q -m "feat: feat"; G -C "$SB/builder" push -q origin feat
  BSHA=$(git -C "$SB/builder" rev-parse HEAD)
}
# sm <env pairs...> -- : runs the merge; RC OUT ERR. The nightly seam says "scheduled" unless a test overrides it.
sm() {
  local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  RC=0
  env HOME="$SB/home" PATH="$SB/bin:$PATH" SEAT_MERGE_REPO="$SB/merge" SEAT_MERGE_RUNTIME_DIR="$SB/rt" SEAT_MERGE_ALLOW_SHARED_CHECKOUT=1 \
    SEAT_MERGE_FORMAT_CMD=true SEAT_MERGE_NIGHTLY_CMD=true "${envs[@]}" bash "$SM" feat "$BSHA" "merge: feat" >"$SB/out" 2>"$SB/err" </dev/null || RC=$?
  OUT="$(cat "$SB/out")"; ERR="$(cat "$SB/err")"
}
fp() { RC=0; env HOME="$SB/home" SEAT_MERGE_RUNTIME_DIR="$SB/rt" bash "$FP" "$@" >"$SB/fpout" 2>"$SB/fperr" </dev/null || RC=$?; FOUT="$(cat "$SB/fpout")"; FERR="$(cat "$SB/fperr")"; }
omain() { git -C "$SB/origin.git" rev-parse main; }

TWO='  check: unit | * | echo RAN-UNIT
  check: full gate [slow] | * | echo RAN-FULL'

# ---- the toggle CLI
sandbox "$TWO"
fp status; eq "F1 status exit" 0 "$RC"; has "F1 default is ON" "fast-path: ON (default" "$FOUT"
fp off; eq "F2 off exit" 0 "$RC"; fp status; has "F2 status says strict" "fast-path: OFF" "$FOUT"; has "F2 names the strict mode" "strict" "$FOUT"
fp on; eq "F3 on exit" 0 "$RC"; fp status; has "F3 status ON" "fast-path: ON" "$FOUT"; hasnt "F3 not default" "(default" "$FOUT"
fp bogus; eq "F4 bad word exit" 2 "$RC"; has "F4 usage" "usage:" "$FERR"
for junk in "" "on" "fast since yesterday" "strict" "fast since 2026-12-03 00:00:00 extra"; do
  printf '%s' "$junk" > "$SB/rt/fast-path"; fp status
  has "F5 junk [$junk] reads INVALID" "INVALID" "$FOUT"; has "F5 junk [$junk] runs strict" "strict mode" "$FOUT"
done
rm -f "$SB/rt/fast-path"; mkdir "$SB/rt/fast-path"; fp status; has "F6 a folder reads INVALID" "INVALID" "$FOUT"; rmdir "$SB/rt/fast-path"
printf 'strict since 2026-12-03 00:00:00\n' > "$SB/rt/fast-path"; fp status; has "F7 a hand-written strict line is valid" "fast-path: OFF" "$FOUT"; hasnt "F7 not INVALID" "INVALID" "$FOUT"

rm -f "$SB/rt/fast-path"; ln -s /nonexistent/target "$SB/rt/fast-path"; fp status; has "F8 a dangling symlink reads INVALID" "INVALID" "$FOUT"; has "F8 runs strict" "strict mode" "$FOUT"; rm -f "$SB/rt/fast-path"

# ---- seat-merge: the default (no file) = ON: the slow check is skipped, the fast one runs, the merge lands
sandbox "$TWO"; sm --
eq "S1 exit 0" 0 "$RC"; has "S1 fast check ran" "check 'unit' green" "$OUT"; hasnt "S1 slow check did not run" "check 'full gate' green" "$OUT"
has "S1 warns about the skipped slow check" "WARN (fast-path ON): skipped slow check 'full gate'" "$OUT"; has "S1 says where it runs" "nightly" "$OUT"
eq "S1 pushed" "$BSHA" "$(git -C "$SB/origin.git" rev-parse main^2)"

# strict mode: both run
sandbox "$TWO"; printf 'strict since 2026-12-03 00:00:00\n' > "$SB/rt/fast-path"; sm --
eq "S2 exit 0" 0 "$RC"; has "S2 fast ran" "check 'unit' green" "$OUT"; has "S2 slow ran" "check 'full gate' green" "$OUT"; hasnt "S2 no skip warning" "skipped slow check" "$OUT"

# a malformed toggle = strict
sandbox "$TWO"; printf 'junk\n' > "$SB/rt/fast-path"; sm --
eq "S3 exit 0" 0 "$RC"; has "S3 slow ran under a malformed toggle" "check 'full gate' green" "$OUT"; has "S3 says it runs strict" "strict mode" "$OUT$ERR"

# a fast check that is RED refuses under the fast path; nothing is pushed
sandbox '  check: unit | * | echo BROKEN-UNIT >&2; exit 1
  check: full gate [slow] | * | echo RAN-FULL'; before=$(omain); sm --
eq "S4 refused" 1 "$RC"; eq "S4 nothing pushed" "$before" "$(omain)"; has "S4 names the red check" "check 'unit' is red" "$ERR"

# a slow check that is RED under strict refuses
sandbox '  check: unit | * | true
  check: full gate [slow] | * | echo BROKEN-FULL >&2; exit 1'; before=$(omain); printf 'strict since 2026-12-03 00:00:00\n' > "$SB/rt/fast-path"; sm --
eq "S5 refused" 1 "$RC"; eq "S5 nothing pushed" "$before" "$(omain)"; has "S5 names the slow check" "check 'full gate' is red" "$ERR"

# upgrade: a config with no [slow] mark skips nothing and prints no skip warning
sandbox '  check: unit | * | echo RAN-UNIT
  check: full gate | * | echo RAN-FULL'; sm --
eq "S6 exit 0" 0 "$RC"; has "S6 both ran" "check 'full gate' green" "$OUT"; hasnt "S6 no skip warning" "skipped slow check" "$OUT"

# a slow check whose globs do not match the diff is not "skipped" (it was not going to run)
sandbox '  check: unit | * | echo RAN-UNIT
  check: docs gate [slow] | docs/* | echo RAN-DOCS'; sm --
eq "S7 exit 0" 0 "$RC"; hasnt "S7 no skip warning for an unmatched check" "skipped slow check" "$OUT"

# the nightly notice: ON and no schedule = one line at the merge; a schedule = none; strict = none
sandbox "$TWO"; sm SEAT_MERGE_NIGHTLY_CMD=false --
eq "N1 exit 0" 0 "$RC"; has "N1 says there is no nightly run" "no nightly full run is scheduled" "$OUT"; has "N1 names the fix" "nightly-schedule.sh install" "$OUT"
eq "N1 one line only" 1 "$(grep -c 'no nightly full run is scheduled' <<<"$OUT")"
sandbox "$TWO"; sm SEAT_MERGE_NIGHTLY_CMD=true --
hasnt "N2 scheduled = silent" "no nightly full run" "$OUT"
sandbox "$TWO"; printf 'strict since 2026-12-03 00:00:00\n' > "$SB/rt/fast-path"; sm SEAT_MERGE_NIGHTLY_CMD=false --
hasnt "N3 strict = silent" "no nightly full run" "$OUT"

# the nightly report: stale (older than 36 h) or not GREEN = one warning at the merge
lp() { bash "$ROOT/scripts/nightly-schedule.sh" latest --repo "$SB/merge" --path; }
sandbox "$TWO"; export KIT_NIGHTLY_DIR="$SB/nl"; f=$(HOME="$SB/home" lp); mkdir -p "$(dirname "$f")"
printf 'nightly full run · main @ aaaaaaaaaa · started x · ended y\nproject: p\nverdict: GREEN (2 checks)\nevidence: e\n' > "$f"; touch -d '40 hours ago' "$f"
sm KIT_NIGHTLY_DIR="$SB/nl" --; has "N4 a 40 h old report warns" "older than 36 h" "$OUT"
touch "$f"; sm KIT_NIGHTLY_DIR="$SB/nl" --; hasnt "N5 a fresh GREEN report is silent" "nightly" "$(grep -v 'skipped slow check' <<<"$OUT")"
sandbox "$TWO"; export KIT_NIGHTLY_DIR="$SB/nl"; f=$(HOME="$SB/home" lp); mkdir -p "$(dirname "$f")"
printf 'nightly full run · main @ aaaaaaaaaa · started x · ended y\nproject: p\nverdict: FAULT: the nightly tree is not clean\n' > "$f"
sm KIT_NIGHTLY_DIR="$SB/nl" --; has "N6 a FAULT report warns" "FAULT" "$OUT"
sandbox "$TWO"; export KIT_NIGHTLY_DIR="$SB/nl"; f=$(HOME="$SB/home" lp); mkdir -p "$(dirname "$f")"
printf 'nightly full run · main @ aaaaaaaaaa · started x · ended y\nproject: p\nverdict: RED (1 of 2 checks red)\nRED full gate (exit 1): FAIL x\n' > "$f"
sm KIT_NIGHTLY_DIR="$SB/nl" --; has "N7 a RED report warns" "RED (1 of 2" "$OUT"
unset KIT_NIGHTLY_DIR

# a schedule that never fires: scheduled (the stamp) more than 36 h ago and still no report = one warning; a fresh schedule is silent
sandbox "$TWO"; export KIT_NIGHTLY_DIR="$SB/nl"; f=$(HOME="$SB/home" lp); mkdir -p "$(dirname "$f")"; st="$(dirname "$f")/scheduled"
: > "$st"; touch -d '40 hours ago' "$st"; sm KIT_NIGHTLY_DIR="$SB/nl" --
has "N8 scheduled 40 h ago, no report, warns" "no nightly report" "$OUT"
sandbox "$TWO"; export KIT_NIGHTLY_DIR="$SB/nl"; f=$(HOME="$SB/home" lp); mkdir -p "$(dirname "$f")"; st="$(dirname "$f")/scheduled"
: > "$st"; touch -d '2 hours ago' "$st"; sm KIT_NIGHTLY_DIR="$SB/nl" --; hasnt "N9 scheduled 2 h ago, no report, is silent" "no nightly report" "$OUT"
unset KIT_NIGHTLY_DIR

echo "fast-path.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
