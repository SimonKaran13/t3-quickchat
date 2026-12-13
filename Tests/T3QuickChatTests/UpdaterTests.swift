import CryptoKit
import Foundation
import Testing
@testable import T3QuickChat

struct UpdaterTests {
    private func release(_ tag: String, _ edition: Updater.Edition, checksum: Bool = true) -> Updater.Release {
        let zip = edition.archive
        return Updater.Release(tagName: tag, assets: (checksum ? [zip, zip + ".sha256"] : [zip])
            .map { Updater.Release.Asset(name: $0) })
    }

    @MainActor
    @Test func checksOnlyOfferANewerCompatibleRelease() {
        let updates = UpdateController()
        let current = "0.2.7"
        let regular = release("v0.2.10", .regular)
        updates.apply(regular, current: current, edition: .web)
        #expect(updates.action == nil)
        for tag in ["v0.2.6", "v0.2.7", "v0.2.8-beta", "v0.2.8/other"] {
            updates.apply(release(tag, .regular), current: current, edition: .regular)
            #expect(updates.action == nil)
        }
        updates.apply(release("v0.2.10", .regular, checksum: false), current: current, edition: .regular)
        #expect(updates.action == nil)
        for edition in [Updater.Edition.regular, .web] {
            updates.apply(release("v0.2.10", edition), current: current, edition: edition)
            #expect(updates.action == .download)
            #expect(updates.menuItem.title == "Download update 0.2.10")
        }
        updates.apply(regular, current: "0.2.10", edition: .regular)
        #expect(updates.action == nil)
        #expect(updates.menuItem.title == "Check for Updates…")
    }

    @MainActor
    @Test func transitionKeepsTheInstallerIdentityAndRequiresAClickForTheNextUpdate() {
        let edition = Updater.Edition.regular
        #expect(edition.identifier == "io.github.simonkaran13.t3quickchat")
        #expect(edition.bundle == "T3 Quick Chat.app")
        #expect(edition.executable == "T3QuickChat")
        #expect(edition.archive == "T3QuickChat.zip")
        let transition = release("v0.3.0", edition)
        #expect(transition.availableVersion(for: edition, current: "0.2.7") == "0.3.0")
        let controller = UpdateController()
        controller.apply(transition, current: "0.3.0", edition: edition)
        #expect(controller.action == nil)
        controller.apply(release("v0.3.1", edition), current: "0.3.0", edition: edition)
        #expect(controller.action == .download)
        #expect(controller.actionLabel == "Download update 0.3.1")
        #expect(CLI.run(["update", "--unknown"]) == 2)
    }

    @Test func regularOnlyReleaseDoesNotHideTheLatestWebUpdate() {
        var beta = release("v0.4.0", .web)
        beta.prerelease = true
        let releases = [beta, release("v0.3.2", .regular), release("v0.2.9", .web), release("v0.3.0", .web)]
        #expect(Updater.newestCompatible(releases, for: .web, current: "0.2.8")?.tagName == "v0.3.0")
        #expect(Updater.newestCompatible(releases, for: .regular, current: "0.2.8")?.tagName == "v0.3.2")
        #expect(Updater.newestCompatible(releases, for: .web, current: "0.3.0") == nil)
    }

    @Test func rejectedLaunchRestoresThePreviousApp() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("Quick Chat " + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("staged")
        let installed = root.appendingPathComponent("Quick Chat.app")
        let backup = folder.appendingPathComponent("Quick Chat.app")
        try files.createDirectory(at: backup, withIntermediateDirectories: true)
        try files.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data().write(to: backup.appendingPathComponent("working"))
        // Simulate Launch Services accepting only the previous app.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = Updater.relaunchScript.replacingOccurrences(of: "/usr/bin/open", with: "canOpen")
        process.arguments = ["-c", "canOpen() { test -f \"$1/working\"; }\n" + script,
                             "relaunch", "invalid-pid", installed.path, backup.path, folder.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(files.fileExists(atPath: installed.appendingPathComponent("working").path))
        #expect(!files.fileExists(atPath: folder.path))
    }

    @Test(arguments: [Updater.Edition.regular, .web])
    func archiveIsVerifiedAndStagedBeforeReplacement(edition: Updater.Edition) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installed = root.appendingPathComponent("Installed.app")
        let app = root.appendingPathComponent(edition.bundle)
        let contents = app.appendingPathComponent("Contents")
        try files.createDirectory(at: installed, withIntermediateDirectories: true)
        try files.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": edition.identifier, "CFBundleShortVersionString": "0.3.0",
                    "CFBundleExecutable": edition.executable, "CFBundlePackageType": "APPL"]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        let binary = contents.appendingPathComponent("MacOS/" + edition.executable)
        try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        try sign.run()
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)
        let zip = root.appendingPathComponent(edition.archive)
        let pack = Process()
        pack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        pack.arguments = ["-c", "-k", "--keepParent", app.path, zip.path]
        try pack.run()
        pack.waitUntilExit()
        let archive = try Data(contentsOf: zip)
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let checksum = Data("\(digest)  \(edition.archive)\n".utf8)
        #expect(throws: Error.self) {
            _ = try Updater.stage(archive, checksum: Data(), version: "0.3.0", edition: edition, replacing: installed)
        }
        #expect(throws: Error.self) {
            _ = try Updater.stage(archive, checksum: checksum, version: "0.4.0", edition: edition, replacing: installed)
        }
        let candidate = try Updater.stage(archive, checksum: checksum, version: "0.3.0",
                                          edition: edition, replacing: installed)
        defer { try? files.removeItem(at: candidate.deletingLastPathComponent()) }
        let installedInfo = installed.appendingPathComponent("Contents/Info.plist")
        #expect(!files.fileExists(atPath: installedInfo.path))
        try Updater.exchange(candidate, with: installed)
        #expect(files.fileExists(atPath: installedInfo.path))
        try Updater.exchange(candidate, with: installed)
        #expect(!files.fileExists(atPath: installedInfo.path))
        // An update can sit in TemporaryItems between Download and Restart.
        try files.removeItem(at: candidate.appendingPathComponent("Contents/MacOS/" + edition.executable))
        #expect(throws: Error.self) {
            try Updater.validate(candidate, version: "0.3.0", edition: edition)
        }
    }
}
