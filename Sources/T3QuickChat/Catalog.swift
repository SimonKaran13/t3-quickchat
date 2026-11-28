import Foundation

/// Branches of the git checkout a project path points at.
enum GitInfo {
    static func currentBranch(at path: String) -> String? {
        let out = git(["branch", "--show-current"], at: path)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (out?.isEmpty ?? true) ? nil : out
    }

    static func recentBranches(at path: String, limit: Int = 15) -> [String] {
        let out = git(["for-each-ref", "--sort=-committerdate", "--count=\(limit)", "--format=%(refname:short)", "refs/heads"], at: path) ?? ""
        return out.split(separator: "\n").map(String.init)
    }

    private static func git(_ args: [String], at path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", (path as NSString).expandingTildeInPath] + args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
