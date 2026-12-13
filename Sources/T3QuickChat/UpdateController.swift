import AppKit
import Combine

/// Only metadata is fetched on a timer. Both download and restart require
/// separate user actions, whether initiated from the panel or the menu bar.
@MainActor
final class UpdateController: NSObject, ObservableObject, NSMenuItemValidation {
    enum Action: String {
        case download, downloading, restart
    }

    @Published private(set) var action: Action?
    private(set) var version: String?
    private var candidate: URL?
    private var timer: Timer?
    private var checking = false
    var onChange: (() -> Void)?

    lazy var menuItem: NSMenuItem = {
        let item = NSMenuItem(title: "Check for Updates…", action: #selector(menuClicked), keyEquivalent: "")
        item.target = self
        return item
    }()

    var actionLabel: String {
        guard let version, let action else { return "Check for Updates…" }
        switch action {
        case .download: return "Download update \(version)"
        case .downloading: return "Downloading \(version)…"
        case .restart: return "Restart to update to \(version)"
        }
    }

    func start() {
        guard Updater.currentVersion != nil else { return }
        check(manual: false)
        let timer = Timer(fire: Date().addingTimeInterval(6 * 3600), interval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check(manual: false) }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        discardCandidate()
    }

    private func discardCandidate() {
        if let candidate { try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent()) }
        candidate = nil
    }

    private func display(_ action: Action?) {
        self.action = action
        menuItem.title = actionLabel
        onChange?()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { action != .downloading }

    @objc private func menuClicked() {
        if action == nil { check(manual: true) } else { performAction() }
    }

    private func check(manual: Bool) {
        guard !checking, action != .downloading, action != .restart else { return }
        guard let current = Updater.currentVersion else {
            if manual { alert("Updates need the installed app", "This is a development build.") }
            return
        }
        checking = true
        Task {
            defer { checking = false }
            do {
                let release = try await Updater.latestRelease(for: .current, current: current)
                guard action != .downloading, action != .restart else { return }
                apply(release, current: current, edition: .current)
                if manual {
                    if let version {
                        alert("Version \(version) is available", "Click the download icon in Quick Chat or choose Download update in the menu bar.")
                    } else {
                        alert("No updates available", "You’re running version \(current).")
                    }
                }
            } catch {
                if manual { alert("Couldn’t check for updates", error.localizedDescription) }
            }
        }
    }

    func apply(_ release: Updater.Release?, current: String, edition: Updater.Edition) {
        version = release?.availableVersion(for: edition, current: current)
        display(version == nil ? nil : .download)
    }

    func performAction() {
        guard let version else { return }
        switch action {
        case .download:
            display(.downloading)
            Task {
                do {
                    candidate = try await Updater.download(version)
                    display(.restart)
                } catch {
                    display(.download)
                    alert("Update download failed", error.localizedDescription)
                }
            }
        case .restart:
            guard let candidate else { return }
            let prompt = NSAlert()
            prompt.messageText = "Restart Quick Chat to install \(version)?"
            prompt.informativeText = "Unsent drafts and attachments will be lost. Sent chats stay in T3 Code."
            prompt.addButton(withTitle: "Restart and Update")
            prompt.addButton(withTitle: "Later")
            guard present(prompt) == .alertFirstButtonReturn else { return }
            do {
                try Updater.install(candidate, version: version)
                self.candidate = nil // The relaunch helper owns the backup now.
                NSApp.terminate(nil)
            } catch {
                if error is Updater.RecoveryError { self.candidate = nil }
                discardCandidate()
                display(.download)
                alert("Couldn’t install the update", error.localizedDescription)
            }
        case .downloading, nil:
            break
        }
    }

    private func alert(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        _ = present(alert)
    }

    private func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        let previous = NSWorkspace.shared.frontmostApplication
        let panel = NSApp.keyWindow as? QuickChatPanel
        let onResign = panel?.onResignKey
        panel?.onResignKey = nil
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if previous?.processIdentifier != getpid() { previous?.activate() }
        if let panel, panel.isVisible { panel.makeKeyAndOrderFront(nil) }
        panel?.onResignKey = onResign
        return response
    }
}
