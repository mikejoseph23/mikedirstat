#!/bin/bash
# Build, sign, notarize and package MikeDirStat as a universal DMG (local only).
# Adapted from mikedown's deploy/build-mac.sh and mac-resource-monitor's make-dmg.sh.
#
# Pipeline:
#   1. Gates: Developer ID identity (a release never falls back to ad hoc),
#      notarytool keychain profile (unless --skip-notarize), version from Info.plist.
#   2. Universal build (arm64 + x86_64) via make-app.sh in release mode: hardened
#      runtime, secure timestamp, entitlements. App lands in dist/MikeDirStat.app.
#   3. Checks on the app: version matches Info.plist, lipo has both slices,
#      codesign --verify --deep --strict, hardened runtime flag, a designated
#      requirement with no cdhash (so a Full Disk Access grant survives updates
#      signed with the same identity) and equal to the dev build's.
#   4. Rosetta smoke run: the x86_64 slice of `mds scan` on a small folder (P1-61).
#   5. Notarize and staple the APP, so the ticket travels with it when it is
#      copied out of the DMG.
#   6. DMG laid out like the MikeDown and VidVault installers (make-dmg-layout.sh:
#      background art from assets/dmg, app icon, arrow, /Applications link),
#      compressed, signed, notarized, stapled. Needs a logged-in GUI session.
#   7. Final verification of the shipped bytes: stapler validate (app and DMG),
#      spctl --assess on both, and the app inside the mounted DMG is re-checked.
#
# Output: dist/MikeDirStat-<version>-macos-universal.dmg
# The name is versioned and never reused (the download host caches installer
# files for 30 days), so an existing DMG for this version is refused; bump
# the version in Sources/MikeDirStat/Info.plist, or pass --force for a rebuild
# that will not be published.
#
# Usage: scripts/make-dmg.sh [options]
#   --skip-notarize       Sign only (local dry run). Writes
#                         dist/MikeDirStat-<v>-macos-universal-NOT-SHIPPABLE.dmg,
#                         which stage-release.sh refuses.
#   --skip-rosetta        Skip the x86_64 smoke run (for a machine without Rosetta).
#   --version X.Y.Z       Stamp CFBundleShortVersionString in Info.plist first.
#   --build N             Stamp CFBundleVersion in Info.plist first.
#   --force               Overwrite an existing DMG for this version.
#   -h, --help
# Environment:
#   SIGN_ID            Signing identity (default: first Developer ID Application).
#   NOTARIZE_PROFILE   notarytool keychain profile (default: probe
#                      mikedown-notary, then lymescribe-notary).
#
# One-time notary setup if no profile exists (this script never creates one):
#   xcrun notarytool store-credentials mikedown-notary \
#       --apple-id <id> --team-id <TEAMID> --password <app-specific-password>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=release-common.sh
source "$SCRIPT_DIR/release-common.sh"
cd "$REPO_ROOT"

SKIP_NOTARIZE=0; SKIP_ROSETTA=0; FORCE=0; SET_VERSION=""; SET_BUILD=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-notarize) SKIP_NOTARIZE=1; shift ;;
        --skip-rosetta)  SKIP_ROSETTA=1; shift ;;
        --version)       SET_VERSION="$2"; shift 2 ;;
        --build)         SET_BUILD="$2"; shift 2 ;;
        --force)         FORCE=1; shift ;;
        -h|--help)       awk 'NR == 1 && /^#!/ { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
        *) echo "Unknown arg: $1 (see --help)" >&2; exit 2 ;;
    esac
done

# ---- 0. Stamp version (single source: Info.plist) ----------------------------
if [[ -n "$SET_VERSION" ]]; then
    [[ "$SET_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--version must be x.y.z (got $SET_VERSION)."
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SET_VERSION" "$SOURCE_PLIST"
fi
if [[ -n "$SET_BUILD" ]]; then
    [[ "$SET_BUILD" =~ ^[0-9]+$ ]] || die "--build must be a number (got $SET_BUILD)."
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $SET_BUILD" "$SOURCE_PLIST"
fi
VERSION="$(app_version)"
BUILD="$(app_build)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Info.plist version '$VERSION' is not x.y.z."

# ---- 1. Gates ------------------------------------------------------------------
IDENTITY="$(find_sign_identity)"
[[ -n "$IDENTITY" ]] || die "no Developer ID Application identity in the keychain (set SIGN_ID). A release build never falls back to ad hoc."
export SIGN_ID="$IDENTITY"

PROFILE=""
if [[ "$SKIP_NOTARIZE" == 0 ]]; then
    PROFILE="$(find_notary_profile)"
    [[ -n "$PROFILE" ]] || die "no notarytool keychain profile found (set NOTARIZE_PROFILE, see --help for one-time setup), or pass --skip-notarize."
fi

DMG_NAME="$(dmg_filename "$VERSION")"
if [[ "$SKIP_NOTARIZE" == 1 ]]; then DMG_NAME="${DMG_NAME%.dmg}-NOT-SHIPPABLE.dmg"; fi
APP="$DIST_DIR/$PRODUCT.app"
DMG="$DIST_DIR/$DMG_NAME"
if [[ -e "$DMG" && "$FORCE" == 0 ]]; then
    die "$DMG already exists. Filenames are never reused: bump the version in Info.plist (or pass --force for a build you will not publish)."
fi

step "$PRODUCT $VERSION (build $BUILD): universal release build"
say "identity   $IDENTITY"
say "notarize   $([[ "$SKIP_NOTARIZE" == 1 ]] && echo "SKIPPED: output is NOT SHIPPABLE" || echo "profile '$PROFILE'")"
say "output     $DMG"

mkdir -p "$DIST_DIR"
rm -f "$DMG"

# ---- 2. Build -------------------------------------------------------------------
RELEASE_BUILD=1 APP_OUT="$APP" "$SCRIPT_DIR/make-app.sh"
swift build -c release --arch arm64 --arch x86_64 --product mds
MDS_BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/mds"

# ---- 3. Checks on the app -------------------------------------------------------
step "Checks: version, architectures, signature"
APP_BIN="$APP/Contents/MacOS/$PRODUCT"
[[ "$(plist_get CFBundleShortVersionString "$APP/Contents/Info.plist")" == "$VERSION" ]] || die "bundle version differs from Info.plist."
[[ "$(plist_get CFBundleVersion "$APP/Contents/Info.plist")" == "$BUILD" ]] || die "bundle build number differs from Info.plist."
[[ "$(plist_get CFBundleIdentifier "$APP/Contents/Info.plist")" == "com.interappdev.mikedirstat" ]] || die "release bundle ID is not com.interappdev.mikedirstat."
ARCHS="$(lipo -archs "$APP_BIN")"
[[ " $ARCHS " == *" arm64 "* && " $ARCHS " == *" x86_64 "* ]] || die "app binary is not universal (lipo says: $ARCHS)."
lipo -archs "$MDS_BIN" | grep -q x86_64 || die "mds is missing its x86_64 slice."
say "lipo        $ARCHS"
# Sparkle: embedded, universal, found through the bundle's own rpath, and every
# piece signed (inside out by make-app.sh) with this identity, hardened runtime
# and a timestamp. The XPC services are left out (the app is not sandboxed).
FW="$APP/Contents/Frameworks/Sparkle.framework"
[[ -d "$FW" ]] || die "Sparkle.framework is not embedded in Contents/Frameworks."
[[ ! -e "$FW/Versions/B/XPCServices" && ! -e "$FW/XPCServices" ]] || die "Sparkle's XPC services are embedded; a non-sandboxed app ships without them."
for B in "$FW/Versions/B/Sparkle" "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app/Contents/MacOS/Updater"; do
    A="$(lipo -archs "$B")"
    [[ " $A " == *" arm64 "* && " $A " == *" x86_64 "* ]] || die "${B#"$APP/"} is not universal (lipo says: $A)."
done
say "lipo        Sparkle, Autoupdate, Updater: arm64 x86_64"
RPATHS="$(otool -l "$APP_BIN" | awk '/cmd LC_RPATH/ {getline; getline; print $2}')"
grep -qx '@executable_path/../Frameworks' <<<"$RPATHS" || die "the app has no @executable_path/../Frameworks rpath."
if grep '^/' <<<"$RPATHS" | grep -vqx '/usr/lib/swift'; then die "the app has a build-machine rpath: $(grep '^/' <<<"$RPATHS" | tr '\n' ' ')"; fi
TEAM="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
for C in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do
    I="$(codesign -dvv "$C" 2>&1)"
    grep -q 'flags=.*runtime' <<<"$I" || die "${C#"$APP/"} is not signed with the hardened runtime."
    grep -q '^Timestamp=' <<<"$I" || die "${C#"$APP/"} has no secure timestamp."
    [[ "$(sed -n 's/^TeamIdentifier=//p' <<<"$I")" == "$TEAM" ]] || die "${C#"$APP/"} is not signed by team $TEAM."
done
say "Sparkle     embedded, rpath ok, Autoupdate / Updater.app / framework signed by $TEAM (runtime, timestamp)"

# The update feed and key baked into the app.
PL="$APP/Contents/Info.plist"
[[ "$(plist_get SUFeedURL "$PL")" == "${PUBLIC_BASE_URL%/}/$APPCAST_FILE" ]] || die "SUFeedURL is not ${PUBLIC_BASE_URL%/}/$APPCAST_FILE (PUBLIC_BASE_URL)."
if plist_get MDSUpdatesDisabled "$PL" >/dev/null 2>&1; then die "release app is marked MDSUpdatesDisabled."; fi
if plist_get NSAppTransportSecurity "$PL" >/dev/null 2>&1; then die "release app carries an NSAppTransportSecurity exception."; fi
APP_KEY="$(plist_get SUPublicEDKey "$PL")"
KC_KEY="$("$(sparkle_tool generate_keys)" --account "$SPARKLE_ACCOUNT" -p 2>/dev/null || true)"
if [[ -z "$KC_KEY" ]]; then
    say "NOTE        no Sparkle key for account $SPARKLE_ACCOUNT in this keychain; stage-release.sh will need it"
elif [[ "$KC_KEY" != "$APP_KEY" ]]; then
    die "SUPublicEDKey ($APP_KEY) is not the public half of the keychain key for account $SPARKLE_ACCOUNT ($KC_KEY)."
else
    say "feed        $(plist_get SUFeedURL "$PL"), SUPublicEDKey matches keychain account $SPARKLE_ACCOUNT"
fi

codesign --verify --deep --strict "$APP"
say "codesign    verify --deep --strict ok"
CS_INFO="$(codesign -dvv "$APP" 2>&1)"
grep -q 'flags=.*runtime' <<<"$CS_INFO" || die "hardened runtime flag missing from the app signature."
grep -q '^Timestamp=' <<<"$CS_INFO" || die "app signature has no secure timestamp."
grep -q "Authority=Developer ID Application" <<<"$CS_INFO" || die "app is not signed with a Developer ID Application certificate."
say "hardened    runtime on, secure timestamp present"

# Full Disk Access is keyed on bundle ID plus the designated requirement. With
# a Developer ID signature the requirement names the team, not a cdhash, so the
# grant survives an update signed with the same identity, and the dev build
# (make-app.sh with the same identity, same bundle ID) shares it.
DR="$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')"
[[ -n "$DR" ]] || die "could not read the designated requirement."
[[ "$DR" != *cdhash* ]] || die "designated requirement is pinned to a cdhash: Full Disk Access would not survive an update."
[[ "$DR" == *"identifier \"com.interappdev.mikedirstat\""* && "$DR" == *"anchor apple generic"* ]] || die "unexpected designated requirement: $DR"
say "requirement $DR"
DEV_APP="$REPO_ROOT/build/MikeDirStat.app"
if [[ -d "$DEV_APP" ]]; then
    DEV_DR="$(codesign -d -r- "$DEV_APP" 2>&1 | sed -n 's/^designated => //p')"
    if [[ "$DEV_DR" == "$DR" ]]; then
        say "FDA        dev build (build/MikeDirStat.app) has the identical requirement: one shared grant"
    else
        say "FDA        NOTE: dev build requirement differs (ad hoc or other identity); rebuild it with ./scripts/make-app.sh to share the grant"
    fi
else
    say "FDA        no dev build at build/MikeDirStat.app to compare (run ./scripts/make-app.sh)"
fi
say "FDA        the grant itself is a GUI step: see 'Release' in CLAUDE.md (hands-on check)"

# ---- 4. Rosetta smoke run ---------------------------------------------------------
if [[ "$SKIP_ROSETTA" == 1 ]]; then
    step "Rosetta smoke run SKIPPED (--skip-rosetta)"
else
    step "Rosetta smoke run: x86_64 slice of mds scan"
    arch -x86_64 /usr/bin/true 2>/dev/null || die "Rosetta is not installed (softwareupdate --install-rosetta, needs the admin account), or pass --skip-rosetta."
    SMOKE="$(mktemp -d)"
    trap 'rm -rf "$SMOKE"' EXIT
    mkdir -p "$SMOKE/root/sub"
    echo hello > "$SMOKE/root/a.txt"
    head -c 20000 /dev/zero > "$SMOKE/root/sub/b.bin"
    SMOKE_OUT="$(arch -x86_64 "$MDS_BIN" scan run "$SMOKE/root" --verify 2>&1)" || { echo "$SMOKE_OUT" >&2; die "x86_64 mds scan failed."; }
    grep -q 'ended: completed  complete: true' <<<"$SMOKE_OUT" || { echo "$SMOKE_OUT" >&2; die "x86_64 scan did not complete."; }
    grep -q '^items: 3 ' <<<"$SMOKE_OUT" || { echo "$SMOKE_OUT" >&2; die "x86_64 scan counted the wrong number of items."; }
    say "x86_64 scan of a 3-item folder completed under Rosetta"
fi

# ---- 5. Notarize and staple the app ---------------------------------------------
notarize() { # <file>
    xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait
}
if [[ "$SKIP_NOTARIZE" == 0 ]]; then
    step "Notarize and staple the app"
    ZIP="$DIST_DIR/.notarize-$PRODUCT.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    NOTARY_OUT="$(notarize "$ZIP" 2>&1)" || { echo "$NOTARY_OUT" >&2; die "app notarization failed."; }
    echo "$NOTARY_OUT" | tail -5
    grep -q 'status: Accepted' <<<"$NOTARY_OUT" || die "app notarization was not Accepted (see output above)."
    rm -f "$ZIP"
    xcrun stapler staple "$APP"
fi

# ---- 6. DMG ----------------------------------------------------------------------
step "DMG"
rm -f "$DMG"
"$SCRIPT_DIR/make-dmg-layout.sh" --app "$APP" --output "$DMG" --volname "$PRODUCT" \
    --background "$REPO_ROOT/assets/dmg/background.png" \
    || die "DMG layout failed (Finder must be scriptable from a logged-in session)."
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
codesign --verify --strict "$DMG"
say "built and signed $DMG_NAME"
if [[ "$SKIP_NOTARIZE" == 0 ]]; then
    NOTARY_OUT="$(notarize "$DMG" 2>&1)" || { echo "$NOTARY_OUT" >&2; die "DMG notarization failed."; }
    echo "$NOTARY_OUT" | tail -5
    grep -q 'status: Accepted' <<<"$NOTARY_OUT" || die "DMG notarization was not Accepted (see output above)."
    xcrun stapler staple "$DMG"
fi

# ---- 7. Verify the shipped bytes ---------------------------------------------------
step "Verify"
if [[ "$SKIP_NOTARIZE" == 0 ]]; then
    xcrun stapler validate "$APP"
    xcrun stapler validate "$DMG"
    spctl --assess --type execute --verbose=2 "$APP"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi
MNT="$(mktemp -d)"
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -mountpoint "$MNT" >/dev/null
verify_mounted() {
    codesign --verify --deep --strict "$MNT/$PRODUCT.app"
    [[ -L "$MNT/Applications" ]] || die "DMG has no /Applications link."
    [[ -f "$MNT/.background/background.tiff" && -f "$MNT/.DS_Store" ]] || die "DMG lost its Finder layout."
    [[ "$(lipo -archs "$MNT/$PRODUCT.app/Contents/MacOS/$PRODUCT")" == *x86_64* ]] || die "app inside the DMG lost its x86_64 slice."
    if [[ "$SKIP_NOTARIZE" == 0 ]]; then
        xcrun stapler validate "$MNT/$PRODUCT.app"
        spctl --assess --type execute --verbose=2 "$MNT/$PRODUCT.app"
    fi
}
if ! verify_mounted; then hdiutil detach "$MNT" -force -quiet; rmdir "$MNT" 2>/dev/null || true; die "the app inside the DMG failed verification."; fi
hdiutil detach "$MNT" -quiet
rmdir "$MNT" 2>/dev/null || true
say "app inside the mounted DMG verified"

step "Done"
say "$DMG ($(du -h "$DMG" | cut -f1))"
say "sha256 $(sha256_of "$DMG")"
if [[ "$SKIP_NOTARIZE" == 1 ]]; then
    say "NOT NOTARIZED, NOT SHIPPABLE. stage-release.sh will refuse this file."
else
    say "Next: ./scripts/stage-release.sh"
fi
