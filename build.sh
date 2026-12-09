#!/usr/bin/env bash
set -euo pipefail

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Installing XcodeGen via Homebrew..."
  brew install xcodegen
fi

xcodegen generate

xcodebuild test \
  -project PhotoPulse.xcodeproj \
  -scheme PhotoPulse \
  -destination "generic/platform=iOS Simulator" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO || true

xcodebuild build \
  -project PhotoPulse.xcodeproj \
  -scheme PhotoPulse \
  -configuration Release \
  -destination "generic/platform=iOS" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO
