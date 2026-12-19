#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/check-build-space.py --path "${CARGO_TARGET_DIR:-target}" --path "${ORIUM_SWIFT_BUILD_PATH:-build/macos-swift}" --path "${ORIUM_MAC_APP_PATH:-build/ORIUM Host.app}"
# Public artifacts must not embed the builder's home path or personal certificate.
swift_build_args=(--package-path apps/macos -c release)
if [ "${ORIUM_PUBLIC_BUILD:-0}" = "1" ]; then
    if [ -n "${RUSTFLAGS:-}" ]; then
        echo "Public builds require RUSTFLAGS unset; use CARGO_ENCODED_RUSTFLAGS for extra flags." >&2
        exit 1
    fi
    export CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS:+$CARGO_ENCODED_RUSTFLAGS$'\x1f'}--remap-path-prefix=$HOME=/build/user"
    export ORIUM_CODESIGN_IDENTITY=-
    swift_build_args+=(-Xswiftc -file-prefix-map -Xswiftc "$HOME=/build/user"
                        -Xswiftc -debug-prefix-map -Xswiftc "$HOME=/build/user"
                        -Xcc "-ffile-prefix-map=$HOME=/build/user"
                        -Xcc "-fdebug-prefix-map=$HOME=/build/user")
fi
cargo_release_path="${CARGO_TARGET_DIR:-target}/release"
cargo build --locked --release -p zvyaz-mac-agent -p zvyaz-core --bin zvyaz-mac-agent --bin zvyaz-pairing-agent
cargo build --locked --release -p zvyaz-mac-agent --bin orium-host
cargo build --locked --release -p orium-monitor
swift_build_path="${ORIUM_SWIFT_BUILD_PATH:-build/macos-swift}"
swift build "${swift_build_args[@]}" --scratch-path "$swift_build_path"
app="${ORIUM_MAC_APP_PATH:-build/ORIUM Host.app}"
signing_identity="${ORIUM_CODESIGN_IDENTITY:--}"
if [ "$signing_identity" = "-" ] && [ -z "${ORIUM_CODESIGN_IDENTITY+x}" ]; then
    # Reuse an existing development identity when unambiguous. Stable Apple
    # requirements survive rebuilds; never weaken Keychain ACLs to ad-hoc IDs.
    candidates="$(security find-identity -v -p codesigning | awk '/Apple Development:/ {print $2}')"
    if [ "$(printf '%s\n' "$candidates" | awk 'NF {n++} END {print n+0}')" = "1" ]; then
        signing_identity="$candidates"
    fi
fi
mkdir -p "$app/Contents/MacOS"
cp "$swift_build_path/release/orium-git" "$app/Contents/MacOS/orium-git"
if [ "${ORIUM_PUBLIC_BUILD:-0}" = "1" ]; then xcrun strip -S "$app/Contents/MacOS/orium-git"; fi
codesign --force --identifier app.zvyaz.git-access --sign "$signing_identity" "$app/Contents/MacOS/orium-git"
cp "$swift_build_path/release/orium-screen" "$app/Contents/MacOS/orium-screen"
if [ "${ORIUM_PUBLIC_BUILD:-0}" = "1" ]; then xcrun strip -S "$app/Contents/MacOS/orium-screen"; fi
codesign --force --identifier app.zvyaz.screen-preview --sign "$signing_identity" "$app/Contents/MacOS/orium-screen"
cp "$swift_build_path/release/ZvyazMac" "$app/Contents/MacOS/ZvyazMac"
if [ "${ORIUM_PUBLIC_BUILD:-0}" = "1" ]; then xcrun strip -S "$app/Contents/MacOS/ZvyazMac"; fi
cp "$cargo_release_path"/zvyaz-mac-agent "$app/Contents/MacOS/zvyaz-mac-agent"
cp "$cargo_release_path"/orium-host "$app/Contents/MacOS/orium-host"
codesign --force --sign "$signing_identity" "$app/Contents/MacOS/orium-host"
cp "$cargo_release_path"/zvyaz-pairing-agent "$app/Contents/MacOS/zvyaz-pairing-agent"
cp "$cargo_release_path"/orium-monitor "$app/Contents/MacOS/orium-monitor"
codesign --force --sign "$signing_identity" "$app/Contents/MacOS/orium-monitor"
mkdir -p "$app/Contents/Resources"
xcrun xcstringstool compile --output-directory "$app/Contents/Resources" apps/shared/Localizable.xcstrings
cp apps/macos/ORIUM.icns apps/macos/ORIUMMenu*Template.png "$app/Contents/Resources/"
cp scripts/approve-ssh-device.py "$app/Contents/Resources/approve-ssh-device.py"
codesign --force --sign "$signing_identity" "$app/Contents/MacOS/zvyaz-pairing-agent"
cp apps/macos/Info.plist "$app/Contents/Info.plist"
codesign --force --sign "$signing_identity" "$app/Contents/MacOS/zvyaz-mac-agent"
codesign --force --sign "$signing_identity" "$app"
echo "Built $app (public builds use ad-hoc signing; no login item was registered)."
