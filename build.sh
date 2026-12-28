#!/bin/bash
# Builds Matchday, installs it in Applications and opens it.
set -euo pipefail
cd "$(dirname "$0")"

NAME="Matchday"
BUNDLE_ID="local.matchday.menubar"

if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 12 ]; then
  echo "Matchday needs macOS 12 or later."
  exit 1
fi

if ! xcode-select -p >/dev/null 2>&1; then
  echo "Apple's Command Line Tools are needed. Finish the install window that opens, then run this again."
  xcode-select --install || true
  exit 1
fi

APP="build/$NAME.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Building…"
compile() {
  xcrun --sdk macosx swiftc \
    -O -swift-version 5 -parse-as-library \
    -module-name "$NAME" \
    -target "$1-apple-macos12.0" \
    -o "build/$NAME-$1" \
    Sources/*.swift
}
# For both Apple silicon and Intel, so the app can be copied to another Mac.
compile arm64 & ARM=$!
compile x86_64 & INTEL=$!
wait "$ARM"
wait "$INTEL"
lipo -create "build/$NAME-arm64" "build/$NAME-x86_64" -output "$APP/Contents/MacOS/$NAME"
rm "build/$NAME-arm64" "build/$NAME-x86_64"

cp -X AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1.0</string>
  <key>CFBundleVersion</key><string>11</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

xattr -cr "$APP"
codesign --force --sign - "$APP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "build/$NAME-app.zip"

DEST="/Applications"
if [ ! -w "$DEST" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi

if pkill -x "$NAME"; then sleep 1; fi
rm -rf "${DEST:?}/$NAME.app"
cp -R "$APP" "$DEST/"
open "$DEST/$NAME.app"

echo "Done. Look for the sports court in your menu bar. Installed in $DEST."
