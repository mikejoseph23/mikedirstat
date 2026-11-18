#!/bin/bash
# Post-publish check of what the internet sees for one release. Read-only: it
# only fetches. Run it after every publish.
#
#   scripts/verify-published.sh <version> [--upload DIR] [--base-url URL] [--apex-url URL | --no-apex]
#
# Through the www form (redirects followed, cache-busted) it checks:
#   - the page answers 200 and is byte-identical to the staged index.html;
#   - the DMG answers 200 with a Content-Length equal to the staged size, and
#     the downloaded bytes have the staged SHA-256.
# Then the apex form (iadev.net 301s to www) must serve the same page.
# Exits non-zero on any failure.
#
# --upload DIR   staged folder to compare with (default: dist/upload)
# --base-url URL public folder URL (default: from release-common.sh); for tests
#                against a local server. The apex check is skipped then unless
#                --apex-url is given.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=release-common.sh
source "$SCRIPT_DIR/release-common.sh"

case "${1:-}" in
    -h|--help) awk 'NR == 1 && /^#!/ { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
    ""|-*) echo "usage: verify-published.sh <version> [--upload DIR] [--base-url URL]" >&2; exit 2 ;;
esac
VERSION="$1"; shift
UPLOAD="$UPLOAD_DIR"; BASE="$PUBLIC_BASE_URL"; APEX="$APEX_BASE_URL"; DO_APEX=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --upload) UPLOAD="$2"; shift 2 ;;
        --base-url) BASE="$2"; DO_APEX=0; shift 2 ;;
        --apex-url) APEX="$2"; DO_APEX=1; shift 2 ;;
        --no-apex) DO_APEX=0; shift ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
BASE="${BASE%/}/"; APEX="${APEX%/}/"

DMG_FILE="$(dmg_filename "$VERSION")"
STAGED_DMG="$UPLOAD/$DMG_FILE"
STAGED_PAGE="$UPLOAD/index.html"
[[ -f "$STAGED_DMG" && -f "$STAGED_PAGE" ]] || die "staged $DMG_FILE / index.html not found in $UPLOAD."
WANT_SIZE="$(size_of "$STAGED_DMG")"
WANT_SHA="$(sha256_of "$STAGED_DMG")"
WANT_PAGE_SHA="$(sha256_of "$STAGED_PAGE")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAILS=0
bad() { echo "  FAIL  $*" >&2; FAILS=$((FAILS + 1)); }
ok()  { echo "  ok    $*"; }
CB="cb=$(date +%s)"
CURL=(curl -sS -L --max-time 300 -A "MikeDirStat-verify/1")

step "Verifying $PRODUCT $VERSION at $BASE"

check_page() { # <label> <url>
    local code
    code="$("${CURL[@]}" -o "$TMP/page.html" -w '%{http_code}' "$2?$CB" 2>"$TMP/err" || true)"
    if [[ "$code" != 200 ]]; then bad "$1 page: HTTP $code $(cat "$TMP/err")"; return; fi
    if [[ "$(sha256_of "$TMP/page.html")" == "$WANT_PAGE_SHA" ]]; then ok "$1 page: 200, identical to staged index.html"
    else bad "$1 page: 200 but differs from the staged index.html (stale edge cache or old release?)"; fi
}

check_page www "$BASE"

# The DMG: status and Content-Length from a HEAD, then bytes.
HEAD_OUT="$("${CURL[@]}" -I "$BASE$DMG_FILE?$CB" 2>"$TMP/err" || true)"
HEAD_CODE="$(grep -E '^HTTP/' <<<"$HEAD_OUT" | tail -1 | awk '{print $2}')"
HEAD_LEN="$(grep -i '^content-length:' <<<"$HEAD_OUT" | tail -1 | tr -d '\r' | awk '{print $2}')"
if [[ "$HEAD_CODE" != 200 ]]; then bad "DMG HEAD: HTTP ${HEAD_CODE:-none} $(cat "$TMP/err")"
elif [[ "$HEAD_LEN" != "$WANT_SIZE" ]]; then bad "DMG Content-Length $HEAD_LEN, staged $WANT_SIZE"
else ok "DMG HEAD: 200, Content-Length $HEAD_LEN"; fi

CODE="$("${CURL[@]}" -o "$TMP/dl.dmg" -w '%{http_code}' "$BASE$DMG_FILE?$CB" 2>"$TMP/err" || true)"
if [[ "$CODE" != 200 ]]; then bad "DMG download: HTTP $CODE $(cat "$TMP/err")"
else
    GOT_SIZE="$(size_of "$TMP/dl.dmg")"; GOT_SHA="$(sha256_of "$TMP/dl.dmg")"
    [[ "$GOT_SIZE" == "$WANT_SIZE" ]] && ok "DMG download: size $GOT_SIZE" || bad "DMG download size $GOT_SIZE, staged $WANT_SIZE"
    [[ "$GOT_SHA" == "$WANT_SHA" ]] && ok "DMG download: SHA-256 matches staged" || bad "DMG download SHA-256 $GOT_SHA, staged $WANT_SHA"
fi

[[ "$DO_APEX" == 1 ]] && check_page apex "$APEX"

if [[ "$FAILS" != 0 ]]; then
    echo "" >&2
    echo "  $FAILS check(s) failed. $PRODUCT $VERSION is NOT correctly published." >&2
    exit 1
fi
echo ""
echo "  All checks passed."
