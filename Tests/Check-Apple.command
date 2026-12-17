#!/bin/bash
# Optional compile check for both SwiftUI targets. It does not install either app.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
for destination in "platform=macOS" "generic/platform=iOS Simulator"; do
    echo "正在编译 $destination"
    xcrun xcodebuild -project TideRead.xcodeproj -scheme TideRead \
      -configuration Debug -destination "$destination" -derivedDataPath "$work" \
      CODE_SIGNING_ALLOWED=NO build
done
echo "两个平台的编译检查已通过。"

