#!/usr/bin/env bash
# station/scripts/install-prebuilt.sh (no Rust: download, verify, install) and the shared install-folder prompt
# (station/scripts/lib-install.sh): every file is verified against SHA256SUMS BEFORE anything installs; the folder is ASKED and
# never defaults to a drive; a refusal leaves the old install untouched. Stand-ins only: the "release" is a local folder
# (--from DIR), curl is a recording stub that must never run for a folder source, no network, no Windows host, no cargo.
# Run: bash tests/station-prebuilt.test.sh   (needs bash, sha256sum, awk)
set -u
unset TMUX TMUX_PANE   # never reach the caller's real tmux (tests/no-real-tmux.test.sh)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/station/scripts/install-prebuilt.sh"
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
SB="$(mktemp -d)"; trap 'rm -rf "$SB"' EXIT
export HOME="$SB/home"; mkdir -p "$HOME"
unset OBSERVATORY_INSTALL_ROOT OBSERVATORY_DEPLOY_CONF OBSERVATORY_PROMPT_NO_TTY_OK
# Stand-ins: curl records any call; uname says Linux x86_64 (the test must not depend on the host); powershell/wslpath never run
# (every case passes --no-shortcut or --dry-run).
mkdir -p "$SB/bin"
printf '#!/bin/sh\necho "curl $*" >> "%s/called"\nexit 99\n' "$SB" > "$SB/bin/curl"
printf '#!/bin/sh\ncase "$1" in -s) echo Linux;; -m) echo "${FAKE_ARCH:-x86_64}";; *) echo Linux;; esac\n' > "$SB/bin/uname"
chmod +x "$SB/bin/curl" "$SB/bin/uname"
run() { OUT="$(PATH="$SB/bin:$PATH" bash "$SCRIPT" "$@" 2>&1 </dev/null)"; RC=$?; }

# a fake release folder: two "programs", their sums
REL="$SB/rel"; mkdir -p "$REL"
printf 'exe-bytes' > "$REL/observatory.exe"; printf 'bridge-bytes' > "$REL/observatory-bridge-linux-x86_64"
( cd "$REL" && sha256sum observatory.exe observatory-bridge-linux-x86_64 > SHA256SUMS )
INST="$HOME/inst"; BR="$HOME/bridge"
common=(--from "$REL" --version 9.9.9 --no-shortcut --bridge-dir "$BR")
sha() { sha256sum "$1" | cut -d' ' -f1; }

# 1. no folder anywhere and no terminal: refused, nothing created
run "${common[@]}"
[ "$RC" -ne 0 ] && echo "$OUT" | grep -q 'no install root' && ok || bad "1 no root + no tty was not refused ($RC): $OUT"
[ ! -e "$INST" ] && [ ! -e "$BR/observatory-bridge" ] && ok || bad "1 something was installed"

# 2. a good release installs: both files byte-equal, VERSION.txt names the version, bridge executable, no .new left behind
run "${common[@]}" --install-root "$INST"
[ "$RC" -eq 0 ] && ok || bad "2 install exited $RC: $OUT"
[ "$(sha "$INST/observatory.exe")" = "$(sha "$REL/observatory.exe")" ] && ok || bad "2 exe does not match the release"
[ "$(sha "$BR/observatory-bridge")" = "$(sha "$REL/observatory-bridge-linux-x86_64")" ] && ok || bad "2 bridge does not match the release"
[ -x "$BR/observatory-bridge" ] && ok || bad "2 the bridge is not executable"
grep -q 'Orcastration Station 9.9.9 (prebuilt)' "$INST/VERSION.txt" && ok || bad "2 VERSION.txt does not name the version"
[ -z "$(ls "$INST" "$BR" | grep '\.new$')" ] && ok || bad "2 a .new file was left behind"
[ ! -e "$SB/called" ] && ok || bad "2 curl ran for a folder source"

# 3. a checksum mismatch: refused, the OLD install is untouched (nothing replaced, nothing half-copied)
BAD="$SB/bad"; cp -r "$REL" "$BAD"; printf 'tampered' > "$BAD/observatory.exe"
before="$(sha "$INST/observatory.exe")"
run --from "$BAD" --version 9.9.9 --no-shortcut --bridge-dir "$BR" --install-root "$INST"
[ "$RC" -ne 0 ] && echo "$OUT" | grep -q 'does not match SHA256SUMS' && ok || bad "3 a tampered exe was not refused ($RC): $OUT"
[ "$(sha "$INST/observatory.exe")" = "$before" ] && ok || bad "3 the old exe was replaced"

# 4. the bridge tampered: nothing installs, not even the (good) exe into a fresh folder
BAD2="$SB/bad2"; cp -r "$REL" "$BAD2"; printf 'tampered' > "$BAD2/observatory-bridge-linux-x86_64"
run --from "$BAD2" --version 9.9.9 --no-shortcut --bridge-dir "$SB/b2" --install-root "$SB/i2"
[ "$RC" -ne 0 ] && ok || bad "4 a tampered bridge was not refused"
[ ! -e "$SB/i2/observatory.exe" ] && ok || bad "4 the exe was installed although the bridge failed the check"

# 5. SHA256SUMS without a line for a program: refused
BAD3="$SB/bad3"; cp -r "$REL" "$BAD3"; grep -v 'observatory.exe' "$REL/SHA256SUMS" > "$BAD3/SHA256SUMS"
run --from "$BAD3" --version 9.9.9 --no-shortcut --bridge-dir "$SB/b3" --install-root "$SB/i3"
[ "$RC" -ne 0 ] && echo "$OUT" | grep -q 'no line for observatory.exe' && ok || bad "5 a missing sums line was not refused ($RC): $OUT"

# 6. the folder is ASKED: with the test seam the answer comes from stdin; there is no default drive
ANS="$SB/asked dir"
OUT="$(printf '%s\n' "$ANS" | PATH="$SB/bin:$PATH" OBSERVATORY_PROMPT_NO_TTY_OK=1 bash "$SCRIPT" "${common[@]}" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q "from prompt" && [ -f "$ANS/observatory.exe" ] && ok || bad "6 the prompted folder was not used ($RC): $OUT"
echo "$OUT" | grep -qi 'Where should Orcastration Station be installed' && ok || bad "6 the question was not printed"
echo "$OUT" | grep -q '/mnt/c' && bad "6 the prompt names C: (never assume a drive)" || ok

# 7. a relative or an empty answer is refused, nothing installed
for a in "relative/dir" ""; do
  OUT="$(printf '%s\n' "$a" | PATH="$SB/bin:$PATH" OBSERVATORY_PROMPT_NO_TTY_OK=1 bash "$SCRIPT" --from "$REL" --version 9.9.9 --no-shortcut --bridge-dir "$SB/b7" 2>&1)"; RC=$?
  [ "$RC" -ne 0 ] && [ ! -e "$SB/b7/observatory-bridge" ] && ok || bad "7 the answer '$a' was accepted ($RC): $OUT"
done

# 8. a dry run downloads and writes nothing
rm -rf "$SB/i8" "$SB/b8"
run "${common[@]}" --bridge-dir "$SB/b8" --install-root "$SB/i8" --dry-run
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q 'DRY RUN DONE' && ok || bad "8 dry run exited $RC: $OUT"
[ ! -e "$SB/i8" ] && [ ! -e "$SB/b8" ] && ok || bad "8 a dry run created folders"

# 9. a plain-http source is refused; an https source is the only URL form (curl itself is the stub: it must not have run)
run --from http://example.invalid/rel --version 9.9.9 --no-shortcut --bridge-dir "$SB/b9" --install-root "$SB/i9"
[ "$RC" -ne 0 ] && echo "$OUT" | grep -q 'must be https' && ok || bad "9 http was not refused ($RC): $OUT"

# 10. not Linux x86_64: refused with the build-from-source pointer
OUT="$(FAKE_ARCH=aarch64 PATH="$SB/bin:$PATH" bash "$SCRIPT" "${common[@]}" --install-root "$SB/i10" 2>&1 </dev/null)"; RC=$?
[ "$RC" -ne 0 ] && echo "$OUT" | grep -q 'deploy.sh' && [ ! -e "$SB/i10" ] && ok || bad "10 arm64 was not refused ($RC): $OUT"

# 11. a conf-file or env folder is used without asking
mkdir -p "$HOME/.config/observatory"; printf 'install_root=%s\n' "$SB/fromconf" > "$HOME/.config/observatory/deploy.conf"
run "${common[@]}"
[ "$RC" -eq 0 ] && [ -f "$SB/fromconf/observatory.exe" ] && echo "$OUT" | grep -q '(from config)' && ok || bad "11 the config folder was not used ($RC): $OUT"
rm -f "$HOME/.config/observatory/deploy.conf"

# 12. a real URL source goes through curl (the stub records it and fails): the failure is reported, nothing installs
rm -f "$SB/called"
run --from https://example.invalid/rel --version 9.9.9 --no-shortcut --bridge-dir "$SB/b12" --install-root "$SB/i12"
[ "$RC" -ne 0 ] && grep -q 'example.invalid/rel/SHA256SUMS' "$SB/called" && [ ! -e "$SB/i12/observatory.exe" ] && ok || bad "12 the URL path did not go through curl or did not stop ($RC): $OUT"

# 13. the release workflow, the installer and the version stand together
[ -f "$ROOT/.github/workflows/station-release.yml" ] && ok || bad "13 no station-release workflow"
for f in observatory.exe observatory-bridge-linux-x86_64 SHA256SUMS; do
  grep -q "$f" "$ROOT/.github/workflows/station-release.yml" && grep -q "$f" "$SCRIPT" && ok || bad "13 $f is not named by both the workflow and the installer"
done
grep -qF '[ "${GITHUB_REF_NAME}" = "v$want" ]' "$ROOT/.github/workflows/station-release.yml" && grep -q 'plugin.json' "$ROOT/.github/workflows/station-release.yml" && ok || bad "13 a tag build does not compare its tag with the kit version"
awk '/^  publish:/{p=1} p&&/contents: write/{f=1} END{exit !f}' "$ROOT/.github/workflows/station-release.yml" && ok || bad "13 the publish job has no write permission"
[ "$(grep -c 'contents: write' "$ROOT/.github/workflows/station-release.yml")" -eq 1 ] && ok || bad "13 more than one place holds a write token"

echo "station-prebuilt: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
