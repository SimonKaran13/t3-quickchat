import AppKit
import Carbon
import Foundation
import ServiceManagement

/// The `t3qc` command. It is the app's own binary started with `cli` as its first argument,
/// so it shares the app's config, shortcut parser and updater.
///
/// To add a command: add a case to `commands` and a function that returns an exit code.
enum CLI {
    /// Notifications the command line sends to the running app.
    static let analyticsOff = Notification.Name("io.github.simonkaran13.t3quickchat.analyticsOff")
    static let reloadNotification = Notification.Name("io.github.simonkaran13.t3quickchat.reloadConfig")
    static let toggleNotification = Notification.Name("io.github.simonkaran13.t3quickchat.toggle")

    /// The oldest T3 Code the bar is expected to work with.
    static let minimumT3Version = "0.1.13"

    private struct Command {
        let name: String
        let usage: String
        let summary: String
        let run: ([String]) -> Int32
    }

    private static let commands: [Command] = [
        Command(name: "hotkey", usage: "hotkey [shortcut]", summary: "Show the shortcut that opens the bar, or set it (t3qc hotkey ctrl+space)", run: hotkey),
        Command(name: "toggle", usage: "toggle", summary: "Show or hide the bar", run: toggle),
        Command(name: "login", usage: "login [on|off]", summary: "Show whether the app opens at login, or turn that on or off", run: login),
        Command(name: "analytics", usage: "analytics [on|off]", summary: "Show whether anonymous usage counts are sent, or turn that on or off", run: analytics),
        Command(name: "doctor", usage: "doctor", summary: "Check that T3 Code is installed and recent enough", run: doctor),
        Command(name: "update", usage: "update [--check]", summary: "Install the latest release, or just check for one", run: update),
        Command(name: "uninstall", usage: "uninstall", summary: "Remove the app and this command", run: uninstall),
        Command(name: "version", usage: "version", summary: "Print the installed version", run: version),
    ]

    static func run(_ arguments: [String]) -> Int32 {
        guard let name = arguments.first, !["help", "--help", "-h"].contains(name) else {
            printHelp()
            return 0
        }
        if ["--version", "-v"].contains(name) { return version([]) }
        guard let command = commands.first(where: { $0.name == name }) else {
            printError("Unknown command: \(name)")
            printHelp()
            return 2
        }
        return command.run(Array(arguments.dropFirst()))
    }

    private static func printHelp() {
        print("t3qc: the command line for T3 Quick Chat\n")
        print("Usage: t3qc <command>\n")
        let rows = commands.flatMap { command -> [(String, String)] in
            let row = (command.usage, command.summary)
            return command.name == "hotkey" ? [row, ("hotkey --ask", "Choose the shortcut from a list")] : [row]
        }
        let width = (rows.map(\.0.count).max() ?? 0) + 2
        for (usage, summary) in rows {
            print("  \(usage.padding(toLength: width, withPad: " ", startingAt: 0))\(summary)")
        }
    }

    private static func printError(_ message: String) {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    }

    // MARK: hotkey

    private static func hotkey(_ arguments: [String]) -> Int32 {
        guard let argument = arguments.first else {
            let current = currentConfig().hotkey
            print("Shortcut: \(GlobalHotKey.display(current)) (\(current))")
            print("Change it with: t3qc hotkey <shortcut>   or pick from a list: t3qc hotkey --ask")
            return 0
        }
        if argument == "--ask" { return askForHotkey() }
        if argument == "--show" {
            // For scripts: just the shortcut as it's shown in the menu.
            print(GlobalHotKey.display(currentConfig().hotkey))
            return 0
        }
        let shortcut = normalized(arguments.joined(separator: "+"))
        if let problem = problem(with: shortcut) {
            printError(problem)
            return 1
        }
        setHotkey(shortcut)
        return 0
    }

    private static func normalized(_ shortcut: String) -> String {
        shortcut.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "+")
    }

    /// Why a shortcut can't be used, or nil when it can.
    private static func problem(with shortcut: String) -> String? {
        guard let (_, modifiers) = GlobalHotKey.parse(shortcut) else {
            return "\"\(shortcut)\" isn't a shortcut. Use modifiers (cmd, option, ctrl, shift) plus one key, such as ctrl+option+k."
        }
        let key = shortcut.split(separator: "+").last.map(String.init) ?? ""
        let isFunctionKey = key.hasPrefix("f") && Int(key.dropFirst()) != nil
        if modifiers == 0, !isFunctionKey {
            return "A shortcut needs at least one modifier (cmd, option, ctrl or shift), or \(key) would stop working everywhere else."
        }
        return nil
    }

    private static func setHotkey(_ shortcut: String) {
        var config = QuickChatConfig.load()
        config.hotkey = shortcut
        config.save()
        DistributedNotificationCenter.default().postNotificationName(reloadNotification, object: nil, userInfo: nil, deliverImmediately: true)
        print("Shortcut set to \(GlobalHotKey.display(shortcut)).")
        for warning in clashes(with: shortcut) { print("Note: \(warning)") }
    }

    private static func askForHotkey() -> Int32 {
        let configured = QuickChatConfig.exists ? currentConfig().hotkey : nil
        var choices = GlobalHotKey.presets
        if let configured, !choices.contains(where: { GlobalHotKey.display($0) == GlobalHotKey.display(configured) }) {
            choices.insert(configured, at: 0)
        }
        // Default to what's set already, else the first shortcut nothing is known to hold.
        let preferred = configured ?? choices.first(where: { clashes(with: $0).isEmpty }) ?? choices[0]
        let defaultIndex = choices.firstIndex(where: { GlobalHotKey.display($0) == GlobalHotKey.display(preferred) }) ?? 0

        print("\nWhich shortcut should open the bar?\n")
        for (index, choice) in choices.enumerated() {
            let symbol = GlobalHotKey.display(choice).padding(toLength: 8, withPad: " ", startingAt: 0)
            var line = "  \(index + 1)) \(symbol) \(GlobalHotKey.spelledOut(choice))"
            if let clash = clashes(with: choice).first { line += "   (\(clash))" }
            print(line)
        }
        print("\n  Or type your own, such as ctrl+option+k.\n")

        for _ in 0 ..< 5 {
            print("Shortcut [\(defaultIndex + 1)]: ", terminator: "")
            fflush(stdout)
            guard let line = readLine() else { break }
            let answer = line.trimmingCharacters(in: .whitespaces)
            if answer.isEmpty {
                setHotkey(choices[defaultIndex])
                return 0
            }
            if let number = Int(answer) {
                guard choices.indices.contains(number - 1) else {
                    print("Pick a number from 1 to \(choices.count).")
                    continue
                }
                setHotkey(choices[number - 1])
                return 0
            }
            let shortcut = normalized(answer)
            if let problem = problem(with: shortcut) {
                print(problem)
                continue
            }
            setHotkey(shortcut)
            return 0
        }
        // No answer (end of input): keep the default.
        setHotkey(choices[defaultIndex])
        return 0
    }

    /// Known owners of a shortcut. macOS can't say whether another app holds one, so this
    /// only covers the system's own shortcuts and the apps that take ⌥Space by default.
    static func clashes(with shortcut: String) -> [String] {
        guard let (keyCode, carbonModifiers) = GlobalHotKey.parse(shortcut) else { return [] }
        var flags = 0
        if carbonModifiers & UInt32(shiftKey) != 0 { flags |= 131_072 }
        if carbonModifiers & UInt32(controlKey) != 0 { flags |= 262_144 }
        if carbonModifiers & UInt32(optionKey) != 0 { flags |= 524_288 }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags |= 1_048_576 }
        let allModifiers = 131_072 | 262_144 | 524_288 | 1_048_576

        var found: [String] = []
        // macOS's own shortcuts: id → name, and what the shortcut is when the user never changed it.
        let system: [(id: String, name: String, standard: (key: Int, flags: Int)?)] = [
            ("64", "Spotlight", (49, 1_048_576)),
            ("65", "Finder's search window", (49, 1_048_576 | 524_288)),
            ("60", "switching input sources", nil),
            ("61", "switching input sources", nil),
        ]
        let saved = UserDefaults.standard.persistentDomain(forName: "com.apple.symbolichotkeys")?["AppleSymbolicHotKeys"] as? [String: Any] ?? [:]
        for entry in system {
            var enabled = entry.standard != nil
            var combo = entry.standard
            if let record = saved[entry.id] as? [String: Any] {
                enabled = (record["enabled"] as? Bool) ?? ((record["enabled"] as? Int) == 1)
                if let parameters = (record["value"] as? [String: Any])?["parameters"] as? [Int], parameters.count >= 3 {
                    combo = (parameters[1], parameters[2] & allModifiers)
                }
            }
            if enabled, let combo, combo.key == Int(keyCode), combo.flags == flags {
                found.append("macOS uses this for \(entry.name); turn that off in System Settings → Keyboard → Keyboard Shortcuts")
            }
        }
        if GlobalHotKey.display(shortcut) == "⌥Space" {
            let holders = ["com.raycast.macos": "Raycast", "com.openai.chat": "ChatGPT"]
            for (bundleId, name) in holders.sorted(by: { $0.value < $1.value })
            where !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty {
                found.append("\(name) is running and uses this by default")
            }
        }
        return found
    }

    // MARK: toggle

    private static func toggle(_ arguments: [String]) -> Int32 {
        guard let bundleId = Bundle.main.bundleIdentifier else {
            printError("This only works from the installed app.")
            return 1
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).contains { $0.processIdentifier != me }
        if running {
            DistributedNotificationCenter.default().postNotificationName(toggleNotification, object: nil, userInfo: nil, deliverImmediately: true)
            return 0
        }
        // Not running yet: request a visible panel even on subsequent launches.
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [Bundle.main.bundlePath, "--args", "--show"]
        do { try open.run() } catch {
            printError(error.localizedDescription)
            return 1
        }
        open.waitUntilExit()
        print("Started T3 Quick Chat.")
        return open.terminationStatus
    }

    // MARK: login

    private static func login(_ arguments: [String]) -> Int32 {
        let service = SMAppService.mainApp
        guard let argument = arguments.first else {
            print("Open at login: \(service.status == .enabled ? "on" : "off")")
            return 0
        }
        guard ["on", "off"].contains(argument) else {
            printError("Use `t3qc login on` or `t3qc login off`.")
            return 2
        }
        guard Bundle.main.bundleIdentifier != nil else {
            printError("This only works from the installed app.")
            return 1
        }
        do {
            if argument == "on" {
                if service.status != .enabled { try service.register() }
            } else if service.status == .enabled {
                try service.unregister()
            }
        } catch {
            printError("Couldn't change Open at Login: \(error.localizedDescription)")
            return 1
        }
        if service.status == .requiresApproval {
            print("Allow T3 Quick Chat in System Settings → General → Login Items to finish.")
        } else {
            print("T3 Quick Chat \(argument == "on" ? "opens" : "no longer opens") at login.")
        }
        return 0
    }

    // MARK: analytics

    private static func analytics(_ arguments: [String]) -> Int32 {
        // Without a bundle these would be some other process's defaults.
        guard Bundle.main.bundleIdentifier != nil else {
            printError("This only works from the installed app.")
            return 1
        }
        if let argument = arguments.first {
            guard arguments.count == 1, ["on", "off"].contains(argument) else {
                printError("Use `t3qc analytics on` or `t3qc analytics off`.")
                return 2
            }
            UsageReporter.setEnabled(argument == "on")
            if argument == "off" {
                DistributedNotificationCenter.default().postNotificationName(analyticsOff, object: nil, userInfo: nil, deliverImmediately: true)
            }
        }
        print("Anonymous usage counts: \(UsageReporter.isEnabled() ? "on" : "off")")
        return 0
    }

    // MARK: doctor

    /// Checks the parts of T3 Code the bar depends on. Returns 1 when it can't work.
    private static func doctor(_ arguments: [String]) -> Int32 {
        let path = (currentConfig().t3Path as NSString).expandingTildeInPath
        let shown = (path as NSString).abbreviatingWithTildeInPath

        guard FileManager.default.isExecutableFile(atPath: path) else {
            fail("T3 Code isn't installed (no \(shown)).")
            print("  Get it from https://t3.codes, open it once, then run this again.")
            return 1
        }
        guard let versionOutput = output(of: path, ["--version"]),
              let found = versionOutput.split(whereSeparator: \.isWhitespace).last.map(String.init)?
              .trimmingCharacters(in: CharacterSet(charactersIn: "v")), found.first?.isNumber == true else {
            fail("T3 Code's command (\(shown)) didn't answer.")
            print("  Open T3 Code once so it can repair the command, then run this again.")
            return 1
        }
        // Compare the numbers only: 0.1.14-nightly.20261127 counts as 0.1.14.
        let core = String(found.prefix { $0.isNumber || $0 == "." })
        guard !Updater.isNewer(minimumT3Version, than: core) else {
            fail("T3 Code \(found) is too old. T3 Quick Chat needs \(minimumT3Version) or later.")
            print("  Update T3 Code, then run this again.")
            return 1
        }
        pass("T3 Code \(found)")

        // The version alone doesn't prove much across nightly builds, so look for the commands.
        let pairing = output(of: path, ["auth", "pairing", "create", "--help"]) ?? ""
        let required = ["--json", "--label", "--ttl", "--scope", "orchestration:read",
                        "orchestration:operate", "settings:write", "filesystem:read"]
        guard required.allSatisfy(pairing.contains) else {
            fail("This T3 Code build lacks the scoped browser pairing command Quick Chat uses.")
            print("  Update T3 Code, then run this again.")
            return 1
        }
        pass("Has the commands the bar uses")

        if T3App.serverIsRunning {
            pass("T3 Code is running")
        } else {
            print("  - T3 Code isn't running. The bar starts it when you open it.")
        }
        return 0
    }

    private static func pass(_ text: String) { print("  ✓ \(text)") }
    private static func fail(_ text: String) { print("  ✗ \(text)") }

    /// Runs a command and returns what it printed, or nil if it couldn't run or took over 10s.
    private static func output(of path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationReason == .exit else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: update, uninstall, version

    private static func update(_ arguments: [String]) -> Int32 {
        if arguments == ["--check"] {
            guard let current = Updater.currentVersion else {
                printError("Update checks need the installed app.")
                return 1
            }
            Task.detached {
                do {
                    if let release = try await Updater.latestRelease(for: .current, current: current) {
                        print("T3 Quick Chat \(release.tagName) is available (installed \(current)).")
                    } else {
                        print("T3 Quick Chat \(current) is up to date.")
                    }
                    exit(0)
                } catch {
                    printError("Could not check for updates. \(error.localizedDescription)")
                    exit(1)
                }
            }
            dispatchMain()
        }
        guard arguments.isEmpty else {
            printError("Usage: t3qc update [--check]")
            return 2
        }
        return replaceWithShell(Updater.installCommand)
    }

    private static func uninstall(_ arguments: [String]) -> Int32 {
        replaceWithShell(Updater.installCommand + " -s -- --uninstall")
    }

    /// Becomes the shell that runs `script`. The installer quits every T3QuickChat process,
    /// which would include this one if it stayed around as the parent.
    private static func replaceWithShell(_ script: String) -> Int32 {
        let arguments = ["/bin/sh", "-c", script]
        var pointers: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        pointers.append(nil)
        execv("/bin/sh", pointers)
        printError("Couldn't start the installer: \(String(cString: strerror(errno)))")
        return 1
    }

    private static func version(_ arguments: [String]) -> Int32 {
        print("t3qc \(Updater.currentVersion ?? "dev")")
        return 0
    }

    /// The config as saved, without creating the file when there isn't one yet.
    private static func currentConfig() -> QuickChatConfig {
        QuickChatConfig.exists ? QuickChatConfig.load() : QuickChatConfig.fallback
    }
}
