import DirStatCore
import SwiftUI

/// The directory tree pane (top left). Placeholder until Milestone 8 replaces this file with
/// the `NSOutlineView` tree: it lists the root's direct children by size so the shell can be
/// exercised end to end. Live while scanning (refreshes on `refreshTick`).
public struct TreePane: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        if let tree = app.tree {
            let _ = app.refreshTick
            let fmt = app.formatter
            let kids = Array(tree.refreshSortedChildren(of: 0).prefix(500))
            List(selection: Binding(get: { app.selection.selected },
                                    set: { app.selection.select($0, origin: .tree) })) {
                Section {
                    ForEach(kids, id: \.self) { id in
                        // Plain values, so a row re-renders when its size changes.
                        PlaceholderRow(name: tree.name(id), isDirectory: tree.isDirectory(id),
                                       size: fmt.string(for: id, in: tree))
                            .tag(id)
                    }
                } header: {
                    HStack {
                        Text(tree.name(0))
                        Spacer()
                        Text(fmt.string(tree.size[0])).monospacedDigit()
                    }
                }
            }
            .listStyle(.inset)
        } else {
            Color.clear
        }
    }
}

private struct PlaceholderRow: View {
    let name: String
    let isDirectory: Bool
    let size: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(isDirectory ? Color.accentColor : .secondary)
                .frame(width: 16)
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text(size)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}
