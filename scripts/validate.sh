#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

swift test --package-path RelayCore

xcodebuild -quiet \
  -workspace Relay.xcworkspace \
  -scheme RelayIOS \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build

xcodebuild -quiet \
  -workspace Relay.xcworkspace \
  -scheme RelayMac \
  -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  build
