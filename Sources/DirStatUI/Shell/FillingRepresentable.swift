import SwiftUI

/// Pane-sized AppKit views take whatever size SwiftUI proposes. Without this SwiftUI asks the
/// hosted view for its `fittingSize`, which makes Auto Layout walk the view's whole subtree:
/// the split views, both tables and every cell view they hold. That walk ran on each SwiftUI
/// update, and an accessibility client walking a large scan triggers an update per request
/// (the Milestone 9 quit with a 9M item tree loaded).
enum FillingSize {
    static func size(for proposal: ProposedViewSize) -> CGSize {
        CGSize(width: proposal.width ?? 100, height: proposal.height ?? 100)
    }
}
