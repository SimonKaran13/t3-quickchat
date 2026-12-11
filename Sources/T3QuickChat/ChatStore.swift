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

    /// True when T3 Code's server is up: its runtime file names a live process.
    static var serverIsRunning: Bool {
        let url = T3Server.dataDirectory.appendingPathComponent("userdata/server-runtime.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = json["pid"] as? Int else { return false }
        return kill(pid_t(pid), 0) == 0 || errno == EPERM
    }

    /// Starts T3 Code behind other windows when its server isn't up, and waits for the server.
    /// False when the app isn't installed or the server didn't come up within `timeout` seconds.
    static func startServer(named name: String, timeout: TimeInterval = 45) async -> Bool {
        if serverIsRunning { return true }
        guard let url = url(named: name) else { return false }
        if !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path }) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.hides = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if serverIsRunning { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return serverIsRunning
    }
}

struct T3ComposerPreferences: Equatable {
    enum SendShortcut: String {
        case enter
        case command = "mod-enter"
        case commandForMultiline = "mod-enter-multiline"
    }

    let followUp: T3Server.DispatchMode
    let sendShortcut: SendShortcut

    static func load() -> Self {
        let url = T3Server.dataDirectory.appendingPathComponent("userdata/client-settings.json")
        let settings = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return Self(
            followUp: settings?["followUpBehavior"] as? String == "queue" ? .queue : .steer,
            sendShortcut: SendShortcut(rawValue: settings?["sendShortcut"] as? String ?? "") ?? .enter
        )
    }

    func sendModifiers(for draft: String) -> NSEvent.ModifierFlags {
        let multiline = draft.contains(where: \.isNewline)
        return sendShortcut == .command || (sendShortcut == .commandForMultiline && multiline) ? .command : []
    }

    func alternateModifiers(for draft: String) -> NSEvent.ModifierFlags {
        sendModifiers(for: draft).isEmpty ? .command : [.command, .shift]
    }
}

@MainActor
final class ChatStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case sending
        case working
        case queued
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
    /// T3 Code's own projects, offered after the ones the config lists.
    @Published private(set) var serverProjects: [QuickChatProject] = []
    @Published private(set) var workingSince: Date?

    // Composer selections for the next new thread.
    @Published private(set) var catalog = T3Catalog()
    @Published private(set) var modelKey: String?
    /// Options the user picked, per model: model key → option id → value. Kept across launches.
    @Published private(set) var picks: [String: [String: T3OptionValue]] = [:]
    /// A problem to show in the model picker, e.g. a favorite that didn't save.
    @Published var pickerNotice: String?

    // Files and images waiting in the composer, and the ones already sent, by message ID.
    @Published private(set) var attachments: [ComposerAttachment] = []
    @Published private(set) var sentAttachments: [String: [ComposerAttachment]] = [:]
    /// Model changes inside the thread, by the ID of the message that made them:
    /// "Opus 5.5 High → Fable 5.2 Medium".
    @Published private(set) var modelSwitches: [String: String] = [:]
    @Published private(set) var composerPreferences = T3ComposerPreferences.load()
    @Published private(set) var canSteer = true
    @Published private var serverQueue: [T3Server.QueuedMessage] = []
    @Published private(set) var queueActionNotice: String?
    @Published private(set) var isUpdatingQueue = false
    @Published private var queueEdit: QueueEdit?
    private var activeRunID: String?
    private var queueTask: Task<Void, Never>?

    private struct QueueEdit {
        let item: T3Server.QueuedMessage
        let originalDraft: String
        let originalAttachments: [ComposerAttachment]
        let originalAttachmentNotice: String?
        let originalFreshSession: Bool
    }
    /// Why something couldn't be attached.
    @Published var attachmentNotice: String?
    /// Set by the composer: puts inline chips for these attachments at its cursor.
    var insertChips: (([ComposerAttachment]) -> Void)?

    // The suggestion menu for "/" commands, "$" skills and "@" files.
    @Published private(set) var commandTrigger: ComposerTrigger?
    @Published private(set) var commandItems: [CommandItem] = []
    @Published var commandHighlight = 0
    @Published private(set) var commandSearching = false
    /// `/clear` was picked: the next message starts a fresh session in this thread.
    @Published var freshSessionArmed = false
    /// Set by the composer: replaces the trigger text with what was picked.
    var applyCommand: ((CommandInsertion) -> Void)?
    private var pathSearch: Task<Void, Never>?
    private var scannedWorkspaces: Set<String> = []
    /// T3 Code's "show skills in the slash menu" setting.
    private let showSkillsInSlashMenu: Bool = {
        let url = T3Server.dataDirectory.appendingPathComponent("userdata/client-settings.json")
        let settings = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return settings?["showSkillsInSlashMenu"] as? Bool ?? true
    }()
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
    /// True while a send waits for T3 Code to start.
    @Published private(set) var startingT3 = false
    private var serverStart: Task<Bool, Never>?
    private var threadId: String?
    /// The provider the thread runs on. A thread can change model, but not provider.
    @Published private(set) var threadDriver: String?
    /// The model and options the thread last ran with, to spot a change before a follow-up.
    private var sentSelection: String?
    private var sentSelectionLabel: String?
    private var latestRunId: String?
    private var pendingMessages: [T3Message] = []
    private var cliMessageIDs: [String: String] = [:]
    /// Keep confirmed queue history when a later projection no longer includes those rows.
    private var queueHistory: [String: T3Message.Delivery] = [:]
    @Published private var failedSends: [String: Submission] = [:]
    private var sendTask: Task<Void, Never>?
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
        let preferences = T3ComposerPreferences.load()
        if preferences != composerPreferences { composerPreferences = preferences }
        guard !catalogLoading, force || Date().timeIntervalSince(catalogFetchedAt) > 15 else { return }
        catalogLoading = true
        let server = server
        Task {
            defer { catalogLoading = false }
            do {
                let fresh = try await server.catalog()
                catalogFetchedAt = Date()
                if let found = try? await server.projects(), found != serverProjects { serverProjects = found }
                if fresh != catalog { catalog = fresh }
                resolveSelection(final: true)
            } catch {
                NSLog("t3-quickchat: couldn't read models from T3 Code: \(error.localizedDescription)")
                if catalog.providers.isEmpty { catalog = T3Catalog.fromFiles() }
                resolveSelection(final: false)
            }
        }
    }

    /// Starts T3 Code when its server isn't up, so the bar works without opening the app first.
    /// Opening the bar calls this to get a head start; a send waits on the returned task.
    @discardableResult
    func startT3IfNeeded() -> Task<Bool, Never>? {
        if let serverStart { return serverStart }
        guard !T3App.serverIsRunning else { return nil }
        let name = config.t3AppName
        let task = Task { () -> Bool in
            let started = await T3App.startServer(named: name)
            serverStart = nil
            if started { refreshCatalog(force: true) }
            return started
        }
        serverStart = task
        return task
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

    /// The config's projects, then every T3 Code project it doesn't already list.
    var projects: [QuickChatProject] {
        func folder(_ project: QuickChatProject) -> String { URL(fileURLWithPath: project.cliTarget).standardizedFileURL.path }
        let listed = Set(config.projects.map(folder))
        return config.projects + serverProjects.filter { !listed.contains(folder($0)) }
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

    var isBusy: Bool { phase == .sending || phase == .working || phase == .queued }

    func apply(config: QuickChatConfig) {
        self.config = config
        client = T3Client(path: config.t3Path)
        server = T3Server(cliPath: config.t3Path)
        if !projects.contains(project) { select(project: config.projects[0]) }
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
        if queueEdit != nil {
            attachmentNotice = "Finish editing to attach files to your draft."
            return
        }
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

    private struct Submission {
        let id = UUID().uuidString.lowercased()
        let text: String
        let files: [ComposerAttachment]
        let project: QuickChatProject
        let worktreeBase: String?
        let runtimeMode: String
        let selection: T3Server.ModelSelection?
        let selectionLabel: String?
        let fresh: Bool
        let mode: T3Server.DispatchMode
    }

    var canSubmit: Bool {
        phase != .sending && !isUpdatingQueue && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    var queuedMessages: [T3Server.QueuedMessage] {
        let confirmed = Set(serverQueue.map(\.id))
        return serverQueue + messages.filter { $0.delivery == .queueing && !confirmed.contains($0.id) }.map {
            T3Server.QueuedMessage(message: $0, attachments: [], canSendNow: false, canEdit: false)
        }
    }

    var canUpdateQueue: Bool { !isUpdatingQueue && phase != .sending }
    var editingQueuedMessageID: String? { queueEdit?.item.id }

    @discardableResult
    func editQueued(_ item: T3Server.QueuedMessage) -> Bool {
        guard canUpdateQueue, queueEdit == nil, item.canEdit,
              let current = serverQueue.first(where: { $0.id == item.id }) else { return false }
        queueEdit = QueueEdit(item: current, originalDraft: draft, originalAttachments: attachments,
                              originalAttachmentNotice: attachmentNotice, originalFreshSession: freshSessionArmed)
        draft = current.message.text
        attachments = []
        attachmentNotice = nil
        freshSessionArmed = false
        queueActionNotice = nil
        setTrigger(nil)
        modelPickerOpen = false
        focusRequests.send()
        return true
    }

    func editLastQueued() -> Bool {
        guard let last = serverQueue.last else { return false }
        return editQueued(last)
    }

    func cancelQueueEdit() {
        guard !isUpdatingQueue else { return }
        restoreDraftAfterQueueEdit()
    }

    private func restoreDraftAfterQueueEdit() {
        guard let edit = queueEdit else { return }
        queueEdit = nil
        draft = edit.originalDraft
        attachments = edit.originalAttachments
        attachmentNotice = edit.originalAttachmentNotice
        freshSessionArmed = edit.originalFreshSession
        queueActionNotice = nil
        setTrigger(nil)
        focusRequests.send()
    }

    func sendFirstQueued() -> Bool {
        guard let item = serverQueue.first, item.canSendNow, canUpdateQueue, queueEdit == nil else { return false }
        updateQueue(item, action: .sendNow(targetRunID: activeRunID))
        return true
    }

    func sendQueuedNow(_ item: T3Server.QueuedMessage) {
        guard item.canSendNow, editingQueuedMessageID != item.id else { return }
        updateQueue(item, action: .sendNow(targetRunID: activeRunID))
    }

    func removeQueued(_ item: T3Server.QueuedMessage) {
        guard editingQueuedMessageID != item.id else { return }
        updateQueue(item, action: .remove)
    }

    private func updateQueue(_ item: T3Server.QueuedMessage, action: T3Server.QueueAction) {
        guard canUpdateQueue, let threadId, let runId = item.message.runId else { return }
        guard serverQueue.contains(where: { $0.id == item.id }) else {
            queueActionNotice = "This message has already left the queue."
            return
        }
        queueActionNotice = nil
        isUpdatingQueue = true
        queueTask = Task {
            do {
                try await server.updateQueuedRun(threadId: threadId, runId: runId, action: action)
                guard !Task.isCancelled else { return }
                if let timeline = try? await server.threadTimeline(threadId: threadId), !Task.isCancelled {
                    serverQueue = timeline.queue
                    activeRunID = timeline.activeRunID
                }
                guard !Task.isCancelled else { return }
                if case .edit = action { restoreDraftAfterQueueEdit() }
                startPolling(expecting: .thread)
            } catch {
                guard !Task.isCancelled else { return }
                queueActionNotice = error.localizedDescription
            }
            isUpdatingQueue = false
            queueTask = nil
        }
    }

    func hasFailedSend(_ messageID: String) -> Bool { failedSends[messageID] != nil }

    var showsFollowUpActions: Bool { threadId != nil && (phase == .working || phase == .needsInput) }

    var canSteerDraft: Bool { canSteer && !freshSessionArmed }

    func dispatchMode(alternate: Bool = false) -> T3Server.DispatchMode {
        guard showsFollowUpActions else { return .send }
        guard canSteerDraft else { return .queue }
        return (composerPreferences.followUp == .queue) != alternate ? .queue : .steer
    }

    func resend(_ messageID: String) {
        guard let failedSend = failedSends[messageID], canUpdateQueue, queueEdit == nil else { return }
        send(failedSend)
    }

    func submit() {
        submit(mode: dispatchMode())
    }

    func submit(mode: T3Server.DispatchMode) {
        guard canSubmit else { return }
        if let edit = queueEdit {
            updateQueue(edit.item, action: .edit(draft.trimmingCharacters(in: .whitespacesAndNewlines)))
            return
        }
        if threadDriver == nil { threadDriver = model?.driver }
        let selection = model.map { T3Server.ModelSelection(instanceId: $0.instanceId, model: $0.slug, options: startOptions(for: $0)) }
        let submission = Submission(
            text: draft.trimmingCharacters(in: .whitespacesAndNewlines),
            files: attachments,
            project: project,
            worktreeBase: useWorktree ? (baseBranch ?? currentBranch) : nil,
            runtimeMode: catalog.defaultRuntimeMode,
            selection: selection,
            selectionLabel: selectionLabel,
            fresh: freshSessionArmed && threadId != nil,
            mode: mode
        )
        freshSessionArmed = false
        setTrigger(nil)
        draft = ""
        withAnimation(Motion.layout) {
            attachments = []
            attachmentNotice = nil
            let images = submission.files.filter(\.isImage)
            if !images.isEmpty { sentAttachments[submission.id] = images }
            messages.append(T3Message(id: submission.id, role: "user", text: submission.text, runId: nil, date: Date()))
        }
        send(submission)
    }

    private func send(_ submission: Submission) {
        // A later send may have changed the thread's model since an offline attempt.
        let switched = threadId != nil && submission.selection != nil && submission.selection?.signature != sentSelection
        withAnimation(Motion.layout) {
            failedSends.removeValue(forKey: submission.id)
            modelSwitches[submission.id] = nil
            if switched, let before = sentSelectionLabel, let label = submission.selectionLabel, before != label {
                modelSwitches[submission.id] = "\(before) → \(label)"
            }
            if let index = messages.firstIndex(where: { $0.id == submission.id }), submission.mode != .send {
                messages[index].delivery = submission.mode == .queue ? .queueing : .checking
            }
            phase = .sending
        }

        sendTask = Task {
            defer { if !Task.isCancelled { sendTask = nil } }
            guard !Task.isCancelled else { return }
            do {
                if let start = startT3IfNeeded() {
                    startingT3 = true
                    let started = await start.value
                    startingT3 = false
                    guard !Task.isCancelled else { return }
                    guard started else { throw T3ServerError.didNotStart }
                }
                let referenced = ContextReference.contextIds(in: submission.text)
                let outgoing = submission.files.map { $0.outgoing(inline: referenced.contains($0.contextId)) }
                let expectation: RunExpectation
                if let threadId {
                    expectation = .message(submission.id, previousRun: latestRunId)
                    try await server.sendMessage(
                        threadId: threadId, messageId: submission.id, text: submission.text, attachments: outgoing,
                        model: switched ? submission.selection : nil,
                        freshContext: submission.fresh, mode: submission.mode
                    )
                } else if let selection = submission.selection {
                    // Use the composer's RPC so T3 Code shows the message as yours.
                    let newThreadId = try await server.launchThread(
                        project: submission.project.cliTarget, messageId: submission.id, text: submission.text, attachments: outgoing,
                        model: selection, runtimeMode: submission.runtimeMode, worktreeBase: submission.worktreeBase
                    )
                    guard !Task.isCancelled else { return }
                    threadId = newThreadId
                    expectation = .message(submission.id, previousRun: nil)
                } else if outgoing.isEmpty {
                    // No model list from T3 Code, so the RPC can't name a model; the CLI uses the project's default.
                    let launch = try await client.startThread(
                        project: submission.project, message: submission.text, worktreeBase: submission.worktreeBase
                    )
                    guard !Task.isCancelled else { return }
                    threadId = launch.threadId
                    threadLink = launch.link
                    threadTitle = launch.title
                    expectation = .run(launch.runId)
                } else {
                    throw T3ServerError.rpc("Choose a model before sending attachments.")
                }
                guard !Task.isCancelled else { return }
                if let message = messages.first(where: { $0.id == submission.id }) { pendingMessages.append(message) }
                sentSelection = submission.selection?.signature
                sentSelectionLabel = submission.selectionLabel
                phase = .working
                workingSince = Date()
                startPolling(expecting: expectation)
            } catch {
                guard !Task.isCancelled else { return }
                if let index = messages.firstIndex(where: { $0.id == submission.id }) { messages[index].delivery = nil }
                // A lost response after dispatch could mean the message was delivered.
                if (error as? T3ServerError)?.isOffline == true {
                    pollTask?.cancel()
                    pollTask = nil
                    failedSends[submission.id] = submission
                }
                // Hand the message back so the attachments aren't lost with the failed send.
                if failedSends[submission.id] == nil, !submission.files.isEmpty, attachments.isEmpty, draft.isEmpty {
                    attachments = submission.files
                    draft = submission.text
                }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func newChat() {
        queueEdit = nil
        queueTask?.cancel()
        queueTask = nil
        isUpdatingQueue = false
        queueActionNotice = nil
        serverQueue = []
        activeRunID = nil
        sendTask?.cancel()
        sendTask = nil
        pollTask?.cancel()
        pollTask = nil
        threadId = nil
        threadLink = nil
        threadTitle = nil
        pendingMessages = []
        cliMessageIDs = [:]
        queueHistory = [:]
        failedSends = [:]
        latestRunId = nil
        threadDriver = nil
        freshSessionArmed = false
        canSteer = true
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

    // MARK: - Composer suggestions

    /// The project's folder, when the project is given as a path.
    var projectDirectory: String? {
        let path = URL(fileURLWithPath: (project.cliTarget as NSString).expandingTildeInPath).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? path : nil
    }

    private var commandProvider: T3Provider? { model.flatMap { catalog.provider($0.instanceId) } }

    /// Skills the user can start, by the selected model's provider in this project.
    private var invocableSkills: [T3Skill] {
        var seen: Set<String> = []
        return (commandProvider?.skills(in: projectDirectory) ?? []).filter {
            $0.userInvocable && seen.insert($0.name.lowercased()).inserted
        }
    }

    /// Lowercased names that show as skill chips in the text.
    var knownSkillNames: Set<String> { Set(invocableSkills.map { $0.name.lowercased() }) }

    /// The composer reports what the word before the cursor is asking for.
    func setTrigger(_ trigger: ComposerTrigger?) {
        guard queueEdit == nil || trigger == nil else { return }
        guard trigger != commandTrigger else { return }
        let wasPath = commandTrigger?.kind == .path
        commandTrigger = trigger
        commandHighlight = 0
        pathSearch?.cancel()
        guard let trigger else {
            commandItems = []
            commandSearching = false
            return
        }
        switch trigger.kind {
        case .slash:
            commandItems = slashItems(trigger)
            scanWorkspaceIfNeeded()
        case .skill:
            commandItems = skillItems(query: trigger.query)
            scanWorkspaceIfNeeded()
        case .path:
            if !wasPath { commandItems = [] } // keep the last results while the next search runs
            searchPaths(trigger.query)
        }
    }

    private func slashItems(_ trigger: ComposerTrigger) -> [CommandItem] {
        let inThread = threadId != nil
        let skills = showSkillsInSlashMenu ? invocableSkills : []
        let skillNames = Set(skills.map { $0.name.lowercased() })
        let freshAvailable = inThread && catalog.supportsFreshContext

        var builtIn = [CommandItem(id: "slash:model", kind: .model, label: "/model", detail: "Switch response model for this thread")]
        if freshAvailable, trigger.atStart {
            builtIn.append(CommandItem(id: "slash:clear", kind: .clear, label: "/clear", detail: "Start a fresh session; earlier messages stay visible"))
        }
        // Provider commands only work at the start of a message. T3's /clear stands in for the
        // provider's, and /compact needs a conversation to summarize.
        let commands: [CommandItem] = !trigger.atStart ? [] : (commandProvider?.slashCommands(in: projectDirectory) ?? [])
            .filter { !skillNames.contains($0.name.lowercased()) }
            .filter { ($0.name != "compact" || inThread) && ($0.name != "clear" || !freshAvailable) }
            .map { CommandItem(id: "command:\($0.name)", kind: .providerCommand(name: $0.name), label: "/\($0.name)", detail: $0.description ?? $0.hint ?? "Run provider command") }
        let skillItems = skills.map { skill in
            CommandItem(
                id: "skill:\(skill.name)", kind: .skill(name: skill.name, displayName: skill.displayName),
                label: "/skill:\(skill.name)", detail: skill.shortDescription ?? skill.description ?? skill.scope.map { "\($0) skill" } ?? ""
            )
        }

        let query = trigger.query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return builtIn + commands + skillItems }
        var ranked: [(score: Int, order: Int, name: String, item: CommandItem)] = []
        for item in builtIn + commands {
            if let score = CommandSearch.commandScore(name: String(item.label.dropFirst()), description: item.detail, query: query) {
                ranked.append((score, item.kind == .model || item.kind == .clear ? 0 : 1, item.label, item))
            }
        }
        // "skill" lists every skill; "skill:name" searches them.
        let skillQuery = query.hasPrefix("skill:") ? String(query.dropFirst("skill:".count)) : query
        for (item, skill) in zip(skillItems, skills) {
            let score: Int?
            if query == "skill" || skillQuery.isEmpty {
                score = 0
            } else {
                score = CommandSearch.skillScore(skill, query: skillQuery) ?? ("skill".hasPrefix(query) ? Int.max : nil)
            }
            if let score { ranked.append((score, 2, skill.name, item)) }
        }
        return ranked.sorted { ($0.score, $0.order, $0.name) < ($1.score, $1.order, $1.name) }.map(\.item)
    }

    private func skillItems(query: String) -> [CommandItem] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        let scored = invocableSkills.enumerated().compactMap { index, skill -> (Int, Int, T3Skill)? in
            if query.isEmpty { return (0, index, skill) }
            return CommandSearch.skillScore(skill, query: query).map { ($0, index, skill) }
        }
        return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { _, _, skill in
            CommandItem(
                id: "skill:\(skill.name)", kind: .skill(name: skill.name, displayName: skill.displayName),
                label: skill.displayName, detail: skill.shortDescription ?? skill.description ?? skill.scope.map { "\($0) skill" } ?? "Run provider skill"
            )
        }
    }

    private func searchPaths(_ query: String) {
        guard let cwd = projectDirectory else {
            commandItems = []
            commandSearching = false
            return
        }
        commandSearching = true
        let server = server
        let query = query.trimmingCharacters(in: .whitespaces)
        pathSearch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000) // let fast typing settle
            guard !Task.isCancelled else { return }
            let entries = (try? await server.searchEntries(cwd: cwd, query: query)) ?? []
            guard !Task.isCancelled, let self, self.commandTrigger?.kind == .path else { return }
            self.commandItems = entries.map { entry in
                let directory = (entry.path as NSString).deletingLastPathComponent
                return CommandItem(
                    id: "path:\(entry.path)", kind: .path(entry.path, isDirectory: entry.isDirectory),
                    label: (entry.path as NSString).lastPathComponent, detail: directory
                )
            }
            self.commandHighlight = min(self.commandHighlight, max(self.commandItems.count - 1, 0))
            self.commandSearching = false
        }
    }

    /// Has T3 Code look for the commands and skills this project's folder adds, once per folder.
    private func scanWorkspaceIfNeeded() {
        guard let cwd = projectDirectory, let provider = commandProvider, provider.workspaces[cwd] == nil else { return }
        let key = "\(provider.instanceId)|\(cwd)"
        guard scannedWorkspaces.insert(key).inserted else { return }
        commandSearching = true
        let server = server
        Task {
            defer { commandSearching = false }
            guard let providers = try? await server.scanWorkspace(instanceId: provider.instanceId, cwd: cwd), !providers.isEmpty else { return }
            catalog.providers = providers
            // Show what the scan found if the menu is still open.
            if let trigger = commandTrigger {
                switch trigger.kind {
                case .slash: commandItems = slashItems(trigger)
                case .skill: commandItems = skillItems(query: trigger.query)
                case .path: break
                }
            }
        }
    }

    func moveCommandHighlight(_ delta: Int) {
        guard !commandItems.isEmpty else { return }
        commandHighlight = min(max(commandHighlight + delta, 0), commandItems.count - 1)
    }

    var highlightedCommand: CommandItem? {
        commandItems.indices.contains(commandHighlight) ? commandItems[commandHighlight] : nil
    }

    func selectCommand(_ item: CommandItem) {
        switch item.kind {
        case .model:
            applyCommand?(.remove)
            withAnimation(Motion.pop) { modelPickerOpen = true }
        case .clear:
            applyCommand?(.remove)
            withAnimation(Motion.layout) { freshSessionArmed = true }
        case let .providerCommand(name):
            applyCommand?(.text("/\(name) "))
        case let .skill(name, displayName):
            applyCommand?(.skill(name: name, displayName: displayName))
        case let .path(path, isDirectory):
            applyCommand?(.mention(path: path, isDirectory: isDirectory))
        }
        setTrigger(nil)
    }

    // MARK: - Polling

    private static let terminalStatuses: Set<String> = ["completed", "failed", "cancelled", "interrupted", "rolled_back", "idle"]

    /// How to tell that the thread's status describes the turn just sent.
    private enum RunExpectation {
        /// The CLI named the run. Nil means it didn't, so the first status is taken as ours.
        case run(String?)
        /// An RPC send can steer the same run, so use the message ID to confirm it.
        case message(String, previousRun: String?)
        case thread

        var readsTimeline: Bool {
            if case .run = self { return false }
            return true
        }
    }

    private func startPolling(expecting expectation: RunExpectation) {
        pollTask?.cancel()
        guard let threadId else { return }
        pollTask = Task { [weak self] in
            var consecutiveErrors = 0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    async let snapshot = self.client.show(threadId: threadId)
                    async let timeline = expectation.readsTimeline ? try? self.server.threadTimeline(threadId: threadId) : nil
                    let (readback, delivery) = try await (snapshot, timeline)
                    if Task.isCancelled { return }
                    consecutiveErrors = 0
                    if self.phase != .sending, self.applySnapshot(readback, timeline: delivery, expecting: expectation) { return }
                } catch {
                    if Task.isCancelled { return }
                    if self.phase != .sending {
                        consecutiveErrors += 1
                        if consecutiveErrors >= 5 {
                            self.phase = .failed(error.localizedDescription)
                            return
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }

    /// Returns true when the run has settled and polling can stop.
    private func applySnapshot(_ snapshot: T3ThreadSnapshot, timeline: T3Server.ThreadTimeline?, expecting expectation: RunExpectation) -> Bool {
        if let title = snapshot.title, !title.isEmpty { threadTitle = title }
        if let link = snapshot.link { threadLink = link }
        if let timeline {
            if timeline.canSteer != canSteer { canSteer = timeline.canSteer }
            if timeline.queue != serverQueue { serverQueue = timeline.queue }
            activeRunID = timeline.activeRunID
            for message in timeline.messages {
                if message.delivery == .wasQueued || message.delivery == .steeredFromQueue {
                    queueHistory[message.id] = message.delivery
                }
            }
        }

        let projected = (timeline?.messages ?? []) + serverQueue.map(\.message)
        let transcript = reconcileTranscript(snapshot.messages, projected: projected)
        let transcriptIDs = Set(transcript.map(\.id))
        let localIDs = Set(messages.map(\.id))
        let confirmed = transcript + projected.filter { message in
            !transcriptIDs.contains(message.id) &&
            (localIDs.contains(message.id) || message.delivery == .queued || message.delivery == .steerPending)
        }.map { message in
            var message = message
            let prior = queueHistory[message.id] ?? messages.first { $0.id == message.id }?.delivery
            message.delivery = delivery(for: message, previous: prior)
            return message
        }
        let confirmedIDs = Set(confirmed.map(\.id))
        pendingMessages.removeAll { confirmedIDs.contains($0.id) }
        let unsent = messages.filter { failedSends[$0.id] != nil && !confirmedIDs.contains($0.id) }
        let visible = confirmed + pendingMessages + unsent
        if visible != messages {
            withAnimation(Motion.layout) { messages = visible }
        }

        let isOurRun: Bool
        switch expectation {
        case let .run(id): isOurRun = id == nil || snapshot.latestRunId == id
        case let .message(id, previous):
            isOurRun = !pendingMessages.contains { $0.id == id } || (timeline == nil && snapshot.latestRunId != nil && snapshot.latestRunId != previous)
        case .thread: isOurRun = true
        }
        latestRunId = snapshot.latestRunId
        guard isOurRun else { return false }
        // The CLI can see a completed turn before the queue snapshot catches up.
        guard timeline != nil || serverQueue.isEmpty else { return false }

        if snapshot.status == "waiting" || snapshot.pendingRequestCount > 0 {
            phase = .needsInput
            workingSince = nil
            return timeline?.hasQueuedRuns != true
        }
        if let timeline, timeline.activeRunID != nil || timeline.hasQueuedRuns {
            phase = timeline.activeRunID != nil ? .working : .queued
            return false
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

    /// The CLI includes full message text and older history. Match its rows to the server's
    /// projection for stable message IDs and delivery labels.
    private func reconcileTranscript(_ remote: [T3Message], projected: [T3Message]) -> [T3Message] {
        var usedIDs: Set<String> = []
        return remote.filter { $0.role != "system" && (!$0.text.isEmpty || $0.role == "user") }.map { message in
            func matches(_ candidate: T3Message) -> Bool {
                !usedIDs.contains(candidate.id) && candidate.runId != nil && candidate.runId == message.runId &&
                candidate.role == message.role && candidate.text == message.text
            }
            let serverRow = projected.first(where: matches)
            let previous = messages.first(where: matches)
            let previousID = cliMessageIDs[message.id].flatMap { usedIDs.contains($0) ? nil : $0 }
            let pending = projected.isEmpty ? pendingMessages.first { candidate in
                !usedIDs.contains(candidate.id) && message.role == "user" &&
                candidate.text == message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            } : nil
            let id = serverRow?.id ?? previous?.id ?? previousID ?? pending?.id ?? message.id
            cliMessageIDs[message.id] = id
            usedIDs.insert(id)
            let prior = queueHistory[id] ?? messages.first { $0.id == id }?.delivery
            // Without the server's date, a message is dated when it was first seen with this text.
            let date = serverRow?.date ?? previous?.date ?? pending?.date ?? Date()
            return T3Message(id: id, role: message.role, text: message.text, runId: message.runId,
                             delivery: delivery(for: serverRow, previous: prior), date: date)
        }
    }

    private func delivery(for serverRow: T3Message?, previous: T3Message.Delivery?) -> T3Message.Delivery? {
        if let state = serverRow?.delivery { return state }
        switch previous {
        case .queueing, .checking, .unconfirmed: return serverRow == nil ? .unconfirmed : .sent
        case .queued, .steerPending: return serverRow == nil ? previous : .wasQueued
        default: return previous
        }
    }
}
