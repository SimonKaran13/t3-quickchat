import Foundation
import Testing
@testable import T3QuickChat

struct ConfigTests {
    @Test func shortcutChangesPreserveUnrelatedSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        _ = QuickChatConfig.load(from: url)
        let defaults = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        #expect(Set(defaults.keys) == ["hotkey", "t3Path", "t3AppName"])

        let existing = """
            {"t3Path":"/custom/t3","t3AppName":"Custom T3","other":[{"key":"value"}]}
            """
        try Data(existing.utf8).write(to: url)
        var config = QuickChatConfig.load(from: url)
        #expect(config.hotkey == "option+space")
        config.hotkey = "ctrl+option+k"
        config.save(to: url)
        let saved = QuickChatConfig.load(from: url)
        #expect(saved.hotkey == "ctrl+option+k")
        #expect(saved.t3Path == "/custom/t3")
        #expect(saved.t3AppName == "Custom T3")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(json["other"] as? [[String: String]] == [["key": "value"]])
    }
}
