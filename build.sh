#!/bin/bash
# Builds Mieze.app into ./build and installs a copy in ~/Applications.
# Needs only Apple's free command line tools (xcode-select --install); no Xcode project.
#
#   ./build.sh               build for this Mac and install it
#   ./build.sh --universal   build for Apple silicon and Intel
#   ./build.sh --no-install  build only (used for releases)
set -euo pipefail
cd "$(dirname "$0")"

UNIVERSAL=0
INSTALL=1
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --no-install) INSTALL=0 ;;
    *) echo "unknown option: $arg" >&2; exit 1 ;;
  esac
done

APP="build/Mieze.app"
BIN="$APP/Contents/MacOS/Mieze"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

compile() {   # compile <arch> <output>
  swiftc -O -swift-version 5 -parse-as-library -target "$1-apple-macos13.0" -o "$2" Sources/*.swift
}

if [ "$UNIVERSAL" = 1 ]; then
  compile arm64 build/obj/Mieze-arm64
  compile x86_64 build/obj/Mieze-x86_64
  lipo -create -output "$BIN" build/obj/Mieze-arm64 build/obj/Mieze-x86_64
else
  compile "$(uname -m)" "$BIN"
fi

cp Info.plist "$APP/Contents/Info.plist"

# The app icon is drawn by the cat's own renderer.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
if "$BIN" --render-icon "$ICONSET" && iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
  rm -rf "$ICONSET"
else
  echo "warning: could not make the app icon (the app still works)" >&2
fi

codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "warning: ad-hoc signing failed" >&2
echo "Built $APP"

if [ "$INSTALL" = 1 ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Mieze.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed ~/Applications/Mieze.app (open it from there, or run: open ~/Applications/Mieze.app)"
fi
