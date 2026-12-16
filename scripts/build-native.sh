#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate --spec Native/project.yml
fi
xcodebuild -project Native/XpixNative.xcodeproj -scheme XpixNative \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath artifacts/native-build build
printf '\nApp: %s/artifacts/native-build/Build/Products/Release/Pixora.app\n' "$PWD"
