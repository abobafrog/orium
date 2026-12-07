#!/bin/bash
# Offline, per-user installation. No download, shell profile, service or SSH changes.
set -euo pipefail
umask 077
orium_version='@RELEASE@'
orium_platform='@PLATFORM@'
orium_source="$(cd "$(dirname "$0")" && pwd -P)"
case "$orium_platform:$(uname -s)" in
  macos:Darwin) orium_base="${ORIUM_INSTALL_BASE:-$HOME/Applications/ORIUM}" ;;
  linux:Linux)
    [[ "$(uname -m)" = x86_64 ]] || { echo 'This package requires Linux x86_64.' >&2; exit 1; }
    orium_base="${ORIUM_INSTALL_BASE:-${XDG_DATA_HOME:-$HOME/.local/share}/ORIUM/versions}" ;;
  *) echo 'Package does not match this operating system.' >&2; exit 1 ;;
esac
[[ "$orium_base" = /* && "$orium_base" != / ]] || { echo 'Installation base must be an absolute user directory.' >&2; exit 1; }
orium_check="$orium_base"
while [[ "$orium_check" != / ]]; do
  [[ ! -L "$orium_check" ]] || { echo 'Symlink in installation path refused.' >&2; exit 1; }
  orium_check="$(dirname "$orium_check")"
done
orium_verify() {
  if [[ "$orium_platform" = macos ]]; then
    (cd "$1" && /usr/bin/shasum -a 256 -c BINARY-SHA256SUMS.txt >/dev/null)
    /usr/bin/codesign --verify --deep --strict "$1/ORIUM Host.app"
  else
    (cd "$1" && sha256sum --strict -c BINARY-SHA256SUMS.txt >/dev/null)
  fi
}
orium_verify "$orium_source"
mkdir -p "$orium_base"
orium_target="$orium_base/$orium_version"
orium_lock="$orium_base/.install-$orium_version.lock"
mkdir "$orium_lock" || { echo 'Another installation is active; no files changed.' >&2; exit 1; }
orium_stage=''
orium_cleanup() {
  if [[ -n "$orium_stage" && -d "$orium_stage" ]]; then rm -rf -- "$orium_stage"; fi
  rmdir "$orium_lock"
}
trap orium_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -e "$orium_target" || -L "$orium_target" ]]; then
  [[ -d "$orium_target" && ! -L "$orium_target" && -f "$orium_target/BINARY-SHA256SUMS.txt" ]] || { echo 'Existing destination refused.' >&2; exit 1; }
  cmp -s "$orium_source/BINARY-SHA256SUMS.txt" "$orium_target/BINARY-SHA256SUMS.txt" || { echo 'Different build already installed; existing version preserved.' >&2; exit 1; }
  orium_verify "$orium_target"
  echo "Already installed: $orium_target"
  exit 0
fi
orium_stage="$(mktemp -d "$orium_base/.install-$orium_version.XXXXXX")"
if [[ "$orium_platform" = macos ]]; then
  /usr/bin/ditto "$orium_source/ORIUM Host.app" "$orium_stage/ORIUM Host.app"
else
  install -m 700 "$orium_source/orium-host" "$orium_stage/orium-host"
  install -m 700 "$orium_source/orium-monitor" "$orium_stage/orium-monitor"
fi
cp "$orium_source/BINARY-SHA256SUMS.txt" "$orium_stage/BINARY-SHA256SUMS.txt"
for orium_notice in LICENSE.txt THIRD-PARTY-NOTICES.txt INSTALL.txt RELEASE-NOTES.txt; do
  if [[ -f "$orium_source/$orium_notice" ]]; then cp "$orium_source/$orium_notice" "$orium_stage/$orium_notice"; fi
done
if [[ -d "$orium_source/THIRD-PARTY-NOTICES" ]]; then cp -R "$orium_source/THIRD-PARTY-NOTICES" "$orium_stage/THIRD-PARTY-NOTICES"; fi
orium_verify "$orium_stage"
[[ ! -e "$orium_target" && ! -L "$orium_target" ]] || { echo 'Destination appeared during installation; preserved.' >&2; exit 1; }
mv "$orium_stage" "$orium_target"
orium_stage=''
echo "Installed offline: $orium_target"
echo 'Nothing was started. Profiles, SSH, services, PATH, firewall, sleep and VPN were not changed.'
