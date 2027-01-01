import Testing
import WebKit
@testable import T3QuickChat

struct WebChatTests {
    @MainActor
    @Test func visualizationLinksRespectTheirTargetFrame() {
        let origin = URL(string: "http://localhost:3000")!
        let external = URL(string: "https://example.org/details")!
        #expect(WebChatDelegate.destination(for: external, origin: origin, targetIsMain: false, link: true) == .webView)
        #expect(WebChatDelegate.destination(for: external, origin: origin, targetIsMain: nil, link: true) == .browser)
        #expect(WebChatDelegate.destination(for: external, origin: origin, targetIsMain: true, link: true) == .browser)
        #expect(WebChatDelegate.destination(for: external, origin: origin, targetIsMain: true, link: false) == .cancel)
        #expect(WebChatDelegate.destination(for: origin, origin: origin, targetIsMain: true, link: true) == .webView)
    }

    @Test func pairingRequiresLocalServerOrigin() throws {
        for address in ["http://127.0.0.1:3773", "http://localhost:3000", "http://[::1]:4000"] {
            let url = try #require(URL(string: address))
            #expect(WebChatSession.isLocal(url))
        }
        for address in ["http://127.0.0.1.example.org:3773", "http://example.org:3000",
                        "http://localhost:3773/path", "http://user@localhost:3773", "file:///tmp/t3"] {
            let url = try #require(URL(string: address))
            #expect(!WebChatSession.isLocal(url))
        }
    }

    @MainActor
    private final class Messages: NSObject, WKScriptMessageHandler {
        var modes: [Bool] = []
        var updateRequested = false
        var presses = 0
        var releases = 0
        var drags = 0
        var sends = 0
        var settledHeight: CGFloat?
        var maximumChatHeight: CGFloat = 0
        weak var panel: QuickChatPanel?

        func makeWebView() -> WKWebView {
            WebChatPage.makeWebView(frame: NSRect(x: 0, y: 0, width: 660, height: 660), handler: self)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.body as? String == "pressed" { presses += 1 }
            if message.body as? String == "released" { releases += 1 }
            if message.body as? String == "drag" { drags += 1 }
            if message.body as? String == "sent" { sends += 1 }
            if message.body as? String == "quickUpdate" { updateRequested = true }
            if let state = message.body as? [String: Any], let boxes = state["regions"] as? [[CGFloat]] {
                panel?.mouseRegions = boxes.isEmpty && modes.last == false ? nil : boxes.compactMap(QuickChatPanel.mouseRegion)
                if modes.last == false {
                    maximumChatHeight = max(maximumChatHeight, boxes.first?[3] ?? 660)
                }
                if state["moving"] as? Bool == false, let height = boxes.first?[3] {
                    settledHeight = height
                }
            }
            if let state = message.body as? [String: Any], state["ready"] as? Bool == true {
                if let draft = state["draft"] as? Bool { modes.append(draft) }
            }
        }

        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<100 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            Issue.record("WebKit failed to report the expected panel state")
        }
    }

    @MainActor
    @Test func homeIsUsableAndNewChatUsesTheLocalizedSidebarAction() async throws {
        let messages = Messages()
        let web = messages.makeWebView()
        web.loadHTMLString("""
            <main data-workspace-area="home"><button>Projekt hinzufügen</button></main>
            <button data-slot="sidebar-menu-button" aria-label="Neuer Chat"
              onclick="document.body.dataset.started = String(event.shiftKey)">
              <svg class="lucide-square-pen"></svg>
            </button>
            """, baseURL: URL(string: "http://localhost/"))
        try await messages.waitFor { messages.modes == [false] }
        let started = try await web.callAsyncJavaScript(
            "window.newChat(); return document.body.dataset.started",
            arguments: [:], in: nil, contentWorld: .defaultClient)
        #expect(started as? String == "true")
    }

    @MainActor
    @Test func sendsAreCountedOnlyWhenTheComposerEmpties() async throws {
        let messages = Messages()
        let web = messages.makeWebView()
        web.loadHTMLString("""
            <div data-chat-column><div data-chat-composer-stack><form data-chat-composer-form>
              <div data-testid="composer-editor" contenteditable="true"></div>
            </form></div></div>
            """, baseURL: URL(string: "http://localhost/draft/test"))
        try await messages.waitFor { messages.modes == [true] }
        // Let each mutation reach the page's observer before the next step.
        func step(_ script: String) async throws {
            _ = try await web.callAsyncJavaScript("""
                const input = document.querySelector('[data-testid=composer-editor]');
                const enter = options => input.dispatchEvent(
                    new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, ...options }));
                \(script)
                await new Promise(done => setTimeout(done, 20));
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
        }
        try await step("input.textContent = 'draft'; input.textContent = ''") // Deleted, not sent.
        try await step("enter({})") // Nothing to send.
        try await step("input.textContent = 'line'; enter({ shiftKey: true }); input.textContent = ''")
        #expect(messages.sends == 0)
        try await step("input.textContent = 'hello'; enter({})")
        #expect(messages.sends == 0) // Rejected or still sending.
        try await step("input.textContent = ''")
        try await messages.waitFor { messages.sends == 1 }
        try await step("""
            input.textContent = 'button';
            const button = document.createElement('button');
            button.type = 'submit';
            button.onclick = e => e.preventDefault();
            input.closest('form').append(button);
            button.click();
            input.textContent = '';
            """)
        try await messages.waitFor { messages.sends == 2 }
        try await step("""
            input.textContent = 'compact';
            const button = document.createElement('button');
            button.type = 'button';
            button.dataset.chatComposerTransitionActions = 'true';
            button.onclick = e => { e.stopPropagation(); input.textContent = ''; };
            input.closest('form').append(button);
            button.click();
            """)
        try await messages.waitFor { messages.sends == 3 }
    }

    @MainActor
    @Test func closingModelPickerRestoresComposerDragging() async throws {
        _ = NSApplication.shared
        let messages = Messages()
        let web = messages.makeWebView()
        let panel = QuickChatPanel()
        panel.setContentSize(web.frame.size)
        panel.contentView = web
        defer { panel.close() }
        // Acknowledge every press after the drag handler, including ignored ones.
        web.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.addEventListener('pointerdown', () => webkit.messageHandlers.panel.postMessage('pressed'), true)",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        web.loadHTMLString("""
            <div data-chat-column>
              <div data-chat-composer-stack>
                <div data-chat-composer-surface style="height:120px">
                  <div data-testid="composer-editor" contenteditable="true"></div>
                </div>
              </div>
              <div id="transparent" style="height:300px"></div>
            </div>
            <div data-slot="popover-popup" data-open>
              <input role="combobox" data-popup-open aria-expanded="true">
              <div role="listbox"></div>
            </div>
            """, baseURL: URL(string: "http://localhost/draft/test"))
        try await messages.waitFor { messages.modes == [true] }

        func press(_ selector: String, belowBottom offset: Int = -12) async throws {
            let count = messages.presses
            let y = try await web.evaluateJavaScript("document.querySelector('\(selector)').getBoundingClientRect().bottom + \(offset)")
            let point = NSPoint(x: 140, y: web.frame.height - (try #require(y as? CGFloat)))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
            }
            try await messages.waitFor { messages.presses > count }
        }

        try await press("[data-chat-composer-surface]")
        #expect(messages.drags == 0)
        // The picker remains mounted with its inner combobox still marked open.
        _ = try await web.evaluateJavaScript("""
            const picker = document.querySelector('[data-slot=popover-popup]');
            picker.removeAttribute('data-open');
            picker.setAttribute('data-closed', '');
            """)
        try await press("[data-chat-composer-surface]")
        #expect(messages.drags == 1)
        try await press("#transparent")
        #expect(messages.drags == 1)
        try await press("[contenteditable]")
        #expect(messages.drags == 2)
        try await press("[data-chat-composer-surface]", belowBottom: 2)
        #expect(messages.drags == 3)
        try await press("[data-chat-composer-surface]", belowBottom: 4)
        #expect(messages.drags == 3)
        _ = try await web.evaluateJavaScript("document.querySelector('[contenteditable]').textContent = 'Select this text'")
        try await press("[contenteditable]")
        #expect(messages.drags == 3)
    }

    @MainActor
    @Test func fastDragFromGapDoesNotSelectTextButTranscriptRemainsSelectable() async throws {
        _ = NSApplication.shared
        let messages = Messages()
        let web = messages.makeWebView()
        let panel = QuickChatPanel()
        panel.setContentSize(web.frame.size)
        panel.contentView = web
        defer { panel.close() }
        web.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.addEventListener('pointerup', () => webkit.messageHandlers.panel.postMessage('released'), true)",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        web.loadHTMLString("""
            <main data-chat-column style="font:18px monospace">
              <p>Selectable text in a conversation.</p>
              <p>Another paragraph above the composer.</p>
              <div data-chat-composer-stack><div data-chat-composer-surface style="height:100px">
                <div data-testid="composer-editor" contenteditable="true"></div>
              </div></div>
            </main>
            """, baseURL: URL(string: "http://localhost/chat/test"))
        try await messages.waitFor { messages.modes == [false] }
        func swipe(from selector: String) async throws -> String {
            let count = messages.releases
            let y = try await web.evaluateJavaScript("document.querySelector('\(selector)').getBoundingClientRect().bottom - 8")
            let start = NSPoint(x: 220, y: web.frame.height - (try #require(y as? CGFloat)))
            let end = NSPoint(x: 14, y: web.frame.height - 27)
            // Send the entire gesture without waiting for the native drag message.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: type == .leftMouseDown ? start : end,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                switch type {
                case .leftMouseDown: web.mouseDown(with: event)
                case .leftMouseDragged: web.mouseDragged(with: event)
                default: web.mouseUp(with: event)
                }
            }
            try await messages.waitFor { messages.releases > count }
            return try await web.evaluateJavaScript("getSelection().toString()") as? String ?? ""
        }
        let gapSelection = try await swipe(from: "[data-chat-composer-surface]")
        #expect(messages.drags == 1)
        #expect(gapSelection.isEmpty)
        let textSelection = try await swipe(from: "p:last-of-type")
        #expect(messages.drags == 1)
        #expect(!textSelection.isEmpty)
    }

    @MainActor
    @Test func onlyVisibleDraftSurfacesCaptureMouseEvents() async throws {
        _ = NSApplication.shared
        let messages = Messages()
        let web = messages.makeWebView()
        let panel = QuickChatPanel()
        panel.setContentSize(web.frame.size)
        panel.contentView = web
        defer { panel.close() }
        messages.panel = panel
        #expect(web.acceptsFirstMouse(for: nil))
        web.loadHTMLString("""
            <div data-chat-column>
              <div data-chat-composer-stack style="position:absolute;left:50px;top:100px;width:560px">
                <button data-draft-project-trigger style="position:absolute;right:0;top:-32px;width:130px"></button>
                <div data-slot="composer-host" style="position:relative;height:80px">
                  <div data-testid="composer-editor" contenteditable="true"></div>
                </div>
                <div data-slot="composer-context-strip" style="height:32px">
                  <button style="position:absolute;right:0;bottom:0;width:100px" data-composer-shortcut="composer.workspace">Branch</button>
                  <button data-composer-context-control style="position:absolute;left:0;bottom:0;width:100px">
                    <svg class="lucide lucide-shield-off"></svg>Full access
                  </button>
                </div>
              </div>
            </div>
            <div data-slot="popover-positioner" hidden style="position:absolute;left:300px;top:220px;width:300px;height:200px">
              <div role="dialog"><div role="listbox"></div></div>
            </div>
            """, baseURL: URL(string: "http://localhost/draft/test"))
        try await messages.waitFor { panel.mouseRegions?.count == 3 }
        func captures(_ x: CGFloat, _ y: CGFloat) -> Bool {
            panel.acceptsMouse(at: NSPoint(x: x, y: panel.frame.height - y))
        }
        #expect(captures(330, 140))
        #expect(captures(550, 80))
        #expect(captures(550, 200))
        #expect(!captures(100, 200)) // no invisible permissions button
        #expect(captures(47.5, 140))
        #expect(!captures(46.5, 140))
        #expect(captures(330, 182.5))
        #expect(!captures(330, 183.5))
        #expect(captures(550, 65.5))
        #expect(!captures(550, 64.5))
        #expect(!captures(550, 96)) // gap between the project chip and card
        #expect(!captures(51, 101)) // rounded corner
        #expect(!captures(35, 140))
        #expect(!captures(330, 80))
        #expect(!captures(330, 200))
        #expect(!captures(330, 360))

        // The download button floats above the card and disappears after an update.
        _ = try await web.callAsyncJavaScript("window.quickUpdate('download', 'Download update')",
            arguments: [:], in: nil, contentWorld: .defaultClient)
        try await messages.waitFor { captures(76, 80) }
        #expect(captures(62, 80))
        #expect(!captures(60, 80))
        _ = try await web.callAsyncJavaScript("window.quickUpdate('', '')",
            arguments: [:], in: nil, contentWorld: .defaultClient)
        try await messages.waitFor { !captures(76, 80) }

        _ = try await web.evaluateJavaScript("document.querySelector('[hidden]').hidden = false")
        try await messages.waitFor { panel.mouseRegions?.count == 4 }
        #expect(captures(330, 360))
        #expect(captures(298, 360))
        #expect(!captures(296, 360))
        #expect(!captures(260, 360))
        _ = try await web.evaluateJavaScript("""
            document.querySelector('[data-slot=popover-positioner]').setAttribute('data-closed', '');
            document.querySelector('[data-slot=composer-host]').style.height = '150px';
            """)
        try await messages.waitFor { panel.mouseRegions?.count == 3 && captures(330, 240) }
        #expect(!captures(330, 360))
        #expect(captures(550, 270))
        panel.mouseRegions = []
        panel.updateMouseRouting()
        #expect(panel.ignoresMouseEvents)
        panel.mouseRegions = nil
        panel.updateMouseRouting()
        #expect(!panel.ignoresMouseEvents)
    }

    @MainActor
    @Test func pickerKeepsDraftStationaryUntilConversationStarts() async throws {
        let messages = Messages()
        let web = messages.makeWebView()
        web.loadHTMLString("""
            <style>body, [data-workspace-area] {background:black} body {margin:0}
              [data-chat-composer-overlay] {height:100vh; box-sizing:border-box}
            </style>
            <div data-chat-column><header>Header</header>
              <div data-workspace-area="conversation"></div>
              <div data-chat-composer-overlay style="display:flex;flex-direction:column">
                <div class="chat-composer-lane">
                  <div data-chat-composer-stack>
                    <div style="position:absolute"><button data-draft-project-trigger aria-controls="projects">Project</button></div>
                    <div data-slot="composer-host" style="position:relative;height:90px">
                      <div data-testid="composer-editor" contenteditable="true"></div>
                    </div>
                    <div data-slot="composer-context-strip" style="height:40px"></div>
                    <div class="h-[calc(env(safe-area-inset-bottom)+1.25rem)]" style="height:20px"></div>
                  </div>
                </div>
              </div>
            </div>
            """, baseURL: URL(string: "http://localhost/draft/test"))
        try await messages.waitFor { messages.modes == [true] }
        let clear = try await web.evaluateJavaScript("""
            [document.body, document.querySelector('[data-workspace-area]')].every(
                e => getComputedStyle(e).backgroundColor === 'rgba(0, 0, 0, 0)'
            ) && document.querySelector('header').offsetHeight === 0
            """)
        #expect(clear as? Bool == true)
        let bounds = "JSON.stringify(document.querySelector('[data-testid=composer-editor]').getBoundingClientRect())"
        let initial = try await web.evaluateJavaScript(bounds) as? String
        for action in [UpdateController.Action.download, .downloading, .restart, nil] {
            let valid = try await web.callAsyncJavaScript("""
                window.quickUpdate(action, 'Update label');
                const buttons = document.querySelectorAll('[data-quick-update]');
                if (!action) return buttons.length === 0;
                const button = buttons[0];
                button.click();
                return buttons.length === 1 && button.textContent.trim() === '' &&
                    button.offsetWidth === 24 && button.offsetHeight === 24 &&
                    button.title === 'Update label' && button.querySelector('svg') !== null &&
                    !!button.querySelector('.quick-check') === (action === 'restart') &&
                    button.getAttribute('aria-label') === 'Update label' &&
                    button.disabled === (action === 'downloading');
                """, arguments: ["action": action?.rawValue ?? ""],
                in: nil, contentWorld: .defaultClient)
            #expect(valid as? Bool == true)
            let withUpdate = try await web.evaluateJavaScript(bounds) as? String
            #expect(withUpdate == initial)
        }
        #expect(!messages.updateRequested)
        _ = try await web.evaluateJavaScript("""
            document.querySelector('button').setAttribute('data-popup-open','');
            document.body.insertAdjacentHTML('beforeend', '<div role="dialog" data-open></div>');
            """)
        let withPicker = try await web.evaluateJavaScript(bounds) as? String
        #expect(withPicker == initial)
        _ = try await web.evaluateJavaScript("""
            document.querySelector('button').removeAttribute('data-popup-open');
            document.querySelector('[role=dialog]').remove()
            """)
        let after = try await web.evaluateJavaScript(bounds) as? String
        #expect(after == initial)
        #expect(messages.modes == [true])
        for (top, shift, side) in [(36, -46, "below"), (526, 46, "above")] {
            _ = try await web.callAsyncJavaScript("window.positionComposer(top, shift)",
                arguments: ["top": top, "shift": shift], in: nil, contentWorld: .defaultClient)
            let card = try await web.evaluateJavaScript("""
                (() => {
                    const box = document.querySelector('[data-slot=composer-host]').getBoundingClientRect();
                    return [box.left, box.top, box.width].map(Math.round);
                })()
                """)
            #expect(card as? [Int] == [50 + shift, top, 560])
            let before = try await web.evaluateJavaScript(bounds) as? String
            _ = try await web.evaluateJavaScript("""
                document.querySelector('button').setAttribute('aria-expanded','true');
                document.body.insertAdjacentHTML('beforeend',
                    '<div data-slot="combobox-positioner" style="position:absolute;width:288px;height:370px"><div id="projects"></div></div>')
                """)
            let placement = try await web.evaluateJavaScript("""
                (() => {
                    const portal = document.getElementById('projects').parentElement;
                    const box = portal.getBoundingClientRect();
                    return box.left >= 0 && box.right <= innerWidth &&
                        box.top >= 0 && box.bottom <= innerHeight && portal.dataset.quickSide;
                })()
                """)
            #expect(placement as? String == side)
            let during = try await web.evaluateJavaScript(bounds) as? String
            #expect(during == before)
            _ = try await web.evaluateJavaScript("""
                document.querySelector('button').removeAttribute('aria-expanded');
                document.getElementById('projects').parentElement.remove()
                """)
        }
        _ = try await web.evaluateJavaScript("""
            document.querySelector('button').remove();
            document.querySelector('[data-workspace-area]').setAttribute('data-timeline-root', '')
            """)
        try await messages.waitFor { messages.modes == [true, false] }
        let aboveCheckout = try await web.callAsyncJavaScript("""
            window.quickUpdate('downloading', 'Update label');
            const button = document.querySelector('[data-quick-update]').getBoundingClientRect();
            const host = document.querySelector('[data-slot=composer-host]').getBoundingClientRect();
            const strip = document.querySelector('[data-slot=composer-context-strip]').getBoundingClientRect();
            return button.top >= host.top && button.bottom <= strip.top;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        #expect(aboveCheckout as? Bool == true)
        let background = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('[data-workspace-area]')).backgroundColor")
        #expect(background as? String == "rgb(0, 0, 0)")
    }

    @MainActor
    @Test func conversationFitsTheListAndGrowsFromTheDraft() async throws {
        _ = NSApplication.shared
        let messages = Messages()
        let web = messages.makeWebView()
        let panel = QuickChatPanel()
        panel.setContentSize(web.frame.size)
        panel.contentView = web
        defer { panel.close() }
        messages.panel = panel
        web.loadHTMLString("""
            <style>
              body { margin: 0 }
              main, [data-chat-column], .messages-timeline-scroll { height: 100vh }
              .messages-timeline-scroll { overflow: auto }
              [data-chat-column] { position: relative }
              [data-chat-composer-overlay] { position: absolute; bottom: 0; width: 100%; padding-top: 20px }
              [data-quick-draft] [data-chat-composer-overlay] { top: 420px; bottom: auto }
              [data-chat-composer-stack] { height: 120px }
            </style>
            <main data-slot="sidebar-inset"><div data-chat-column>
              <div data-workspace-area="conversation"></div>
              <div data-chat-composer-overlay><div class="chat-composer-lane"><div data-chat-composer-stack>
                <div data-slot="composer-host" style="height:120px">
                  <div data-testid="composer-editor" contenteditable="true"></div>
                </div>
              </div></div></div>
            </div></main>
            """, baseURL: URL(string: "http://localhost/draft/test"))
        try await messages.waitFor { messages.modes == [true] && panel.mouseRegions?.count == 1 }
        let composer = "JSON.stringify(document.querySelector('[data-slot=composer-host]').getBoundingClientRect())"
        let initial = try await web.evaluateJavaScript(composer) as? String
        _ = try await web.evaluateJavaScript("""
            document.querySelector('[data-workspace-area]').innerHTML = `
              <div class="messages-timeline-scroll">
                <div class="legend-list-content-container" style="min-height:100%">
                  <div style="height:24px"></div>
                  <div data-timeline-root style="height:90px"></div>
                  <div><div><div id="status"></div><div class="relative min-h-4 overflow-clip">
                    <div id="inset" aria-hidden="true" style="height:140px"></div>
                    <div aria-hidden="true" style="height:16px"></div>
                  </div></div></div>
                </div>
              </div>`;
            """)
        func captures(_ y: CGFloat) -> Bool {
            panel.acceptsMouse(at: NSPoint(x: 330, y: panel.frame.height - y))
        }
        func checkBounds(top: Int, bottom: Int) async throws {
            let bounds = try await web.evaluateJavaScript("""
                [document.querySelector('.messages-timeline-scroll').getBoundingClientRect().top,
                 document.querySelector('[data-chat-composer-stack]').getBoundingClientRect().bottom,
                 document.querySelector('.messages-timeline-scroll').clientHeight]
                """)
            #expect(bounds as? [Int] == [top, bottom, 540])
            let current = try await web.evaluateJavaScript(composer) as? String
            #expect(current == initial)
            #expect(!panel.acceptsMouse(at: NSPoint(x: 30, y: 200)))
        }
        try await messages.waitFor { messages.settledHeight == 270 }
        #expect(messages.modes == [true, false])
        #expect(captures(270) && !captures(266))
        try await checkBounds(top: 270, bottom: 540)
        #expect(!captures(600))
        _ = try await web.evaluateJavaScript("""
            document.body.insertAdjacentHTML('beforeend',
                '<div role="menu" style="position:absolute;top:80px;width:500px;height:120px"></div>')
            """)
        try await messages.waitFor { captures(140) }
        // After the server acknowledges a send, T3 anchors the user row at
        // the top. Its padding shrinks while the work rows grow.
        _ = try await web.evaluateJavaScript("""
            document.querySelector('[role=menu]').remove();
            document.querySelector('#inset').style.height = '0px';
            document.querySelector('#status').style.height = '48px';
            document.querySelector('.legend-list-content-container').style.paddingBottom = '482px';
            """)
        try await messages.waitFor { messages.settledHeight == 318 }
        try await checkBounds(top: 222, bottom: 540)
        #expect(messages.maximumChatHeight == 318)
        _ = try await web.evaluateJavaScript("""
            document.querySelector('#status').style.height = '0px';
            document.querySelector('.legend-list-content-container').style.paddingBottom = '458px';
            document.querySelector('[data-timeline-root]').insertAdjacentHTML('afterend',
                '<div id="reply" style="height:72px"></div>')
            """)
        try await messages.waitFor { messages.settledHeight == 342 }
        #expect(!captures(140) && captures(198) && !captures(194))
        try await checkBounds(top: 198, bottom: 540)
        #expect(messages.maximumChatHeight == 342)
        // Growing an existing reply only changes its dimensions, with no DOM insertion.
        _ = try await web.evaluateJavaScript("""
            document.querySelector('#reply').style.height = '320px';
            document.querySelector('.legend-list-content-container').style.paddingBottom = '210px'
            """)
        try await messages.waitFor { messages.settledHeight == 540 }
        #expect(captures(10) && captures(540) && !captures(544))
        try await checkBounds(top: 0, bottom: 540)
        _ = try await web.evaluateJavaScript("""
            const list = document.querySelector('.legend-list-content-container');
            list.style.paddingBottom = '0px';
            list.insertAdjacentHTML('beforeend', '<div aria-hidden="true" style="height:140px"></div>');
            document.querySelector('#reply').style.height = '900px'
            """)
        #expect(!captures(650))
        try await checkBounds(top: 0, bottom: 540)
        let scroll = try await web.evaluateJavaScript("""
            (() => {
              const view = document.querySelector('.messages-timeline-scroll');
              view.scrollTop = 100;
              return [view.scrollTop, view.scrollHeight];
            })()
            """)
        #expect(scroll as? [Int] == [100, 1170])
        // Even with the full 660pt canvas available, a long reply scrolls inside
        // the same height limit used by the native resize handles.
        _ = try await web.callAsyncJavaScript("window.positionComposer(420, 0, 560, 0, 0)",
                                              arguments: [:], in: nil, contentWorld: .defaultClient)
        try await messages.waitFor { messages.settledHeight == 560 }
        #expect(!captures(95) && captures(105))
        let capped = try await web.evaluateJavaScript("document.querySelector('.messages-timeline-scroll').clientHeight")
        #expect(capped as? Int == 560)
        // A manual height sizes T3's scroll viewport as well as the visible card.
        _ = try await web.callAsyncJavaScript("window.positionComposer(420, -60, 420, 260, 70)",
                                              arguments: [:], in: nil, contentWorld: .defaultClient)
        try await messages.waitFor { messages.settledHeight == 260 }
        let resized = try await web.evaluateJavaScript("""
            (() => {
              const scroll = document.querySelector('.messages-timeline-scroll').getBoundingClientRect();
              const card = document.querySelector('[data-slot=composer-host]').getBoundingClientRect();
              return [scroll.left, scroll.top, scroll.width, scroll.height, card.bottom, card.width].map(Math.round);
            })()
            """)
        #expect(resized as? [Int] == [60, 330, 420, 260, 590, 420])
        #expect(!captures(320) && captures(340) && !captures(600))
        let live = try await web.callAsyncJavaScript("""
            window.resizeTimeline(540, 380);
            const rect = document.querySelector('.messages-timeline-scroll').getBoundingClientRect();
            return [rect.left, rect.top, rect.width, rect.height].map(Math.round);
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        #expect(live as? [Int] == [0, 0, 540, 380])
        #expect(messages.settledHeight == 260)
        _ = try await web.callAsyncJavaScript("window.positionComposer(420, 0, 560, 0, 120)",
                                              arguments: [:], in: nil, contentWorld: .defaultClient)
        try await messages.waitFor { messages.settledHeight == 540 }
        try await checkBounds(top: 0, bottom: 540)
        _ = try await web.evaluateJavaScript("document.querySelector('[data-workspace-area]').replaceChildren()")
        try await messages.waitFor { messages.modes == [true, false, true] && !captures(10) }
        #expect(captures(470))
        #expect(!captures(650))
    }

    @MainActor
    @Test func timelineGrowthKeepsTheReadersScrollPosition() async throws {
        let messages = Messages()
        let web = messages.makeWebView()
        web.loadHTMLString("""
            <main data-chat-column>
              <div data-chat-composer-stack>
                <div data-testid="composer-editor" contenteditable="true"></div>
              </div>
            </main>
            """, baseURL: URL(string: "http://localhost/draft/test"))
        try await messages.waitFor { messages.modes == [true] }

        // T3 mounts the timeline before the draft URL changes. The panel
        // should switch layouts once and leave scrolling to the web client.
        _ = try await web.evaluateJavaScript("""
            document.querySelector('main').insertAdjacentHTML('afterbegin',
                '<div data-timeline-root style="overflow:auto;height:300px"><div style="height:900px"></div></div>')
            """)
        try await messages.waitFor { messages.modes == [true, false] }
        let positions = try await web.callAsyncJavaScript("""
            const timeline = document.querySelector('[data-timeline-root]');
            timeline.scrollTop = timeline.scrollHeight;
            const bottom = timeline.scrollTop;
            timeline.scrollTop = 120;
            for (let i = 0; i < 3; i++) {
                timeline.insertAdjacentHTML('beforeend', '<p>More content</p>');
                await Promise.resolve();
            }
            const reading = timeline.scrollTop;
            timeline.scrollTop = timeline.scrollHeight;
            return [bottom, reading, timeline.scrollTop];
            """, arguments: [:], in: nil, contentWorld: .page)
        let offsets = try #require(positions as? [Int])
        #expect(offsets[0] == 600)
        #expect(offsets[1] == 120)
        #expect(offsets[2] > offsets[0])
        #expect(messages.modes == [true, false])
    }

    @Test func panelFitsAtEveryCornerAndOnSmallDisplays() {
        let canvas = NSSize(width: 660, height: 660)
        for bounds in [NSRect(x: -1432, y: -614, width: 1424, height: 2510),
                       NSRect(x: 2568, y: -45, width: 1496, height: 934),
                       NSRect(x: 8, y: 8, width: 600, height: 540)] {
            for x in [bounds.minX, bounds.midX, bounds.maxX] {
                for y in [bounds.minY, bounds.midY, bounds.maxY] {
                    let point = NSPoint(x: x, y: y)
                    for draft in [true, false] {
                        let placement = WebChatPlacement(at: point, in: bounds, canvas: canvas, draft: draft)
                        #expect(bounds.contains(placement.frame))
                        #expect(placement.top >= 36)
                        #expect(placement.top + 145 <= placement.frame.height)
                    }
                }
            }
        }
    }

    @Test func multilineDragKeepsTheFooterOnScreen() throws {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 950)
        var drag = WebChatDrag(start: NSPoint(x: 500, y: 500),
                               frame: NSRect(x: 250, y: 210, width: 660, height: 660),
                               composerTop: 290, option: false, allowed: true, desktop: screen,
                               draftHeight: 318)
        let point = NSPoint(x: 500, y: 4)
        let tracked = drag.trackingOrigin(at: point)
        let origin = try #require(tracked)
        let release = try #require(drag.releasePosition(at: point, in: screen))
        let top = try #require(release.composerTop)
        #expect(top + drag.draftHeight == drag.frame.height)
        #expect(origin.y - 290 == release.origin.y - top)
    }

    @Test(arguments: [660, 600, 540])
    func draftCanReachEachCornerWithoutJumpingOnRelease(width: Int) throws {
        let screen = NSRect(x: -1200, y: -50, width: width == 660 ? 1200 : width + 8, height: 900)
        let frame = NSRect(x: screen.midX - CGFloat(width) / 2, y: 70, width: CGFloat(width), height: 660)
        let gutter: CGFloat = width == 660 ? 50 : width == 600 ? 20 : 16
        let start = NSPoint(x: frame.midX, y: frame.maxY - 320)
        for left in [true, false] {
            for upper in [true, false] {
                var drag = WebChatDrag(start: start, frame: frame, composerTop: 300, option: false,
                                       allowed: true, desktop: screen, backingScale: 2, draftHeight: 180)
                let point = NSPoint(x: left ? screen.minX : screen.maxX, y: upper ? screen.maxY : screen.minY)
                let tracking = drag.trackingOrigin(at: point)
                let tracked = try #require(tracking)
                let drop = try #require(drag.releasePosition(at: point, in: screen))
                let top = try #require(drop.composerTop)
                #expect(screen.contains(NSRect(origin: drop.origin, size: frame.size)))
                #expect(drop.origin.x + drop.shift == tracked.x)
                #expect(drop.origin.y - top == tracked.y - 300)
                let gap = left ? tracked.x - screen.minX : screen.maxX - tracked.x - frame.width
                #expect(gap + gutter == 8)
                let cardTop = drop.origin.y + frame.height - top
                if upper {
                    #expect(screen.maxY - (cardTop + 32) == 8)
                } else {
                    #expect(cardTop - (drag.draftHeight - 4) - screen.minY == 8)
                }

                // Grabbing an already shifted draft must not re-center it.
                let grab = NSPoint(x: tracked.x + frame.width / 2, y: cardTop - 20)
                var again = WebChatDrag(start: grab, frame: NSRect(origin: drop.origin, size: frame.size),
                                        composerTop: top, option: true, allowed: true, desktop: screen,
                                        backingScale: 2, draftHeight: 180, composerShift: drop.shift)
                let dx: CGFloat = left ? 6.5 : -6.5
                let next = NSPoint(x: grab.x + dx, y: grab.y)
                let moved = again.trackingOrigin(at: next)
                let released = try #require(again.releasePosition(at: next, in: screen))
                #expect(moved?.x == drop.origin.x + dx)
                #expect(released.origin.x + released.shift == tracked.x + dx)
            }
        }
    }

    @Test func dragKeepsTheVisibleComposerUnderThePointerAtScreenEdges() throws {
        let screen = NSRect(x: 0, y: 0, width: 1500, height: 1000)
        let frame = NSRect(x: 200, y: 200, width: 660, height: 660)
        let start = NSPoint(x: 450, y: 420)
        let drag = WebChatDrag(start: start, frame: frame, composerTop: 420, option: false, allowed: true, desktop: screen)
        #expect(drag.releasePosition(at: NSPoint(x: 451, y: 421), in: screen) == nil)
        for y in [150, 350, 800, 900] {
            let target = NSPoint(x: 550, y: y)
            let result = try #require(drag.releasePosition(at: target, in: screen))
            let top = try #require(result.composerTop)
            #expect(result.origin.x == 300)
            #expect(result.origin.y + frame.height - top == target.y + 20)
            #expect(screen.contains(NSRect(origin: result.origin, size: frame.size)))
        }
    }

    @Test func longDragsStayNativeAndReleaseAtTheSameVisualPosition() throws {
        let screen = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let frame = NSRect(x: 500, y: 320, width: 660, height: 660)
        let start = NSPoint(x: 720, y: 535)
        var drag = WebChatDrag(start: start, frame: frame, composerTop: 420,
                               option: false, allowed: true, desktop: screen)
        #expect(drag.trackingOrigin(at: start) == nil)
        for dy in [4, 200, 400, 500, 600, 718, 600, 100, 1, 0, -200, -360] {
            let point = NSPoint(x: start.x + CGFloat(dy) / 2, y: start.y + CGFloat(dy))
            let tracked = drag.trackingOrigin(at: point)
            let origin = try #require(tracked)
            #expect(origin.y == frame.minY + CGFloat(dy))
            let release = try #require(drag.releasePosition(at: point, in: screen))
            let top = try #require(release.composerTop)
            #expect(release.origin.y - top == origin.y - 420)
            #expect(release.origin.x == origin.x)
        }
    }

    @Test func draggingBetweenDisplaysDoesNotJumpAtTheSeam() throws {
        let desktop = NSRect(x: -1500, y: 0, width: 3000, height: 1000)
        var drag = WebChatDrag(start: NSPoint(x: -200, y: 420),
                               frame: NSRect(x: -530, y: 200, width: 660, height: 660),
                               composerTop: 420, option: true, allowed: true, desktop: desktop)
        for x in [-1, 0, 1] {
            let tracked = drag.trackingOrigin(at: NSPoint(x: x, y: 420))
            let origin = try #require(tracked)
            #expect(origin.x == CGFloat(x - 330))
        }
    }

    @Test(arguments: [168, 236, 560])
    func conversationReachesBothEdgesWithoutJumpingOnRelease(height: CGFloat) throws {
        let screen = NSRect(x: -1512, y: 50, width: 1512, height: 930)
        let bounds = WebChatPlacement.bounds(in: screen)
        var frame = NSRect(x: -1086, y: 170, width: 660, height: 660)
        var card = NSRect(x: 110, y: 80, width: 440, height: height)
        for dy: CGFloat in [1200, -1200, 100, 1200, -50] {
            let start = NSPoint(x: frame.midX, y: frame.minY + card.minY + 24)
            var drag = WebChatDrag(start: start, frame: frame, composerTop: nil, option: false,
                                   allowed: true, desktop: screen, chatWidth: card.width, conversationCard: card)
            let point = NSPoint(x: start.x, y: start.y + dy)
            let tracking = drag.trackingOrigin(at: point)
            let tracked = try #require(tracking)
            let release = try #require(drag.releasePosition(at: point, in: screen))
            let bottom = tracked.y + card.minY
            #expect(bottom == min(max(start.y - 24 + dy, bounds.minY), bounds.maxY - height))
            frame.origin = release.origin
            card.origin.y = release.bottomGap ?? card.minY
            #expect(bounds.contains(frame))
            #expect(frame.minY + card.minY == bottom)
        }
    }

    @Test func conversationDragStaysOnScreen() throws {
        let screen = NSRect(x: -1500, y: 0, width: 1500, height: 1000)
        let drag = WebChatDrag(start: NSPoint(x: -700, y: 420),
                               frame: NSRect(x: -850, y: 200, width: 660, height: 660),
                               composerTop: nil, option: true, allowed: true, desktop: screen)
        let result = try #require(drag.releasePosition(at: NSPoint(x: -1400, y: 950), in: screen))
        #expect(result.origin == NSPoint(x: -1496, y: 336))
        #expect(result.composerTop == nil)
    }

    @Test(arguments: [0, 48, 60, 120, 144])
    func displayLinkTargetsNativeRefreshRate(hz: Int) {
        let range = QuickChatPanel.frameRateRange(for: hz)
        let expected = Float(hz == 0 ? 60 : hz)
        #expect(range.minimum == expected)
        #expect(range.maximum == expected)
        #expect(range.preferred == expected)
    }

    @Test func retinaBackingScalePreservesHalfPointStepsAndReleaseContinuity() throws {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 949)
        let frame = NSRect(x: 200, y: 200, width: 660, height: 660)
        let start = NSPoint(x: 500, y: 400)
        var drag = WebChatDrag(start: start, frame: frame, composerTop: 420,
                               option: false, allowed: true, desktop: screen, backingScale: 2)
        // Cross threshold, then move by 0.5pt (1 physical pixel on 2x Retina) per frame.
        let firstTracked = drag.trackingOrigin(at: NSPoint(x: 500, y: 404))
        let first = try #require(firstTracked)
        #expect(first == NSPoint(x: 200, y: 204))
        var previous = first
        for step in 1...10 {
            let dy = 4 + CGFloat(step) * 0.5
            let point = NSPoint(x: start.x + CGFloat(step) * 0.5, y: start.y + dy)
            let tracked = drag.trackingOrigin(at: point)
            let origin = try #require(tracked)
            #expect(origin.x == previous.x + 0.5)
            #expect(origin.y == previous.y + 0.5)
            previous = origin
        }
        // Long upward drag onto top edge with half-point alignment still lands visually unchanged.
        let highPoint = NSPoint(x: 505.5, y: 900.5)
        let highTracked = drag.trackingOrigin(at: highPoint)
        let tracked = try #require(highTracked)
        let release = try #require(drag.releasePosition(at: highPoint, in: screen))
        let top = try #require(release.composerTop)
        #expect(release.origin.x == tracked.x)
        #expect(release.origin.y - top == tracked.y - 420)
    }

    @Test func highRateLongUpwardDragTracksEveryFramePastTopEdge() throws {
        let screen = NSRect(x: 0, y: 0, width: 2560, height: 1410)
        let frame = NSRect(x: 500, y: 320, width: 660, height: 660)
        let start = NSPoint(x: 720, y: 535)
        var drag = WebChatDrag(start: start, frame: frame, composerTop: 420,
                               option: false, allowed: true, desktop: screen, backingScale: 1)
        var previousY = frame.minY
        var finalPoint = start
        var finalOrigin = frame.origin
        // Simulate 144 frames of a long upward drag (5pt/frame -> 720pt total),
        // crossing well above screen.maxY with the transparent top margin.
        for step in 1...144 {
            let dy = CGFloat(step) * 5
            let point = NSPoint(x: start.x, y: start.y + dy)
            let tracked = drag.trackingOrigin(at: point)
            let origin = try #require(tracked)
            #expect(origin.y > previousY)
            previousY = origin.y
            finalPoint = point
            finalOrigin = origin
        }
        #expect(finalOrigin.y + frame.height > screen.maxY)
        let release = try #require(drag.releasePosition(at: finalPoint, in: screen))
        let top = try #require(release.composerTop)
        #expect(release.origin.y - top == finalOrigin.y - 420)
        #expect(screen.contains(NSRect(origin: release.origin, size: frame.size)))
    }

    @Test func switchingBackingScaleAcrossDisplaysStaysContinuous() throws {
        let desktop = NSRect(x: 0, y: -53, width: 4072, height: 1463)
        var drag = WebChatDrag(start: NSPoint(x: 2600, y: 400),
                               frame: NSRect(x: 2270, y: 180, width: 660, height: 660),
                               composerTop: 420, option: true, allowed: true,
                               desktop: desktop, backingScale: 2)
        let retinaTracked = drag.trackingOrigin(at: NSPoint(x: 2560.5, y: 400))
        let onRetina = try #require(retinaTracked)
        #expect(onRetina.x == 2230.5)
        drag.backingScale = 1
        let externalTracked = drag.trackingOrigin(at: NSPoint(x: 2559, y: 400))
        let on144Hz = try #require(externalTracked)
        #expect(on144Hz.x == 2229)
    }
}
