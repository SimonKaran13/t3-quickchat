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
    var onCommandKeyChanged: ((Bool) -> Void)?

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
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none // SwiftUI animates the content instead
        followThemeAppearance()
    }

    /// Menus and scrollers take the light or dark look of T3 Code's theme.
    private func followThemeAppearance() {
        withObservationTracking {
            appearance = NSAppearance(named: Theme.isDark ? .darkAqua : .aqua)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.followThemeAppearance() }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// AppKit would otherwise shove the panel fully onto whichever screen holds most of it.
    /// The controller places it deliberately, so leave the frame alone.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged {
            onCommandKeyChanged?(event.modifierFlags.contains(.command))
        }
        super.sendEvent(event)
    }

    override func becomeKey() {
        super.becomeKey()
        onCommandKeyChanged?(NSEvent.modifierFlags.contains(.command))
    }

    override func resignKey() {
        super.resignKey()
        onCommandKeyChanged?(false)
        onResignKey?()
    }
}

@MainActor
final class QuickChatViewport: ObservableObject {
    @Published var contentHeightLimit = QuickChatController.canvasHeight - 2 * QuickChatView.outerPadding
    @Published var commandKeyDown = false
}

@MainActor
final class QuickChatController {
    static let canvasHeight: CGFloat = 660
    private static let screenMargin: CGFloat = 8

    let store: ChatStore
    private let panel = QuickChatPanel()
    private let viewport = QuickChatViewport()
    private var hosting: NSHostingView<AnyView>!
    /// Invalidates a pending order-out when the bar is shown again mid-animation.
    private var generation = 0
    private var layout = QuickChatView.Layout()
    private var refitWork: DispatchWorkItem?

    init(store: ChatStore, updates: UpdateController) {
        self.store = store
        let root = QuickChatView(
            store: store,
            viewport: viewport,
            updates: updates,
            onDismiss: { [weak self] in self?.hide() },
            onLayout: { [weak self] layout in
                guard let self else { return }
                let pickerInLayout = layout.pickerOpen || self.layout.pickerOpen
                let topOffset = pickerInLayout ? layout.upperCardHeight - self.layout.upperCardHeight : 0
                self.layout = layout
                if self.panel.isVisible, self.store.presented {
                    self.keepOnScreen(animated: topOffset == 0, topOffset: topOffset)
                }
            },
            onAttach: { [weak self] in self?.chooseFiles() },
            onDropAccepted: { [weak self] in self?.takeFocus() }
        )
        hosting = NSHostingView(rootView: AnyView(root))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.onCancel = { [weak self] in
            guard let self else { return }
            if self.store.modelPickerOpen {
                withAnimation(Motion.out) { self.store.modelPickerOpen = false }
                self.store.focusRequests.send()
            } else if self.store.editingQueuedMessageID != nil {
                self.store.cancelQueueEdit()
            } else {
                self.hide()
            }
        }
        panel.onResignKey = { [weak self] in self?.lostFocus() }
        panel.onCommandKeyChanged = { [weak viewport] held in viewport?.commandKeyDown = held }

        // After a drag ends, re-fit the panel to wherever it was dropped.
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefitAfterDrag() }
        }
    }

    private func scheduleRefitAfterDrag() {
        refitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.panel.isVisible, self.store.presented else { return }
            if NSEvent.pressedMouseButtons != 0 {
                self.scheduleRefitAfterDrag() // still dragging
            } else {
                self.keepOnScreen(animated: true)
            }
        }
        refitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    // MARK: Focus

    /// True while a file picker of ours is up, which takes key focus without dismissing the bar.
    private var keepOpen = false
    var isKey: Bool { panel.isKeyWindow }

    /// Clicking another app hides the bar, but a press that turns into a drag might be files on
    /// their way here. So the bar waits for the button to come up: a click hides it then, and
    /// a drag gets a moment to land its drop.
    private func lostFocus() {
        guard !keepOpen else { return }
        guard NSEvent.pressedMouseButtons != 0 else { return hide() }
        waitForMouseUp(from: NSEvent.mouseLocation, moved: false)
    }

    private func waitForMouseUp(from start: NSPoint, moved: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self, self.panel.isVisible, self.store.presented, !self.keepOpen, !self.panel.isKeyWindow else { return }
            let now = NSEvent.mouseLocation
            let dragged = moved || hypot(now.x - start.x, now.y - start.y) > 4
            if NSEvent.pressedMouseButtons != 0 {
                self.waitForMouseUp(from: start, moved: dragged)
            } else if dragged {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, !self.panel.isKeyWindow, !self.keepOpen else { return }
                    self.hide()
                }
            } else {
                self.hide()
            }
        }
    }

    /// Takes keyboard focus back, e.g. after files were dropped on the bar.
    private func takeFocus() {
        panel.makeKeyAndOrderFront(nil)
        store.focusRequests.send()
    }

    /// The + button: a standard file picker above the bar.
    private func chooseFiles() {
        guard !keepOpen else { return }
        keepOpen = true
        let previousApp = NSWorkspace.shared.frontmostApplication
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.prompt = "Attach"
        picker.message = "Choose files or images to attach"
        picker.level = .modalPanel // above the floating bar
        NSApp.activate(ignoringOtherApps: true) // an accessory app's picker can't take keys otherwise
        picker.begin { [weak self] response in
            let urls = response == .OK ? picker.urls : []
            // Hand the foreground back, then return keyboard focus to the bar.
            if let previousApp, previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApp.activate()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard let self else { return }
                if !urls.isEmpty { self.store.attach(urls: urls) }
                self.takeFocus()
                self.keepOpen = false
            }
        }
    }

    func toggle() {
        store.presented ? hide() : show()
    }

    func show() {
        generation += 1
        if !panel.isVisible || !store.presented {
            store.startT3IfNeeded()
            if !store.hasConversation {
                store.refreshBranches()
                store.refreshCatalog()
            }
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

    /// Opens with the composer's first line under the mouse pointer, on the pointer's screen.
    private func positionAtPointer() {
        let pointer = Self.debugPointer ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        updateViewport(for: screen)
        let frame = fittedFrame(
            x: pointer.x - QuickChatView.width / 2,
            top: pointer.y + 22 + QuickChatView.cardTopInset,
            on: screen
        )
        panel.setFrame(frame, display: true)
    }

    /// Re-fits the panel to the screen its card is on. Runs when the content grows (into a
    /// chat, or the model picker opening near the bottom edge) and after the bar is dragged.
    private func keepOnScreen(animated: Bool, topOffset: CGFloat = 0) {
        let current = panel.frame
        let cardPoint = NSPoint(x: current.midX, y: current.maxY - QuickChatView.cardTopInset - 20)
        let screen = NSScreen.screens.first { NSMouseInRect(cardPoint, $0.frame, false) } ?? panel.screen ?? NSScreen.main
        updateViewport(for: screen)
        // When a picker needs extra space, make room above the composer.
        let frame = fittedFrame(x: current.minX, top: current.maxY + topOffset, on: screen)
        guard !NSEqualRects(frame.integral, current.integral) else { return }

        // Only a move is animated. A bare resize just uncovers more transparent canvas.
        let moves = abs(frame.minX - current.minX) > 0.5 || abs(frame.maxY - current.maxY) > 0.5
        if animated, moves {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func updateViewport(for screen: NSScreen?) {
        let canvasLimit = Self.canvasHeight - 2 * QuickChatView.outerPadding
        let screenLimit = screen.map { $0.visibleFrame.height - 2 * Self.screenMargin } ?? canvasLimit
        let limit = min(canvasLimit, screenLimit)
        if viewport.contentHeightLimit != limit { viewport.contentHeightLimit = limit }
    }

    /// The panel frame for a wanted left edge and top edge: nudged so everything drawn stays
    /// visible, and cut off at the screen's bottom so the transparent canvas never spills
    /// onto a neighbouring display (macOS draws a window on one display only).
    private func fittedFrame(x: CGFloat, top: CGFloat, on screen: NSScreen?) -> NSRect {
        let width = QuickChatView.width
        guard let screen else { return NSRect(x: x, y: top - Self.canvasHeight, width: width, height: Self.canvasHeight) }
        let visible = screen.visibleFrame
        let pad = QuickChatView.outerPadding
        let margin = Self.screenMargin

        let minX = visible.minX + margin - pad
        let maxX = visible.maxX - margin - pad - QuickChatView.cardWidth
        let fittedX = min(max(x, minX), max(minX, maxX))

        let height = max(layout.height, 150)
        let lowestTop = visible.minY + margin + height + pad
        let highestTop = min(visible.maxY - margin + pad, screen.frame.maxY)
        let fittedTop = min(max(top, lowestTop), highestTop) // the top wins if it can't all fit
        let bottom = max(fittedTop - Self.canvasHeight, screen.frame.minY)
        return NSRect(x: fittedX, y: bottom, width: width, height: fittedTop - bottom)
    }

    /// Debug aid: T3QC_AT="x,y" (screen points, origin bottom-left) stands in for the pointer.
    private static let debugPointer: NSPoint? = {
        guard let parts = ProcessInfo.processInfo.environment["T3QC_AT"]?.split(separator: ",").map({ Double($0) }),
              parts.count == 2, let x = parts[0], let y = parts[1] else { return nil }
        return NSPoint(x: x, y: y)
    }()
}
