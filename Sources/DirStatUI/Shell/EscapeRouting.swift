import Foundation

/// What a bare Escape does (P2-14).
public enum EscapeAction: Sendable, Equatable {
    case closeQuickLook
    case dismissNewScanOverlay
    case clearHighlight
    /// Nothing to do; the key passes through to the responder chain.
    case none
}

/// Escape routing, in order: close Quick Look if open; dismiss the New Scan overlay if open;
/// otherwise clear the extension highlight. Escape never stops a scan (P1-10) and never zooms
/// out. During a scan there is no highlight, so Escape is inert outside the first two cases.
public enum EscapeRouter {
    public static func route(quickLookOpen: Bool, overlayOpen: Bool, highlightSet: Bool) -> EscapeAction {
        if quickLookOpen { return .closeQuickLook }
        if overlayOpen { return .dismissNewScanOverlay }
        if highlightSet { return .clearHighlight }
        return .none
    }
}

/// Quick Look hook for Escape routing. Milestone 13 installs one on `AppState.quickLook`.
@MainActor
public protocol QuickLookControlling: AnyObject {
    var isQuickLookOpen: Bool { get }
    func closeQuickLook()
}
