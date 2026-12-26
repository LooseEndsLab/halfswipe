#!/bin/sh
# Builds Halfswipe.app inside ./build. Installs nothing, starts nothing.
set -e
cd "$(dirname "$0")"
APP=build/Halfswipe.app
mkdir -p "$APP/Contents/MacOS"
swiftc -O main.swift -o "$APP/Contents/MacOS/Halfswipe"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.jdka1.halfswipe</string>
<key>CFBundleName</key><string>Halfswipe</string>
<key>CFBundleExecutable</key><string>Halfswipe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "built $APP"
