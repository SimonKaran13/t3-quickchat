import Foundation

/// Finds and installs newer releases from GitHub. An update re-runs the install script,
/// which replaces the app and relaunches it.
enum Updater {
    static let repository = "SimonKaran13/t3-quickchat"
    static let installCommand = "curl -fsSL https://raw.githubusercontent.com/\(repository)/main/install.sh | sh"

    /// The bundled app's version. Nil for a `swift run` build, which has no bundle to replace.
    static var currentVersion: String? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// The latest release's version, without the tag's leading "v".
    static func latestVersion() async -> String? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return nil }
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    /// Compares dotted versions number by number: 0.10.0 is newer than 0.9.2.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for index in 0 ..< max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0, right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    /// Runs the installer detached, so it survives quitting this copy of the app.
    /// Naming the version makes it fetch exactly the release the check found.
    static func install(version: String? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        var environment = ProcessInfo.processInfo.environment
        // Nobody is at a terminal: the installer must not stop to ask anything.
        environment["T3QC_UNATTENDED"] = "1"
        if let version, version.allSatisfy({ $0.isNumber || $0 == "." }) { environment["T3QC_VERSION"] = version }
        process.environment = environment
        process.arguments = ["-c", "nohup sh -c '\(installCommand)' >/tmp/t3-quickchat-update.log 2>&1 &"]
        try process.run()
    }
}
