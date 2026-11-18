#!/bin/bash
# Shared settings and helpers for the release scripts (make-dmg.sh,
# stage-release.sh, pack-for-lymedeploy.sh, verify-published.sh).
# Source it; it does nothing on its own.

# ---- The public location: ONE value. Keep deploy/deploy.yaml in step. ------
# Assumed to follow the other products (https://www.iadev.net/<product>/).
# See the plan's Open Questions / Assumptions.
PUBLIC_BASE_URL="https://www.iadev.net/mikedirstat/"
APEX_BASE_URL="https://iadev.net/mikedirstat/"

PRODUCT="MikeDirStat"
PACKAGE_ID="MikeDirStat.Downloads"
LYMEDEPLOY_PROJECT="mikedirstat-downloads"
DASHBOARD_URL="https://deploy.lymestack.com"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_PLIST="$REPO_ROOT/Sources/MikeDirStat/Info.plist"
DIST_DIR="$REPO_ROOT/dist"
UPLOAD_DIR="$DIST_DIR/upload"

# ---- Version: Info.plist is the only source ----------------------------------
plist_get() { /usr/libexec/PlistBuddy -c "Print :$1" "${2:-$SOURCE_PLIST}"; }
app_version() { plist_get CFBundleShortVersionString; }
app_build()   { plist_get CFBundleVersion; }
min_macos()   { plist_get LSMinimumSystemVersion; }

# Release filename. Versioned and never reused: the download host caches
# installer files for 30 days.
dmg_filename() { echo "$PRODUCT-$1-macos-universal.dmg"; }

# ---- Signing identity --------------------------------------------------------
# SIGN_ID if set, else the first Developer ID Application identity (same
# discovery as make-app.sh). Prints the identity name, or nothing.
find_sign_identity() {
    if [[ -n "${SIGN_ID:-}" ]]; then echo "$SIGN_ID"; return; fi
    security find-identity -v -p codesigning 2>/dev/null \
        | grep "Developer ID Application" | head -1 | sed 's/.*"\(.*\)"/\1/' || true
}

# ---- Notarization profile ----------------------------------------------------
# NOTARIZE_PROFILE if set, else probe mikedown-notary then lymescribe-notary
# (the profile belongs to the Apple account, not the app). Prints the name,
# or nothing.
find_notary_profile() {
    if [[ -n "${NOTARIZE_PROFILE:-}" ]]; then echo "$NOTARIZE_PROFILE"; return; fi
    local p
    for p in mikedown-notary lymescribe-notary; do
        if xcrun notarytool history --keychain-profile "$p" >/dev/null 2>&1; then
            echo "$p"; return
        fi
    done
}

# ---- Sparkle ------------------------------------------------------------------
# The EdDSA key lives only in the login keychain under this account (made by
# `generate_keys --account mikedirstat`); LymeScribe's key is the default
# account and is never used here.
SPARKLE_ACCOUNT="mikedirstat"
APPCAST_FILE="appcast.xml"
RELEASE_NOTES_DIR="$REPO_ROOT/release-notes"

# Sparkle's command line tools ship in the SwiftPM binary artifact.
sparkle_tool() { # <name>: prints the path, resolving the package first if needed
    local t="$REPO_ROOT/.build/artifacts/sparkle/Sparkle/bin/$1"
    if [[ ! -x "$t" ]]; then (cd "$REPO_ROOT" && swift package resolve >/dev/null); fi
    [[ -x "$t" ]] || die "Sparkle tool $1 not found at $t (swift package resolve failed?)."
    echo "$t"
}

# release-notes/<version>.md or .html; exactly one must exist for a release.
release_notes_for() { # <version>
    local found=() f
    for f in "$RELEASE_NOTES_DIR/$1.md" "$RELEASE_NOTES_DIR/$1.html"; do [[ -f "$f" ]] && found+=("$f"); done
    [[ ${#found[@]} -eq 1 ]] || return 1
    echo "${found[0]}"
}

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }
size_of()   { stat -f%z "$1"; }

hr()   { printf -- '-%.0s' {1..64}; echo; }
say()  { echo "  $*"; }
step() { echo ""; hr; echo "  $*"; hr; }
die()  { echo "ERROR: $*" >&2; exit 1; }
