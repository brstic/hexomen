#!/bin/bash
# Keeps only the installed /Applications/Hexomen.app registered with LaunchServices:
# build products launched by tests would otherwise show up as extra "Hexomen" apps.
cd "$(dirname "$0")/.."
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for app in build.noindex/dd/Build/Products/*/Hexomen.app; do [ -d "$app" ] && "$LSR" -u "$app" 2>/dev/null; done
exit 0
