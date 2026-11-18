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
                    Text(finalizing ? "Finishing up…" : "Scanning \(app.rootDisplayName)")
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
                    Label("Stop", systemImage: "stop.fill")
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
                Counter(value: fmt.count(p.items), caption: "Items")
                Divider().frame(height: 28)
                Counter(value: fmt.string(p.bytes), caption: "Size")
                Divider().frame(height: 28)
                Counter(value: fmt.count(p.directories), caption: "Folders")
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
                    Text(finalizing ? "Settling hard links and building the color legend" : currentPath(p))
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
        if let f = app.progressFraction { parts.append("\(Int((f * 100).rounded(.down)))% of used space") }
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
