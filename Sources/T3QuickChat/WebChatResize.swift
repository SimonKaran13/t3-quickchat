import AppKit

/// Resize the painted card, leaving the rest of the window available for T3 menus.
struct WebChatResize {
    enum Edge: CaseIterable {
        case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight

        var leftSide: Bool { self == .left || self == .topLeft || self == .bottomLeft }
        var rightSide: Bool { self == .right || self == .topRight || self == .bottomRight }
        var upper: Bool { self == .top || self == .topLeft || self == .topRight }
        var lower: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }

        @MainActor var cursor: NSCursor {
            if #available(macOS 15, *) {
                let position: NSCursor.FrameResizePosition = switch self {
                case .left: .left
                case .right: .right
                case .top: .top
                case .bottom: .bottom
                case .topLeft: .topLeft
                case .topRight: .topRight
                case .bottomLeft: .bottomLeft
                case .bottomRight: .bottomRight
                }
                return .frameResize(position: position, directions: .all)
            }
            return leftSide || rightSide ? .resizeLeftRight : .resizeUpDown
        }
    }

    static let defaultWidth: CGFloat = 560
    static let widths: ClosedRange<CGFloat> = 400...680
    static let heights: ClosedRange<CGFloat> = 200...560

    let edge: Edge
    let start: NSPoint
    let card: NSRect
    let bounds: NSRect

    struct EdgeClicks {
        private var previous: Edge?
        private var doubleClick = false

        mutating func begin(_ edge: Edge, count: Int) {
            doubleClick = count == 2 && previous == edge
            previous = nil
        }

        mutating func end(_ gesture: WebChatResize, at point: NSPoint, moved: Bool) -> Bool {
            guard !moved, hypot(point.x - gesture.start.x, point.y - gesture.start.y) < 3 else { return false }
            if !doubleClick { previous = gesture.edge }
            return doubleClick
        }
    }

    func resized(at point: NSPoint) -> NSRect {
        var result = card
        if edge.leftSide || edge.rightSide {
            let delta = (point.x - start.x).rounded() * (edge.leftSide ? -1 : 1)
            let room = edge.leftSide ? card.maxX - bounds.minX : bounds.maxX - card.minX
            let maximum = min(room - WebChatPlacement.inset, Self.widths.upperBound, bounds.width - 32)
            result.size.width = min(maximum, max(Self.widths.lowerBound, card.width + delta))
            if edge.leftSide { result.origin.x = card.maxX - result.width }
        }
        if edge.upper || edge.lower {
            let delta = (point.y - start.y).rounded() * (edge.lower ? -1 : 1)
            let room = edge.lower ? card.maxY - bounds.minY : bounds.maxY - card.minY
            // A short auto-sized reply should not jump to the manual minimum on grab.
            let minimum = min(Self.heights.lowerBound, card.height)
            result.size.height = min(room, Self.heights.upperBound, max(minimum, card.height + delta))
            if edge.lower { result.origin.y = card.maxY - result.height }
        }
        return result
    }
}

/// A transparent sibling of WebKit. Only the thin strips along the visible
/// card own cursor rectangles. The editor, transcript and menus stay in T3.
final class WebChatBorder: NSView {
    typealias Edge = WebChatResize.Edge
    private(set) var card: NSRect = .zero
    private var grips: [(Edge, NSRect)] = []

    func update(card: NSRect, draft: Bool) {
        self.card = card
        let strip: CGFloat = 6
        let corner: CGFloat = 15
        frame = card.insetBy(dx: -QuickChatPanel.mouseTolerance, dy: -QuickChatPanel.mouseTolerance)
        grips = Edge.allCases.compactMap { edge in
            let side = edge.leftSide || edge.rightSide
            if draft && !side { return nil }
            let end = edge.upper || edge.lower
            let width = side ? (end ? corner : strip + QuickChatPanel.mouseTolerance) : bounds.width - 2 * corner
            let height = end ? (side ? corner : strip + QuickChatPanel.mouseTolerance) : bounds.height - 2 * corner
            let x = edge.leftSide ? 0 : edge.rightSide ? bounds.width - width : corner
            let y = edge.lower ? 0 : edge.upper ? bounds.height - height : corner
            let direction = draft ? (edge.leftSide ? Edge.left : .right) : edge
            return (direction, NSRect(x: x, y: y, width: width, height: height))
        }
        window?.invalidateCursorRects(for: self)
    }

    func edge(at point: NSPoint) -> Edge? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        return grips.first { $0.1.contains(local) }?.0
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        edge(at: point) == nil ? nil : self
    }

    override func resetCursorRects() {
        for (edge, rect) in grips { addCursorRect(rect, cursor: edge.cursor) }
    }
}

extension WebChatResize {
    // Reserve enough space for this entire gesture in one WebKit layout.
    // The opposite corner is fixed, so the maximum extent is known up front.
    func viewport(from original: NSRect) -> NSRect {
        let far = NSPoint(x: start.x + (edge.leftSide ? -bounds.width : bounds.width),
                          y: start.y + (edge.lower ? -bounds.height : bounds.height))
        let largest = resized(at: far).insetBy(dx: -16, dy: 0)
        let width = min(bounds.width, max(original.width, largest.width))
        let x = min(max(original.minX, largest.maxX - width), largest.minX)
        let extent = original.union(largest)
        return NSRect(x: max(bounds.minX, min(x, bounds.maxX - width)), y: extent.minY,
                      width: width, height: extent.height)
    }
}

/// While the pointer is moving, composite one coherent frame of T3. The editor
/// and chips keep their original pixel scale. Only the empty gap between the
/// attachment and model controls stretches. WebKit reflows behind the cover.
@MainActor
final class LiveResize {
    let surface = CALayer()
    private let content = CALayer()
    private let transcript = CALayer()
    private let editor = CALayer()
    private let footer = CALayer()
    private let project = CALayer()
    private let context = CALayer()
    private let original: NSRect
    let composerHeight: CGFloat
    private let draft: Bool
    private(set) var lastCard: NSRect?
    private(set) var ready = false
    var sampling = false
    var lastSample: CFTimeInterval = 0

    init(card: NSRect, draft: Bool, composerHeight: CGFloat) {
        self.original = card
        self.draft = draft
        self.composerHeight = min(card.height, draft ? card.height : composerHeight)
        surface.addSublayer(content)
        content.cornerRadius = 18
        content.masksToBounds = true
        for layer in [transcript, editor, footer] { content.addSublayer(layer) }
        surface.addSublayer(project)
        surface.addSublayer(context)
    }

    func prepare(_ image: CGImage, viewport: NSRect, background: CGColor) {
        let scale = CGFloat(image.width) / viewport.width
        // The source image has a top-left origin, AppKit has a bottom-left origin.
        let x = original.minX - viewport.minX
        let y = viewport.maxY - original.maxY
        let width = original.width
        let height = original.height
        func slice(_ layer: CALayer, _ top: CGFloat, _ h: CGFloat) {
            guard h > 0 else { return }
            let rect = CGRect(x: x * scale, y: (y + top) * scale, width: width * scale, height: h * scale)
            guard let bitmap = image.cropping(to: rect) else { return }
            layer.contents = bitmap
            layer.contentsScale = scale
            layer.frame = CGRect(x: 0, y: 0, width: width, height: CGFloat(bitmap.height) / scale)
        }
        let header = height - composerHeight
        if draft {
            slice(project, -min(40, y), max(0, min(40, y) - 2))
            slice(context, height + 2, min(40, viewport.height - y - height - 2))
        } else {
            slice(transcript, 0, header)
        }
        slice(editor, header, composerHeight - 40)
        slice(footer, height - 40, 40)
        // Preserve the first 80pt (attachment, update) and the last 310pt
        // (provider, model, submit) even at the minimum card width of 400pt.
        footer.contentsCenter = CGRect(x: 80 / width, y: 0, width: max(1, width - 390) / width, height: 1)
        content.backgroundColor = background
        surface.shadowOpacity = draft ? 0.17 : 0
        surface.shadowRadius = 10
        surface.shadowOffset = CGSize(width: 0, height: -3)
        ready = true
    }

    func updateTranscript(_ image: CGImage, size: CGSize) {
        guard let card = lastCard else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transcript.contents = image
        transcript.frame = CGRect(x: 0, y: card.height - size.height, width: size.width, height: size.height)
        CATransaction.commit()
    }

    func display(_ card: NSRect, in viewport: NSRect) {
        lastCard = card
        guard ready else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = card.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
        content.frame = surface.bounds
        if draft {
            surface.shadowPath = CGPath(roundedRect: surface.bounds, cornerWidth: 18, cornerHeight: 18, transform: nil)
            project.frame.origin = CGPoint(x: card.width - original.width, y: card.height + 2)
            context.frame.origin.y = -context.frame.height - 2
        } else {
            transcript.frame.origin.y = card.height - transcript.frame.height
        }
        editor.frame.origin.y = 40
        footer.frame = CGRect(x: 0, y: 0, width: card.width, height: 40)
        CATransaction.commit()
    }
}
