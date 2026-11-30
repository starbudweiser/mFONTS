#!/bin/zsh
# Tests du cœur sans interface : un paquet XCTest compilé avec swiftc (pas de Package.swift), lancé par xctest.
set -euo pipefail
cd "$(dirname "$0")"
OUT="build/Tests.xctest/Contents/MacOS"
rm -rf build/Tests.xctest; mkdir -p "$OUT"
PLATFORM="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer"
swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14" -module-name MFontsTests -emit-library -Xlinker -bundle \
  -F "$PLATFORM/Library/Frameworks" -I "$PLATFORM/usr/lib" -L "$PLATFORM/usr/lib" \
  -Xlinker -rpath -Xlinker "$PLATFORM/Library/Frameworks" -Xlinker -rpath -Xlinker "$PLATFORM/usr/lib" \
  -o "$OUT/Tests" Sources/FontHealth.swift Sources/FontCareCore.swift Sources/DB.swift Tests/*.swift
xcrun xctest build/Tests.xctest
