#!/bin/bash
# Xcode 27.2 routes SwiftTerm's executable dependency to the iOS SDK/products
# directory, while the approved build plugin expects a native macOS tool.
# Build the exact pinned upstream source for the host; leave plugin validation on.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${1:?usage: prepare-swiftterm-host-tool.sh DERIVED_DATA [Debug|Release]}"
configuration="${2:-Debug}"
case "$configuration" in Debug|Release) ;; *) echo "Unsupported build configuration" >&2; exit 1 ;; esac
package="build/ios-packages/checkouts/SwiftTerm"
if [[ ! -d "$package" ]]; then
    package="$derived/SourcePackages/checkouts/SwiftTerm"
fi
expected=$(python3 -c 'import json; d=json.load(open("apps/ios/Zvyaz.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")); print(next(p["state"]["revision"] for p in d["pins"] if p["identity"]=="swiftterm"))')
actual=$(git -C "$package" rev-parse HEAD)
if [[ "$expected" != "$actual" ]]; then
    echo "SwiftTerm checkout differs from Package.resolved; resolve pinned dependencies first" >&2
    exit 1
fi
if ! git -C "$package" diff --quiet HEAD -- Sources/SwiftTermBuildInfoGenerator Plugins/SwiftTermBuildInfoPlugin; then
    echo "Refusing to build a locally modified SwiftTerm host tool/plugin" >&2
    exit 1
fi
host_arch=$(uname -m)
case "$host_arch" in arm64|x86_64) ;; *) echo "Unsupported Mac architecture" >&2; exit 1 ;; esac
mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p "$derived/Build/Products/$configuration" "$derived/ORIUMHostModuleCache"
derived="$(cd "$derived" && pwd -P)"
xcrun --sdk macosx swiftc -parse-as-library -O -sdk "$mac_sdk" \
  -target "$host_arch-apple-macosx13.0" -module-cache-path "$derived/ORIUMHostModuleCache" \
  "$package/Sources/SwiftTermBuildInfoGenerator/BuildInfoGenerator.swift" \
  -o "$derived/Build/Products/$configuration/SwiftTermBuildInfoGenerator"
