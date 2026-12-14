import Foundation

/// Only the shortcut and local T3 installation belong to Quick Chat. Preserve
/// other JSON keys when changing the shortcut without interpreting them.
struct QuickChatConfig {
    private var values: [String: Any]

    var hotkey: String {
        get { values["hotkey"] as? String ?? "option+space" }
        set { values["hotkey"] = newValue }
    }
    var t3Path: String { values["t3Path"] as? String ?? "~/.t3/bin/t3" }
    var t3AppName: String { values["t3AppName"] as? String ?? Self.defaultAppName }

    private static let defaultAppName = ["T3 Code", "T3 Code (Nightly)"]
        .first { T3App.url(named: $0) != nil } ?? "T3 Code"
    static let fallback = QuickChatConfig(values: [:])
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/t3-quickchat/config.json")
    static var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    static func load(from url: URL = fileURL) -> QuickChatConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            fallback.save(to: url)
            return fallback
        }
        do {
            let data = try Data(contentsOf: url)
            guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            return QuickChatConfig(values: values)
        } catch {
            NSLog("t3-quickchat: couldn't read \(url.path): \(error). Using defaults.")
            return fallback
        }
    }

    func save(to url: URL = fileURL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var settings = values
            settings["hotkey"] = hotkey
            settings["t3Path"] = t3Path
            settings["t3AppName"] = t3AppName
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("t3-quickchat: couldn't write config: \(error)")
        }
    }
}
