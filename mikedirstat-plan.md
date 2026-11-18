# MikeDirStat Planning Document

## Summary

MikeDirStat is a native macOS disk usage analyzer modeled on [WinDirStat](https://windirstat.net/): pick a folder or volume, scan it, and explore the result through three linked views (a directory tree, a cushion-shaded treemap, and a file type list). v1 is written from scratch in Swift, with a SwiftUI shell hosting AppKit views where SwiftUI cannot scale.

**Key objectives**

- Scan a folder or volume in parallel, with a tree that fills in while the scan runs, live progress, and a Stop that keeps the partial results. Report sizes that match what is really on disk (allocated size, hard links counted once, symlinks not followed, APFS clones flagged and sparse files handled).
- Stay responsive at millions of nodes: tree expansion, treemap redraw, zoom, and selection sync must all feel instant.
- Feel like a real Mac app: native controls, Quick Look, Finder integration, Move to Trash with Undo, light and dark mode, sensible keyboard shortcuts.

**Critical success factors**

- The two big risks are retired by prototypes **before** feature work starts: treemap rendering speed at millions of nodes, and allocated-size accuracy on APFS.
- Size totals on a controlled APFS fixture volume match ground truth exactly (see [Milestone 2](#milestone-2-spike-apfs-size-accuracy)).
- Every number that understates reality is visibly marked: partial scans, inaccessible folders, approximate sizes on other filesystems.
- Verification is incremental: every feature group is followed by a testing milestone before the next group starts.

**Defaults applied by the planning skill** (override any of these): incremental testing milestones; automated tests preferred; hands-on sign-off for UI; screenshot review used once only (spike review, 2 images); Playwright not applicable; no database, so no schema review milestone; LymeStack mode not applied.

### Milestone Progress Tracker

| Milestone | Model | Status | Duration (min) | Notes |
|-----------|-------|--------|----------------|-------|
| [1. Project Foundation](#milestone-1-project-foundation) | Sonnet | ✅ Complete | 7 | Repo at `~/git/mikedirstat`, package, app bundle scripts |
| [2. Spike: APFS Size Accuracy](#milestone-2-spike-apfs-size-accuracy) | Opus | ✅ Complete | 69 | Risk prototype, parallel with 3. 3 manual checks left for the user (findings §8, §10) | |
| [3. Spike: Treemap Rendering at Scale](#milestone-3-spike-treemap-rendering-at-scale) | Opus | ✅ Complete | 29 | Risk prototype, parallel with 2 |
| [4. Spike Review and Architecture Lock](#milestone-4-spike-review-and-architecture-lock) | Opus | ✅ Complete | 296 | **User gate**, go/no-go. Duration includes a long idle wait on a benchmark | |
| [5. Core Model and Parallel Scanner](#milestone-5-core-model-and-parallel-scanner) | Opus | ✅ Complete | 33 | Progressive store, soft delete, largest milestone |
| [6. Testing: Scanner Correctness and Performance](#milestone-6-testing-scanner-correctness-and-performance) | Sonnet | ✅ Complete | 32 | Unit + integration |
| [7. App Shell, Pick and Scan, Full Disk Access](#milestone-7-app-shell-pick-and-scan-full-disk-access) | Opus | ✅ Complete | 27 | UI, freezes the pane contracts |
| [8. Directory Tree](#milestone-8-directory-tree) | Opus | ✅ Complete | 21 | UI, NSOutlineView, live during a scan |
| [9. Testing: Shell and Tree](#milestone-9-testing-shell-and-tree) | Sonnet | ✅ Complete | 19 | Unit + hands-on. Gate bypassed; 5 checks need a person |
| [10. Treemap View](#milestone-10-treemap-view) | Opus | ✅ Complete | 24 | UI, zoom and breadcrumb |
| [11. Extension List](#milestone-11-extension-list) | Opus | ✅ Complete | 11 | UI |
| [12. Testing: Treemap and Extension List](#milestone-12-testing-treemap-and-extension-list) | Sonnet | ✅ Complete | 26 | Unit + hands-on. Gate bypassed; window drag needs a person |
| [13. File Actions](#milestone-13-file-actions) | Opus | ✅ Complete | 27 | UI + model mutation, Trash with Undo |
| [14. Testing: Actions and End-to-End Correctness](#milestone-14-testing-actions-and-end-to-end-correctness) | Sonnet | ✅ Complete | 25 | Unit + hands-on. Gate bypassed; Put Back needs a person. Incident: real `~/.lmstudio` trashed and restored |
| [15. Polish, Performance and Accessibility](#milestone-15-polish-performance-and-accessibility) | Opus | ✅ Complete | 93 | Icon, About, Settings, scale-up zoom, AX fix for huge trees, 76.5 B/node. Reduce Motion, Increase Contrast and VoiceOver speech need a person |
| [16. Build and Release Pipeline](#milestone-16-build-and-release-pipeline) | Sonnet | ✅ Complete | 45 | Local sign and notarize, publish scripts (dry run), CI tests only |
| [16A. Sparkle Auto-Update](#milestone-16a-sparkle-auto-update) | Opus | ✅ Complete | 32 | Sparkle 2.10.1, own key (`mikedirstat`), XPC services removed, local N to N+1 and adversarial cases pass. Key backup is a user step |
| [17. Final Regression and Release Candidate](#milestone-17-final-regression-and-release-candidate) | Sonnet | ⬜ Not Started | — | Full pass, **user gate**, publish on the user's go |

Status values: ⬜ Not Started / 🔄 In Progress / ✅ Complete. Record actual minutes in Duration when a milestone completes.

## Table of Contents

- [Summary](#summary)
- [Decisions Already Made](#decisions-already-made)
- [Architecture Overview](#architecture-overview)
- [Worker Rules](#worker-rules)
- [Milestone 1: Project Foundation](#milestone-1-project-foundation)
- [Milestone 2: Spike: APFS Size Accuracy](#milestone-2-spike-apfs-size-accuracy)
- [Milestone 3: Spike: Treemap Rendering at Scale](#milestone-3-spike-treemap-rendering-at-scale)
- [Milestone 4: Spike Review and Architecture Lock](#milestone-4-spike-review-and-architecture-lock)
- [Milestone 5: Core Model and Parallel Scanner](#milestone-5-core-model-and-parallel-scanner)
- [Milestone 6: Testing: Scanner Correctness and Performance](#milestone-6-testing-scanner-correctness-and-performance)
- [Milestone 7: App Shell, Pick and Scan, Full Disk Access](#milestone-7-app-shell-pick-and-scan-full-disk-access)
- [Milestone 8: Directory Tree](#milestone-8-directory-tree)
- [Milestone 9: Testing: Shell and Tree](#milestone-9-testing-shell-and-tree)
- [Milestone 10: Treemap View](#milestone-10-treemap-view)
- [Milestone 11: Extension List](#milestone-11-extension-list)
- [Milestone 12: Testing: Treemap and Extension List](#milestone-12-testing-treemap-and-extension-list)
- [Milestone 13: File Actions](#milestone-13-file-actions)
- [Milestone 14: Testing: Actions and End-to-End Correctness](#milestone-14-testing-actions-and-end-to-end-correctness)
- [Milestone 15: Polish, Performance and Accessibility](#milestone-15-polish-performance-and-accessibility)
- [Milestone 16: Build and Release Pipeline](#milestone-16-build-and-release-pipeline)
- [Milestone 16A: Sparkle Auto-Update](#milestone-16a-sparkle-auto-update)
- [Milestone 17: Final Regression and Release Candidate](#milestone-17-final-regression-and-release-candidate)
- [Post-MVP Backlog](#post-mvp-backlog)
- [Open Questions / Assumptions](#open-questions--assumptions)
- [Parallel Development Recommendations](#parallel-development-recommendations)
- [Gap-Filling Prompt Requirements](#gap-filling-prompt-requirements)
- [Progress Log / Notes](#progress-log--notes)

## Decisions Already Made

These are settled. Workers must not reopen them.

- **From scratch.** No fork of `github.com/michaelstromberg/macdirstat` (about 67KB of Rust/egui, abandoned, non-native feel, too thin to salvage). The local clone at `~/git/macdirstat` is that project and is unrelated to this repo.
- **Native Swift.** SwiftUI shell plus AppKit `NSOutlineView` for the tree (SwiftUI tree views bog down at millions of nodes).
- **Treemap** drawn with Core Graphics (CPU cushion rasterizer into a `CGImage`), locked in [Milestone 4](#milestone-4-spike-review-and-architecture-lock). The Metal spike renderer stays in the repo, unwired, as the fallback.
- **Scanner** uses `getattrlistbulk` with descriptor-relative opens on a pool of dedicated threads (min(8, performance cores)), locked in [Milestone 4](#milestone-4-spike-review-and-architecture-lock).
- **No Rust, no cross-platform engine** in v1. The hard part is the native UI.
- **Branches:** development on `develop`, `main` reserved for releases. No feature branches.

**Decided in the planning interview (2026-11-17)**

- **Repo:** lives at `~/git/mikedirstat`. The GitHub repo is `mikedirstat`, private, created only on the user's say-so.
- **Bundle ID:** `com.interappdev.mikedirstat` (the pattern used by `~/git/mikedown`).
- **Deployment target:** macOS 15 and later, universal binary.
- **Signing and release:** signed and notarized locally by a script, the same way mikedown does it. GitHub Actions only builds and runs tests.
- **Distribution:** the signed DMG is published to the user's own server (`iadev-2025`, the box that also hosts the licensing server) through a LymeDeploy downloads project, the way MikeDown, LymeScribe and Mac Resource Monitor publish. Details in [Milestone 16](#milestone-16-build-and-release-pipeline).
- **Scan lifecycle:** the tree fills in progressively, the treemap is drawn when the scan ends, and stopping a scan keeps the partial results.
- **Treemap zoom is in v1:** double-click to zoom in, breadcrumb to zoom back out.
- **Move to Trash:** no confirmation dialog, with Undo (Command-Z).
- **Size units:** decimal by default, with a setting to switch to binary.

**MVP scope (v1)**

1. Pick and scan: folder or volume, parallel scan, a tree that fills in live, progress in the treemap pane, Stop that keeps partial results (clearly marked), graceful Full Disk Access handling.
2. Directory tree: `NSOutlineView` with Name, Size, % of parent (with bar), item count, modified date; sorted by size; lazy expansion; usable while the scan is still running.
3. Treemap: squarified, cushion-shaded, colored by file type; drawn at the end of the scan; selection syncs both ways with the tree; double-click zoom with a breadcrumb bar.
4. Extension list: bytes, count, color legend per type; clicking a type highlights it in the treemap.
5. Actions: Reveal in Finder, Quick Look (spacebar), Move to Trash with Undo and Redo (totals update), Copy Path, zoom commands.
6. Correctness: hard links deduped, symlinks not followed, allocated size rather than logical size, cloud-only files never downloaded.
7. Settings: decimal or binary size units, applied live everywhere.

[Return to Top](#mikedirstat-planning-document)

## Architecture Overview

Locked at [Milestone 4](#milestone-4-spike-review-and-architecture-lock). Details and rationale: `architecture-decisions.md`.

**Package layout** (SwiftPM only, no Xcode project, same pattern as `~/git/mac-resource-monitor`)

```
mikedirstat/
  Package.swift
  Sources/
    DirStatCore/     scanner, tree store, extension stats, treemap layout, cushion renderer (no AppKit/SwiftUI)
    DirStatUI/       SwiftUI shell, AppKit outline view, treemap view, view models, actions
    MikeDirStat/     thin executable: @main, Info.plist, entitlements, resources
    mds/             CLI harness: scan, bench, render, synth (spikes, benchmarks, CI)
  Tests/
    DirStatCoreTests/
    DirStatUITests/
  scripts/           make-app.sh, run.sh, make-fixtures.sh, make-dmg.sh, stage-release.sh, pack-for-lymedeploy.sh, verify-published.sh
  deploy/            deploy.yaml (LymeDeploy project), web.config
  website/           index.html (download page)
```

**Data flow**

1. `Scanner` walks the root with a bounded pool of workers, one directory per unit of work. Workers are dedicated threads, min(8, performance cores) and at least 2, never all cores, with Swift concurrency used only for orchestration. Each completed directory listing is handed over as one batch on a bounded queue (workers block when it is full). Progress comes from atomic counters sampled by the UI on a timer.
2. Results land in `FileTree`, a compact array-backed store (integer node IDs, names in a shared UTF-8 arena, no per-node Swift objects). A node's ID is assigned when it is appended and never changes. Each directory's direct children are appended as one contiguous block when its listing completes, so child ranges are contiguous without a renumber pass.
3. During a scan the main actor owns the store. It drains the queue on the progress timer inside a time budget (about 8 ms per tick, raised while a backlog exists) and adds each block's bytes and counts to every ancestor, so the tree shows live sizes. Live sizes are provisional until finalize.
4. Finalize runs when the scan completes or ends early. It settles hard link owners, builds the `sizeOrder` permutation (one 32-bit entry per node, grouped by parent, giving size-descending child order without moving nodes), builds `ExtensionStats`, freezes the color palette, and triggers the first treemap render.
5. `AppState` (`@Observable`, main actor) owns the tree, the scan state and the single `SelectionModel` (selected node, highlighted extension, zoom root). All three panes read and write selection and zoom only through `SelectionModel`.
6. After finalize the store is read-only except through a mutation gate: a mutation cancels any in-flight layout or render and waits for it to stop, mutates on the main actor, bumps a generation number, and starts a new layout. Results from an older generation are discarded. Move to Trash is a soft delete (the subtree root becomes a tombstone and its totals are subtracted from the ancestors), which is what makes Undo exact and cheap.
7. The outline view creates lightweight item wrappers only for rows that have been expanded. The treemap lays out from the zoom root off the main thread, culls sub-pixel rectangles, rasterizes once, and draws selection and highlight as overlays so they never trigger a re-raster.

**Performance budgets** (5M nodes, locked at Milestone 4 from measured values with about 5x headroom for a base M-series Mac)

| Area | Budget |
|------|--------|
| Scan throughput | At least 2x `du -sk` on the same tree, warm cache, default worker count (measured 4.4x) |
| Memory | 104 bytes per node peak during a scan, 80 after finalize |
| Main actor merge while scanning | About 8 ms per timer tick, no visible stall |
| Stop | Returns within 200 ms |
| Finalize, including the first treemap render | 250 ms or less |
| Treemap full layout + render (about 3000 x 1600 px) | 50 ms or less |
| Treemap zoom render, resize settle | 50 ms or less |
| Treemap selection or highlight change | 16 ms or less (overlay only, for items already laid out) |
| Exact rectangle lookup for an undrawn item | 16 ms or less |
| Treemap hit test | 1 ms or less |
| Tree: expand a folder with 100k children | 200 ms or less |

[Return to Top](#mikedirstat-planning-document)

## Worker Rules

These apply to every milestone.

- **Complete ALL items** in the assigned milestone. Do not skip items because they seem lower priority or slightly out of scope. If you believe an item should be removed or deferred, say so in your summary for the orchestrator to decide, but still attempt it unless it is truly blocked.
- Work directly on `develop`. Never create feature branches. Commit completed work without asking. **Never push** without the user's say-so.
- No AI attribution of any kind in commit messages, trailers, PR text, or tags.
- When several workers share the working tree, stage only your own paths (`git add <paths>`), never `git add -A`.
- `Package.swift` and `Sources/DirStatUI/AppState.swift` are single-writer files. If you must change one while another worker is active, flag it in your summary instead of editing.
- Toolchain floor: `swift-tools-version` is 6.0. Use no language or standard library feature newer than what the CI image compiles, even though the local toolchain is newer.
- Tags such as (P1-08) or (P2-03) on a checklist item point at the matching entry in `mikedirstat-edge-cases.md` in the repo root. Read that entry when you need the reasoning behind an item. Do not edit that file.
- Working docs (spike findings, notes) go in the repo root with lowercase-hyphenated names. Never move or rename `CLAUDE.md`, `RESUME.md`, `BACKLOG.md`.
- Leave `ZOMBIE`-prefixed commented code alone.
- In markdown, put blank lines around lists and escape dollar signs as `\$`.
- Never contact the download server or run a live `lymedeploy` command unless the milestone item says the user has approved it.
- Finish by committing, then writing `.orchestrator/worker-summary-[milestone-slug].md`, then prompting the user to close or clear the context.

[Return to Top](#mikedirstat-planning-document)

## Milestone 1: Project Foundation

**Recommended model:** Sonnet. **Depends on:** nothing. **Blocks:** everything.

Stand up the repo and a buildable, launchable empty app so every later milestone has a place to put code and a way to run it.

- [x] Precondition: the project folder is `/Users/michaeljosephwork/git/mikedirstat` (the user moves it there from the Desktop before this milestone). If the working directory is anywhere else, stop and tell the user. Do not move it yourself, and do not touch `~/git/macdirstat`, which is a different project. (P1-56)
- [x] `git init -b develop` in `/Users/michaeljosephwork/git/mikedirstat`; create `main` from the first commit; no remote and no push.
- [x] Add `.gitignore` covering `.build/`, `build/`, `dist/`, `.swiftpm/`, `.DS_Store`, `.orchestrator/`, `.claude/settings.local.json`.
- [x] Create `Package.swift` with `swift-tools-version: 6.0`, Swift 6 language mode, strict concurrency and `platforms: [.macOS(.v15)]`, declaring **all** targets up front so later milestones do not need to edit it: `DirStatCore`, `DirStatUI`, `MikeDirStat`, `mds`, `DirStatCoreTests`, `DirStatUITests`. (P1-59, P2-18)
- [x] Add a placeholder source file and one passing test per target so `swift build` and `swift test` are green.
- [x] Add `Sources/MikeDirStat/Info.plist` (bundle ID `com.interappdev.mikedirstat`, version 0.1.0, minimum system version 15.0) and `MikeDirStat.entitlements` (hardened runtime, not sandboxed).
- [x] Write `scripts/make-app.sh`: builds and assembles `build/MikeDirStat.app` and signs it with a **stable** identity. The identity is `SIGN_ID` if set, otherwise the first `Developer ID Application` identity found in the keychain (the same discovery `~/git/mikedown/packages/desktop/deploy/build-mac.sh` uses). A stable signature matters because macOS drops the Full Disk Access grant when the code signature changes, and using the Developer ID for dev builds lets dev and release builds share one grant. (P1-36)
- [x] If no identity is found, `make-app.sh` falls back to ad hoc signing with a printed warning **and** switches the bundle ID to `com.interappdev.mikedirstat.dev`, so an unstable signature never disturbs the release build's grant or preferences. The script always prints the identity and bundle ID it used. (P1-36, P2-17)
- [x] Write `scripts/run.sh`: runs `make-app.sh`, then `open build/MikeDirStat.app`.
- [x] Minimal SwiftUI `App` with one empty window titled MikeDirStat that launches from `./scripts/run.sh`.
- [x] `mds` CLI skeleton with `swift-argument-parser` subcommands stubbed: `scan`, `bench`, `render`, `synth`.
- [x] Create project `CLAUDE.md`: build and run commands, the layout above, the toolchain floor rule, and the applicable global rules (branching, no AI attribution, commit without asking but never push, working files in root, lowercase-hyphenated doc names, markdown rules, testing philosophy, ZOMBIE blocks). Skip the .NET and SQL rules.
- [x] Create `BACKLOG.md` seeded from the [Post-MVP Backlog](#post-mvp-backlog), and a short `README.md`.
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 2: Spike: APFS Size Accuracy

**Recommended model:** Opus. **Depends on:** 1. **Parallel with:** 3. **Code lives in:** `Sources/DirStatCore/Scan/`, `Sources/mds/`, `scripts/make-fixtures.sh`.

Risk prototype. Answer one question with evidence: which API and which size definition give totals that match what is really on disk? Throwaway-quality code is fine, the findings are the deliverable.

- [x] Write `scripts/make-fixtures.sh`: creates a small APFS disk image with `hdiutil`, mounts it at `/Volumes/MDSFixture`, and populates it with known cases: plain files, a sparse file, APFS clones (`cp -c`) including one clone later partially modified, hard links (2 and 3 links, across directories), symlinks to a file and to a directory (including a loop), an HFS-compressed file (`ditto --hfsCompression`), a file with a large extended attribute, a file with a resource fork, an empty directory, a deep path beyond `PATH_MAX`, an unreadable directory (`chmod 000`, skipped when running as root), and names with odd Unicode.
- [x] Extend the fixture with a nested mount (a second small image mounted on a folder inside the fixture) and a separate small exFAT image for the non-APFS fallback. (P1-38, P1-39)
- [x] Fixture mounting rules: the fixed name `/Volumes/MDSFixture` is reserved for the hands-on script. The script can also attach a copy at a caller-supplied temporary mount point with `-nobrowse` for automated tests, and `./scripts/make-fixtures.sh --clean` detaches any leftovers. (P1-60)
- [x] Record ground truth for the fixture: the volume's used-block delta from `statfs` before and after population, plus `du -sk` and `stat -f %b` per case. Print it with `./scripts/make-fixtures.sh --expected`.
- [x] Prototype scanner A: `getattrlistbulk` requesting name, object type, file ID, device ID, link count, modification time, allocated size, logical size, error status, directory mount status, and the extended attributes for private size and clone ID. Verify which option flags are required to get them.
- [x] Prototype scanner B: `FileManager` enumeration with prefetched `URLResourceKey`s (`totalFileAllocatedSizeKey`, `fileAllocatedSizeKey`, `isRegularFileKey`, `isSymbolicLinkKey`, `linkCountKey`, `fileResourceIdentifierKey`, `contentModificationDateKey`, `mayShareFileContentKey`).
- [x] Compare A and B on the fixture for **accuracy** against ground truth, case by case.
- [x] Compare A and B for **speed** (single-threaded and parallel) on the fixture, on `/Applications`, and on the user's home folder. Report entries per second and wall time against `du -sk`.
- [x] Decide the **clone policy** with evidence. Options: (a) plain allocated size per file, matching `du`, accepting that clone families are over-counted; (b) clone-aware, charging shared blocks once per clone family and private blocks to each member. Test whether clone ID and private size are reliable and cheap enough in bulk for (b). If (b), shared blocks must be able to move to a surviving family member when one member is trashed. (P1-28)
- [x] Decide the **hard link policy**: dedupe key (device ID + file ID), and a deterministic rule for which path owns the bytes so rescans are stable. The rule must be evaluable over any subset of a file's links (only the links seen in the scan, minus trashed ones), because it is run again after every trash and undo. (P1-28, P2-10)
- [x] Decide the **volume boundary policy**: how to scan the startup volume without double-counting (firmlinks, `/System/Volumes/Data`, the sealed system snapshot) and without wandering into other mounts (`/Volumes/*`, network shares, `/dev`). Test mount point detection with the directory mount-status attribute, with a device ID comparison as fallback and the Data volume firmlinks as the allowed exception for `/`. Use the nested mount in the fixture. (P1-39)
- [ ] Verify that scanning does **not** download iCloud dataless files or folders. Test the per-thread I/O policy (`setiopolicy_np` with `IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES`): listing a cloud-only folder must fail fast instead of fetching. Verify with the network off and by watching for file provider activity, and repeat for a provider under `~/Library/CloudStorage` if one is present. Report how to detect and label dataless files and cloud-only folders (they show their on-disk size, typically zero). (P1-46)
- [x] Verify the errno split for unreadable folders: `EPERM` for privacy protection (no Full Disk Access) against `EACCES` for POSIX permissions (other users' homes, root-only folders). The UI depends on telling them apart. (P1-33)
- [x] Non-APFS and network roots: on the exFAT image (and a network share if one is at hand), report which attributes each entry actually returns. Where allocated size is missing, test the fallback of logical size rounded up to the volume block size. (P1-38)
- [x] Measure parallel scaling: throughput at 1, 2, 4, 8 and all-core workers on internal SSD. Start from the hypothesis that dedicated scanner threads are required (blocking system calls, thread-scoped I/O policy, and abandoning a stuck worker are all awkward on the cooperative pool) and try to disprove it. (P2-08)
- [x] Write findings to `/Users/michaeljosephwork/git/mikedirstat/spike-apfs-sizes-findings.md`: a results table per fixture case, the speed table, and a one-paragraph recommendation for each decision above.
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 3: Spike: Treemap Rendering at Scale

**Recommended model:** Opus. **Depends on:** 1. **Parallel with:** 2. **Code lives in:** `Sources/DirStatCore/Treemap/`, `Sources/DirStatCore/Model/`, `Sources/mds/`.

Risk prototype. Answer: can a squarified, cushion-shaded treemap of a multi-million node tree redraw fast enough, and with which renderer?

- [x] `mds synth`: generate synthetic trees of 1M, 5M and 10M nodes with realistic shape (heavy-tailed file sizes, mixed depth, a few folders with 100k+ children, about 200 distinct extensions). Deterministic from a seed.
- [x] Prototype the compact `FileTree` store well enough to hold the synthetic trees: integer IDs assigned at append and never changed, a name arena, and each directory's children appended as one contiguous block in arrival order (not sorted). Report bytes per node. (P1-01)
- [x] Prototype the `sizeOrder` permutation: one 32-bit entry per node, grouped by parent, sorted by size descending, built in parallel. Report its build time and confirm the extra 4 bytes per node. (P2-01)
- [x] Implement squarified layout (Bruls, Huizing, van Wijk) over the store, reading child order from `sizeOrder` instead of assuming the children are physically pre-sorted. (P2-01)
- [x] Implement sub-pixel culling: stop descending when a rectangle falls below a pixel threshold, and report how many leaf rectangles are actually drawn at each tree size. This is the key lever, since drawn rectangles are bounded by pixels, not by node count.
- [x] Implement cushion shading (van Wijk and van de Wetering, the WinDirStat look): per-leaf parabolic surface coefficients accumulated down the hierarchy, diffuse lighting from a fixed light direction.
- [x] Renderer A (Core Graphics path): rasterize cushions on the CPU into a bitmap in parallel tiles, present as a `CGImage` layer.
- [x] Renderer B (Metal): instanced quads with the cushion evaluated in the fragment shader. Note that `swift build` does not compile `.metal` files, so compile the shader from source at runtime or precompile it in a script, and report which.
- [x] `mds bench`: time layout and render separately for both renderers at 1M, 5M, 10M nodes and at 1500 x 800, 3000 x 1600 and 5000 x 2800 pixels. Report median and worst of 20 runs.
- [x] Bench the zoom cases, since zoom is in v1: layout and render rooted at a subfolder, and the on-demand lookup of one node's exact rectangle by walking the layout along its path (including through a folder with 100k+ children). (P1-18, P2-12)
- [x] Prototype hit testing (point to node) and measure it. Prototype highlighting all leaves of one extension as an overlay, and measure it.
- [x] Prototype live-resize behavior: scale the stale image during the drag, re-render on settle. Measure settle latency.
- [x] `mds render`: write offscreen PNGs so the look can be judged without an app. Produce exactly these two files from the same 5M synthetic tree at 3000 x 1600: `/Users/michaeljosephwork/git/mikedirstat/.orchestrator/mikedirstat/screenshots/spike-treemap-coregraphics.png` and `/Users/michaeljosephwork/git/mikedirstat/.orchestrator/mikedirstat/screenshots/spike-treemap-metal.png`. If a renderer cannot legitimately produce its image, skip the file and report that. Do not fake one.
- [x] Write findings to `/Users/michaeljosephwork/git/mikedirstat/spike-treemap-rendering-findings.md`: benchmark tables, bytes per node, drawn-rectangle counts, and a recommendation (renderer, culling threshold, whether the budgets in [Architecture Overview](#architecture-overview) hold).
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 4: Spike Review and Architecture Lock

**Recommended model:** Opus. **Depends on:** 2, 3. **Blocks:** 5 onward. **Testing modes:** document review + screenshot review (2 images). **This is a user gate.**

Turn spike evidence into locked decisions before any production code is written. This is the one place screenshot review is used, because the cushion look is a deliverable and there is no app to open yet.

- [x] Read both findings docs and check each claim against the benchmark output (rerun `mds bench` and `./scripts/make-fixtures.sh --expected` rather than trusting the write-ups).
- [x] Write `/Users/michaeljosephwork/git/mikedirstat/architecture-decisions.md` recording, each with a one-line rationale: scanner API; size definition and clone policy; hard link ownership rule (stated so it works over a subset of links); volume boundary policy and mount point detection; dataless file handling and the I/O policy; the errno split for inaccessible folders; the non-APFS size fallback; concurrency model (dedicated scanner threads unless Milestone 2 disproved it, worker count); `FileTree` layout (stable IDs, block-appended children, `sizeOrder`, tombstones) and measured bytes per node; treemap renderer; culling threshold; final performance budgets. (P1-01, P1-28, P2-01, P2-08)
- [x] If any budget in [Architecture Overview](#architecture-overview) is missed, propose a specific mitigation (for example progressive rendering, level-of-detail, or a lower node cap) or a revised budget, and say which later milestones change.
- [x] Update this plan where the decisions change milestone content, and note the change in the [Progress Log](#progress-log--notes).
- [x] **Pause for user sign-off.** The orchestrator hands the user these absolute paths and waits:
  - `/Users/michaeljosephwork/git/mikedirstat/architecture-decisions.md`
  - `/Users/michaeljosephwork/git/mikedirstat/spike-apfs-sizes-findings.md`
  - `/Users/michaeljosephwork/git/mikedirstat/spike-treemap-rendering-findings.md`
  - `/Users/michaeljosephwork/git/mikedirstat/.orchestrator/mikedirstat/screenshots/spike-treemap-coregraphics.png`
  - `/Users/michaeljosephwork/git/mikedirstat/.orchestrator/mikedirstat/screenshots/spike-treemap-metal.png`
- [x] The user answers three questions: is the cushion look right, is the clone policy acceptable, go or no-go. Record the answers in the Progress Log. Do not dispatch Milestone 5 before approval.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 5: Core Model and Parallel Scanner

**Recommended model:** Opus. **Depends on:** 4. **Code lives in:** `Sources/DirStatCore/Model/`, `Sources/DirStatCore/Scan/`.

Production versions of the store and scanner, built on the locked decisions. Promote spike code only where it meets production quality; otherwise rewrite. This is the largest milestone in the plan; the items are grouped so nothing is lost.

**Store**

- [x] `FileTree`: compact store with per-node parent, child range, name reference, allocated size, logical size, item count, modification time, extension ID and flags (directory, symlink, hard link, clone, dataless, inaccessible with its cause, package, mount point, incomplete, contains incomplete, tombstone).
- [x] Columns live in large virtual reservations (`mmap`, committed on first touch), so appending never reallocates or copies and indexing stays flat. Directory state and the pending counter go in a directory-only side table. (P1-01)
- [x] Stable IDs: a node's ID is assigned when it is appended and never changes. Each directory's direct children are appended as one contiguous block when its listing completes. There is no renumber pass, so selection, expansion state and outline wrappers survive from scanning into loaded. (P1-01)
- [x] Directory states: `pending` (found, not listed), `listed` (children known, descendants still scanning), `complete`. A folder never appears with only some of its children. A per-directory pending-descendant counter is rolled up with the sizes; the scan is done when the root's counter reaches zero. (P1-03)
- [x] Ownership during a scan: the main actor owns the store. Workers push completed directory batches onto a bounded handoff queue and block when it is full. The main actor drains it on the progress timer with a time budget per tick (about 8 ms), taking as many batches as fit and raising the budget while a backlog exists. (P1-01, P2-03)
- [x] Live roll-up: when a block is merged, its direct-file bytes and counts are added to every ancestor (cost is depth per directory, not per file). Live sizes are provisional until finalize. (P1-02)
- [x] Path reconstruction from a node ID, and node lookup from a path.
- [x] Lazily sorted child views per directory (size, name, item count, modified; ascending and descending), cached, and refreshable while sizes are still changing during a scan.

**Scanner**

- [x] `Scanner` with the locked API and concurrency model: bounded worker pool, one directory per unit of work, per-worker buffers handed over at directory granularity, and descriptor-relative opens with no-follow and directory-only flags so deep paths work and nothing is ever followed. Locked API: `getattrlistbulk` with options `FSOPT_ATTR_CMN_EXTENDED` only (never `FSOPT_PACK_INVAL_ATTRS` or `FSOPT_RETURN_REALDEV`), entries parsed by the returned-attributes mask, no private size or clone ID requested. (P1-48)
- [x] Scanner threads turn off dataless materialization with the per-thread I/O policy, so a scan never downloads anything. A cloud-only folder becomes a flagged, zero-size, non-expandable node. `EDEADLK` from open, listing or read means cloud-only, not downloaded. (P1-46)
- [x] Progress: lock-free counters (items, bytes, directories, errors by cause, changed during scan) plus current path, readable from the main actor at any time.
- [x] Cancellation: checked between directories and returns within 200 ms with no open descriptors left behind. A worker stuck in a system call (a consent prompt, a dead network mount) is abandoned: its late result is dropped using a scan generation token, its thread exits when the call returns, and a new scan gets a fresh pool. This is the one exception to "leaves no running tasks". (P1-34, P2-08)
- [x] Correctness rules from [Milestone 4](#milestone-4-spike-review-and-architecture-lock): allocated size, hard link dedupe with the deterministic owner rule, symlinks recorded but never followed, clone policy (a): plain allocated size, clones flagged from the extended flags only, volume boundary policy, dataless items never materialized.
- [x] Mount points found inside the scan root become flagged, zero-size, non-expandable nodes and are never entered. The Data volume firmlinks are the allowed exception when the root is `/`. (P1-39)
- [x] An explicitly chosen network or non-APFS root is allowed. The scanner checks which attributes each entry actually returned; where allocated size is missing it falls back to logical size rounded up to the volume block size and sets a "sizes approximate" flag on the result. Hard link and clone logic simply do not trigger where the filesystem has neither. (P1-38)
- [x] Root handling: a symlink chosen as the root is resolved once and the resolved path is recorded; a file is rejected as a root; a package is scanned like a folder. (P1-51)
- [x] Inaccessible folders become flagged nodes, are counted, and are never fatal. The cause is recorded per node and counted separately: `EPERM` (privacy protection) or `EACCES` (POSIX permissions). The scan result carries both counts. `EINTR` is retried up to 3 times before a folder is classified. (P1-33)
- [x] An entry that vanishes between listing and descending is dropped silently and counted in a separate "changed during scan" figure. It is not an inaccessible item and does not become a node. An entry swapped for a symlink or a file mid-scan is treated as vanished and never followed. (P1-48)
- [x] Ended early: Stop, an unmount of the root volume (watch for the notification), and a root that became unreachable (re-check after a burst of errors) all take one path that carries a reason. Directories still `pending` or mid-listing are flagged `incomplete` (a half-read listing is discarded) and their ancestors get `containsIncomplete`. Finalize still runs on what exists. (P1-08, P1-41)
- [x] Hold a `ProcessInfo` activity (user initiated, idle system sleep disabled) from scan start through finalize so a long scan is not throttled by App Nap or put to sleep. (P1-12)
- [x] No descriptors stay open after a scan ends, so the app never blocks an eject. (P1-43)

**Finalize and statistics**

- [x] Finalize pass, for complete and partial scans alike: settle hard link owners, build `sizeOrder` in parallel, build `ExtensionStats`, assign the palette. No renumbering. Budget: 250 ms at 5M nodes. Subtotals may shift slightly at finalize; the root total does not. (P1-02, P2-01, P2-09)
- [x] The hard link group table outlives the scan. The owner rule is evaluated over the links that were seen and are not tombstoned, and the store can tell when a file's link count exceeds the links seen in the scan. (P1-28, P2-10)
- [x] `ExtensionStats`: per-extension bytes and file count. An extension is the text after the last dot, lowercased, if it is 1 to 16 characters, contains at least one letter and has no whitespace; otherwise the file goes in `(no extension)`. A name that starts with a dot and has no other dot has no extension. `archive.tar.gz` counts as `gz`. (P1-53)
- [x] Palette slots (the top extensions by bytes) are assigned at finalize and frozen for the life of the loaded tree, even if later mutations change the ranking. (P1-55)

**Mutation**

- [x] Detach and reattach API (soft delete) for later milestones: detaching marks the subtree's root as a tombstone and subtracts its totals from every ancestor and from the extension stats; the nodes stay in the store. Reattach clears the tombstone and adds the totals back. Cost is proportional to depth plus subtree size. Memory is reclaimed only by a new scan. (P1-20)
- [x] After a detach or reattach, re-run the hard link owner rule for the affected groups, and re-sort only the sibling groups along the ancestor chain in `sizeOrder`. (P1-28, P2-01)
- [x] Every consumer in the core skips tombstones: child counts, sorted child views, `sizeOrder`, path lookup, extension stats, item counts. (P2-04)
- [x] Mutation gate: after finalize the store is read-only except through a gate that cancels in-flight readers (layout, render) and waits for them to stop, mutates on the main actor, and bumps a generation number. Readers check cancellation often and results from an older generation are discarded. (P2-02)

**Harness**

- [x] `mds scan <path>` prints totals, top extensions, throughput, finalize time and peak memory, using the production scanner.
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 6: Testing: Scanner Correctness and Performance

**Recommended model:** Sonnet. **Depends on:** 5. **Parallel with:** 7. **Testing modes:** unit + integration (automated only, no human gate).

- [x] Integration test against the fixture image: root total equals the ground truth from `./scripts/make-fixtures.sh --expected`. Tests attach their own copy at a temporary mount point with `-nobrowse` and detach it in teardown even on failure; they never use the fixed `/Volumes/MDSFixture` name. Skip with a clear message if `hdiutil` is unavailable. (P1-60)
- [x] One test per fixture case: sparse file, clone family and modified clone counted at plain allocated size (equal to `du`) and flagged as clones, each hard link group counted once with a stable owner, symlink to file, symlink to directory, symlink loop does not hang, compressed file, extended attribute, resource fork, empty directory, deep path, unreadable directory flagged as `EACCES` and not fatal (skipped as root), Unicode names round-trip.
- [x] Nested mount: appears as a flagged, zero-size node and is never entered. exFAT image: sizes fall back to rounded logical size and the result carries the approximate flag. (P1-38, P1-39)
- [x] Cloud-only folder handling, unit-tested with an injected listing failure (a real dataless folder cannot be built in a fixture): the folder becomes a flagged, zero-size, non-expandable node. (P1-46)
- [x] Churn: delete and replace entries in a temporary directory while it is being scanned. Vanished entries are dropped and counted as changed, never as inaccessible, and a directory swapped for a symlink is not followed. (P1-48)
- [x] Unit tests for `FileTree`: IDs never change after append, child ranges are contiguous with no renumber, directory states and the pending counter reach zero exactly when the scan is done, the live roll-up equals a fresh roll-up after every merge step, path reconstruction, sorted child views in all orders, `sizeOrder` matches a sort of every sibling group. (P1-01, P1-02, P1-03, P2-01)
- [x] Unit tests for detach and reattach: ancestor totals, item counts and extension stats are correct after each, a round trip restores the exact prior state, detaching a hard link owner moves ownership to a surviving link and reattaching returns it, and every accessor skips tombstones. (P1-20, P1-28, P2-04)
- [x] Unit tests for `ExtensionStats`: case folding, no-extension bucket, dotfiles, multi-dot names, the 16 character limit, digit-only and whitespace suffixes. (P1-53)
- [x] Cancellation test: cancel mid-scan on a 1M synthetic directory tree. Assert return within 200 ms, on the returned state and on open descriptors, not on thread count. A simulated blocked worker is abandoned and its late result is dropped. The partial result has the right `incomplete` and `containsIncomplete` flags and has been finalized. (P1-08, P1-34)
- [x] Bounded queue test: with a deliberately slow drain, workers block and memory stays bounded. (P2-03)
- [x] Mutation gate test: a mutation issued while a reader is in flight cancels it, and a result from the older generation is discarded. (P2-02)
- [x] Determinism test, complete scans only: two scans of the same tree give identical totals and identical hard link owners. (P2-10)
- [x] Run the suite under Thread Sanitizer locally (`swift test --sanitize=thread`) and fix every report. This does not run in CI. (P1-58)
- [x] Performance assertions live in the test suite behind `MDS_PERF=1` and are run locally here: finalize within 250 ms on the 5M synthetic tree, plus the scan and memory budgets. (P2-09, P2-16)
- [x] Performance check with `mds scan` on the user's home folder: record throughput, peak memory, bytes per node, and main-thread time spent merging batches, against the budgets, in the worker summary. (P2-03) If a base M-series Mac (4 to 6 performance cores) is available, repeat the worker-count curve (1, 2, 4, 6, 8) there and confirm the default cap; otherwise note it for Milestone 17.
- [x] All tests green with `swift test`. Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 7: App Shell, Pick and Scan, Full Disk Access

**Recommended model:** Opus (UI). **Depends on:** 5. **Parallel with:** 6. **Code lives in:** `Sources/DirStatUI/Shell/`, `Sources/DirStatUI/AppState.swift`, `Sources/MikeDirStat/`.

The window, the scan flow, and the contracts the three panes plug into.

**Design quality:** apply real front-end craft. Thoughtful spacing, clear visual hierarchy, subtle transitions, cohesive color, attention to micro-interactions. It should feel hand-designed and at home on macOS (reference points: Finder, Disk Utility, Xcode's navigator), not like generic generated UI. Use system materials, SF Symbols, standard toolbar and sidebar idioms.

**Contracts** (frozen by this milestone so Milestones 8, 10 and 11 can run in parallel)

- [x] `AppState` (`@Observable`, main actor): scan state machine with idle, scanning, finalizing, loaded and failed. Loaded is either complete or partial, and partial carries a reason (stopped, volume disconnected, root vanished). The `FileTree` is readable from the moment scanning starts.
- [x] `SelectionModel`: one selected node ID (single selection only in v1), the highlighted extension ID, the zoom root, and a change origin so panes can avoid feedback loops. (P1-27)
- [x] Two separate extension states: the highlight is set only by the user clicking a row in the extension list; the selected file's extension gets a passive marker that is derived from the selection and never lights up the treemap. (P1-54)
- [x] Zoom rule in `SelectionModel`: a user-made selection outside the zoom root widens the zoom to the nearest common ancestor of the zoom root and the selection; selecting an ancestor of the zoom root widens to that ancestor. Hover, the extension highlight and the passive marker never change the zoom. No zoom lock and no zoom history. (P1-14, P2-11)
- [x] Shared `SizeFormatter` used by every pane: decimal units by default; binary mode prints IEC labels (KiB, MiB, GiB) through a small custom formatter, since Foundation's binary style still prints "MB". The preference applies live. Placeholders: `—` for inaccessible and other-volume nodes, "Zero bytes" for dataless items. (P1-52)
- [x] Minimal Settings window (Command-Comma) with the units picker, so the setting can be exercised from Milestone 9 onward. Milestone 15 completes the window.
- [x] Escape routing, in order: close Quick Look if open; dismiss the New Scan overlay if open; otherwise clear the extension highlight. Escape never stops a scan and never zooms out. (P2-14)

**Window and start screen**

- [x] Main window layout in the WinDirStat arrangement: tree top left, extension list top right, treemap across the bottom, with resizable split views whose positions persist. Each pane is a placeholder view in its own file (`Tree/`, `Extensions/`, `Treemap/`) so Milestones 8, 10 and 11 can fill them in parallel without touching shell files.
- [x] Pane contents by scan state, owned by the shell: while scanning and finalizing, the treemap pane hosts the scan progress view and the extension pane shows a quiet "available when the scan finishes" placeholder. The pane views from Milestones 10 and 11 are shown only once the tree is loaded. There is no separate full-window progress screen. (P1-06)
- [x] Start screen: list of mounted volumes with name, icon, capacity and a used-space bar, plus "Choose Folder…" (`NSOpenPanel`), drag and drop of a folder onto the window, and a short recents list.
- [x] Volume list rules: browsable, non-hidden volumes only (no Preboot, VM, Recovery, Update). Network volumes get a network badge and no capacity bar when capacity is unknown. Free space uses the "available for important usage" figure so it matches Finder. The list updates live on mount, unmount and rename. (P1-44)
- [x] Root rules: a dropped file is refused with "Drop a folder or volume"; a dropped package is scanned like a folder; a symlink root shows its resolved path; a recent whose path no longer exists is shown dimmed and removed when clicked. (P1-51)
- [x] New Scan (Command-N) shows the start screen as an overlay on the current results. The loaded tree is discarded only when a new scan actually starts, and Escape dismisses the overlay. Dropping a folder on the window starts scanning it immediately. Choosing a root while a scan is running stops and discards that scan. One window, one scan at a time; closing the window quits, with no prompt even mid-scan. (P1-11)

**Scan flow**

- [x] Scan progress view (in the treemap pane): live items, bytes, folders and current path, updated on a timer (not per file), with a Stop button. For a volume-root scan the bar is determinate: bytes scanned over the volume's used bytes, clamped to 99% until finalize. Folder scans stay indeterminate. (P1-07)
- [x] Stopping a scan: the Stop toolbar button, the Stop Scan menu item, and Command-Period. Bare Escape does not stop a scan. (P1-10)
- [x] Stop keeps the partial results: the app goes through finalize into loaded (partial). A persistent banner reads "Scan stopped early. Marked sizes are lower bounds." with a Rescan button, and the status bar shows "Incomplete". If no directory has been listed yet, Stop returns to the start screen instead. There is no resume in v1; Rescan starts over. (P1-08, P1-09)
- [x] Volume ejected or dropped off the network mid-scan, or the root folder deleted mid-scan: ends the same way Stop does (partial results kept and marked), with the banner "Volume was disconnected." or the matching reason. (P1-41)
- [x] Finalizing state: brief, the tree stays scrollable, and anything that mutates the tree stays locked until loaded. (P2-09)
- [x] Stall watchdog: when no counter has moved for 10 seconds, show "Waiting on a slow volume or a macOS permission prompt…" with the stuck path. Stop stays responsive. (P1-42)
- [x] Rescan: the old tree is discarded when the rescan starts and the new one fills in progressively. The shell remembers, by path, the selection, the expanded folders, the sort order and the zoom root, and hands them to the panes to restore. The undo stack, the "In Trash this session" chip and the extension highlight are cleared. (P1-50)
- [x] Volume goes away after the scan has loaded: the tree stays, a banner says the volume is no longer connected, and actions fail gracefully. If it is remounted everything works again, because actions resolve by path. (P1-43)

**Full Disk Access**

- [x] Detection by probe, since there is no API for it: try to open `~/Library/Application Support/com.apple.TCC/TCC.db`, with `~/Library/Safari` as a second probe. Open succeeds: granted. `EPERM`: not granted. Anything else: unknown, treated as not granted but worded softly. Run it at launch and at every scan start. Verify that the probe also makes the app appear in the Full Disk Access list and that it never triggers a prompt. (P1-31)
- [x] First-run sheet, shown once: explains why access matters, with "Open System Settings" (deep link to the Full Disk Access pane) and "Scan Anyway". It says plainly: "Without Full Disk Access, macOS will ask about each protected folder." After the first run only the status bar item remains. (P1-32)
- [x] Scanning without Full Disk Access works. A consent prompt blocks only the worker that hit it; a denied prompt becomes an inaccessible folder. Never an error dialog per folder. (P1-32)
- [x] The status bar separates the two causes of "inaccessible". Privacy protection (`EPERM`) with access missing: "N folders need Full Disk Access" with a Grant Access link. POSIX permissions (`EACCES`): "M folders belong to other users or the system", with no action offered. When the probe says access is granted, any remaining `EPERM` folders are counted as "protected by macOS" with no Grant Access link. No run-as-root. (P1-33, P2-07)
- [x] A grant takes effect after relaunch. macOS offers its own "Quit & Reopen", which will kill a running scan; that is accepted. Revocation is caught by the probe at the next scan start and shows the status bar item, not the sheet. (P1-35)
- [x] Add the Info.plist usage description strings for Desktop, Documents, Downloads, removable and network volumes so system prompts read sensibly.

**Status and chrome**

- [x] Status bar: scanned root, total size, item count, scan duration, the scan time and its age ("Scanned 14:32, 25 min ago"), and the inaccessible counts by cause. There is no auto-refresh. A scan summary tooltip includes the "changed during scan" figure. (P1-48, P1-49)
- [x] Status bar extras: "sizes approximate on this volume" when the size fallback was used; for volume-root scans "Scanned X of Y used" with a tooltip naming the usual gap (local snapshots and purgeable space, the other volumes in the container including swap, inaccessible folders). No synthetic "Unknown" or "Free Space" nodes. (P1-38, P1-40)
- [x] Toolbar and menu bar: New Scan, Rescan (full, Shift-Command-R since Milestone 13 gave Command-R to Reveal in Finder), Stop Scan. Standard window, edit and help menus.
- [x] Failure states that have nothing to show (root missing at scan start, zero readable items) get a clear, non-modal message. Failures mid-scan keep the partial results as described above.
- [x] Light and dark mode both look intentional.
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 8: Directory Tree

**Recommended model:** Opus (UI). **Depends on:** 7. **Parallel with:** 10, 11. **Code lives in:** `Sources/DirStatUI/Tree/`.

**Design quality:** same bar as Milestone 7. Rows should read like Finder's list view: correct icons, tabular-figure numerals, right-aligned sizes, a percentage bar that is informative without shouting.

- [x] `NSOutlineView` wrapped in `NSViewRepresentable`, view-based with cell reuse, backed by a data source over `FileTree`.
- [x] Item wrappers created lazily, only for nodes whose parents have been expanded, cached by node ID so item identity is stable. Because node IDs never change, selection and expansion carry over from scanning through finalize into loaded with no reload. (P1-01)
- [x] Live during a scan: the tree is usable from the first listed directory. Visible rows refresh on the shell's timer tick (changed rows only, never a full reload per batch), and sizes shown while scanning are the provisional live totals. (P1-02)
- [x] A `pending` folder shows a small spinner and has no disclosure contents until its listing completes. The spinner is driven by the pending-descendant counter, so a folder with descendants still scanning keeps its spinner. (P1-03)
- [x] Live re-sort: expanded folders are re-sorted on a 1 second tick while scanning. Re-sorting pauses while the mouse is down, a context menu is open, or the tree was scrolled in the last second, and the selected row stays anchored at its screen position. Folders with more than about 50k children are re-sorted only at finalize. (P1-04)
- [x] Columns: Name (file icon + name), Size (allocated, through the shared `SizeFormatter`), % of Parent (number + bar), Items, Modified. Column widths, order and visibility persist.
- [x] Default sort is size descending. Clicking a column header re-sorts using the cached sorted child views. Sorting a 100k-child folder stays within budget.
- [x] Lazy expansion: children are sorted and wrapped on first expand only.
- [x] Visual treatment for special nodes: symlinks, hard-linked files, packages, dataless (cloud-only) files with a cloud badge, cloud-only folders ("In iCloud, not downloaded", not expandable), mount points ("Other volume, not scanned", not expandable), and inaccessible folders. (P1-39, P1-46)
- [x] Size column special cases: `—` for inaccessible and other-volume nodes (never zero); "Zero bytes" with the cloud badge for dataless items; folders that are incomplete or contain incomplete folders show their size with a half-circle badge and the tooltip "not fully scanned, lower bound". (P1-08, P1-33, P1-52)
- [x] A tooltip on Size shows the logical size alongside the allocated size. For dataless items it reads like "1.2 GB in iCloud, zero bytes on this Mac". (P1-47)
- [x] The tree always shows the whole scan, whatever the treemap zoom. The zoom root's row carries a small magnifier glyph. (P1-15)
- [x] Tombstoned (trashed) nodes never appear: child counts, rows and sorting all skip them. (P2-04)
- [x] Selection writes to `SelectionModel`. External selection changes (from the treemap) expand ancestors, select the row and scroll it into view, without echoing back.
- [x] Rescan restore: the remembered expanded paths and selection form a pending set that is resolved on each refresh tick as nodes appear. Anything unresolved is dropped at finalize. (P2-13)
- [x] Keyboard: arrows, type-to-select, Option-click or Option-arrow to expand recursively with a sane depth cap. Double-click keeps its standard expand and collapse behavior (it does not zoom). (P1-13)
- [x] Root row is expanded as soon as it is listed and the largest child is visible once loaded.
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 9: Testing: Shell and Tree

**Recommended model:** Sonnet. **Depends on:** 7, 8. **Testing modes:** unit + hands-on (**user gate**). No screenshots.

**Automated**

- [x] Unit tests for the scan state machine: every legal transition, including Stop while scanning (finalize, then loaded partial), Stop before any directory is listed (back to idle), disconnect mid-scan (loaded partial with its reason), finalizing, and the failure paths. (P1-08, P1-09, P1-41)
- [x] Unit tests for `SelectionModel`: origin tracking prevents feedback loops; the passive extension marker never sets the highlight; the zoom widens to the common ancestor on an outside selection and to an ancestor when one is selected; the highlight never changes the zoom. (P1-14, P1-54)
- [x] Unit tests for Escape routing in each state (Quick Look open, overlay open, highlight set, scanning). (P2-14)
- [x] Unit tests for the outline data source: child counts, lazy wrapper creation (assert wrappers exist only under expanded nodes), stable identity from scanning into loaded, sort order per column, pending folders expose no children, tombstones hidden, the live re-sort pause rules, and the rescan pending set. (P1-03, P1-04, P2-04, P2-13)
- [x] Unit tests for formatting: decimal units, binary units with IEC labels, the `—` and "Zero bytes" placeholders, percent of parent (including zero-size parents), item counts, dates, scan age. (P1-52)
- [x] Unit tests for the Full Disk Access probe classification (granted, `EPERM`, unknown) with injected results, and for the inaccessible wording in each combination of cause and probe result. (P1-31, P1-33, P2-07)
- [x] Unit test for the volume progress fraction, including the 99% clamp. (P1-07)
- [x] All green with `swift test`. Commit on `develop`.

**Hands-on checklist** (orchestrator pauses for user sign-off)

Start: `cd /Users/michaeljosephwork/git/mikedirstat && ./scripts/make-fixtures.sh && ./scripts/run.sh`. No login. This pass must run the Developer ID signed dev build with the real bundle ID, so the Full Disk Access grant made here carries to the release. Check the line `make-app.sh` prints; if it says ad hoc or `.dev`, stop and fix signing first. (P2-17)

- [x] Start screen appears and lists mounted volumes with capacity bars. Expected: `MDSFixture` is in the list, hidden system volumes (Preboot, VM, Recovery) are not, and free space matches Finder.
- [ ] First launch without Full Disk Access shows the explanation sheet. "Open System Settings" lands on the Full Disk Access pane and MikeDirStat is already in the list. "Scan Anyway" proceeds. The sheet does not come back on the next launch.
- [x] Click `MDSFixture`. Expected: the tree fills in, then loads with the root expanded and a total equal to `./scripts/make-fixtures.sh --expected`.
- [x] Click "Choose Folder…" and pick the home folder. Expected: the tree fills in while the scan runs, folder sizes grow, folders not yet listed show a spinner, the treemap pane shows the progress counters, and the window stays responsive.
- [x] While that scan runs, expand folders and hold the mouse down on a row. Expected: rows do not move under the cursor; order catches up about a second after you let go.
- [x] Press Escape during the scan. Expected: nothing happens.
- [x] Press Stop (toolbar) or Command-Period. Expected: the scan stops in under a second and the partial tree stays on screen, with the "Scan stopped early" banner, half-circle badges on the affected sizes, and "Incomplete" in the status bar. The banner's Rescan button starts over.
- [x] Scan the home folder to completion. Expected: status bar shows total, item count, duration, the scan time and age, and the inaccessible counts split by cause.
- [x] Expand several large folders. Expected: instant expansion, smooth scrolling, sizes descending, percentage bars sensible.
- [x] Click each column header. Expected: re-sorts without a visible stall.
- [x] Open Settings (Command-Comma) and switch units to binary. Expected: every size switches to KiB, MiB or GiB at once. Switch back.
- [x] Press Command-N, then Escape. Expected: the start screen appears over the results and goes away again with the results intact.
- [x] With the `MDSFixture` scan loaded, eject the volume in Finder. Expected: the eject succeeds, the tree stays, and a banner says the volume is no longer connected.
- [ ] Turn Wi-Fi off and scan the home folder. Expected: it completes, Finder shows no downloading, Activity Monitor shows no `bird` or `fileproviderd` network activity. (P1-46)
- [ ] In iCloud Drive, use Remove Download on a folder, then scan its parent. Expected: the folder shows as cloud-only, zero bytes, not expandable, and is still not downloaded afterwards. (P1-46)
- [ ] Mount an SMB share as yourself and scan it. Expected: it completes; "sizes approximate" appears only if the share did not return allocated sizes. (P1-38)
- [x] Toggle system appearance between light and dark. Expected: both look deliberate.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 10: Treemap View

**Recommended model:** Opus (UI). **Depends on:** 7 (and the renderer decision from 4). **Parallel with:** 8, 11. **Code lives in:** `Sources/DirStatCore/Treemap/`, `Sources/DirStatUI/Treemap/`.

**Design quality:** the treemap is the signature of the app. The cushion shading should have the depth and legibility of WinDirStat's, with a palette that works in light and dark mode, crisp selection outlines, and no flicker on resize or zoom.

**Layout and rendering**

- [x] Production squarified layout and cushion renderer in `DirStatCore`, using the Core Graphics renderer (parallel bands into a zero-copy `CGImage`), a 1 px² culling threshold in backing pixels, and parallel layout, as locked in Milestone 4. Child order comes from `sizeOrder`, tombstones are skipped, and the layout can start from any folder (the zoom root). (P2-01, P2-04)
- [x] Layout and rasterization run off the main thread. A newer request cancels an older one. The view never blocks on a render. Hook into the store's mutation gate: layout checks cancellation often, stops when a mutation is pending, and results from an older generation are discarded. (P2-02)
- [x] The treemap is drawn when the scan ends, never during it. The first render is the last step of finalize (inside the 250 ms finalize budget), and it works the same for a scan that was stopped early. The shell shows scan progress in this pane until then. (P1-06, P2-09)
- [x] File type palette: the top extensions by bytes get distinct colors, everything else a neutral gray. The slot assignment is owned by `ExtensionStats` and frozen at finalize, so the extension list shows identical colors and nothing changes color on zoom, trash or undo. (P1-15, P1-55)
- [x] Layer-backed `NSView` wrapped for SwiftUI, Retina-aware. During a live resize the layer scales the stale image (`contentsGravity = .resize`, never scaled on the CPU); re-render on settle, debounced about 100 ms.
- [x] Re-layout in place after a detach or reattach (used by Milestone 13) without a rescan. The zoom stays where it is. (P1-17)
- [x] `mds render` and `mds bench` use the production code path.

**Selection, highlight and hover**

- [x] Hit testing: click selects the file under the cursor and writes to `SelectionModel`. Clicking a culled area selects the deepest node that was actually drawn, which may be a folder. (P1-18)
- [x] Selection overlay: the selected file is outlined, and a selected folder outlines its whole region. Overlay only, no re-raster.
- [x] Selected item with no visible rectangle: compute its exact rectangle on demand by walking the layout from the zoom root, off the main thread with the same generation gate, reusing the last layout's per-directory results where they were not culled. If it is smaller than about 3 px, draw a minimum-size marker ring there. Zero-byte items outline their parent's region. The marker appears when ready; the 16 ms overlay budget applies only to items already laid out. (P1-18, P2-12)
- [x] Extension highlight overlay: every rectangle of `SelectionModel.highlightedExtension` inside the zoomed region is outlined or lit. Overlay only. Folded tiles (remainders and culled folders) that contain the extension get a lighter "contains" tint, computed off the main thread after the drawn tiles light up; matching tiles too small to cover a pixel center still light one pixel. (P1-15)
- [x] Hover: tooltip or status line with path and size of the file under the cursor, throttled.

**Zoom and breadcrumb**

- [x] The view always renders from `SelectionModel`'s zoom root and re-renders whenever it changes, whatever changed it (double-click, breadcrumb, menu command, or the widen rule).
- [x] Double-click drills in one level: it zooms to the direct child folder of the current zoom root that contains the clicked tile. If the tile is a file sitting directly in the zoom root, nothing happens. The first click of the double-click selects the file (the tree scrolls to it) and the second drills in, which leaves the selection valid inside the new zoom root. (P1-13, P2-11)
- [x] Provide zoom in (to a given folder), zoom out (one level) and reset (to the scan root) as functions on the model for Milestone 13 to bind to menus and shortcuts. (P1-13)
- [x] Zoom is unavailable during a scan, on files, and on zero-byte folders. It is allowed on packages and in partial results. (P1-19)
- [x] Zoom transition: the new view renders off the main thread and then crossfades in (about 150 ms, no animation under Reduce Motion). (P1-19)
- [x] Breadcrumb path bar permanently above the treemap, showing the scan root through the zoom root, every segment clickable. It is shown even when not zoomed, so the pane never changes height, and it carries the "Incomplete" label after a scan that ended early. (P1-08, P1-16)
- [x] Rescan: the remembered zoom root is restored by path at finalize, falling back to the deepest ancestor that still exists. (P1-50)
- [x] Empty and tiny states: zero-byte root, a single file, a pane too small to draw, and a zoom root left empty after its last item was trashed (stay there, show the empty state, breadcrumb still works). (P1-17)
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 11: Extension List

**Recommended model:** Opus (UI). **Depends on:** 7. **Parallel with:** 8, 10. **Code lives in:** `Sources/DirStatUI/Extensions/`.

**Design quality:** same bar as Milestone 7. A compact, scannable legend: color swatch, extension, kind, right-aligned numbers.

- [x] Table (`NSTableView` or SwiftUI `Table`, whichever stays smooth with several thousand rows) with columns: color swatch, Extension, Description (from `UTType`), Bytes, % of Total, Files. Sizes go through the shared `SizeFormatter`.
- [x] The list is built once, at finalize, from the final `ExtensionStats`. During a scan the shell shows its placeholder in this pane. (P1-06)
- [x] Sorted by bytes descending by default, sortable by any column.
- [x] Swatch colors come from the frozen palette in `ExtensionStats`. Extensions outside the palette show the neutral gray. Colors never change for the life of the loaded tree. (P1-55)
- [x] Clicking a row sets `SelectionModel.highlightedExtension`. Clicking it again, or pressing Escape (through the shell's Escape routing), clears it. (P2-14)
- [x] Selecting a file in the tree or treemap gives that file's extension row a passive marker and scrolls it into view. It does not set the highlight, does not change the list's own selection, and does not clear the node selection. (P1-54)
- [x] The list keeps whole-scan totals whatever the treemap zoom. (P1-15)
- [x] The list refreshes after a detach or reattach (used by Milestone 13). If the last file of the highlighted extension is trashed, its row disappears and the highlight clears; Undo brings the row back but not the highlight. (P1-55)
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 12: Testing: Treemap and Extension List

**Recommended model:** Sonnet. **Depends on:** 8, 10, 11. **Testing modes:** unit + hands-on (**user gate**). No screenshots: the visual judgment is folded into the hands-on pass.

**Automated**

- [x] Layout invariants on synthetic trees: every rectangle inside its parent, no overlaps between siblings, area proportional to size within a pixel tolerance, total area equals the view area. Repeat with a zoom root other than the scan root and with tombstoned subtrees. (P2-04)
- [x] Culling: drawn-rectangle count stays under the pixel-derived bound at 1M and 5M nodes, and culled area is accounted for (no holes).
- [x] Hit test round trip: the center of every drawn rectangle resolves back to its node, and a point in a culled area resolves to the deepest drawn node, which may be a folder. (P1-18)
- [x] On-demand rectangle lookup: equals the full layout's rectangle for the same node, and the marker ring is used below the size threshold. (P1-18, P2-12)
- [x] Renderer regression: render a small fixed synthetic tree offscreen and compare against a committed reference image within a tolerance.
- [x] Palette: stable assignment for a given `ExtensionStats`, identical between treemap and list, and unchanged after detach, reattach and zoom. (P1-15, P1-55)
- [x] Selection sync logic: tree to treemap, treemap to tree, extension highlight, passive marker, no feedback loops. (P1-54)
- [x] Zoom logic: double-click drills exactly one level, a file directly in the zoom root is a no-op, an outside selection widens to the common ancestor, the highlight never changes the zoom, zoom is refused on files and zero-byte folders. (P1-13, P1-14, P1-19, P2-11)
- [x] Generation gate: a layout result from before a mutation is discarded. (P2-02)
- [x] Performance tests behind `MDS_PERF=1`, run locally here and never in CI: `mds bench` at 5M nodes asserting the locked budgets, and finalize including the first treemap render within 250 ms. (P1-58, P2-09, P2-16)
- [x] Highlight: a file folded into a remainder or culled folder tints that tile; no tile is tinted unless it contains the extension.
- [x] All green with `swift test`. Commit on `develop`.

**Hands-on checklist** (orchestrator pauses for user sign-off)

Start: `cd /Users/michaeljosephwork/git/mikedirstat && ./scripts/run.sh`, then "Choose Folder…" and scan the home folder.

- [x] While the scan runs, the bottom pane shows progress and the extension pane shows its placeholder. When the scan finishes, the treemap and the extension list appear within about a second.
- [x] The treemap fills the bottom pane. Expected: cushion shading reads as raised tiles with visible folder structure, colors match the extension list swatches.
- [x] Click a large tile. Expected: the tree expands to that file, selects it and scrolls it into view; the tile is outlined; its extension row gets a marker, and the rest of the treemap does **not** light up.
- [x] Select a folder in the tree. Expected: its whole region is outlined in the treemap.
- [x] Select a very small file in the tree. Expected: a small marker ring shows where it lives.
- [x] Click an extension in the list. Expected: all its tiles highlight at once, with no visible redraw delay. Escape clears it.
- [x] Double-click a tile. Expected: the treemap zooms in one folder level with a quick crossfade and the breadcrumb grows by one segment. Double-click again to go deeper. The pane height never changes.
- [x] Click a breadcrumb segment. Expected: the treemap zooms back out to that folder.
- [x] While zoomed in, select a file elsewhere in the tree. Expected: the zoom widens just enough that the selection is visible, and the zoomed folder's row in the tree has a magnifier glyph.
- [x] While zoomed in, click an extension. Expected: only tiles in view highlight, and the list's numbers and colors do not change.
- [ ] Drag the window and the split dividers. Expected: no flicker, the image sharpens right after the drag ends.
- [x] Hover across tiles. Expected: path and size follow the cursor without lag.
- [x] Start a new scan and stop it early. Expected: the treemap draws what was scanned and the breadcrumb bar says "Incomplete".
- [x] Repeat the selection checks in dark mode.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 13: File Actions

**Recommended model:** Opus (interaction design + model mutation). **Depends on:** 8, 10, 11. **Code lives in:** `Sources/DirStatUI/Actions/`.

**Design quality:** actions should behave exactly as a Mac user expects from Finder: same shortcuts, same menu wording, same feedback.

**Action layer and simple actions**

- [x] One action layer driven by `SelectionModel`, exposed identically through the tree context menu, the treemap context menu, the menu bar and the toolbar, with correct enabled and disabled states.
- [x] Availability by scan state: Reveal in Finder, Quick Look and Copy Path work during a scan. Move to Trash, Undo, Redo and every zoom command are disabled while scanning and finalizing, and enabled once loaded, including for partial results. (P1-05, P2-09)
- [x] Reveal in Finder (Command-R).
- [x] Quick Look: Space toggles `QLPreviewPanel` from both the tree and the treemap; the panel follows selection changes while open; Escape closes it first, before anything else Escape does. Quick Look is disabled for dataless files (it would download them). (P1-47, P2-14)
- [x] Copy Path (Option-Command-C), POSIX path to the pasteboard.
- [x] Zoom commands in the View menu: Zoom In (Command-Plus) jumps to the selected folder, or the selected file's parent; Zoom Out (Command-Minus) goes up one level; Reset Zoom (Command-0) returns to the scan root. The tree context menu gets "Zoom Treemap to Folder". (P1-13)
- [x] When any action finds its item missing, walk up to the topmost missing ancestor, detach that node from the model with a brief note, and create no undo entry. Drop any undo entries for its descendants at that moment. If the whole volume is gone, the action fails with "volume not available". (P1-41, P1-43, P1-49, P2-06)

**Move to Trash**

- [x] Move to Trash (Command-Delete) for files and folders, with no confirmation dialog. Key-repeat events are ignored (`isARepeat`): each trash needs its own key press. (P1-26)
- [x] Decide the trash API by testing Finder's Put Back on macOS 15 and macOS 26 for items trashed with `FileManager.trashItem` and with `NSWorkspace.recycle`. Use whichever gives Put Back. If neither does, ship anyway (Undo covers the session), remove the Put Back expectation from the Milestone 14 checklist and the README, and record the finding in the worker summary. (P1-25)
- [x] All trash and restore operations run through `NSFileCoordinator` on one serial background queue, with the model updated on completion. Trash, Undo and Redo are disabled while an operation is in flight. (P1-30, P2-06)
- [x] Check right before trashing: the item must still exist and still be the same kind (file or folder); otherwise abort with a note. Do not compare file IDs, because a normal atomic save replaces them. (P1-29)
- [x] After a successful trash: detach the subtree through the mutation gate, which updates ancestor totals, item counts and extension stats; refresh the affected tree rows in place (no full reload, expansion state kept); re-layout the treemap; refresh the extension list; move selection to a sensible neighbor. (P1-20, P2-02)
- [x] Trash is disabled, with a tooltip saying why, for: the scan root, inaccessible nodes, mount point nodes, dataless files and cloud-only folders, nodes inside a Trash folder (`~/.Trash`, `/.Trashes`), and anything on a read-only volume (detected up front). (P1-24, P1-29, P1-47)
- [x] Trash is allowed for: symlinks (the link only), packages, ordinary folders that merely contain cloud-only items, folders that contain inaccessible children, and folders marked incomplete (the badge is visible; more than the shown size goes). (P1-29, P1-47)
- [x] Failures leave the model untouched. A volume with no Trash (common on network shares) shows "This volume has no Trash. Delete the item in Finder." There is no "delete immediately" in v1. Permission failures and locked files show the system error; there is no privilege escalation. (P1-24, P1-29)
- [x] Hard-linked files: trashing the owning link reassigns the bytes to a surviving link using the Milestone 4 rule, evaluated over non-tombstoned links only. The UI says "No space freed: other links to this file remain." When a file's link count exceeds the links seen in the scan, trashing its last seen link shows "Other links to this file exist outside the scanned folder; emptying the Trash will not free its space." Files flagged as clones trash with the note "may free less space than shown: this file shares blocks with copies"; their full size still leaves the totals (clone policy a). (P1-28, P2-10)
- [x] Status bar chip "In Trash this session: 1.2 GB" with an Open Trash button, because moving to the Trash frees nothing until the Trash is emptied. It adds on trash and redo, subtracts on undo, and resets on New Scan and Rescan. Items that free nothing (hard links, shared clones) add zero. Open Trash opens the Trash for the last trashed item's volume. No Empty Trash command in v1. If the scan root contains the Trash folder, its row is not updated until a Rescan. (P1-23, P2-15)
- [x] Trash while zoomed: an item inside the view re-lays out in place and the zoom stays. Trashing the zoom root itself moves selection to a neighbor, so the widen rule takes the zoom to the parent. A zoom root left empty stays put and shows the empty state. (P1-17)

**Undo and Redo**

- [x] Undo (Command-Z) and Redo (Shift-Command-Z) through `NSUndoManager`, available from any pane. The menu item reads "Undo Move to Trash of “name”". Redo is the same code path as trash. (P1-22)
- [x] Each undo entry stores the trash call's resulting URL, the original URL and the node ID, and is registered when the trash completes. Undo moves the item back, never overwrites anything, reattaches the node, and selects the restored item. (P1-21, P2-06)
- [x] Undo failures leave the model untouched, drop that undo entry, and say where the item is, with a "Show in Trash" button. Cases: something now exists at the original path; the original parent folder is gone; the volume is not mounted; the item is no longer at its Trash URL. (P1-21)
- [x] Put Back case: if the item is missing from the Trash but an item of the same kind is back at the original path, Undo treats it as restored and just reattaches the node. (P2-05)
- [x] Undo of a hard link trash re-runs the same ownership rule, so ownership returns to where it was with no saved state. (P1-28)
- [x] The undo stack is unlimited, strictly last-in-first-out (so a folder is restored before a file trashed inside it earlier), and belongs to the loaded tree: it is cleared silently on New Scan, Rescan and quit. The items stay in the Trash. (P1-22, P2-06)
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 14: Testing: Actions and End-to-End Correctness

**Recommended model:** Sonnet. **Depends on:** 13. **Testing modes:** unit + integration + hands-on (**user gate**). No screenshots.

**Automated**

- [x] Integration tests in a temporary directory: trash a file, trash a folder, trash a hard link owner, trash a non-owner link. Assert totals, item counts, extension stats and ownership afterward, and that the items are really in the Trash. Then undo each and assert the exact prior state on disk and in the model; then redo. (P1-20, P1-22, P1-28)
- [x] Undo failure paths: original path now occupied (nothing is overwritten), original parent gone, item removed from the Trash. Each leaves the model untouched and drops the entry. The Put Back case (item back at the original path) reattaches without error. (P1-21, P2-05)
- [x] Nested undo: trash a file, then its parent folder, then undo twice in order. Detaching a vanished ancestor drops the undo entries of its descendants. (P2-06)
- [x] Failure-path tests: read-only location, item deleted externally before the action (the topmost missing ancestor is detached once, no undo entry), item changed kind before the trash (aborted). (P1-29, P1-49)
- [x] Menu validation tests: enabled state for each action across node kinds (file, folder, root, inaccessible, mount point, dataless file, cloud-only folder, symlink, package, incomplete folder, inside a Trash folder, read-only volume) and across states (scanning, finalizing, loaded, loaded partial, operation in flight). (P1-05, P1-24, P1-29, P1-47, P2-06)
- [x] Key repeat: a repeated Command-Delete event trashes nothing. (P1-26)
- [x] Chip accounting: adds on trash and redo, subtracts on undo, resets on New Scan and Rescan, adds zero for items that free nothing. (P2-15)
- [x] Zoom and trash: trash inside the zoom keeps it; trashing the zoom root widens to the parent; an emptied zoom root stays. (P1-17)
- [x] Invariant test: after any random sequence of detaches and reattaches, a fresh roll-up over non-tombstoned nodes equals the incrementally maintained totals, item counts and extension stats. (P2-04)
- [x] Fixture-based tests attach their own copy at a temporary mount point, as in Milestone 6. (P1-60)
- [x] All green with `swift test`. Commit on `develop`.

**Hands-on checklist** (orchestrator pauses for user sign-off)

Start: `cd /Users/michaeljosephwork/git/mikedirstat && ./scripts/make-fixtures.sh && ./scripts/run.sh`, then scan `MDSFixture`.

- [x] Select a file, press Space. Expected: Quick Look opens; arrow keys in the tree change the preview; Space or Escape closes it. Repeat from a treemap tile.
- [x] Right-click a file in the tree, choose Reveal in Finder. Expected: Finder opens with the file selected.
- [x] Option-Command-C on a file, paste into TextEdit. Expected: the full path.
- [x] Command-Delete on a mid-sized folder. Expected: no confirmation; the row disappears, every ancestor's size and the status bar total drop by that folder's size, the treemap re-lays out, the extension list numbers change, the "In Trash this session" chip shows the amount, and the folder is in the Trash. (If Milestone 13 confirmed Put Back works, it is available in Finder; otherwise this expectation was removed.)
- [x] Command-Z. Expected: the folder is back on disk and in the tree, selected, with every total, the treemap and the chip restored. Shift-Command-Z trashes it again.
- [x] Hold Command-Delete down. Expected: only one item is trashed.
- [ ] Trash a file, restore it with Put Back in Finder (if supported) or drag it back by hand, then press Command-Z. Expected: the item reappears in the tree with no error.
- [x] Trash one of the hard-linked fixture files. Expected: total does not drop, and the UI explains that other links remain.
- [x] Zoom with the keyboard: Command-Plus on a selected folder, Command-Minus, Command-0, and "Zoom Treemap to Folder" from the tree context menu. Expected: each does what its name says.
- [x] Zoom into a folder and trash a file inside it. Expected: the treemap re-lays out and stays zoomed.
- [x] Start a scan of the home folder and try the actions while it runs. Expected: Reveal, Quick Look and Copy Path work; Move to Trash, Undo and the zoom commands are disabled until the scan is loaded.
- [x] If iCloud Drive has a cloud-only file, select it. Expected: Move to Trash and Quick Look are disabled, Reveal and Copy Path work, and nothing is downloaded.
- [x] Scan a real folder (for example `~/Downloads`), note Finder's available space, and trash a large file. Expected: available space is unchanged right after the trash, and rises by about the file's size after Empty Trash in Finder.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 15: Polish, Performance and Accessibility

**Recommended model:** Opus (UI). **Depends on:** 14. **Parallel with:** 16.

**Design quality:** this is the pass that makes it feel finished. Sweat the details: alignment, spacing rhythm, empty states with personality, transitions that are quick and purposeful.

- [x] App icon (generated by a script in `scripts/`, like the existing `draw-app-icon.swift` pattern) and About panel.
- [x] Review every screen and state in light and dark mode for spacing, hierarchy and alignment. Fix what is off. Include the states added by the interview: scanning with a live tree, loaded partial with its banner and badges, zoomed with the breadcrumb, the trash chip.
- [x] Transitions between start screen, scanning and loaded states. Respect Reduce Motion, including the zoom crossfade.
- [x] Evaluate a scale-up zoom animation from the folder's rectangle. Implement it only if it stays inside the render budget; otherwise add it to `BACKLOG.md` and say so in the summary. (P1-19)
- [x] Complete the Settings window started in Milestone 7 with only what v1 needs: size units (decimal, or binary with IEC labels), show or hide the logical-size tooltip, treemap lighting intensity. Audit that the units setting applies live in the tree, extension list, status bar, tooltips, trash chip and start screen bars. (P1-52)
- [x] Launch check: if the bundle is on a read-only volume or under an `AppTranslocation` path, show a one-time alert "Move MikeDirStat to Applications before granting Full Disk Access", with Quit and Continue Anyway. (P1-37)
- [x] Window, split and column state restoration across launches.
- [x] Accessibility: VoiceOver labels and values for tree rows (including the incomplete, cloud and other-volume states), the extension list, the breadcrumb and the banners; the treemap exposes the selected item; full keyboard navigation between panes; Increase Contrast respected.
- [x] Profile with Instruments on a full home-folder scan and on the 5M synthetic tree: fix any main-thread stall over 100 ms (including batch merging and live re-sorts during the scan), check memory against the budget, check for leaks across repeated scans.
- [x] Menu bar audit: every command has a shortcut where Finder has one (including Undo, Redo, the zoom commands and Stop Scan), and nothing is missing from the Help search.
- [x] Update `README.md` and `CLAUDE.md` to match what was built. The README lists the known limitations: Time Machine backup volumes are not special-cased and their totals may be inflated; Intel builds are lightly tested; whether Finder's Put Back works for items trashed by the app (per the Milestone 13 finding). (P1-25, P1-45, P1-61)
- [x] Commit on `develop`.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 16: Build and Release Pipeline

**Recommended model:** Sonnet. **Depends on:** 7 (needs a real app bundle). **Parallel with:** 8 through 15. **Code lives in:** `scripts/`, `deploy/`, `website/`, `.github/`.

Signing and notarization happen locally with a script, the same way mikedown does it. CI only builds and runs tests. Read these before writing anything, and adapt them rather than inventing a new flow:

- `~/git/mikedown/packages/desktop/deploy/build-mac.sh` (identity discovery, notary profile probing, verification) and `pack-for-lymedeploy.sh`, `lymedeploy/deploy.yaml`, `README.md` beside it.
- `~/git/mac-resource-monitor/scripts/make-dmg.sh` and `stage-release.sh` (the same SwiftPM bundle shape as this app).
- `~/git/lymedeploy/docs/playbooks/downloads-file-drop-playbook.md` (how a downloads folder is published; its appendix walks the Mac Resource Monitor port, the closest match).

**Build, sign, notarize (local)**

- [x] `scripts/make-dmg.sh`: universal release build (arm64 + x86_64), assemble the bundle, sign with the Developer ID identity and hardened runtime, notarize, staple the app and the DMG, and produce `dist/MikeDirStat-<version>-macos-universal.dmg`. The filename is versioned and never reused, because the download host caches installer files for 30 days.
- [x] Identity: `SIGN_ID` if set, otherwise the first `Developer ID Application` identity in the keychain, the same discovery as `make-app.sh`. A release build refuses to fall back to ad hoc. (P1-36)
- [x] Notarization credentials: reuse an existing `notarytool` keychain profile. Use `NOTARIZE_PROFILE` if set; otherwise probe `mikedown-notary`, then `lymescribe-notary` (the profile belongs to the Apple account, not the app). Provide `--skip-notarize` for a local dry run that is clearly labeled not shippable. (P1-57)
- [ ] Verify the result with `lipo`, `codesign --verify --deep --strict`, `spctl --assess` and `stapler validate`. Confirm Full Disk Access can be granted to the signed build, survives an app update signed with the same identity, and is shared with the Developer ID signed dev build. (P1-36)
- [x] Smoke-run the x86_64 slice under Rosetta as part of the script's checks (`arch -x86_64` running `mds scan` on a small folder). (P1-61)
- [x] Version and build number come from one place (`Info.plist`) and are stamped by the script.

**Publish to the download server (scripts only, dry run in this milestone)**

The DMG is published on the user's own server (`iadev-2025`, the box that also hosts the licensing server) through LymeDeploy, like every other product's downloads: a staged folder is packed as a NuGet package, pushed, and copied by a `publish-files` step into `C:\WebApps\Downloads\<product>`, which IIS serves as a virtual directory under `iadev.net`. Nothing in this milestone contacts the server.

- [x] `website/index.html`: a small download page (name, one screenshot placeholder, version, Download button, minimum macOS). It is the single source for the page.
- [x] `scripts/stage-release.sh`: stage the complete folder (not a delta) in `dist/upload/`: the versioned DMG, `index.html` with the version and DMG filename stamped in, and `web.config`. Verify at staging time that the page's link, the file size and the SHA-256 match the DMG.
- [x] `deploy/web.config`: follow the notes in mikedown's `deploy.yaml` header. Keep it free of comments and do not add a `mimeMap` for `.dmg`, which is already mapped at the site level (a duplicate entry returns 500 for the whole folder).
- [x] `deploy/deploy.yaml`: LymeDeploy project `mikedirstat-downloads`, modeled on `mikedown-downloads`. Production-only progression; machine `IADEV-2025`, role `webserver`; variable `PublishRoot` set to `C:\WebApps\Downloads\mikedirstat`; a `publish-files` step with `skipIfHashMatches` and `resetAcls` on, `publishLast` listing `index.html` (it links to the DMG, so it goes last), and `protectedFiles` listing `web.config`; a `smoke-test` step fetching the page with `expectedStatus: 200` and `cacheBust`. Include the Cloudflare purge step for the page (apex and `www` forms) but leave it disabled, as mikedown does, with a note on how to tell whether it is needed. No secret values in the file.
- [x] `scripts/pack-for-lymedeploy.sh`, adapted from mikedown's: pack `dist/upload/` into `MikeDirStat.Downloads.<version>.nupkg`, then `lymedeploy push-package`, `create-release --project mikedirstat-downloads`, `deploy --environment Production --wait`, with `--dry-run` and the resume flags (`--from-pack`, `--from-push`, `--from-release`, `--from-deploy`).
- [x] `scripts/verify-published.sh`: fetch the page and the DMG through `www` with redirects followed, and check status, size and SHA-256 against the staged copy.
- [x] Run `stage-release.sh` and `pack-for-lymedeploy.sh --dry-run` end to end and confirm the package contents. Do **not** run `lymedeploy apply`, push a package, or contact the server. (Worker Rules)
- [x] The public path assumed here is `https://www.iadev.net/mikedirstat/`, following the other products. It is one value in the scripts and `deploy.yaml`; see [Open Questions / Assumptions](#open-questions--assumptions).

**CI (build and test only)**

- [x] One GitHub Actions workflow for `develop` and `main`: `swift build`, then the unit and fixture tests (fixture tests that need `hdiutil` run or skip cleanly). No certificates, no secrets, no signing, no notarization, no release artifact. (P1-58)
- [x] Run on a macOS 15 runner image if GitHub still offers one, so the tests run on the minimum supported OS. If none exists, pin the oldest available and note the gap in `CLAUDE.md`. (P1-59)
- [x] The workflow cancels superseded runs, never sets `MDS_PERF`, and does not run Thread Sanitizer. Keep it short: macOS runner minutes are billed at a multiplier on private repos (check the current rate and note it). (P1-58, P2-16)

**Documentation and remote**

- [x] Document the release steps in `CLAUDE.md`: build and notarize, stage, dry run, publish, verify. Include the one-time server setup the user must do before the first publish: create `C:\WebApps\Downloads\mikedirstat`, create the `/mikedirstat` virtual directory under site Interapp, grant the LymeDeploy agent write access, then `lymedeploy apply -f deploy/deploy.yaml`. The server has no inbound SSH, so these are admin steps for the user, not for a worker.
- [ ] **Ask the user before creating a remote or pushing anything.** When the user says go, the remote is a **private** GitHub repo named `mikedirstat`. Until then, commit locally on `develop` only.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 16A: Sparkle Auto-Update

**Recommended model:** Opus. **Depends on:** 16. **Parallel with:** 15 (this milestone owns `Package.swift`; it touches nothing in `Sources/DirStatUI/`). **Code lives in:** `Sources/MikeDirStat/`, `Package.swift`, `scripts/`, `deploy/`, `website/`.

Added 2026-11-18 at the user's request (moved up from the Post-MVP Backlog). Sparkle 2 is the house pattern on macOS. Read `~/git/lymescribe/src/LymeScribe/LymeScribeMacShared/SharedSparkleUpdateService.swift`, `~/git/lymescribe/deploy/stage-release.sh` (appcast signing with `sign_update`) and `~/git/lymescribe/deploy/README.md` first, and adapt them. Differences from LymeScribe: there is no Windows build, so there is no `latest.json` gate and no custom timer; Sparkle's own scheduler runs the checks. This app is built with SwiftPM and has no Xcode project, so embedding and signing the framework is done by our scripts. Nothing in this milestone contacts the server.

**Key and feed**

- [x] Generate a separate EdDSA key for this app with Sparkle's `generate_keys --account mikedirstat`, so it does not reuse LymeScribe's key. First list the keychain items (`security find-generic-password -l "Private key for signing Sparkle updates"`) and do not overwrite or export any existing key. The private key stays in the login keychain and is never committed or written to a file. Backing it up to the password manager is a user step: list the export command in the summary. Losing this key strands every installed copy.
- [x] `Info.plist`: `SUFeedURL` = `https://www.iadev.net/mikedirstat/appcast.xml` (built from `PUBLIC_BASE_URL`, so check that it matches `scripts/release-common.sh`), `SUPublicEDKey`, `SUEnableAutomaticChecks` = YES (no first-run permission prompt), `SUScheduledCheckInterval` = 14400 (four hours, the same as LymeScribe). `SUAllowsAutomaticUpdates` stays at its default.

**App**

- [x] Add the Sparkle 2 SwiftPM package (the current 2.x release, pinned in `Package.resolved`) as a dependency of the `MikeDirStat` executable target only. `DirStatCore`, `DirStatUI` and `mds` never link it.
- [x] Own `SPUStandardUpdaterController` in `Sources/MikeDirStat/` and add **Check for Updates…** under the app menu, after About, in a new file there. The menu item is disabled while `canCheckForUpdates` is false.
- [x] Dev feed override: a hidden default `MDSUpdateFeedURL` is honored only when its host is `localhost`, `127.0.0.1` or `::1` (LymeScribe's rule), through the `SPUUpdaterDelegate` feed URL method. Any other host is ignored, with a log line.
- [x] An ad hoc dev build (bundle ID `.dev`) never checks for updates, so it never offers to replace itself with a release. (Built wider: every non-release build carries `MDSUpdatesDisabled`, since the Developer ID dev build shares the release bundle ID.)
- [x] Confirm Sparkle quits the app cleanly mid-scan: the scan stops and nothing is left half-written. If a scan is running when an update is installed, it is simply lost; no prompt is needed.

**Bundle and signing (`make-app.sh`, `make-dmg.sh`)**

- [x] Copy `Sparkle.framework` from the SwiftPM bin path into `Contents/Frameworks/` and make sure the executable finds it (`@executable_path/../Frameworks` rpath, from `Package.swift` linker settings or `install_name_tool` in the script). Check it with `otool -l` and by launching the app.
- [x] Sign from the inside out, following Sparkle's documented order for apps not built with Xcode: the XPC services, `Autoupdate`, `Updater.app`, the framework, then the app, all with the hardened runtime and a timestamp. Do not use `--deep` to sign. The app is not sandboxed; follow Sparkle's guidance on whether its XPC services are needed for a non-sandboxed app, and record the choice in the summary.
- [x] The universal build contains both slices of the framework (`lipo -info`), and `make-dmg.sh`'s existing checks still pass: `codesign --verify --deep --strict`, notarization, staple, `spctl` and the designated requirement check. The designated requirement must stay unchanged, so the Full Disk Access grant survives a Sparkle update.

**Appcast and publish (`stage-release.sh`, `deploy.yaml`, `verify-published.sh`)**

- [x] Release notes: one file per version, `release-notes/<version>.md` (or `.html`), required by `stage-release.sh` for a release build. Sparkle's window shows it.
- [x] `stage-release.sh` writes `dist/upload/appcast.xml` for the staged DMG: `sparkle:version` = `CFBundleVersion`, `sparkle:shortVersionString` = the marketing version, `sparkle:minimumSystemVersion` = 15.0, the release notes, and an enclosure with the versioned DMG URL, `length` and `sparkle:edSignature` from `sign_update --account mikedirstat`. The appcast lists the latest release only. Staging fails if the signature does not verify against the `SUPublicEDKey` baked into the staged app, or if the enclosure URL, length or version does not match the DMG and the app's `Info.plist`.
- [x] `deploy/deploy.yaml`: `publishLast` lists `appcast.xml`, then `index.html` (both point at the DMG, so the DMG is published first). Add a smoke test for `appcast.xml`, and add both forms of the appcast URL (apex and `www`) to the disabled Cloudflare purge step. Keep `web.config` unchanged unless `.xml` is not already served; if a change is needed, explain it in the summary.
- [x] `verify-published.sh` also fetches the live appcast and checks that its version and enclosure match the staged copy and that the enclosure URL serves the right DMG.
- [x] `pack-for-lymedeploy.sh --dry-run`: the package contains `appcast.xml`, and the pack check refuses a package with an appcast but no matching DMG.

**Tests**

- [x] Unit tests for the consequential logic: the localhost-only feed override rule, appcast generation (fields, escaping, URL built from `PUBLIC_BASE_URL`), and the staging checks that fail on a mismatch.
- [x] Local update test, N to N+1, with no server: build version N (for example 0.0.1) and N+1 (0.0.2) with `make-dmg.sh --skip-notarize` (or a notarized build if that is quick), install N into a temp folder the worker created (not `/Applications`), serve the N+1 appcast and DMG from `localhost`, point N at it with `MDSUpdateFeedURL`, run Check for Updates, and confirm Sparkle's window shows the release notes, then installs and relaunches as N+1 with the same designated requirement. Handle App Transport Security for `http://localhost` in the test only (serve over HTTPS, or use an exception that a release build never ships).
- [x] Adversarial cases against the same harness: a DMG with a tampered byte, and an appcast signed with a different key, are both refused. An appcast whose version is equal to or lower than the installed one reports up to date. A feed that cannot be reached shows Sparkle's error on a manual check and nothing on a scheduled check.
- [x] All green with `swift test`. Hands-on items use temp folders and test builds only; never touch `/Applications/MikeDirStat.app` or real user folders.

**Docs**

- [x] `CLAUDE.md` release section: the Sparkle key (account `mikedirstat`, keychain only, the backup step), release notes per version, the appcast in the package, and that the version **and** build number must go up for every published build or Sparkle will not offer the update. If Milestone 15 is active, propose the `CLAUDE.md` text in the summary instead of editing it.
- [x] `BACKLOG.md`: remove the Sparkle entry, and add an "Automatically check for updates" checkbox in Settings (left out here to keep this milestone out of `DirStatUI` while Milestone 15 owns it).
- [x] Commit on `develop`. Do not push, publish or run any live `lymedeploy` command.

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Milestone 17: Final Regression and Release Candidate

**Recommended model:** Sonnet. **Depends on:** 15, 16, 16A. **Testing modes:** unit + integration + hands-on (**user gate**). No screenshots.

**Automated**

- [ ] Full `swift test` run, the Thread Sanitizer run, and the performance suite with `MDS_PERF=1`, all local and all green. (P1-58, P2-16)
- [ ] `mds bench` and `mds scan` results recorded against every budget in [Architecture Overview](#architecture-overview). Any miss is listed with a number.
- [ ] Cross-check a full scan of the user's home folder against `du -sk` on the same path, and explain any difference over 1% (none is expected: the scanner matched `du -sk` within 0.001% at Milestone 4; `du` without `-x` adds other mounts and skips paths beyond `PATH_MAX`).
- [ ] Build the release candidate with `./scripts/make-dmg.sh` and install it from the DMG into `/Applications`.
- [ ] Smoke-run the x86_64 slice of the release candidate under Rosetta. (P1-61)
- [ ] Run `./scripts/stage-release.sh` and `./scripts/pack-for-lymedeploy.sh --dry-run` against the release candidate.
- [ ] Review `BACKLOG.md`: everything deferred during the build is captured.
- [ ] Commit on `develop`. Do **not** merge to `main`, push, or publish. Those are the user's call.

**Hands-on checklist** (orchestrator pauses for user sign-off)

Start: open `/Applications/MikeDirStat.app` (the installed release candidate, not the dev build). The DMG is at `/Users/michaeljosephwork/git/mikedirstat/dist/`.

- [ ] Open the DMG and launch the app straight from the mounted image. Expected: a one-time alert asks you to move it to Applications before granting Full Disk Access. Quit, then use the installed copy. (P1-37)
- [ ] First launch passes Gatekeeper with no warning beyond the standard downloaded-app confirmation.
- [ ] Full Disk Access: if it was granted to the dev build in Milestone 9, the release already has it. Otherwise grant it through the in-app flow and relaunch. Expected: the app reports access granted, and a home-folder scan shows **zero folders needing Full Disk Access** and no Grant Access link. Folders "protected by macOS" or belonging to other users may still be listed. (P1-33, P2-07, P2-17)
- [ ] Scan the startup volume from the start screen. Expected: a determinate progress bar, the tree filling in as it goes, and the app responsive throughout. When done, the status bar reads "Scanned X of Y used" with a tooltip explaining the gap, and the total is plausible against About This Mac storage. (P1-07, P1-40)
- [ ] Walk the full loop once: select in tree, see it in treemap, double-click to zoom and use the breadcrumb to come back, highlight an extension, Quick Look, Reveal, Copy Path, Trash, totals update, Undo, totals restored.
- [ ] Quit and relaunch. Expected: window layout, column setup and the units setting are restored.
- [ ] One pass on macOS 15 (a Mac still on Sequoia, or a VM): install, launch, scan a folder, walk the loop above. (P1-61)
- [ ] In the installed release candidate, choose Check for Updates. Expected: Sparkle answers (up to date, or the error for a feed that is not live yet), and the menu item works from the app menu.
- [ ] On macOS 15, trash a file from the app and use Put Back in Finder. Expected: it returns to its original folder (`FileManager.trashItem` was verified only on macOS 26 in Milestone 13). (P1-25)
- [ ] A person checks VoiceOver speech on the tree, treemap and banners, and toggles Reduce Motion and Increase Contrast in System Settings (zoom becomes a dissolve; outlines and bars get heavier). Milestone 15 verified these by AX dump and code only.
- [ ] User decides: ship (merge `develop` to `main` and publish), or list blockers.

**Publish** (only after the user says ship; each step needs the user's go-ahead)

- [ ] One-time server setup is done by the user (see the release steps in `CLAUDE.md`). Then `lymedeploy apply -f deploy/deploy.yaml --dry-run`, read the diff, apply, and run `lymedeploy doctor --project mikedirstat-downloads`.
- [ ] Run `./scripts/pack-for-lymedeploy.sh` and wait for the deployment to finish, then `./scripts/verify-published.sh`. If the page comes back stale, enable the Cloudflare purge step as documented in `deploy/deploy.yaml`.
- [ ] Download the DMG from the public URL on a second Mac or user account and confirm it opens with no Gatekeeper warning beyond the standard confirmation.
- [ ] Confirm `https://www.iadev.net/mikedirstat/appcast.xml` serves the published version, and Check for Updates in the installed copy reports it is up to date. The first real N to N+1 update over the internet happens with the next published version; note it as a check for that release.
- [ ] Record the published version and URL in the [Progress Log](#progress-log--notes).

Workers must complete ALL items above (see [Worker Rules](#worker-rules)).

[Return to Top](#mikedirstat-planning-document)

## Post-MVP Backlog

Out of scope for v1. Milestone 1 copies this list into `BACKLOG.md`.

- Rescan a subtree in place.
- Live updates from FSEvents.
- Saved scans (open, compare).
- Duplicate file finder.
- Cleanup presets (Xcode DerivedData, caches).
- Multiple volumes in one scan.
- ~~Auto-update via Sparkle~~ Moved into v1 as [Milestone 16A](#milestone-16a-sparkle-auto-update) on 2026-11-18.
- Resume an incomplete scan (the pending-directory list makes it feasible).
- Multi-select, including trashing several items at once.
- "Delete immediately" for volumes without a Trash, with its own confirmation flow.
- Empty Trash command (needs Finder automation permission).
- Per-zoom extension statistics (re-scope the list to the zoomed folder).
- Zoom history and a zoom lock.
- Synthetic "Unknown" and "Free Space" nodes for volume scans.
- Time Machine backup volumes (directory hard links).
- Count pure APFS clone families once (clone option b1, about 2.5% on a typical home folder; needs clone ID, about 40% slower scans).
- When scanning `/`, also count the Data-volume-only folders no firmlink reaches (`MobileSoftwareUpdate`, `.PreviousSystemInformation`, and so on).
- Metal treemap renderer (spike code exists) for very large displays or live re-render during resize.

[Return to Top](#mikedirstat-planning-document)

## Open Questions / Assumptions

The planning interview and the edge-case review (`mikedirstat-edge-cases.md`, 79 answered questions) were both folded into this plan on 2026-11-17. This section records what was decided, what was defaulted on the user's behalf, and what is still open. Numbers refer to the original assumption list.

**Resolved in the interview**

| # | Topic | Decision |
|---|-------|----------|
| 2 | Deployment target | macOS 15 and later, universal binary. Tools version 6.0, Swift 6 language mode. |
| 4 | Bundle ID | `com.interappdev.mikedirstat`. Ad hoc dev builds use `com.interappdev.mikedirstat.dev`. |
| 6 | Startup volume scan | As drafted: scan `/` following firmlinks into the Data volume, skip `/System/Volumes/*` and all other mount points. Confirmed or changed by the spike. |
| 7 | Scan lifecycle | The tree fills in progressively, the treemap is drawn when the scan ends, and stopping keeps the partial results, marked as lower bounds. |
| 8 | Packages (`.app` and friends) | As drafted: ordinary folders that can be expanded, with a package badge. |
| 9 | Treemap zoom | In v1. Double-click zooms in, a breadcrumb bar zooms back out. Leaf files only are drawn, folders show as cushion structure. |
| 10 | Coloring | As drafted: top extensions by bytes get palette colors (about 12), the rest gray. Frozen once a scan is loaded. |
| 11 | Size display | Decimal units by default, with a setting for binary. Allocated size in the column, logical size in a tooltip. |
| 13 | Move to Trash | No confirmation dialog, with Undo (Command-Z) and Redo. |
| 14 | iCloud dataless items | As drafted: never downloaded by a scan, shown with on-disk size and a cloud badge. |
| 16 | Signing and CI | Sign and notarize locally with a script, as mikedown does. GitHub Actions only builds and runs tests. |
| 17 | Repo | `mikedirstat`, private, at `~/git/mikedirstat`. Nothing is created or pushed without the user's say-so. |
| n/a | Release hosting | The signed DMG is published to the user's own server through a LymeDeploy downloads project (see [Milestone 16](#milestone-16-build-and-release-pipeline)). |

**Standing assumptions** (not raised in the interview, unchanged)

- Build system (#1): SwiftPM only with a bundle-assembly script, no Xcode project.
- Distribution (#3): direct download, Developer ID signed and notarized, not sandboxed, not Mac App Store.
- Column sorting (#12): included, default stays size descending.
- Auto-update (#15): Sparkle, originally deferred to post-MVP, moved into v1 as [Milestone 16A](#milestone-16a-sparkle-auto-update) on 2026-11-18.
- Models (#19): no milestone was simple enough to recommend Haiku.
- Screenshots (#20): used once (Milestone 4, 2 images). Everywhere else the visual check is part of the hands-on pass.

**Accepted defaults the user can still veto**

These came out of the edge-case review. They change visible behavior and are built as written unless vetoed.

- Bare Escape does not stop a scan. Stop is the toolbar button, the menu item and Command-Period. (P1-10, Milestone 7)
- Move to Trash and Undo are disabled while a scan is running. (P1-05, Milestone 13)
- Treemap double-click drills in one folder level per double-click. (P1-13, Milestone 10)
- Selecting something outside the zoomed folder widens the zoom to the common ancestor. (P1-14, Milestone 7)
- Single selection only in v1; multi-select trash is in the backlog. (P1-27)
- No "delete immediately" in v1, even on volumes without a Trash. (P1-24, Milestone 13)
- Move to Trash is disabled for cloud-only (dataless) files. (P1-47, Milestone 13)
- Binary mode uses IEC labels (KiB, MiB, GiB). (P1-52, Milestone 7)

**Still open**

| Topic | Status |
|-------|--------|
| Clone accounting (#5) | Decided at Milestone 4 and approved by the user on 2026-11-18: plain allocated size per file, matching `du`, clones flagged. Clone-aware totals are wrong with Time Machine local snapshots and cost 40% to 75% of scan speed. Pure-family dedupe is in the backlog. |
| Performance budgets (#18) | The numbers in [Architecture Overview](#architecture-overview) are planning targets, replaced by measured values at Milestone 4. |
| Public download path | Assumed to be `https://www.iadev.net/mikedirstat/` with a minimal download page, following the other products. Confirm or change before Milestone 16; it is one value. |
| Free or licensed | The plan assumes MikeDirStat is free with no license activation in v1, like MikeDown Desktop. If it should be sold through the licensing server, that is new scope. |
| Finder's Put Back | Milestone 13 chose `FileManager.trashItem`: on macOS 26.6.2 it writes Finder's Put Back records and `NSWorkspace.recycle` does not. macOS 15 is unverified, so it is checked in [Milestone 17](#milestone-17-final-regression-and-release-candidate). (P1-25) |
| CI runner image | Whether GitHub still offers a macOS 15 image, and the current private-repo minute rate. Checked in Milestone 16. (P1-58, P1-59) |
| macOS 15 test machine | Milestone 17 needs one hands-on pass on macOS 15. The user supplies a Mac still on Sequoia or a VM. (P1-61) |

[Return to Top](#mikedirstat-planning-document)

## Parallel Development Recommendations

**Sequential blockers**

- The move to `~/git/mikedirstat` (done by the user) comes before Milestone 1. Milestone 1 blocks everything.
- Milestone 4 (user gate) blocks all production code.
- Milestone 5 blocks 6 and 7. Milestone 7 blocks 8, 10, 11 and 16.
- Milestone 13 needs 8, 10 and 11. Milestone 16A needs 16. Milestone 17 needs 15, 16 and 16A.
- The live publish at the end of Milestone 17 needs the user's ship decision and the one-time server setup.

**Parallel groups**

| Group | Milestones | Why it is safe |
|-------|------------|----------------|
| A | 2 and 3 | Separate directories (`Scan/` vs `Treemap/` and `Model/`). Both add `mds` subcommands, each in its own file. |
| B | 6 and 7 | 6 writes tests under `Tests/DirStatCoreTests/`, 7 writes under `Sources/DirStatUI/Shell/`. |
| C | 8, 10 and 11 | One pane directory each. The shared contract is frozen by Milestone 7: `SelectionModel` (selection, highlight, passive marker, zoom root and its widen rule), `SizeFormatter`, the placeholder panes, and the shell owning what each pane shows while scanning. |
| D | 16 alongside 8 through 15 | Touches only `scripts/`, `deploy/`, `website/` and `.github/`. |
| F | 15 and 16A | 16A owns `Package.swift` and works only in `Sources/MikeDirStat/`, `scripts/`, `deploy/` and `website/`; 15 owns `Sources/DirStatUI/` and `CLAUDE.md` (16A proposes its doc changes in the summary while 15 is active). |
| E | 15 and 16 | No shared files apart from `CLAUDE.md` (15 owns it; 16 reports its doc changes in the summary if 15 is active). |

Testing milestones 9, 12 and 14 end in a user gate, so run them one at a time. Milestone 9's automated half can start while Group C's 10 and 11 are still running.

**Notes from the interview scope**

- Zoom is split on purpose: the rule lives in Milestone 7 (so it is frozen for Group C), the view and breadcrumb in Milestone 10, the menu commands in Milestone 13. Milestone 12 tests double-click and breadcrumb; Milestone 14 tests the shortcuts.
- Undo depends on the detach and reattach API and the mutation gate from Milestone 5. If Milestone 13 finds either lacking, that is a gap-fill on Milestone 5, not a workaround in the UI.
- Milestones 5 and 13 grew the most. If either comes back incomplete, split the gap-fill by the bold groups inside the milestone.
- Milestone 9's hands-on pass needs a Developer ID identity in the keychain on the machine running it.

**Conflict hot spots:** `Package.swift` and `Sources/DirStatUI/AppState.swift` (single-writer, see [Worker Rules](#worker-rules)), and the shared git index (stage only your own paths).

**Orchestrator context management**

- If dispatching several prompts fills the orchestrator context, prompt the user to run `/compact` while workers are running.
- The orchestrator should watch its own context usage and suggest compacting before it hits the limit.
- After compacting, resume by reading `.orchestrator/state.json`.

[Return to Top](#mikedirstat-planning-document)

## Gap-Filling Prompt Requirements

When a milestone comes back with items skipped or partly done, the orchestrator writes a follow-up prompt that must:

- Follow the same structure as an original milestone prompt (header, mission statement, reference to this planning doc, and so on).
- Be clearly labeled as gap-filling work, for example "Worker Context: Treemap View - Gap Fill".
- State what the original attempt already completed, so nothing is redone.
- Reference the original milestone's context and the files it modified.
- List other active workers and their directories to avoid conflicts, the same as regular prompts.
- Include the standard completion instructions:
  1. **Commit code changes** before writing the summary.
  2. **Write the summary** to `.orchestrator/worker-summary-[milestone-slug]-gap.md`.
  3. **Prompt the user to close or clear the context** after completion.

[Return to Top](#mikedirstat-planning-document)

## Progress Log / Notes

Newest entries first. Format: `**YYYY-MM-DD HH:MM** - [Entry description]` (24-hour time, date and time both required). Each entry notes work done, decisions, blockers or pivots, and links to the sections affected.

**2026-11-18 14:20** - **Published MikeDirStat 1.0.0** (build 2) at the user's request, to share with a friend. Same code as 0.1.0 (only the version, build and release notes changed, `e7db1eb`); notarized, DMG SHA-256 `f5b41869…d80e`; `verify-published.sh` passed for www and apex. An installed 0.1.0 will be offered 1.0.0 by Sparkle. [Milestone 17](#milestone-17-final-regression-and-release-candidate) now runs as a regression pass on a shipped version and must publish 1.0.1 (build 3) or later.

**2026-11-18 14:05** - **Published MikeDirStat 0.1.0** (build 1) at the user's request, ahead of [Milestone 17](#milestone-17-final-regression-and-release-candidate): https://www.iadev.net/mikedirstat/ (LymeDeploy `mikedirstat-downloads` release 0.1.0, id 1393). Built from `develop` after Milestone 15 (`c7f9073`), notarized, DMG SHA-256 `be814af7…b986`. `verify-published.sh` passed for www and apex (page, DMG, appcast, enclosure). Cloudflare: page and appcast are `DYNAMIC` (no purge needed); `screenshot.png` is cached for 4 hours, so a new screenshot needs a new file name or a purge. The website is now a product page with a screenshot of the 0.1.0 build scanning Xcode.app. **Milestone 17 must publish 0.1.1 (build 2) or later** (superseded: see the 1.0.0 entry above), which is also the first real Sparkle update over the internet.

**2026-11-18 13:55** - [Milestone 15](#milestone-15-polish-performance-and-accessibility) complete (93 min, Opus, main tree, `4e96392`; 111 core, 218 UI and 20 release tests pass). App icon and About panel, light and dark fixes, transitions with Reduce Motion, the scale-up zoom animation (implemented, P1-19), the full Settings window (units, tooltip toggle, treemap lighting), the launch location alert, sort and column restoration, accessibility labels and Tab/arrow-key navigation, and a menu bar audit. Carry-ins: the quit after an AX dump of a huge tree was quadratic AX work, fixed by bounding table AX children and `sizeThatFits` (12M-item walk now 0.97 s); "Scanned X of Y" reworded for clone overcount; memory 76.5 B/node at 12.06M items. Profiling: no main-thread stretch over 72 ms, 0 leaks. Findings: a Rescan briefly peaks near 111 B/node while the old tree is alive (BACKLOG, look at in M17); the worker's Copy Path checks overwrote the user's clipboard. Needs a person: Reduce Motion, Increase Contrast, VoiceOver speech (added to [Milestone 17](#milestone-17-final-regression-and-release-candidate)). Same session: the GitHub Actions workflow was removed at the user's request (no hosted CI; builds, tests and releases run on the Mac), the server folder, vdir and LymeDeploy project `mikedirstat-downloads` were created, and the website became a product page.

**2026-11-18 12:20** - [Milestone 16A](#milestone-16a-sparkle-auto-update) complete (32 min, Opus, committed on `develop` as `87096c8`; 111 core, 202 UI and 20 release tests pass). Sparkle 2.10.1 is linked by the app target only; a new `DirStatRelease` target holds the feed override rule, appcast generation and the staging checks (signature verified with CryptoKit). The framework is embedded and signed inside out with the XPC services removed (not needed unsandboxed); a real notarized 0.1.0 passed Apple, `spctl`, and the unchanged designated requirement check. Verified locally: 0.0.1 updated to 0.0.2 and relaunched with the same requirement, including mid-scan; a tampered DMG and a wrong-key appcast are refused; equal or lower versions say up to date; an unreachable feed is silent on scheduled checks. Beyond the plan: every non-release build carries `MDSUpdatesDisabled`. **User step:** back up the `mikedirstat` Sparkle key to the password manager (command in `CLAUDE.md`). Not verified: the unified log line for a rejected override (log not readable from the worker's shell; unit-tested).

**2026-11-18 10:40** - Added [Milestone 16A: Sparkle Auto-Update](#milestone-16a-sparkle-auto-update) at the user's request, before [Milestone 17](#milestone-17-final-regression-and-release-candidate), which now depends on it and gained an update check. Sparkle moved out of the Post-MVP Backlog. Decisions: a separate EdDSA key (`generate_keys --account mikedirstat`), Sparkle's own scheduler (no `latest.json` gate, since there is no Windows build), and the appcast published in the same LymeDeploy package as the DMG and page. Milestone 16A can run alongside Milestone 15.

**2026-11-18 03:20** - [Milestone 14](#milestone-14-testing-actions-and-end-to-end-correctness) complete, with the human gate bypassed (25 min, Sonnet, cherry-picked onto `develop`; 111 core tests and 202 UI tests pass). **Incident:** during the "actions while scanning" check the worker scanned the real home folder and pressed Command-Delete after the scan had finished, so the app moved the user's real `~/.lmstudio` (1.3 TB) to the Trash. The worker removed the empty folder LM Studio had recreated, moved the original back with `mv` (same-volume rename, nothing deleted), and the orchestrator confirmed it is back with its contents. LM Studio was running throughout and may need a restart. New rule for every later hands-on pass: never scan or act on real user folders with any action that changes files; destructive keys only on temp folders the worker created. Other results: end-to-end tests compare the model to a fresh scan after every trash, undo and redo; both context menus, Space, Command-Delete, Undo/Redo, hard links, zoom, Reveal, Copy Path, the cloud-only file and free space were all verified in the app. `RescanRestore.swift` now falls back to the nearest scanned ancestor (the bug found in Milestone 12). Put Back in Finder needs a person. Milestone 15 is paused until the user reviews the incident.

**2026-11-18 03:05** - [Milestone 12](#milestone-12-testing-treemap-and-extension-list) complete, with the human gate bypassed (26 min, Sonnet, cherry-picked onto `develop`; 110 core tests (5 perf tests skipped without `MDS_PERF=1`) and 167 UI tests pass). The 5M perf tests pass in release: finalize plus first frame 36 to 49 ms (budget 250). A committed reference image guards the renderer. Hands-on by automation on a 7.7M-item scan of `~/git` (the home folder was avoided to prevent privacy prompts): selection sync, zoom, breadcrumb, extension highlight, divider drag, stop-early scan and dark mode, with the zoom crossfade and the passive extension marker now seen in the app. Bug: after a rescan stopped early, the restored zoom points into an unscanned folder, so the treemap said "is empty". The message now says "was not scanned", and the restore fix in `Shell/RescanRestore.swift` was handed to [Milestone 14](#milestone-14-testing-actions-and-end-to-end-correctness). Needs a person: dragging the window frame (the divider drag was verified). Someone was using the Mac during the pass, so the worker deleted two captures showing other apps.

**2026-11-18 02:50** - [Milestone 13](#milestone-13-file-actions) complete (27 min, Opus, cherry-picked onto `develop`; 93 core tests and 162 UI tests pass). It adds Reveal in Finder, Quick Look, Copy Path, Move to Trash with no confirmation plus Undo and Redo, and the zoom commands, through one action layer (`app.actions: FileActions`). Trash API: `FileManager.trashItem`, because on macOS 26 it records Finder's Put Back location and `NSWorkspace.recycle` does not; macOS 15 is unverified, so a check was added to [Milestone 17](#milestone-17-final-regression-and-release-candidate) and Open Questions was updated. Rescan moved to Shift-Command-R because Command-R is Reveal in Finder ([Milestone 7](#milestone-7-app-shell-pick-and-scan-full-disk-access) item updated). It also fixed the status bar total and item count not updating after a trash. GUI check was by menu presses and screenshots only (`m13-*.png`); Space, Command-Delete, Escape and both context menus are unit-tested, and the [Milestone 14](#milestone-14-testing-actions-and-end-to-end-correctness) hands-on pass tries them. Only the worker's own temp files were trashed. Dispatched Milestone 14 (Sonnet) alongside Milestone 12.

**2026-11-18 02:30** - [Milestone 9](#milestone-9-testing-shell-and-tree) complete, with the human gate bypassed per the user (19 min, Sonnet, cherry-picked onto `develop`; 93 core tests and 130 UI tests pass; only test files changed). New tests: the full state-machine transition table, the Escape-routing combinations, real mid-scan root-moved and force-detach tests, and the status wording matrix. Hands-on items verified by automation on the Developer ID build: start screen, `MDSFixture` load, home scan, Escape ignored mid-scan, Stop and Command-Period with the banner, badge and "Incomplete", Rescan, column sorts, units, Command-N then Escape, eject with results loaded, and light/dark (`m9-*.png`). **Need a person** (unchecked): Wi-Fi-off scan, iCloud Remove Download, SMB share, the first-run Full Disk Access sheet in the app, and the privacy-protected wording with access revoked; steps are in the processed M9 summary. Findings for [Milestone 15](#milestone-15-polish-performance-and-accessibility): the app quit once with no crash report, after an accessibility dump of the main window with a 9M-item tree loaded (not reproduced on a small tree); on the fixture volume the status bar reads "Scanned 42.6 MB of 21.5 MB used" because clones count per file (clone policy a), so the wording needs a clamp or an explanation. The held-mouse check was weak (no rows needed to swap); the pause logic is unit-tested. Dispatched [Milestone 12](#milestone-12-testing-treemap-and-extension-list) (Sonnet).

**2026-11-18 02:15** - [Milestone 10](#milestone-10-treemap-view) complete (24 min, Opus, cherry-picked onto `develop` as `d47aa88`; build green, 93 core tests and 118 UI tests pass, including the extension list's color-match test against the new `TreemapPalette.slotColor(_:)`). Production layout and Core Graphics renderer on the Milestone 5 store, with overlays, double-click zoom and the breadcrumb. Locked budgets hold at 5M nodes: finalize plus first frame 45 ms (budget 250), full frame 18 ms (budget 50). Checked in the app under the GUI lock: click, outline, double-click drill-in, breadcrumb, highlight, re-render on resize, and hover. The zoom crossfade was not checked by eye; [Milestone 12](#milestone-12-testing-treemap-and-extension-list) covers it. Dispatched [Milestone 13](#milestone-13-file-actions) (Opus) alongside Milestone 9. Milestone 12 waits for Milestone 9 so only one testing milestone drives the app at a time.

**2026-11-18 01:55** - [Milestone 8](#milestone-8-directory-tree) complete (21 min, Opus, cherry-picked onto `develop`; build green, 104 UI tests and 77 core tests pass). Live `NSOutlineView` over `FileTree`. Expanding a folder with 100k children takes 97 to 114 ms in a release build (budget 200 ms). Checked in the app: a live home-folder scan, `/Applications` loaded with keyboard navigation, and a stopped scan in dark mode. That check found labels truncating early, which was fixed before the commit (`m8-scanning-light.png` predates the fix). Unit-tested only: Option-click to expand recursively, the pause in live re-sorting while scrolling or a menu is open, and the rescan restore; [Milestone 9](#milestone-9-testing-shell-and-tree) covers them. Dispatched Milestone 9 (Sonnet), human gate bypassed per the user.

**2026-11-18 01:50** - [Milestone 11](#milestone-11-extension-list) complete (11 min, Opus, cherry-picked onto `develop`; build green, 80 UI tests and 77 core tests pass). The extension list is an `NSTableView` with treemap palette swatches (gray outside the top 12), sortable columns, click to highlight, click again or Escape to clear, and a rebuild on `app.noteTreeMutated()`. If the last file of the highlighted extension is trashed, its row goes and the highlight clears; Undo brings the row back without the highlight. Checked in the app in light and dark mode (`m11-*.png` screenshots). The passive marker for the selected file's extension is unit-tested only, because the placeholder tree lists no files; [Milestone 12](#milestone-12-testing-treemap-and-extension-list) checks it in the app. Merge risk: the swatches read `TreemapPalette`, which [Milestone 10](#milestone-10-treemap-view) owns; a color-match test guards it.

**2026-11-18 01:45** - [Milestone 16](#milestone-16-build-and-release-pipeline) complete (45 min, Sonnet, cherry-picked onto `develop`; build green, all tests pass). A real notarized universal build ran end to end: Apple accepted the app and the DMG, both are stapled, Gatekeeper passes, and the Rosetta x86_64 `mds scan` smoke test passed. Staging and `pack-for-lymedeploy.sh --dry-run` work; nothing was pushed, published or sent to the server, and no live `lymedeploy` command was run. The CI workflow runs `./scripts/make-fixtures.sh` before `swift test` and skips cleanly if the images cannot be built; it is untested because there is no remote yet. Open items: the Full Disk Access grant surviving an update is proven on the signing side only (the designated requirement has no cdhash and matches the dev build), and the grant itself is a [Milestone 17](#milestone-17-final-regression-and-release-candidate) check; the DMG has no Finder background or icon layout; the public URL `https://www.iadev.net/mikedirstat/` is still assumed. Creating the remote and pushing wait for the user's go.

**2026-11-18 01:35** - [Milestone 6](#milestone-6-testing-scanner-correctness-and-performance) complete (32 min, Sonnet, cherry-picked onto `develop` as `0886307` and `af6ea94`; 77 core tests (3 perf tests run only with `MDS_PERF=1`) and 65 UI tests pass, Thread Sanitizer clean). Two core bugs were found and fixed: detaching a hard link owner directly counted the ownership move twice, and non-owner hard links drifted the logical totals on detach and reattach. `ScanRoot.resolve` now throws `.inaccessible` with the errno for an existing root that refuses `lstat` (the issue found in Milestone 7). Home folder (7.0M nodes): 24.7 to 26 s, 4.8x `du`; 77.4 B/node after finalize, under the 80 B/node budget by about 3%. Deviations: exFAT returns allocated sizes, so the fallback is tested with `ignoreAllocatedSize`; there is no base M-series Mac here, so the worker-count curve moves to [Milestone 17](#milestone-17-final-regression-and-release-candidate). The fixture tests skip with a message when the images are missing; CI must run `./scripts/make-fixtures.sh` first ([Milestone 16](#milestone-16-build-and-release-pipeline)).

**2026-11-18 01:15** - [Milestone 7](#milestone-7-app-shell-pick-and-scan-full-disk-access) complete (27 min, Opus, commit `b09e7c1`, fast-forwarded into `develop`; build green, 65 UI tests and 36 core tests pass). The pane contract is frozen in `Sources/DirStatUI/Shell/PaneContract.swift`. The worker checked the start screen, scan, Stop (toolbar, menu, Command-Period), the New Scan overlay, Escape, live unit switching, the volume-ejected banner and light/dark by automation, with screenshots in `.orchestrator/mikedirstat/screenshots/m7-*.png`. Drag and drop is unit-tested only. The user granted Full Disk Access during the session, so the first-run sheet is marked shown; to see it again, turn access off and run `defaults delete com.interappdev.mikedirstat fullDiskAccessSheetShown`. Core issue found: `ScanRoot.resolve` reports any `lstat` failure as missing; the UI works around it and [Milestone 6](#milestone-6-testing-scanner-correctness-and-performance) was asked to fix it. Hidden dev defaults: `-MDSAutoScanPath <path>` and `-MDSAppearance light|dark`. Dispatched Milestones 8, 10, 11 (Opus) and 16 (Sonnet) in parallel worktrees, with a lock file for anyone driving the app's interface.

**2026-11-18 00:45** - [Milestone 5](#milestone-5-core-model-and-parallel-scanner) complete (33 min, Opus, commit `7d387cb`; build green, 36 tests pass, Thread Sanitizer clean on the scanner and mutation gate tests). Measured against the locked budgets on the home folder (5.98M nodes): scan 24.5 s (4.4x `du`), peak memory 80.9 B/node, longest merge tick 7.4 ms, Stop 6 ms, finalize 38 to 47 ms (16 ms on the 5M synthetic tree), treemap layout plus render 12.1 ms. Memory right after finalize sits at the 80 B/node line (real names average 23 bytes); [Milestone 6](#milestone-6-testing-scanner-correctness-and-performance) re-measures and [Milestone 15](#milestone-15-polish-performance-and-accessibility) decides whether to tighten. Notes: the hard link key adds allocated size as a collision guard for `/`; `containsIncomplete` stays set after a detach; exFAT still returns allocated size, so the fallback is tested with `ScanOptions.ignoreAllocatedSize`. The spike engine moved to `mds scan spike`. Dispatched Milestones 6 (Sonnet) and 7 (Opus) in parallel, in separate worktrees.

**2026-11-18 00:05** - [Milestone 4](#milestone-4-spike-review-and-architecture-lock) signed off by the user: the cushion look is fine, clone policy (a) (plain allocated size, matching `du`, clones flagged) is accepted, and it is a go for [Milestone 5](#milestone-5-core-model-and-parallel-scanner). Applied the 27 edits from the Milestone 4 worker across Decisions, [Architecture Overview](#architecture-overview) (locked budgets: finalize 250 ms, treemap 50 ms, memory 104 B/node peak), Milestones 5, 6, 9, 10, 12, 13 and 17, the [Post-MVP Backlog](#post-mvp-backlog) and [Open Questions](#open-questions--assumptions). **User direction: bypass every human testing gate from here to the end.** In Milestones 9, 12, 14 and 17 the workers run the hands-on checklists themselves, driving the app by automation where they can, and record anything they cannot verify without a person; nobody waits for sign-off. Pushing and any live publish or `lymedeploy` run still need the user's explicit go. Dispatched Milestone 5 (Opus).

**2026-11-17 23:50** - [Milestone 4](#milestone-4-spike-review-and-architecture-lock) worker done (Opus, commit `9bb601d`): `architecture-decisions.md` written after uncontended re-runs that confirmed both spikes (treemap within 5%; home scan 24.7 s against 108 s for `du -sk`). One claim came out worse: requesting clone attributes costs 40% to 75% of scan speed, not about 40%. No budget missed; locked budgets set at about 5x the measured numbers (finalize 250 ms, treemap layout plus render 50 ms). The worker proposed 27 exact plan edits (kept in `.orchestrator/mikedirstat/processed/worker-summary-M4-architecture-lock.md`); they are applied only after the user signs off, because they depend on the clone policy answer. The three manual checks move to [Milestone 9](#milestone-9-testing-shell-and-tree). Waiting on the user's three answers: cushion look, clone policy (a), go or no-go.

**2026-11-17 18:50** - [Milestone 2](#milestone-2-spike-apfs-size-accuracy) complete (69 min, Opus, cherry-picked onto `develop` as `0f9fb21`; build green, 13 tests pass). Verdicts: `getattrlistbulk` scanner (matches `du -sk` on every fixture case and handles paths beyond `PATH_MAX`); clone policy (a), plain allocated size per file, because APFS private size is unusable with Time Machine local snapshots and costs about 40% scan speed; hard links counted once per (device, file ID), owned by the link with the smallest full path; the mount-status attribute is required (a device ID check alone double-counts `/System/Volumes/Data`); dedicated scanner threads, 8 workers, never all cores (32 workers is 4 to 10x slower); home folder of 6M entries scans in 23 s against 111 s for `du -sk`; the per-thread dataless I/O policy blocks downloads (reading a cloud-only file fails in 0.1 ms). Left open: no cloud-only folder or reachable network share on this Mac, so the iCloud item stays unchecked; the user runs three checks by hand (Wi-Fi off scan, cloud-only iCloud folder, SMB share; findings sections 8 and 10). Benchmarks overlapped Milestone 3's, so absolute times vary up to 1.5x. Dispatched [Milestone 4](#milestone-4-spike-review-and-architecture-lock) (Opus).

**2026-11-17 18:10** - [Milestone 3](#milestone-3-spike-treemap-rendering-at-scale) complete (29 min, Opus, commits `cdd7aa6` and `0b54621`, fast-forwarded into `develop`; build green, 10 tests pass). Every treemap and memory budget holds with a wide margin: at 5M nodes and 3000x1600, layout plus render takes 10.3 ms against a 150 ms budget; finalize about 30 ms; store 52 B/node including `sizeOrder` (budget 104); highlight 2.5 ms; hit test about 0.3 microseconds; resize settle 9 to 13 ms. Recommendation: Core Graphics renderer (Metal kept as fallback, shader compiled at runtime) with a 1 px² culling threshold. Gap for [Milestone 10](#milestone-10-treemap-view): extension matches folded into remainder tiles or culled folders are not highlighted. `mds bench` now times the treemap; check it against Milestone 2's scanner timing at merge. Findings: `spike-treemap-rendering-findings.md`.

**2026-11-17 17:45** - [Milestone 1](#milestone-1-project-foundation) complete (7 min, commit `d3baa8e`, Sonnet). Git repo on `develop` with `main` at the same commit, no remote. `Package.swift` declares all six targets; `swift build` and `swift test` green (XCTest, one test per test target). `make-app.sh` signs with `Developer ID Application: INTERAPP DEVELOPMENT, INC.`; ad hoc fallback with the `.dev` bundle ID verified. App window launches from `./scripts/run.sh`. `mds` stubs (`scan`, `bench`, `render`, `synth`) each in their own file. Notes: hardened runtime comes from `codesign --options runtime` (entitlements only set sandbox off); native-arch build only until Milestone 16. Dispatched Milestones 2 and 3 in parallel (Opus, separate worktrees).

**2026-11-17 17:08** - Planning interview and edge-case review folded into the plan. Interview decisions: repo at `~/git/mikedirstat` (private GitHub repo `mikedirstat`), bundle ID `com.interappdev.mikedirstat`, macOS 15+, local sign and notarize with CI limited to build and test, DMG published to the user's own server through LymeDeploy, progressive tree with the treemap drawn at scan end and Stop keeping partial results, treemap zoom with a breadcrumb, Trash with no confirmation plus Undo, decimal units with a binary setting. All 79 answers in `mikedirstat-edge-cases.md` were integrated as tasks and test items, tagged by ID, and every contradiction it listed was fixed (see [Milestone 5](#milestone-5-core-model-and-parallel-scanner), [7](#milestone-7-app-shell-pick-and-scan-full-disk-access), [10](#milestone-10-treemap-view), [13](#milestone-13-file-actions), [16](#milestone-16-build-and-release-pipeline), [17](#milestone-17-final-regression-and-release-candidate)). No milestones were added or renumbered; the store design changed (stable IDs, `sizeOrder`, soft delete, mutation gate, see [Architecture Overview](#architecture-overview)). [Open Questions / Assumptions](#open-questions--assumptions) now lists resolved decisions, vetoable defaults and the few open items. Nothing built yet and nothing committed. Next step: user moves the folder to `~/git/mikedirstat`, then [Milestone 1](#milestone-1-project-foundation).

**2026-11-17 16:35** - Planning document created. Folder was empty and not yet a git repo; nothing committed. Assumptions made without user input are listed in [Open Questions / Assumptions](#open-questions--assumptions). Next step: user reviews assumptions, then [Milestone 1](#milestone-1-project-foundation).

[Return to Top](#mikedirstat-planning-document)
