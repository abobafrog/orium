#!/bin/bash
# Mount and install only the adjacent, fixed, verified local DMG. No network.
set -euo pipefail
umask 077
orium_source="$(cd "$(dirname "$0")" && pwd -P)"
orium_asset="$orium_source/@ASSET@"
orium_expected='@SHA256@'
[[ -f "$orium_asset" && ! -L "$orium_asset" ]] || { echo 'Place the fixed DMG beside this installer.' >&2; exit 1; }
orium_actual="$(/usr/bin/shasum -a 256 "$orium_asset")"
[[ "${orium_actual%% *}" = "$orium_expected" ]] || { echo 'DMG SHA256 mismatch.' >&2; exit 1; }
orium_mount="$(mktemp -d "${TMPDIR:-/tmp}/orium-install.XXXXXX")"
orium_mounted=0
orium_cleanup() {
  if [[ "$orium_mounted" = 1 ]]; then /usr/bin/hdiutil detach -quiet "$orium_mount" || return; fi
  rmdir "$orium_mount"
}
trap orium_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
/usr/bin/hdiutil attach -quiet -readonly -nobrowse -mountpoint "$orium_mount" "$orium_asset"
orium_mounted=1
/bin/bash "$orium_mount/install.sh"
