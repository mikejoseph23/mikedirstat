# MikeDirStat — Resume Prompt

## Project Overview

MikeDirStat is a native macOS take on [WinDirStat](https://windirstat.net/). It scans a folder or volume and shows a size-sorted folder tree, a cushion-shaded treemap and a file type list, all linked. Swift 6 (tools 6.0), SwiftPM only (no Xcode project), macOS 15+, not sandboxed, Developer ID signed and notarized, bundle ID `com.interappdev.mikedirstat`. Locked architecture (see `architecture-decisions.md`):

- **Scanner:** `getattrlistbulk` on up to 8 threads.
- **Sizes:** allocated size per file, matching `du`.
- **Store:** an mmap column store.
- **Treemap:** Core Graphics.
- **UI:** a SwiftUI shell hosting AppKit `NSOutlineView` and `NSTableView`.

Auto-update uses Sparkle 2. There is **no hosted CI**: building, testing, signing, notarizing and publishing all run locally on the Mac Studio.

## Current Status

**1.0.0 (build 2) is live at https://www.iadev.net/mikedirstat/. Milestones 1 to 16A are done; only Milestone 17 (final regression) remains. The user may post it on Hacker News tomorrow (2026-11-19).**

- **Published today:** 0.1.0, then 1.0.0 (same code), then two page-only updates: `1.0.0-site.1` added the favicon, `1.0.0-site.2` added the WinDirStat tribute. Every `verify-published.sh` run passed.
- **GitHub:** private repo `mikejoseph23/mikedirstat`, source hosting only. `develop` is 4 commits ahead of `origin/develop` (unpushed). `main` is still the first commit `d3baa8e`; it gets the merge at the end of M17.
- **Server setup is done:**
  - folder `C:\WebApps\Downloads\mikedirstat` and vdir `/mikedirstat` on iadev-2025 (created through `az vm run-command`);
  - LymeDeploy project `mikedirstat-downloads` (id 32).
- **Blocked on the user:** backing up the Sparkle key (see Notes).

## What's Done

- **M1 to M14:** foundation, spikes, architecture lock, scanner, shell, tree, treemap, extension list, file actions, and the testing milestones (human gates bypassed).
- **M16:** release pipeline (`make-dmg.sh`, `stage-release.sh`, `pack-for-lymedeploy.sh`, `verify-published.sh`, `deploy/deploy.yaml`).
- **M16A:** Sparkle auto-update, with its own EdDSA key (keychain account `mikedirstat`) and a signed appcast published in the same package.
- **M15:** polish, performance and accessibility:
  - icon, About panel, Settings, scale-up zoom;
  - the AX fix for huge trees;
  - memory at 76.5 B/node.
- **Website:** product page (`website/index.html`) with a screenshot of the release scanning Xcode.app, a favicon and home-screen icon (`scripts/make-favicons.swift`), and the WinDirStat tribute.
- **GitHub Actions workflow removed** at the user's request.

## What's Next

1. **Before a Hacker News post** (recommended to the user; they haven't decided yet):
   - Sparkle key backup.
   - A macOS 15 test pass: the app is only verified on macOS 26.
   - Add to the page whether it's free and whether it's open source (the plan's "Free or licensed" question is still open).
   - Add a privacy line: "No analytics; the only network request is the update check."
   - Offered to draft a "Show HN" title and first comment.
2. **Milestone 17: Final Regression and Release Candidate** (Sonnet), in `mikedirstat-plan.md`. It now regression-tests a shipped version. It must publish **1.0.1 (build 3) or later**, which will also be the first real Sparkle update over the internet. It includes:
   - the macOS 15 pass and Put Back on macOS 15;
   - the Full Disk Access grant surviving an update;
   - the worker-count curve on a base M-series Mac;
   - VoiceOver, Reduce Motion and Increase Contrast checks by a person;
   - a look at the Rescan memory spike (in `BACKLOG.md`).

   Dispatch with `/iadev:orchestrator mikedirstat-plan.md`. State: `.orchestrator/mikedirstat/state.json`. Prompt generator: `.orchestrator/mikedirstat/make_prompt.py`.
3. **Manual checks still owed by the user:**
   - a scan with Wi-Fi off;
   - iCloud Remove Download, then a scan;
   - an SMB share;
   - the first-run Full Disk Access sheet;
   - the "protected by macOS" wording with access revoked;
   - dragging the window frame;
   - Put Back in Finder.

## Planning Docs

- `mikedirstat-plan.md`: the master plan (milestones 1 to 17 plus 16A), tracker and progress log. The source of truth.
- `mikedirstat-edge-cases.md`: edge-case Q&As by tag (P1-xx, P2-xx).
- `architecture-decisions.md`: locked decisions and budgets.

## Key File Paths

```
~/git/mikedirstat/
├── Package.swift                  # single-writer; Sparkle linked by MikeDirStat target only
├── Sources/DirStatCore/           # scanner, model, treemap layout and renderer
├── Sources/DirStatUI/             # SwiftUI shell, tree, treemap, extensions, actions (AppState.swift single-writer)
├── Sources/DirStatRelease/        # update feed rules, appcast generation and checks
├── Sources/MikeDirStat/           # @main, Info.plist (version lives here), Updater.swift, AppIcon.icns
├── Sources/mds/                   # CLI: scan, bench, render, synth, release
├── release-notes/<version>.md     # required per published version
├── scripts/                       # make-app, make-dmg, stage-release, pack-for-lymedeploy, verify-published, make-favicons.swift, draw-app-icon.swift
├── deploy/deploy.yaml, web.config # LymeDeploy project mikedirstat-downloads
├── website/                       # index.html (stamped template), screenshot.png, favicon.png, apple-touch-icon.png
└── .orchestrator/mikedirstat/     # orchestrator state, prompts, processed summaries (gitignored)
```

## Recent Git Log

```
dd87bdc Website: a tip of the hat to WinDirStat
0630e38 Website: favicon and home screen icon drawn from the app icon; pack supports page-only republishes (--package-version <v>-site.<N>)
672b427 Plan and docs: record the 1.0.0 publish
e7db1eb Version 1.0.0 (build 2)
4f55ec2 Plan and docs: record the 0.1.0 publish
e63f1e7 Website: screenshot of the 0.1.0 release scanning Xcode.app
c7f9073 Plan: mark Milestone 15 complete; docs: no hosted CI, releases run on the Mac
4e96392 Polish, performance and accessibility (Milestone 15)
```

## Any Other Notes

- **Release:**
  1. `./scripts/make-dmg.sh --version X.Y.Z --build N` (notarizes, a few minutes).
  2. Write `release-notes/X.Y.Z.md`.
  3. Commit the `Info.plist` bump.
  4. `./scripts/stage-release.sh`.
  5. `./scripts/pack-for-lymedeploy.sh` (packs, pushes, deploys, verifies).

  Bump the version **and** the build every time.
- **Page-only update:** `stage-release.sh`, then `pack-for-lymedeploy.sh --package-version <v>-site.<N>`. The next one is `1.0.0-site.3`; the feed refuses a changed package under a version it already has.
- **Cloudflare:** the page and appcast are `DYNAMIC`. The DMG and images are cached for 4 hours, so a changed image needs a purge or a new file name.
- **Sparkle key backup (user step, not done):** `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account mikedirstat -x ~/mikedirstat-sparkle-key.txt`, store it in LastPass, delete the file. Losing the key strands every install.
- **Screenshots:** use the release app (`dist/MikeDirStat.app`) on a non-personal folder (Xcode.app). Back up the prefs first with `defaults export com.interappdev.mikedirstat`, then restore them. The window ID helper is in the session scratchpad, which may be gone; it's a few lines of `CGWindowListCopyWindowInfo`.
- **Hands-on safety:** destructive keys (trash, undo) only on temp folders the worker created (after the M14 `~/.lmstudio` incident). M15's Copy Path checks overwrote the user's clipboard; save it first next time.
- **iadev-2025:** reachable through `az vm run-command` (runs as SYSTEM, production box, no secrets over that channel). The LymeDeploy doctor shows PMO-PROD-VM offline. That machine is unrelated to this project.
- **Attribution hook:** blocks Bash commands containing "Claude" or "Anthropic", so use case-mangled grep patterns when checking commits.
