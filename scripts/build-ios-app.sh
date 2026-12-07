#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/check-build-space.py --path "${CARGO_TARGET_DIR:-target}" --path "${ORIUM_IOS_DERIVED_DATA:-build}"
platform="${1:-simulator}"
case "$platform" in
  simulator) sdk=iphonesimulator; destination='generic/platform=iOS Simulator'; derived=build/ios-simulator ;;
  device) sdk=iphoneos; destination='generic/platform=iOS'; derived=build/ios-device ;;
  *) echo "usage: bash scripts/build-ios-app.sh [simulator|device]" >&2; exit 1 ;;
esac
derived="${ORIUM_IOS_DERIVED_DATA:-$derived}"
xcodebuild -resolvePackageDependencies -project apps/ios/Zvyaz.xcodeproj \
  -scheme Zvyaz -clonedSourcePackagesDirPath build/ios-packages
# Device mode is an unsigned compile/link check. Installation requires the
# owner's Apple Development signing identity and provisioning in Xcode.
xcodebuild -quiet -project apps/ios/Zvyaz.xcodeproj -scheme Zvyaz \
  -clonedSourcePackagesDirPath build/ios-packages -derivedDataPath "$derived" \
  -sdk "$sdk" -destination "$destination" CODE_SIGNING_ALLOWED=NO build
