import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The start screen: mounted volumes, Choose Folder…, drag and drop, recents (P1-44, P1-51).
/// Shown full-window when nothing is loaded, and as an overlay over the results for New Scan
/// (P1-11).
struct StartScreen: View {
    @Environment(AppState.self) private var app
    /// Shown over results (New Scan): adds a close button and the Escape hint.
    let isOverlay: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                if let failure = app.startError ?? app.state.failure {
                    FailureCard(failure: failure)
                }
                VolumesSection()
                chooseRow
                RecentsSection()
            }
            .padding(.horizontal, 36)
            .padding(.top, isOverlay ? 30 : 44)
            .padding(.bottom, 32)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .topTrailing) {
            if isOverlay {
                Button {
                    app.dismissNewScan()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Back to the results (Esc)")
                .padding(14)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 60, height: 60)
                .padding(-5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                (isOverlay ? Text("New Scan", comment: "Title of the start screen shown over the current results.")
                           : Text(verbatim: "MikeDirStat"))
                    .font(.system(size: 22, weight: .semibold))
                (isOverlay ? Text("The current results stay until the new scan starts.")
                           : Text("Pick a volume or folder to see what takes up the space."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var chooseRow: some View {
        HStack(spacing: 14) {
            Button {
                app.chooseFolder()
            } label: {
                Label("Choose Folder…", systemImage: "folder.badge.plus")
                    .padding(.horizontal, 4)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("o", modifiers: .command)
            Text("or drop a folder anywhere in this window",
                 comment: "Start screen, to the right of the Choose Folder… button.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Sections

enum StartScreenWording {
    /// Tooltip of a volume or recent folder row.
    static func scan(_ path: String) -> String {
        String(localized: "Scan \(path)", bundle: .l10n,
               comment: "Tooltip of a volume or recent folder on the start screen. Scan is a verb; %@ is a path.")
    }
}

private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.4)
            .foregroundStyle(.secondary)
            .padding(.leading, 10)
    }
}

private struct VolumesSection: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(text: String(localized: "Volumes", bundle: .l10n, comment: "Start screen section title."))
            VStack(spacing: 2) {
                ForEach(app.volumes.volumes) { v in
                    VolumeRow(volume: v)
                }
                if app.volumes.volumes.isEmpty {
                    Text("No volumes found")
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.35)))
        }
        .animation(.easeOut(duration: 0.2), value: app.volumes.volumes)
    }
}

private struct VolumeRow: View {
    @Environment(AppState.self) private var app
    let volume: VolumeInfo
    @State private var hovering = false

    var body: some View {
        let fmt = app.formatter
        Button {
            app.scan(path: volume.path)
        } label: {
            HStack(spacing: 12) {
                VolumeIcon(path: volume.path)
                    .frame(width: 34, height: 34)
                    .overlay(alignment: .bottomTrailing) {
                        if volume.isNetwork {
                            Image(systemName: "network")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(3)
                                .background(Circle().fill(Color.accentColor))
                                .offset(x: 3, y: 3)
                        }
                    }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(volume.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        if volume.isStartup {
                            Text("Startup disk", comment: "Start screen, next to the name of the volume macOS started from.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 8)
                        Text(detail(fmt))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let f = volume.usedFraction {
                        CapacityBar(fraction: f)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovering ? Color.primary.opacity(0.07) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .help(StartScreenWording.scan(volume.path))
    }

    private func detail(_ fmt: SizeFormatter) -> String {
        if let a = volume.availableBytes, let t = volume.totalBytes {
            return String(localized: "\(fmt.string(a)) available of \(fmt.string(t))", bundle: .l10n,
                          comment: "Start screen, volume row. The first %@ is the free space, the second the capacity, such as 120 GB available of 500 GB.")
        }
        return volume.isNetwork
            ? String(localized: "Network volume", bundle: .l10n, comment: "Start screen, volume row, when the capacity of a network share is unknown.")
            : String(localized: "Capacity unknown", bundle: .l10n, comment: "Start screen, volume row, when the volume does not report its size.")
    }
}

/// The volume's Finder icon; a drive symbol when the volume refuses to be read (a share
/// mounted by another user returns a generic document icon).
private struct VolumeIcon: View {
    let path: String

    var body: some View {
        if Darwin.access(path, R_OK) == 0 {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
        } else {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.secondary)
        }
    }
}

/// A used-space bar, tinted when the volume is nearly full.
struct CapacityBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(4, geo.size.width * fraction))
            }
        }
        .frame(height: 5)
        .accessibilityLabel(String(localized: "\(percentText) used", bundle: .l10n,
                                   comment: "VoiceOver label of a volume's capacity bar. %@ is a percentage such as 42%."))
    }

    /// Whole percent, rounded half up as before, formatted for the user's locale.
    private var percentText: String {
        (Double(Int((fraction * 100).rounded())) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    private var tint: Color {
        fraction > 0.95 ? .red : fraction > 0.85 ? .orange : .accentColor
    }
}

private struct RecentsSection: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let entries = app.recents.entries
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: String(localized: "Recent", bundle: .l10n,
                                          comment: "Start screen section title: recently scanned folders."))
                VStack(spacing: 0) {
                    ForEach(entries) { e in
                        RecentRow(entry: e)
                    }
                }
            }
        }
    }
}

private struct RecentRow: View {
    @Environment(AppState.self) private var app
    let entry: RecentRoots.Entry
    @State private var hovering = false

    var body: some View {
        Button {
            app.openRecent(entry)
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: entry.exists ? NSWorkspace.shared.icon(forFile: entry.path)
                                            : NSWorkspace.shared.icon(for: .folder))
                    .resizable()
                    .frame(width: 18, height: 18)
                Text(displayName)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(parentPath)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if !entry.exists {
                    Text("Not found", comment: "Start screen, recent folder row: the folder no longer exists.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .opacity(entry.exists ? 1 : 0.45)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? Color.primary.opacity(0.07) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(entry.exists ? StartScreenWording.scan(entry.path)
                           : String(localized: "\(entry.path) no longer exists. Click to remove it from the list.", bundle: .l10n,
                                    comment: "Tooltip of a recent folder that no longer exists. %@ is its path."))
    }

    /// A volume root shows the volume's name ("Macintosh HD" rather than "/").
    private var displayName: String {
        app.volumes.volumes.first(where: { $0.path == entry.path })?.name ?? entry.name
    }

    private var parentPath: String {
        if app.volumes.volumes.contains(where: { $0.path == entry.path }) { return entry.path }
        let parent = (entry.path as NSString).deletingLastPathComponent
        return (parent as NSString).abbreviatingWithTildeInPath
    }
}

/// A non-modal message for a scan with nothing to show.
private struct FailureCard: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let failure: ScanFailure

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(failure.title).font(.headline)
                Text(failure.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if case .cannotRead(_, let e) = failure, e == EPERM, !app.fullDiskAccess.isGranted {
                    Button("Open Full Disk Access Settings") { FullDiskAccessProbe.openSystemSettings() }
                        .buttonStyle(.link)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.25)))
        .transition(Motion.slide(.top, reduceMotion))
    }

    private var icon: String {
        switch failure {
        case .rootMissing: return "questionmark.folder"
        case .notAFolder: return "doc"
        case .cannotRead: return "lock"
        case .otherUsersMount: return "person.2"
        case .empty: return "folder"
        }
    }
}
