import DirStatCore
import SwiftUI

/// The treemap pane (across the bottom), shown once the tree is loaded. Placeholder until
/// Milestone 10 replaces this file with the cushion treemap and its breadcrumb bar. While
/// scanning, the shell shows its scan progress view here instead (P1-06).
public struct TreemapPane: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.grid.3x3.square")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Treemap")
                .font(.headline)
                .foregroundStyle(.secondary)
            if let tree = app.tree {
                Text("\(app.formatter.items(Int(tree.itemCount[0]))) · \(app.formatter.string(tree.size[0]))")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
