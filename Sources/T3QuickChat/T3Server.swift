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

/// A command the provider's agent understands, e.g. `/compact`.
struct T3SlashCommand: Hashable {
    let name: String
    let description: String?
    let hint: String?

    init?(json: [String: Any]) {
        guard let name = json["name"] as? String, !name.isEmpty else { return nil }
        self.name = name
        description = json["description"] as? String
        hint = (json["input"] as? [String: Any])?["hint"] as? String
    }
}

/// A skill the provider's agent can run, written `$name` in a message.
struct T3Skill: Hashable {
    let name: String
    let displayName: String
    let description: String?
    let shortDescription: String?
    let scope: String?
    /// False for disabled skills and ones only the agent may start.
    let userInvocable: Bool

    init?(json: [String: Any]) {
        guard let name = json["name"] as? String, !name.isEmpty else { return nil }
        self.name = name
        let display = (json["displayName"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        displayName = display.isEmpty ? name : display
        description = json["description"] as? String
        shortDescription = json["shortDescription"] as? String
        scope = json["scope"] as? String
        userInvocable = (json["enabled"] as? Bool ?? true) && (json["userInvocable"] as? Bool ?? true)
    }
}

struct T3Provider: Hashable, Identifiable {
    /// What a provider offers in one folder; projects can add their own commands and skills.
    struct Workspace: Hashable {
        let slashCommands: [T3SlashCommand]
        let skills: [T3Skill]
    }

    let instanceId: String
    let driver: String
    let displayName: String
    /// Signed in and healthy enough to start a thread.
    let ready: Bool
    let statusMessage: String?
    let models: [T3Model]
    var slashCommands: [T3SlashCommand] = []
    var skills: [T3Skill] = []
    /// By folder path, for the folders T3 Code has scanned.
    var workspaces: [String: Workspace] = [:]

    var id: String { instanceId }

    func slashCommands(in cwd: String?) -> [T3SlashCommand] {
        cwd.flatMap { workspaces[$0] }?.slashCommands ?? slashCommands
    }

    func skills(in cwd: String?) -> [T3Skill] {
        cwd.flatMap { workspaces[$0] }?.skills ?? skills
    }

    init(instanceId: String, driver: String, displayName: String, ready: Bool, statusMessage: String?, models: [T3Model]) {
        self.instanceId = instanceId
        self.driver = driver
        self.displayName = displayName
        self.ready = ready
        self.statusMessage = statusMessage
        self.models = models
    }

    /// From one entry of the server's provider list. Nil for a disabled provider.
    init?(json raw: [String: Any]) {
        guard raw["enabled"] as? Bool == true, let instanceId = raw["instanceId"] as? String else { return nil }
        let driver = raw["driver"] as? String ?? instanceId
        let status = raw["status"] as? String ?? "ready"
        let models = (raw["models"] as? [[String: Any]] ?? []).compactMap { T3Catalog.model(json: $0, instanceId: instanceId, driver: driver) }
        let installed = raw["installed"] as? Bool ?? true
        self.init(
            instanceId: instanceId,
            driver: driver,
            displayName: raw["displayName"] as? String ?? instanceId.capitalized,
            ready: status == "ready" || (status == "warning" && installed && !models.isEmpty),
            statusMessage: raw["message"] as? String,
            models: models
        )
        slashCommands = (raw["slashCommands"] as? [[String: Any]] ?? []).compactMap(T3SlashCommand.init(json:))
        skills = (raw["skills"] as? [[String: Any]] ?? []).compactMap(T3Skill.init(json:))
        for snapshot in raw["workspaceSnapshots"] as? [[String: Any]] ?? [] {
            guard let cwd = snapshot["cwd"] as? String else { continue }
            workspaces[cwd] = Workspace(
                slashCommands: (snapshot["slashCommands"] as? [[String: Any]] ?? []).compactMap(T3SlashCommand.init(json:)),
                skills: (snapshot["skills"] as? [[String: Any]] ?? []).compactMap(T3Skill.init(json:))
            )
        }
    }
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
    /// The permission mode new threads start in ("full-access", "approval-required"…).
    var defaultRuntimeMode = "full-access"
    /// The server can start a fresh session inside a thread (`/clear`).
    var supportsFreshContext = false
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
        providers = (config["providers"] as? [[String: Any]] ?? []).compactMap(T3Provider.init(json:))
        Self.readSettings(config["settings"] as? [String: Any] ?? [:], into: &self)
        let capabilities = (config["environment"] as? [String: Any])?["capabilities"] as? [String: Any]
        supportsFreshContext = capabilities?["freshContext"] as? Bool ?? false
        isLive = true
    }

    init() {}

    static func model(json raw: [String: Any], instanceId: String, driver: String) -> T3Model? {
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
        if let mode = settings["defaultRuntimeMode"] as? String { catalog.defaultRuntimeMode = mode }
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
    case didNotStart
    case auth(String)
    case rpc(String)
    case timeout

    /// The server wasn't there, so nothing was sent and the message can be sent again.
    var isOffline: Bool {
        switch self {
        case .notRunning, .didNotStart: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notRunning: return "T3 Code isn't running."
        case .didNotStart: return "T3 Code isn't running, and it didn't start. Open it, then send again."
        case let .auth(message): return "Couldn't sign in to T3 Code: \(message)"
        case let .rpc(message): return message
        case .timeout: return "T3 Code didn't answer in time."
        }
    }
}

/// Reads live state from the running T3 Code server and saves favorites to it, over the same
/// WebSocket RPC the T3 Code app uses. It signs in with a bearer session from
/// `t3 auth session issue`, scoped to reading state, sending messages and writing settings.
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

    // MARK: Composer suggestions

    /// Files and folders under `cwd` matching `query`, as T3 Code's `@` menu finds them.
    func searchEntries(cwd: String, query: String, limit: Int = 40) async throws -> [(path: String, isDirectory: Bool)] {
        let reply = try await call("projects.searchEntries", payload: ["cwd": cwd, "query": query, "limit": limit])
        return ((reply as? [String: Any])?["entries"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let path = entry["path"] as? String else { return nil }
            return (path, entry["kind"] as? String == "directory")
        }
    }

    /// Has T3 Code scan a folder for the commands and skills its project adds, and returns
    /// every provider with that folder's results included.
    func scanWorkspace(instanceId: String, cwd: String) async throws -> [T3Provider] {
        let reply = try await call("server.refreshProviders", payload: ["instanceId": instanceId, "cwd": cwd])
        return ((reply as? [String: Any])?["providers"] as? [[String: Any]] ?? []).compactMap(T3Provider.init(json:))
    }

    // MARK: Messages

    /// Messages go over the RPC, as from T3 Code's own composer, so T3 Code shows them as the
    /// user's (the `t3 thread` CLI marks its messages as sent by an agent). Each attachment is
    /// uploaded to T3 Code's attachment store, then the message references it. Images reach
    /// the model as images; other files are handed to the agent by path, as in T3 Code.

    struct ModelSelection: Sendable {
        let instanceId: String
        let model: String
        let options: [(id: String, value: T3OptionValue)]

        /// Equal for two selections that would run the same way.
        var signature: String {
            "\(instanceId):\(model)|" + options.map { "\($0.id)=\($0.value.cliValue)" }.sorted().joined(separator: ",")
        }

        var json: [String: Any] {
            let optionList: [[String: Any]] = options.map { option in
                switch option.value {
                case let .string(value): return ["id": option.id, "value": value]
                case let .bool(value): return ["id": option.id, "value": value]
                }
            }
            return ["instanceId": instanceId, "model": model, "options": optionList]
        }
    }

    enum DispatchMode: Equatable {
        case send, queue, steer

        var label: String {
            switch self {
            case .send: return "Send"
            case .queue: return "Queue"
            case .steer: return "Steer"
            }
        }
    }

    /// Starts a thread with its first message. Returns the thread id.
    func launchThread(
        project: String,
        messageId: String,
        text: String,
        attachments: [OutgoingAttachment],
        model: ModelSelection,
        runtimeMode: String,
        worktreeBase: String?
    ) async throws -> String {
        let projectId = try await projectId(for: project)
        let (uploaded, context) = try await upload(attachments)
        let threadId = UUID().uuidString.lowercased()
        // Titled by what was written, not by the reference markup around attachments.
        let firstLine = ContextReference.stripped(text).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        let title = String((firstLine ?? attachments.first?.name ?? "New thread").prefix(80))
        let workspace: [String: Any] = worktreeBase.map { ["type": "worktree", "baseRef": $0] } ?? ["type": "root"]
        var message: [String: Any] = ["messageId": messageId, "text": text, "attachments": uploaded]
        if let context { message["context"] = context }
        let payload: [String: Any] = [
            "commandId": UUID().uuidString.lowercased(),
            "creationSource": "web",
            "threadId": threadId,
            "projectId": projectId,
            "title": title,
            "generateTitle": true,
            "modelSelection": model.json,
            "runtimeMode": runtimeMode,
            "interactionMode": "default",
            "workspaceStrategy": workspace,
            "initialMessage": message,
        ]
        let reply = try await call("orchestration.launchThread", payload: payload)
        return (reply as? [String: Any])?["threadId"] as? String ?? threadId
    }

    /// Sends a follow-up. Steering targets the active turn at dispatch time.
    /// `model` switches the thread to another model or other options from this message on.
    func sendMessage(
        threadId: String,
        messageId: String,
        text: String,
        attachments: [OutgoingAttachment],
        model: ModelSelection? = nil,
        freshContext: Bool = false,
        mode: DispatchMode
    ) async throws {
        let (uploaded, context) = try await upload(attachments)
        var payload: [String: Any] = [
            "type": "message.dispatch",
            "commandId": UUID().uuidString.lowercased(),
            "createdBy": "user",
            "creationSource": "web",
            "threadId": threadId,
            "messageId": messageId,
            "text": text,
            "attachments": uploaded,
            "dispatchMode": ["type": mode == .queue ? "queue_after_active" : "start_immediately"],
        ]
        if mode == .steer { payload["deliveryIntent"] = "steer" }
        if let context { payload["context"] = context }
        if let model { payload["modelSelection"] = model.json }
        if freshContext { payload["freshContext"] = true }
        _ = try await call("orchestration.dispatchCommand", payload: payload)
    }

    struct QueuedMessage: Identifiable, Equatable {
        struct Attachment: Identifiable, Equatable {
            let id: String
            let name: String
            let isImage: Bool
        }

        var id: String { message.id }
        let message: T3Message
        let attachments: [Attachment]
        let canSendNow: Bool
        let canEdit: Bool
    }

    enum QueueAction {
        case sendNow(targetRunID: String?)
        case remove
        case edit(String)
    }

    func updateQueuedRun(threadId: String, runId: String, action: QueueAction) async throws {
        var command: [String: Any] = ["commandId": UUID().uuidString.lowercased(), "threadId": threadId]
        switch action {
        case let .sendNow(targetRunID?):
            command["type"] = "queued-message.promote-to-steer"
            command["queuedRunId"] = runId
            command["targetRunId"] = targetRunID
        case .sendNow(nil):
            command["type"] = "queued-run.start"
            command["runId"] = runId
        case .remove:
            command["type"] = "queued-run.cancel"
            command["runId"] = runId
        case let .edit(text):
            command["type"] = "queued-run.edit"
            command["runId"] = runId
            command["text"] = text
        }
        _ = try await call("orchestration.dispatchCommand", payload: command)
    }

    func queueImageURL(_ attachment: QueuedMessage.Attachment) async throws -> URL? {
        let origin = try serverOrigin()
        let response = try await call("assets.createUrl", payload: [
            "resource": ["_tag": "attachment", "attachmentId": attachment.id, "fileName": attachment.name],
        ])
        guard let path = (response as? [String: Any])?["relativeUrl"] as? String,
              path.hasPrefix("/api/assets/"),
              let url = URL(string: path, relativeTo: origin)?.absoluteURL else { return nil }
        return url
    }

    struct ThreadTimeline {
        let messages: [T3Message]
        let queue: [QueuedMessage]
        let activeRunID: String?
        let hasQueuedRuns: Bool
        let canSteer: Bool
    }

    private static func parseDate(_ text: String) -> Date? {
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? withFraction.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    /// The CLI's transcript omits message IDs, delivery intents and queue state.
    func threadTimeline(threadId: String) async throws -> ThreadTimeline {
        let value = try await call("orchestration.getThreadProjection", payload: ["threadId": threadId])
        guard let projection = value as? [String: Any],
              let rows = projection["visibleTurnItems"] as? [[String: Any]],
              let runs = projection["runs"] as? [[String: Any]] else {
            throw T3ServerError.rpc("Couldn't read the T3 Code transcript.")
        }
        let bodies = (projection["messages"] as? [[String: Any]] ?? [])
        let bodiesByID = Dictionary(bodies.compactMap { body -> (String, [String: Any])? in
            guard let id = body["id"] as? String else { return nil }
            return (id, body)
        }, uniquingKeysWith: { _, last in last })
        let queuedRuns = runs.filter { $0["status"] as? String == "queued" }
        let queuedMessageIDs = Set(queuedRuns.compactMap { $0["userMessageId"] as? String })
        let items = rows.compactMap { $0["item"] as? [String: Any] }
        var seen: Set<String> = []
        let messages = items.compactMap { item -> T3Message? in
            guard let type = item["type"] as? String, type == "user_message" || type == "assistant_message",
                  let id = item["messageId"] as? String, item["createdBy"] as? String != "system",
                  item["idleCompaction"] == nil, !queuedMessageIDs.contains(id) else { return nil }
            let body = bodiesByID[id]?["text"] as? String ?? ""
            let text = item["textOmitted"] as? Bool == true ? body : item["text"] as? String ?? body
            let role = type == "user_message" ? "user" : "assistant"
            guard role == "user" || !text.isEmpty, seen.insert(id).inserted else { return nil }
            let runID = item["runId"] as? String
            let delivery: T3Message.Delivery?
            switch item["inputIntent"] as? String {
            case "steer": delivery = .steered
            case "promoted_queued_to_steer": delivery = .steeredFromQueue
            case "queued_turn": delivery = .wasQueued
            default: delivery = nil
            }
            // T3 Code dates a user message by when it was sent and an assistant message by its last update.
            let dates = role == "user"
                ? [bodiesByID[id]?["createdAt"], item["startedAt"], item["updatedAt"]]
                : [bodiesByID[id]?["updatedAt"], item["completedAt"], item["updatedAt"]]
            let date = dates.lazy.compactMap { ($0 as? String).flatMap(Self.parseDate) }.first
            return T3Message(id: id, role: role, text: text, runId: runID, delivery: delivery, date: date)
        }
        let active = runs.filter { ["preparing", "starting", "running", "waiting"].contains($0["status"] as? String ?? "") }
            .max { ($0["ordinal"] as? Int ?? 0) < ($1["ordinal"] as? Int ?? 0) }
        let activeRunID = active?["id"] as? String
        let providerThreads = projection["providerThreads"] as? [[String: Any]] ?? []
        let providerThread = providerThreads.first { $0["id"] as? String == active?["providerThreadId"] as? String }
        let sessions = projection["providerSessions"] as? [[String: Any]] ?? []
        let session = sessions.first { $0["id"] as? String == providerThread?["providerSessionId"] as? String }
        let capabilities = session?["capabilities"] as? [String: Any]
        let turns = capabilities?["turns"] as? [String: Any]
        let canSteer = turns.map {
            $0["supportsActiveSteering"] as? Bool == true ||
            ($0["supportsInterrupt"] as? Bool == true && $0["supportsSteeringByInterruptRestart"] as? Bool == true)
        }
        let activeStatus = active?["status"] as? String
        let preparing = activeStatus == "preparing" || activeStatus == "starting"
        let providerTurns = projection["providerTurns"] as? [[String: Any]] ?? []
        let providerRunning = providerTurns.contains { turn in
            turn["status"] as? String == "running" && turn["runAttemptId"] as? String == active?["activeAttemptId"] as? String
        }
        let stopping = (projection["turnItems"] as? [[String: Any]] ?? items).contains { item in
            item["runId"] as? String == activeRunID && item["type"] as? String == "run_interrupt_request" && item["status"] as? String != "cancelled"
        }
        let canPromote = !stopping && (preparing && canSteer != false || activeStatus == "running" && providerRunning && canSteer == true)
        let queue = queuedRuns.sorted { left, right in
            let leftOrdinal = left["ordinal"] as? Int ?? 0
            let rightOrdinal = right["ordinal"] as? Int ?? 0
            return (left["queuePosition"] as? Int ?? leftOrdinal, leftOrdinal) < (right["queuePosition"] as? Int ?? rightOrdinal, rightOrdinal)
        }.compactMap { run -> QueuedMessage? in
            // Queued messages live in the projection's message bodies before they have a timeline item.
            guard let id = run["userMessageId"] as? String, let runID = run["id"] as? String else { return nil }
            let body = bodiesByID[id]
            guard body?["notification"] == nil, body?["delegatedCompletion"] == nil else { return nil }
            let attachments = (body?["attachments"] as? [[String: Any]] ?? []).compactMap { raw -> QueuedMessage.Attachment? in
                guard let attachmentID = raw["id"] as? String, let name = raw["name"] as? String else { return nil }
                return QueuedMessage.Attachment(id: attachmentID, name: name, isImage: raw["type"] as? String == "image")
            }
            let steering = run["steerWhenReadyRunId"] is String
            let message = T3Message(id: id, role: "user", text: body?["text"] as? String ?? "", runId: runID,
                                    delivery: steering ? .steerPending : .queued)
            let sendNow = !steering && (activeRunID == nil || canPromote && run["freshContext"] as? Bool != true)
            let context = body?["context"] as? [String: Any]
            return QueuedMessage(message: message, attachments: attachments, canSendNow: sendNow, canEdit: body != nil && context?["guest"] == nil)
        }
        return ThreadTimeline(
            messages: Array(messages.suffix(50)), queue: queue, activeRunID: activeRunID,
            hasQueuedRuns: !queuedRuns.isEmpty, canSteer: canSteer ?? true
        )
    }

    /// Uploads each attachment. Returns the message's attachment list, and the context records
    /// that tie references in the text to the uploads, when the text has any.
    private func upload(_ attachments: [OutgoingAttachment]) async throws -> (attachments: [[String: Any]], context: [String: Any]?) {
        let origin = try serverOrigin()
        var result: [[String: Any]] = []
        var records: [[String: Any]] = []
        for attachment in attachments {
            let type = attachment.isImage ? "image" : "file"
            let name = String(attachment.name.prefix(255))
            let mimeType = String(attachment.mimeType.prefix(100))
            let minted = try await checkConnectionBeforeDispatch {
                try await call("attachments.createUploadUrl", payload: [
                    "type": type, "name": name, "mimeType": mimeType, "sizeBytes": attachment.data.count,
                ])
            }
            guard let minted = minted as? [String: Any],
                  let attachmentId = minted["attachmentId"] as? String,
                  let relativeURL = minted["relativeUrl"] as? String,
                  let url = URL(string: relativeURL, relativeTo: origin) else {
                throw T3ServerError.rpc("T3 Code didn't accept \"\(name)\".")
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 120
            request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            let (_, response) = try await checkConnectionBeforeDispatch {
                try await URLSession.shared.upload(for: request, from: attachment.data)
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(status) else {
                throw T3ServerError.rpc("Uploading \"\(name)\" failed (\(status)).")
            }
            result.append(["type": type, "id": attachmentId, "name": name, "mimeType": mimeType, "sizeBytes": attachment.data.count])
            if let contextId = attachment.contextId {
                records.append([
                    "version": 1, "contextId": contextId, "label": attachment.label, "kind": type,
                    "attachmentId": attachmentId, "name": name, "mimeType": mimeType, "sizeBytes": attachment.data.count,
                ])
            }
        }
        return (result, records.isEmpty ? nil : ["version": 1, "records": records])
    }

    /// T3 Code's projects, most recently used first, for the project picker.
    func projects() async throws -> [QuickChatProject] {
        try await liveProjects()
            .filter { $0["archivedAt"] is NSNull || $0["archivedAt"] == nil }
            .sorted { a, b in
                // Pinned projects first, then the most recently used.
                let pinnedA = a["pinnedAt"] is String, pinnedB = b["pinnedAt"] is String
                if pinnedA != pinnedB { return pinnedA }
                return (a["updatedAt"] as? String ?? "") > (b["updatedAt"] as? String ?? "")
            }
            .compactMap { project in
                guard let root = project["workspaceRoot"] as? String, !root.isEmpty else { return nil }
                let title = (project["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return QuickChatProject(name: title ?? (root as NSString).lastPathComponent, path: root)
            }
    }

    private func liveProjects() async throws -> [[String: Any]] {
        let origin = try serverOrigin()
        var request = URLRequest(url: origin.appendingPathComponent("api/projects"))
        request.timeoutInterval = 8
        request.setValue("Bearer \(try bearerToken())", forHTTPHeaderField: "Authorization")
        request.setValue("2", forHTTPHeaderField: "x-t3-orchestration-protocol")
        let (data, _) = try await requestData(request)
        let projects = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["projects"] as? [[String: Any]] ?? []
        return projects.filter { $0["deletedAt"] is NSNull || $0["deletedAt"] == nil }
    }

    /// The T3 Code project a path belongs to. Also accepts a project id.
    private func projectId(for target: String) async throws -> String {
        let live = try await liveProjects()
        if let match = live.first(where: { $0["id"] as? String == target }), let id = match["id"] as? String { return id }

        let path = URL(fileURLWithPath: (target as NSString).expandingTildeInPath).standardizedFileURL.path
        let candidates = live.compactMap { project -> (id: String, root: String)? in
            guard let id = project["id"] as? String, let root = project["workspaceRoot"] as? String else { return nil }
            let standardized = URL(fileURLWithPath: root).standardizedFileURL.path
            return path == standardized || path.hasPrefix(standardized + "/") ? (id, standardized) : nil
        }
        guard let best = candidates.max(by: { $0.root.count < $1.root.count }) else {
            throw T3ServerError.rpc("\(target) isn't inside a T3 Code project.")
        }
        return best.id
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
        let (data, response) = try await requestData(ticketRequest)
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

    /// These HTTP requests happen before the message RPC is sent.
    private func requestData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await checkConnectionBeforeDispatch { try await URLSession.shared.data(for: request) }
    }

    private func checkConnectionBeforeDispatch<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
            throw T3ServerError.notRunning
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
                "--scope", "orchestration:read", "--scope", "orchestration:operate", "--scope", "settings:write",
                "--scope", "filesystem:read",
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
