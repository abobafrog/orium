#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/check-build-space.py --path "${CARGO_TARGET_DIR:-target}" --path "${ORIUM_IOS_DERIVED_DATA:-build}"
xcodebuild -version
for target in aarch64-apple-ios aarch64-apple-ios-sim; do
    if ! rustup target list --installed | /usr/bin/grep -qx "$target"; then
        echo "Missing Rust target: $target. Install it with rustup target add $target" >&2
        exit 1
    fi
done
export IPHONEOS_DEPLOYMENT_TARGET=17.0
SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)" cargo build --locked --release -p zvyaz-ffi --target aarch64-apple-ios
SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)" cargo build --locked --release -p zvyaz-ffi --target aarch64-apple-ios-sim
mkdir -p apps/ios/Frameworks
# Refuse to overwrite a framework; move the prior generated build aside first.
xcodebuild -create-xcframework \
  -library target/aarch64-apple-ios/release/libzvyaz_ffi.a -headers crates/ffi/include \
  -library target/aarch64-apple-ios-sim/release/libzvyaz_ffi.a -headers crates/ffi/include \
  -output apps/ios/Frameworks/ZvyazCore.xcframework
python3 scripts/generate-xcode-project.py "$@"
echo "Open apps/ios/Zvyaz.xcodeproj; choose your signing team and device."
