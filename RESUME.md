# MikeDirStat — Resume Prompt

## Project Overview

MikeDirStat is a native macOS clone of [WinDirStat](https://windirstat.net/). It scans a folder or volume and shows the result in three linked views: a directory tree, a cushion-shaded treemap and a file type list. It is written in Swift 6 (tools 6.0, strict concurrency) and targets macOS 15+, with no sandbox, Developer ID signing and notarization. Bundle ID `com.interappdev.mikedirstat`. Locked architecture (see `architecture-decisions.md`):

- **Scanner:** `getattrlistbulk` on min(8, performance cores) dedicated threads.
- **Sizes:** plain allocated size per file (clone policy a, matching `du`, clones flagged).
- **Store:** an `mmap` column store with stable IDs plus a `sizeOrder` permutation.
- **Treemap:** Core Graphics, with a 1 px² culling threshold.
- **UI:** a SwiftUI shell hosting AppKit `NSOutlineView` and `NSTableView`.

## Current Status

**Milestones 1 to 14 and 16 are done and merged on `develop`. The orchestrator is paused before Milestone 15 and is waiting on the user's decision after a trash incident.**

- **Incident in Milestone 14:** a test worker moved the user's real `~/.lmstudio` (1.3 TB) to the Trash during a hands-on check, then put it back with `mv`. The orchestrator confirmed it is back. LM Studio may need a restart.
- **Pending decision before resuming:**
  1. Resume, and have hands-on passes open only temp folders the worker created (recommended).
  2. Resume with automated tests only.
  3. Stop.
- **Human testing gates are bypassed** (user directive, 2026-11-18). Workers run hands-on checklists by automation and list what needs a person.
- **Still needs the user's explicit go:** creating the GitHub remote, pushing, and any live `lymedeploy` publish.
- **Tests:** build green; 111 core tests and 202 UI tests pass.

## What's Done

- **1 to 3:** foundation, APFS size spike, treemap spike.
- **4:** architecture lock, signed off by the user.
- **5 and 6:** core model and parallel scanner, plus its tests. Home folder of 7M nodes scans in about 25 s (4.8x `du`), at 77 B/node after finalize.
- **7 to 11:** app shell, scan flow, Full Disk Access, directory tree, treemap view, extension list.
- **9, 12, 14:** testing milestones, gates bypassed.
- **13:** file actions: Trash with Undo/Redo, Quick Look, Reveal, Copy Path, zoom commands. Rescan is Shift-Command-R.
- **16:** release pipeline. A notarized universal DMG was built for real; publishing is dry run only. CI workflow written, but untested because there is no remote.

## What's Next

1. Get the user's answer on how to resume (see Current Status).
2. Run `/iadev:orchestrator mikedirstat-plan.md` to resume the session. State is in `.orchestrator/mikedirstat/state.json`, and the prompt generator is `.orchestrator/mikedirstat/make_prompt.py` (spec JSON in, prompt file out).
3. Dispatch **Milestone 15: Polish, Performance and Accessibility** (Opus). Carry these notes in:
   - The app quit once with no crash report, after an accessibility dump with a 9M-item tree loaded.
   - On a clone-heavy volume the status bar reads "Scanned X of Y used" with X greater than Y; it needs a clamp or an explanation.
   - Memory is 77.4 B/node against an 80 B/node budget.
4. Then **Milestone 17: Final Regression and Release Candidate** (Sonnet). It includes:
   - the worker-count curve on a base M-series Mac;
   - a macOS 15 pass and a Put Back check on macOS 15;
   - checking that the Full Disk Access grant survives an update.
5. **Manual checks for the user:**
   - a scan with Wi-Fi off;
   - iCloud Remove Download on a folder, then a scan;
   - an SMB share scan;
   - the first-run Full Disk Access sheet;
   - the "protected by macOS" wording with access revoked;
   - dragging the window frame;
   - Put Back in Finder.

   Steps are in the processed M9, M12 and M14 summaries.

## Planning Docs

- `mikedirstat-plan.md`: master plan (17 milestones, tracker, progress log). Source of truth.
- `mikedirstat-edge-cases.md`: edge-case Q&As referenced by tag (P1-xx, P2-xx).
- `architecture-decisions.md`: locked decisions and budgets from Milestone 4.
- `spike-apfs-sizes-findings.md`, `spike-treemap-rendering-findings.md`: spike evidence.

## Key File Paths

```
~/git/mikedirstat/
├── Package.swift                 # single-writer; all targets declared
├── Sources/DirStatCore/          # Model/ (FileTree, SizeOrder, Mutation), Scan/ (ScanSession, Scanner), Treemap/
├── Sources/DirStatUI/            # AppState.swift (single-writer), Shell/ (PaneContract.swift), Tree/, Treemap/, Extensions/, Actions/
├── Sources/MikeDirStat/          # @main, Info.plist, entitlements
├── Sources/mds/                  # CLI: scan, bench, render, synth
├── Tests/                        # DirStatCoreTests, DirStatUITests
├── scripts/                      # make-app, run, make-fixtures, make-dmg, stage-release, pack-for-lymedeploy, verify-published
├── deploy/, website/, .github/   # LymeDeploy config, download page, CI
└── .orchestrator/mikedirstat/    # state.json, prompts/, processed/ summaries, screenshots/ (gitignored)
```

## Recent Git Log

```
c0e97fb Plan: mark Milestone 14 complete; record trash incident
577de92 Rescan restore: skip a zoom root the stopped scan never listed, fall back to the nearest scanned ancestor
cdb7757 Tests: end-to-end action correctness (trash, undo, redo against fresh scans, failure paths, menu matrix, fixture volume, random detach/reattach invariant)
3dae3b1 Plan: mark Milestone 12 complete
4970cdc Treemap and extension list testing: layout invariants, culling, hit test, renderer reference image, pane sync, perf budgets
2a13a6b Plan: mark Milestone 13 complete, start Milestone 14
20edd91 File actions: Reveal, Quick Look, Copy Path, Move to Trash with Undo and Redo, zoom commands (Milestone 13)
796f615 Plan: mark Milestone 9 complete, start Milestone 12
```

## Any Other Notes

- **Build and run:** `swift build`, `swift test`, `./scripts/run.sh`. Perf tests need `MDS_PERF=1` (local only). Fixtures: `./scripts/make-fixtures.sh` (`--clean` detaches all of them; never run it while other workers are active).
- **Hidden dev defaults:** `-MDSAutoScanPath <path>` and `-MDSAppearance light|dark`.
- **Workers:**
  - Run in worktrees.
  - The sandbox often refuses summary writes to the main repo, so check `<worktree>/.orchestrator/mikedirstat/` and copy summaries over.
  - Merge with `cherry-pick` and re-run the build in the main tree.
- **GUI lock:** take it with `mkdir .orchestrator/mikedirstat/gui.lock`. Only one worker drives the app at a time.
- **Hands-on safety rule (new):** never act on real user folders with any action that changes files. Trash and other destructive keys only on temp folders the worker created.
- **Attribution hook:** a PreToolUse hook blocks Bash commands containing "Claude" or "Anthropic", so use case-mangled grep patterns for attribution checks.
- **Full Disk Access:** the user granted it, and the first-run sheet is marked shown. Reset with `defaults delete com.interappdev.mikedirstat fullDiskAccessSheetShown` after revoking access.
- **Old worktrees:** spike and milestone worktrees remain under `.claude/worktrees/`, all merged. Clean them up with `git worktree remove` when convenient.
