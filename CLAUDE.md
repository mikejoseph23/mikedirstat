# MikeDirStat

Native macOS disk usage visualizer (tree, treemap, extension list). Swift 6, SwiftUI shell, AppKit `NSOutlineView` tree. SwiftPM only, no Xcode project. Planning doc: `mikedirstat-plan.md`; edge cases: `mikedirstat-edge-cases.md`. Not related to `~/git/macdirstat`.

## Build and run

```bash
swift build                 # debug build, all targets
swift test                  # all tests
./scripts/make-app.sh       # assemble and sign build/MikeDirStat.app
./scripts/run.sh            # make-app.sh, then open the app
swift run mds --help        # CLI harness: scan, bench, render, synth
```

`make-app.sh` signs with `SIGN_ID` if set, else the first `Developer ID Application` identity in the keychain (a stable signature keeps the Full Disk Access grant). With no identity it signs ad hoc and uses bundle ID `com.interappdev.mikedirstat.dev`. It always prints the identity and bundle ID used.

## Layout

```
Package.swift            all targets declared up front (single-writer file)
Sources/
  DirStatCore/           scanner, tree store, extension stats, treemap layout, cushion renderer (no AppKit/SwiftUI)
  DirStatUI/             SwiftUI shell, AppKit outline view, treemap view, view models, actions
  MikeDirStat/           thin executable: @main, Info.plist, entitlements
  DirStatRelease/        update rules, appcast generation and checks (Foundation, CryptoKit; app and mds)
  mds/                   CLI harness: scan, bench, render, synth, release (one file per subcommand)
Tests/
  DirStatCoreTests/
  DirStatUITests/
  DirStatReleaseTests/
release-notes/           <version>.md per published release (shown in Sparkle's update window)
scripts/                 make-app.sh, run.sh, later: make-fixtures.sh, make-dmg.sh, stage-release.sh, ...
deploy/                  later: deploy.yaml (LymeDeploy project), web.config
website/                 later: index.html (download page)
```

`Package.swift` and `Sources/DirStatUI/AppState.swift` are single-writer files; do not edit while another worker is active.

## Toolchain floor

`swift-tools-version` is 6.0. Use no language or standard library feature newer than what the CI image compiles, even though the local toolchain is newer.

## Git

- Work directly on `develop`. Never create feature branches. `main` is reserved for releases.
- No AI attribution anywhere in git: commit messages, trailers, PR text, tags. Check the message before committing.
- Commit completed work without asking. **Never push** without the user's say-so.
- Never commit `.claude/settings.local.json`.
- Prefer CLI tools over MCP tools.

## Files and docs

- `CLAUDE.md`, `RESUME.md`, `BACKLOG.md` live at the repo root permanently. Never move, rename or archive them.
- Working files stay in the repo root while in use; file them into folders only when done.
- Other markdown uses lowercase-hyphenated names (`my-doc.md`). Caps only for `CLAUDE.md`, `RESUME.md`, `BACKLOG.md`, `README.md`, and repo-standard files.
- ZOMBIE-prefixed commented code blocks are intentional. Do not delete them.
- Markdown: escape dollar signs as `\$`; blank lines before and after lists.

## Testing

Do not chase 100% coverage. Test consequential code (scanner correctness, size accounting, layout math, data transformations, critical workflows). Skip trivial getters and pass-throughs. Keep tests current with the code.

## Permissions

Day-to-day account is non-admin. `sudo` commands must be run as the admin account (`macadmin`); say so when giving them.

## Release

Signing and notarization run locally; CI only builds and tests. Publishing, pushing, creating the remote and `lymedeploy apply` need the user's say-so.

```bash
./scripts/make-dmg.sh                        # universal build, sign, notarize, staple -> dist/MikeDirStat-<v>-macos-universal.dmg
./scripts/stage-release.sh                   # dist/upload/: DMG, stamped index.html, web.config; checks link, size, SHA-256
                                             # also writes and checks dist/upload/appcast.xml (needs release-notes/<v>.md)
./scripts/pack-for-lymedeploy.sh --dry-run   # build and verify the .nupkg, print the lymedeploy commands, run none
./scripts/pack-for-lymedeploy.sh             # publish: push-package, create-release, deploy --wait, verify-published.sh
./scripts/verify-published.sh <v>            # what the internet sees: page, DMG status, size, SHA-256 (www, then apex)
```

- Version and build number live only in `Sources/MikeDirStat/Info.plist`; `make-dmg.sh --version X.Y.Z --build N` stamps it. The DMG name is versioned and never reused (the host caches installers 30 days), so an existing DMG for the version is refused. Bump the version for every published build.
- Identity: `SIGN_ID`, else the first Developer ID Application identity. A release never falls back to ad hoc. Notary profile: `NOTARIZE_PROFILE`, else the first working of `mikedown-notary`, `lymescribe-notary`. `--skip-notarize` writes a `-NOT-SHIPPABLE.dmg` that `stage-release.sh` refuses.
- `make-dmg.sh` checks lipo (arm64 + x86_64), `codesign --verify --deep --strict`, hardened runtime, `spctl`, `stapler validate`, and runs the x86_64 slice of `mds scan` under Rosetta. Intel builds are lightly tested.
- Full Disk Access is keyed on bundle ID plus the designated requirement. The script verifies the requirement has no cdhash (a same-identity update keeps the grant) and equals the dev build's. The grant itself is a hands-on check (M17): grant it to the installed release, rebuild with the same identity, confirm it stays granted, and confirm `build/MikeDirStat.app` shares it.
- The DMG is plain (app plus Applications link, no Finder background art).
- **Sparkle:** the EdDSA key lives only in the login keychain, account `mikedirstat` (`generate_keys --account mikedirstat`; LymeScribe's key is the default account and is never used). Back it up with `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account mikedirstat -x <file>`, store it in the password manager, delete the file. Losing it strands every installed copy. `make-dmg.sh` checks that `SUPublicEDKey` matches it.
- Every published version needs `release-notes/<version>.md` (or `.html`); `stage-release.sh` refuses to stage without it.
- `dist/upload/appcast.xml` lists the latest release only. It ships in the same package; `deploy.yaml` publishes it, then `index.html`, last. `verify-published.sh` checks the live appcast and its enclosure.
- Bump the version **and** build number for every published build. Sparkle compares `CFBundleVersion`, so a build that does not go up is never offered.
- Dev builds (`make-app.sh`, `run.sh`) carry `MDSUpdatesDisabled` and never check for updates. Local update test: two `make-dmg.sh --skip-notarize` builds, serve the appcast from `127.0.0.1`, launch with `--args -MDSUpdateFeedURL http://127.0.0.1:<port>/appcast.xml`. Only loopback hosts are honored.
- Public path assumed: `https://www.iadev.net/mikedirstat/`. One value in `scripts/release-common.sh` (`PUBLIC_BASE_URL`, `APEX_BASE_URL`) plus the URLs in `deploy/deploy.yaml`.
- `website/index.html` is the single source for the page (placeholders stamped by `stage-release.sh`). `deploy/web.config` stays comment-free with no `mimeMap` (`.dmg` is mapped at the site level; a duplicate returns 500 for the whole folder).
- The Cloudflare purge step in `deploy.yaml` is disabled. After the first publish run `curl -sI https://www.iadev.net/mikedirstat/ | grep -i -E 'cf-cache-status|cache-control'`: `DYNAMIC` means no purge needed; `HIT` or a stale page means enable it (steps are in the `deploy.yaml` comments).

**One-time server setup before the first publish** (admin steps for the user; the server has no inbound SSH):

1. On iadev-prod, create `C:\WebApps\Downloads\mikedirstat`.
2. Create the `/mikedirstat` virtual directory under site Interapp pointing at it (`New-WebVirtualDirectory -Site Interapp -Name mikedirstat -PhysicalPath C:\WebApps\Downloads\mikedirstat`).
3. Grant the LymeDeploy agent's account write access to that folder (same as `C:\WebApps\Downloads\mikedown`).
4. `lymedeploy apply -f deploy/deploy.yaml --dry-run`, read the diff, then run it without `--dry-run`.

**CI** (`.github/workflows/ci.yml`): `swift build` and `swift test` on `macos-15` for pushes and PRs to `develop` and `main`; superseded runs are cancelled. It builds the scanner fixture images first (`hdiutil`, no sudo; if that step fails the fixture tests skip with a message). It never sets `MDS_PERF` and does not run Thread Sanitizer; both run locally and at M17. No secrets or signing. macOS runner minutes are the expensive kind: the GitHub docs list standard macOS at \$0.062 per minute (about ten times Linux) as of 2026-11-18, so keep the workflow short. A `macos-15` (arm64) image is still offered, so there is no OS gap; the CI toolchain is whatever Xcode that image ships.

**Remote:** ask the user before creating a remote or pushing. When told to, the remote is a private GitHub repo named `mikedirstat`. Until then, commit locally on `develop` only.
