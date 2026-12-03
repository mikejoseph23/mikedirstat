import AppKit
import DirStatCore
import SwiftUI

/// The extension list pane (top right), shown once the tree is loaded: a compact legend of
/// every extension with its treemap color, description, bytes, share and file count. While
/// scanning, the shell shows its own placeholder instead (P1-06); the list is built from the
/// final `ExtensionStats` and refreshed after a detach or reattach (P1-55).
public struct ExtensionsPane: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        if let tree = app.tree, let stats = tree.extensionStats {
            // Read here so SwiftUI updates the table when any of them change. `refreshTick`
            // bumps after a detach or reattach (`AppState.noteTreeMutated`), which is when
            // the tree's revision moves.
            let tick = app.refreshTick
            if stats.totalFiles == 0 {
                ExtensionsEmptyView()
            } else {
                ExtensionTable(tree: tree, revision: tree.revision, tick: tick, formatter: app.formatter,
                               highlighted: app.selection.highlightedExtension,
                               passive: app.selection.passiveExtension, selection: app.selection)
                    .onChange(of: tick) {
                        // The last file of the highlighted extension was trashed: the row is
                        // gone, so the highlight clears. Undo does not bring it back (P1-55).
                        ExtensionHighlight.reconcile(app.selection, tree: app.tree)
                    }
            }
        } else {
            Color.clear
        }
    }
}

/// A scan with folders but no files at all.
private struct ExtensionsEmptyView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "doc")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No files", comment: "Extension list empty state title: the scan found no files.")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("Only empty folders were found", comment: "Extension list empty state, below “No files”.")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// `NSTableView` host. Takes plain values so SwiftUI calls `updateNSView` when they change.
private struct ExtensionTable: NSViewRepresentable {
    let tree: FileTree
    let revision: UInt64
    let tick: UInt64
    let formatter: SizeFormatter
    let highlighted: UInt16?
    let passive: UInt16?
    let selection: SelectionModel

    func makeCoordinator() -> ExtensionTableController {
        ExtensionTableController(selection: selection, defaults: .standard)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        FillingSize.size(for: proposal)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        c.update(tree: tree, revision: revision, formatter: formatter, highlighted: highlighted, passive: passive)
        return c.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.update(tree: tree, revision: revision, formatter: formatter,
                                   highlighted: highlighted, passive: passive)
    }
}
