import AppKit
import QuartzCore

/// A transparent host for T3's web client. Accept keyboard input without
/// activating the app or hiding the panel when another app takes focus.
final class QuickChatPanel: NSPanel {
    nonisolated static let mouseTolerance: CGFloat = 3
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    var trackingGesture = false

    // WebKit reports visible cards, chips and menus from the top left.
    // Leave the unused part of the canvas click-through as the chat grows.
    var mouseRegions: [CGPath]? {
        didSet { if isVisible { updateMouseTracking() } }
    }

    static func mouseRegion(_ box: [CGFloat]) -> CGPath? {
        guard box.count == 5 else { return nil }
        let rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
        // Grow each surface independently, keeping rounded corners concentric.
        let padded = rect.insetBy(dx: -mouseTolerance, dy: -mouseTolerance)
        let radius = min(box[4], min(rect.width, rect.height) / 2) + mouseTolerance
        return CGPath(roundedRect: padded, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func acceptsMouse(at point: NSPoint) -> Bool {
        let cssPoint = CGPoint(x: point.x, y: frame.height - point.y)
        return mouseRegions?.contains { $0.contains(cssPoint) } ?? true
    }

    // Returning nil from an NSView hit test still consumes clicks and scrolls
    // in this process. Let WindowServer target the app underneath directly.
    func updateMouseRouting() {
        let ignore = !trackingGesture && !acceptsMouse(at: mouseLocationOutsideOfEventStream)
        if ignoresMouseEvents != ignore { ignoresMouseEvents = ignore }
    }

    func updateMouseTracking() {
        guard mouseRegions != nil else {
            stopMouseTracking()
            return
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.updateMouseRouting()
                return event
            }
            // Once the panel is click-through, only the other app sees motion.
            // Track incoming file drags too, but leave our own drags captured.
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] _ in self?.updateMouseRouting() }
        }
        updateMouseRouting()
    }

    func stopMouseTracking() {
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        localMouseMonitor = nil
        globalMouseMonitor = nil
        ignoresMouseEvents = false
    }

    // Keep the last committed frame transparent between opens. AppKit can
    // order the panel in before Core Animation commits the new transition.
    func resetEntrance() {
        contentView?.layer?.removeAnimation(forKey: "quickChatShow")
        contentView?.alphaValue = 0
    }

    // Animate the composited view, leaving the window, WebKit layout and
    // keyboard focus at their final positions from the first frame.
    func animateIn(draft: CGRect?) {
        contentView?.alphaValue = 1
        guard let layer = contentView?.layer else { return }
        layer.removeAnimation(forKey: "quickChatShow")
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let animation = Self.entrance(size: layer.bounds.size, anchor: layer.anchorPoint, draft: draft)
        if let screen {
            animation.preferredFrameRateRange = Self.frameRateRange(for: screen.maximumFramesPerSecond)
        }
        // Use a single start time even if ordering the panel in spans two commits.
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.add(animation, forKey: "quickChatShow")
    }

    nonisolated static func frameRateRange(for maximumFramesPerSecond: Int) -> CAFrameRateRange {
        let fps = Float(maximumFramesPerSecond > 0 ? maximumFramesPerSecond : 60)
        return CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
    }

    static func entrance(size: CGSize, anchor: CGPoint, draft: CGRect?) -> CAAnimationGroup {
        // The transparent canvas can extend far above or below the card.
        // Scale around the visible content without changing the layer's anchor.
        let card = draft ?? CGRect(origin: .zero, size: size)
        let scale: CGFloat = draft == nil ? 0.985 : 0.965
        let lift: CGFloat = draft == nil ? 0 : min(5, max(0, card.minY - WebChatPlacement.inset))
        var start = CATransform3DMakeScale(scale, scale, 1)
        start.m41 = (card.midX - size.width * anchor.x) * (1 - scale)
        start.m42 = (card.midY - size.height * anchor.y) * (1 - scale) - lift

        let pop = CABasicAnimation(keyPath: "transform")
        pop.fromValue = NSValue(caTransform3D: start)
        pop.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        pop.duration = 0.16
        pop.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.88, 0.28, 1.04)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.095
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.animations = [pop, fade]
        group.duration = pop.duration
        return group
    }

    // WebChatDelegate constrains the visible card, including across display seams.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
