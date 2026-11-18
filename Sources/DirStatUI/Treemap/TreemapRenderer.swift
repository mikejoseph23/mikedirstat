import CoreGraphics
import DirStatCore
import Foundation

/// Why a frame was requested; decides how it is shown (a zoom crossfades, P1-19).
enum TreemapRenderReason: Sendable, Equatable {
    /// First frame for a tree (the last step of finalize, P2-09).
    case initial
    /// The zoom root changed.
    case zoom
    /// Resize settled, backing scale or appearance changed.
    case resize
    /// A detach or reattach changed the store (P1-17, P2-02).
    case mutation
}

/// Schedules treemap frames off the main thread (main actor). A newer request cancels the
/// older one; a request refused by a pending mutation is retried after it; a frame from an
/// older store generation is discarded (P2-02). The view never waits on a render.
@MainActor
final class TreemapRenderer {
    /// The frame on screen (the last accepted one).
    private(set) var frame: TreemapFrame?
    /// Called on the main actor with every accepted frame.
    var onFrame: ((TreemapFrame, TreemapRenderReason) -> Void)?

    private var cancel: TreemapCancel?
    private var serial = 0
    private var palettes: (tree: ObjectIdentifier, palette: TreemapPalette)?
    private(set) var isRendering = false
    /// Delay before retrying a request the mutation gate refused.
    var retryDelay: Duration = .milliseconds(15)

    /// Number of frames accepted and discarded (tests and diagnostics).
    private(set) var acceptedCount = 0
    private(set) var discardedCount = 0

    /// Forgets the current frame and cancels any render (a new tree, or nothing to draw).
    func reset() {
        cancel?.cancel()
        cancel = nil
        serial += 1
        frame = nil
        isRendering = false
    }

    /// True when the frame on screen does not show `request` of the current store generation.
    func needsRender(_ request: TreemapRequest, tree: FileTree) -> Bool {
        guard let frame else { return true }
        return frame.request != request || frame.generation != tree.mutationGate.generation
    }

    /// Requests a frame. Cancels the previous request.
    func submit(tree: FileTree, request: TreemapRequest, reason: TreemapRenderReason) {
        cancel?.cancel()
        let c = TreemapCancel()
        cancel = c
        serial += 1
        let s = serial
        guard let order = tree.sizeOrder else { isRendering = false; return }
        let palette = palette(for: tree)
        isRendering = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = TreemapPipeline.render(tree: tree, order: order, palette: palette, request: request, cancel: c)
            await self?.finish(outcome, serial: s, tree: tree, request: request, reason: reason)
        }
    }

    private func finish(_ outcome: TreemapRenderOutcome, serial s: Int, tree: FileTree, request: TreemapRequest,
                        reason: TreemapRenderReason) {
        guard s == serial else {
            discardedCount += 1
            return
        }
        switch outcome {
        case .frame(let f):
            guard TreemapRenderer.isCurrent(f, gate: tree.mutationGate) else {
                discardedCount += 1
                retry(tree: tree, request: request, reason: reason, serial: s)
                return
            }
            isRendering = false
            frame = f
            acceptedCount += 1
            onFrame?(f, reason)
        case .cancelled, .gateClosed:
            // Cancelled by a mutation (a newer request bumps `serial` and never gets here),
            // or refused while one is pending: try again once it has run.
            retry(tree: tree, request: request, reason: reason, serial: s)
        case .notFinalized:
            isRendering = false
        }
    }

    private func retry(tree: FileTree, request: TreemapRequest, reason: TreemapRenderReason, serial s: Int) {
        let delay = retryDelay
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, s == self.serial else { return }
            self.submit(tree: tree, request: request, reason: reason)
        }
    }

    /// A frame is shown only if it was built from the store's current generation (P2-02).
    nonisolated static func isCurrent(_ frame: TreemapFrame, gate: MutationGate) -> Bool {
        gate.isCurrent(frame.generation)
    }

    /// The tree's palette, from the frozen slots (P1-55), built once per tree.
    func palette(for tree: FileTree) -> TreemapPalette {
        let id = ObjectIdentifier(tree)
        if let p = palettes, p.tree == id { return p.palette }
        let p = TreemapPalette(tree: tree)
        palettes = (id, p)
        return p
    }
}

/// Off-main overlay work: the selection outline and the extension highlight, each under a
/// read token and dropped when a newer request or frame replaced it.
@MainActor
final class TreemapOverlayJobs {
    private var outlineSerial = 0
    private var highlightSerial = 0
    private var highlightCancel: TreemapCancel?

    /// Computes the outline of `node` in `frame` off the main thread, then calls `done` on the
    /// main actor (nil: nothing to outline). A newer call supersedes an older one.
    func outline(of node: NodeID?, in frame: TreemapFrame?, tree: FileTree, markerBelow: Double,
                 done: @escaping @MainActor (TreemapOutline?) -> Void) {
        outlineSerial += 1
        let s = outlineSerial
        guard let node, let frame else { done(nil); return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = tree.mutationGate.read { _ in
                TreemapSelectionGeometry.outline(of: node, in: frame, tree: tree, markerBelow: markerBelow)
            }
            await MainActor.run {
                guard let self, s == self.outlineSerial else { return }
                guard let result else {
                    // A mutation is pending; the frame it produces brings a new outline request.
                    return
                }
                done(result)
            }
        }
    }

    /// Lights the drawn tiles of `ext` first (`lit`), then the folded tiles that contain it
    /// (`contains`), both off the main thread. Nil `ext` clears both at once.
    func highlight(_ ext: UInt16?, in frame: TreemapFrame?, tree: FileTree,
                   lit: @escaping @MainActor (CGImage?) -> Void, contains: @escaping @MainActor (CGImage?) -> Void) {
        highlightSerial += 1
        let s = highlightSerial
        highlightCancel?.cancel()
        guard let ext, let frame else {
            lit(nil)
            contains(nil)
            return
        }
        let cancel = TreemapCancel()
        highlightCancel = cancel
        Task.detached(priority: .userInitiated) { [weak self] in
            let litImage: CGImage?? = tree.mutationGate.read { _ in
                let tiles = TreemapHighlight.matchingTiles(frame.layout, ext: ext, tree: tree)
                return tiles.isEmpty ? nil : TreemapHighlight.makeImage(frame.layout, tiles: tiles, fill: TreemapHighlight.litFill)
            }
            guard let litImage else { return }
            let stillCurrent = await MainActor.run { () -> Bool in
                guard let self, s == self.highlightSerial else { return false }
                lit(litImage)
                return true
            }
            guard stillCurrent, !cancel.isCancelled else { return }
            let outcome: (done: Bool, image: CGImage?)? = tree.mutationGate.read { token in
                guard let tiles = TreemapHighlight.containsTiles(frame.layout, folds: frame.folds, tree: tree, ext: ext,
                                                                 token: token, cancel: cancel) else { return (false, nil) }
                return (true, tiles.isEmpty ? nil : TreemapHighlight.makeImage(frame.layout, tiles: tiles, fill: TreemapHighlight.containsFill))
            }
            guard let outcome, outcome.done else { return }
            let containsImage = outcome.image
            await MainActor.run {
                guard let self, s == self.highlightSerial else { return }
                contains(containsImage)
            }
        }
    }
}
