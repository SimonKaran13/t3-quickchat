import AppKit
import SwiftUI

/// A Spotlight-style panel: floats above every app, joins every Space and full-screen
/// app, and takes keyboard focus without activating this app or raising other windows.
///
/// The panel is a fixed, fully transparent canvas. The SwiftUI content sits at its top and
/// animates freely inside it, so growing into a chat never resizes the window.
/// Dragging the card moves it (see WindowDragArea).
final class QuickChatPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onResignKey: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: QuickChatView.width, height: QuickChatController.canvasHeight),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // the SwiftUI content draws its own shadows
        appearance = NSAppearance(named: .darkAqua)
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none // SwiftUI animates the content instead
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

@MainActor
final class QuickChatController {
    static let canvasHeight: CGFloat = 640

    let store: ChatStore
    private let panel = QuickChatPanel()
    private var hosting: NSHostingView<AnyView>!
    /// Invalidates a pending order-out when the bar is shown again mid-animation.
    private var generation = 0
    private var contentHeight: CGFloat = 0

    init(store: ChatStore) {
        self.store = store
        let root = QuickChatView(
            store: store,
            onDismiss: { [weak self] in self?.hide() },
            onContentHeight: { [weak self] height in
                guard let self else { return }
                self.contentHeight = height
                if self.panel.isVisible, self.store.presented { self.keepOnScreen(animated: true) }
            }
        )
        hosting = NSHostingView(rootView: AnyView(root))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.onCancel = { [weak self] in
            guard let self else { return }
            if self.store.modelPickerOpen {
                withAnimation(Motion.out) { self.store.modelPickerOpen = false }
                self.store.focusRequests.send()
            } else {
                self.hide()
            }
        }
        panel.onResignKey = { [weak self] in self?.hide() }
    }

    func toggle() {
        store.presented ? hide() : show()
    }

    func show() {
        generation += 1
        if !panel.isVisible || !store.presented {
            if !store.hasConversation { store.refreshBranches() }
            positionAtPointer()
        }
        panel.makeKeyAndOrderFront(nil)
        store.focusRequests.send()
        // Next runloop turn, so the first frame is drawn in its hidden state and can animate in.
        DispatchQueue.main.async {
            withAnimation(Motion.pop) { self.store.presented = true }
        }
    }

    func hide() {
        guard panel.isVisible, store.presented else { return }
        generation += 1
        let pending = generation
        withAnimation(Motion.out) {
            store.presented = false
            store.modelPickerOpen = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.outDuration) { [weak self] in
            guard let self, self.generation == pending else { return }
            self.panel.orderOut(nil)
        }
    }

    /// Opens with the composer's first line under the mouse pointer.
    private func positionAtPointer() {
        let pointer = Self.debugPointer ?? NSEvent.mouseLocation
        let width = QuickChatView.width
        let top = pointer.y + 22 + QuickChatView.cardTopInset
        panel.setFrame(
            NSRect(x: pointer.x - width / 2, y: top - Self.canvasHeight, width: width, height: Self.canvasHeight),
            display: true
        )
        keepOnScreen(animated: false)
    }

    /// Nudges the panel so everything it draws fits the screen it's on. Runs when the bar
    /// opens and whenever its content grows, e.g. into a chat near the bottom of the screen.
    private func keepOnScreen(animated: Bool) {
        let pad = QuickChatView.outerPadding
        var frame = panel.frame
        let cardPoint = NSPoint(x: frame.midX, y: frame.maxY - QuickChatView.cardTopInset - 20)
        let screen = NSScreen.screens.first { NSMouseInRect(cardPoint, $0.frame, false) } ?? panel.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        let margin: CGFloat = 8
        let minX = visible.minX + margin - pad
        let maxX = visible.maxX - margin - pad - QuickChatView.cardWidth
        frame.origin.x = min(max(frame.origin.x, minX), max(minX, maxX))

        let height = max(contentHeight, 150)
        let lowestTop = visible.minY + margin + height + pad
        let highestTop = visible.maxY - margin + pad
        let top = min(max(frame.maxY, lowestTop), highestTop) // the top wins if it can't all fit
        frame.origin.y = top - frame.height

        guard abs(frame.origin.x - panel.frame.origin.x) > 0.5 || abs(frame.origin.y - panel.frame.origin.y) > 0.5 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    /// Debug aid: T3QC_AT="x,y" (screen points, origin bottom-left) stands in for the pointer.
    private static let debugPointer: NSPoint? = {
        guard let parts = ProcessInfo.processInfo.environment["T3QC_AT"]?.split(separator: ",").map({ Double($0) }),
              parts.count == 2, let x = parts[0], let y = parts[1] else { return nil }
        return NSPoint(x: x, y: y)
    }()
}
