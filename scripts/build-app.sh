#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-release}"
OUTPUT_DIR="${ANTQUOTA_APP_OUTPUT_DIR:-$ROOT_DIR/dist}"
APP_NAME="AntQuota"
APP_DIR="$OUTPUT_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
INFO_PLIST="$CONTENTS_DIR/Info.plist"
APP_ICON="$ROOT_DIR/Assets/AppIcon.icns"
BUNDLE_ID="${ANTQUOTA_BUNDLE_ID:-com.antquota.AntQuota}"
VERSION="${ANTQUOTA_VERSION:-0.1.0}"
BUILD_NUMBER="${ANTQUOTA_BUILD_NUMBER:-1}"

cd "$ROOT_DIR"

swift build -c "$CONFIGURATION" --product AntQuota
swift build -c "$CONFIGURATION" --product antquota-claude-statusline

BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
APP_EXECUTABLE="$BIN_DIR/AntQuota"
STATUSLINE_HELPER="$BIN_DIR/antquota-claude-statusline"

if [[ ! -x "$APP_EXECUTABLE" ]]; then
    echo "Missing executable: $APP_EXECUTABLE" >&2
    exit 1
fi

if [[ ! -x "$STATUSLINE_HELPER" ]]; then
    echo "Missing helper: $STATUSLINE_HELPER" >&2
    exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$APP_EXECUTABLE" "$MACOS_DIR/AntQuota"
cp "$STATUSLINE_HELPER" "$MACOS_DIR/antquota-claude-statusline"
cp "$APP_ICON" "$RESOURCES_DIR/AppIcon.icns"
chmod 755 "$MACOS_DIR/AntQuota" "$MACOS_DIR/antquota-claude-statusline"

plutil -create xml1 "$INFO_PLIST"
plutil -insert CFBundleDevelopmentRegion -string en "$INFO_PLIST"
plutil -insert CFBundleDisplayName -string "$APP_NAME" "$INFO_PLIST"
plutil -insert CFBundleExecutable -string "$APP_NAME" "$INFO_PLIST"
plutil -insert CFBundleIdentifier -string "$BUNDLE_ID" "$INFO_PLIST"
plutil -insert CFBundleInfoDictionaryVersion -string "6.0" "$INFO_PLIST"
plutil -insert CFBundleIconFile -string "AppIcon" "$INFO_PLIST"
plutil -insert CFBundleName -string "$APP_NAME" "$INFO_PLIST"
plutil -insert CFBundlePackageType -string APPL "$INFO_PLIST"
plutil -insert CFBundleShortVersionString -string "$VERSION" "$INFO_PLIST"
plutil -insert CFBundleVersion -string "$BUILD_NUMBER" "$INFO_PLIST"
plutil -insert LSMinimumSystemVersion -string "14.0" "$INFO_PLIST"
plutil -insert LSUIElement -bool YES "$INFO_PLIST"
plutil -insert NSHumanReadableCopyright -string "Copyright © 2026 AntQuota" "$INFO_PLIST"

if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - --deep "$APP_DIR" >/dev/null
fi

echo "Built $APP_DIR"
