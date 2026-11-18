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
APP="${APP_OUT:-$ROOT/build/MikeDirStat.app}"
SRC="$ROOT/Sources/MikeDirStat"
RELEASE_BUNDLE_ID="com.interappdev.mikedirstat"
CONFIG="${CONFIG:-release}"
RELEASE_BUILD="${RELEASE_BUILD:-0}"
UNIVERSAL="${UNIVERSAL:-$RELEASE_BUILD}"
ARCH_FLAGS=()
if [[ "$UNIVERSAL" == "1" ]]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi
TIMESTAMP_FLAG="--timestamp=none"
if [[ "$RELEASE_BUILD" == "1" ]]; then TIMESTAMP_FLAG="--timestamp"; fi

IDENTITY="${SIGN_ID:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep "Developer ID Application" | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
fi

BUNDLE_ID="$RELEASE_BUNDLE_ID"
if [[ -z "$IDENTITY" && "$RELEASE_BUILD" == "1" ]]; then
    echo "ERROR: release build needs a Developer ID Application identity (set SIGN_ID or install the cert); ad hoc is not allowed." >&2
    exit 1
fi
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
swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --product MikeDirStat
BIN_DIR="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

SPARKLE_SRC="$BIN_DIR/Sparkle.framework"
[[ -d "$SPARKLE_SRC" ]] || { echo "ERROR: $SPARKLE_SRC not found (swift package resolve?)." >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$(dirname "$APP")"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/MikeDirStat" "$APP/Contents/MacOS/MikeDirStat"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
# A dev build never checks for updates, so it never offers to replace itself
# with a release (UpdatePolicy in DirStatRelease reads this key).
if [[ "$RELEASE_BUILD" != "1" ]]; then
    /usr/libexec/PlistBuddy -c "Add :MDSUpdatesDisabled bool true" "$APP/Contents/Info.plist"
fi

# ---- Sparkle.framework ------------------------------------------------------
# ditto keeps the framework's symlinks. The app is not sandboxed, so Sparkle's
# XPC services (Installer.xpc, Downloader.xpc) are not needed: Sparkle's
# sandboxing guide says they exist only for sandboxed apps, and without them it
# runs Autoupdate and Updater.app directly. They are removed, not signed.
FW="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE_SRC" "$FW"
rm -rf "$FW/XPCServices" "$FW/Versions/B/XPCServices"

# The executable finds the framework through @executable_path/../Frameworks
# (Package.swift linker settings). Drop the build-machine rpaths SwiftPM adds
# (absolute paths into .build and the toolchain): a shipped app must never
# load code from a path outside its bundle.
while IFS= read -r rp; do
    install_name_tool -delete_rpath "$rp" "$APP/Contents/MacOS/MikeDirStat"
done < <(otool -l "$APP/Contents/MacOS/MikeDirStat" | awk '/cmd LC_RPATH/ {getline; getline; print $2}' \
    | { grep '^/' || true; } | { grep -v '^/usr/lib/swift$' || true; } | sort -u)
RPATHS="$(otool -l "$APP/Contents/MacOS/MikeDirStat")"
grep -q '@executable_path/../Frameworks' <<<"$RPATHS" \
    || { echo "ERROR: the executable has no @executable_path/../Frameworks rpath." >&2; exit 1; }

# Sign from the inside out (Sparkle's order for apps not built with Xcode),
# hardened runtime, never --deep: Autoupdate, Updater.app, the framework, the app.
sign() { codesign --force --options runtime "$TIMESTAMP_FLAG" --sign "$SIGN_WITH" "$@"; }
sign "$FW/Versions/B/Autoupdate"
sign "$FW/Versions/B/Updater.app"
sign "$FW"
sign --entitlements "$SRC/MikeDirStat.entitlements" "$APP"
codesign --verify --deep --strict "$APP"

echo "Built:     $APP"
echo "Identity:  $IDENTITY_LABEL"
echo "Bundle ID: $BUNDLE_ID"
echo "Updates:   $([[ "$RELEASE_BUILD" == "1" ]] && echo "on (release build)" || echo "off (dev build, MDSUpdatesDisabled)")"
