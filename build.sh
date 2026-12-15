#!/bin/bash
# Check the naming rules, compile Shipyard and assemble a signed .app bundle (no Xcode required).
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Shipyard.app"
BIN="$APP/Contents/MacOS/Shipyard"
IDENTITY="District Dev"
KEYCHAIN="$HOME/Library/Keychains/district-signing.keychain-db"
KEYCHAIN_PASSWORD="district"

mkdir -p build
echo "→ checking naming rules…"
swiftc src/Rules.swift verify/main.swift -o build/rules-check
./build/rules-check
echo "→ checking the file list and undo on a scratch folder…"
swiftc src/Rules.swift src/Extract.swift src/Same.swift src/Yard.swift src/Notch.swift verify/yard/main.swift -framework AppKit -framework PDFKit -framework Vision -o build/yard-check
./build/yard-check

echo "→ compiling…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 \
  src/Rules.swift src/Extract.swift src/Same.swift src/Yard.swift src/Notch.swift src/Watcher.swift src/GlassPanel.swift src/main.swift \
  -framework AppKit -framework PDFKit -framework Vision -framework ServiceManagement \
  -o "$BIN"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Shipyard</string>
  <key>CFBundleDisplayName</key><string>Shipyard</string>
  <key>CFBundleIdentifier</key><string>com.mitchell.shipyard</string>
  <key>CFBundleExecutable</key><string>Shipyard</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Shipyard asks Finder to empty the Trash when you choose Empty Trash.</string>
</dict>
</plist>
PLIST

# Sign with the self-signed certificate District set up, so the Downloads and Documents
# permissions survive rebuilds.
if security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" "$APP"
  echo "✓ signed with \"$IDENTITY\""
else
  codesign --force --sign - "$APP"
  echo "! ad-hoc signed: run District's ./setup-signing.sh once, or macOS asks for folder access again after every build"
fi

echo "✓ built: $APP"
