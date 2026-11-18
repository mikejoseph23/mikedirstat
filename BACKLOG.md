# Backlog

Out of scope for v1.

- Rescan a subtree in place.
- Live updates from FSEvents.
- Saved scans (open, compare).
- Duplicate file finder.
- Cleanup presets (Xcode DerivedData, caches).
- Multiple volumes in one scan.
- "Automatically check for updates" checkbox in Settings, bound to Sparkle's `automaticallyChecksForUpdates` (left out of Milestone 16A to keep it out of `DirStatUI`).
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
- Rescan memory spike: right after a Rescan of a large tree the footprint briefly rises by about 450 MB (12M items: 903 MB to 1.35 GB for under a quarter second) before the old tree is released. A fresh scan peaks at its final size. Find what allocates while the old tree is still alive (Milestone 15 finding).
- A treemap tile grid option for flat lighting (WinDirStat's grid lines), so same-colored neighbors stay apart at any setting.
