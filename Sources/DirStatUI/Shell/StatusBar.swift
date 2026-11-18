import DirStatCore
import SwiftUI

/// The bottom status bar (P1-33, P1-38, P1-40, P1-48, P1-49): scanned root, total, items,
/// duration, scan time and age, inaccessible counts by cause, and the volume extras. No
/// auto-refresh; the age line ticks once a minute.
struct StatusBar: View {
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 12) {
            rootLabel
            if app.state.isBusy {
                busySummary
            } else if app.result != nil {
                loadedSummary
            }
            Spacer(minLength: 8)
            extras
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var rootLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: app.isVolumeRoot ? "internaldrive" : "folder")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(app.root.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "")
                .truncationMode(.middle)
                .foregroundStyle(.primary.opacity(0.8))
        }
        .help(rootHelp)
        .layoutPriority(-1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scanned folder")
        .accessibilityValue(app.root.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "")
    }

    private var rootHelp: String {
        guard let root = app.root else { return "" }
        if root.wasSymlink { return "\(root.requestedPath) is a link to \(root.path)" }
        return root.path
    }

    private var busySummary: some View {
        let fmt = app.formatter
        return HStack(spacing: 12) {
            Sep()
            Text(app.state.isFinalizing ? "Finishing…" : "Scanning…")
            Text("\(fmt.string(app.progress.bytes)) · \(fmt.items(app.progress.items))")
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var loadedSummary: some View {
        let fmt = app.formatter
        let r = app.result!
        _ = app.refreshTick   // totals change after Move to Trash and Undo (noteTreeMutated)
        return HStack(spacing: 12) {
            Sep()
            Text(fmt.string(app.tree?.size[0] ?? r.totalAllocated))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.8))
            Text(fmt.items(Int(app.tree?.itemCount[0] ?? UInt32(r.itemCount))))
                .monospacedDigit()
            Text("in \(StatusWording.duration(r.scanSeconds))")
                .monospacedDigit()
            if let started = app.scanStartedAt {
                Sep()
                TimelineView(.everyMinute) { ctx in
                    Text(StatusWording.scanAge(scannedAt: started, now: ctx.date))
                        .monospacedDigit()
                }
            }
            if app.state.completeness?.isPartial == true {
                Text("Incomplete")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                    .help("The scan ended early. Marked sizes are lower bounds.")
            }
        }
        .help(summaryHelp(r, fmt))
        .accessibilityElement(children: .combine)
    }

    private func summaryHelp(_ r: ScanResult, _ fmt: SizeFormatter) -> String {
        var lines = [
            "\(fmt.items(r.itemCount)) in \(fmt.count(r.directoriesListed)) folders listed",
            "Allocated \(fmt.string(r.totalAllocated)), logical \(fmt.string(r.totalLogical))",
            "Scan took \(StatusWording.duration(r.scanSeconds))",
            "Changed during scan: \(fmt.count(r.changedDuringScan))",
        ]
        if r.cloudOnlyFolders > 0 { lines.append("Cloud-only folders (not downloaded): \(fmt.count(r.cloudOnlyFolders))") }
        if r.otherVolumes > 0 { lines.append("Other volumes, not scanned: \(fmt.count(r.otherVolumes))") }
        if r.hardLinkGroups > 0 { lines.append("Hard-linked files: \(fmt.count(r.hardLinkGroups)), counted once") }
        if r.incompleteFolders > 0 { lines.append("Folders not scanned: \(fmt.count(r.incompleteFolders))") }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var extras: some View {
        let fmt = app.formatter
        let notes = app.inaccessibleNotes
        HStack(spacing: 12) {
            TrashChip()
            if StatusWording.showsAccessReminder(access: app.fullDiskAccess, notes: notes) {
                HStack(spacing: 4) {
                    Image(systemName: "lock.open")
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(StatusWording.accessReminder)
                    Button("Grant Access") { FullDiskAccessProbe.openSystemSettings() }
                        .buttonStyle(.link)
                        .font(.system(size: 11, weight: .medium))
                }
                .help(StatusWording.accessReminderHelp)
            }
            ForEach(notes) { note in
                HStack(spacing: 4) {
                    Image(systemName: icon(note.cause))
                        .foregroundStyle(note.offersGrantAccess ? .orange : .secondary)
                        .accessibilityHidden(true)
                    Text(note.text).monospacedDigit()
                    if note.offersGrantAccess {
                        Button("Grant Access") { FullDiskAccessProbe.openSystemSettings() }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .medium))
                            .help("Open System Settings, Privacy & Security, Full Disk Access. The grant takes effect after relaunching MikeDirStat.")
                    }
                }
                .help(note.help)
            }
            if let r = app.result, r.sizesApproximate {
                Label(StatusWording.approximateSizes, systemImage: "approximately")
                    .labelStyle(TightLabel())
                    .help(StatusWording.approximateSizesHelp)
            }
            if app.isVolumeRoot, let used = app.volumeUsedBytes, app.result != nil, let tree = app.tree {
                Label(StatusWording.volumeCoverage(scanned: tree.size[0], used: used, formatter: fmt), systemImage: "chart.pie")
                    .labelStyle(TightLabel())
                    .monospacedDigit()
                    .help(StatusWording.volumeCoverageHelp(scanned: tree.size[0], used: used))
            }
        }
    }

    private func icon(_ cause: InaccessibleNote.Cause) -> String {
        switch cause {
        case .needsFullDiskAccess: return "lock.fill"
        case .protectedByMacOS: return "lock.shield"
        case .otherOwners: return "person.2"
        case .unreadable: return "exclamationmark.circle"
        }
    }
}

private struct Sep: View {
    var body: some View {
        Text("·").foregroundStyle(.quaternary).accessibilityHidden(true)
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(.tertiary).accessibilityHidden(true)
            configuration.title
        }
    }
}
