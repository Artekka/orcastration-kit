#!/usr/bin/env bash
# kit-init's interface question (scripts/station-interface.sh): a CLI answer changes nothing; a Station answer sets one
# line in the overlay's team block, prints the two install paths and RUNS NOTHING (no cargo, curl, gh, git, wsl).
# Run: bash tests/station-interface.test.sh   (needs bash, awk, sed)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/station-interface.sh"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
# Stand-ins that record any call: the script must never reach them.
mkdir -p "$SB/bin"
for c in cargo rustup curl wget gh git wsl.exe powershell.exe claude sudo; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/called"\nexit 99\n' "$c" "$SB" > "$SB/bin/$c"; chmod +x "$SB/bin/$c"
done
run() { OUT="$(PATH="$SB/bin:$PATH" bash "$SCRIPT" "$@" 2>&1)"; RC=$?; }
fresh() { cp "$ROOT/templates/ORCHESTRATION.md" "$SB/o.md"; }

# 1. the shipped template defaults to cli
grep -qE '^[[:space:]]+interface:[[:space:]]+cli[[:space:]]' "$ROOT/templates/ORCHESTRATION.md" && ok || bad "1 the template does not default to 'interface: cli'"

# 2. a CLI answer on a template: the file is byte-identical
fresh; cp "$SB/o.md" "$SB/before.md"
run cli --overlay "$SB/o.md"
[ "$RC" -eq 0 ] && ok || bad "2 cli exited $RC: $OUT"
cmp -s "$SB/o.md" "$SB/before.md" && ok || bad "2 a CLI answer changed the overlay"

# 3. a CLI answer on an overlay with no interface: line (an older overlay): still byte-identical, no line added
grep -vE '^[[:space:]]+interface:' "$ROOT/templates/ORCHESTRATION.md" > "$SB/o.md"; cp "$SB/o.md" "$SB/before.md"
run cli --overlay "$SB/o.md"
cmp -s "$SB/o.md" "$SB/before.md" && ok || bad "3 a CLI answer added a line to an older overlay"

# 4. a Station answer: the value changes, only that line differs, both paths are printed
fresh; cp "$SB/o.md" "$SB/before.md"
run station --overlay "$SB/o.md"
[ "$RC" -eq 0 ] && ok || bad "4 station exited $RC: $OUT"
grep -qE '^[[:space:]]+interface:[[:space:]]+station' "$SB/o.md" && ok || bad "4 the overlay does not say 'interface: station'"
[ "$(diff "$SB/before.md" "$SB/o.md" | grep -c '^[<>]')" -eq 2 ] && ok || bad "4 more than the interface line changed"
echo "$OUT" | grep -q 'Prebuilt binaries (the default' && ok || bad "4 the prebuilt path is not stated as the default"
echo "$OUT" | grep -q 'install-prebuilt.sh' && ok || bad "4 the prebuilt installer is not named"
echo "$OUT" | grep -q 'arrive in 0.17.0' && bad "4 the stale '0.17.0' promise is still printed" || ok
echo "$OUT" | grep -q '/mnt/c' && bad "4 a drive is assumed in the printed commands" || ok
echo "$OUT" | grep -q 'Build from source' && ok || bad "4 the build-from-source path is not printed"
echo "$OUT" | grep -q "adapted from Omar's Observatory" && ok || bad "4 the credit line is missing"

# 5. a Station answer runs nothing
[ -e "$SB/called" ] && bad "5 a stand-in program was called: $(cat "$SB/called")" || ok

# 6. a Station answer on an older overlay adds the line under terminal:, once; run twice = same file
grep -vE '^[[:space:]]+interface:' "$ROOT/templates/ORCHESTRATION.md" > "$SB/o.md"
run station --overlay "$SB/o.md"; cp "$SB/o.md" "$SB/once.md"; run station --overlay "$SB/o.md"
[ "$(grep -cE '^[[:space:]]+interface:' "$SB/o.md")" -eq 1 ] && ok || bad "6 the interface line is not exactly one"
cmp -s "$SB/o.md" "$SB/once.md" && ok || bad "6 a second Station answer changed the file again"
awk '/^[[:space:]]+terminal:/{t=NR} /^[[:space:]]+interface:/{i=NR} END{exit !(t && i==t+1)}' "$SB/o.md" && ok || bad "6 the line is not right under terminal:"

# 7. a CLI answer after a Station answer puts it back
run cli --overlay "$SB/o.md"
grep -qE '^[[:space:]]+interface:[[:space:]]+cli' "$SB/o.md" && ok || bad "7 cli did not set the line back"

# 8. bad use: no choice, a wrong word, no overlay
run; [ "$RC" -eq 64 ] && ok || bad "8 no choice exited $RC"
run maybe --overlay "$SB/o.md"; [ "$RC" -eq 64 ] && ok || bad "8 a wrong word exited $RC"
run station --overlay "$SB/none.md"; [ "$RC" -eq 2 ] && ok || bad "8 a missing overlay exited $RC"

# 9. kit-init asks the question and runs this script from the plugin, not from the project
K="$ROOT/skills/kit-init/SKILL.md"
grep -q 'station-interface.sh' "$K" && ok || bad "9 kit-init does not run station-interface.sh"
grep -qF '${CLAUDE_PLUGIN_ROOT}/scripts/station-interface.sh' "$K" && ok || bad "9 kit-init does not run it from the plugin root"
grep -q 'A `cli` answer writes nothing' "$K" && ok || bad "9 kit-init does not say a CLI answer writes nothing"

# 10. an empty or odd value: the message says what the line held, never "was station", and the value becomes cli
printf 'team:\n  terminal:  auto\n  interface:\n' > "$SB/e.md"
run cli --overlay "$SB/e.md"
grep -qE '^[[:space:]]+interface:[[:space:]]*cli$' "$SB/e.md" && ok || bad "10 an empty interface: line was not set to cli: $(cat "$SB/e.md")"
echo "$OUT" | grep -q 'was station' && bad "10 an empty value was reported as station: $OUT" || ok
echo "$OUT" | grep -q 'said nothing' && ok || bad "10 the message does not say the line was empty: $OUT"
printf 'team:\n  terminal:  auto\n  interface: Station\n' > "$SB/e.md"
run cli --overlay "$SB/e.md"
echo "$OUT" | grep -q 'said Station' && ok || bad "10 an odd value is not named: $OUT"


# 12. the folder the human gave is printed in BOTH commands, quoted as one shell word; with none, a placeholder, never a drive
fresh
run station --overlay "$SB/o.md" --install-root "/mnt/d/My Apps/Station"
[ "$(echo "$OUT" | grep -c -F -- '--install-root /mnt/d/My\ Apps/Station')" -eq 2 ] && ok || bad "12 the folder is not in both commands, quoted: $OUT"
fresh
run station --overlay "$SB/o.md"
echo "$OUT" | grep -q 'the Windows folder you choose' && ok || bad "12 no placeholder when no folder was given"
run station --overlay "$SB/o.md" --install-root
[ "$RC" -ne 0 ] && ok || bad "12 --install-root without a value was accepted"

# 13. kit-init asks the folder, never suggesting a drive, and passes it on
grep -q 'Where should the Station be installed' "$K" && ok || bad "13 kit-init does not ask for the install folder"
grep -q -- '--install-root "\$FOLDER"' "$K" && ok || bad "13 kit-init does not pass the folder on"
grep -q 'Never suggest or assume a drive' "$K" && ok || bad "13 kit-init does not forbid assuming a drive"
echo "station-interface: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
