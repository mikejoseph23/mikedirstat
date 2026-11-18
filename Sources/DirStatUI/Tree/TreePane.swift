import AppKit
import DirStatCore
import SwiftUI

/// The directory tree pane (top left): an `NSOutlineView` over the whole scan, live while
/// scanning. Rows read like Finder's list view: icon and name, size, % of parent, items,
/// modified.
public struct TreePane: View {
    @Environment(AppState.self) private var app

    public init() {}

    public var body: some View {
        if let tree = app.tree {
            // Plain values: SwiftUI calls updateNSView whenever one of them changes.
            TreeOutlineRepresentable(app: app, inputs: TreeInputs(
                treeID: ObjectIdentifier(tree),
                tick: app.refreshTick,
                state: app.state,
                selectionSerial: app.selection.lastChange.serial,
                zoomRoot: app.selection.zoomRoot,
                formatter: app.formatter,
                access: app.fullDiskAccess,
                showsLogicalSize: app.preferences.showsLogicalSizeTooltip))
        } else {
            Color.clear
        }
    }
}

struct TreeOutlineRepresentable: NSViewRepresentable {
    let app: AppState
    let inputs: TreeInputs

    func makeCoordinator() -> TreeOutlineController {
        TreeOutlineController(app: app)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        FillingSize.size(for: proposal)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeView()
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(inputs)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: TreeOutlineController) {
        coordinator.tearDown()
    }
}
