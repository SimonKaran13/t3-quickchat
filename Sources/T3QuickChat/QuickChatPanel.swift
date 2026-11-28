import AppKit
import SwiftUI

/// A Spotlight-style panel: floats above every app, joins every Space and full-screen
/// app, and takes keyboard focus without activating this app or raising other windows.
///
/// The panel is a fixed, fully transparent canvas. The SwiftUI content sits at its top and
/// animates freely inside it, so growing into a chat never resizes the window.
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

    init(store: ChatStore) {
        self.store = store
        let root = QuickChatView(store: store, onDismiss: { [weak self] in self?.hide() })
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
        if !panel.isVisible {
            if !store.hasConversation { store.refreshBranches() }
            positionOnActiveScreen()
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

    /// Centered horizontally, with the bar a fifth of the way down the screen the mouse is on.
    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let width = QuickChatView.width
        let top = visible.maxY - visible.height * 0.2 + QuickChatView.outerPadding
        let height = min(Self.canvasHeight, top - visible.minY)
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: top - height, width: width, height: height), display: true)
    }
}
