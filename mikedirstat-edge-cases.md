# MikeDirStat Edge Cases and Gap Answers

Output of the "exhaust the gaps" phase for [mikedirstat-plan.md](mikedirstat-plan.md). Questions were generated and answered on the user's behalf, picking what a pragmatic solo developer shipping a polished v1 would pick. The plan itself has not been edited.

Interview decisions taken as fixed: Trash without confirmation plus ⌘Z Undo (#13); bundle ID `com.interappdev.mikedirstat` (#4); local sign and notarize, CI builds and tests only (#16); private repo `mikedirstat` (#17); progressive tree, treemap at scan end, Cancel keeps partial results (#7); macOS 15+ (#2); treemap zoom in v1 (#9); decimal units with a binary setting (#11); #6, #8, #10, #14 as drafted.

Each item lists the milestones it affects (M1 to M17, or BACKLOG). "Verify" means the answer rests on platform behavior that a spike or milestone must confirm before relying on it.

## NEEDS USER

1. **Repo location (before M1).** The plan runs `git init` in `~/Desktop/MikeDirStat` and bakes that absolute path into many checklist items. Every other repo lives under `~/git/`. Recommendation: move the folder to `~/git/mikedirstat` before M1 and let the folding agent rewrite the paths. (Checked: Desktop is not iCloud-synced on this Mac, so staying put is safe, just off-convention. `~/git/macdirstat` already exists and is a different thing.) See P1-56.
2. **Where the DMG is published (not blocking until M17).** A private repo means GitHub Releases cannot be the public download. Recommendation: M17 stops at a notarized DMG in `dist/`, and the hosting decision is made at ship time (it also fixes the Sparkle appcast URL later). See P1-57.

## Taste defaults picked (veto any of these)

Not blocking. These are calls made on the user's behalf that change visible behavior.

- Bare Escape no longer cancels a scan; Stop is the toolbar button and ⌘. (P1-10).
- Move to Trash and Undo are disabled while a scan is running (P1-05).
- Treemap double-click drills in one folder level per double-click (P1-13).
- Selecting something outside the zoomed folder widens the zoom to the common ancestor (P1-14).
- Single selection only in v1; multi-select trash goes to the backlog (P1-27).
- No "delete immediately" in v1, even on volumes without a Trash (P1-24).
- Move to Trash is disabled for cloud-only (dataless) files (P1-47).
- Binary mode uses IEC labels (KiB, MiB, GiB) (P1-52).

## Pass 1

### A. Progressive tree and scan lifecycle

**P1-01. The plan's store is renumbered and rolled up after the scan. How can the tree be read while the scanner is still writing?**

- **Answer:** Node IDs are assigned when a node is appended and never change. Each directory's direct children are appended as one block when its listing completes (the scanner already merges at directory granularity), so child ranges are contiguous with no renumber pass. During a scan the store is owned by the main actor: workers push completed directory batches onto a queue, and the main actor drains it on the progress timer with a time budget per tick (about 8 ms). *Updated in Pass 2:* size-descending child order comes from a separate permutation array, not physical order (P2-01), and the queue is bounded (P2-03).
- **Why:** Stable IDs let selection, expansion state and outline wrappers survive from scanning into loaded; main-actor ownership gives race freedom under Swift 6 strict concurrency without locks.
- **Affects:** M3, M4, M5, M8.

**P1-02. Do folders show sizes while the scan runs?**

- **Answer:** Yes. When a directory block is merged, its direct-file bytes and counts are added to every ancestor (cost is depth per directory, not per file). Live sizes are provisional: hard link ownership and any clone accounting settle in the finalize step, so subtotals can shift slightly at the end while the root total does not.
- **Why:** A tree that fills in with zero sizes would be useless for the whole scan.
- **Affects:** M5, M8.

**P1-03. Can a folder appear with only some of its children?**

- **Answer:** No. A directory is `pending` (found, not listed), `listed` (children known, descendants still scanning) or `complete`. Until listed it shows a small spinner and has no disclosure contents. A per-directory pending-descendant counter, rolled up with the sizes, drives the spinner and tells the scanner it is done when the root's count reaches zero.
- **Why:** All-or-nothing child lists keep the contiguous-range invariant and make "incomplete" well defined after Cancel.
- **Affects:** M5, M8.

**P1-04. The default sort is size descending, and sizes grow during the scan. Do rows jump around?**

- **Answer:** Expanded folders are re-sorted on a 1 second tick. Re-sorting pauses while the mouse is down, a context menu is open, or the tree was scrolled in the last second, and the selected row stays anchored at its screen position. Folders with more than about 50k children are re-sorted only at finalize.
- **Why:** Live order is the point of a progressive tree, but rows must not move under an active cursor.
- **Affects:** M8, M9.

**P1-05. Which actions work during a scan?**

- **Answer:** Reveal in Finder, Quick Look and Copy Path work. Move to Trash, Undo and all zoom commands are disabled until the scan reaches loaded (complete or partial).
- **Why:** Trash has no confirmation and rows are moving; it also avoids mutating a tree the scanner is still appending to.
- **Affects:** M13, M14.

**P1-06. The treemap is drawn only at the end. What fills the treemap and extension panes during a scan?**

- **Answer:** The treemap pane hosts the scan progress (counters, current path, progress bar, Stop). The extension pane shows a quiet "available when the scan finishes" placeholder. Extension stats and the palette are built once, at finalize.
- **Why:** The palette depends on the final ranking; colors that reshuffle mid-scan look broken. It also removes the need for a separate full-window progress screen now that the tree is live.
- **Affects:** M7, M10, M11.

**P1-07. Can progress be determinate?**

- **Answer:** For a volume-root scan, yes: bytes scanned over the volume's used bytes, clamped to 99% until finalize. Folder scans stay indeterminate.
- **Why:** Cheap, and a whole-disk scan is exactly where a real progress bar matters.
- **Affects:** M7.

**P1-08. What exactly does Cancel keep, and how is "incomplete" shown?**

- **Answer:** Cancel stops the workers. Directories still `pending` or mid-listing are flagged `incomplete` (a half-read listing is discarded), and ancestors get `containsIncomplete`. Finalize still runs on what exists: hard link owners, extension stats, treemap. UI: a half-circle badge beside every affected size with a "not fully scanned, lower bound" tooltip; a persistent banner "Scan stopped early. Marked sizes are lower bounds." with a Rescan button; "Incomplete" in the status bar and in the treemap breadcrumb bar.
- **Why:** Partial results are only safe to act on if every understated number is visibly marked.
- **Affects:** M5, M7, M8, M10, M9 (state machine tests).

**P1-09. Cancel before anything was listed, and resuming a cancelled scan?**

- **Answer:** If no directory has been listed, Cancel returns to the start screen (there is nothing to keep). Resume is not in v1; Rescan starts over. "Resume incomplete scan" goes to the backlog, since the pending-directory list makes it feasible later.
- **Why:** Resume doubles the scan state machine for a rare case.
- **Affects:** M7, BACKLOG.

**P1-10. How is a scan stopped?**

- **Answer:** The Stop toolbar button, the Stop Scan menu item, and ⌘. (the standard Mac cancel chord). Bare Escape does not stop a scan.
- **Why:** Escape also closes Quick Look and clears the extension highlight, and a stopped scan cannot be resumed. One stray Escape should not cost a ten-minute scan.
- **Affects:** M7, M9 (the hands-on item says "Cancel (button and Escape)").

**P1-11. New Scan (⌘N) or a dropped folder while results are on screen?**

- **Answer:** ⌘N shows the start screen as an overlay on the current results; the loaded tree is discarded only when a new scan actually starts, and Escape dismisses the overlay. Dropping a folder on the window starts scanning it immediately. Choosing a root while a scan is running stops and discards that scan. One window, one scan at a time; closing the window quits, with no prompt even mid-scan.
- **Why:** Protects a long scan from an accidental ⌘N without adding a confirmation dialog.
- **Affects:** M7.

**P1-12. Does a long scan survive display sleep and App Nap?**

- **Answer:** The scan holds a `ProcessInfo` activity (user initiated, idle system sleep disabled) from start to finalize. A lid-close sleep just pauses it; if a network volume is gone on wake, P1-41 handles it.
- **Why:** A whole-disk scan in a background window should not be throttled or put to sleep.
- **Affects:** M5 or M7.

### B. Treemap and zoom

**P1-13. Every treemap tile is a file. What does "double-click a folder to zoom in" mean?**

- **Answer:** Double-click drills one level: it zooms to the direct child folder of the current zoom root that contains the clicked tile. If the tile is a file sitting directly in the zoom root, nothing happens. Also provided: Zoom In (⌘+) jumps straight to the selected folder (or the selected file's parent), Zoom Out (⌘-) goes up one level, Reset Zoom (⌘0) returns to the scan root, and the tree context menu has "Zoom Treemap to Folder". Double-click in the tree keeps its standard expand and collapse behavior.
- **Why:** "The folder under the cursor" is ambiguous at every depth; one level per double-click is predictable and repeatable.
- **Affects:** M10, M13 (menus and shortcuts), M12.

**P1-14. The user is zoomed into a folder and then selects something outside it (tree click, arrow keys, Undo).**

- **Answer:** The zoom widens to the nearest common ancestor of the zoom root and the new selection. Selecting an ancestor of the zoom root widens to that ancestor. Extension highlighting never changes the zoom.
- **Why:** Keeps one invariant: the selected item is always visible in both panes. (As far as I recall this is also what WinDirStat does.)
- **Affects:** M10, M12 (selection sync tests).

**P1-15. Do the tree and extension list re-scope to the zoomed folder?**

- **Answer:** No. The tree always shows the whole scan, with a small magnifier glyph on the zoom root's row. The extension list keeps whole-scan totals and the palette never changes on zoom; highlighting lights only the tiles inside the zoomed region. Per-zoom extension stats go to the backlog.
- **Why:** Stable colors and numbers while zooming; re-scoping is a second feature.
- **Affects:** M8, M11, BACKLOG.

**P1-16. Where is the breadcrumb, and what happens when not zoomed?**

- **Answer:** A path bar sits permanently above the treemap (scan root through zoom root), every segment clickable. It is shown even when not zoomed, so the pane never changes height, and it carries the "Incomplete" label after a cancelled scan.
- **Why:** A bar that appears and disappears makes the treemap jump and re-render.
- **Affects:** M10.

**P1-17. Trashing while zoomed: an item inside the view, the zoom root itself, or the last item in it.**

- **Answer:** An item inside: the treemap re-lays out in place and the zoom stays. The zoom root itself: selection moves to a neighbor, so P1-14 widens the zoom to the parent. Zoom root left empty: stay there and show the empty state; the breadcrumb still works and Undo puts the item back in view.
- **Why:** No special cases; each outcome falls out of the selection rule.
- **Affects:** M10, M13, M14.

**P1-18. The selected item has no visible rectangle (zero bytes, or culled below a pixel).**

- **Answer:** The overlay computes the item's exact rectangle on demand by walking the layout from the zoom root. If it is smaller than about 3 px, a minimum-size marker ring is drawn there. Zero-byte items outline their parent's region. Clicking a culled area selects the deepest node that was actually drawn, which may be a folder.
- **Why:** Selecting a small file in the tree should still show where it lives, and zoom is how the user gets a closer look.
- **Affects:** M10, M12 (hit-test round trip must allow folder results).

**P1-19. When is zoom unavailable, and how does the transition look?**

- **Answer:** Zoom is disabled during a scan, on files, and on zero-byte folders. It is allowed on packages and in partial results. The new view renders off the main thread and then crossfades in (about 150 ms, no animation under Reduce Motion). A scale-up animation from the folder's rectangle is an M15 polish item only if time allows.
- **Why:** Crossfade is nearly free and hides the render latency.
- **Affects:** M10, M15.

### C. Move to Trash and Undo

**P1-20. How does the model support Undo without a rescan?**

- **Answer:** Soft delete. Trashing marks the subtree's root as a tombstone and subtracts its totals from the ancestors and from the extension stats; the nodes stay in the store. Undo clears the tombstone and adds the totals back. The M5 mutation API becomes detach and reattach instead of remove. Memory is reclaimed only by a new scan.
- **Why:** Undo becomes exact and costs the same as the trash did, with no rescan and no ID churn.
- **Affects:** M5, M6, M13, M14.

**P1-21. What does Undo do on disk, and what if the world changed in between?**

- **Answer:** The trash call's resulting URL is stored with the original URL and node ID. Undo moves the item back and never overwrites. Failures leave the model untouched, drop that undo entry, and say where the item is, with a "Show in Trash" button: something now exists at the original path; the original parent folder is gone; the volume is not mounted; the item is no longer at its Trash URL. *Updated in Pass 2:* if the item is missing from the Trash but an item of the same kind is back at the original path (Finder's Put Back was used), Undo just reattaches it in the model (P2-05). Undo selects the restored item.
- **Why:** With no confirmation on trash, Undo must be the safe direction: never destroy anything to restore something.
- **Affects:** M13, M14.

**P1-22. Redo, and how long does the undo stack live?**

- **Answer:** Redo (⇧⌘Z) is supported; it is the same code path as trash. The stack is unlimited and belongs to the loaded tree: it is cleared on New Scan, Rescan and quit, silently. The items stay in the Trash, so nothing is lost. The menu item reads "Undo Move to Trash of “name”" and works from any pane.
- **Why:** `NSUndoManager` gives redo almost free; node IDs in the stack are meaningless after a rescan.
- **Affects:** M13.

**P1-23. The plan says trashing a file should change Finder's available space by the file's size. Does it?**

- **Answer:** No. Moving to the Trash frees nothing until the Trash is emptied. After a trash, the tree total drops (the item is no longer under that folder) and a status bar chip shows "In Trash this session: 1.2 GB" with an Open Trash button. The M14 hands-on check must change to: available space is unchanged after trashing and rises by about that amount after Empty Trash. If the scan root contains the Trash folder, its row is not updated until a Rescan. No Empty Trash command in v1 (it needs Finder automation permission); backlog.
- **Why:** The plan's check would fail on a correct build; the chip tells the user the one thing they still have to do.
- **Affects:** M13, M14, BACKLOG.

**P1-24. Volumes without a Trash, read-only volumes, and items already in a Trash.**

- **Answer:** Read-only volumes are detected up front and Move to Trash is disabled with a tooltip. If the trash call reports the volume has no Trash (common on network shares), show "This volume has no Trash. Delete the item in Finder." No "delete immediately" in v1. Move to Trash is disabled for nodes inside a Trash folder (`~/.Trash`, `/.Trashes`).
- **Why:** Permanent delete without confirmation is the one unrecoverable action; it needs its own flow and can wait.
- **Affects:** M13, M14, BACKLOG.

**P1-25. Does Finder's Put Back really work for items this app trashes?**

- **Answer:** Unvalidated. The plan asserts it, but Put Back metadata has historically been written by Finder, not by `FileManager.trashItem`. M13 must test it on macOS 15 and 26, and compare against `NSWorkspace.recycle`. Use whichever gives Put Back; if neither does, ship anyway (our own Undo covers the session) and remove the Put Back claim from the M14 checklist and the README.
- **Why:** In-app Undo is the promised feature; Put Back is a bonus that must not be claimed untested.
- **Affects:** M13, M14.

**P1-26. After a trash the selection moves to a neighbor. What about holding ⌘⌫ down?**

- **Answer:** Key-repeat events for ⌘⌫ are ignored (`isARepeat`). Each trash needs its own key press.
- **Why:** Auto-advance plus key repeat plus no confirmation would empty a folder in two seconds.
- **Affects:** M13.

**P1-27. Can several items be selected and trashed at once?**

- **Answer:** Not in v1. `SelectionModel` holds one node, and all three panes are built on that. Multi-select goes to the backlog.
- **Why:** Multi-selection touches every pane, the treemap overlay and the undo grouping; auto-advancing selection makes one-at-a-time cleanup fast enough.
- **Affects:** BACKLOG.

**P1-28. Hard links, and clone families if M4 picks clone-aware accounting.**

- **Answer:** Trashing the owning link reassigns the bytes to a surviving link using the M4 rule, evaluated over non-tombstoned links only; Undo re-runs the same rule, so ownership returns to where it was. The hard link group table therefore has to outlive the scan. If clone-aware accounting is chosen, shared blocks move to a surviving family member by the same mechanism. The UI says "No space freed: other links to this file remain."
- **Why:** One deterministic rule in both directions means Undo needs no saved ownership state.
- **Affects:** M4, M5, M13, M14.

**P1-29. Trash on special nodes, and what is checked just before trashing?**

- **Answer:** Disabled for: the scan root, inaccessible nodes, mount point nodes, dataless items (P1-47). Allowed for: symlinks (the link only), packages, folders that contain inaccessible children, folders marked incomplete (the badge is visible; more than the shown size goes). Right before trashing, the item must still exist and still be the same kind (file or folder); otherwise abort with a note. File ID is not compared, because a normal atomic save replaces it. Permission failures and locked files show the system error; there is no privilege escalation.
- **Why:** The path is what the user chose; the cheap check catches the dangerous mismatch without false alarms.
- **Affects:** M13, M14 (menu validation tests).

**P1-30. Trash and Undo for iCloud Drive and other file-provider items.**

- **Answer:** All trash and restore operations run through `NSFileCoordinator` on a serial background queue, with the model updated on completion.
- **Why:** File providers expect coordinated moves, and coordination can block, so it must never run on the main thread.
- **Affects:** M13.

### D. Permissions and access

**P1-31. There is no API for "do I have Full Disk Access". How is it detected?**

- **Answer:** Probe a file that only Full Disk Access can read (the user's `~/Library/Application Support/com.apple.TCC/TCC.db`, with `~/Library/Safari` as a second probe). Open succeeds: granted. `EPERM`: not granted. Anything else: unknown, treated as not granted but worded softly. The probe runs at launch and at every scan start. It normally also makes the app appear in the Full Disk Access list, so the user only flips a switch. Verify in M7.
- **Why:** The standard heuristic, and it never triggers a prompt.
- **Affects:** M7.

**P1-32. What actually happens on "Scan Anyway" without Full Disk Access?**

- **Answer:** macOS shows its own consent prompts as the scanner reaches Desktop, Documents, Downloads, iCloud Drive, removable and network volumes, and (macOS 14 and later) other apps' data under `~/Library/Containers`, which may recur. Each prompt blocks only the worker that hit it; the rest keep scanning. A denied prompt becomes an inaccessible folder. The first-run sheet says this plainly: "Without Full Disk Access, macOS will ask about each protected folder." The sheet appears once; after that only the status bar item remains.
- **Why:** The prompts cannot be suppressed or batched, so the honest move is to warn and keep scanning.
- **Affects:** M7, M9.

**P1-33. "Inaccessible" has two causes. Does "Grant Access" fix both?**

- **Answer:** No, and the UI separates them. `EPERM` (privacy protection): "N folders need Full Disk Access" with the Grant Access link. `EACCES` (POSIX permissions, such as other users' homes or root-only system folders): "M folders belong to other users or the system", no action offered. No run-as-root in v1. Inaccessible folders show "—" in Size, not zero. The M17 check "zero inaccessible items" becomes "zero folders needing Full Disk Access". *Updated in Pass 2:* wording when access is already granted (P2-07). Verify the errno split in M2.
- **Why:** A Grant Access link that cannot fix the count teaches users to distrust it.
- **Affects:** M2, M5, M7, M17.

**P1-34. A worker is blocked in a system call (consent prompt, dead network mount). Can Cancel still return in 200 ms?**

- **Answer:** Yes, by not waiting. Cancellation is checked between directories; a worker stuck in a system call is abandoned, and its late result is dropped using a scan generation token. A new scan can start immediately. The M5 rule "leaves no running tasks" gets this one exception, and the M6 cancellation test asserts on returned state and descriptors, not thread count.
- **Why:** A blocked system call cannot be interrupted, and the user must never wait on one.
- **Affects:** M5, M6.

**P1-35. Full Disk Access is granted while the app is running, or revoked later.**

- **Answer:** A grant takes effect after relaunch. macOS offers its own "Quit & Reopen", which will kill a running scan; that is accepted. After relaunch the probe reports granted. Revocation is caught by the probe at the next scan start and shows the status bar item, not the sheet.
- **Why:** The system owns this flow; fighting it adds fragile code.
- **Affects:** M7.

**P1-36. Dev builds and the release build share a bundle ID. Do they fight over the Full Disk Access grant?**

- **Answer:** `make-app.sh` auto-discovers the Developer ID Application identity from the keychain, the way mikedown's `packages/desktop/deploy/build-mac.sh` does, so dev and release builds satisfy the same code requirement and share one grant. If no identity is found it falls back to ad hoc signing **and** switches the bundle ID to `com.interappdev.mikedirstat.dev`, so an unstable signature never disturbs the release's grant or preferences.
- **Why:** Grant once, keep it across rebuilds, and never let an ad hoc build poison the real entry.
- **Affects:** M1, M16.

**P1-37. The user runs the app straight from the DMG.**

- **Answer:** On launch, if the bundle is on a read-only volume or under an `AppTranslocation` path, show a one-time alert: "Move MikeDirStat to Applications before granting Full Disk Access", with Quit and Continue Anyway.
- **Why:** A grant made to a translocated copy does not stick, which looks like the app forgetting its permission.
- **Affects:** M15, M17.

### E. Volumes

**P1-38. A network share or a non-APFS disk (exFAT, HFS+) is chosen as the root.**

- **Answer:** Allowed when chosen explicitly; never entered as a nested mount. The scanner checks which attributes each entry actually returned. If allocated size is missing it falls back to logical size rounded up to the volume block size and the status bar says "sizes approximate on this volume". Hard link and clone logic simply do not trigger where the filesystem has neither. Add a small exFAT image to `make-fixtures.sh` to test the fallback.
- **Why:** External drives are a main use for a disk analyzer, and silently wrong sizes are worse than labeled approximate ones.
- **Affects:** M2, M5, M6.

**P1-39. Mount points found inside the scan root.**

- **Answer:** They appear as flagged, zero-size, non-expandable nodes labeled "Other volume, not scanned", with "—" in Size. Detection uses the directory mount-status attribute where available, with a device ID comparison as fallback and the Data volume firmlinks as the allowed exception for `/`. Scanning `/Volumes` therefore yields a self-explanatory list of such nodes. Add a nested mount to the fixture. Verify in M2.
- **Why:** A visible skipped node answers "where did my external drive go" without a dialog.
- **Affects:** M2, M5, M6, M8.

**P1-40. The scanned total for the startup volume is lower than "used" in About This Mac.**

- **Answer:** For volume-root scans the status bar reads "Scanned X of Y used", and a tooltip lists the usual gap: local snapshots and purgeable space, the other volumes in the container (including swap under `/System/Volumes/VM`, skipped per #6), and inaccessible folders. No synthetic "Unknown" or "Free Space" nodes in v1; backlog.
- **Why:** The gap is expected and large enough to look like a bug unless it is named.
- **Affects:** M7, M17, BACKLOG.

**P1-41. The volume is ejected or drops off the network mid-scan.**

- **Answer:** The scanner watches for unmount notifications on the root volume and, on a burst of errors, re-checks that the root is reachable. If it is gone the scan ends the same way Cancel does: partial results kept and marked incomplete, with the banner "Volume was disconnected." The same path handles a root folder deleted mid-scan. Actions then fail individually with "volume not available".
- **Why:** One "ended early" path with a reason, instead of thousands of per-file errors or a third state.
- **Affects:** M5, M7, M9.

**P1-42. The scan stalls on a dead mount without failing.**

- **Answer:** A watchdog notices when no counter has moved for 10 seconds and shows "Waiting on a slow volume or a macOS permission prompt…" with the stuck path. Stop stays responsive (P1-34).
- **Why:** A frozen counter with no explanation reads as a hang.
- **Affects:** M7.

**P1-43. The volume goes away after the scan has loaded.**

- **Answer:** The tree stays. A banner says the volume is no longer connected, and actions fail gracefully. If it is remounted, everything works again because actions resolve by path. The app holds no open descriptors after a scan, so it never blocks an eject.
- **Why:** The scan is still useful as a record, and nothing needs to be invalidated.
- **Affects:** M7, M13.

**P1-44. Which volumes does the start screen list?**

- **Answer:** Browsable, non-hidden volumes (no Preboot, VM, Recovery, Update). Network volumes are shown with a network badge and no capacity bar when capacity is unknown. Free space uses the "available for important usage" figure so it matches Finder. The list updates live on mount, unmount and rename.
- **Why:** Matching Finder's numbers avoids the first "this app is wrong" impression.
- **Affects:** M7.

**P1-45. Time Machine backup volumes.**

- **Answer:** Not special-cased in v1. HFS+ backups use directory hard links that cannot be created in a test fixture, so any handling would ship untested. The README lists it as a known limitation (totals may be inflated); backlog.
- **Why:** Untestable code for a niche target is worse than a documented gap.
- **Affects:** M15 (README), BACKLOG.

### F. iCloud and offline

**P1-46. How is "a scan never downloads anything" guaranteed, including for cloud-only folders?**

- **Answer:** Scanner threads turn off dataless materialization with the per-thread I/O policy (`setiopolicy_np`, `IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES`), so listing a cloud-only folder fails fast instead of fetching. Such a folder becomes a flagged, zero-size, non-expandable node labeled "In iCloud, not downloaded". M2 verifies with the network off and by watching for provider activity. The same applies to Dropbox, OneDrive and Google Drive under `~/Library/CloudStorage`.
- **Why:** Listing a dataless directory is the quiet way a scanner pulls gigabytes down, and attribute-only reads do not protect against it.
- **Affects:** M2, M5, M6, M8.

**P1-47. Which actions are allowed on cloud-only items?**

- **Answer:** Reveal in Finder and Copy Path work. Quick Look is disabled (it would download the file). Move to Trash is disabled for dataless files and cloud-only folders; it is allowed for ordinary folders that merely contain some. The Size tooltip reads "1.2 GB in iCloud, zero bytes on this Mac".
- **Why:** Trashing a cloud-only file frees no local space and deletes it from every device, which is the opposite of what a disk cleanup tool is for.
- **Affects:** M13, M14, M8.

### G. Data consistency

**P1-48. Files are created, deleted and renamed while the scan runs.**

- **Answer:** The result is a best-effort snapshot. An entry that vanishes between listing and descending is dropped silently and counted in a separate "changed during scan" figure shown only in the scan summary tooltip; it is not an inaccessible item. Directory opens are descriptor-relative with no-follow and directory-only flags, so an entry swapped for a symlink or a file mid-scan is treated as vanished and never followed. No APFS snapshot scanning (it needs root).
- **Why:** "Inaccessible" should mean the user can do something about it; churn is not that. The plan's M5 text says vanished entries become flagged nodes, which this replaces.
- **Affects:** M5, M6.

**P1-49. The scan is an hour old. Does the app say so, and what if an action hits something that is gone?**

- **Answer:** The status bar shows the scan time and age ("Scanned 14:32, 25 min ago"). There is no auto-refresh (FSEvents is backlog). When any action finds its item missing, the app walks up to the topmost missing ancestor, detaches that node from the model with a brief note, and creates no undo entry.
- **Why:** Staleness is fine when it is labeled, and one missing folder should be cleaned up once, not once per child.
- **Affects:** M7, M13.

**P1-50. Rescan: what carries over?**

- **Answer:** The old tree is discarded when the rescan starts (holding two would double memory) and the new one fills in progressively. Carried over by path: selection, expanded folders, sort order, and the zoom root (restored at finalize, falling back to the deepest ancestor that still exists). Cleared: the undo stack, the "In Trash this session" chip, the extension highlight.
- **Why:** Rescan should feel like a refresh, not a reset.
- **Affects:** M7, M8, M10.

**P1-51. Odd roots: a symlink to a folder, a file, a package.**

- **Answer:** A symlink chosen as the root is resolved once (the user picked it on purpose) and the resolved path is displayed; nothing below it is ever followed. A dropped file is refused with "Drop a folder or volume". A package (`.app`) dropped on the window is scanned like a folder. A recent whose path no longer exists is shown dimmed and removed when clicked.
- **Why:** `/tmp` and friends are symlinks; refusing them would be pedantic, following them deeper would be wrong.
- **Affects:** M5, M7.

### H. Display, units and the extension list

**P1-52. What do sizes look like in binary mode, and for nodes with no real size?**

- **Answer:** Binary mode uses IEC labels (KiB, MiB, GiB) through a small custom formatter, since Foundation's binary style still prints "MB". The setting applies live everywhere: tree, extension list, status bar, tooltips, start screen bars. Inaccessible and other-volume nodes show "—"; dataless items show "Zero bytes" with the cloud badge; incomplete folders show their size with the half-circle badge.
- **Why:** If both modes print "GB", a screenshot or bug report is ambiguous by 7%.
- **Affects:** M8, M9 (formatting tests), M15.

**P1-53. What counts as an extension?**

- **Answer:** The text after the last dot, lowercased, if it is 1 to 16 characters, contains at least one letter and no whitespace. Otherwise the file goes in `(no extension)`. A name that starts with a dot and has no other dot has no extension. `archive.tar.gz` counts as `gz`.
- **Why:** Without a rule, hash-suffixed cache files and version-numbered names flood the list with thousands of junk types.
- **Affects:** M5, M6.

**P1-54. M11 says selecting a file "selects that file's extension row", and also that selecting a row highlights every file of that type. Does clicking one file light up the whole treemap?**

- **Answer:** No. There are two separate states. The extension row of the selected file gets a passive marker and is scrolled into view. The highlight is set only by the user clicking a row in the list, and cleared by clicking it again or by Escape.
- **Why:** As written the two items contradict; a treemap that flashes on every file click would be unusable.
- **Affects:** M7 (`SelectionModel`), M11, M12.

**P1-55. Do colors or the highlight change after a trash or an undo?**

- **Answer:** The palette is assigned at finalize and frozen for the life of the loaded tree, even if the ranking shifts. If the last file of the highlighted extension is trashed, its row disappears and the highlight clears; Undo brings the row back but not the highlight.
- **Why:** A color that changes meaning mid-session destroys the legend.
- **Affects:** M10, M11, M13.

### I. Repo, build, signing and CI

**P1-56. Does the project stay in `~/Desktop/MikeDirStat`?**

- **Answer:** **NEEDS USER.** Recommended: move to `~/git/mikedirstat` before M1. The plan hard-codes the Desktop path in M1, M2, M3, M4 and the hands-on checklists, so moving later means rewriting them twice.
- **Why:** It is the user's folder to move; convention says `~/git/`, and nothing technical forces it (Desktop is not iCloud-synced here).
- **Affects:** M1 and every absolute path in the plan.

**P1-57. With a private repo, where is the release published, and which notary credentials are used?**

- **Answer:** Hosting is **NEEDS USER** at ship time; M17 ends with a notarized DMG in `dist/`. For notarization, `make-dmg.sh` reuses an existing `notarytool` keychain profile, probing the same names mikedown's script does (`mikedown-notary`, then `lymescribe-notary`), overridable with `NOTARIZE_PROFILE`. The profile belongs to the Apple account, not the app.
- **Why:** No new credentials to create, and hosting does not block any build milestone.
- **Affects:** M16, M17.

**P1-58. What does CI do now that it holds no certificates and the repo is private?**

- **Answer:** Both workflows only run `swift build` and the unit and fixture tests. Remove the M16 item that wires signing behind secrets and produces a release artifact. Thread Sanitizer and the 5M-node performance assertions run locally (and at M17), not in CI. Workflows cancel superseded runs.
- **Why:** macOS runner minutes are billed at a steep multiplier on private repos (check the current rate), and benchmark timings on shared runners are noise.
- **Affects:** M6, M12, M16, M17.

**P1-59. Which toolchain and OS does CI use, given local is Xcode 27.1 on macOS 26 and the target is macOS 15?**

- **Answer:** Set `swift-tools-version` to 6.0 and run CI on a macOS 15 runner image if GitHub still offers one. That keeps the code off language features the oldest usable Xcode lacks, and runs the tests on the minimum supported OS for free. If no such image exists, pin the oldest available and note the gap.
- **Why:** Otherwise macOS 15 support is a claim nobody ever exercises.
- **Affects:** M1, M16.

**P1-60. The fixture mounts at the fixed name `/Volumes/MDSFixture`.**

- **Answer:** Automated tests attach their own copy at a temporary mount point with `-nobrowse` and detach in teardown even on failure; the fixed name is reserved for the hands-on script. `make-fixtures.sh --clean` detaches leftovers. The `chmod 000` case is skipped when running as root.
- **Why:** A second attach silently becomes "MDSFixture 1" and every path assertion fails for a reason unrelated to the code.
- **Affects:** M2, M6, M9, M14.

**P1-61. The build is universal, but can the Intel slice be tested at all?**

- **Answer:** Not natively: the estate's only Intel Mac (2017 iMac) cannot run macOS 15. Keep the universal build, add an M17 smoke run of the x86_64 slice under Rosetta (`arch -x86_64`), and state "Intel builds are lightly tested" in the README. M17 also adds one hands-on pass on macOS 15 (a Mac still on Sequoia, or a VM).
- **Why:** The slice is free to build and almost certainly works, but an untested claim should be labeled.
- **Affects:** M15 (README), M16, M17.

## Pass 2

Follow-ups raised by the Pass 1 answers.

### A. Store, concurrency and finalize

**P2-01. P1-01 forbids renumbering, but the treemap layout wants each directory's children in size-descending order. Where does that order come from?**

- **Answer:** A separate `sizeOrder` permutation (one 32-bit entry per node, grouped by parent) built in parallel at finalize. After a trash or undo, only the sibling groups along the ancestor chain are re-sorted. It adds 4 bytes per node to the budget. This amends P1-01 and replaces the M5 "renumber" item and the M3 "children pre-sorted" assumption.
- **Why:** Physically sorting blocks would change IDs at the exact moment selection and expansion need them stable.
- **Affects:** M3, M4, M5, M10.

**P2-02. The main actor owns the store, but treemap layout runs off the main thread and trash mutates the tree.**

- **Answer:** After finalize the store is read-only except through a mutation gate: a mutation first cancels any in-flight layout or render and waits for it to stop (layout checks cancellation often, so this is milliseconds), then mutates on the main actor, bumps a generation number and starts a new layout. Results from an older generation are discarded.
- **Why:** Copying a 5M-node tree per render is not affordable, and a lock on every node read is slower and easier to get wrong.
- **Affects:** M5, M10, M13.

**P2-03. What if the scanner produces batches faster than the main actor drains them?**

- **Answer:** The handoff queue is bounded; workers block when it is full. The drain takes as many batches as fit in its time budget per tick and raises the budget while a backlog exists. M6 records main-thread time spent merging during a home-folder scan.
- **Why:** Unbounded queues turn a slow UI into a memory spike.
- **Affects:** M5, M6.

**P2-04. Tombstoned nodes still sit inside their parent's child range. Who has to know?**

- **Answer:** Every consumer skips them: child counts, sorted views, `sizeOrder`, layout, hit testing, path lookup, extension stats, item counts. M6's "subtree removal" tests become detach and reattach tests, and the M14 invariant test covers arbitrary sequences of both: a fresh roll-up over non-tombstoned nodes must equal the incrementally maintained totals.
- **Why:** Soft delete is only cheap if it is impossible to forget; one invariant test makes it so.
- **Affects:** M5, M6, M8, M10, M14.

**P2-05. Undo finds the item missing from the Trash because the user already used Finder's Put Back.**

- **Answer:** If an item of the same kind exists at the original path, Undo treats it as restored and just reattaches the node. Only if nothing is there does it fail with "no longer in the Trash". This amends P1-21.
- **Why:** The user's intent is satisfied; an error would be technically true and practically wrong.
- **Affects:** M13, M14.

**P2-06. Nested trashes: a file is trashed, then its parent folder, then things change outside the app.**

- **Answer:** Strict last-in-first-out order guarantees the folder is restored before the file inside it. If an ancestor was detached as vanished (P1-49), undo entries for its descendants are dropped at that moment. Trash and restore are asynchronous (P1-30), so they are serialized on one queue, the undo entry is registered on completion, and Trash, Undo and Redo are disabled while one is in flight.
- **Why:** Undo entries that can never succeed should not sit in the menu.
- **Affects:** M13, M14.

**P2-07. With Full Disk Access granted, some folders still return `EPERM`.**

- **Answer:** Those are system data vaults and SIP-protected locations. When the probe says access is granted, remaining `EPERM` folders are counted as "protected by macOS" with no Grant Access link. The link appears only when the probe says access is missing. This amends P1-33.
- **Why:** Offering a fix that is already applied is the same trust problem P1-33 set out to avoid.
- **Affects:** M7, M17.

**P2-08. Three answers (P1-34 abandoned workers, P1-46 per-thread I/O policy, the plan's own starvation question) all lean one way. Does that settle the concurrency model?**

- **Answer:** Treat dedicated scanner threads as the default going into M4, with Swift concurrency only for orchestration. M2 should try to disprove it, not start neutral. Abandoned threads exit when their system call returns; a new scan gets a fresh pool.
- **Why:** Blocking system calls, thread-scoped policy and abandonment are all awkward or unsafe on the cooperative pool.
- **Affects:** M2, M4, M5.

**P2-09. What happens between "scan finished" and "loaded", and are actions available?**

- **Answer:** A short finalizing state: hard link owners, `sizeOrder`, extension stats, first treemap render. Budget is 1 second at 5M nodes, measured in M6 and M12. The tree stays scrollable; Trash, Undo and zoom unlock only at loaded.
- **Why:** Finalize rewrites subtotals, so it is the last moment the tree is not safe to mutate.
- **Affects:** M5, M6, M7, M12.

**P2-10. Hard link ownership is "deterministic", but a cancelled scan saw only some links, and some files have links outside the scan root.**

- **Answer:** The owner rule runs over the links that were seen. The M6 determinism test applies to complete scans only. When a file's link count exceeds the links seen in the scan, trashing its last seen link shows "Other links to this file exist outside the scanned folder; emptying the Trash will not free its space."
- **Why:** The scan cannot know about links it never visited, but it does know they exist.
- **Affects:** M5, M6, M13.

### B. UI interactions

**P2-11. Does the common-ancestor rule (P1-14) make keyboard browsing in the tree feel jumpy while zoomed?**

- **Answer:** Accepted. Only a user-made selection widens the zoom; hover, highlight and the passive extension marker never do. There is no zoom lock and no zoom history in v1. The first click of a double-click selects the file (the tree scrolls to it) and the second drills in, which leaves the selection valid inside the new zoom root.
- **Why:** A second mode ("locked zoom") costs more than the occasional widen.
- **Affects:** M10, M12.

**P2-12. Computing an exact rectangle on demand (P1-18) means re-running layout along the path. What if a folder on that path has a million children?**

- **Answer:** The lookup runs off the main thread with the same generation gate, and the marker appears when ready. It reuses the last layout's per-directory results where they were not culled.
- **Why:** The 16 ms overlay budget applies to items that are already laid out, not to a cold lookup.
- **Affects:** M10.

**P2-13. Rescan restores expansion by path (P1-50), but the new tree arrives progressively.**

- **Answer:** The remembered paths form a pending set that is resolved on each refresh tick as nodes appear, and anything unresolved is dropped at finalize. Selection is restored the same way; zoom at finalize.
- **Why:** Waiting for the end would leave the tree collapsed for the whole rescan.
- **Affects:** M8.

**P2-14. Escape no longer stops a scan (P1-10). What does Escape still do, and is there any overlap?**

- **Answer:** In order: close Quick Look if open; dismiss the New Scan overlay if open; otherwise clear the extension highlight. During a scan there is no highlight, so Escape is inert outside those two cases. Escape never zooms out.
- **Why:** One key, one obvious meaning per state.
- **Affects:** M7, M11, M13.

**P2-15. The "In Trash this session" chip (P1-23): how is it kept honest?**

- **Answer:** It adds on trash and redo, subtracts on undo, and resets on New Scan and Rescan. Hard-linked or shared-clone items that free nothing add zero. Open Trash opens the Trash directory appropriate for the last trashed item's volume.
- **Why:** The chip is a promise about reclaimable space, so it must not count bytes that will not come back.
- **Affects:** M13.

### C. Build and test

**P2-16. Performance assertions leave CI (P1-58), but M6 and M12 list them as tests.**

- **Answer:** They stay in the test suite behind an environment flag (`MDS_PERF=1`) and are run locally in M6 and M12 and again in M17. CI never sets the flag.
- **Why:** One suite, two profiles, no duplicated benchmark code.
- **Affects:** M6, M12, M16, M17.

**P2-17. If an ad hoc dev build uses the `.dev` bundle ID (P1-36), which build do the Full Disk Access hands-on checks run against?**

- **Answer:** M9's hands-on runs the Developer ID signed dev build with the real bundle ID, so the grant made there carries to the release. `make-app.sh` prints which identity and bundle ID it used. M17 re-checks on the installed release.
- **Why:** Testing the permission flow on a throwaway identity proves nothing about the shipped one.
- **Affects:** M1, M9, M17.

**P2-18. A `swift-tools-version` of 6.0 (P1-59) against a local Swift 6.4: any conflict with the plan's "Swift 6 language mode, strict concurrency"?**

- **Answer:** None. Swift 6 language mode and strict concurrency exist from 6.0. The rule for workers is: no language or standard library feature newer than what the CI image compiles.
- **Why:** CI then enforces the floor automatically.
- **Affects:** M1, Worker Rules.

## Plan text these answers contradict

For the agent folding this in. Each line is plan wording that is now wrong, with the item that replaces it.

| Plan location | Current wording | Replaced by |
|---------------|-----------------|-------------|
| M1 | Bundle ID `com.mikejoseph.mikedirstat` | Interview #4, P1-36 |
| M1 | `SIGN_ID` falls back to ad hoc | P1-36 (auto-discover identity; ad hoc switches to `.dev` ID) |
| M3 | Children pre-sorted by size descending | P2-01 |
| M5 | Finalization pass renumbers children | P1-01, P2-01 |
| M5 | Vanished entries become flagged nodes | P1-48 |
| M5 | Mutation API removes a subtree | P1-20, P2-04 |
| M5 | Cancellation leaves no running tasks | P1-34 |
| M7 | Cancel returns to the start screen; Escape shortcut | P1-08, P1-09, P1-10 |
| M7 | Scan progress as its own UI | P1-06 |
| M9 | "Cancel (button and Escape) returns to the start screen" | P1-08, P1-10 |
| M11 | Selecting a file selects its extension row | P1-54 |
| M12 | Performance tests with CI margins | P1-58, P2-16 |
| M13 | "Using the system trash so Finder's Put Back works" | P1-25 |
| M14 | Freed amount matches Finder's available space | P1-23 |
| M16 | `main` workflow produces a signed release artifact behind secrets | P1-58 |
| M17 | "Zero inaccessible items" after granting access | P1-33, P2-07 |
| Post-MVP Backlog | Zoom, live partial tree, Undo listed as post-MVP | Interview #7, #9, #13 |
| Post-MVP Backlog | (additions) | Resume incomplete scan, multi-select, delete immediately, Empty Trash, per-zoom extension stats, Unknown and Free Space nodes, Time Machine volumes |
