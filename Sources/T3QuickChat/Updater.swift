import Foundation
import CryptoKit

/// The two bundles share a release feed, but each requires its own archive.
enum Updater {
    static let repository = "SimonKaran13/t3-quickchat"
    static let installCommand = "curl -fsSL https://raw.githubusercontent.com/\(repository)/main/install.sh | sh"

    /// The bundled app's version. Nil for a `swift run` build, which has no bundle to replace.
    static var currentVersion: String? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    enum Edition {
        case regular, web

        static var current: Self {
            Bundle.main.bundleIdentifier == Edition.web.identifier ? .web : .regular
        }

        var identifier: String { "io.github.simonkaran13.t3quickchat" + (self == .web ? ".web" : "") }
        var executable: String { self == .web ? "T3QuickChatWeb" : "T3QuickChat" }
        var archive: String { executable + ".zip" }
        var bundle: String { self == .web ? "T3 Quick Chat Web.app" : "T3 Quick Chat.app" }
    }

    struct Release: Decodable {
        struct Asset: Decodable { let name: String }
        let tagName: String
        let assets: [Asset]

        func availableVersion(for edition: Edition, current: String) -> String? {
            guard tagName.first == "v" else { return nil }
            let version = String(tagName.dropFirst())
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            let names = Set(assets.map(\.name))
            guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0) != nil }),
                  names.contains(edition.archive), names.contains(edition.archive + ".sha256"),
                  Updater.isNewer(version, than: current) else { return nil }
            return version
        }
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    static func latestRelease() async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Release.self, from: await fetch(url))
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

    /// Downloading never replaces the running app. Keep the candidate on the
    /// same volume so Restart can atomically exchange the two bundles.
    static func download(_ version: String) async throws -> URL {
        let edition = Edition.current
        let base = URL(string: "https://github.com/\(repository)/releases/download/v\(version)/")!
        let checksum = try await fetch(base.appendingPathComponent(edition.archive + ".sha256"))
        let archive = try await fetch(base.appendingPathComponent(edition.archive))
        return try stage(archive, checksum: checksum, version: version, edition: edition,
                         replacing: Bundle.main.bundleURL)
    }

    static func stage(_ archive: Data, checksum: Data, version: String, edition: Edition,
                      replacing destination: URL) throws -> URL {
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let expected = String(decoding: checksum, as: UTF8.self).split(whereSeparator: \.isWhitespace).first
        guard let expected, expected == digest else { throw CocoaError(.fileReadCorruptFile) }

        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: destination, create: true)
        do {
            let zip = folder.appendingPathComponent(edition.archive)
            try archive.write(to: zip)
            let unpack = Process()
            unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unpack.arguments = ["-x", "-k", zip.path, folder.path]
            try unpack.run()
            unpack.waitUntilExit()
            let app = folder.appendingPathComponent(edition.bundle)
            guard unpack.terminationStatus == 0, let bundle = Bundle(url: app),
                  bundle.bundleIdentifier == edition.identifier,
                  bundle.infoDictionary?["CFBundleShortVersionString"] as? String == version,
                  bundle.executableURL?.lastPathComponent == edition.executable,
                  bundle.executableURL.map({ files.isExecutableFile(atPath: $0.path) }) == true
            else { throw CocoaError(.fileReadCorruptFile) }
            return app
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    static func exchange(_ candidate: URL, with installed: URL) throws {
        guard renameatx_np(AT_FDCWD, candidate.path, AT_FDCWD, installed.path, UInt32(RENAME_SWAP)) == 0
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func install(_ candidate: URL) throws {
        let installed = Bundle.main.bundleURL
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to release its shortcut. Never quit another copy.
        relaunch.arguments = ["-c", """
            while kill -0 "$1" 2>/dev/null; do sleep 0.1; done
            exec /usr/bin/open "$2"
            """, "relaunch", String(getpid()), installed.path]
        try exchange(candidate, with: installed)
        do {
            try relaunch.run()
        } catch {
            try exchange(candidate, with: installed)
            throw error
        }
    }
}
