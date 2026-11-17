# MikeDirStat

Native macOS disk usage visualizer (tree, treemap, extension list). Swift 6, SwiftUI shell, AppKit `NSOutlineView` tree. SwiftPM only, no Xcode project. Planning doc: `mikedirstat-plan.md`; edge cases: `mikedirstat-edge-cases.md`. Not related to `~/git/macdirstat`.

## Build and run

```bash
swift build                 # debug build, all targets
swift test                  # all tests
./scripts/make-app.sh       # assemble and sign build/MikeDirStat.app
./scripts/run.sh            # make-app.sh, then open the app
swift run mds --help        # CLI harness: scan, bench, render, synth
```

`make-app.sh` signs with `SIGN_ID` if set, else the first `Developer ID Application` identity in the keychain (a stable signature keeps the Full Disk Access grant). With no identity it signs ad hoc and uses bundle ID `com.interappdev.mikedirstat.dev`. It always prints the identity and bundle ID used.

## Layout

```
Package.swift            all targets declared up front (single-writer file)
Sources/
  DirStatCore/           scanner, tree store, extension stats, treemap layout, cushion renderer (no AppKit/SwiftUI)
  DirStatUI/             SwiftUI shell, AppKit outline view, treemap view, view models, actions
  MikeDirStat/           thin executable: @main, Info.plist, entitlements
  mds/                   CLI harness: scan, bench, render, synth (one file per subcommand)
Tests/
  DirStatCoreTests/
  DirStatUITests/
scripts/                 make-app.sh, run.sh, later: make-fixtures.sh, make-dmg.sh, stage-release.sh, ...
deploy/                  later: deploy.yaml (LymeDeploy project), web.config
website/                 later: index.html (download page)
```

`Package.swift` and `Sources/DirStatUI/AppState.swift` are single-writer files; do not edit while another worker is active.

## Toolchain floor

`swift-tools-version` is 6.0. Use no language or standard library feature newer than what the CI image compiles, even though the local toolchain is newer.

## Git

- Work directly on `develop`. Never create feature branches. `main` is reserved for releases.
- No AI attribution anywhere in git: commit messages, trailers, PR text, tags. Check the message before committing.
- Commit completed work without asking. **Never push** without the user's say-so.
- Never commit `.claude/settings.local.json`.
- Prefer CLI tools over MCP tools.

## Files and docs

- `CLAUDE.md`, `RESUME.md`, `BACKLOG.md` live at the repo root permanently. Never move, rename or archive them.
- Working files stay in the repo root while in use; file them into folders only when done.
- Other markdown uses lowercase-hyphenated names (`my-doc.md`). Caps only for `CLAUDE.md`, `RESUME.md`, `BACKLOG.md`, `README.md`, and repo-standard files.
- ZOMBIE-prefixed commented code blocks are intentional. Do not delete them.
- Markdown: escape dollar signs as `\$`; blank lines before and after lists.

## Testing

Do not chase 100% coverage. Test consequential code (scanner correctness, size accounting, layout math, data transformations, critical workflows). Skip trivial getters and pass-throughs. Keep tests current with the code.

## Permissions

Day-to-day account is non-admin. `sudo` commands must be run as the admin account (`macadmin`); say so when giving them.
