import AppKit
import Testing
@testable import T3QuickChat

struct WebChatResizeTests {
    let bounds = NSRect(x: -1600, y: 0, width: 1600, height: 1000)
    let card = NSRect(x: -1100, y: 300, width: 560, height: 400)

    @Test func rapidRegrabsContinueFromTheReleasedSize() {
        var clicks = WebChatResize.EdgeClicks()
        var current = card
        func gesture(_ count: Int, _ dx: CGFloat, _ dy: CGFloat) -> Bool {
            let start = NSPoint(x: current.maxX - 6, y: current.maxY - 6)
            let resize = WebChatResize(edge: .topRight, start: start, card: current, bounds: bounds)
            clicks.begin(resize.edge, count: count)
            let point = NSPoint(x: start.x + dx, y: start.y + dy)
            current = resize.resized(at: point)
            return clicks.end(resize, at: point, moved: current != resize.card)
        }
        #expect(!gesture(1, -200, -220))
        #expect(current.size == NSSize(width: 400, height: 200))
        #expect(!gesture(2, 0, 0))
        #expect(!gesture(1, 0, 0))
        #expect(!gesture(2, 15, 18))
        #expect(current.size == NSSize(width: 415, height: 218))
        #expect(current.origin == card.origin)
        #expect(!gesture(1, 0, 0))
        #expect(gesture(2, 0, 0))
    }

    @Test(arguments: WebChatResize.Edge.allCases)
    func resizingMovesOnlyTheGrabbedEdges(_ edge: WebChatResize.Edge) {
        let resize = WebChatResize(edge: edge, start: .zero, card: card, bounds: bounds)
        let next = resize.resized(at: NSPoint(x: 64, y: -52))
        #expect(next.minX == card.minX + (edge.leftSide ? 64 : 0))
        #expect(next.maxX == card.maxX + (edge.rightSide ? 64 : 0))
        #expect(next.minY == card.minY - (edge.lower ? 52 : 0))
        #expect(next.maxY == card.maxY - (edge.upper ? 52 : 0))
        #expect(resize.resized(at: .zero) == card)
    }

    @Test(arguments: WebChatResize.Edge.allCases)
    func expansionStopsAtTheCompactLimit(_ edge: WebChatResize.Edge) {
        let resize = WebChatResize(edge: edge, start: .zero, card: card, bounds: bounds)
        let point = NSPoint(x: edge.leftSide ? -2000 : 2000, y: edge.lower ? -2000 : 2000)
        let full = resize.resized(at: point)
        #expect(full.width == (edge.leftSide || edge.rightSide ? 680 : card.width))
        #expect(full.height == (edge.upper || edge.lower ? 560 : card.height))
        #expect(edge.leftSide ? full.maxX == card.maxX : full.minX == card.minX)
        #expect(edge.lower ? full.maxY == card.maxY : full.minY == card.minY)
        let again = WebChatResize(edge: edge, start: .zero, card: full, bounds: bounds)
        #expect(again.resized(at: point) == full)
    }

    @Test func resizeLimitsPreserveTheAnchor() {
        let resize = WebChatResize(edge: .topRight, start: .zero, card: card, bounds: bounds)
        let small = resize.resized(at: NSPoint(x: -2000, y: -2000))
        let large = resize.resized(at: NSPoint(x: 2000, y: 2000))
        #expect(small == NSRect(origin: card.origin, size: NSSize(width: 400, height: 200)))
        #expect(large == NSRect(origin: card.origin, size: NSSize(width: 680, height: 560)))
        let nearEdge = card.offsetBy(dx: 500, dy: 0)
        let right = WebChatResize(edge: .right, start: .zero, card: nearEdge, bounds: bounds)
        #expect(right.resized(at: NSPoint(x: 200, y: 0)).maxX == bounds.maxX - WebChatPlacement.inset)
    }

    @Test(arguments: WebChatResize.Edge.allCases)
    func oneViewportCoversTheWholeGesture(_ edge: WebChatResize.Edge) {
        let original = card.insetBy(dx: -50, dy: -130)
        let resize = WebChatResize(edge: edge, start: NSPoint(x: card.midX, y: card.midY),
                                   card: card, bounds: bounds)
        let viewport = resize.viewport(from: original)
        #expect(bounds.contains(viewport))
        #expect(viewport.contains(card))
        for delta in stride(from: -1800, through: 1800, by: 30) {
            let point = NSPoint(x: card.midX + CGFloat(delta), y: card.midY - CGFloat(delta))
            #expect(viewport.contains(resize.resized(at: point)))
        }
    }

    @MainActor
    @Test func resizeKeepsTheComposerAndTranscriptInsideTheSameFrame() throws {
        let viewport = NSRect(x: -1200, y: 100, width: 912, height: 860)
        let ctx = try #require(CGContext(data: nil, width: 912, height: 860, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(ctx.makeImage())
        let live = LiveResize(card: card, draft: false, composerHeight: 80)
        live.prepare(image, viewport: viewport, background: NSColor.white.cgColor)
        let body = try #require(live.surface.sublayers?.first)
        let footer = try #require(body.sublayers?.last)
        for step in 0..<240 {
            let next = NSRect(x: card.minX, y: card.minY, width: 560 + CGFloat(step), height: 400 + CGFloat(step))
            live.display(next, in: viewport)
            #expect(live.surface.frame == next.offsetBy(dx: -viewport.minX, dy: -viewport.minY))
            #expect(body.frame == live.surface.bounds)
            #expect(footer.frame.width == next.width)
            #expect(footer.frame.minY == 0)
            #expect(footer.animationKeys()?.isEmpty != false)
        }
    }

    @MainActor
    @Test func onlyTheVisibleBorderCapturesResizeGestures() {
        let container = NSView(frame: bounds)
        let border = WebChatBorder()
        container.addSubview(border)
        let rect = NSRect(x: 50, y: 100, width: 560, height: 240)
        border.update(card: rect, draft: true)
        #expect(border.edge(at: NSPoint(x: 52, y: 120)) == .left)
        #expect(border.edge(at: NSPoint(x: 58, y: 332)) == .left)
        #expect(border.edge(at: NSPoint(x: 611, y: 220)) == .right)
        #expect(border.hitTest(NSPoint(x: 320, y: 102)) == nil)
        border.update(card: rect, draft: false)
        #expect(border.edge(at: NSPoint(x: 320, y: 102)) == .bottom)
        #expect(border.edge(at: NSPoint(x: 58, y: 332)) == .topLeft)
        #expect(border.hitTest(NSPoint(x: 320, y: 200)) == nil)
        #expect(border.hitTest(NSPoint(x: 40, y: 200)) == nil)
        border.isHidden = true
        #expect(border.hitTest(NSPoint(x: 58, y: 332)) == nil)
    }
}
