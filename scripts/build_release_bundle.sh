#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/SoundMaster.xcodeproj"
SCHEME="SoundMaster"
CONFIGURATION="Release"
DERIVED_DATA_PATH="$ROOT_DIR/.build/DerivedData"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="SoundMaster.app"
INFO_PLIST="$ROOT_DIR/App/Info.plist"
ENTITLEMENTS_PLIST="$ROOT_DIR/App/SoundMaster.entitlements"

for cmd in xcodebuild /usr/libexec/PlistBuddy codesign ditto shasum; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Missing required tool: $cmd"
    exit 1
  fi
done

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO_PLIST")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO_PLIST")"
ARTIFACT_PREFIX="SoundMaster-v${VERSION}-build${BUILD_NUMBER}-macOS"

APP_BUILD_PATH="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION/$APP_NAME"
ZIP_PATH="$DIST_DIR/$ARTIFACT_PREFIX.zip"
CHECKSUM_PATH="$DIST_DIR/$ARTIFACT_PREFIX.sha256"

rm -rf "$DERIVED_DATA_PATH"
mkdir -p "$DIST_DIR"

echo "Building $SCHEME ($CONFIGURATION)..."
xcodebuild \
  -project "$PROJECT_PATH" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  clean build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY=""

if [[ ! -d "$APP_BUILD_PATH" ]]; then
  echo "ERROR: Expected app not found at $APP_BUILD_PATH"
  exit 1
fi

echo "Applying ad-hoc signature..."
codesign \
  --force \
  --deep \
  --sign - \
  --entitlements "$ENTITLEMENTS_PLIST" \
  "$APP_BUILD_PATH"

codesign --verify --deep --strict "$APP_BUILD_PATH"

echo "Creating distributable zip..."
rm -f "$ZIP_PATH" "$CHECKSUM_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUILD_PATH" "$ZIP_PATH"

shasum -a 256 "$ZIP_PATH" > "$CHECKSUM_PATH"

echo "Release bundle ready:"
echo "  - $ZIP_PATH"
echo "  - $CHECKSUM_PATH"
