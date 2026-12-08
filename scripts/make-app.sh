#!/bin/bash
# Build a standalone PomodoroBar.app bundle from the SwiftPM release build.
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/PomodoroBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

MODULE_CACHE="${CLANG_MODULE_CACHE_PATH:-/tmp/pomodoro-module-cache}"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE"
export SWIFTPM_MODULECACHE_OVERRIDE="$MODULE_CACHE"

if ! swift build -c release 2>/dev/null; then
    swift build -c release --disable-sandbox
fi
cp .build/release/PomodoroBar "$APP/Contents/MacOS/PomodoroBar"

if [ -d desk-samples ]; then
    cp -R desk-samples "$APP/Contents/Resources/desk-samples"
fi

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.marek.pomodorobar</string>
    <key>CFBundleName</key><string>PomodoroBar</string>
    <key>CFBundleExecutable</key><string>PomodoroBar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSCameraUsageDescription</key><string>PomodoroBar takes a brief snapshot to detect whether your desk is in the sitting or standing position.</string>
    <key>NSCalendarsFullAccessUsageDescription</key><string>PomodoroBar reads your calendar meetings so it can silence nudges during calls and pace focus sessions around your schedule.</string>
    <key>NSCalendarsUsageDescription</key><string>PomodoroBar reads your calendar meetings so it can silence nudges during calls and pace focus sessions around your schedule.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>CFBundleURLName</key><string>dev.marek.pomodorobar</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>pomodorobar</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "Built $APP — run with: open $APP"
