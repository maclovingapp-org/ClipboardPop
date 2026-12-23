#!/bin/bash
# Development build (Debug, separate "ClipboardPop Dev" identity and data). Never changes the version.
#   scripts/build.sh [--release]   (--release builds the Release configuration without versioning or installing)
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=Debug; [ "${1:-}" = "--release" ] && CONFIG=Release
scripts/detect-signing.sh >/dev/null
command -v xcodegen >/dev/null && xcodegen generate --quiet
xcodebuild -project ClipboardPop.xcodeproj -scheme ClipboardPop -configuration "$CONFIG" \
  -derivedDataPath build/DerivedData -destination 'platform=macOS,arch=arm64' build -quiet
echo "✓ build/DerivedData/Build/Products/$CONFIG/ClipboardPop.app"
