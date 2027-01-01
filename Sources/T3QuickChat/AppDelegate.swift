import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preview = Updater.Edition.current == .web
    private lazy var config = preview && !QuickChatConfig.exists ? .fallback : QuickChatConfig.load()
    private lazy var controller = WebChatDelegate(config: config, updates: updates, usage: usage)
    private var hotKey: GlobalHotKey?
    private var statusItem: NSStatusItem!
    private var hotKeyMenuItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var shortcutMenu: NSMenu!
    private let updates = UpdateController()
    private lazy var usage = UsageReporter(version: preview ? nil : Updater.currentVersion)
    private var toggleSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeMainMenu()

        setUpStatusItem()
        registerHotKey()
        updates.start()
        guard !preview else { return }

        // `kill -USR1 <pid>` toggles the bar, for scripting it from other tools.
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in self?.controller.toggle() }
        source.resume()
        toggleSignal = source

        // The `t3qc` command asks the running app to pick up a new config or toggle the bar.
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(reloadConfig), name: CLI.reloadNotification, object: nil)
        center.addObserver(self, selector: #selector(togglePanel), name: CLI.toggleNotification, object: nil)

        center.addObserver(self, selector: #selector(stopReporting), name: CLI.analyticsOff, object: nil)
        let firstLaunch = !UserDefaults.standard.bool(forKey: "launchedBefore")
        usage.prepare(firstLaunch: firstLaunch)
        if firstLaunch { UserDefaults.standard.set(true, forKey: "launchedBefore") }
        if firstLaunch || CommandLine.arguments.contains("--show") || ProcessInfo.processInfo.environment["T3QC_SHOW"] != nil {
            controller.show()
        }
    }

    @objc private func stopReporting() { usage.cancel() }

    func applicationWillTerminate(_ notification: Notification) {
        updates.stop()
        controller.stop()
    }

    // MARK: Hotkey

    private func registerHotKey() {
        hotKey = nil
        let shortcut = preview ? "option+shift+space" : config.hotkey
        hotKey = GlobalHotKey(shortcut: shortcut) { [weak self] in
            self?.controller.toggle()
        }
        let display = GlobalHotKey.display(shortcut)
        if hotKey == nil {
            hotKeyMenuItem.title = "Shortcut \(display) unavailable"
            NSLog("t3-quickchat: couldn't register shortcut \(shortcut); another app may own it.")
        } else {
            hotKeyMenuItem.title = "Toggle Quick Chat  \(display)"
        }
    }

    @objc private func chooseShortcut(_ sender: NSMenuItem) {
        guard let shortcut = sender.representedObject as? String else { return }
        config.hotkey = shortcut
        config.save()
        registerHotKey()
    }

    private func rebuildShortcutMenu() {
        shortcutMenu.removeAllItems()
        let current = GlobalHotKey.display(config.hotkey)
        var shortcuts = GlobalHotKey.presets
        if !shortcuts.contains(where: { GlobalHotKey.display($0) == current }) { shortcuts.insert(config.hotkey, at: 0) }
        for shortcut in shortcuts {
            let item = NSMenuItem(title: GlobalHotKey.display(shortcut), action: #selector(chooseShortcut(_:)), keyEquivalent: "")
            item.representedObject = shortcut
            item.target = self
            item.state = GlobalHotKey.display(shortcut) == current ? .on : .off
            shortcutMenu.addItem(item)
        }
        shortcutMenu.addItem(.separator())
        let note = NSMenuItem(title: "If a shortcut does nothing, another app owns it.", action: nil, keyEquivalent: "")
        note.isEnabled = false
        shortcutMenu.addItem(note)
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let name = preview ? "T3 Quick Chat Web" : "T3 Quick Chat"
        if let button = statusItem.button {
            button.toolTip = name
            let icon = preview ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.text.bubble.right"
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: name)
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        hotKeyMenuItem = NSMenuItem(title: "Open Quick Chat", action: #selector(togglePanel), keyEquivalent: "")
        menu.addItem(hotKeyMenuItem)
        menu.addItem(withTitle: "New Chat", action: #selector(WebChatDelegate.newChat), keyEquivalent: "n").target = controller
        menu.addItem(withTitle: "Open in T3 Code", action: #selector(WebChatDelegate.openThread), keyEquivalent: "o").target = controller
        menu.addItem(withTitle: "Reconnect", action: #selector(WebChatDelegate.connect), keyEquivalent: "").target = controller
        if !preview {
            menu.addItem(.separator())
            let shortcutItem = NSMenuItem(title: "Shortcut", action: nil, keyEquivalent: "")
            shortcutMenu = NSMenu()
            shortcutItem.submenu = shortcutMenu
            menu.addItem(shortcutItem)
            menu.addItem(NSMenuItem(title: "Edit Config…", action: #selector(editConfig), keyEquivalent: ","))
            menu.addItem(NSMenuItem(title: "Reload Config", action: #selector(reloadConfig), keyEquivalent: "r"))
            launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
            menu.addItem(launchAtLoginItem)
            menu.delegate = self
        }
        menu.addItem(.separator())
        menu.addItem(updates.menuItem)
        let version = NSMenuItem(title: "Version \(Updater.currentVersion ?? "dev")", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit " + name, action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.target == nil { item.target = self }
        statusItem.menu = menu
    }

    @objc private func togglePanel() { controller.toggle() }

    @objc private func editConfig() {
        config.save() // make sure the file exists with every key spelled out
        NSWorkspace.shared.open(QuickChatConfig.fileURL)
    }

    @objc private func reloadConfig() {
        config = QuickChatConfig.load()
        controller.config = config
        registerHotKey()
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = "\(error.localizedDescription)\n\nThis only works when running the bundled app (scripts/build-app.sh)."
            alert.runModal()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    /// Accessory apps show no menu bar, but text fields still need the Edit menu's key
    /// equivalents for copy, paste, undo and select all.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        launchAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        rebuildShortcutMenu()
    }
}
