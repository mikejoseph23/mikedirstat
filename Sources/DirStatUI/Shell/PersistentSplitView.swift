import AppKit
import SwiftUI

/// A two-pane `NSSplitView` hosting SwiftUI content whose divider position persists through
/// the split view's autosave name. SwiftUI's own split views do not persist positions.
/// The SwiftUI environment does not cross into the hosting views, so `app` is re-injected.
struct PersistentSplitView<First: View, Second: View>: NSViewRepresentable {
    let app: AppState
    /// True: side by side (vertical divider). False: stacked (horizontal divider).
    let sideBySide: Bool
    let autosaveName: String
    /// Divider position as a fraction of the size, used until the user moves it.
    let initialFraction: CGFloat
    let minFirst: CGFloat
    let minSecond: CGFloat
    @ViewBuilder let first: () -> First
    @ViewBuilder let second: () -> Second

    func makeCoordinator() -> Coordinator {
        Coordinator(minFirst: minFirst, minSecond: minSecond)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FractionSplitView, context: Context) -> CGSize? {
        FillingSize.size(for: proposal)
    }

    func makeNSView(context: Context) -> FractionSplitView {
        let split = FractionSplitView()
        split.isVertical = sideBySide
        split.dividerStyle = .thin
        split.delegate = context.coordinator
        let a = NSHostingView(rootView: wrap(first()))
        let b = NSHostingView(rootView: wrap(second()))
        for v in [a, b] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            split.addArrangedSubview(v)
        }
        split.initialFraction = initialFraction
        split.autosaveName = autosaveName
        split.hasSavedPosition = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(autosaveName)") != nil
        return split
    }

    func updateNSView(_ split: FractionSplitView, context: Context) {
        (split.arrangedSubviews.first as? NSHostingView<AnyView>)?.rootView = wrap(first())
        (split.arrangedSubviews.last as? NSHostingView<AnyView>)?.rootView = wrap(second())
    }

    private func wrap(_ v: some View) -> AnyView {
        AnyView(v.environment(app))
    }

    @MainActor
    final class Coordinator: NSObject, NSSplitViewDelegate {
        let minFirst: CGFloat
        let minSecond: CGFloat

        init(minFirst: CGFloat, minSecond: CGFloat) {
            self.minFirst = minFirst
            self.minSecond = minSecond
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
            max(proposed, minFirst)
        }

        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
            let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
            return min(proposed, total - minSecond - splitView.dividerThickness)
        }

        func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }
    }
}

/// Places the divider at `initialFraction` on first layout unless a saved position exists.
final class FractionSplitView: NSSplitView {
    var initialFraction: CGFloat = 0.5
    var hasSavedPosition = false
    private var placed = false

    override func layout() {
        super.layout()
        guard !placed else { return }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 1 else { return }
        placed = true
        if !hasSavedPosition { setPosition((total * initialFraction).rounded(), ofDividerAt: 0) }
    }
}
