import AppKit
import SwiftUI

/// A Spotlight-style panel: floats above every app, joins every Space and full-screen
/// app, and takes keyboard focus without activating this app or raising other windows.
final class QuickChatPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onResignKey: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: QuickChatView.width, height: 120),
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
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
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
    let store: ChatStore
    private let panel = QuickChatPanel()
    private var hosting: NSHostingView<AnyView>!
    private var contentHeight: CGFloat = 120

    init(store: ChatStore) {
        self.store = store
        let root = QuickChatView(
            store: store,
            onHeightChange: { [weak self] height in self?.resize(to: height) },
            onDismiss: { [weak self] in self?.hide() }
        )
        hosting = NSHostingView(rootView: AnyView(root))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.onCancel = { [weak self] in
            guard let self else { return }
            if self.store.modelPickerOpen {
                self.store.modelPickerOpen = false
                self.store.focusRequests.send()
            } else {
                self.hide()
            }
        }
        panel.onResignKey = { [weak self] in self?.hide() }
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        if !store.hasConversation { store.refreshBranches() }
        positionOnActiveScreen()
        panel.makeKeyAndOrderFront(nil)
        store.focusRequests.send()
    }

    func hide() {
        guard panel.isVisible else { return }
        store.modelPickerOpen = false
        panel.orderOut(nil)
    }

    /// Centered horizontally, top edge a fifth of the way down the screen the mouse is on.
    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let width = QuickChatView.width
        let top = visible.maxY - visible.height * 0.2 + QuickChatView.outerPadding
        let frame = NSRect(x: visible.midX - width / 2, y: top - contentHeight, width: width, height: contentHeight)
        panel.setFrame(frame, display: true)
    }

    /// Keeps the top edge fixed while the SwiftUI content grows or shrinks.
    private func resize(to height: CGFloat) {
        let height = ceil(max(height, 40))
        guard abs(height - contentHeight) > 0.5 || panel.frame.height != height else { return }
        contentHeight = height
        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = height
        frame.size.width = QuickChatView.width
        frame.origin.y = top - height
        panel.setFrame(frame, display: true, animate: false)
        panel.invalidateShadow()
    }
}
