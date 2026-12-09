#!/usr/bin/env bash
# Builds build/MockTheta.app (release, ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product MockTheta
APP=build/MockTheta.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/MockTheta" "$APP/Contents/MacOS/MockTheta"
cp App/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"
