import Foundation

// MARK: - Catalog model (mirrors T3 Code's provider snapshots)

enum T3OptionValue: Hashable, Codable {
    case string(String)
    case bool(Bool)

    init?(json: Any?) {
        if let value = json as? Bool { self = .bool(value) }
        else if let value = json as? String { self = .string(value) }
        else { return nil }
    }

    /// The form `t3 thread start --option id=value` takes.
    var cliValue: String {
        switch self {
        case let .string(value): return value
        case let .bool(value): return value ? "true" : "false"
        }
    }

    var stringValue: String? { if case let .string(value) = self { return value } else { return nil } }
    var boolValue: Bool? { if case let .bool(value) = self { return value } else { return nil } }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        }
    }
}

struct T3OptionChoice: Hashable, Identifiable {
    let id: String
    let label: String
    let description: String?
    let isDefault: Bool
}

/// One model option, as T3 Code describes it: a select (reasoning, service tier, agent…)
/// or a boolean (Fast Mode, Ultracode…).
struct T3OptionDescriptor: Hashable, Identifiable {
    enum Kind: Hashable { case select, boolean }

    let id: String
    let label: String
    let kind: Kind
    let choices: [T3OptionChoice]
    let currentValue: T3OptionValue?
    let promptInjectedValues: [String]
    let role: String?

    private static let reasoningIds: Set<String> = [
        "reasoningEffort", "effort", "reasoning", "variant", "reasoning_effort", "thinking_level", "thinking",
    ]

    /// The model's reasoning control: a known effort id, or a select its agent marked as reasoning.
    var isReasoning: Bool { (kind == .select && role == "reasoning") || Self.reasoningIds.contains(id) }

    /// Prompt-injected levels such as Ultrathink still work when typed, but pickers don't offer them.
    var selectableChoices: [T3OptionChoice] { choices.filter { !promptInjectedValues.contains($0.id) } }

    func accepts(_ value: T3OptionValue) -> Bool {
        switch (kind, value) {
        case (.boolean, .bool): return true
        case let (.select, .string(id)): return selectableChoices.contains { $0.id == id }
        default: return false
        }
    }

    /// What applies when nothing was picked.
    var defaultValue: T3OptionValue? {
        switch kind {
        case .boolean:
            return currentValue ?? .bool(false)
        case .select:
            if let currentValue, case let .string(id) = currentValue, !id.isEmpty { return currentValue }
            return choices.first { $0.isDefault }.map { .string($0.id) }
        }
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let type = json["type"] as? String else { return nil }
        self.id = id
        label = json["label"] as? String ?? id
        kind = type == "boolean" ? .boolean : .select
        choices = (json["options"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let choiceId = raw["id"] as? String else { return nil }
            return T3OptionChoice(
                id: choiceId,
                label: raw["label"] as? String ?? choiceId,
                description: raw["description"] as? String,
                isDefault: raw["isDefault"] as? Bool ?? false
            )
        }
        currentValue = T3OptionValue(json: json["currentValue"])
        promptInjectedValues = json["promptInjectedValues"] as? [String] ?? []
        role = json["role"] as? String
    }
}

struct T3Model: Hashable, Identifiable {
    let instanceId: String
    let driver: String
    let slug: String
    let name: String
    let shortName: String?
    let subProvider: String?
    let isLegacy: Bool
    let isDefault: Bool
    let isNew: Bool
    let isUnavailable: Bool
    let descriptors: [T3OptionDescriptor]

    var id: String { Self.key(instanceId, slug) }
    static func key(_ instanceId: String, _ slug: String) -> String { "\(instanceId):\(slug)" }

    /// The name in lists, without a repeated backend prefix.
    var displayName: String { Self.stripQualifier(name, subProvider) }

    /// The shorter name the composer shows, e.g. "Opus 5.5" for "Claude Opus 5.5".
    var triggerName: String {
        Self.stripQualifier(shortName ?? Self.shortened(name, driver: driver) ?? name, subProvider)
    }

    var reasoning: T3OptionDescriptor? { descriptors.first { $0.isReasoning } }
    var serviceTier: T3OptionDescriptor? { descriptors.first { $0.kind == .select && $0.id == "serviceTier" } }
    var fastMode: T3OptionDescriptor? { descriptors.first { $0.kind == .boolean && $0.id == "fastMode" } }
    var ultracode: T3OptionDescriptor? { descriptors.first { $0.kind == .boolean && $0.id == "ultracode" } }

    /// Options that sit under the reasoning levels: everything but reasoning, speed and Ultracode.
    var otherOptions: [T3OptionDescriptor] {
        let reasoningId = reasoning?.id
        return descriptors.filter { $0.id != reasoningId && $0.id != "serviceTier" && $0.id != "fastMode" && $0.id != "ultracode" }
    }

    private static let families: [String: [String]] = [
        "codex": ["GPT-", "GPT "], "claudeAgent": ["Claude "], "antigravity": ["Gemini "],
    ]

    /// Drops the vendor's family word when what's left still names a model ("Opus 5.5", not "5.5").
    private static func shortened(_ name: String, driver: String) -> String? {
        guard let prefix = families[driver]?.first(where: { name.hasPrefix($0) }) else { return nil }
        let rest = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        let words = rest.replacingOccurrences(of: #"\(.*?\)"#, with: " ", options: .regularExpression)
            .split(whereSeparator: { $0 == " " || $0 == "-" })
        let namesModel = words.contains { $0.range(of: #"^[\d.]+$"#, options: .regularExpression) == nil }
        return namesModel && !rest.isEmpty ? rest : nil
    }

    private static func stripQualifier(_ value: String, _ qualifier: String?) -> String {
        guard let qualifier = qualifier?.trimmingCharacters(in: .whitespaces), !qualifier.isEmpty else { return value }
        let pattern = "^" + NSRegularExpression.escapedPattern(for: qualifier) + #"(?:\s*[.:/-]\s*|\s+)"#
        let stripped = value.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? value : stripped
    }
}

struct T3Provider: Hashable, Identifiable {
    let instanceId: String
    let driver: String
    let displayName: String
    /// Signed in and healthy enough to start a thread.
    let ready: Bool
    let statusMessage: String?
    let models: [T3Model]

    var id: String { instanceId }
}

struct T3Favorite: Hashable {
    let provider: String
    let model: String

    var key: String { T3Model.key(provider, model) }
}

struct T3Catalog: Equatable {
    /// Enabled provider instances, in T3 Code's order.
    var providers: [T3Provider] = []
    var favorites: [T3Favorite] = []
    var defaultModelKey: String?
    /// The options saved with T3 Code's default model, e.g. effort and Fast Mode.
    var defaultOptions: [String: T3OptionValue] = [:]
    /// False when the server couldn't be reached and this came from T3 Code's files on disk.
    var isLive = false

    var favoriteKeys: Set<String> { Set(favorites.map(\.key)) }
    var allModels: [T3Model] { providers.flatMap(\.models) }

    func model(key: String?) -> T3Model? {
        guard let key else { return nil }
        return allModels.first { $0.id == key }
    }

    func provider(_ instanceId: String) -> T3Provider? { providers.first { $0.instanceId == instanceId } }

    var defaultModel: T3Model? {
        model(key: defaultModelKey)
            ?? providers.first { $0.ready }?.models.first { $0.isDefault }
            ?? providers.first { $0.ready }?.models.first
            ?? allModels.first
    }

    // MARK: Parsing

    /// From the server's `server.getConfig` reply.
    init(config: [String: Any]) {
        let rawProviders = config["providers"] as? [[String: Any]] ?? []
        providers = rawProviders.compactMap { raw -> T3Provider? in
            guard raw["enabled"] as? Bool == true, let instanceId = raw["instanceId"] as? String else { return nil }
            let driver = raw["driver"] as? String ?? instanceId
            let status = raw["status"] as? String ?? "ready"
            let models = (raw["models"] as? [[String: Any]] ?? []).compactMap { Self.model(json: $0, instanceId: instanceId, driver: driver) }
            let installed = raw["installed"] as? Bool ?? true
            let ready = status == "ready" || (status == "warning" && installed && !models.isEmpty)
            return T3Provider(
                instanceId: instanceId,
                driver: driver,
                displayName: raw["displayName"] as? String ?? instanceId.capitalized,
                ready: ready,
                statusMessage: raw["message"] as? String,
                models: models
            )
        }
        Self.readSettings(config["settings"] as? [String: Any] ?? [:], into: &self)
        isLive = true
    }

    init() {}

    private static func model(json raw: [String: Any], instanceId: String, driver: String) -> T3Model? {
        guard let slug = raw["slug"] as? String else { return nil }
        let descriptors = ((raw["capabilities"] as? [String: Any])?["optionDescriptors"] as? [[String: Any]] ?? [])
            .compactMap(T3OptionDescriptor.init(json:))
        return T3Model(
            instanceId: instanceId,
            driver: driver,
            slug: slug,
            name: raw["name"] as? String ?? slug,
            shortName: raw["shortName"] as? String,
            subProvider: raw["subProvider"] as? String,
            isLegacy: raw["isLegacy"] as? Bool ?? false,
            isDefault: raw["isDefault"] as? Bool ?? false,
            isNew: raw["badge"] as? String == "new",
            isUnavailable: raw["isUnavailable"] as? Bool ?? false,
            descriptors: descriptors
        )
    }

    private static func readSettings(_ settings: [String: Any], into catalog: inout T3Catalog) {
        catalog.favorites = Self.favorites(json: settings["favorites"])
        if let selection = settings["defaultModelSelection"] as? [String: Any],
           let instanceId = selection["instanceId"] as? String,
           let slug = selection["model"] as? String {
            catalog.defaultModelKey = T3Model.key(instanceId, slug)
            for option in selection["options"] as? [[String: Any]] ?? [] {
                if let id = option["id"] as? String, let value = T3OptionValue(json: option["value"]) {
                    catalog.defaultOptions[id] = value
                }
            }
        }
    }

    static func favorites(json: Any?) -> [T3Favorite] {
        (json as? [[String: Any]] ?? []).compactMap { raw in
            guard let provider = raw["provider"] as? String, let model = raw["model"] as? String else { return nil }
            return T3Favorite(provider: provider, model: model)
        }
    }

    /// Offline stand-in: the model manifest and settings T3 Code keeps on disk. It lists fewer
    /// models than the running server knows, and options only where the manifest carries them.
    static func fromFiles() -> T3Catalog {
        let userdata = T3Server.dataDirectory.appendingPathComponent("userdata")
        let manifest = (readJSON(userdata.appendingPathComponent("model-manifest.json"))?["manifest"] as? [String: Any]) ?? [:]
        let settings = readJSON(userdata.appendingPathComponent("settings.json")) ?? [:]
        let instances = settings["providerInstances"] as? [String: [String: Any]] ?? [:]
        let disabled = Set(instances.filter { ($0.value["enabled"] as? Bool) == false }.map(\.key))
        let names = ["claudeAgent": "Claude", "codex": "Codex", "antigravity": "Antigravity", "opencode": "OpenCode"]
        let order = ["codex", "claudeAgent", "opencode", "antigravity"]

        var catalog = T3Catalog()
        let manifestProviders = manifest["providers"] as? [String: [String: Any]] ?? [:]
        for (providerId, body) in manifestProviders where !disabled.contains(providerId) {
            let profiles = body["profiles"] as? [String: [String: Any]] ?? [:]
            let defaultSlug = (body["defaults"] as? [String: Any])?["chat"] as? String
            let models = (body["models"] as? [[String: Any]] ?? []).compactMap { raw -> T3Model? in
                guard let slug = raw["slug"] as? String else { return nil }
                let status = raw["status"] as? String ?? "current"
                if status == "removed" || status == "hidden" { return nil }
                let profile = profiles[raw["profile"] as? String ?? slug]
                let descriptors = ((profile?["capabilities"] as? [String: Any])?["optionDescriptors"] as? [[String: Any]] ?? [])
                    .compactMap(T3OptionDescriptor.init(json:))
                return T3Model(
                    instanceId: providerId, driver: providerId, slug: slug, name: raw["name"] as? String ?? slug,
                    shortName: nil, subProvider: nil, isLegacy: status == "legacy", isDefault: slug == defaultSlug,
                    isNew: false, isUnavailable: false, descriptors: descriptors
                )
            }
            catalog.providers.append(T3Provider(
                instanceId: providerId, driver: providerId,
                displayName: instances[providerId]?["displayName"] as? String ?? names[providerId] ?? providerId.capitalized,
                ready: true, statusMessage: nil, models: models
            ))
        }
        catalog.providers.sort { (order.firstIndex(of: $0.id) ?? 99, $0.id) < (order.firstIndex(of: $1.id) ?? 99, $1.id) }
        readSettings(settings, into: &catalog)
        return catalog
    }

    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// MARK: - Server connection

enum T3ServerError: LocalizedError {
    case notRunning
    case auth(String)
    case rpc(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .notRunning: return "T3 Code isn't running."
        case let .auth(message): return "Couldn't sign in to T3 Code: \(message)"
        case let .rpc(message): return message
        case .timeout: return "T3 Code didn't answer in time."
        }
    }
}

/// Reads live state from the running T3 Code server and saves favorites to it, over the same
/// WebSocket RPC the T3 Code app uses. It signs in with a bearer session from
/// `t3 auth session issue`, scoped to reading state and writing settings.
actor T3Server {
    static var dataDirectory: URL {
        if let home = ProcessInfo.processInfo.environment["T3CODE_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3")
    }

    private let cliPath: String
    private var session: (token: String, id: String, expires: Date)?

    init(cliPath: String) {
        self.cliPath = (cliPath as NSString).expandingTildeInPath
    }

    /// Models, their options, favorites and the default model, as the T3 Code app sees them.
    func catalog() async throws -> T3Catalog {
        let value = try await call("server.getConfig", payload: [:])
        guard let config = value as? [String: Any] else { throw T3ServerError.rpc("Unexpected reply from T3 Code.") }
        return T3Catalog(config: config)
    }

    /// Stars or unstars a model in T3 Code's settings and returns the saved list.
    func setFavorite(provider: String, model: String, favorite: Bool) async throws -> [T3Favorite] {
        let patch: [String: Any] = ["setModelFavorites": [["provider": provider, "model": model, "favorite": favorite]]]
        let value = try await call("server.updateSettings", payload: ["patch": patch])
        return T3Catalog.favorites(json: (value as? [String: Any])?["favorites"])
    }

    /// Ends the bearer session, so quitting leaves nothing signed in.
    func signOut() {
        guard let session else { return }
        self.session = nil
        _ = try? runCLI(["auth", "session", "revoke", session.id])
    }

    // MARK: RPC

    private func call(_ method: String, payload: [String: Any], retried: Bool = false) async throws -> Any {
        let origin = try serverOrigin()
        let token = try bearerToken()

        var ticketRequest = URLRequest(url: origin.appendingPathComponent("api/auth/websocket-ticket"))
        ticketRequest.httpMethod = "POST"
        ticketRequest.timeoutInterval = 8
        ticketRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: ticketRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403, !retried {
            session = nil // revoked or expired; sign in again once
            return try await call(method, payload: payload, retried: true)
        }
        guard status == 200,
              let ticket = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["ticket"] as? String else {
            throw T3ServerError.auth("the server answered \(status).")
        }

        guard var components = URLComponents(url: origin.appendingPathComponent("ws"), resolvingAgainstBaseURL: false) else {
            throw T3ServerError.notRunning
        }
        components.scheme = origin.scheme == "https" ? "wss" : "ws"
        components.queryItems = [
            URLQueryItem(name: "wsTicket", value: ticket),
            URLQueryItem(name: "orchestrationProtocol", value: "2"),
        ]
        guard let url = components.url else { throw T3ServerError.notRunning }

        let task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 64 * 1024 * 1024 // the config reply is several hundred KB
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        let request: [String: Any] = ["_tag": "Request", "id": "1", "tag": method, "payload": payload, "headers": [] as [Any]]
        let body = try JSONSerialization.data(withJSONObject: request)
        try await task.send(.string(String(decoding: body, as: UTF8.self)))

        let deadline = Date().addingTimeInterval(15)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 15_000_000_000)
            task.cancel(with: .goingAway, reason: nil)
        }
        defer { timeout.cancel() }

        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                throw Date() >= deadline ? T3ServerError.timeout : error
            }
            let raw: Data
            switch message {
            case let .string(text): raw = Data(text.utf8)
            case let .data(data): raw = data
            @unknown default: continue
            }
            guard let parsed = try? JSONSerialization.jsonObject(with: raw) else { continue }
            let frames = (parsed as? [[String: Any]]) ?? [(parsed as? [String: Any]) ?? [:]]
            for frame in frames {
                switch frame["_tag"] as? String {
                case "Exit":
                    let exit = frame["exit"] as? [String: Any] ?? [:]
                    if exit["_tag"] as? String == "Success" { return exit["value"] ?? NSNull() }
                    throw T3ServerError.rpc("T3 Code refused \(method).")
                case "Defect":
                    throw T3ServerError.rpc("T3 Code failed on \(method).")
                default:
                    continue
                }
            }
        }
    }

    private func serverOrigin() throws -> URL {
        let path = Self.dataDirectory.appendingPathComponent("userdata/server-runtime.json")
        guard let data = try? Data(contentsOf: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let origin = json["origin"] as? String,
              let url = URL(string: origin) else { throw T3ServerError.notRunning }
        return url
    }

    private func bearerToken() throws -> String {
        if let session, session.expires > Date().addingTimeInterval(60) { return session.token }
        let output: Data
        do {
            output = try runCLI([
                "auth", "session", "issue", "--json", "--ttl", "1h", "--label", "T3 Quick Chat",
                "--scope", "orchestration:read", "--scope", "settings:write",
            ])
        } catch {
            throw T3ServerError.auth(error.localizedDescription)
        }
        guard let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              let token = json["token"] as? String,
              let id = json["sessionId"] as? String else {
            throw T3ServerError.auth("the t3 CLI didn't return a session.")
        }
        let expires = (json["expiresAt"] as? String).flatMap { Self.isoDate($0) } ?? Date().addingTimeInterval(50 * 60)
        session = (token, id, expires)
        return token
    }

    private static func isoDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private func runCLI(_ args: [String]) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: cliPath) else { throw T3ClientError.cliNotFound(cliPath) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = args
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        process.environment = environment
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw T3ClientError.commandFailed("t3 \(args.prefix(3).joined(separator: " ")) exited with status \(process.terminationStatus)")
        }
        return data
    }
}
