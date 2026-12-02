#!/bin/bash
# Reproducible build: generates the Xcode project from project.yml and builds the app.
# Usage: scripts/build.sh [Debug|Release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-Release}"
command -v xcodegen >/dev/null || { echo "xcodegen is required: brew install xcodegen"; exit 1; }
xcodegen generate
xcodebuild -project Hexomen.xcodeproj -scheme Hexomen -configuration "$CONFIG" -derivedDataPath build.noindex/dd build | tail -1
echo "App: $(pwd)/build.noindex/dd/Build/Products/$CONFIG/Hexomen.app"
