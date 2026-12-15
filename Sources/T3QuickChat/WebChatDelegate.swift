import AppKit
import QuartzCore
import WebKit

/// T3's floating web client, shared by the installed app and the isolated test build.
@MainActor
final class WebChatDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    var config: QuickChatConfig
    private var session: WebChatSession
    private var sessionPath: String
    private let panel = QuickChatPanel()
    private let updates: UpdateController
    private var web: WKWebView!
    private var origin: URL?
    private var connecting = false
    private var ready = false
    // Keep a single viewport for T3's floating menus. Only the composer and chips
    // draw into it until T3 navigates from the draft to a conversation.
    private let canvas = NSSize(width: 660, height: 660)
    private var isDraft = true
    private var composerTop: CGFloat = 420
    private var composerShift: CGFloat = 0
    private var draftHeight: CGFloat = 145
    private var drag: WebChatDrag?
    private var dragDisplayLink: CADisplayLink?
    private var dragDisplayScreen: NSScreen?
    private var lastMouseSample: CFTimeInterval = 0
    private var pendingRelease: (time: CFTimeInterval, point: NSPoint)?
    private var settling: Task<Void, Never>?
    private var dragCover: NSImageView?
    private var pendingReveal: UUID?
    private var filePicker: NSOpenPanel?
    private var loadTimeout: Task<Void, Never>?
    private let notice = NSTextField(labelWithString: "Connecting to T3 Code…")

    init(config: QuickChatConfig, updates: UpdateController) {
        self.config = config
        self.sessionPath = config.t3Path
        self.session = WebChatSession(cliPath: config.t3Path)
        self.updates = updates
        super.init()

        let container = NSView(frame: NSRect(origin: .zero, size: canvas))
        container.wantsLayer = true
        container.layer?.cornerRadius = 18
        container.layer?.masksToBounds = true
        web = WebChatPage.makeWebView(frame: container.bounds, handler: self)
        web.navigationDelegate = self
        web.uiDelegate = self
        container.addSubview(web)
        notice.alignment = .center
        notice.maximumNumberOfLines = 3
        notice.frame = NSRect(x: 60, y: canvas.height / 2 - 30, width: canvas.width - 120, height: 60)
        notice.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        notice.drawsBackground = true
        notice.backgroundColor = .windowBackgroundColor
        notice.wantsLayer = true
        notice.layer?.cornerRadius = 12
        notice.layer?.masksToBounds = true
        container.addSubview(notice)
        panel.setContentSize(container.frame.size)
        panel.contentView = container
        panel.resetEntrance()
        // Stay floating when focus returns to another app. Only the hotkey and
        // menu toggle order the panel out.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleMouse(event)
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return event }
            switch event.charactersIgnoringModifiers {
            case "n": self.newChat()
            case "o": self.openThread()
            default: return event
            }
            return nil
        }
        updates.onChange = { [weak self] in self?.refreshUpdateButton() }
        if T3App.serverIsRunning { connect() }
    }

    func stop() {
        panel.stopMouseTracking()
        stopDragDisplayLink()
        let session = session
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await session.signOut()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    private func refreshUpdateButton() {
        guard ready else { return }
        web.callAsyncJavaScript("window.quickUpdate?.(action, label)",
            arguments: ["action": updates.action?.rawValue ?? "", "label": updates.actionLabel],
            in: nil, in: .defaultClient, completionHandler: nil)
    }

    func toggle() {
        if panel.isVisible {
            filePicker?.cancel(nil)
            settling?.cancel()
            stopDragDisplayLink()
            drag = nil
            if pendingReveal != nil { web.alphaValue = 0 }
            pendingReveal = nil
            panel.orderOut(nil)
            panel.stopMouseTracking()
            panel.resetEntrance()
            if let dragCover {
                dragCover.removeFromSuperview()
                self.dragCover = nil
                web.alphaValue = 1
            }
        } else {
            show()
        }
    }

    func show(at point: NSPoint = NSEvent.mouseLocation) {
        if !connecting && origin.map(session.isCurrent) != true { connect() }
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        var needsLayout = false
        if let screen {
            let bounds = WebChatPlacement.bounds(in: screen.visibleFrame)
            let placement = WebChatPlacement(at: point, in: bounds, canvas: canvas, draft: isDraft)
            needsLayout = panel.frame.size != placement.frame.size ||
                (isDraft && (composerTop != placement.top || composerShift != 0))
            panel.setFrame(placement.frame, display: false)
            composerTop = placement.top
            composerShift = 0
        }

        // Order in immediately so WebKit can paint and accept typing. The
        // common case (same layout, different screen origin) needs no wait.
        panel.hasShadow = ready && !isDraft
        if !notice.isHidden { panel.mouseRegions = [noticeRegion] }
        panel.updateMouseTracking()
        let waitForLayout = ready && (needsLayout || web.alphaValue == 0)
        if waitForLayout { revealAfterLayout() }
        panel.makeKeyAndOrderFront(nil)
        if !waitForLayout { animateIn() }
        focus()
    }

    private func animateIn() {
        let size = panel.frame.size
        let top = max(WebChatPlacement.minimumTop, min(composerTop, size.height - draftHeight))
        let inset = WebChatPlacement.inset
        let card = CGRect(x: 0, y: size.height - top - draftHeight + inset,
                          width: size.width, height: draftHeight + WebChatPlacement.minimumTop - 2 * inset)
        panel.animateIn(draft: ready && isDraft ? card : nil)
    }

    private var positionScript: String {
        "window.positionComposer?.(\(composerTop), \(composerShift))"
    }

    private func revealAfterLayout() {
        let id = UUID()
        pendingReveal = id
        let reveal: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, pendingReveal == id, panel.isVisible else { return }
            pendingReveal = nil
            notice.isHidden = true
            web.alphaValue = 1
            animateIn()
        }
        // positionComposer measures the new bounds synchronously. Start the
        // fade on that acknowledgement instead of waiting for WebKit's first
        // animation frame, which can be throttled while the window wakes up.
        web.evaluateJavaScript(positionScript, in: nil, in: .defaultClient) { _ in reveal() }
        // Never leave an invisible key window if the web process stalls.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { reveal() }
    }

    private func handleMouse(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            stopDragDisplayLink()
            drag = nil
            guard event.window === panel, panel.acceptsMouse(at: event.locationInWindow) else { return event }
            let option = event.modifierFlags.contains(.option)
            let start = panel.convertPoint(toScreen: event.locationInWindow)
            // WebKit will authorize a normal drag only on non-interactive space.
            let desktop = NSScreen.screens.reduce(NSRect.null) { $0.union($1.visibleFrame) }
            let scale = max(1, screen(at: start)?.backingScaleFactor ?? panel.backingScaleFactor)
            let visibleTop = max(WebChatPlacement.minimumTop, min(composerTop, panel.frame.height - draftHeight))
            drag = WebChatDrag(start: start, frame: panel.frame,
                               composerTop: isDraft ? visibleTop : nil,
                               option: option, allowed: option, desktop: desktop,
                               backingScale: scale, draftHeight: draftHeight,
                               composerShift: isDraft ? composerShift : 0)
            return option ? nil : event
        case .leftMouseDragged:
            guard drag?.allowed == true, panel.isVisible else { return event }
            // Only move the native window while tracking. Its transparent margins
            // can cross screen edges without making T3 lay out the page again.
            trackFromMouseEvent()
            return nil
        case .leftMouseUp:
            let option = drag?.option == true
            endDrag(at: event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation)
            return option ? nil : event
        default:
            return event
        }
    }

    private func endDrag(at point: NSPoint) {
        stopDragDisplayLink()
        defer {
            drag = nil
            if panel.isVisible { panel.updateMouseRouting() }
        }
        guard drag?.allowed == true, panel.isVisible else { return }
        trackDrag(at: point)
        if drag?.moved == true { finishDrag(at: point) }
    }

    private func authorizeDrag() {
        guard drag != nil, panel.isVisible else { return }
        drag?.allowed = true
        trackFromMouseEvent()
    }

    private func trackFromMouseEvent() {
        lastMouseSample = CACurrentMediaTime()
        let point = NSEvent.mouseLocation
        trackDrag(at: point)
        if drag?.moved == true, dragDisplayLink == nil, let target = screen(at: point) {
            // A mere click on a chip must let the previous edge adjustment finish.
            settling?.cancel()
            attachDragDisplayLink(to: target)
        }
    }

    private func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? panel.screen ?? NSScreen.main
    }

    private func attachDragDisplayLink(to targetScreen: NSScreen) {
        dragDisplayLink?.invalidate()
        dragDisplayScreen = targetScreen
        drag?.backingScale = max(1, targetScreen.backingScaleFactor)
        let link = targetScreen.displayLink(target: self, selector: #selector(dragDisplayLinkTick(_:)))
        link.preferredFrameRateRange = QuickChatPanel.frameRateRange(for: targetScreen.maximumFramesPerSecond)
        link.add(to: .main, forMode: .common)
        dragDisplayLink = link
    }

    private func stopDragDisplayLink() {
        dragDisplayLink?.invalidate()
        dragDisplayLink = nil
        dragDisplayScreen = nil
        pendingRelease = nil
    }

    @objc private func dragDisplayLinkTick(_ link: CADisplayLink) {
        guard link === dragDisplayLink else { return }
        guard drag?.allowed == true, panel.isVisible else {
            stopDragDisplayLink()
            return
        }
        let now = CACurrentMediaTime()
        // Give the real mouse-up event priority. If macOS lost it, settle
        // where the button was released, even if the pointer has moved on.
        if let pendingRelease {
            if now - pendingRelease.time >= 0.05 { endDrag(at: pendingRelease.point) }
            return
        }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            pendingRelease = (now, NSEvent.mouseLocation)
            return
        }
        let point = NSEvent.mouseLocation
        if let current = dragDisplayScreen, !current.frame.contains(point),
           let next = NSScreen.screens.first(where: { $0.frame.contains(point) }),
           next !== current {
            attachDragDisplayLink(to: next)
        }
        // AppKit normally coalesces mouse events to the display refresh. Let
        // them drive the window immediately, and fill in gaps when delivery
        // stalls instead of holding a fresh event for the next display tick.
        if now - lastMouseSample >= link.duration {
            trackDrag(at: point)
        }
    }

    private func trackDrag(at point: NSPoint) {
        if let origin = drag?.trackingOrigin(at: point), origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
    }

    private func finishDrag(at point: NSPoint) {
        guard var finished = drag,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? panel.screen else { return }
        finished.backingScale = max(1, screen.backingScaleFactor)
        guard let next = finished.releasePosition(at: point, in: screen.visibleFrame) else { return }
        guard let top = next.composerTop, isDraft, top != composerTop || next.shift != composerShift else {
            if panel.frame.origin != next.origin { panel.setFrameOrigin(next.origin) }
            return
        }

        // Bring the invisible viewport back on screen so T3 can place menus.
        // Cover the single asynchronous WebKit layout with the last frame at
        // its original screen position, avoiding a flash at the old offset.
        settling = Task { [weak self] in
            guard let self else { return }
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = false
            let image = try? await web.takeSnapshot(configuration: config)
            guard !Task.isCancelled, panel.isVisible else { return }
            // Sending during the snapshot switches to conversation layout.
            guard isDraft else {
                panel.setFrameOrigin(next.origin)
                return
            }
            let cover = NSImageView(frame: web.frame.offsetBy(dx: panel.frame.minX - next.origin.x,
                                                             dy: panel.frame.minY - next.origin.y))
            if let image {
                cover.image = image
                dragCover?.removeFromSuperview()
                dragCover = cover
                panel.contentView?.addSubview(cover)
                web.alphaValue = 0
            }
            defer {
                if dragCover === cover {
                    web.alphaValue = 1
                    cover.removeFromSuperview()
                    dragCover = nil
                }
            }
            panel.setFrameOrigin(next.origin)
            composerTop = top
            composerShift = next.shift
            _ = try? await web.callAsyncJavaScript("""
                window.positionComposer?.(top, shift);
                if (!document.hidden) await new Promise(resolve => {
                    // A hidden or occluded WebView can suspend animation frames.
                    const fallback = setTimeout(resolve, 120);
                    requestAnimationFrame(() => requestAnimationFrame(() => {
                        clearTimeout(fallback);
                        resolve();
                    }));
                });
                """, arguments: ["top": top, "shift": next.shift], in: nil, contentWorld: .defaultClient)
        }
    }

    private func focus() {
        guard panel.isKeyWindow, ready else { return }
        panel.makeFirstResponder(web)
        web.evaluateJavaScript("window.focusComposer?.()", in: nil, in: .defaultClient)
    }

    @objc func newChat() {
        if !panel.isVisible { show() }
        guard !connecting else { return }
        guard let origin, session.isCurrent(origin) else { connect(); return }
        guard ready else { return } // A fresh connection already opens a draft.
        web.evaluateJavaScript("window.newChat()", in: nil, in: .defaultClient)
    }

    @objc func openThread() {
        let path = web.url?.pathComponents ?? []
        if path.count == 3, UUID(uuidString: path[1]) != nil, let app = T3App.url(named: config.t3AppName),
           let url = URL(string: "t3code://threads")?.appendingPathComponent(path[1]).appendingPathComponent(path[2]) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            T3App.launch(named: config.t3AppName)
        }
    }

    private var noticeRegion: CGPath {
        let box = notice.frame
        return CGPath(roundedRect: CGRect(x: box.minX, y: panel.frame.height - box.maxY,
                                         width: box.width, height: box.height),
                      cornerWidth: 12, cornerHeight: 12, transform: nil)
    }

    private func showNotice(_ message: String) {
        loadTimeout?.cancel()
        pendingReveal = nil
        origin = nil
        notice.stringValue = message
        notice.isHidden = false
        panel.mouseRegions = [noticeRegion]
        web.isHidden = true
        ready = false
        if panel.isVisible { panel.contentView?.alphaValue = 1 }
    }

    @objc func connect() {
        guard !connecting else { return }
        connecting = true
        showNotice("Connecting to T3 Code…")
        Task {
            defer { connecting = false }
            do {
                guard await T3App.startServer(named: config.t3AppName) else { throw T3ServerError.didNotStart }
                if web.url != nil { await session.signOut() }
                // A config reload must not discard a draft. Switch CLI paths on reconnect.
                if sessionPath != config.t3Path {
                    sessionPath = config.t3Path
                    session = WebChatSession(cliPath: sessionPath)
                }
                let (url, cookie) = try await session.signIn()
                await web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                origin = url
                load(url)
            } catch {
                failed(error.localizedDescription)
            }
        }
    }

    private func load(_ url: URL) {
        loadTimeout?.cancel()
        ready = false
        web.alphaValue = 0
        web.isHidden = false
        web.load(URLRequest(url: url))
        loadTimeout = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled && !ready { failed("T3 Code didn't load the composer.") }
        }
    }

    private func failed(_ message: String) {
        showNotice(message + "\nReopen the panel to retry.")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let origin,
              message.frameInfo.securityOrigin.host == origin.host,
              message.frameInfo.securityOrigin.port == origin.port else { return }
        if message.body as? String == "drag" {
            authorizeDrag()
            return
        }
        if message.body as? String == "quickUpdate" {
            if panel.isVisible { updates.performAction() }
            return
        }
        guard let state = message.body as? [String: Any] else { return }
        if let boxes = state["regions"] as? [[CGFloat]] {
            if let height = state["height"] as? CGFloat, height > 0 { draftHeight = height }
            if ready {
                panel.mouseRegions = boxes.isEmpty && !isDraft ? nil : boxes.compactMap(QuickChatPanel.mouseRegion)
                if !isDraft && state["moving"] as? Bool == false { panel.invalidateShadow() }
            }
            return
        }
        guard let draft = state["draft"] as? Bool else { return }
        let wasReady = ready
        isDraft = draft
        if !draft { composerShift = 0 }
        ready = state["ready"] as? Bool == true
        if ready {
            loadTimeout?.cancel()
            panel.mouseRegions = isDraft ? [] : nil
            panel.hasShadow = !isDraft
            refreshUpdateButton()
            if !notice.isHidden && panel.isVisible {
                revealAfterLayout()
            } else {
                notice.isHidden = true
                web.alphaValue = 1
                if isDraft {
                    web.evaluateJavaScript(positionScript, in: nil, in: .defaultClient)
                }
            }
            if !wasReady { focus() }
        }
    }

    enum Destination { case webView, browser, cancel }

    static func destination(for url: URL, origin: URL, targetIsMain: Bool?, link: Bool) -> Destination {
        // An existing visualization frame owns its links. A nil target requests a new window.
        if targetIsMain == false { return .webView }
        let local = url.scheme == origin.scheme && url.host == origin.host && url.port == origin.port
        if link && (!local || targetIsMain == nil) {
            return ["https", "http"].contains(url.scheme) ? .browser : .cancel
        }
        return local || targetIsMain == nil ? .webView : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let origin else { decisionHandler(.cancel); return }
        switch Self.destination(for: url, origin: origin, targetIsMain: action.targetFrame?.isMainFrame,
                                link: action.navigationType == .linkActivated) {
        case .webView: decisionHandler(.allow)
        case .browser: NSWorkspace.shared.open(url); decisionHandler(.cancel)
        case .cancel: decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // WebKit blocks scripted popups without a gesture. Don't forward
        // window.open from an embedded visualization or arbitrary URL schemes.
        if action.sourceFrame.isMainFrame, let url = action.request.url,
           ["https", "http"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        ready = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed("Couldn't reach T3 Code.") }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed("Couldn't load T3 Code.") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        connect()
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard filePicker == nil, panel.isVisible else { completionHandler(nil); return }
        let previous = NSWorkspace.shared.frontmostApplication
        let picker = NSOpenPanel()
        filePicker = picker
        picker.allowsMultipleSelection = parameters.allowsMultipleSelection
        picker.canChooseDirectories = parameters.allowsDirectories
        picker.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { [weak self] result in
            self?.filePicker = nil
            completionHandler(result == .OK ? picker.urls : nil)
            if previous?.processIdentifier != getpid() { previous?.activate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, panel.isVisible else { return }
                panel.makeKeyAndOrderFront(nil)
                focus()
            }
        }
    }
}

struct WebChatPlacement {
    // Keep four points outside the viewport and four inside for draft shadows.
    static let inset: CGFloat = 4
    static let minimumTop: CGFloat = 32 + inset // 24pt project chip and 8pt gap

    static func bounds(in visible: NSRect) -> NSRect {
        visible.insetBy(dx: inset, dy: inset)
    }

    let frame: NSRect
    let top: CGFloat

    init(at point: NSPoint, in bounds: NSRect, canvas: NSSize, draft: Bool) {
        let width = min(canvas.width, bounds.width)
        let height = min(canvas.height, bounds.height)
        let x = min(max(bounds.minX, (point.x - width / 2).rounded()), bounds.maxX - width)
        // Keep the text caret near the pointer, with space for menus on the
        // longer side of the screen. The conversation uses the same frame.
        let bottom = point.y - (draft ? height - 442 : 126)
        let y = min(max(bounds.minY, bottom.rounded()), bounds.maxY - height)
        frame = NSRect(x: x, y: y, width: width, height: height)
        top = max(Self.minimumTop, min((frame.maxY - point.y - 22).rounded(), height - 145))
    }
}

/// Track relative to the original press, then fit the viewport once on release.
struct WebChatDrag {
    let start: NSPoint
    let frame: NSRect
    let composerTop: CGFloat?
    let option: Bool
    var allowed: Bool
    let desktop: NSRect
    var backingScale: CGFloat = 1
    var draftHeight: CGFloat = 145
    var composerShift: CGFloat = 0

    private(set) var moved = false

    private func align(_ value: CGFloat) -> CGFloat {
        backingScale > 1 ? (value * backingScale).rounded() / backingScale : value.rounded()
    }

    // Match the draft lane's responsive padding. Only the transparent part
    // can cross an edge, and an expanded conversation has no such padding.
    private var horizontalSlack: CGFloat {
        guard composerTop != nil else { return 0 }
        return min(50, max(16, (frame.width - 560) / 2)) - WebChatPlacement.inset
    }

    private func constrainedX(_ dx: CGFloat, in bounds: NSRect) -> CGFloat {
        let slack = horizontalSlack
        return max(bounds.minX - slack, min(align(frame.minX + dx) + composerShift,
                                           bounds.maxX - frame.width + slack))
    }

    mutating func trackingOrigin(at point: NSPoint) -> NSPoint? {
        let dx = point.x - start.x, dy = point.y - start.y
        guard moved || hypot(dx, dy) >= 3 else { return nil }
        moved = true
        // Only constrain the visible card. Use the whole desktop during the
        // gesture so crossing between displays doesn't snap to either edge.
        let bounds = WebChatPlacement.bounds(in: desktop)
        let above = composerTop.map { max(0, $0 - WebChatPlacement.minimumTop) } ?? 0
        let below = composerTop.map { max(0, frame.height - $0 - draftHeight) } ?? 0
        let x = constrainedX(dx, in: bounds) - composerShift
        let y = max(bounds.minY - below, min(align(frame.minY + dy), bounds.maxY - frame.height + above))
        return NSPoint(x: x, y: y)
    }

    func releasePosition(at point: NSPoint, in visible: NSRect) -> (origin: NSPoint, composerTop: CGFloat?, shift: CGFloat)? {
        let dx = point.x - start.x, dy = point.y - start.y
        guard moved || hypot(dx, dy) >= 3 else { return nil }
        let bounds = WebChatPlacement.bounds(in: visible)
        // Keep the entire viewport available to menus and the next conversation.
        // Move the draft inside it by exactly the amount the viewport moved back.
        let proposedX = constrainedX(dx, in: bounds)
        let x = max(bounds.minX, min(proposedX, bounds.maxX - frame.width))
        let proposedY = align(frame.minY + dy)
        let y = max(bounds.minY, min(proposedY, bounds.maxY - frame.height))
        let top = composerTop.map { max(WebChatPlacement.minimumTop, min($0 + y - proposedY, frame.height - draftHeight)) }
        return (NSPoint(x: x, y: y), top, proposedX - x)
    }
}
