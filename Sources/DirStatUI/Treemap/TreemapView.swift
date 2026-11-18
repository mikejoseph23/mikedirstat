import AppKit
import DirStatCore
import QuartzCore
import SwiftUI

/// Pane-level state the treemap view publishes for the SwiftUI chrome around it.
@MainActor
@Observable
final class TreemapPaneModel {
    /// The tile under the cursor (throttled), for the hover line.
    var hover: TreemapHover?
    /// The pane is too small to draw anything.
    var isTooSmall = false
    /// A frame is on screen.
    var hasFrame = false
}

/// What the cursor is over.
struct TreemapHover: Equatable {
    var node: NodeID
    var kind: TreemapRect.Kind
}

/// The inputs the view renders from, read in the SwiftUI body so changes reach the view.
struct TreemapInputs: Equatable {
    var tree: ObjectIdentifier?
    var isLoaded = false
    var zoomRoot: NodeID = 0
    var selected: NodeID?
    var highlight: UInt16?
    var refreshTick: UInt64 = 0
}

/// SwiftUI wrapper for the layer-backed treemap view.
struct TreemapCanvas: NSViewRepresentable {
    let app: AppState
    let model: TreemapPaneModel
    let inputs: TreemapInputs

    func makeNSView(context: Context) -> TreemapNSView {
        let v = TreemapNSView(frame: .zero)
        v.app = app
        v.model = model
        return v
    }

    func updateNSView(_ view: TreemapNSView, context: Context) {
        view.app = app
        view.model = model
        view.apply(inputs)
    }

    static func dismantleNSView(_ view: TreemapNSView, coordinator: ()) {
        view.tearDown()
    }
}

/// The treemap: a layer-backed `NSView`, Retina-aware. The cushion image is a layer's
/// contents; selection, marker and highlight are overlay layers, so they never re-raster.
/// During a live resize the layers scale the stale image (`contentsGravity = .resize`) and a
/// new frame is rendered once the size settles (about 100 ms).
@MainActor
final class TreemapNSView: NSView {
    weak var app: AppState?
    weak var model: TreemapPaneModel?

    private let renderer = TreemapRenderer()
    private let jobs = TreemapOverlayJobs()
    private var inputs = TreemapInputs()

    private let content = CALayer()
    private let imageLayer = CALayer()
    private let containsLayer = CALayer()
    private let litLayer = CALayer()
    private let outlineOuter = CAShapeLayer()
    private let outlineInner = CAShapeLayer()

    private var outline: TreemapOutline?
    private var settleTask: Task<Void, Never>?
    private var pendingReason: TreemapRenderReason?
    private var trackingArea: NSTrackingArea?
    private var hoverTask: Task<Void, Never>?
    private var lastHoverUpdate: TimeInterval = 0

    /// Re-render delay after the last size change.
    static let settleDelay: Duration = .milliseconds(100)
    /// Crossfade on zoom (none under Reduce Motion, P1-19).
    static let crossfade: CFTimeInterval = 0.15
    /// Hover updates at most this often.
    static let hoverInterval: TimeInterval = 1.0 / 30
    /// Outlines smaller than this (points) get a marker ring (P1-18).
    static let markerThreshold: CGFloat = 3
    static let markerRadius: CGFloat = 7

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setUpLayers()
        renderer.onFrame = { [weak self] frame, reason in self?.show(frame, reason: reason) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Treemap")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func setUpLayers() {
        guard let root = layer else { return }
        root.masksToBounds = true
        for l in [content, imageLayer, containsLayer, litLayer] {
            l.contentsGravity = .resize
            l.actions = TreemapNSView.noActions
        }
        imageLayer.isOpaque = true
        content.addSublayer(imageLayer)
        content.addSublayer(containsLayer)
        content.addSublayer(litLayer)
        for (shape, color, width) in [(outlineOuter, NSColor.black.withAlphaComponent(0.7), CGFloat(3.5)),
                                      (outlineInner, NSColor.white, CGFloat(1.5))] {
            shape.fillColor = nil
            shape.strokeColor = color.cgColor
            shape.lineWidth = width
            shape.lineJoin = .miter
            shape.actions = TreemapNSView.noActions
            content.addSublayer(shape)
        }
        root.addSublayer(content)
        updateBackground()
    }

    private static let noActions: [String: any CAAction] = [
        "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
        "path": NSNull(), "hidden": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull(),
    ]

    func tearDown() {
        renderer.reset()
        settleTask?.cancel()
        hoverTask?.cancel()
    }

    // MARK: Inputs

    func apply(_ new: TreemapInputs) {
        let old = inputs
        inputs = new
        guard let tree = app?.tree, new.isLoaded, new.tree == ObjectIdentifier(tree) else {
            if old.tree != nil || renderer.frame != nil { clear() }
            return
        }
        if old.tree != new.tree || !old.isLoaded {
            clear()
            requestRender(.initial, immediately: true)
            return
        }
        if old.zoomRoot != new.zoomRoot {
            requestRender(.zoom, immediately: true)
        } else if old.refreshTick != new.refreshTick, let f = renderer.frame,
                  f.generation != tree.mutationGate.generation {
            requestRender(.mutation, immediately: true)
        }
        if old.selected != new.selected { updateOutline() }
        if old.highlight != new.highlight { updateHighlight() }
    }

    private func clear() {
        renderer.reset()
        outline = nil
        withoutActions {
            imageLayer.contents = nil
            litLayer.contents = nil
            containsLayer.contents = nil
            outlineOuter.path = nil
            outlineInner.path = nil
        }
        model?.hasFrame = false
        model?.hover = nil
    }

    // MARK: Rendering

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    /// The request for the current size, zoom root and appearance, or nil when nothing can be drawn.
    private func currentRequest() -> TreemapRequest? {
        let scale = backingScale
        let w = Int((bounds.width * scale).rounded()), h = Int((bounds.height * scale).rounded())
        let tooSmall = w < 8 || h < 8
        if model?.isTooSmall != tooSmall { model?.isTooSmall = tooSmall }
        guard !tooSmall else { return nil }
        let bg = isDark ? TreemapPalette.background : TreemapPalette.lightBackground
        return TreemapRequest(root: inputs.zoomRoot, width: w, height: h, minArea: 1.0, background: bg)
    }

    /// Renders now, or after the size settles. Zoom and mutation frames go out at once.
    private func requestRender(_ reason: TreemapRenderReason, immediately: Bool) {
        guard let tree = app?.tree, inputs.isLoaded, tree.isFinalized else { return }
        if pendingReason == nil || reason == .zoom || reason == .initial { pendingReason = reason }
        settleTask?.cancel()
        if immediately {
            submitPending(tree)
        } else {
            settleTask = Task { [weak self] in
                try? await Task.sleep(for: TreemapNSView.settleDelay)
                guard !Task.isCancelled, let self, let tree = self.app?.tree else { return }
                self.submitPending(tree)
            }
        }
    }

    private func submitPending(_ tree: FileTree) {
        let reason = pendingReason ?? .resize
        pendingReason = nil
        guard let request = currentRequest() else {
            renderer.reset()
            withoutActions { imageLayer.contents = nil; litLayer.contents = nil; containsLayer.contents = nil }
            model?.hasFrame = false
            return
        }
        guard renderer.needsRender(request, tree: tree) else { return }
        renderer.submit(tree: tree, request: request, reason: reason)
    }

    private func show(_ frame: TreemapFrame, reason: TreemapRenderReason) {
        let fade = reason == .zoom && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if fade {
            let t = CATransition()
            t.type = .fade
            t.duration = TreemapNSView.crossfade
            content.add(t, forKey: "zoom")
        }
        imageLayer.contents = frame.image
        // Overlays belong to the old frame; the new ones follow off the main thread.
        litLayer.contents = nil
        containsLayer.contents = nil
        outline = nil
        outlineOuter.path = nil
        outlineInner.path = nil
        CATransaction.commit()
        model?.hasFrame = true
        updateOutline()
        updateHighlight()
    }

    // MARK: Overlays

    private func updateOutline() {
        guard let tree = app?.tree else { return }
        let frame = renderer.frame
        let markerBelow = Double(TreemapNSView.markerThreshold * backingScale)
        jobs.outline(of: inputs.selected, in: frame, tree: tree, markerBelow: markerBelow) { [weak self] o in
            guard let self, self.renderer.frame === frame else { return }
            self.outline = o
            self.drawOutline()
        }
    }

    private func drawOutline() {
        guard let o = outline, let frame = renderer.frame else {
            withoutActions { outlineOuter.path = nil; outlineInner.path = nil }
            return
        }
        // Layout pixels (origin top left) to layer points (origin bottom left). Scaling by the
        // current bounds keeps the outline on the stretched stale image during a resize.
        let sx = bounds.width / CGFloat(frame.layout.width), sy = bounds.height / CGFloat(frame.layout.height)
        let r = CGRect(x: CGFloat(o.box.x) * sx, y: bounds.height - CGFloat(o.box.y + o.box.h) * sy,
                       width: CGFloat(o.box.w) * sx, height: CGFloat(o.box.h) * sy)
        let path: CGPath
        if o.isMarker {
            let d = TreemapNSView.markerRadius * 2
            path = CGPath(ellipseIn: CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d), transform: nil)
        } else {
            // Inset so the stroke stays inside the region and is not clipped at the view edge.
            let inset = r.insetBy(dx: min(1.25, r.width / 2), dy: min(1.25, r.height / 2))
            path = CGPath(rect: inset, transform: nil)
        }
        withoutActions {
            outlineOuter.path = path
            outlineInner.path = path
        }
    }

    private func updateHighlight() {
        guard let tree = app?.tree else { return }
        let frame = renderer.frame
        jobs.highlight(inputs.highlight, in: frame, tree: tree,
                       lit: { [weak self] image in
                           guard let self, self.renderer.frame === frame || image == nil else { return }
                           self.withoutActions { self.litLayer.contents = image; if image == nil { self.containsLayer.contents = nil } }
                       },
                       contains: { [weak self] image in
                           guard let self, self.renderer.frame === frame || image == nil else { return }
                           self.withoutActions { self.containsLayer.contents = image }
                       })
    }

    // MARK: Layout, scale, appearance

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // The hosting view resizes this view directly; make sure `layout()` follows.
        needsLayout = true
    }

    override func layout() {
        super.layout()
        withoutActions {
            content.frame = bounds
            for l in [imageLayer, containsLayer, litLayer, outlineOuter, outlineInner] { l.frame = content.bounds }
        }
        drawOutline()
        guard app?.tree != nil, inputs.isLoaded else { return }
        if renderer.frame == nil && !renderer.isRendering {
            requestRender(.initial, immediately: true)
        } else if let f = renderer.frame, let req = currentRequest(),
                  f.request.width != req.width || f.request.height != req.height {
            requestRender(.resize, immediately: false)
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        requestRender(.resize, immediately: true)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = backingScale
        for l in [content, imageLayer, containsLayer, litLayer, outlineOuter, outlineInner] { l.contentsScale = backingScale }
        requestRender(.resize, immediately: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
        requestRender(.resize, immediately: true)
    }

    private func updateBackground() {
        let bg = isDark ? TreemapPalette.background : TreemapPalette.lightBackground
        withoutActions {
            layer?.backgroundColor = CGColor(srgbRed: CGFloat(bg.x) / 255, green: CGFloat(bg.y) / 255, blue: CGFloat(bg.z) / 255, alpha: 1)
        }
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: Mouse

    /// The layout-pixel point under a view point, or nil outside the drawn frame.
    private func layoutPoint(_ p: NSPoint) -> (Double, Double)? {
        guard let f = renderer.frame, bounds.width > 0, bounds.height > 0 else { return nil }
        let x = Double(p.x / bounds.width) * Double(f.layout.width)
        let y = Double((bounds.height - p.y) / bounds.height) * Double(f.layout.height)
        guard x >= 0, y >= 0, x < Double(f.layout.width), y < Double(f.layout.height) else { return nil }
        return (x, y)
    }

    private func tile(at event: NSEvent) -> TreemapRect? {
        guard let f = renderer.frame, let (x, y) = layoutPoint(convert(event.locationInWindow, from: nil)) else { return nil }
        return f.tile(atX: x, y: y)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let app, app.state.isLoaded, let tree = app.tree, let t = tile(at: event) else { return }
        if event.clickCount >= 2 {
            // The first click selected the tile; the second drills in one level (P1-13, P2-11).
            if let target = TreemapZoomRules.drillTarget(zoomRoot: app.selection.zoomRoot, clicked: t.node, in: tree) {
                app.zoomTreemap(to: target, origin: .treemap)
            }
        } else {
            app.selection.select(t.node, origin: .treemap)
        }
    }

    /// The file actions menu (Milestone 13): a right-click selects the tile first.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let app, app.state.isLoaded, let t = tile(at: event) else { return nil }
        app.selection.select(t.node, origin: .treemap)
        return FileActionMenu.forTreemap(app: app)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseMoved(with event: NSEvent) {
        let hover = tile(at: event).map { TreemapHover(node: $0.node, kind: $0.kind) }
        setHover(hover)
    }

    override func mouseExited(with event: NSEvent) {
        hoverTask?.cancel()
        hoverTask = nil
        if model?.hover != nil { model?.hover = nil }
    }

    /// Throttled: at most one update per `hoverInterval`, the latest value wins.
    private func setHover(_ hover: TreemapHover?) {
        guard model?.hover != hover else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let wait = TreemapNSView.hoverInterval - (now - lastHoverUpdate)
        hoverTask?.cancel()
        if wait <= 0 {
            lastHoverUpdate = now
            model?.hover = hover
        } else {
            hoverTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 1))
                guard !Task.isCancelled, let self else { return }
                self.lastHoverUpdate = ProcessInfo.processInfo.systemUptime
                self.model?.hover = hover
            }
        }
    }
}
