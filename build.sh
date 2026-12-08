#!/bin/zsh
# Builds BoatBar.app and installs it to /Applications (or ~/Applications if that isn't writable).
set -e
cd "$(dirname "$0")"
APP=build/BoatBar.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
swiftc -O -parse-as-library -target arm64-apple-macos13.0 Sources/*.swift -o "$APP/Contents/MacOS/BoatBar-arm64"
swiftc -O -parse-as-library -target x86_64-apple-macos13.0 Sources/*.swift -o "$APP/Contents/MacOS/BoatBar-x86_64"
lipo -create "$APP"/Contents/MacOS/BoatBar-* -output "$APP/Contents/MacOS/BoatBar"
rm "$APP"/Contents/MacOS/BoatBar-*
codesign --force --sign - "$APP"
DEST=/Applications; [ -w "$DEST" ] || { DEST=~/Applications; mkdir -p "$DEST"; }
pkill -x BoatBar 2>/dev/null || true
rm -rf "$DEST/BoatBar.app" && cp -R "$APP" "$DEST/"
echo "Installed $DEST/BoatBar.app"
[ "$1" = "--no-open" ] || open "$DEST/BoatBar.app"
