import AppKit

/// Locates the desktop app and its running local server.
enum T3App {
    static func url(named name: String) -> URL? {
        ["/Applications", ("~/Applications" as NSString).expandingTildeInPath]
            .map { URL(fileURLWithPath: "\($0)/\(name).app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func launch(named name: String) {
        guard let url = url(named: name) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The runtime file can survive a crash. Only use it while the server is alive.
    static var serverOrigin: URL? {
        struct Runtime: Decodable {
            let pid: pid_t
            let origin: URL
        }

        let home = ProcessInfo.processInfo.environment["T3CODE_HOME"]
        let path = home.flatMap { $0.isEmpty ? nil : $0 } ?? "~/.t3"
        let file = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            .appendingPathComponent("userdata/server-runtime.json")
        guard let data = try? Data(contentsOf: file),
              let runtime = try? JSONDecoder().decode(Runtime.self, from: data),
              runtime.pid > 0, kill(runtime.pid, 0) == 0 || errno == EPERM else { return nil }
        return runtime.origin
    }

    static var serverIsRunning: Bool { serverOrigin != nil }

    /// Starts T3 Code behind other windows when its server isn't up, and waits for the server.
    /// False when the app isn't installed or the server didn't come up within `timeout` seconds.
    static func startServer(named name: String, timeout: TimeInterval = 45) async -> Bool {
        if serverIsRunning { return true }
        guard let url = url(named: name) else { return false }
        if !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path }) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.hides = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if serverIsRunning { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return serverIsRunning
    }
}
