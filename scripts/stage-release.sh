#!/bin/bash
# Stage the complete download folder in dist/upload/ (never a delta):
#   MikeDirStat-<version>-macos-universal.dmg   the notarized, stapled DMG
#   appcast.xml                                  Sparkle feed listing this release only
#   index.html                                   website/index.html with version, filename, size, SHA-256 stamped
#   web.config                                   deploy/web.config, unchanged
#   screenshot.png                               only if website/screenshot.png exists
#   favicon.png, apple-touch-icon.png            required (scripts/make-favicons.swift draws them)
#
# Then verifies the staged folder: the page's download link points at the staged
# DMG, and the size and SHA-256 on the page match the DMG's bytes. Also refuses
# a DMG that is not signed, notarized and stapled (so a --skip-notarize build
# can never be staged).
#
# The appcast: release-notes/<version>.md (or .html) is required. The DMG is
# signed with Sparkle's sign_update --account mikedirstat (key in the login
# keychain), and staging fails unless that signature verifies against the
# SUPublicEDKey baked into the staged app, and the enclosure URL, length and
# versions match the DMG and the app's Info.plist (mds release check-appcast).
#
# Usage: scripts/stage-release.sh [path/to/MikeDirStat-<version>-macos-universal.dmg]
# Default DMG: dist/MikeDirStat-<version>-macos-universal.dmg for the version in Info.plist.
# Nothing here contacts any server.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=release-common.sh
source "$SCRIPT_DIR/release-common.sh"
cd "$REPO_ROOT"

case "${1:-}" in
    -h|--help) awk 'NR == 1 && /^#!/ { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
esac

VERSION="$(app_version)"
BUILD="$(app_build)"
MIN_MACOS="$(min_macos)"
DMG_FILE="$(dmg_filename "$VERSION")"
SRC_DMG="${1:-$DIST_DIR/$DMG_FILE}"
[[ -f "$SRC_DMG" ]] || die "$SRC_DMG not found. Run ./scripts/make-dmg.sh first."
[[ "$(basename "$SRC_DMG")" == "$DMG_FILE" ]] || die "$(basename "$SRC_DMG") is not the shippable name for version $VERSION ($DMG_FILE). A NOT-SHIPPABLE build or a different version cannot be staged."
[[ -f website/index.html ]] || die "website/index.html not found."
[[ -f deploy/web.config ]] || die "deploy/web.config not found."
NOTES="$(release_notes_for "$VERSION")" || die "release notes missing: add exactly one of release-notes/$VERSION.md or release-notes/$VERSION.html (Sparkle's update window shows it)."

step "Staging $PRODUCT $VERSION (build $BUILD) into dist/upload/"

# ---- the DMG must be what make-dmg.sh promised --------------------------------
codesign --verify --strict "$SRC_DMG" || die "$DMG_FILE is not validly signed."
xcrun stapler validate "$SRC_DMG" >/dev/null || die "$DMG_FILE has no valid stapled notarization ticket."
spctl --assess --type open --context context:primary-signature "$SRC_DMG" 2>/dev/null || die "Gatekeeper rejects $DMG_FILE."
MNT="$(mktemp -d)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
hdiutil attach "$SRC_DMG" -readonly -nobrowse -noautoopen -mountpoint "$MNT" >/dev/null
cp "$MNT/$PRODUCT.app/Contents/Info.plist" "$WORK/app-Info.plist" 2>/dev/null || true
hdiutil detach "$MNT" -quiet
APP_PLIST="$WORK/app-Info.plist"
[[ -f "$APP_PLIST" ]] || die "no $PRODUCT.app/Contents/Info.plist inside $DMG_FILE."
DMG_APP_VERSION="$(plist_get CFBundleShortVersionString "$APP_PLIST" 2>/dev/null || true)"
DMG_APP_BUILD="$(plist_get CFBundleVersion "$APP_PLIST" 2>/dev/null || true)"
DMG_FEED="$(plist_get SUFeedURL "$APP_PLIST" 2>/dev/null || true)"
[[ "$DMG_FEED" == "${PUBLIC_BASE_URL%/}/$APPCAST_FILE" ]] || die "the app's SUFeedURL is '$DMG_FEED', expected ${PUBLIC_BASE_URL%/}/$APPCAST_FILE (PUBLIC_BASE_URL)."
if plist_get MDSUpdatesDisabled "$APP_PLIST" >/dev/null 2>&1; then die "the app inside $DMG_FILE is a dev build (MDSUpdatesDisabled is set)."; fi
rmdir "$MNT" 2>/dev/null || true
[[ "$DMG_APP_VERSION" == "$VERSION" && "$DMG_APP_BUILD" == "$BUILD" ]] || die "the app inside the DMG is $DMG_APP_VERSION ($DMG_APP_BUILD), Info.plist says $VERSION ($BUILD)."
say "DMG is signed, notarized, stapled, and holds version $VERSION (build $BUILD)"

# ---- stage ----------------------------------------------------------------------
rm -rf "$UPLOAD_DIR"
mkdir -p "$UPLOAD_DIR"
cp "$SRC_DMG" "$UPLOAD_DIR/$DMG_FILE"
cp deploy/web.config "$UPLOAD_DIR/web.config"
HAS_SHOT=0
if [[ -f website/screenshot.png ]]; then cp website/screenshot.png "$UPLOAD_DIR/screenshot.png"; HAS_SHOT=1; fi
for ICON in favicon.png apple-touch-icon.png; do
    [[ -f "website/$ICON" ]] || die "website/$ICON not found (swift scripts/make-favicons.swift <1024px app icon png> website)."
    cp "website/$ICON" "$UPLOAD_DIR/$ICON"
done

STAGED_DMG="$UPLOAD_DIR/$DMG_FILE"
DMG_BYTES="$(size_of "$STAGED_DMG")"
DMG_SHA="$(sha256_of "$STAGED_DMG")"

# ---- appcast --------------------------------------------------------------------
step "Appcast: sign the DMG, write and check appcast.xml"
SIGN_UPDATE="$(sparkle_tool sign_update)"
swift build -c release --product mds >/dev/null
MDS="$(swift build -c release --show-bin-path)/mds"
ED_SIG="$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" -p "$STAGED_DMG")" || die "sign_update --account $SPARKLE_ACCOUNT failed (is the key in the login keychain? see CLAUDE.md, Release)."
[[ -n "$ED_SIG" ]] || die "sign_update printed no signature."
"$MDS" release appcast --dmg "$STAGED_DMG" --app-plist "$APP_PLIST" --notes "$NOTES" \
    --base-url "$PUBLIC_BASE_URL" --signature "$ED_SIG" --out "$UPLOAD_DIR/$APPCAST_FILE" | sed 's/^/  /'
"$MDS" release check-appcast --appcast "$UPLOAD_DIR/$APPCAST_FILE" --dmg "$STAGED_DMG" \
    --app-plist "$APP_PLIST" --base-url "$PUBLIC_BASE_URL" | sed 's/^/  /' \
    || { rm -f "$UPLOAD_DIR/$APPCAST_FILE"; die "the appcast does not match the DMG and the app; removed it, nothing staged is safe to publish."; }
say "release notes: ${NOTES#"$REPO_ROOT/"}"

TEMPLATE="$REPO_ROOT/website/index.html" OUT="$UPLOAD_DIR/index.html" VERSION="$VERSION" DMG_FILE="$DMG_FILE" \
DMG_BYTES="$DMG_BYTES" DMG_SHA="$DMG_SHA" MIN_MACOS="$MIN_MACOS" HAS_SHOT="$HAS_SHOT" python3 -I - <<'PYEOF'
import os
e = os.environ
html = open(e['TEMPLATE'], encoding='utf-8').read()
shot = '<img src="screenshot.png" alt="MikeDirStat showing a folder tree, treemap and file type list">' if e['HAS_SHOT'] == '1' else 'Screenshot coming soon'
subs = {
    '{{SCREENSHOT}}': shot,
    '{{VERSION}}': e['VERSION'],
    '{{DMG_FILE}}': e['DMG_FILE'],
    '{{DMG_BYTES}}': e['DMG_BYTES'],
    '{{DMG_SIZE_HUMAN}}': '%.1f MB' % (int(e['DMG_BYTES']) / 1e6),
    '{{DMG_SHA256}}': e['DMG_SHA'],
    '{{MIN_MACOS}}': e['MIN_MACOS'],
}
for k, v in subs.items():
    html = html.replace(k, v)
if '{{' in html:
    raise SystemExit('ERROR: unreplaced placeholder left in index.html')
open(e['OUT'], 'w', encoding='utf-8').write(html)
PYEOF

# ---- verify the staged folder ------------------------------------------------------
UPLOAD="$UPLOAD_DIR" DMG_FILE="$DMG_FILE" VERSION="$VERSION" python3 -I - <<'PYEOF'
import hashlib, os, re, sys
import xml.etree.ElementTree as ET
from html.parser import HTMLParser

e = os.environ
up, dmg_file, version = e['UPLOAD'], e['DMG_FILE'], e['VERSION']
fail = lambda m: sys.exit('ERROR: ' + m)

names = sorted(os.listdir(up))
allowed = {dmg_file, 'appcast.xml', 'index.html', 'web.config', 'screenshot.png', 'favicon.png', 'apple-touch-icon.png'}
if not {dmg_file, 'appcast.xml', 'index.html', 'web.config'} <= set(names) or set(names) - allowed:
    fail(f'staged folder has {names}; expected {sorted(allowed)} (screenshot.png optional)')

dmg = os.path.join(up, dmg_file)
size = os.path.getsize(dmg)
sha = hashlib.sha256(open(dmg, 'rb').read()).hexdigest()

class P(HTMLParser):
    def __init__(self):
        super().__init__(); self.href = self.bytes = None; self.sha = None; self._in_sha = False
    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == 'a' and a.get('id') == 'download': self.href, self.bytes = a.get('href'), a.get('data-bytes')
        if tag == 'code' and a.get('id') == 'sha256': self._in_sha = True
    def handle_data(self, d):
        if self._in_sha: self.sha = d.strip(); self._in_sha = False
p = P(); text = open(os.path.join(up, 'index.html'), encoding='utf-8').read(); p.feed(text)

if p.href != dmg_file: fail(f'page link is {p.href!r}, expected {dmg_file!r}')
if not os.path.isfile(os.path.join(up, p.href)): fail('page link does not resolve to a staged file')
if p.bytes != str(size): fail(f'page says {p.bytes} bytes, DMG is {size}')
if p.sha != sha: fail('page SHA-256 differs from the DMG')
if f'{size/1e6:.1f} MB' not in text: fail('page size text does not match the DMG')
if text.count(version) < 2: fail('page does not show the version')
print(f'  page link, size ({size} bytes) and SHA-256 match the staged DMG')

# web.config: well-formed, no comments, no mimeMap (a duplicate .dmg map 500s the folder).
raw = open(os.path.join(up, 'web.config'), encoding='utf-8').read()
if '<!--' in raw: fail('web.config must not contain comments')
if 'mimeMap' in raw: fail('web.config must not contain mimeMap (.dmg is mapped at the site level)')
ET.fromstring(raw)
print('  web.config is well-formed, comment-free, no mimeMap')
PYEOF

step "Staged"
ls -l "$UPLOAD_DIR" | awk 'NR>1 {printf "  %-48s %s bytes\n", $9, $5}'
say "sha256 $DMG_SHA"
say "Next: ./scripts/pack-for-lymedeploy.sh --dry-run"
