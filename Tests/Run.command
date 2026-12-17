#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="$(xcrun --sdk macosx --show-sdk-path)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
xcrun --sdk macosx clang -isysroot "$sdk" -mmacosx-version-min=15.0 -I"$sdk/usr/include/libxml2" \
  -c TideRead/Core/Markup.c -o "$work/Markup.o"
xcrun --sdk macosx swiftc -sdk "$sdk" -target "$(uname -m)-apple-macosx15.0" \
  -swift-version 5 -parse-as-library -import-objc-header TideRead/Core/Markup.h \
  TideRead/Core/*.swift Tests/CoreTests.swift "$work/Markup.o" -lxml2 -o "$work/Tests"
if command -v python3 >/dev/null 2>&1 && python3 -V >/dev/null 2>&1; then
    python3 Tests/HTTPFixture.py "$work/Tests" TideRead/Resources/Edition.json
else
    "$work/Tests" TideRead/Resources/Edition.json
fi
