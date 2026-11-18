# Release notes

One file per published version: `<version>.md` (Markdown) or `<version>.html`, never both.
`scripts/stage-release.sh` refuses to stage a release without one, and puts it in the
appcast, so Sparkle's update window shows it to everyone updating to that version.
