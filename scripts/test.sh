#!/bin/bash
# Runs the core unit/model tests and the event-level acceptance suite against a Debug build.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
xcodebuild -project Hexomen.xcodeproj -scheme HexomenCore -derivedDataPath build.noindex/dd test | grep -E "Executed .* tests|TEST (SUCCEEDED|FAILED)" | tail -2
xcodebuild -project Hexomen.xcodeproj -scheme Hexomen -configuration Debug -derivedDataPath build.noindex/dd build | tail -1
scripts/acceptance.sh
# UI test suite (XCTest bundle Tests/HexomenUITests): drives the built app through the Accessibility API
# and real key events. Run with xctest from the terminal so it inherits the terminal's Accessibility
# permission (under `xcodebuild test` the runner lacks that permission and the tests skip).
xcodebuild -project Hexomen.xcodeproj -scheme Hexomen -derivedDataPath build.noindex/dd build-for-testing | tail -1
xcrun xctest build.noindex/dd/Build/Products/Debug/HexomenUITests.xctest 2>&1 | grep -E "Executed .* tests" | tail -1
# Standalone variant of the same checks.
swift scripts/ax-uitest.swift build.noindex/dd/Build/Products/Debug/Hexomen.app
scripts/unregister-build-apps.sh
