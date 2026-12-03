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
# gh stand-in: records its call; FAKE_GH_RC makes a verify fail. OBSERVATORY_GH names it (an absent name = "no gh installed").
printf '#!/bin/sh\necho "gh $*" >> "%s/gh.called"\n[ "${FAKE_GH_RC:-0}" = 0 ] || echo "GHSTUBERR: no matching attestation" >&2\nexit "${FAKE_GH_RC:-0}"\n' "$SB" > "$SB/bin/gh"
chmod +x "$SB/bin/curl" "$SB/bin/uname" "$SB/bin/gh"
# the installer reads /proc/version for the WSL check; the test points it at a file
printf 'Linux version 5.15.0 (root@host) microsoft-standard-WSL2\n' > "$SB/procversion"
export OBSERVATORY_GH="$SB/bin/gh" OBSERVATORY_PROC_VERSION="$SB/procversion"
run() { OUT="$(PATH="${EXTRA_PATH:+$EXTRA_PATH:}$SB/bin:$PATH" bash "$SCRIPT" "$@" 2>&1 </dev/null)"; RC=$?; }

# a fake release folder: two "programs", their sums
REL="$SB/rel"; mkdir -p "$REL"
printf 'exe-bytes' > "$REL/observatory.exe"
printf '#!/bin/sh\necho "usage: observatory-bridge"\n' > "$REL/observatory-bridge-linux-x86_64"   # a bridge that starts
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

# 14. build provenance: with gh, both programs are verified against the KIT repo before anything installs
rm -f "$SB/gh.called"; rm -rf "$SB/i14" "$SB/b14"
run --from "$REL" --version 9.9.9 --no-shortcut --bridge-dir "$SB/b14" --install-root "$SB/i14"
[ "$RC" -eq 0 ] && [ "$(grep -c 'attestation verify' "$SB/gh.called")" -eq 2 ] && grep -q -- '--repo Artekka/orcastration-kit' "$SB/gh.called" && ok || bad "14 gh did not verify both programs against the kit repo ($RC): $OUT"
grep 'attestation verify' "$SB/gh.called" | grep -q 'observatory.exe' && grep 'attestation verify' "$SB/gh.called" | grep -q 'observatory-bridge-linux-x86_64' && ok || bad "14 a program was not verified"
# 14b. only THIS kit's release workflow, on the release's own tag, counts; the ok line claims only that
grep 'attestation verify' "$SB/gh.called" | grep -q -- '--signer-workflow Artekka/orcastration-kit/.github/workflows/station-release.yml' && ok || bad "14b the verify does not pin the signer workflow"
[ "$(grep 'attestation verify' "$SB/gh.called" | grep -c -- '--source-ref refs/tags/v9.9.9')" -eq 2 ] && ok || bad "14b the verify does not pin the tag ref for both programs"
echo "$OUT" | grep -q "built by Artekka/orcastration-kit's station-release.yml workflow from tag v9.9.9" && ok || bad "14b the ok line does not say what was proven: $OUT"
# 14c. no version known (no plugin.json beside the script, none given): no --source-ref, the signer pin stays
mkdir -p "$SB/nover/station/scripts"; cp "$ROOT"/station/scripts/*.sh "$SB/nover/station/scripts/"; rm -f "$SB/gh.called"
OUT="$(PATH="$SB/bin:$PATH" bash "$SB/nover/station/scripts/install-prebuilt.sh" --from "$REL" --no-shortcut --bridge-dir "$SB/b14c" --install-root "$SB/i14c" 2>&1 </dev/null)"; RC=$?
[ "$RC" -eq 0 ] && grep -q -- '--signer-workflow' "$SB/gh.called" && ! grep -q -- '--source-ref' "$SB/gh.called" && ok || bad "14c without a version the verify must pin the signer only ($RC): $OUT"
# 15. a failed verify refuses; nothing installs (the checksums alone would have passed)
rm -rf "$SB/i15" "$SB/b15"
OUT="$(FAKE_GH_RC=1 PATH="$SB/bin:$PATH" bash "$SCRIPT" --from "$REL" --version 9.9.9 --no-shortcut --bridge-dir "$SB/b15" --install-root "$SB/i15" 2>&1 </dev/null)"; RC=$?
[ "$RC" -ne 0 ] && echo "$OUT" | grep -qi 'attestation' && [ ! -e "$SB/i15/observatory.exe" ] && [ ! -e "$SB/b15/observatory-bridge" ] && ok || bad "15 a failed attestation was not refused ($RC): $OUT"
# 15b. gh's own words come first, then ONE hint line (not logged in / too old gives the same failure)
g="$(echo "$OUT" | grep -n 'GHSTUBERR' | head -1 | cut -d: -f1)"; h="$(echo "$OUT" | grep -n 'gh auth login' | head -1 | cut -d: -f1)"
[ -n "$g" ] && [ -n "$h" ] && [ "$g" -lt "$h" ] && [ "$(echo "$OUT" | grep -c 'gh auth login')" -eq 1 ] && ok || bad "15b gh's output does not come first, then one hint line: $OUT"
# 16. no gh: the install goes on on the checksums alone and says so in one loud line
rm -rf "$SB/i16" "$SB/b16"
OUT="$(OBSERVATORY_GH="$SB/no-such-gh" PATH="$SB/bin:$PATH" bash "$SCRIPT" --from "$REL" --version 9.9.9 --no-shortcut --bridge-dir "$SB/b16" --install-root "$SB/i16" 2>&1 </dev/null)"; RC=$?
[ "$RC" -eq 0 ] && [ -f "$SB/i16/observatory.exe" ] && ok || bad "16 no gh stopped the install ($RC): $OUT"
[ "$(echo "$OUT" | grep -c '^WARNING: gh is not installed')" -eq 1 ] && echo "$OUT" | grep -q 'SHA256SUMS only' && ok || bad "16 no loud single warning: $OUT"
# 17. a bridge that cannot start fails the install, with nothing installed
BADB="$SB/badb"; cp -r "$REL" "$BADB"; printf '#!/bin/sh\nexit 3\n' > "$BADB/observatory-bridge-linux-x86_64"; ( cd "$BADB" && sha256sum observatory.exe observatory-bridge-linux-x86_64 > SHA256SUMS )
run --from "$BADB" --version 9.9.9 --no-shortcut --bridge-dir "$SB/b17" --install-root "$SB/i17"
[ "$RC" -ne 0 ] && echo "$OUT" | grep -qi 'cannot start' && [ ! -e "$SB/i17/observatory.exe" ] && [ ! -e "$SB/b17/observatory-bridge" ] && ok || bad "17 a bridge that cannot start was installed ($RC): $OUT"
# 18. not WSL: refused before anything is downloaded or installed
printf 'Linux version 6.1.0 (builder) generic\n' > "$SB/procplain"
rm -f "$SB/called"
OUT="$(OBSERVATORY_PROC_VERSION="$SB/procplain" PATH="$SB/bin:$PATH" bash "$SCRIPT" "${common[@]}" --install-root "$SB/i18" 2>&1 </dev/null)"; RC=$?
[ "$RC" -ne 0 ] && echo "$OUT" | grep -q 'WSL' && [ ! -e "$SB/i18" ] && [ ! -e "$SB/called" ] && ok || bad "18 a non-WSL host was not refused ($RC): $OUT"
# 19. the copy proof: a copy that differs from the download is refused and the OLD files stay (cp stand-in corrupts a .new copy)
mkdir -p "$SB/cpbin"; printf '#!/bin/sh\nfor a; do l="$a"; done\ncase "$l" in *.new) printf corrupt > "$l"; exit 0;; esac\nexec /bin/cp "$@"\n' > "$SB/cpbin/cp"; chmod +x "$SB/cpbin/cp"
before="$(sha "$INST/observatory.exe")"
EXTRA_PATH="$SB/cpbin" run "${common[@]}" --install-root "$INST"
[ "$RC" -ne 0 ] && echo "$OUT" | grep -q 'does not match the download' && [ "$(sha "$INST/observatory.exe")" = "$before" ] && [ -z "$(ls "$INST" | grep '\.new$')" ] && ok || bad "19 a corrupted copy was installed ($RC): $OUT"
# 20. the workflow: provenance, least privilege, a build with no restored cache, no overwrite, the checksum check, --verify-tag
WF="$ROOT/.github/workflows/station-release.yml"
buildjob="$(awk '/^  build:/{p=1} /^  publish:/{p=0} p' "$WF")"; pubjob="$(awk '/^  publish:/{p=1} p' "$WF")"
echo "$buildjob" | grep -Eq 'uses: actions/attest-build-provenance@[0-9a-f]{40} ' && ok || bad "20 no SHA-pinned attest-build-provenance step in the build job"
echo "$buildjob" | grep -q 'id-token: write' && echo "$buildjob" | grep -q 'attestations: write' && ok || bad "20 the build job lacks id-token/attestations write"
[ "$(grep -c 'id-token: write' "$WF")" -eq 1 ] && [ "$(grep -c 'attestations: write' "$WF")" -eq 1 ] && ! echo "$pubjob" | grep -q 'id-token\|attestations' && ok || bad "20 id-token or attestations write is held outside the build job"
echo "$buildjob" | grep -q 'runs-on: ubuntu-22.04' && ok || bad "20 the build job is not on ubuntu-22.04 (the bridge's glibc floor)"
grep -q -- '--clobber' "$WF" && bad "20 the upload may overwrite assets (--clobber)" || ok
echo "$pubjob" | grep -q -- '--json assets' && ok || bad "20 the publish job does not look at the release's assets before uploading"
grep -q 'actions/cache' "$WF" && bad "20 the release build restores a cache" || ok
echo "$pubjob" | grep -qF '[ "$held" = 0 ] || {' && echo "$pubjob" | grep -q 'refusing to replace them' && ok || bad "20 the publish guard against a release that already holds files is gone"
echo "$buildjob" | awk '/Attest the build provenance/{p=1} p&&/^      - name:/&&!/Attest/{exit} p' | grep -qF "if: startsWith(github.ref, 'refs/tags/v')" && ok || bad "20 the attest step is not gated on a tag (a manual run would sign too)"
echo "$pubjob" | grep -q 'sha256sum -c SHA256SUMS' && ok || bad "20 the publish job does not run sha256sum -c"
echo "$pubjob" | grep -q -- '--verify-tag' && ok || bad "20 the release is not created with --verify-tag"
# 21. the kit-init step-10 block runs for BOTH answers (a cli answer has no folder)
blk="$(awk '/^10\. \*\*Interface/{p=1} p&&/^   ```bash/{f=1;next} f&&/^   ```/{exit} f' "$ROOT/skills/kit-init/SKILL.md" | grep -v '^   IFACE=\|^   FOLDER=' | sed 's/^   //')"
[ -n "$blk" ] && ok || bad "21 no bash block under kit-init step 10"
PROJ="$SB/proj"; mkdir -p "$PROJ/docs/orchestration"; printf 'team:\n  terminal:   tmux\n' > "$PROJ/docs/orchestration/ORCHESTRATION.md"
OUT="$(cd "$PROJ" && IFACE=cli FOLDER="" CLAUDE_PLUGIN_ROOT="$ROOT" bash -c "$blk" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && ok || bad "21 the step-10 block fails for a cli answer with no folder ($RC): $OUT"
OUT="$(cd "$PROJ" && IFACE=station FOLDER="/mnt/d/Apps/OS" CLAUDE_PLUGIN_ROOT="$ROOT" bash -c "$blk" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && echo "$OUT" | grep -q '/mnt/d/Apps/OS' && ok || bad "21 the step-10 block loses the station folder ($RC): $OUT"
# 22. docs: Rust and MinGW only for a source build; the trust model in plain words
for f in "$ROOT/README.md" "$ROOT/station/README.md"; do
  grep -i -A2 'rust toolchain via rustup' "$f" | grep -qi 'only to build from source' && ok || bad "22 $f: the Requirements list does not say Rust is needed only to build from source"
  grep -qi 'noexec' "$f" && ok || bad "22 $f does not warn that a noexec /tmp fails the bridge start check"
  grep -qi 'tampered' "$f" && grep -q 'gh attestation verify' "$f" && grep -qi 'build provenance' "$f" && ok || bad "22 $f does not state the trust model (checksums vs build provenance)"
done

echo "station-prebuilt: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
