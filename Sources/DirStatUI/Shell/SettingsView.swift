import DirStatCore
import SwiftUI

/// The Settings window (Command-Comma), with only what v1 needs: size units (decimal, or binary
/// with IEC labels), the logical-size tooltip, and the treemap lighting. Every setting applies
/// live: the tree, the extension list, the status bar, tooltips, the Trash chip and the start
/// screen all format through `AppState.formatter` (P1-52), and the treemap re-renders when the
/// lighting slider stops moving.
public struct SettingsView: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        @Bindable var prefs = app.preferences
        Form {
            Section("Sizes") {
                Picker("Units", selection: $prefs.units) {
                    ForEach(SizeUnits.allCases) { u in
                        Text(u.title).tag(u)
                    }
                }
                .pickerStyle(.radioGroup)
                LabeledContent("Example") {
                    Text(example)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Toggle(isOn: $prefs.showsLogicalSizeTooltip) {
                    Text("Show sizes in the Size column’s tooltip")
                    Text("On-disk and logical size, to the byte")
                }
            }
            Section("Treemap") {
                LabeledContent("Lighting") {
                    VStack(alignment: .trailing, spacing: 8) {
                        LightingPreview(lighting: prefs.treemapLighting)
                        HStack(spacing: 8) {
                            Text("Flat").font(.caption).foregroundStyle(.secondary)
                            Slider(value: $prefs.treemapLighting, in: CushionParams.lightingRange)
                                .labelsHidden()
                                .accessibilityLabel("Treemap lighting")
                                .accessibilityValue(lightingDescription(prefs.treemapLighting))
                            Text("Strong").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Restore Default") { prefs.treemapLighting = Preferences.defaultLighting }
                            .controlSize(.small)
                            .disabled(prefs.treemapLighting == Preferences.defaultLighting)
                    }
                    .frame(width: 250)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var example: String {
        let f = app.formatter
        return "1,500,000,000 bytes = \(f.string(1_500_000_000))"
    }

    private func lightingDescription(_ v: Double) -> String {
        "\(Int((v * 100).rounded())) percent of the default"
    }
}

/// A small cushion treemap drawn by the real renderer, so the slider shows what it does.
private struct LightingPreview: View {
    let lighting: Double
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    static let size = CGSize(width: 250, height: 64)

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: scale)
                    .resizable()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: LightingPreview.size.width, height: LightingPreview.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .accessibilityHidden(true)
        .task(id: lighting) {
            let w = Int(LightingPreview.size.width * scale), h = Int(LightingPreview.size.height * scale)
            let l = lighting
            image = await Task.detached(priority: .userInitiated) { LightingPreviewRenderer.render(width: w, height: h, lighting: l) }.value
        }
    }
}

/// Renders the Settings preview (off the main thread).
enum LightingPreviewRenderer {
    /// The preview tree is built once: a few hundred synthetic items, finalized.
    static func render(width: Int, height: Int, lighting: Double) -> CGImage? {
        let tree = previewTree
        let request = TreemapRequest(root: 0, width: width, height: height, lighting: lighting)
        guard case .frame(let f) = TreemapPipeline.render(tree: tree, order: tree.sizeOrder,
                                                          palette: TreemapPalette(tree: tree), request: request) else {
            return nil
        }
        return f.image
    }

    private static let previewTree: FileTree = {
        let (tree, _) = SyntheticTree.make(nodes: 240, seed: 11)
        tree.finalize()
        return tree
    }()
}
