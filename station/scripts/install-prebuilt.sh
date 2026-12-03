#!/usr/bin/env bash
# Orcastration Station, prebuilt: download the two programs from the kit's GitHub release, verify them, install them.
# No Rust, no cargo, no MinGW. The build-from-source path (deploy.sh) stays an equal option: same install folder, same files.
#
# Usage: bash scripts/install-prebuilt.sh [--dry-run] [--install-root DIR] [--bridge-dir DIR]
#                                         [--shortcut-dir DIR | --no-shortcut] [--version X.Y.Z] [--from DIR|URL]
#
#   --install-root   where observatory.exe + VERSION.txt go (a WSL path on the drive you choose, e.g.
#                    /mnt/<drive>/Apps/OrcastrationStation). No built-in default: the flag, else $OBSERVATORY_INSTALL_ROOT,
#                    else `install_root=<dir>` in $OBSERVATORY_DEPLOY_CONF (default ~/.config/observatory/deploy.conf), else it
#                    ASKS in a terminal. None set and no terminal = refused.
#   --bridge-dir     where the WSL bridge goes (default ~/.local/share/observatory/bin; the window looks for it there)
#   --shortcut-dir   where 'Orcastration Station.lnk' goes (default: the Windows Desktop when the install root came from the env,
#                    the config file or the prompt, else the install root itself)
#   --version        the kit release to install (default: the version of this kit, from .claude-plugin/plugin.json)
#   --from           a folder or an http(s) base URL that holds observatory.exe, observatory-bridge-linux-x86_64 and SHA256SUMS
#                    (default: https://github.com/Artekka/orcastration-kit/releases/download/v<version>)
#   --dry-run        print every step; download and copy nothing.
#
# Trust: SHA256SUMS comes from the same release as the files, so it catches a damaged download, NOT a tampered release. The
# real check is the build provenance: with `gh` installed, each program is verified with `gh attestation verify --repo <the
# kit repo>` (it must come from this kit's release workflow) and a failed verify stops with nothing touched. Without gh the
# install goes on on the checksums alone and says so in one loud WARNING line.
# Safety: every file is checked against SHA256SUMS BEFORE anything is installed (a mismatch stops with nothing touched); each
# install copies to <name>.new, proves the copy by sha256 and only then renames over the old file, so a failure leaves the old
# copy intact. Scope of the prebuilt files: the window is Windows x86_64, the bridge is Linux x86_64 (WSL); anything else builds
# from source with deploy.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib-shortcut.sh"
. "$HERE/lib-install.sh"

DRY=0 SHORTCUT=1 VERSION="" FROM="" INSTALL_ROOT="" ROOT_FROM="" SHORTCUT_DIR=""
BRIDGE_DIR="$HOME/.local/share/observatory/bin"
KIT_REPO="Artekka/orcastration-kit"   # the repo whose release workflow must have built the files (the attestation is checked against it)
BASE_URL="https://github.com/$KIT_REPO/releases/download"
GH="${OBSERVATORY_GH:-gh}"             # test seam: a stand-in, or a name that does not exist for "no gh"
PROC_VERSION="${OBSERVATORY_PROC_VERSION:-/proc/version}"
EXE=observatory.exe
BRIDGE_ASSET=observatory-bridge-linux-x86_64

die() { echo "INSTALL REFUSED: $*" >&2; exit 1; }
step() { echo; echo "== $*"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --install-root) INSTALL_ROOT="${2:?--install-root needs a dir}"; ROOT_FROM=flag; shift ;;
    --bridge-dir) BRIDGE_DIR="${2:?--bridge-dir needs a dir}"; shift ;;
    --shortcut-dir) SHORTCUT_DIR="${2:?--shortcut-dir needs a dir}"; shift ;;
    --no-shortcut) SHORTCUT=0 ;;
    --version) VERSION="${2:?--version needs X.Y.Z}"; shift ;;
    --from) FROM="${2:?--from needs a folder or URL}"; shift ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    *) echo "unknown option: $1 (see --help)" >&2; exit 64 ;;
  esac
  shift
done

# ---------------------------------------------------------------- 1. where to, and which release
step "1. install folder and release"
DEPLOY_CONF="${OBSERVATORY_DEPLOY_CONF:-$HOME/.config/observatory/deploy.conf}"
if [ -z "$ROOT_FROM" ] && [ -n "${OBSERVATORY_INSTALL_ROOT:-}" ]; then
  INSTALL_ROOT="$OBSERVATORY_INSTALL_ROOT" ROOT_FROM=env
fi
if [ -z "$ROOT_FROM" ] && [ -f "$DEPLOY_CONF" ]; then
  INSTALL_ROOT="$(sed -n 's/^[[:space:]]*install_root[[:space:]]*=[[:space:]]*//p' "$DEPLOY_CONF" | tail -n1 | tr -d '\r')"
  [ -n "$INSTALL_ROOT" ] && ROOT_FROM=config
fi
if [ -z "$INSTALL_ROOT" ] && ans="$(ask_install_root)" && [ -n "$ans" ]; then
  INSTALL_ROOT="$ans" ROOT_FROM=prompt
fi
[ -n "$INSTALL_ROOT" ] || die "no install root: pass --install-root DIR, set OBSERVATORY_INSTALL_ROOT, or put install_root=DIR in $DEPLOY_CONF (or run this in a terminal and it asks)"
echo "install root: $INSTALL_ROOT (from $ROOT_FROM)"

if [ -z "$VERSION" ]; then
  PJ="$HERE/../../.claude-plugin/plugin.json"
  [ -f "$PJ" ] && VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PJ" 2>/dev/null)"
fi
[ -n "$VERSION" ] || [ -n "$FROM" ] || die "no release version: pass --version X.Y.Z (this copy has no .claude-plugin/plugin.json to read it from)"
case "$VERSION" in ""|[0-9]*.[0-9]*.[0-9]*) ;; *) die "the version '$VERSION' is not X.Y.Z" ;; esac
[ -n "$FROM" ] || FROM="$BASE_URL/v$VERSION"
echo "release: ${VERSION:-(from --from)}   files from: $FROM"

[ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] || die "the prebuilt bridge is Linux x86_64 only (this is $(uname -s) $(uname -m)); build from source with scripts/deploy.sh instead"

# The Station is a Windows window plus a WSL bridge, and the install folder is a Windows drive seen from WSL: on plain Linux
# there is nothing to run the window with. Checked before anything is downloaded or installed.
grep -qi 'microsoft\|wsl' "$PROC_VERSION" 2>/dev/null || die "this is not WSL (the Station is a Windows window with a bridge inside WSL). Run this in your WSL shell; nothing was downloaded or installed"

# ---------------------------------------------------------------- 2. download, verify BEFORE installing
step "2. download and verify"
WORK="$(mktemp -d)" || die "could not make a temp folder"
trap 'rm -rf "$WORK"' EXIT
fetch() {  # fetch <name>: into $WORK, from a folder or a URL
  case "$FROM" in
    http://*|https://*)
      case "$FROM" in https://*) ;; *) die "--from must be https (or a local folder): $FROM" ;; esac
      if [ "$DRY" = 1 ]; then echo "[dry-run] curl -fsSL $FROM/$1 -> $WORK/$1"; return 0; fi
      echo "+ curl -fsSL $FROM/$1"; curl -fsSL --retry 2 -o "$WORK/$1" "$FROM/$1" || die "download of $FROM/$1 failed (is the release published for v${VERSION:-?}?)" ;;
    *)
      if [ "$DRY" = 1 ]; then echo "[dry-run] cp $FROM/$1 -> $WORK/$1"; return 0; fi
      [ -f "$FROM/$1" ] || die "$FROM/$1 does not exist"
      echo "+ cp $FROM/$1"; cp -f "$FROM/$1" "$WORK/$1" || die "copy of $FROM/$1 failed" ;;
  esac
}
for f in SHA256SUMS "$EXE" "$BRIDGE_ASSET"; do fetch "$f"; done
if [ "$DRY" = 1 ]; then
  echo "[dry-run] sha256sum -c SHA256SUMS (the two programs must both match; nothing installs otherwise)"
else
  for f in "$EXE" "$BRIDGE_ASSET"; do
    want="$(awk -v f="$f" '$2==f || $2=="*" f {print $1; exit}' "$WORK/SHA256SUMS")"
    [ -n "$want" ] || die "SHA256SUMS has no line for $f; nothing was installed"
    have="$(sha256sum "$WORK/$f" | cut -d' ' -f1)"
    echo "$have  $f"
    [ "$want" = "$have" ] || die "$f does not match SHA256SUMS ($have != $want); nothing was installed"
  done
  echo "ok: both programs match SHA256SUMS"
fi

# Build provenance: the check that a copied-in or swapped release file cannot pass.
step "2b. build provenance"
if [ "$DRY" = 1 ]; then
  echo "[dry-run] $GH attestation verify <each program> --repo $KIT_REPO --signer-workflow .../station-release.yml${VERSION:+ --source-ref refs/tags/v$VERSION} (stops with nothing installed on a failed verify; without gh it says so and goes on on the checksums alone)"
elif command -v "$GH" >/dev/null 2>&1; then
  # Pin WHO signed (this kit's release workflow, not any run in the repo) and, when the version is known, WHICH ref (its tag).
  vargs=(--repo "$KIT_REPO" --signer-workflow "$KIT_REPO/.github/workflows/station-release.yml")
  [ -n "$VERSION" ] && vargs+=(--source-ref "refs/tags/v$VERSION")
  for f in "$EXE" "$BRIDGE_ASSET"; do
    echo "+ $GH attestation verify $f ${vargs[*]}"
    vout="$("$GH" attestation verify "$WORK/$f" "${vargs[@]}" 2>&1)" || {
      echo "$vout" >&2
      echo "hint: gh gives this same failure when it is not logged in or is too old to know \`attestation\`: run \`gh auth login\` or update gh, then run this again." >&2
      die "the build provenance (attestation) of $f could not be verified: it may not come from $KIT_REPO's release workflow${VERSION:+ on tag v$VERSION}. Nothing was installed"
    }
  done
  echo "ok: both programs were built by $KIT_REPO's station-release.yml workflow${VERSION:+ from tag v$VERSION} (build provenance verified)"
else
  echo "WARNING: gh is not installed: the programs were checked against SHA256SUMS only, which catches a damaged download but not a tampered release. Install gh (https://cli.github.com), then run this again to verify the build provenance."
fi

# The bridge must be able to start here (a wrong glibc or a blocked binary shows now, with nothing installed yet).
if [ "$DRY" = 1 ]; then
  echo "[dry-run] run the downloaded bridge once with --help; it must start"
else
  chmod +x "$WORK/$BRIDGE_ASSET" || die "could not mark the bridge executable"
  timeout 20 "$WORK/$BRIDGE_ASSET" --help >/dev/null 2>&1 || die "the bridge cannot start on this machine (it needs Linux x86_64 with a recent glibc); nothing was installed. Build from source with scripts/deploy.sh instead"
  echo "ok: the bridge starts"
fi

# ---------------------------------------------------------------- 3. install (copy, prove, rename)
step "3. install"
run() { if [ "$DRY" = 1 ]; then echo "[dry-run] $*"; else echo "+ $*"; "$@"; fi; }
install_one() {  # install_one <downloaded file> <dest dir> <dest name>
  local src="$1" dir="$2" name="$3" a b new="$2/$3.new"
  run mkdir -p "$dir"
  if [ "$DRY" = 1 ]; then
    echo "[dry-run] cp -f $src $new; sha256 must match; mv -f $new $dir/$name"
    return
  fi
  if ! cp -f "$src" "$new"; then rm -f "$new"; die "copying to $new failed (disk full? permissions?). The old $dir/$name is untouched."; fi
  a="$(sha256sum "$src" | cut -d' ' -f1)"; b="$(sha256sum "$new" | cut -d' ' -f1)"
  echo "$b  copied    $new"
  if [ "$a" != "$b" ]; then rm -f "$new"; die "the copy $new does not match the download. The old $dir/$name is untouched."; fi
  if ! mv -f "$new" "$dir/$name"; then rm -f "$new"; die "could not replace $dir/$name (is Orcastration Station running? close it and run this again). The old copy is untouched."; fi
}
install_one "$WORK/$EXE" "$INSTALL_ROOT" "$EXE"
install_one "$WORK/$BRIDGE_ASSET" "$BRIDGE_DIR" observatory-bridge
chmod +x "$BRIDGE_DIR/observatory-bridge" 2>/dev/null || [ "$DRY" = 1 ] || die "could not mark the bridge executable"
if [ "$DRY" = 1 ]; then
  echo "[dry-run] write $INSTALL_ROOT/VERSION.txt"
else
  {
    printf 'Orcastration Station %s (prebuilt)\ninstalled %s\n\n' "${VERSION:-from $FROM}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '%s  %s\n' "$(sha256sum "$INSTALL_ROOT/$EXE" | cut -d' ' -f1)" "$EXE"
    printf '%s  %s\n' "$(sha256sum "$BRIDGE_DIR/observatory-bridge" | cut -d' ' -f1)" observatory-bridge
  } > "$INSTALL_ROOT/VERSION.txt" || die "could not write VERSION.txt"
fi

# ---------------------------------------------------------------- 4. desktop shortcut (idempotent, same as deploy.sh)
step "4. shortcut"
if [ "$SHORTCUT" = 0 ]; then
  echo "skipped (--no-shortcut)"
else
  if [ -z "$SHORTCUT_DIR" ]; then
    if [ "$ROOT_FROM" != flag ]; then
      desk="$(powershell.exe -NoProfile -Command "[Environment]::GetFolderPath('Desktop')" | tr -d '\r')"
      [ -n "$desk" ] || die "could not find the Windows Desktop folder"
      SHORTCUT_DIR="$(wslpath -u "$desk")"
    else
      SHORTCUT_DIR="$INSTALL_ROOT"
    fi
  fi
  lnk_win="$(wslpath -w "$SHORTCUT_DIR")\\Orcastration Station.lnk"
  exe_win="$(wslpath -w "$INSTALL_ROOT")\\$EXE"
  dir_win="$(wslpath -w "$INSTALL_ROOT")"
  ps="$(shortcut_ps "$lnk_win" "$exe_win" "$dir_win")"
  if [ "$DRY" = 1 ]; then
    echo "[dry-run] powershell.exe: Orcastration Station.lnk in $SHORTCUT_DIR -> $exe_win"
  else
    powershell.exe -NoProfile -Command "$ps" | tr -d '\r' || die "shortcut creation failed"
  fi
fi
echo
if [ "$DRY" = 1 ]; then echo "DRY RUN DONE: nothing was downloaded or copied"; else echo "INSTALLED Orcastration Station ${VERSION:-} (prebuilt) -> $INSTALL_ROOT"; fi
