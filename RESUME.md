# MikeDirStat — Resume Prompt

## Project Overview

MikeDirStat is a native macOS take on [WinDirStat](https://windirstat.net/): it scans a folder or volume and shows a size-sorted folder tree, a cushion-shaded treemap and a file type list, all linked. Swift 6 (tools 6.0), SwiftPM only (no Xcode project), macOS 15+, not sandboxed, Developer ID signed and notarized, MIT licensed. SwiftUI shell hosting AppKit `NSOutlineView` and `NSTableView`; `getattrlistbulk` scanner; mmap column store; Core Graphics treemap; Sparkle 2 auto-update. There is **no hosted CI**: build, test, sign, notarize and publish all run locally.

## Current Status

**The app is localized into French, German, Spanish, Japanese and Simplified Chinese (drafts, all needs review). 1.0.0 (build 2) is the live release; 1.0.1 (build 3) is versioned but not published.**

- **Just finished (2026-12-03):** internationalization (every UI string through a String Catalog) and five translations, 299 strings per language. `swift test` passes; `/iadev:localize check` is clean.
- **Unpushed:** `develop` is 7 commits ahead of `origin/develop` (the localization work). Push needs the user's say-so.
- **Uncommitted, the user's own:** the planning docs were moved from the repo root into `docs/_archive/` (shows as 5 deletions plus untracked `docs/`). Leave it for the user to commit.
- **Waiting on:** native-speaker review of the translations.

## What's Done

- Milestones 1 to 16A (scanner, shell, tree, treemap, extension list, file actions, polish, release pipeline, Sparkle). 1.0.0 published 2026-11-18.
- Since then: other-user network share message, styled DMG window, MIT license, version bump to 1.0.1 (build 3).
- **Localization phase 1:** `defaultLocalization: "en"`, `Sources/DirStatUI/Resources/Localizable.xcstrings` (294 keys with translator comments, 14 plural entries) and `InfoPlist.xcstrings` (5 folder access prompts), `Bundle.l10n`, `scripts/sync-strings.sh`, and `make-app.sh` installing the `.lproj` folders in the app.
- **Localization phase 2:** `localization.json`, `localization-glossary.md` (never-translated list plus a 58-row terms table per language), translations for fr, de, es, ja, zh-Hans, review sheets in `localization/review/`.
- German and Japanese checked on screen (main window, Settings, menus): no clipping after shortening "(no extension)".

## What's Next

1. **Translation review.** A native speaker edits `localization/review/<locale>.csv` (correct `translation`, set `status` to `reviewed`). Then `/iadev:localize review import <locale>` (dry run), `--write`, re-export, commit. Points to raise with reviewers:
   - French "carte proportionnelle" for treemap is a guess ("treemap" may be preferred).
   - Chinese keeps "Finder" in Latin letters by the owner's rule; Apple's name is 访达.
   - The long Full Disk Access status bar notes (de, fr, zh-Hans) and the Edit menu's "Undo Move to Trash of …" wording were not checked on screen.
   - French, Spanish and Chinese were not screenshot-checked at all.
2. **English source nits** (not changed; the owner decides): straight apostrophes in "MikeDirStat can't read this folder" and "other apps' data"; `strerror` text inside messages stays English.
3. **Not localized yet:** `website/index.html` and `release-notes/` (the skill has no HTML adapter; the page copy would need moving into a JSON catalog first).
4. **Milestone 17 (final regression, release candidate)** in `docs/_archive/mikedirstat-plan.md` is still open: TSan and `MDS_PERF=1` runs, macOS 15 pass, Full Disk Access surviving an update, then publish **1.0.1 (build 3) or later**. That release would be the first to ship the translations: add them to `release-notes/1.0.1.md`.
5. **Sparkle key backup** (user step) if still not done: see `CLAUDE.md`, Release section.

## Planning Docs

All in `docs/_archive/` now (moved by the user, not yet committed):

- `mikedirstat-plan.md`: master plan, milestones 1 to 17 plus 16A. Only M17 is open.
- `architecture-decisions.md`: locked decisions and budgets.
- `spike-apfs-sizes-findings.md`, `spike-treemap-rendering-findings.md`: spike results.

`CLAUDE.md` still names `mikedirstat-plan.md` and `mikedirstat-edge-cases.md` at the root; update the paths once the move is committed.

## Key File Paths

```
~/git/mikedirstat/
├── Package.swift                          # single-writer; defaultLocalization "en"; DirStatUI processes Resources/
├── Sources/DirStatUI/
│   ├── Resources/Localizable.xcstrings    # every UI string, all six languages (keys = English text)
│   ├── Resources/InfoPlist.xcstrings      # folder access prompts, maintained by hand
│   ├── Shell/Localization.swift           # Bundle.l10n (main bundle in the app, SwiftPM bundle in tests)
│   ├── Shell/SizeFormatter.swift, StatusWording.swift   # sizes, counts, status wording
│   └── AppState.swift                     # single-writer
├── Sources/MikeDirStat/                   # @main, Info.plist (version), Updater.swift
├── Sources/DirStatCore/, Sources/mds/     # scanner and CLI: English only, not localized
├── localization.json                      # manifest: surfaces app + infoplist, five languages "in progress"
├── localization-glossary.md               # never-translated terms, register, per-language terms tables
├── localization/review/<locale>.csv       # review sheets for native speakers
├── localization/state/<locale>.json       # source text each translation was made from
├── scripts/sync-strings.sh                # merge keys extracted by the compiler into the catalog (--check)
├── scripts/make-app.sh                    # builds build/MikeDirStat.app, installs <lang>.lproj
└── docs/_archive/                         # planning docs (uncommitted move)
```

## Recent Git Log

```
0a599d8 Translate the app into French, German, Spanish, Japanese and Simplified Chinese
ad06cc0 Localization manifest and glossary for French, German, Spanish, Japanese and Simplified Chinese
d842456 Fill the String Catalog from the code: 294 keys with translator comments
e5f3a4a Localize the tree, extension list, context menus and file action titles
99395b6 Route the shell, treemap and menu strings through the String Catalog
248470a Route status, size, action and scan failure wording through the string catalog
8e612a3 Localization plumbing: String Catalogs in DirStatUI, installed in the app by make-app.sh
834ec2f Open source under the MIT license; link the repo from the download page
```

## Any Other Notes

- **Adding or changing a string:** write it as `String(localized: "…", bundle: .l10n, comment: "…")` (SwiftUI literals are keys already), run `./scripts/sync-strings.sh`, give a new plural key its English `one` form in the catalog, then `/iadev:localize update`. Details are in `CLAUDE.md`, Localization section.
- **The catalog lives in DirStatUI, not the app target**, because that is where the strings are; the app looks them up in its main bundle after `make-app.sh` copies the `.lproj` folders.
- **Try a language:** `./scripts/make-app.sh`, then `open -n build/MikeDirStat.app --args -AppleLanguages "(de)" -MDSAutoScanPath <temp folder>`. Scan only a temp folder; quit by pid.
- **Two English fixes rode along:** a size tooltip and a VoiceOver count said "(1 bytes)" and "1 items"; plural forms made them singular.
- **Keys that hold no words** (`%1$@ %2$@`, `%@%%`, `, `, `<%@`, `“%@”`) carry each language's spacing, separator and quotation marks.
- **The Scan menu title has its own key** (`Scan (menu title)`), apart from the verb on the Choose Folder button.
- **Attribution hook:** blocks any shell command that combines a commit with the words it screens for, including the name of the project instructions file. Keep those words out of commit messages and out of the same command line.
- **Release steps, Sparkle, Cloudflare, server notes:** unchanged; see `CLAUDE.md`, Release section.
