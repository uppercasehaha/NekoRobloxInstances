#!/bin/bash
set -euo pipefail

# Builds the NekoRobloxInstances SwiftUI app and assembles a small, locally usable,
# ad-hoc signed .app bundle. Usage: scripts/build-app.sh [release|debug]

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIGURATION="${1:-release}"
APP_NAME="NekoRobloxInstances"
APP="$ROOT/dist/$APP_NAME.app"
ICON="$ROOT/Resources/AppIcon.icns"

if [ ! -f "$ICON" ]; then
    echo "==> Icon missing; generating Resources/AppIcon.icns"
    swift scripts/make-icon.swift
fi

echo "==> Building neko-roblox-instances-app ($CONFIGURATION)"
BUILD_FLAGS=()
if [ "$CONFIGURATION" = "release" ]; then
    # Optimize for a small binary while keeping full functionality.
    BUILD_FLAGS+=(-Xswiftc -Osize)
fi
swift build -c "$CONFIGURATION" "${BUILD_FLAGS[@]}" --product neko-roblox-instances-app
BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
BIN="$BIN_DIR/neko-roblox-instances-app"
if [ ! -x "$BIN" ]; then
    echo "error: built binary not found at $BIN" >&2
    exit 1
fi

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NekoRobloxInstances"
chmod 755 "$APP/Contents/MacOS/NekoRobloxInstances"
if [ "$CONFIGURATION" = "release" ]; then
    /usr/bin/strip -rSTx "$APP/Contents/MacOS/NekoRobloxInstances" 2>/dev/null || true
fi
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/Resources/github-template.png" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>NekoRobloxInstances</string>
    <key>CFBundleExecutable</key>
    <string>NekoRobloxInstances</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.uppercasehaha.NekoRobloxInstances</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>NekoRobloxInstances</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Uppercasehaha</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

# No sandbox entitlements: the app must run ditto, plutil, codesign, open, security, and ps,
# and must read/write ~/.neko-roblox-instances plus /Applications/Roblox.app.
echo "==> Ad-hoc signing $APP"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "==> Done: $APP ($(du -sh "$APP" | awk '{print $1}'))"
echo "    Launch with: open \"$APP\""
