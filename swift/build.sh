#!/bin/sh
# Builds "Totally Accurate Black Hole Simulator.app" and "TABHS Wallpaper.app" in this folder, from the Swift package (swift build), with the shaders, the
# star catalogue and the Milky Way in each app's Resources. Needs only Xcode or its command line tools. `swift test` runs the physics tests.
set -e
cd "$(dirname "$0")"
SCRATCH="${SCRATCH:-.build}"   # (scripts/release-mac.sh builds elsewhere)
swift build -c release --product BlackHole --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
APP="Totally Accurate Black Hole Simulator.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources"
rm -f "$APP/MacOS/BlackHole"   # a running copy keeps its own file
cp "$BIN/BlackHole" "$APP/MacOS/"
rm -rf "$APP/Resources/Shaders" "$APP/Resources/Shaders.metal" "$APP/Resources/Gas3D" "$APP/Resources/GasGR"
cp -R Sources/BlackHole/Resources/Shaders Sources/BlackHole/Resources/Gas3D Sources/BlackHole/Resources/GasGR "$APP/Resources/"
cp Sources/BlackHole/Resources/stars.bin Sources/BlackHole/Resources/milkyway.jpg "$APP/Resources/"
cp Icons/App.icns "$APP/Resources/Icon.icns"   # drawn by scripts/icons.swift
cat > "$APP/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Totally Accurate Black Hole Simulator</string>
<key>CFBundleDisplayName</key><string>Totally Accurate Black Hole Simulator</string>
<key>CFBundleIdentifier</key><string>local.blackhole</string>
<key>CFBundleExecutable</key><string>BlackHole</string>
<key>CFBundleIconFile</key><string>Icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$(cat VERSION)</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Black Hole</string><key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Owner</string>
<key>LSItemContentTypes</key><array><string>local.blackhole.file</string></array>
</dict></array>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>local.blackhole.file</string><key>UTTypeDescription</key><string>Black Hole</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>blackhole</string></array></dict>
</dict></array>
</dict></plist>
P
codesign --force -s - "${APP%/Contents}" 2>/dev/null
# the wallpaper is the same program under another name
WALL="TABHS Wallpaper.app"
rm -rf "$WALL"; cp -R "${APP%/Contents}" "$WALL"
cp Icons/Wallpaper.icns "$WALL/Contents/Resources/Icon.icns"
plutil -replace CFBundleIdentifier -string local.blackhole.wallpaper "$WALL/Contents/Info.plist"
plutil -replace CFBundleName -string "TABHS Wallpaper" "$WALL/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "TABHS Wallpaper" "$WALL/Contents/Info.plist"
plutil -remove CFBundleDocumentTypes "$WALL/Contents/Info.plist"; plutil -remove UTExportedTypeDeclarations "$WALL/Contents/Info.plist"   # (files open in the app)
plutil -insert LSUIElement -bool true "$WALL/Contents/Info.plist"
codesign --force -s - "$WALL" 2>/dev/null
echo "Built: $(pwd)/Totally Accurate Black Hole Simulator.app and TABHS Wallpaper.app"
