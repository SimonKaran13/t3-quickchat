import AppKit
import Combine
import Foundation
import SwiftUI

enum Motion {
    /// Things popping in: the bar, the model picker, buttons.
    static let pop = Animation.spring(response: 0.22, dampingFraction: 0.8)
    /// Size changes: the card growing into a chat, new messages.
    static let layout = Animation.spring(response: 0.3, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.1)
    static let out = Animation.easeIn(duration: 0.09)
    static let outDuration = 0.1
}

enum T3App {
    static func url(named name: String) -> URL? {
        ["/Applications", ("~/Applications" as NSString).expandingTildeInPath]
            .map { URL(fileURLWithPath: "\($0)/\(name).app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func launch(named name: String) {
        guard let url = url(named: name) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

@MainActor
final class ChatStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case sending
        case working
        case needsInput
        case failed(String)
    }

    @Published var draft = ""
    @Published private(set) var messages: [T3Message] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var threadTitle: String?
    @Published private(set) var threadLink: String?
    @Published var project: QuickChatProject
    @Published private(set) var config: QuickChatConfig
    @Published private(set) var workingSince: Date?

    // Composer selections for the next new thread.
    @Published private(set) var catalog = T3Catalog()
    @Published private(set) var modelKey: String?
    /// Options the user picked, per model: model key → option id → value. Kept across launches.
    @Published private(set) var picks: [String: [String: T3OptionValue]] = [:]
    /// A problem to show in the model picker, e.g. a favorite that didn't save.
    @Published var pickerNotice: String?

    // Files and images waiting in the composer, and the ones already sent, by message index.
    @Published private(set) var attachments: [ComposerAttachment] = []
    @Published private(set) var sentAttachments: [Int: [ComposerAttachment]] = [:]
    /// Model changes inside the thread, by the index of the message that made them:
    /// "Opus 5.5 High → Fable 5.2 Medium".
    @Published private(set) var modelSwitches: [Int: String] = [:]
    /// Why something couldn't be attached.
    @Published var attachmentNotice: String?
    /// Set by the composer: puts inline chips for these attachments at its cursor.
    var insertChips: (([ComposerAttachment]) -> Void)?
    @Published var useWorktree = false
    @Published var baseBranch: String?
    @Published private(set) var currentBranch: String?
    @Published private(set) var branches: [String] = []
    @Published var modelPickerOpen = false
    /// Drives the show/hide animation; the panel itself is ordered in and out around it.
    @Published var presented = false
    let machineName = Host.current().localizedName ?? "This Mac"

    /// Bumped whenever the panel opens so the view can focus the composer.
    let focusRequests = PassthroughSubject<Void, Never>()

    private var client: T3Client
    private(set) var server: T3Server
    private var catalogFetchedAt = Date.distantPast
    private var catalogLoading = false
    private var threadId: String?
    /// The provider the thread runs on. A thread can change model, but not provider.
    @Published private(set) var threadDriver: String?
    /// The model and options the thread last ran with, to spot a change before a follow-up.
    private var sentSelection: String?
    private var sentSelectionLabel: String?
    private var latestRunId: String?
    private var pendingUserText: String?
    private var pollTask: Task<Void, Never>?

    init(config: QuickChatConfig) {
        self.config = config
        client = T3Client(path: config.t3Path)
        server = T3Server(cliPath: config.t3Path)
        project = config.projects[0]
        modelKey = UserDefaults.standard.string(forKey: Self.modelKeyDefault)
        if let data = UserDefaults.standard.data(forKey: Self.picksDefault),
           let saved = try? JSONDecoder().decode([String: [String: T3OptionValue]].self, from: data) {
            picks = saved
        }
        // What T3 Code keeps on disk paints the first frame; the live catalog replaces it.
        catalog = T3Catalog.fromFiles()
        resolveSelection(final: false)
        refreshCatalog(force: true)
        refreshBranches()
    }

    // MARK: - Models and options

    private static let modelKeyDefault = "selectedModelKey"
    private static let picksDefault = "modelOptionPicks"

    var model: T3Model? { catalog.model(key: modelKey) }

    /// Fetches models, their options and favorites from the running T3 Code server.
    func refreshCatalog(force: Bool = false) {
        guard !catalogLoading, force || Date().timeIntervalSince(catalogFetchedAt) > 15 else { return }
        catalogLoading = true
        let server = server
        Task {
            defer { catalogLoading = false }
            do {
                let fresh = try await server.catalog()
                catalogFetchedAt = Date()
                if fresh != catalog { catalog = fresh }
                resolveSelection(final: true)
            } catch {
                NSLog("t3-quickchat: couldn't read models from T3 Code: \(error.localizedDescription)")
                if catalog.providers.isEmpty { catalog = T3Catalog.fromFiles() }
                resolveSelection(final: false)
            }
        }
    }

    /// Keeps the selection on a model that exists. Only a live catalog is trusted to drop one.
    private func resolveSelection(final: Bool) {
        if catalog.model(key: modelKey) != nil { return }
        if modelKey != nil, !final { return }
        if let provider = config.provider, let slug = config.model,
           let configured = catalog.model(key: T3Model.key(provider, slug)) {
            modelKey = configured.id
        } else {
            modelKey = catalog.defaultModel?.id
        }
    }

    func select(model choice: T3Model) {
        modelKey = choice.id
        UserDefaults.standard.set(choice.id, forKey: Self.modelKeyDefault)
    }

    /// What was explicitly chosen for a model. T3 Code's default model starts with its saved options.
    private func explicitOptions(for model: T3Model) -> [String: T3OptionValue] {
        picks[model.id] ?? (model.id == catalog.defaultModelKey ? catalog.defaultOptions : [:])
    }

    /// The value in effect for an option: the pick if it's still offered, else the model's default.
    func value(of descriptor: T3OptionDescriptor, for model: T3Model) -> T3OptionValue? {
        if let pick = explicitOptions(for: model)[descriptor.id], descriptor.accepts(pick) { return pick }
        return descriptor.defaultValue
    }

    func setOption(_ descriptor: T3OptionDescriptor, to value: T3OptionValue) {
        guard let model else { return }
        var current = explicitOptions(for: model)
        current[descriptor.id] = value
        picks[model.id] = current
        if let data = try? JSONEncoder().encode(picks) { UserDefaults.standard.set(data, forKey: Self.picksDefault) }
    }

    /// The `--option` pairs for a new thread: explicit picks the model still offers.
    private func startOptions(for model: T3Model) -> [(id: String, value: T3OptionValue)] {
        let explicit = explicitOptions(for: model)
        return model.descriptors.compactMap { descriptor in
            guard let pick = explicit[descriptor.id], descriptor.accepts(pick) else { return nil }
            // OpenCode's "Default" variant means sending none.
            if descriptor.id == "variant", pick == .string("t3:default") { return nil }
            return (descriptor.id, pick)
        }
    }

    func isFavorite(_ model: T3Model) -> Bool { catalog.favoriteKeys.contains(model.id) }

    /// Stars or unstars a model in T3 Code itself, so the app shows the same favorites.
    func toggleFavorite(_ model: T3Model) {
        let favorite = !isFavorite(model)
        let before = catalog.favorites
        if favorite {
            catalog.favorites.append(T3Favorite(provider: model.instanceId, model: model.slug))
        } else {
            catalog.favorites.removeAll { $0.key == model.id }
        }
        pickerNotice = nil
        let server = server
        Task {
            do {
                catalog.favorites = try await server.setFavorite(provider: model.instanceId, model: model.slug, favorite: favorite)
            } catch {
                catalog.favorites = before
                pickerNotice = "Favorite not saved. \(error.localizedDescription)"
            }
        }
    }

    /// The selection in words, as the model pill reads: "Opus 5.5 High Fast".
    var selectionLabel: String? {
        guard let model else { return nil }
        return ([model.triggerName, effortLabel, speedLabel, ultracodeOn ? "Ultracode" : nil] as [String?])
            .compactMap { $0 }.joined(separator: " ")
    }

    // What the model pill shows after the name.

    var effortLabel: String? {
        guard let model, let reasoning = model.reasoning, let value = value(of: reasoning, for: model) else { return nil }
        switch value {
        case let .string(id): return reasoning.choices.first { $0.id == id }?.label
        case let .bool(on): return on ? reasoning.label : nil
        }
    }

    /// "Fast" or "Ultrafast" when a speed option is on.
    var speedLabel: String? {
        guard let model else { return nil }
        if let tier = model.serviceTier, case let .string(id)? = value(of: tier, for: model),
           let label = tier.choices.first(where: { $0.id == id })?.label, label == "Fast" || label == "Ultrafast" {
            return label
        }
        if let fast = model.fastMode, value(of: fast, for: model) == .bool(true) { return "Fast" }
        return nil
    }

    var ultracodeOn: Bool {
        guard let model, let ultracode = model.ultracode else { return false }
        return value(of: ultracode, for: model) == .bool(true)
    }

    func select(project choice: QuickChatProject) {
        project = choice
        refreshBranches()
    }

    func refreshBranches() {
        let path = project.cliTarget
        Task.detached {
            let current = GitInfo.currentBranch(at: path)
            let recent = GitInfo.recentBranches(at: path)
            await MainActor.run {
                self.currentBranch = current
                self.branches = recent
                if self.baseBranch == nil || !recent.contains(self.baseBranch!) { self.baseBranch = current ?? recent.first }
            }
        }
    }

    var isGitProject: Bool { currentBranch != nil || !branches.isEmpty }

    var hasConversation: Bool { threadId != nil || !messages.isEmpty || phase != .idle }

    var isBusy: Bool { phase == .sending || phase == .working }

    func apply(config: QuickChatConfig) {
        self.config = config
        client = T3Client(path: config.t3Path)
        server = T3Server(cliPath: config.t3Path)
        if !config.projects.contains(project) { select(project: config.projects[0]) }
        refreshCatalog(force: true)
    }

    // MARK: - Attachments

    func attach(urls: [URL]) {
        attach(urls.map { url in Result { try ComposerAttachment(fileURL: url) } })
    }

    func attach(imageData: Data) {
        attach([Result { try ComposerAttachment(imageData: imageData) }])
    }

    /// Takes files or an image from a pasteboard. False when it holds text to paste normally.
    func attach(from pasteboard: NSPasteboard) -> Bool {
        do {
            guard let found = try ComposerAttachment.fromPasteboard(pasteboard) else { return false }
            attach(found.map { .success($0) })
        } catch {
            attachmentNotice = error.localizedDescription
        }
        return true
    }

    private func attach(_ results: [Result<ComposerAttachment, Error>]) {
        var added: [ComposerAttachment] = []
        var problem: String?
        for result in results {
            switch result {
            case let .success(attachment): added.append(attachment)
            case let .failure(error): problem = problem ?? error.localizedDescription
            }
        }
        let room = ComposerAttachment.maxCount - attachments.count
        if added.count > room {
            added = Array(added.prefix(max(room, 0)))
            problem = problem ?? "A message takes up to \(ComposerAttachment.maxCount) attachments."
        }
        // As in T3 Code: a file goes into the text as a chip where the cursor is. An image
        // shows as a thumbnail, and also gets a chip when it lands in text already written.
        let hasText = !ContextReference.stripped(draft).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let inline = added.filter { !$0.isImage || hasText }
        withAnimation(Motion.layout) {
            attachments += added
            attachmentNotice = problem
        }
        if !inline.isEmpty {
            if let insertChips {
                insertChips(inline)
            } else {
                // No composer on screen yet: put the references at the end of the draft.
                let separator = draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") ? "" : " "
                draft += separator + inline.map(\.markup).joined(separator: " ") + " "
            }
        }
        focusRequests.send()
    }

    func removeAttachment(_ id: UUID) {
        guard let attachment = attachments.first(where: { $0.id == id }) else { return }
        withAnimation(Motion.layout) {
            attachments.removeAll { $0.id == id }
            attachmentNotice = nil
        }
        draft = ContextReference.removing(contextId: attachment.contextId, from: draft)
    }

    /// The composer's text changed. A file lives only as its chip, so deleting the chip
    /// removes the file; images stay until their thumbnail is removed.
    func draftEdited(_ text: String) {
        if draft != text { draft = text }
        let referenced = ContextReference.contextIds(in: text)
        if attachments.contains(where: { !$0.isImage && !referenced.contains($0.contextId) }) {
            withAnimation(Motion.layout) {
                attachments.removeAll { !$0.isImage && !referenced.contains($0.contextId) }
            }
        }
    }

    // MARK: - Sending

    var canSubmit: Bool {
        phase != .sending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSubmit else { return }
        let files = attachments
        let wasBusy = phase == .working
        if threadDriver == nil { threadDriver = model?.driver }
        let selection = model.map { T3Server.ModelSelection(instanceId: $0.instanceId, model: $0.slug, options: startOptions(for: $0)) }
        // A follow-up after the model or its options changed switches the thread over.
        let switched = threadId != nil && selection != nil && selection?.signature != sentSelection
        let label = selectionLabel
        draft = ""
        pendingUserText = text
        withAnimation(Motion.layout) {
            attachments = []
            attachmentNotice = nil
            let images = files.filter(\.isImage)
            if !images.isEmpty { sentAttachments[messages.count] = images }
            if switched, let before = sentSelectionLabel, let label, before != label {
                modelSwitches[messages.count] = "\(before) → \(label)"
            }
            messages.append(T3Message(id: "m\(messages.count)", role: "user", text: text, runId: nil))
            phase = .sending
        }

        Task {
            do {
                let expectation: RunExpectation
                if files.isEmpty, !switched {
                    expectation = .run(try await sendWithCLI(text))
                } else {
                    // The CLI can't carry attachments or a model change; these go through the server's RPC.
                    expectation = .newerThan(latestRunId)
                    let referenced = ContextReference.contextIds(in: text)
                    let outgoing = files.map { $0.outgoing(inline: referenced.contains($0.contextId)) }
                    try await sendOverRPC(text, files: outgoing, selection: selection, switched: switched, queue: wasBusy)
                }
                sentSelection = selection?.signature
                sentSelectionLabel = label
                phase = .working
                workingSince = Date()
                startPolling(expecting: expectation)
            } catch {
                phase = .failed(error.localizedDescription)
                // Hand the message back so the attachments aren't lost with the failed send.
                if !files.isEmpty, attachments.isEmpty, draft.isEmpty {
                    attachments = files
                    draft = text
                }
            }
        }
    }

    /// Returns the run id of the turn the message starts.
    private func sendWithCLI(_ text: String) async throws -> String? {
        if let threadId { return try await client.send(threadId: threadId, message: text) }
        var options = T3Client.StartOptions()
        if let model {
            options.provider = model.instanceId
            options.model = model.slug
            options.options = startOptions(for: model).map { ($0.id, $0.value.cliValue) }
        }
        if useWorktree, currentBranch != nil || baseBranch != nil {
            options.worktreeBase = baseBranch ?? currentBranch
        }
        let launch = try await client.startThread(project: project, message: text, options: options)
        threadId = launch.threadId
        threadLink = launch.link
        threadTitle = launch.title
        return launch.runId
    }

    private func sendOverRPC(
        _ text: String,
        files: [OutgoingAttachment],
        selection: T3Server.ModelSelection?,
        switched: Bool,
        queue: Bool
    ) async throws {
        if let threadId {
            try await server.sendMessage(threadId: threadId, text: text, attachments: files, model: switched ? selection : nil, queue: queue)
            return
        }
        guard let selection else { throw T3ServerError.rpc("Choose a model before sending attachments.") }
        let worktree = useWorktree ? (baseBranch ?? currentBranch) : nil
        threadId = try await server.launchThread(
            project: project.cliTarget,
            text: text,
            attachments: files,
            model: selection,
            runtimeMode: catalog.defaultRuntimeMode,
            worktreeBase: worktree
        )
    }

    func newChat() {
        pollTask?.cancel()
        pollTask = nil
        threadId = nil
        threadLink = nil
        threadTitle = nil
        pendingUserText = nil
        latestRunId = nil
        threadDriver = nil
        sentSelection = nil
        sentSelectionLabel = nil
        withAnimation(Motion.layout) {
            messages = []
            sentAttachments = [:]
            modelSwitches = [:]
            attachments = []
            attachmentNotice = nil
            phase = .idle
        }
        draft = ""
        workingSince = nil
        focusRequests.send()
    }

    /// Hands the thread to the desktop app, or just brings the app forward when there's no thread yet.
    func openInT3() {
        let appURL = T3App.url(named: config.t3AppName)
        guard let link = threadLink, let url = URL(string: link) else {
            T3App.launch(named: config.t3AppName)
            return
        }
        if let appURL {
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Polling

    private static let terminalStatuses: Set<String> = ["completed", "failed", "cancelled", "interrupted", "rolled_back", "idle"]

    /// How to tell that the thread's status describes the turn just sent.
    private enum RunExpectation {
        /// The CLI named the run. Nil means it didn't, so the first status is taken as ours.
        case run(String?)
        /// An RPC send doesn't name its run; ours is the first one after this.
        case newerThan(String?)
    }

    private func startPolling(expecting expectation: RunExpectation) {
        pollTask?.cancel()
        guard let threadId else { return }
        pollTask = Task { [weak self] in
            var consecutiveErrors = 0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let snapshot = try await self.client.show(threadId: threadId)
                    if Task.isCancelled { return }
                    consecutiveErrors = 0
                    if self.applySnapshot(snapshot, expecting: expectation) { return }
                } catch {
                    consecutiveErrors += 1
                    if consecutiveErrors >= 5 {
                        self.phase = .failed(error.localizedDescription)
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }

    /// Returns true when the run has settled and polling can stop.
    private func applySnapshot(_ snapshot: T3ThreadSnapshot, expecting expectation: RunExpectation) -> Bool {
        if let title = snapshot.title, !title.isEmpty { threadTitle = title }
        if let link = snapshot.link { threadLink = link }

        // A user message can be attachments alone, so its empty text still counts.
        var visible = snapshot.messages.filter { $0.role != "system" && (!$0.text.isEmpty || $0.role == "user") }
        if let pending = pendingUserText {
            if visible.contains(where: { $0.role == "user" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == pending }) {
                pendingUserText = nil
            } else {
                visible.append(T3Message(id: "pending", role: "user", text: pending, runId: nil))
            }
        }
        // Ids follow position so a message keeps its identity (and doesn't re-animate)
        // when the server's copy replaces the local one.
        visible = visible.enumerated().map { T3Message(id: "m\($0.offset)", role: $0.element.role, text: $0.element.text, runId: $0.element.runId) }
        if visible != messages {
            withAnimation(Motion.layout) { messages = visible }
        }

        // Until the server reports our run as the latest one, the thread's status
        // still describes the previous turn.
        let isOurRun: Bool
        switch expectation {
        case let .run(id): isOurRun = id == nil || snapshot.latestRunId == id
        case let .newerThan(previous): isOurRun = snapshot.latestRunId != nil && snapshot.latestRunId != previous
        }
        guard isOurRun else { return false }
        latestRunId = snapshot.latestRunId

        if snapshot.status == "waiting" || snapshot.pendingRequestCount > 0 {
            phase = .needsInput
            workingSince = nil
            return true
        }
        if Self.terminalStatuses.contains(snapshot.status) {
            switch snapshot.status {
            case "completed", "idle":
                phase = .idle
            default:
                phase = .failed(snapshot.error ?? "The run ended with status \"\(snapshot.status)\".")
            }
            workingSince = nil
            return true
        }
        phase = .working
        return false
    }
}
