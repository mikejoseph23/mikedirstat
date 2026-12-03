import DirStatCore
import SwiftUI

/// Scan progress, hosted in the treemap pane while scanning and finalizing (P1-06, P1-07).
/// Counters come from `AppState.progress`, sampled on the shell's timer (not per file).
/// Compact enough for a short pane (about 200 pt); centered when there is room.
struct ScanProgressView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let p = app.progress
        let fmt = app.formatter
        let finalizing = app.state.isFinalizing
        VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    (finalizing ? Text("Finishing up…", comment: "Scan progress title while the scan is being finalized.")
                                : Text("Scanning \(app.rootDisplayName)", comment: "Scan progress title. %@ is the name of the folder or volume."))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(statusLine(p))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    app.stop()
                } label: {
                    Label(String(localized: "Stop", bundle: .l10n, comment: "Verb. Toolbar button that stops the scan."),
                          systemImage: "stop.fill")
                }
                .disabled(!app.canStop)
                .help("Stop the scan and keep what was found (⌘.)")
            }

            Group {
                if let f = app.progressFraction {
                    ProgressView(value: f)
                } else {
                    ProgressView()
                }
            }
            .progressViewStyle(.linear)
            .controlSize(.small)

            HStack(spacing: 0) {
                Counter(value: fmt.count(p.items),
                        caption: String(localized: "Items", bundle: .l10n, comment: "Scan progress, caption under the number of items found."))
                Divider().frame(height: 28)
                Counter(value: fmt.string(p.bytes),
                        caption: String(localized: "Size", bundle: .l10n, comment: "Scan progress, caption under the total size found so far."))
                Divider().frame(height: 28)
                Counter(value: fmt.count(p.directories),
                        caption: String(localized: "Folders", bundle: .l10n, comment: "Scan progress, caption under the number of folders found."))
            }
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.quaternary.opacity(0.45)))

            Group {
                if app.isStalled && !finalizing {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "hourglass")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Waiting on a slow volume or a macOS permission prompt…")
                                .font(.system(size: 12, weight: .medium))
                            Text(currentPath(p))
                                .font(.system(size: 10.5).monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.orange.opacity(0.11)))
                    .transition(.opacity)
                } else {
                    Text(finalizing ? String(localized: "Settling hard links and building the color legend", bundle: .l10n,
                                             comment: "Scan progress, while the scan is being finalized.")
                                    : currentPath(p))
                        .font(.system(size: 10.5).monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity)
                        .help(currentPath(p))
                }
            }
            .frame(minHeight: 32)
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.2), value: app.isStalled)
    }

    private func statusLine(_ p: ProgressSnapshot) -> String {
        var parts: [String] = []
        if let f = app.progressFraction {
            // Whole percent, rounded down, formatted for the user's locale.
            let percent = (Double(Int((f * 100).rounded(.down))) / 100).formatted(.percent.precision(.fractionLength(0)))
            parts.append(String(localized: "\(percent) of used space", bundle: .l10n,
                                comment: "Scan progress of a volume. %@ is a percentage such as 42%: how much of the volume's used space was scanned."))
        }
        parts.append(StatusWording.duration(p.elapsed))
        return parts.joined(separator: " · ")
    }

    private func currentPath(_ p: ProgressSnapshot) -> String {
        guard !p.currentPath.isEmpty else { return app.root?.path ?? "" }
        return p.currentPath
    }
}

private struct Counter: View {
    let value: String
    let caption: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
