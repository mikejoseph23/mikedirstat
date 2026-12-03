# MikeDirStat

A native macOS disk usage visualizer: a live directory tree, a cushion-shaded treemap and a file type breakdown, for folders and whole volumes. Swift 6, macOS 15 and later, universal (Apple silicon and Intel).

Download page: <https://www.iadev.net/mikedirstat/>. Open source under the [MIT license](LICENSE). Plan and status: `mikedirstat-plan.md`.

## What it does

- **Scan** a volume or any folder (start screen, Choose Folder, drag and drop, recents). The tree fills in while the scan runs; Stop keeps what was found, marked as incomplete. Rescan from scratch keeps the selection, the open folders and the zoom.
- **Tree:** name, size, % of parent with a bar, item count, modified date; sorted by size, any column sorts, columns can be hidden, moved and resized.
- **Treemap:** squarified, cushion-shaded, colored by file type, drawn when the scan ends. Double-click (or Command-Plus) zooms in, the path bar and Command-Minus zoom out, Command-0 resets. Selection follows the tree both ways.
- **File types:** bytes, share and file count per extension, with its treemap color. Click a type to light up its files in the treemap; Escape clears it.
- **Actions:** Reveal in Finder (Command-R), Quick Look (Space or Command-Y), Copy Path (Option-Command-C), Move to Trash (Command-Delete, no confirmation) with Undo and Redo (Command-Z, Shift-Command-Z). Totals, treemap and file types update at once; the status bar shows what is in the Trash this session.
- **Correct sizes:** allocated size like `du`, hard links counted once, symlinks never followed, other volumes not entered, cloud-only (iCloud) files never downloaded.
- **Full Disk Access:** optional; without it protected folders are counted as inaccessible and listed by cause.
- **Settings** (Command-Comma): decimal or binary units (KiB, MiB, GiB), applied live everywhere; the Size column's on-disk and logical size tooltip; treemap lighting from flat to strong.
- **Updates:** Check for Updates in the app menu (Sparkle, signed appcast). Dev builds never check.
- **Keyboard and VoiceOver:** Tab and Shift-Tab move between the tree, the file types and the treemap; arrow keys move the treemap's selection and Return zooms in; Command-Up Arrow selects the enclosing folder. Rows read their states (incomplete, cloud-only, other volume, hard link). Reduce Motion and Increase Contrast are respected. Window, split, column and sort state persist across launches.

## Known limitations

- **Time Machine backup volumes** are not special-cased. Their directory hard links are counted for every path, so totals for a backup disk may be inflated.
- **APFS clones** are counted in full for every copy, like `du`, so a clone-heavy folder can show more than it occupies, and trashing a clone may free less than its size (the tooltip says so).
- **Intel builds are lightly tested.** The universal binary's x86_64 slice is smoke-tested under Rosetta on Apple silicon; there is no native Intel test Mac that runs macOS 15.
- **Put Back:** items go to the Trash through `FileManager.trashItem`, which writes Finder's Put Back records (checked on macOS 26). Finder's Put Back itself was not exercised by hand, and macOS 15 is unverified. In-app Undo is the supported way back.
- When scanning `/`, a few Data-volume-only folders that no firmlink reaches are not counted; the status bar's "Scanned X of Y used" tooltip explains the gap.
- Run it from Applications. A copy launched straight from the disk image asks to be moved first, because a Full Disk Access grant made to it does not stick.

## Build and run

```bash
swift build
swift test
./scripts/run.sh                         # builds, signs and opens build/MikeDirStat.app
swift run mds --help                     # CLI harness: scan, bench, render, synth, release
./scripts/draw-app-icon.swift Sources/MikeDirStat/AppIcon.icns   # regenerate the app icon
```

Releases are signed and notarized locally (`scripts/make-dmg.sh`, `scripts/stage-release.sh`, `scripts/pack-for-lymedeploy.sh`); see `CLAUDE.md` for layout, conventions and the release steps.
