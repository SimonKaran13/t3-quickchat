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
        var draft: Bool?
        var prerelease: Bool?

        func availableVersion(for edition: Edition, current: String) -> String? {
            guard draft != true, prerelease != true, tagName.first == "v" else { return nil }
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

    static func newestCompatible(_ releases: [Release], for edition: Edition, current: String) -> Release? {
        releases.filter { $0.availableVersion(for: edition, current: current) != nil }
            .max { isNewer(String($1.tagName.dropFirst()), than: String($0.tagName.dropFirst())) }
    }

    static func latestRelease(for edition: Edition, current: String) async throws -> Release? {
        // A regular-only release must not hide an earlier web package.
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var page = 1
        while true {
            let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=100&page=\(page)")!
            let releases = try decoder.decode([Release].self, from: await fetch(url))
            if let match = newestCompatible(releases, for: edition, current: current) { return match }
            if releases.count < 100 || releases.contains(where: { $0.tagName == "v" + current }) { return nil }
            page += 1
        }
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
            guard unpack.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
            try validate(app, version: version, edition: edition)
            return app
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    static func validate(_ app: URL, version: String, edition: Edition) throws {
        let contents = app.appendingPathComponent("Contents")
        let binary = contents.appendingPathComponent("MacOS/" + edition.executable)
        // Read the plist again, bypassing Bundle's cache after a deferred restart.
        let data = try Data(contentsOf: contents.appendingPathComponent("Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == edition.identifier,
              info["CFBundleShortVersionString"] as? String == version,
              info["CFBundleExecutable"] as? String == edition.executable,
              binary.resolvingSymlinksInPath() == app.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(edition.bundle + "/Contents/MacOS/" + edition.executable),
              FileManager.default.isExecutableFile(atPath: binary.path)
        else { throw CocoaError(.fileReadCorruptFile) }
        // These are ad-hoc signatures. This checks bundle integrity, not publisher identity.
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--deep", "--strict", app.path]
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func exchange(_ candidate: URL, with installed: URL) throws {
        guard renameatx_np(AT_FDCWD, candidate.path, AT_FDCWD, installed.path, UInt32(RENAME_SWAP)) == 0
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    // The old bundle stays in our replacement directory until Launch Services
    // accepts the replacement. Keep both copies available if recovery fails.
    static let relaunchScript = """
        while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.1; done
        if /usr/bin/open "$2"; then
            /bin/rm -rf "$4"
        elif /bin/mv "$2" "$4/Failed.app"; then
            if /bin/mv "$3" "$2"; then
                /usr/bin/open "$2" && /bin/rm -rf "$4"
            else
                /bin/mv "$4/Failed.app" "$2"
            fi
        fi
        """

    struct RecoveryError: LocalizedError {
        let backup: URL
        var errorDescription: String? { "Could not restore the previous app. Its backup is at \(backup.path)." }
    }

    static func install(_ candidate: URL, version: String) throws {
        try validate(candidate, version: version, edition: .current)
        let installed = Bundle.main.bundleURL
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to release its shortcut. Never quit another copy.
        relaunch.arguments = ["-c", relaunchScript, "relaunch", String(getpid()), installed.path,
                              candidate.path, candidate.deletingLastPathComponent().path]
        try exchange(candidate, with: installed)
        do {
            try relaunch.run()
        } catch {
            do { try exchange(candidate, with: installed) }
            catch { throw RecoveryError(backup: candidate) }
            throw error
        }
    }
}
