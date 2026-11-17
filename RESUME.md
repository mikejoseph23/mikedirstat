# MikeDirStat — Resume Prompt

## Project Overview

MikeDirStat is a native macOS clone of [WinDirStat](https://windirstat.net/): scan a folder or volume, then explore it through three linked views (directory tree, cushion-shaded treemap, file type list). It's written from scratch in Swift 6: a SwiftUI shell, AppKit `NSOutlineView` for the tree, and a treemap drawn in Core Graphics or Metal. It targets macOS 15+, is not sandboxed, and is signed with Developer ID and notarized. Bundle ID `com.interappdev.mikedirstat`. We decided against forking `michaelstromberg/macdirstat` (thin, abandoned Rust/egui code).

## Current Status

**Planning is done; no code exists yet. Start Milestone 1.**

- The plan is written and was refined through an interview plus a two-pass edge-case review (79 Q&As folded into the milestones).
- The folder was moved from `~/Desktop/MikeDirStat` to `~/git/mikedirstat`, which satisfies Milestone 1's precondition.
- Not a git repo yet; Milestone 1 runs `git init -b develop`.

## What's Done

- MVP scope and architecture decisions (`mikedirstat-plan.md` → Decisions Already Made)
- Interview decisions: Trash with no confirmation plus ⌘Z Undo; tree fills in progressively and the treemap is drawn at scan end; Cancel keeps partial results; treemap double-click zoom with a breadcrumb; decimal units with a binary setting; private repo `mikedirstat`; sign and notarize locally (CI only runs tests); DMG published to the licensing/download server (LymeDeploy)
- Edge-case review: `mikedirstat-edge-cases.md`

## What's Next

1. **Milestone 1: Project Foundation** (Sonnet): git init on `develop`, `Package.swift` declaring all targets, `make-app.sh` with stable Developer ID signing, empty app window, `mds` CLI skeleton, project `CLAUDE.md`, `BACKLOG.md`, `README.md`.
2. **Milestones 2 and 3 in parallel** (Opus): the APFS size accuracy spike and the treemap rendering at scale spike.
3. **Milestone 4: user go/no-go gate.** This locks the architecture and clone accounting, and replaces the planned performance budgets with measured ones.
4. Use `/iadev:orchestrator` on `mikedirstat-plan.md` to dispatch milestones.

**Still open (see the plan's Open Questions):** the public download URL (assumed `https://www.iadev.net/mikedirstat/`), whether the app is free or licensed (assumed free), whether Finder's Put Back works for items the app trashes, the CI macOS runner image, and a macOS 15 test machine for Milestone 17.

## Planning Docs

- `mikedirstat-plan.md`: master plan with 17 milestones, a progress tracker, worker rules and parallel groups
- `mikedirstat-edge-cases.md`: edge-case Q&As (IDs like P1-08 are referenced in plan tasks)

## Key File Paths

```
~/git/mikedirstat/
├── mikedirstat-plan.md        # the plan; start here
├── mikedirstat-edge-cases.md  # edge-case answers referenced by the plan
└── RESUME.md
```

Reference repos: `~/git/mikedown` (bundle ID pattern, `packages/desktop/deploy/build-mac.sh` signing identity discovery) and `~/git/mac-resource-monitor` (SwiftPM + bundle script layout).

## Recent Git Log

None; not a repo yet.

## Any Other Notes

- Don't touch `~/git/macdirstat`; it's a different project.
- Full Disk Access grants are tied to the code signature, so dev builds sign with the same Developer ID (see Milestone 1).
