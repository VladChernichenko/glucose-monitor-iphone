#!/bin/sh
# Builds the App Store variant (no forecasts, no dose advice). Extra arguments go to xcodebuild,
# e.g. scripts/build-appstore.sh -destination 'generic/platform=iOS' archive
cd "$(dirname "$0")/.." && exec xcodebuild -project GlucoseMonitor.xcodeproj -scheme GlucoseMonitor \
  -xcconfig Config/AppStore.xcconfig "${@:-build}"
