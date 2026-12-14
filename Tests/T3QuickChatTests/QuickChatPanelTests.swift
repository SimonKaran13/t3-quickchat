import AppKit
import QuartzCore
import Testing
@testable import T3QuickChat

@MainActor
struct QuickChatPanelTests {
    @Test func entranceStaysCenteredOnTheVisibleContent() throws {
        let size = CGSize(width: 660, height: 660)
        let canvas = CGRect(origin: .zero, size: size)
        let drafts = [4, 100, 476].map { CGRect(x: 50, y: $0, width: 560, height: 180) }
        for anchor in [CGPoint.zero, CGPoint(x: 0.5, y: 0.5)] {
            for draft in drafts.map(Optional.some) + [nil] {
                let card = draft ?? canvas
                let group = QuickChatPanel.entrance(size: size, anchor: anchor, draft: draft)
                let animations = try #require(group.animations as? [CABasicAnimation])
                let pop = try #require(animations.first { $0.keyPath == "transform" })
                let fade = try #require(animations.first { $0.keyPath == "opacity" })
                let start = try #require((pop.fromValue as? NSValue)?.caTransform3DValue)
                let end = try #require((pop.toValue as? NSValue)?.caTransform3DValue)
                let origin = CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
                let x = origin.x + (card.midX - origin.x) * start.m11 + start.m41
                let y = origin.y + (card.midY - origin.y) * start.m22 + start.m42
                let lift: CGFloat = draft == nil || card.minY == 4 ? 0 : 5
                #expect(abs(x - card.midX) < 0.001)
                #expect(abs(y + lift - card.midY) < 0.001)
                #expect(start.m11 == start.m22 && start.m11 < 1)
                #expect(CATransform3DIsIdentity(end))
                #expect(fade.duration < pop.duration && pop.duration == group.duration)
            }
        }
    }

    @Test func hidingDuringEntranceClearsThePreviousFrame() throws {
        _ = NSApplication.shared
        let panel = QuickChatPanel()
        defer { panel.close() }
        let view = try #require(panel.contentView)
        view.wantsLayer = true
        for _ in 0..<2 {
            panel.animateIn(draft: nil)
            #expect(view.alphaValue == 1)
            panel.resetEntrance()
            #expect(view.alphaValue == 0)
            #expect(view.layer?.animation(forKey: "quickChatShow") == nil)
        }
    }
}
