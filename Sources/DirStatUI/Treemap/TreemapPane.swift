import DirStatCore
import SwiftUI

/// The treemap pane (across the bottom), shown once the tree is loaded: a permanent
/// breadcrumb bar above the cushion treemap. While scanning and finalizing the shell shows its
/// scan progress view here instead, so the treemap is drawn only when the scan ends (P1-06).
///
/// The treemap always renders from `SelectionModel.zoomRoot` and re-renders when it changes,
/// whatever changed it (double-click, breadcrumb, menu commands, the widen rule, the rescan
/// restore at finalize).
public struct TreemapPane: View {
    @Environment(AppState.self) private var app
    @State private var model = TreemapPaneModel()

    public init() {}

    public var body: some View {
        let tree = app.tree
        let inputs = TreemapInputs(
            tree: tree.map(ObjectIdentifier.init), isLoaded: app.state.isLoaded,
            zoomRoot: app.selection.zoomRoot, selected: app.selection.selected,
            highlight: app.selection.highlightedExtension, refreshTick: app.refreshTick,
            lighting: app.preferences.treemapLighting)
        VStack(spacing: 0) {
            TreemapBreadcrumbBar(model: model)
            Divider()
            ZStack {
                TreemapCanvas(app: app, model: model, inputs: inputs)
                if let tree, let empty = TreemapEmptyState.state(zoomRoot: inputs.zoomRoot, in: tree, tick: inputs.refreshTick,
                                                          partial: app.state.completeness?.isPartial == true) {
                    TreemapEmptyStateView(state: empty)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// What the pane shows instead of tiles (P1-17).
enum TreemapEmptyState: Equatable {
    /// The scan root holds only zero-byte items.
    case zeroByteRoot
    /// The zoom root has nothing left (its last item was trashed). The breadcrumb still works.
    case emptyFolder(String)
    /// The zoom root itself is gone (trashed with no selection to widen from).
    case gone
    /// A partial result with nothing scanned under the zoom root (a zoom restored by a rescan
    /// that was stopped early).
    case unscanned(String)

    /// Nil when there is something to draw. `tick` only ties the result to refreshes.
    /// `partial` is true for a scan that ended early.
    static func state(zoomRoot: NodeID, in tree: FileTree, tick: UInt64 = 0, partial: Bool = false) -> TreemapEmptyState? {
        guard Int(zoomRoot) < tree.count else { return .gone }
        if !tree.isVisible(zoomRoot) { return .gone }
        guard tree.size[Int(zoomRoot)] == 0 else { return nil }
        if zoomRoot == 0 { return .zeroByteRoot }
        return partial ? .unscanned(tree.name(zoomRoot)) : .emptyFolder(tree.name(zoomRoot))
    }

    var title: String {
        switch self {
        case .zeroByteRoot:
            return String(localized: "Nothing to draw", bundle: .l10n,
                          comment: "Treemap placeholder title: every item in the scan takes zero bytes.")
        case .emptyFolder(let name):
            return String(localized: "\(name) is empty", bundle: .l10n,
                          comment: "Treemap placeholder title. %@ is the name of the zoomed folder.")
        case .gone:
            return String(localized: "This folder is no longer here", bundle: .l10n,
                          comment: "Treemap placeholder title: the zoomed folder was moved to the Trash.")
        case .unscanned(let name):
            return String(localized: "\(name) was not scanned", bundle: .l10n,
                          comment: "Treemap placeholder title after a scan that ended early. %@ is the name of the zoomed folder.")
        }
    }

    var detail: String {
        switch self {
        case .zeroByteRoot:
            return String(localized: "Everything in this folder takes zero bytes on disk.", bundle: .l10n,
                          comment: "Treemap placeholder detail.")
        case .emptyFolder:
            return String(localized: "Nothing in this folder takes space. Use the path bar to zoom out.", bundle: .l10n,
                          comment: "Treemap placeholder detail. The path bar is the row of folder names above the treemap.")
        case .gone:
            return String(localized: "Use the path bar to zoom out.", bundle: .l10n,
                          comment: "Treemap placeholder detail. The path bar is the row of folder names above the treemap.")
        case .unscanned:
            return String(localized: "The scan stopped before this folder was read. Use the path bar to zoom out.", bundle: .l10n,
                          comment: "Treemap placeholder detail. The path bar is the row of folder names above the treemap.")
        }
    }
}

private struct TreemapEmptyStateView: View {
    let state: TreemapEmptyState

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "square.dashed")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text(state.title)
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(state.detail)
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Breadcrumb

/// The path bar above the treemap: scan root through zoom root, every segment clickable. It is
/// always shown (also when not zoomed) so the pane never changes height, and it carries the
/// "Incomplete" label after a scan that ended early (P1-08, P1-16). The hover line (path and
/// size of the tile under the cursor) sits at its trailing end.
struct TreemapBreadcrumbBar: View {
    @Environment(AppState.self) private var app
    let model: TreemapPaneModel

    static let height: CGFloat = 26

    var body: some View {
        HStack(spacing: 8) {
            if let tree = app.tree {
                segments(tree)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let hover = model.hover {
                    Text(TreemapHoverText.text(for: hover, in: tree, formatter: app.formatter))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(minWidth: 120, maxWidth: 520, alignment: .trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Spacer()
            }
            if app.state.completeness?.isPartial == true {
                Text("Incomplete", comment: "Label above the treemap after a scan that ended early.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.15)))
                    .help("The scan ended early. Sizes of marked folders are lower bounds.")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: TreemapBreadcrumbBar.height)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ViewBuilder
    private func segments(_ tree: FileTree) -> some View {
        let chain = TreemapZoomRules.breadcrumb(zoomRoot: app.selection.zoomRoot, in: tree)
        let row = HStack(spacing: 2) {
            ForEach(Array(chain.enumerated()), id: \.element) { index, id in
                if index > 0 {
                    Image(systemName: "chevron.compact.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                BreadcrumbSegment(title: index == 0 ? app.rootDisplayName : tree.name(id),
                                  isCurrent: index == chain.count - 1, isRoot: index == 0,
                                  rootSymbol: app.isVolumeRoot ? "internaldrive" : "folder") {
                    app.zoomTreemapOut(toAncestor: id, origin: .treemap)
                }
            }
        }
        // Leading-aligned when it fits; a deep path scrolls, showing the zoom root end.
        ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal, showsIndicators: false) { row }
                .defaultScrollAnchor(.trailing)
        }
        .layoutPriority(1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Treemap path")
    }
}

private struct BreadcrumbSegment: View {
    let title: String
    let isCurrent: Bool
    let isRoot: Bool
    let rootSymbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if isRoot {
                    Image(systemName: rootSymbol)
                        .font(.caption)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .lineLimit(1)
            }
            .font(.callout.weight(isCurrent ? .semibold : .regular))
            .foregroundStyle(isCurrent ? .primary : .secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(hovering && !isCurrent ? Color.primary.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(isCurrent ? title : String(localized: "Zoom out to \(title)", bundle: .l10n,
                                         comment: "Tooltip of a folder in the path bar above the treemap. %@ is the folder's name."))
        .accessibilityLabel(title)
        .accessibilityValue(isCurrent ? String(localized: "Current folder", bundle: .l10n,
                                               comment: "VoiceOver value of the path bar segment for the folder the treemap shows.") : "")
        .accessibilityHint(isCurrent ? "" : String(localized: "Zooms the treemap out to this folder", bundle: .l10n,
                                                   comment: "VoiceOver hint of a folder in the path bar above the treemap."))
    }
}

/// The hover line: path (relative to the scan root) and size of the tile under the cursor.
enum TreemapHoverText {
    static func text(for hover: TreemapHover, in tree: FileTree, formatter: SizeFormatter) -> String {
        guard Int(hover.node) < tree.count else { return "" }
        let rel = relativePath(hover.node, in: tree)
        switch hover.kind {
        case .remainder:
            let smaller = String(localized: "smaller items", bundle: .l10n,
                                 comment: "Treemap hover line, after a folder's path: the tile stands for items too small to draw one by one.")
            return "\(rel.isEmpty ? tree.name(0) : rel)/ · \(smaller)"
        case .culledFolder:
            return "\(rel)/ · \(formatter.string(for: hover.node, in: tree))"
        case .file, .emptyFolder:
            return "\(rel.isEmpty ? tree.name(0) : rel) · \(formatter.string(for: hover.node, in: tree))"
        }
    }

    static func relativePath(_ id: NodeID, in tree: FileTree) -> String {
        guard id != 0, let chain = tree.path(from: 0, to: id) else { return "" }
        return chain.dropFirst().map { tree.name($0) }.joined(separator: "/")
    }
}
