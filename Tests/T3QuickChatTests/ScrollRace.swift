import AppKit
import ObjectiveC

/// Watches AppKit's animated scrolling and can force the race that left the transcript stuck.
///
/// An animated scroll runs on an `NSScrollAnimationHelper`, an `NSAnimation`. When one starts
/// again, `-[NSAnimation startAnimation]` marks it animating, then sets its progress back to 0,
/// which scrolls and calls out to the scroll view, and only then installs its display link. A
/// non-animated scroll of the same clip view in that window stops the animation (clearing the
/// mark) before the display link exists, so the link is installed anyway and can never be
/// stopped: every frame it moves the clip view back to the old target, and the reader can't
/// scroll. In the app the competing scroll is a second `scrollTo` or SwiftUI's own layout in the
/// same update; here `arm(_:)` issues it at exactly that moment, so the race happens every time.
/// A later animated scroll installs a new display link and frees the clip view, so the scroll
/// that sticks is the last one a burst starts; arming covers every start until `disarm()`.
enum ScrollRace {
    /// Animated scrolls started since the last `reset()`.
    private(set) static var animatedScrolls = 0
    /// How many times the armed scroll was issued.
    private(set) static var injected = 0

    private static var target: NSClipView?
    private static var startDepth = 0

    /// Issues a non-animated scroll of `clipView` inside each animated scroll's start.
    static func arm(_ clipView: NSClipView) { target = clipView }
    static func disarm() { target = nil }

    static func reset() {
        install()
        animatedScrolls = 0
        injected = 0
        target = nil
    }

    private static let installed: Void = {
        let helper: AnyClass = NSClassFromString("NSScrollAnimationHelper")!

        typealias ScrollToPoint = @convention(c) (AnyObject, Selector, CGPoint) -> Void
        swap(helper, "scrollToPoint:", as: ScrollToPoint.self) { original, selector in
            { (helper: AnyObject, point: CGPoint) in
                animatedScrolls += 1
                original(helper, selector, point)
            } as @convention(block) (AnyObject, CGPoint) -> Void
        }

        typealias Start = @convention(c) (AnyObject, Selector) -> Void
        swap(NSAnimation.self, "startAnimation", as: Start.self) { original, selector in
            { (animation: AnyObject) in
                startDepth += 1
                defer { startDepth -= 1 }
                original(animation, selector)
            } as @convention(block) (AnyObject) -> Void
        }

        typealias SetProgress = @convention(c) (AnyObject, Selector, Float) -> Void
        swap(helper, "setCurrentProgress:", as: SetProgress.self) { original, selector in
            { (helper: AnyObject, progress: Float) in
                original(helper, selector, progress)
                guard startDepth > 0, let clipView = target else { return }
                injected += 1
                clipView.scroll(to: clipView.bounds.origin)
            } as @convention(block) (AnyObject, Float) -> Void
        }
    }()

    private static func install() { _ = installed }

    private static func swap<F>(_ cls: AnyClass, _ name: String, as _: F.Type, _ wrap: (F, Selector) -> Any) {
        let selector = NSSelectorFromString(name)
        let method = class_getInstanceMethod(cls, selector)!
        let original = unsafeBitCast(method_getImplementation(method), to: F.self)
        method_setImplementation(method, imp_implementationWithBlock(wrap(original, selector)))
    }
}

/// Runs the main run loop, so display links fire and animations advance.
func spin(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}
