#!/bin/bash
# Builds dist/Plugin Organizer.app, dist/fl-organize and zips for a GitHub release.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.2.0}"
APP_NAME="Plugin Organizer"
DIST="dist"
APP="$DIST/$APP_NAME.app"

# Universal (Apple silicon + Intel) needs Xcode; fall back to this Mac's architecture.
# Only the app and the CLI: the selftest target needs a debug (testable) build.
# The CLI has no Info.plist next to it, so its version is linked in (the file name has the version, to force a relink).
mkdir -p .build
CLI_PLIST="$PWD/.build/cli-info-$VERSION.plist"
cat > "$CLI_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>io.github.retromadee.fl-organize</string>
    <key>CFBundleName</key><string>fl-organize</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
</dict>
</plist>
PLIST
build() {
    swift build -c release --product FLPluginOrganizer "$@" \
        && swift build -c release --product fl-organize "$@" \
            -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$CLI_PLIST"
}
if build --arch arm64 --arch x86_64 >/dev/null 2>&1; then
    BIN=".build/apple/Products/Release"
else
    echo "Universal build unavailable (needs Xcode), building for $(uname -m) only"
    build
    BIN=".build/release"
fi

rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/FLPluginOrganizer" "$APP/Contents/MacOS/$APP_NAME"
cp "$BIN/fl-organize" "$DIST/fl-organize"

ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>io.github.retromadee.fl-plugin-organizer</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Plugin Organizer by Retromade</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Plugin Organizer reads and organizes FL Studio's plugin database in your Documents folder.</string>
</dict>
</plist>
PLIST

# Extended attributes would end up in the zip as ._ files and break the signature.
xattr -cr "$APP" "$DIST/fl-organize"

# Ad-hoc signature: runs locally; downloaders need right-click > Open the first time.
codesign --force --deep --sign - "$APP"
codesign --force --sign - "$DIST/fl-organize"

(cd "$DIST" && ditto -c -k --norsrc --noextattr --keepParent "$APP_NAME.app" "Plugin-Organizer-macOS.zip" \
    && zip -q "Plugin-Organizer-CLI.zip" fl-organize)
# Disk image: drag the app onto the Applications shortcut to install.
STAGE="$(mktemp -d)"
ditto --norsrc --noextattr "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DIST/Plugin-Organizer.dmg"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DIST/Plugin-Organizer.dmg"
rm -rf "$STAGE"

echo "Built:"
ls -1 "$DIST"
