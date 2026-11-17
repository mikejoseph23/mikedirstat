#!/bin/bash
# Build and assemble build/MikeDirStat.app, signed with a stable identity.
#
# Identity: $SIGN_ID if set, else the first "Developer ID Application" identity
# in the keychain. A stable signature keeps the Full Disk Access grant across
# rebuilds (macOS drops the grant when the code signature changes), and using
# the Developer ID lets dev and release builds share one grant.
#
# With no identity found: ad hoc signing, a printed warning, and the bundle ID
# switches to com.interappdev.mikedirstat.dev so an unstable signature never
# disturbs the release build's grant or preferences.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
APP="$ROOT/build/MikeDirStat.app"
SRC="$ROOT/Sources/MikeDirStat"
RELEASE_BUNDLE_ID="com.interappdev.mikedirstat"
CONFIG="${CONFIG:-release}"

IDENTITY="${SIGN_ID:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep "Developer ID Application" | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
fi

BUNDLE_ID="$RELEASE_BUNDLE_ID"
if [[ -z "$IDENTITY" ]]; then
    echo "WARNING: no signing identity found (set SIGN_ID or install a Developer ID Application cert)." >&2
    echo "WARNING: falling back to ad hoc signing; Full Disk Access will not persist across rebuilds." >&2
    BUNDLE_ID="$RELEASE_BUNDLE_ID.dev"
    SIGN_WITH="-"
    IDENTITY_LABEL="ad hoc"
else
    SIGN_WITH="$IDENTITY"
    IDENTITY_LABEL="$IDENTITY"
fi

echo "Building ($CONFIG)..."
swift build -c "$CONFIG" --product MikeDirStat
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MikeDirStat" "$APP/Contents/MacOS/MikeDirStat"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"

codesign --force --options runtime --timestamp=none \
    --entitlements "$SRC/MikeDirStat.entitlements" \
    --sign "$SIGN_WITH" "$APP"
codesign --verify --strict "$APP"

echo "Built:     $APP"
echo "Identity:  $IDENTITY_LABEL"
echo "Bundle ID: $BUNDLE_ID"
