#!/bin/bash
# Publish a staged MikeDirStat release through LymeDeploy:
#
#   pack     dist/upload/  ->  dist/MikeDirStat.Downloads.<v>.nupkg (verified)
#   push     lymedeploy push-package
#   release  lymedeploy create-release --project mikedirstat-downloads
#   deploy   lymedeploy deploy --environment Production --wait, then verify-published.sh
#
# Adapted from mikedown's deploy/pack-for-lymedeploy.sh. The project
# (deploy/deploy.yaml) runs publish-files into C:\WebApps\Downloads\mikedirstat
# on IADEV-2025: adds and replaces, never prunes (older DMGs stay for rollback),
# appcast.xml then index.html strictly last (both point at the DMG), web.config
# protected, ACLs reset, then smoke tests for the page and the appcast.
#
# Run it AFTER stage-release.sh has staged and checked the folder.
#
# Usage: scripts/pack-for-lymedeploy.sh [options]
#   --version x.y.z      Release to publish (default: the version in Info.plist)
#   --upload DIR         Staged folder (default: dist/upload)
#   --out DIR            Where the .nupkg goes (default: dist)
#   --project SLUG       LymeDeploy project (default: mikedirstat-downloads)
#   --environment ENV    Environment (default: Production)
#   --package-version P  Package version (default: <v>). To republish the page or
#                        its images for an already published app version, use
#                        <v>-site.<N>: the feed never takes a changed package
#                        under a version it already has.
#   --release-version V  LymeDeploy release version (default: the package version). Use e.g.
#                        0.1.0-r2 to cut a new release of the same package, the
#                        only way a deployment picks up variables added later.
#   --from-pack | --from-push | --from-release | --from-deploy
#                        Resume a publish that stopped partway.
#   --wait-timeout MIN   Minutes to wait for the deployment (default 15).
#                        Giving up is not a failure; the deployment carries on.
#   --dry-run            Build and verify the .nupkg, print every LymeDeploy
#                        command, run none of them. Needs no CLI and no network.
#
# The CLI comes from $LYMEDEPLOY_CLI, else `lymedeploy` on PATH. Server and API
# key come from the CLI's own config; this script never reads or prints a key.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=release-common.sh
source "$SCRIPT_DIR/release-common.sh"

VERSION=""; UPLOAD=""; OUT_DIR=""; PROJECT="$LYMEDEPLOY_PROJECT"; ENVIRONMENT="Production"
PKG_VERSION=""; RELEASE_VERSION=""; START_AT="pack"; DRY_RUN=0; WAIT_MIN=15
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --upload) UPLOAD="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        --project) PROJECT="$2"; shift 2 ;;
        --environment) ENVIRONMENT="$2"; shift 2 ;;
        --package-version) PKG_VERSION="$2"; shift 2 ;;
        --release-version) RELEASE_VERSION="$2"; shift 2 ;;
        --from-pack) START_AT="pack"; shift ;;
        --from-push) START_AT="push"; shift ;;
        --from-release) START_AT="release"; shift ;;
        --from-deploy) START_AT="deploy"; shift ;;
        --wait-timeout) WAIT_MIN="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) awk 'NR == 1 && /^#!/ { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
        *) echo "Unknown arg: $1 (see --help)" >&2; exit 2 ;;
    esac
done

[[ -z "$VERSION" ]] && VERSION="$(app_version)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version '$VERSION' is not x.y.z."
[[ -z "$UPLOAD" ]] && UPLOAD="$UPLOAD_DIR"
[[ -z "$OUT_DIR" ]] && OUT_DIR="$DIST_DIR"
[[ -z "$PKG_VERSION" ]] && PKG_VERSION="$VERSION"
[[ "$PKG_VERSION" =~ ^${VERSION//./\\.}(-[0-9A-Za-z.]+)?$ ]] || die "package version '$PKG_VERSION' must be $VERSION or $VERSION-<suffix> (e.g. $VERSION-site.1)."
[[ -z "$RELEASE_VERSION" ]] && RELEASE_VERSION="$PKG_VERSION"
NUPKG="$OUT_DIR/$PACKAGE_ID.$PKG_VERSION.nupkg"
DMG_FILE="$(dmg_filename "$VERSION")"

step_index() { case "$1" in pack) echo 1 ;; push) echo 2 ;; release) echo 3 ;; deploy) echo 4 ;; esac; }
should_run() { [[ "$(step_index "$1")" -ge "$(step_index "$START_AT")" ]]; }
resume_hint() {
    echo "" >&2
    echo "  Resume from this step once it is fixed:" >&2
    echo "    $0 --version $VERSION --package-version $PKG_VERSION --release-version $RELEASE_VERSION --from-$1" >&2
    echo "" >&2
}

# ---- 0. CLI first: a missing CLI should cost a second, not a pack ----------------
CLI=""
if [[ -n "${LYMEDEPLOY_CLI:-}" ]]; then
    [[ -x "$LYMEDEPLOY_CLI" ]] || die "\$LYMEDEPLOY_CLI ($LYMEDEPLOY_CLI) is not executable."
    CLI="$LYMEDEPLOY_CLI"
elif command -v lymedeploy >/dev/null 2>&1; then
    CLI="$(command -v lymedeploy)"
elif [[ "$DRY_RUN" == 1 ]]; then
    CLI="lymedeploy"
    echo "  (dry run) the LymeDeploy CLI is not on PATH; a real run needs it." >&2
else
    cat >&2 <<EOF
ERROR: the LymeDeploy CLI was not found. Point \$LYMEDEPLOY_CLI at it or put
'lymedeploy' on PATH. To build it (writes nothing into the lymedeploy repo):

  dotnet publish ~/git/lymedeploy/WebApi/LymeDeploy.Cli/LymeDeploy.Cli.csproj \\
      -c Release --artifacts-path /tmp/lymedeploy-cli-build -o ~/.local/lymedeploy-cli
  ln -sf ~/.local/lymedeploy-cli/lymedeploy ~/.local/bin/lymedeploy

Packing alone still works: $0 --version $VERSION --dry-run
EOF
    exit 1
fi

run() { # echo, then run unless --dry-run
    say "\$ $*"
    [[ "$DRY_RUN" == 1 ]] && return 0
    "$@"
}

echo ""
hr
echo "  Publishing $PRODUCT $VERSION through LymeDeploy"
hr
say "staged     $UPLOAD"
say "package    $PACKAGE_ID $PKG_VERSION  ->  $NUPKG"
say "project    $PROJECT  ->  $ENVIRONMENT   (release $RELEASE_VERSION)"
say "public     $PUBLIC_BASE_URL"
say "CLI        $CLI"
[[ "$START_AT" != pack ]] && say "starting at  $START_AT (earlier steps skipped)"
[[ "$DRY_RUN" == 1 ]] && say "DRY RUN: nothing is pushed, released or deployed"

# ---- 1. Pack ----------------------------------------------------------------------
if should_run pack; then
    step "1. Pack: check the staged folder, build and verify the .nupkg"
    [[ -d "$UPLOAD" ]] || { echo "ERROR: $UPLOAD does not exist. Run ./scripts/stage-release.sh first." >&2; exit 1; }
    mkdir -p "$OUT_DIR"
    rm -f "$NUPKG"
    # A .nupkg is a zip with a .nuspec; LymeDeploy reads the identity from the
    # .nuspec and publishes the archive root into the target folder. Stored, not
    # deflated: the DMG is already compressed.
    PACKAGE_ID="$PACKAGE_ID" VERSION="$VERSION" PKG_VERSION="$PKG_VERSION" SRC="$UPLOAD" NUPKG="$NUPKG" DMG_FILE="$DMG_FILE" \
    BASE_URL="$PUBLIC_BASE_URL" python3 -I - <<'PYEOF' || { resume_hint pack; exit 1; }
import hashlib, os, re, sys, zipfile
e = os.environ
pid, ver, src, out, dmg = e['PACKAGE_ID'], e['VERSION'], e['SRC'], e['NUPKG'], e['DMG_FILE']
pkgver = e['PKG_VERSION']

# The staged folder must be complete and flat.
names = sorted(n for n in os.listdir(src) if n != '.DS_Store')
for n in names:
    if os.path.isdir(os.path.join(src, n)):
        raise SystemExit(f'ERROR: {src} has subfolder {n}; the staged folder is flat.')
required = {dmg, 'appcast.xml', 'index.html', 'web.config'}
allowed = required | {'screenshot.png', 'favicon.png', 'apple-touch-icon.png'}
if not required <= set(names):
    raise SystemExit(f'ERROR: {src} is missing {sorted(required - set(names))}. Run stage-release.sh.')
if set(names) - allowed:
    raise SystemExit(f'ERROR: unexpected files in {src}: {sorted(set(names) - allowed)}.')
page = open(os.path.join(src, 'index.html'), encoding='utf-8').read()
if f'href="{dmg}"' not in page:
    raise SystemExit(f'ERROR: index.html does not link {dmg}; re-run stage-release.sh.')
size = os.path.getsize(os.path.join(src, dmg))
if f'data-bytes="{size}"' not in page:
    raise SystemExit('ERROR: index.html size does not match the staged DMG; re-run stage-release.sh.')
sha = hashlib.sha256(open(os.path.join(src, dmg), 'rb').read()).hexdigest()
if sha not in page:
    raise SystemExit('ERROR: index.html SHA-256 does not match the staged DMG; re-run stage-release.sh.')

# The appcast is a manifest too: its one enclosure must be this package's DMG,
# at the public URL, with the DMG's length and this version. An appcast with
# no matching DMG would send every installed copy to a 404 or a wrong file.
import xml.etree.ElementTree as ET
SP = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
try:
    feed = ET.parse(os.path.join(src, 'appcast.xml')).getroot()
except ET.ParseError as ex:
    raise SystemExit(f'ERROR: appcast.xml is not well-formed: {ex}')
items = feed.findall('./channel/item')
if len(items) != 1:
    raise SystemExit(f'ERROR: appcast.xml has {len(items)} items; it lists the latest release only.')
enc = items[0].find('enclosure')
if enc is None:
    raise SystemExit('ERROR: appcast.xml has no enclosure.')
want_url = e['BASE_URL'].rstrip('/') + '/' + dmg
if enc.get('url') != want_url:
    raise SystemExit(f"ERROR: appcast.xml enclosure is {enc.get('url')!r}, but the package's DMG is {want_url!r}; re-run stage-release.sh.")
if enc.get('length') != str(size):
    raise SystemExit(f"ERROR: appcast.xml enclosure length {enc.get('length')} differs from the staged DMG ({size}); re-run stage-release.sh.")
if items[0].findtext(SP + 'shortVersionString') != ver:
    raise SystemExit(f"ERROR: appcast.xml is for {items[0].findtext(SP + 'shortVersionString')}, the package is {ver}.")
if not enc.get(SP + 'edSignature'):
    raise SystemExit('ERROR: appcast.xml enclosure has no sparkle:edSignature.')

nuspec = f'''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd">
  <metadata>
    <id>{pid}</id>
    <version>{pkgver}</version>
    <authors>Interapp Development, Inc.</authors>
    <description>MikeDirStat {ver}, published to {e['BASE_URL']} by LymeDeploy.</description>
  </metadata>
</package>
'''
content_types = '''<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="nuspec" ContentType="application/octet" />
  <Default Extension="dmg" ContentType="application/octet-stream" />
  <Default Extension="html" ContentType="text/html" />
  <Default Extension="config" ContentType="application/xml" />
  <Default Extension="xml" ContentType="application/xml" />
  <Default Extension="png" ContentType="image/png" />
</Types>
'''
with zipfile.ZipFile(out, 'w', zipfile.ZIP_STORED) as z:
    z.writestr(f'{pid}.nuspec', nuspec)
    z.writestr('[Content_Types].xml', content_types)
    for n in names:
        z.write(os.path.join(src, n), n)

# Round trip: readable, exactly the folder's files at their sizes, same bytes.
with zipfile.ZipFile(out) as z:
    if z.testzip():
        raise SystemExit(f'ERROR: {out} is corrupt.')
    infos = {i.filename: i for i in z.infolist() if i.filename not in (f'{pid}.nuspec', '[Content_Types].xml')}
    want = {n: os.path.getsize(os.path.join(src, n)) for n in names}
    if {k: v.file_size for k, v in infos.items()} != want:
        raise SystemExit(f'ERROR: package contents differ from {src}.')
    if hashlib.sha256(z.read(dmg)).hexdigest() != sha:
        raise SystemExit('ERROR: the DMG inside the package differs from the staged DMG.')
    if not re.search(rf'<id>{re.escape(pid)}</id>\s*<version>{re.escape(pkgver)}</version>', z.read(f'{pid}.nuspec').decode()):
        raise SystemExit('ERROR: nuspec id/version wrong.')
    print(f'  packed {len(infos)} files, {sum(want.values())/1048576:.1f} MB, verified:')
    for n in sorted(infos):
        print(f'    {n}  ({infos[n].file_size} bytes)')
PYEOF
    say "wrote $NUPKG ($(du -h "$NUPKG" | cut -f1))"
fi

# ---- 2. Push ----------------------------------------------------------------------
if should_run push; then
    step "2. Push $PACKAGE_ID $PKG_VERSION to the LymeDeploy feed"
    [[ "$DRY_RUN" == 1 || -f "$NUPKG" ]] || { echo "ERROR: $NUPKG not found (run from --from-pack)." >&2; exit 1; }
    set +e
    run "$CLI" push-package "$NUPKG"
    RC=$?
    set -e
    if [[ "$RC" != 0 ]]; then
        echo "  push failed (exit $RC); NOT creating a release." >&2
        [[ "$RC" == 4 ]] && echo "  Exit 4 is Conflict: $PACKAGE_ID $PKG_VERSION is already on the feed. If it is this exact package, resume with --from-release; if only the page or images changed, use --package-version $VERSION-site.<N>; otherwise ship a new version." >&2
        [[ "$RC" == 5 ]] && echo "  Exit 5 is Unauthorized: the API key was rejected (lymedeploy login / apikey create)." >&2
        resume_hint push; exit 1
    fi
fi

# ---- 3. Release -------------------------------------------------------------------
if should_run release; then
    step "3. Create release $RELEASE_VERSION in $PROJECT"
    set +e
    run "$CLI" create-release --project "$PROJECT" --version "$RELEASE_VERSION" \
        --package "$PACKAGE_ID=$PKG_VERSION" --notes "$PRODUCT $VERSION (package $PKG_VERSION)"
    RC=$?
    set -e
    if [[ "$RC" == 4 ]]; then
        say "release $RELEASE_VERSION already exists; continuing to the deploy."
    elif [[ "$RC" != 0 ]]; then
        echo "  create-release failed (exit $RC)." >&2
        [[ "$RC" == 3 ]] && echo "  Exit 3 is NotFound: does project '$PROJECT' exist? (lymedeploy apply -f $REPO_ROOT/deploy/deploy.yaml)" >&2
        [[ "$RC" == 5 ]] && echo "  Exit 5 is Unauthorized: the API key was rejected." >&2
        resume_hint release; exit 1
    fi
fi

# ---- 4. Deploy, wait, verify --------------------------------------------------------
if should_run deploy; then
    step "4. Deploy $RELEASE_VERSION to $ENVIRONMENT and wait"
    set +e
    run "$CLI" deploy --project "$PROJECT" --version "$RELEASE_VERSION" --environment "$ENVIRONMENT" \
        --wait --wait-timeout "$WAIT_MIN"
    RC=$?
    set -e
    case "$RC" in
        0) [[ "$DRY_RUN" == 1 ]] || say "deployment succeeded." ;;
        9)  echo "  The deployment FAILED or was cancelled. $PRODUCT $VERSION is NOT published." >&2
            echo "  Step logs: $DASHBOARD_URL ($PROJECT -> $ENVIRONMENT -> $RELEASE_VERSION)." >&2
            resume_hint deploy; exit 1 ;;
        10) echo "  Gave up waiting after $WAIT_MIN min. Not a failure: the deployment is probably still running." >&2
            echo "  Check: $CLI status --project $PROJECT --version $RELEASE_VERSION   or $DASHBOARD_URL" >&2
            echo "  When it shows succeeded: $SCRIPT_DIR/verify-published.sh $VERSION" >&2
            exit 1 ;;
        4)  echo "  Exit 4 is Conflict: a deployment of $PROJECT to $ENVIRONMENT is already running. Wait for it." >&2
            resume_hint deploy; exit 1 ;;
        *)  echo "  deploy failed (exit $RC). A 400 usually means the environment progression is not Production-only." >&2
            resume_hint deploy; exit 1 ;;
    esac

    step "5. Verify what the internet sees"
    if [[ "$DRY_RUN" == 1 ]]; then
        say "\$ $SCRIPT_DIR/verify-published.sh $VERSION"
    elif ! "$SCRIPT_DIR/verify-published.sh" "$VERSION" --upload "$UPLOAD"; then
        echo "" >&2
        echo "  The deployment succeeded but verification failed. If the page is stale (an old" >&2
        echo "  version), purge Cloudflare for the page (apex and www) and re-run:" >&2
        echo "    $SCRIPT_DIR/verify-published.sh $VERSION --upload $UPLOAD" >&2
        exit 1
    fi
fi

if [[ "$DRY_RUN" == 1 ]]; then
    step "Dry run complete: package built and verified, nothing pushed or deployed"
    exit 0
fi
step "Published $PRODUCT $VERSION"
say "Still yours: tag v$VERSION and push; if the Cloudflare purge step is still disabled in"
say "$PROJECT, purge the page URL by hand (apex and www) only if verify-published.sh showed a stale page."
