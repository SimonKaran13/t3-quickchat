import Foundation

struct EffortOption: Hashable, Identifiable {
    let id: String
    let label: String
}

struct ModelChoice: Hashable, Identifiable {
    let provider: String
    let slug: String
    let name: String
    /// Option id the CLI takes for reasoning (`effort` for Claude, `reasoningEffort` for Codex).
    let effortOptionId: String?
    let efforts: [EffortOption]
    let defaultEffort: String?

    var id: String { "\(provider)/\(slug)" }
}

struct ProviderChoice: Hashable, Identifiable {
    let id: String
    let name: String
    let models: [ModelChoice]
}

/// Reads the model catalog T3 Code caches locally (`model-manifest.json`) plus the
/// user's favorites, default model and enabled providers from `settings.json`.
struct ModelCatalog {
    var providers: [ProviderChoice] = []
    var favorites: Set<String> = [] // ModelChoice.id
    var defaultModel: ModelChoice?

    static let hiddenEfforts: Set<String> = ["ultracode", "ultrathink"]

    static func load() -> ModelCatalog {
        let userdata = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata")
        let manifestRoot = readJSON(userdata.appendingPathComponent("model-manifest.json"))
        let manifest = manifestRoot?["manifest"] as? [String: Any] ?? [:]
        let settings = readJSON(userdata.appendingPathComponent("settings.json")) ?? [:]

        let instances = settings["providerInstances"] as? [String: [String: Any]] ?? [:]
        let disabled = Set(instances.filter { ($0.value["enabled"] as? Bool) == false }.map(\.key))
        let favoritesRaw = settings["favorites"] as? [[String: Any]] ?? []
        let favoritePairs = favoritesRaw.compactMap { f -> (String, String)? in
            guard let p = f["provider"] as? String, let m = f["model"] as? String else { return nil }
            return (p, m)
        }

        var providers: [ProviderChoice] = []
        let manifestProviders = manifest["providers"] as? [String: [String: Any]] ?? [:]
        for (providerId, body) in manifestProviders where !disabled.contains(providerId) {
            let profiles = body["profiles"] as? [String: [String: Any]] ?? [:]
            let rawModels = body["models"] as? [[String: Any]] ?? []
            let models = rawModels.compactMap { raw -> ModelChoice? in
                guard let slug = raw["slug"] as? String else { return nil }
                if let status = raw["status"] as? String, status == "removed" || status == "hidden" { return nil }
                let profileKey = raw["profile"] as? String ?? slug
                let descriptors = ((profiles[profileKey]?["capabilities"] as? [String: Any])?["optionDescriptors"] as? [[String: Any]]) ?? []
                let effort = descriptors.first { ["effort", "reasoningEffort"].contains($0["id"] as? String ?? "") }
                let options = (effort?["options"] as? [[String: Any]] ?? []).compactMap { o -> (EffortOption, Bool)? in
                    guard let id = o["id"] as? String, !hiddenEfforts.contains(id) else { return nil }
                    return (EffortOption(id: id, label: o["label"] as? String ?? id.capitalized), o["isDefault"] as? Bool ?? false)
                }
                return ModelChoice(
                    provider: providerId,
                    slug: slug,
                    name: displayName(raw["name"] as? String ?? slug),
                    effortOptionId: effort?["id"] as? String,
                    efforts: options.map(\.0),
                    defaultEffort: options.first { $0.1 }?.0.id ?? options.first?.0.id
                )
            }
            providers.append(ProviderChoice(id: providerId, name: providerName(providerId), models: models))
        }

        // Favorites from providers without a manifest catalog (e.g. OpenCode).
        for (providerId, slug) in favoritePairs where !disabled.contains(providerId) {
            let model = ModelChoice(provider: providerId, slug: slug, name: displayName(slug), effortOptionId: nil, efforts: [], defaultEffort: nil)
            if let index = providers.firstIndex(where: { $0.id == providerId }) {
                if !providers[index].models.contains(where: { $0.slug == slug }) {
                    providers[index] = ProviderChoice(id: providerId, name: providers[index].name, models: providers[index].models + [model])
                }
            } else {
                providers.append(ProviderChoice(id: providerId, name: providerName(providerId), models: [model]))
            }
        }

        let order = ["claudeAgent", "codex", "antigravity", "opencode", "cursor", "grok"]
        providers.sort { (order.firstIndex(of: $0.id) ?? 99, $0.id) < (order.firstIndex(of: $1.id) ?? 99, $1.id) }

        var catalog = ModelCatalog()
        catalog.providers = providers
        catalog.favorites = Set(favoritePairs.map { "\($0.0)/\($0.1)" })
        if let selection = settings["defaultModelSelection"] as? [String: Any],
           let provider = selection["instanceId"] as? String,
           let slug = selection["model"] as? String {
            catalog.defaultModel = catalog.model(provider: provider, slug: slug)
        }
        if catalog.defaultModel == nil { catalog.defaultModel = providers.first?.models.first }
        return catalog
    }

    func model(provider: String, slug: String) -> ModelChoice? {
        providers.first { $0.id == provider }?.models.first { $0.slug == slug }
    }

    static func providerName(_ id: String) -> String {
        switch id {
        case "claudeAgent": return "Claude"
        case "codex": return "Codex"
        case "antigravity": return "Antigravity"
        case "opencode": return "OpenCode"
        case "cursor": return "Cursor"
        case "grok": return "Grok"
        default: return id.capitalized
        }
    }

    /// "Claude Opus 5.5" → "Opus 5.5"; "claude-fable-5-2" → "Fable 5.2"; "gpt-6.2-sol" → "GPT-6.2 Sol".
    static func displayName(_ raw: String) -> String {
        var name = raw
        if name.hasPrefix("Claude ") { name.removeFirst("Claude ".count) }
        guard !name.contains(" ") else { return name }
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        if name.hasPrefix("claude-") {
            let parts = name.dropFirst("claude-".count).split(separator: "-")
            guard let family = parts.first else { return name }
            return "\(family.capitalized) \(parts.dropFirst().joined(separator: "."))".trimmingCharacters(in: .whitespaces)
        }
        if name.hasPrefix("gpt-") {
            let parts = name.split(separator: "-")
            guard parts.count >= 2 else { return name.uppercased() }
            return (["GPT-\(parts[1])"] + parts.dropFirst(2).map { $0.capitalized }).joined(separator: " ")
        }
        return name.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
    }

    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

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
