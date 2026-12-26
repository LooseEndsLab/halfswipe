#!/bin/sh
# Builds Halfswipe.app inside ./build. Installs nothing, starts nothing.
set -e
cd "$(dirname "$0")"
APP=build/Halfswipe.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset
for n in 16 32 128 256 512; do
  sips -z $n $n assets/icon.png --out build/AppIcon.iconset/icon_${n}x${n}.png >/dev/null
  sips -z $((n * 2)) $((n * 2)) assets/icon.png --out "build/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
swiftc -O main.swift -o "$APP/Contents/MacOS/Halfswipe"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.looseendslab.halfswipe</string>
<key>CFBundleName</key><string>Halfswipe</string>
<key>CFBundleExecutable</key><string>Halfswipe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --options runtime --sign - "$APP"
echo "built $APP"
