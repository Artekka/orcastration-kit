#!/usr/bin/env bash
# Guard for scripts/clean-tree.py: plain denylist terms match anywhere, `=term` only as a whole word,
# and the public shapes (board row ids) fail the tree even with no denylist. Invented terms only.
# Usage: bash scripts/test-clean-tree.sh     Last line: "TEST-CLEAN-TREE ALL PASS (<n> checks)" or "... FAILED <n>".
# Writes only under its mktemp dir (removed on exit). No cargo.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
BASE=$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/observatory-test-clean-tree.XXXXXX") || exit 1
trap 'rm -rf "$BASE"' EXIT
np=0; nf=0
ok() { echo "PASS $1"; np=$((np+1)); }
bad() { echo "FAIL $1"; nf=$((nf+1)); }
mkdir -p "$BASE/cfg"
printf '%s\n' '# invented terms' 'zorbl' '=quix' > "$BASE/deny.txt"

# ct <file name> <content> [env...]: a fresh one-file git repo, clean-tree over it; sets OUT and RC
ct() { local r; r=$(mktemp -d "$BASE/repo.XXXXXX"); local name=$1 body=$2; shift 2
  git -C "$r" init -q && printf '%s\n' "$body" > "$r/$name" && git -C "$r" add -- "$name"
  OUT=$(env -u OBSERVATORY_STRICT_CHECKS -u XDG_CONFIG_HOME OBSERVATORY_CONFIG_DIR="$BASE/cfg" \
    OBSERVATORY_DENYLIST="$BASE/deny.txt" "$@" python3 "$ROOT/scripts/clean-tree.py" "$r" 2>&1); RC=$?; }
hit() { ct "${3:-a.txt}" "$2"; if [ $RC -eq 1 ]; then ok "$1"; else bad "$1: rc=$RC: $(tr '\n' '|' <<<"$OUT")"; fi; }
clean() { ct "${3:-a.txt}" "$2"; if [ $RC -eq 0 ]; then ok "$1"; else bad "$1: rc=$RC: $(tr '\n' '|' <<<"$OUT")"; fi; }

clean "K0 control: nothing listed passes" "plain words only"
hit "K1 a plain term matches inside a word" "xZorblY"
hit "K1 ... across joiners" "zor_bl"
hit "K2 =term matches the word" "see Quix here"
hit "K2 ... upper case and a possessive" "QUIX's job"
hit "K2 ... in brackets at the end of a line" "(quix)"
hit "K2 ... in a file PATH" "nothing" "quix.txt"
clean "K2 =term does not match a longer word" "quixotic plans"
clean "K2 =term does not match inside a word" "aquix"
clean "K2 =term does not match a word glued to a digit by a joiner (as JOBS=3)" "SQUIX=3"
hit "K2 =term glued by a dash" "a quix-built tree"
hit "K2 =term glued by an underscore" "see quix_notes"
hit "K2 =term between slashes" "cd ~/worktrees/quix/src"
hit "K2 =term at the end of a line" "$(printf 'written by quix\nnext line')"
hit "K2 =term in a PATH glued by a dash" "nothing" "quix-notes.txt"
ct a.txt "xZorblY quix"
grep -qiE 'zorbl|quix' <<<"$OUT" && bad "K3 a hit printed the term: $(tr '\n' '|' <<<"$OUT")" || ok "K3 hits never print the term"
# row ids are built at run time (L=V, M=O), so this file does not trip the shape it tests
L=V; M=O
D=DOC; l=v; m=o
for id in "${L}7-30" "(${L}8-4)" "${L}6-R2" "${M}9-1" "row ${L}5-12:" "${l}7-30" "obs-${l}5-3-load" "${L}7-30b" "${D}-40" "${m}8-6"; do hit "K4 shape row id '$id'" "text $id text"; done
hit "K4 shape row id in a file PATH" "nothing" "notes-${L}6-11.txt"
hit "K4 shape row id split after its dash" "$(printf 'as in row %s6-\n// 23 of the board' "$L")"
for s in "doc-1" "XV6-2" "V6-2xy" "UTF-8" "V10-2" "x86-64" "SHA-256" "o1-preview" "ISO-8601" "v2.1.334" "x86_64-pc-windows-gnu"; do clean "K4 not a row id: '$s'" "text $s text"; done
ct a.txt "text ${L}7-30 text"
grep -qx 'a.txt:1: shape row-id' <<<"$OUT" && ok "K4 the hit names the shape and the line" || bad "K4 hit line: $(tr '\n' '|' <<<"$OUT")"
# no denylist, not strict: the denylist is skipped, the shapes still run
ct a.txt "text ${L}7-30 text" OBSERVATORY_DENYLIST="$BASE/none.txt"
[ $RC -eq 1 ] && ok "K5 no denylist: a row id still fails" || bad "K5 no denylist, row id: rc=$RC: $(tr '\n' '|' <<<"$OUT")"
ct a.txt "xZorblY" OBSERVATORY_DENYLIST="$BASE/none.txt"
[ $RC -eq 0 ] && grep -q 'SKIPPED the denylist' <<<"$OUT" && ok "K5 no denylist: terms skipped, rc 0" || bad "K5 no denylist: rc=$RC: $(tr '\n' '|' <<<"$OUT")"
ct a.txt "plain" OBSERVATORY_DENYLIST="$BASE/none.txt" OBSERVATORY_STRICT_CHECKS=1
[ $RC -eq 2 ] && ok "K6 strict with no denylist: rc 2" || bad "K6 strict, no denylist: rc=$RC"

if [ $nf -eq 0 ]; then echo "TEST-CLEAN-TREE ALL PASS ($np checks)"; else echo "TEST-CLEAN-TREE FAILED $nf"; exit 1; fi
