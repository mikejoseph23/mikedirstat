#!/bin/bash
# Bring Sources/DirStatUI/Resources/Localizable.xcstrings in line with the code.
#
# SwiftPM compiles a String Catalog but never extracts keys from Swift source
# (Xcode does that on every build). This does the same job by hand: a debug
# build (only its files are read; a release build's may be older) makes the
# compiler write one .stringsdata file per source file (every
# `String(localized:)` and SwiftUI literal, with its comment), and
# `xcstringstool sync` merges them into the catalog. New keys are added, keys
# the code no longer uses are marked stale (removed when untranslated), and
# translations and plural forms are kept.
#
#   ./scripts/sync-strings.sh           update the catalog
#   ./scripts/sync-strings.sh --check   change nothing; exit 1 if it is out of date
#
# Only DirStatUI and the app target are read: the mds CLI stays English.
# InfoPlist.xcstrings is maintained by hand (its keys are Info.plist keys).
# Needs Xcode (xcstringstool). Run it after adding or changing a string, then
# give a new plural key its English "one" form in the catalog.
set -euo pipefail

cd "$(dirname "$0")/.."
CATALOG="Sources/DirStatUI/Resources/Localizable.xcstrings"
CHECK=0
[[ "${1:-}" == "--check" ]] && CHECK=1

swift build >/dev/null

ARGS=()
while IFS= read -r f; do
    # Skip leftovers of source files that no longer exist.
    name="$(basename "$f" .stringsdata).swift"
    if [[ -n "$(find Sources/DirStatUI Sources/MikeDirStat -name "$name" -print -quit)" ]]; then
        ARGS+=(--stringsdata "$f")
    fi
done < <(find .build -type f -name '*.stringsdata' \( -path '*/Debug/DirStatUI-*' -o -path '*/Debug/MikeDirStat-*' \) | sort)
[[ ${#ARGS[@]} -gt 0 ]] || { echo "ERROR: the build wrote no .stringsdata files (this needs a toolchain that emits them)." >&2; exit 1; }

if [[ "$CHECK" == "1" ]]; then
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    cp "$CATALOG" "$TMP/Localizable.xcstrings"
    xcrun xcstringstool sync "$TMP/Localizable.xcstrings" "${ARGS[@]}"
    if ! diff -q "$CATALOG" "$TMP/Localizable.xcstrings" >/dev/null; then
        echo "The String Catalog is out of date with the code. Run ./scripts/sync-strings.sh" >&2
        diff "$CATALOG" "$TMP/Localizable.xcstrings" | head -40 >&2 || true
        exit 1
    fi
    echo "The String Catalog matches the code."
else
    xcrun xcstringstool sync "$CATALOG" "${ARGS[@]}"
    echo "Synced $CATALOG"
fi
