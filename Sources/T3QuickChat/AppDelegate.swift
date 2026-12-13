import AppKit
import Combine
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config = QuickChatConfig.load()
    private var store: ChatStore!
    private var controller: QuickChatController!
    private var hotKey: GlobalHotKey?
    private var statusItem: NSStatusItem!
    private var hotKeyMenuItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var shortcutMenu: NSMenu!
    private var updateItem: NSMenuItem!
    private var autoUpdateItem: NSMenuItem!
    /// A release newer than this build, once one has been seen.
    private var availableUpdate: String?
    private var updateTimer: Timer?
    private var lastUpdateCheck = Date.distantPast
    /// When the bar was last opened or closed, so an update doesn't restart it mid-use.
    private var lastBarChange = Date()
    private var barObserver: AnyCancellable?
    private var toggleSignal: DispatchSourceSignal?
    private var debugFollowUp: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeMainMenu()

        store = ChatStore(config: config)
        controller = QuickChatController(store: store)

        setUpStatusItem()
        registerHotKey()
        startUpdateSchedule()

        // `kill -USR1 <pid>` toggles the bar, for scripting it from other tools.
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in self?.controller.toggle() }
        source.resume()
        toggleSignal = source

        // The `t3qc` command asks the running app to pick up a new config or toggle the bar.
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(reloadConfig), name: CLI.reloadNotification, object: nil)
        center.addObserver(self, selector: #selector(toggleFromCommandLine), name: CLI.toggleNotification, object: nil)

        // Debug aid: T3QC_ATTACH="path,path" starts with those files attached.
        if let paths = ProcessInfo.processInfo.environment["T3QC_ATTACH"], !paths.isEmpty {
            store.attach(urls: paths.split(separator: ",").map { URL(fileURLWithPath: String($0)) })
        }

        // Debug aid: T3QC_AUTOSUBMIT="prompt" opens the bar and sends a prompt on launch.
        if let prompt = ProcessInfo.processInfo.environment["T3QC_AUTOSUBMIT"], !prompt.isEmpty {
            // T3QC_HIDDEN sends without opening the bar, so a test doesn't take keyboard focus.
            if ProcessInfo.processInfo.environment["T3QC_HIDDEN"] == nil { controller.show() }
            store.draft = prompt
            store.submit()
            // Debug aid: T3QC_FOLLOWUP="provider:model|text" switches model and sends once the reply is in.
            if let parts = ProcessInfo.processInfo.environment["T3QC_FOLLOWUP"]?.split(separator: "|", maxSplits: 1), parts.count == 2 {
                debugFollowUp = store.$phase.dropFirst().filter { $0 == .idle }.first().sink { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, let model = self.store.catalog.model(key: String(parts[0])) else { return }
                        self.store.select(model: model)
                        self.store.draft = String(parts[1])
                        self.store.submit()
                    }
                }
            }
        } else if ProcessInfo.processInfo.environment["T3QC_SHOW"] != nil {
            // Debug aid: T3QC_SHOW=1 opens the bar; T3QC_SHOW=picker also opens the model picker.
            if let name = ProcessInfo.processInfo.environment["T3QC_PROJECT"],
               let project = config.projects.first(where: { $0.name == name }) {
                store.select(project: project)
            }
            controller.show()
            if ProcessInfo.processInfo.environment["T3QC_SHOW"] == "picker" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    withAnimation(Motion.pop) { self.store.modelPickerOpen = true }
                }
            }
        } else if !UserDefaults.standard.bool(forKey: "launchedBefore") {
            // Open once on first launch so it's obvious the app is running.
            UserDefaults.standard.set(true, forKey: "launchedBefore")
            controller.show()
        }
    }

    /// Ends the session the app signed in to T3 Code with.
    func applicationWillTerminate(_ notification: Notification) {
        let server = store.server
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await server.signOut()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: Hotkey

    private func registerHotKey() {
        hotKey = nil
        hotKey = GlobalHotKey(shortcut: config.hotkey) { [weak self] in
            self?.controller.toggle()
        }
        let display = GlobalHotKey.display(config.hotkey)
        if hotKey == nil {
            hotKeyMenuItem.title = "Shortcut \(display) unavailable"
            NSLog("t3-quickchat: couldn't register shortcut \(config.hotkey); another app may own it.")
        } else {
            hotKeyMenuItem.title = "Open Quick Chat  \(display)"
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

    // MARK: Updates

    private static let autoUpdateOffKey = "autoUpdateOff"
    private static let attemptedUpdateKey = "attemptedUpdate"
    private static let attemptedUpdateAtKey = "attemptedUpdateAt"

    private var updatesAutomatically: Bool { !UserDefaults.standard.bool(forKey: Self.autoUpdateOffKey) }

    /// Looks for a release at launch and every six hours, and installs one once the bar is idle.
    private func startUpdateSchedule() {
        guard Updater.currentVersion != nil else { return }
        barObserver = store.$presented.sink { [weak self] _ in self?.lastBarChange = Date() }
        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.updateTick() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
        updateTick()
    }

    private func updateTick() {
        if availableUpdate != nil {
            installWhenIdle()
        } else if Date().timeIntervalSince(lastUpdateCheck) > 6 * 3600, let current = Updater.currentVersion {
            lastUpdateCheck = Date()
            Task {
                guard let latest = await Updater.latestVersion(), Updater.isNewer(latest, than: current) else { return }
                availableUpdate = latest
                updateItem.title = "Update to \(latest)…"
                installWhenIdle()
            }
        }
    }

    /// Installs a waiting update on its own, but only while nobody is using the bar: it restarts
    /// the app, which would drop a draft or the conversation on screen.
    private func installWhenIdle() {
        guard updatesAutomatically, let latest = availableUpdate else { return }
        // One automatic try per release per day, so a release that doesn't take can't loop.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: Self.attemptedUpdateKey) == latest,
           Date().timeIntervalSince1970 - defaults.double(forKey: Self.attemptedUpdateAtKey) < 24 * 3600 { return }
        let settled = !store.hasConversation || Date().timeIntervalSince(lastBarChange) > 15 * 60
        guard !store.presented, !store.isBusy, store.draft.isEmpty, store.attachments.isEmpty, settled else { return }
        do {
            try Updater.install(version: latest)
            defaults.set(latest, forKey: Self.attemptedUpdateKey)
            defaults.set(Date().timeIntervalSince1970, forKey: Self.attemptedUpdateAtKey)
        } catch {
            NSLog("t3-quickchat: couldn't start the update: \(error.localizedDescription)")
        }
    }

    @objc private func toggleAutoUpdate() {
        UserDefaults.standard.set(updatesAutomatically, forKey: Self.autoUpdateOffKey)
        installWhenIdle()
    }

    @objc private func checkForUpdates() {
        guard let current = Updater.currentVersion else {
            alert("Updates need the installed app", "This copy was started with swift run. Install it with:\n\n\(Updater.installCommand)")
            return
        }
        Task {
            guard let latest = await Updater.latestVersion() else {
                alert("Couldn't check for updates", "GitHub didn't answer. Try again later.")
                return
            }
            guard Updater.isNewer(latest, than: current) else {
                alert("T3 Quick Chat is up to date", "Version \(current) is the latest release.")
                return
            }
            availableUpdate = latest
            updateItem.title = "Update to \(latest)…"
            let prompt = NSAlert()
            prompt.messageText = "Version \(latest) is available"
            prompt.informativeText = "You have \(current). Updating downloads the new release and restarts the bar."
            prompt.addButton(withTitle: "Update")
            prompt.addButton(withTitle: "Later")
            NSApp.activate(ignoringOtherApps: true)
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
            do { try Updater.install(version: latest) } catch { alert("Couldn't start the update", error.localizedDescription) }
        }
    }

    private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "bubble.left.and.text.bubble.right", accessibilityDescription: "T3 Quick Chat")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        hotKeyMenuItem = NSMenuItem(title: "Open Quick Chat", action: #selector(openPanel), keyEquivalent: "")
        menu.addItem(hotKeyMenuItem)
        menu.addItem(NSMenuItem(title: "Open T3 Code", action: #selector(openT3), keyEquivalent: ""))
        menu.addItem(.separator())
        let shortcutItem = NSMenuItem(title: "Shortcut", action: nil, keyEquivalent: "")
        shortcutMenu = NSMenu()
        shortcutItem.submenu = shortcutMenu
        menu.addItem(shortcutItem)
        menu.addItem(NSMenuItem(title: "Edit Config…", action: #selector(editConfig), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Reload Config", action: #selector(reloadConfig), keyEquivalent: "r"))
        launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        menu.addItem(launchAtLoginItem)
        menu.addItem(.separator())
        updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        menu.addItem(updateItem)
        autoUpdateItem = NSMenuItem(title: "Update Automatically", action: #selector(toggleAutoUpdate), keyEquivalent: "")
        menu.addItem(autoUpdateItem)
        let version = NSMenuItem(title: "Version \(Updater.currentVersion ?? "dev")", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit T3 Quick Chat", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where item.action != nil { item.target = self }
        menu.delegate = self
        statusItem.menu = menu
    }

    @objc private func openPanel() { controller.show() }

    @objc private func toggleFromCommandLine() { controller.toggle() }

    @objc private func openT3() {
        T3App.launch(named: config.t3AppName)
    }

    @objc private func editConfig() {
        config.save() // make sure the file exists with every key spelled out
        NSWorkspace.shared.open(QuickChatConfig.fileURL)
    }

    @objc private func reloadConfig() {
        config = QuickChatConfig.load()
        store.apply(config: config)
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

    /// ⌘V: files or a bare image on the clipboard become attachments; anything else pastes as text.
    @objc func pasteIntoBar(_ sender: Any?) {
        // Debug aid: T3QC_PASTEBOARD names a pasteboard to read instead of the clipboard.
        let pasteboard = ProcessInfo.processInfo.environment["T3QC_PASTEBOARD"]
            .map { NSPasteboard(name: NSPasteboard.Name($0)) } ?? .general
        if controller.isKey, store.attach(from: pasteboard) { return }
        NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender)
    }

    /// Accessory apps show no menu bar, but text fields still need the Edit menu's key
    /// equivalents for copy, paste, undo and select all.
    static func makeMainMenu(paste: Selector = #selector(AppDelegate.pasteIntoBar(_:))) -> NSMenu {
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
        edit.addItem(NSMenuItem(title: "Paste", action: paste, keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        launchAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        autoUpdateItem.state = updatesAutomatically ? .on : .off
        rebuildShortcutMenu()
    }
}
