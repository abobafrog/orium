#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 ]]; then
    echo "usage: bash scripts/test-ios.sh [SIMULATOR_UDID]" >&2
    exit 1
fi
simulator="${1:-}"
if [[ -z "$simulator" ]]; then
    simulator="$(xcrun simctl list devices available --json | python3 -c 'import json,sys; devices=[d for group in json.load(sys.stdin)["devices"].values() for d in group if d.get("isAvailable") and d["name"].startswith("iPhone")]; devices.sort(key=lambda d: d["state"]!="Booted"); print(devices[0]["udid"] if devices else "")')"
fi
if [[ ! "$simulator" =~ ^[0-9A-Fa-f-]{36}$ ]]; then
    echo "No iPhone Simulator available. Install an iOS runtime in Xcode Settings → Components." >&2
    exit 1
fi
if ! xcrun simctl list devices booted | /usr/bin/grep -q "$simulator"; then
    xcrun simctl boot "$simulator"
fi
xcrun simctl bootstatus "$simulator" -b
xcodebuild -quiet -project apps/ios/Zvyaz.xcodeproj -scheme Zvyaz \
  -clonedSourcePackagesDirPath build/ios-packages -derivedDataPath build/ios-simulator \
  -destination "platform=iOS Simulator,id=$simulator" \
  -parallel-testing-enabled NO CODE_SIGN_IDENTITY=- test
