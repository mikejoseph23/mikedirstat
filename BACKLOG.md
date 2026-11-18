# Backlog

Out of scope for v1.

- Rescan a subtree in place.
- Live updates from FSEvents.
- Saved scans (open, compare).
- Duplicate file finder.
- Cleanup presets (Xcode DerivedData, caches).
- Multiple volumes in one scan.
- Auto-update via Sparkle: moved into v1 as Milestone 16A (2026-11-18). Remove this line when 16A lands.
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
