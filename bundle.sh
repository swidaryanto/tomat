#!/bin/zsh
# Builds Tomat and wraps it into a signed (ad-hoc) .app so notifications work.
set -euo pipefail
cd "$(dirname "$0")"

# Prefer Xcode's toolchain: it ships the SwiftUI macro plugins (@State, @Entry, ...).
# Without Xcode, fall back to the Command Line Tools with the 26.x SDK, whose SwiftUI
# doesn't need those plugins (the newer CLT SDK does, and fails).
if [[ -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
else
    CLT_SDK=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1 || true)
    if [[ -n "$CLT_SDK" ]]; then export SDKROOT="$CLT_SDK"; fi
fi

# DEV_TOOLS keeps the render flags (--snapshot, ...) in local builds; App Store builds leave it out.
swift build -c release -Xswiftc -DDEV_TOOLS

APP="build/Tomat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Tomat "$APP/Contents/MacOS/Tomat"
cp design/icon/Tomat.icns "$APP/Contents/Resources/Tomat.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>id.septian.tomat</string>
    <key>CFBundleName</key><string>Tomat</string>
    <key>CFBundleDisplayName</key><string>Tomat</string>
    <key>CFBundleIconFile</key><string>Tomat</string>
    <key>CFBundleExecutable</key><string>Tomat</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAudioCaptureUsageDescription</key><string>Tomat listens to its focus music so the notch pulse can follow the song.</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>ITSAppUsesNonExemptEncryption</key><false/>
    <key>NSHumanReadableCopyright</key><string>© 2026 M. Septian Widaryanto</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"
