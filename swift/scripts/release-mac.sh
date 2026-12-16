#!/bin/sh
# Makes the files of a Mac release, in release/: TABHS-Installer-macOS.dmg, which people download, and TABHS-macOS.zip, the apps alone,
# which installers of earlier versions fetch (so both belong in every release, under these names). The version is in VERSION.
set -e
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"
OUT="$PWD/release"
WORK="$(mktemp -d /private/tmp/tabhs-release.XXXXXX)"
trap 'rm -rf "${WORK:?}"' EXIT
mkdir -p "$OUT" "$WORK/apps" "$WORK/image"

# Built away from this folder: the program keeps the path it was built at, which would tell everyone the user's name
SCRATCH="$WORK/build" ./build.sh
for APP in "Totally Accurate Black Hole Simulator.app" "TABHS Wallpaper.app"; do
    cp -R "$APP" "$WORK/apps/"
    strip -S -x "$WORK/apps/$APP/Contents/MacOS/BlackHole" 2>/dev/null
    codesign --force -s - "$WORK/apps/$APP" 2>/dev/null
done
if grep -rqa "/Users/$(id -un)" "$WORK/apps"; then echo "The apps hold this user's folder names" >&2; exit 1; fi
cp ../LICENSE "$WORK/apps/LICENSE.txt"
cp ../THIRD-PARTY.md "$WORK/apps/"
ditto -c -k --norsrc "$WORK/apps" "$OUT/TABHS-macOS.zip"

INSTALLER="$WORK/image/TABHS Installer.app/Contents"
mkdir -p "$INSTALLER/MacOS" "$INSTALLER/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 -file-prefix-map "$PWD=." -o "$INSTALLER/MacOS/Installer" Installer/Mac/*.swift
strip -S -x "$INSTALLER/MacOS/Installer" 2>/dev/null
cp "$OUT/TABHS-macOS.zip" "$INSTALLER/Resources/Apps.zip"
cp Icons/App.icns "$INSTALLER/Resources/Icon.icns"
cat > "$INSTALLER/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>TABHS Installer</string>
<key>CFBundleIdentifier</key><string>local.blackhole.installer</string>
<key>CFBundleExecutable</key><string>Installer</string>
<key>CFBundleIconFile</key><string>Icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDownloadsFolderUsageDescription</key><string>To move the installer to the Trash, as you chose.</string>
<key>NSDesktopFolderUsageDescription</key><string>To move the installer to the Trash, as you chose.</string>
<key>NSDocumentsFolderUsageDescription</key><string>To move the installer to the Trash, as you chose.</string>
<key>TABHSFeed</key><string>${FEED:-https://api.github.com/repos/Niranjan-Nair/Totally-Accurate-Black-Hole-Simulator/releases/latest}</string>
</dict></plist>
P
codesign --force -s - "${INSTALLER%/Contents}" 2>/dev/null
cp ../LICENSE "$WORK/image/LICENSE.txt"
hdiutil create -quiet -ov -volname "TABHS Installer" -srcfolder "$WORK/image" -fs HFS+ -format UDZO "$OUT/TABHS-Installer-macOS.dmg"
echo "Version $VERSION, in $OUT:"
ls -lh "$OUT" | tail -n +2
