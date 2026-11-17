# MikeDirStat

A native macOS disk usage visualizer: a live directory tree, a cushion-shaded treemap and a file type breakdown, for folders and whole volumes. Swift 6, macOS 15 and later.

Early development. Status and plan: `mikedirstat-plan.md`.

## Build and run

```bash
swift build
swift test
./scripts/run.sh        # builds, signs and opens build/MikeDirStat.app
swift run mds --help    # CLI harness
```

See `CLAUDE.md` for layout and conventions.
