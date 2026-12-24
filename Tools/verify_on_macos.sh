#!/bin/bash
# Run on macOS with Xcode + an installed iOS Simulator runtime.
# This is a handoff verification entry point; it has NOT been executed in the
# Windows workspace that generated the project.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "== Toolchain =="
xcodebuild -version
swift --version
xcodebuild -showsdks | grep -E "iOS|iphonesimulator" || true

echo "== Build for simulator =="
xcodebuild \
  -project HandVFX.xcodeproj \
  -scheme HandVFX \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build

echo "== Unit tests =="
# Override the simulator name if it is not installed locally, e.g.
# SIMULATOR_NAME="iPhone 17 Pro" ./Tools/verify_on_macos.sh
SIMULATOR_NAME="${SIMULATOR_NAME:-iPhone 17 Pro}"
xcodebuild \
  -project HandVFX.xcodeproj \
  -scheme HandVFX \
  -destination "platform=iOS Simulator,name=${SIMULATOR_NAME}" \
  test

echo "Simulator build/tests finished. Real-device camera, Vision, recording,"
echo "4K60/thermal/leak checks still require a physical iPhone and Instruments."
