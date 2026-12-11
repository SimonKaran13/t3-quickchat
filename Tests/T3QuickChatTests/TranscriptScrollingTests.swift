import AppKit
import SwiftUI
import Testing
@testable import T3QuickChat

/// The transcript got stuck: the reader couldn't scroll it, and it kept using CPU while hidden.
/// See `ScrollRace` for how.
@MainActor
@Suite(.serialized)
struct TranscriptScrollingTests {
    /// AppKit's side of the bug, with no SwiftUI involved: once a non-animated scroll lands while
    /// an animated one starts, every scroll the reader makes is undone on the next frame.
    @Test func interruptedAnimatedScrollPinsTheClipView() {
        ScrollRace.reset()
        let window = Self.window(size: NSSize(width: 300, height: 200))
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scrollView.documentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 3000))
        window.contentView = scrollView
        defer { window.close() }
        let clipView = scrollView.contentView
        spin(0.2)

        Self.animatedScroll(clipView, to: 1000)
        spin(0.6)
        ScrollRace.arm(clipView)
        Self.animatedScroll(clipView, to: 1500)
        spin(0.6)
        ScrollRace.disarm()
        #expect(ScrollRace.injected == 1)

        Self.readerScrolls(scrollView, to: 200)
        #expect(clipView.bounds.origin.y == 1500, "AppKit no longer pins the clip view; the race may be fixed")
    }

    /// The transcript as the bar drives it through a few turns: the reply streams in, and the
    /// turn ends with the last snapshot and the run status changing in one pass
    /// (`ChatStore.applySnapshot`). It starts out long, or short and growing to its height limit.
    /// Following along must not animate, and the reader must still be able to scroll after,
    /// even when a non-animated scroll races the transcript following along.
    @Test(arguments: [24, 2])
    func transcriptStaysScrollableWhenTurnsEnd(startingMessages: Int) throws {
        ScrollRace.reset()
        let model = TranscriptModel(count: startingMessages)
        let window = Self.window(size: NSSize(width: 400, height: 300))
        let hosting = NSHostingView(rootView: TranscriptFixture(model: model))
        hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = hosting
        defer { window.close() }
        spin(0.5)
        let scrollView = try #require(Self.transcriptScrollView(in: hosting))
        let clipView = scrollView.contentView

        ScrollRace.arm(clipView)
        for turn in 1...3 {
            model.startTurn(prompt: "Question \(turn)?")
            spin(0.5)
            for part in 1...3 {
                model.stream(reply: String(repeating: "Part \(part) of answer \(turn), streaming in.\n", count: part))
                spin(0.4)
            }
            model.finishTurn()
            spin(1)
        }
        ScrollRace.disarm()

        #expect(ScrollRace.animatedScrolls == 0, "following the transcript started \(ScrollRace.animatedScrolls) animated scrolls")
        let bottom = clipView.bounds.origin.y
        Self.wheel(scrollView, up: 200)
        #expect(clipView.bounds.origin.y < bottom - 100, "scrolling up from y=\(bottom) left the transcript at y=\(clipView.bounds.origin.y)")
    }

    // MARK: Helpers

    private static func window(size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 120, y: 120), size: size),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        return window
    }

    /// What SwiftUI's `ScrollView` calls for an animated scroll.
    private static func animatedScroll(_ clipView: NSClipView, to y: CGFloat) {
        typealias ScrollTo = @convention(c) (AnyObject, Selector, UnsafePointer<CGPoint>, Bool, Int) -> Void
        let selector = NSSelectorFromString("_scrollTo:animateScroll:flashScrollerKnobs:")
        let scrollTo = unsafeBitCast(class_getMethodImplementation(NSClipView.self, selector), to: ScrollTo.self)
        var point = NSPoint(x: 0, y: y)
        scrollTo(clipView, selector, &point, true, 0)
    }

    /// The reader turns the scroll wheel, a few lines at a time.
    private static func wheel(_ scrollView: NSScrollView, up distance: Int32) {
        let window = scrollView.window!
        let center = scrollView.convert(NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil)
        let onScreen = window.convertPoint(toScreen: center)
        let screenHeight = NSScreen.screens[0].frame.height
        for _ in 0..<(distance / 40) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 40, wheel2: 0, wheel3: 0)!
            event.location = CGPoint(x: onScreen.x, y: screenHeight - onScreen.y)
            scrollView.scrollWheel(with: NSEvent(cgEvent: event)!)
            spin(1.0 / 60)
        }
        spin(0.3)
    }

    /// The reader drags the transcript to `y`; a few frames pass.
    private static func readerScrolls(_ scrollView: NSScrollView, to y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        spin(0.3)
    }

    private static func transcriptScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap { transcriptScrollView(in: $0) }.first
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Stands in for `ChatStore`: what the transcript reads, changed the way the store changes it.
@MainActor
private final class TranscriptModel: ObservableObject {
    @Published private(set) var messages: [T3Message]
    @Published private(set) var phase: ChatStore.Phase = .idle

    init(count: Int) {
        messages = (0..<count).map { index in
            T3Message(
                id: "m\(index)",
                role: index.isMultiple(of: 2) ? "user" : "assistant",
                text: "Message \(index): a line or two of text that fills the transcript.",
                runId: nil
            )
        }
    }

    /// Like `ChatStore.send`.
    func startTurn(prompt: String) {
        withAnimation(Motion.layout) {
            messages.append(T3Message(id: "m\(messages.count)", role: "user", text: prompt, runId: nil))
        }
        phase = .working
    }

    /// Like `ChatStore.applySnapshot` while the run streams its reply.
    func stream(reply: String) {
        var visible = messages
        if visible.last?.role == "assistant" { visible.removeLast() }
        visible.append(T3Message(id: "reply\(replies)", role: "assistant", text: reply, runId: nil))
        withAnimation(Motion.layout) { messages = visible }
    }

    /// Like `ChatStore.applySnapshot` when the run completes: the last snapshot of the reply,
    /// and the run status, in one pass.
    func finishTurn() {
        stream(reply: (messages.last?.text ?? "") + "Done.")
        phase = .idle
        replies += 1
    }

    private var replies = 0
}

/// The transcript's scroll view, laid out as `QuickChatView` lays it out: as tall as its lines,
/// up to a limit, growing in an animation.
private struct TranscriptFixture: View {
    @ObservedObject var model: TranscriptModel
    @State private var follows = true
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.messages) { message in
                        Text(message.text)
                            .frame(maxWidth: .infinity, alignment: message.role == "user" ? .trailing : .leading)
                            .transition(.opacity.combined(with: .offset(y: 8)))
                    }
                    if model.phase == .working {
                        Text("Working  3s").transition(.opacity)
                    }
                    Color.clear.frame(height: 1).id(TranscriptFollowing.bottomID)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    withAnimation(Motion.layout) { contentHeight = height }
                }
            }
            .frame(height: min(max(contentHeight, 30), 300))
            .scrollIndicators(.automatic)
            .modifier(TranscriptFollowing(
                proxy: proxy,
                messages: model.messages,
                phase: model.phase,
                queue: [],
                notice: nil,
                pickerOpen: false,
                follows: $follows
            ))
        }
        .frame(width: 400, height: 300, alignment: .top)
    }
}
