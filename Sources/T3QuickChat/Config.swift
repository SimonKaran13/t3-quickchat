import Foundation

struct QuickChatProject: Codable, Hashable, Identifiable {
    var name: String
    /// Folder inside a T3 Code project, or a T3 Code project id.
    var path: String

    var id: String { path }

    /// The value passed to `t3 thread start <project>`.
    var cliTarget: String { (path as NSString).expandingTildeInPath }
}

struct QuickChatConfig: Codable {
    /// Path to the `t3` CLI. Defaults to the launcher T3 Code installs in ~/.t3/bin.
    var t3Path: String
    /// Global shortcut, e.g. "option+space", "cmd+shift+space", "ctrl+option+k".
    var hotkey: String
    /// Projects offered in the picker. The first one is the default.
    var projects: [QuickChatProject]
    /// Optional provider instance + model for new threads (both or neither).
    var provider: String?
    var model: String?
    /// The desktop app that "Open in T3 Code" hands thread links to.
    var t3AppName: String

    static let defaultT3Path = "~/.t3/bin/t3"

    static let fallback = QuickChatConfig(
        t3Path: defaultT3Path,
        hotkey: "option+space",
        projects: [QuickChatProject(name: "No project", path: "~/.t3/scratch")],
        provider: nil,
        model: nil,
        t3AppName: QuickChatConfig.detectT3AppName()
    )

    init(t3Path: String, hotkey: String, projects: [QuickChatProject], provider: String?, model: String?, t3AppName: String) {
        self.t3Path = t3Path
        self.hotkey = hotkey
        self.projects = projects
        self.provider = provider
        self.model = model
        self.t3AppName = t3AppName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = QuickChatConfig.fallback
        t3Path = try c.decodeIfPresent(String.self, forKey: .t3Path) ?? fallback.t3Path
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? fallback.hotkey
        let decodedProjects = try c.decodeIfPresent([QuickChatProject].self, forKey: .projects) ?? []
        projects = decodedProjects.isEmpty ? fallback.projects : decodedProjects
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        t3AppName = try c.decodeIfPresent(String.self, forKey: .t3AppName) ?? fallback.t3AppName
    }

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/t3-quickchat", isDirectory: true)
    }

    static var fileURL: URL { directory.appendingPathComponent("config.json") }

    static var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// Loads the config, writing the defaults on first run so there's a file to edit.
    static func load() -> QuickChatConfig {
        let url = fileURL
        if let data = try? Data(contentsOf: url) {
            do {
                return try JSONDecoder().decode(QuickChatConfig.self, from: data)
            } catch {
                NSLog("t3-quickchat: couldn't parse \(url.path): \(error). Using defaults.")
                return fallback
            }
        }
        fallback.save()
        return fallback
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(self).write(to: Self.fileURL, options: .atomic)
        } catch {
            NSLog("t3-quickchat: couldn't write config: \(error)")
        }
    }

    private static func detectT3AppName() -> String {
        let candidates = ["T3 Code", "T3 Code (Nightly)"]
        let dirs = ["/Applications", ("~/Applications" as NSString).expandingTildeInPath]
        for name in candidates {
            for dir in dirs where FileManager.default.fileExists(atPath: "\(dir)/\(name).app") {
                return name
            }
        }
        return "T3 Code"
    }
}
