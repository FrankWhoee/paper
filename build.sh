#!/bin/bash
# Builds Paper.app. Requires macOS 11+ and the Xcode Command Line Tools (xcode-select --install).
#   ./build.sh            build to build/Paper.app
#   ./build.sh --install  build and copy to /Applications
#   ./build.sh --universal  build for both Apple silicon and Intel Macs (for releases)
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Paper.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling…"
SOURCES=(shared/Sync.swift app/Publish.swift app/main.swift)
if [[ "${1:-}" == "--universal" ]]; then
  for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$arch-apple-macos11" \
      -framework Cocoa -framework WebKit -o "build/Paper-$arch" "${SOURCES[@]}"
  done
  lipo -create -output "$APP/Contents/MacOS/Paper" build/Paper-arm64 build/Paper-x86_64
  rm build/Paper-arm64 build/Paper-x86_64
else
  swiftc -O -swift-version 5 \
    -framework Cocoa -framework WebKit \
    -o "$APP/Contents/MacOS/Paper" "${SOURCES[@]}"
fi

cp app/Info.plist "$APP/Contents/Info.plist"
cp web/index.html "$APP/Contents/Resources/index.html"
[ -f app/AppIcon.icns ] && cp app/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc sign so macOS will run it locally.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf "/Applications/Paper.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Paper.app"
fi
