#!/bin/sh
# Builds "Black Hole.app" and "Black Hole Wallpaper.app" next to this folder. Needs only Xcode or its command line tools.
set -e
cd "$(dirname "$0")"
APP="../Black Hole.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources"
rm -f "$APP/MacOS/BlackHole"   # a running copy keeps its own file
swiftc -O -swift-version 5 main.swift Renderer.swift Physics.swift Settings.swift Panel.swift -o "$APP/MacOS/BlackHole"
cp Shaders.metal "$APP/Resources/"
cat > "$APP/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Black Hole</string>
<key>CFBundleIdentifier</key><string>local.blackhole</string>
<key>CFBundleExecutable</key><string>BlackHole</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force -s - "${APP%/Contents}" 2>/dev/null
# the wallpaper is the same program under another name
WALL="../Black Hole Wallpaper.app"
rm -rf "$WALL"; cp -R "${APP%/Contents}" "$WALL"
plutil -replace CFBundleIdentifier -string local.blackhole.wallpaper "$WALL/Contents/Info.plist"
plutil -replace CFBundleName -string "Black Hole Wallpaper" "$WALL/Contents/Info.plist"
plutil -insert LSUIElement -bool true "$WALL/Contents/Info.plist"
codesign --force -s - "$WALL" 2>/dev/null
echo "Built: $(cd .. && pwd)/Black Hole.app and Black Hole Wallpaper.app"
