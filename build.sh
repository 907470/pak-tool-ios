#!/bin/bash
# Builds an unsigned PakTool.ipa for iPhone (needs Xcode's command line tools, so macOS).
set -euo pipefail
cd "$(dirname "$0")"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
rm -rf build
mkdir -p build/Payload/PakTool.app
xcrun --sdk iphoneos swiftc -O -swift-version 5 -parse-as-library \
  -target arm64-apple-ios16.0 -sdk "$SDK" \
  Sources/*.swift -o build/Payload/PakTool.app/PakTool
cp Info.plist build/Payload/PakTool.app/Info.plist
printf 'APPL????' > build/Payload/PakTool.app/PkgInfo
(cd build && zip -qry PakTool-unsigned.ipa Payload)
ls -l build/PakTool-unsigned.ipa
