import SwiftUI

/// Persistent banners above the panes: partial results (P1-08, P1-41) and the scanned volume
/// going away after load (P1-43).
struct BannerStack: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if app.state.isLoaded && !app.isRootVolumeConnected {
                Banner(icon: "externaldrive.badge.xmark", tint: .red,
                       text: String(localized: "The volume is no longer connected. The results stay on screen; actions work again once it is reconnected.",
                                    bundle: .l10n, comment: "Banner above the panes after the scanned volume was ejected or disconnected."),
                       action: nil)
            }
            if case .loaded(.partial(let reason)) = app.state {
                Banner(icon: reason == .stopped ? "stop.circle" : "exclamationmark.triangle",
                       tint: .orange, text: reason.bannerText,
                       action: (String(localized: "Rescan", bundle: .l10n,
                                       comment: "Verb. Button in the banner about a scan that ended early."), { app.rescan() }))
            }
        }
        .animation(Motion.fade(0.2, reduceMotion), value: app.state)
        .animation(Motion.fade(0.2, reduceMotion), value: app.isRootVolumeConnected)
    }
}

private struct Banner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let icon: String
    let tint: Color
    let text: String
    let action: (String, () -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let action {
                Button(action.0, action: action.1)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(tint.opacity(contrast == .increased ? 0.2 : 0.09))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Notice", comment: "VoiceOver label of a banner above the panes."))
        .transition(Motion.slide(.top, reduceMotion))
    }
}

/// The first-run Full Disk Access sheet, shown once (P1-32).
struct FullDiskAccessSheet: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 34, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("See every folder with Full Disk Access")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Optional, and you can change it any time in System Settings.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("macOS keeps apps out of Mail, Messages, Safari, other apps' data and similar folders unless you grant Full Disk Access. Without it, those folders are counted as inaccessible and the totals come out low.")
                Text("Without Full Disk Access, macOS will ask about each protected folder.")
                    .fontWeight(.medium)
                Text("MikeDirStat only reads sizes and names. It never opens, uploads or changes your files, and it never downloads cloud-only files. After granting access, quit and reopen MikeDirStat.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Scan Anyway") { app.dismissFullDiskAccessSheet(openSettings: false) }
                    .keyboardShortcut(.cancelAction)
                Button("Open System Settings") { app.dismissFullDiskAccessSheet(openSettings: true) }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 460)
    }
}

/// A short-lived message near the bottom of the window.
struct ToastView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String

    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
            .transition(Motion.slide(.bottom, reduceMotion))
    }
}
