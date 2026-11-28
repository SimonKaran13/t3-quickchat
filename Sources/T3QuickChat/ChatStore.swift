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
    @Published private(set) var catalog = ModelCatalog()
    @Published var model: ModelChoice?
    @Published var effort: String?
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
    private var threadId: String?
    private var pendingUserText: String?
    private var pollTask: Task<Void, Never>?

    init(config: QuickChatConfig) {
        self.config = config
        client = T3Client(path: config.t3Path)
        project = config.projects[0]
        reloadCatalog()
        refreshBranches()
    }

    func reloadCatalog() {
        catalog = ModelCatalog.load()
        if let configured = config.provider.flatMap({ p in config.model.flatMap { catalog.model(provider: p, slug: $0) } }) {
            select(model: model ?? configured)
        } else {
            select(model: model ?? catalog.defaultModel)
        }
    }

    func select(model choice: ModelChoice?) {
        model = choice
        if let effort, choice?.efforts.contains(where: { $0.id == effort }) == true { return }
        effort = choice?.defaultEffort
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

    var effortLabel: String? {
        guard let effort else { return nil }
        return model?.efforts.first { $0.id == effort }?.label
    }

    var hasConversation: Bool { threadId != nil || !messages.isEmpty || phase != .idle }

    var isBusy: Bool { phase == .sending || phase == .working }

    func apply(config: QuickChatConfig) {
        self.config = config
        client = T3Client(path: config.t3Path)
        if !config.projects.contains(project) { select(project: config.projects[0]) }
        reloadCatalog()
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, phase != .sending else { return }
        draft = ""
        pendingUserText = text
        withAnimation(Motion.layout) {
            messages.append(T3Message(id: "m\(messages.count)", role: "user", text: text, runId: nil))
            phase = .sending
        }

        Task {
            do {
                let runId: String?
                if let threadId {
                    runId = try await client.send(threadId: threadId, message: text)
                } else {
                    var options = T3Client.StartOptions()
                    if let model {
                        options.provider = model.provider
                        options.model = model.slug
                        if let id = model.effortOptionId, let effort { options.effort = (id, effort) }
                    }
                    if useWorktree, currentBranch != nil || baseBranch != nil {
                        options.worktreeBase = baseBranch ?? currentBranch
                    }
                    let launch = try await client.startThread(project: project, message: text, options: options)
                    threadId = launch.threadId
                    threadLink = launch.link
                    threadTitle = launch.title
                    runId = launch.runId
                }
                phase = .working
                workingSince = Date()
                startPolling(runId: runId)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func newChat() {
        pollTask?.cancel()
        pollTask = nil
        threadId = nil
        threadLink = nil
        threadTitle = nil
        pendingUserText = nil
        withAnimation(Motion.layout) {
            messages = []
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

    private func startPolling(runId: String?) {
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
                    if self.applySnapshot(snapshot, expectedRunId: runId) { return }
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
    private func applySnapshot(_ snapshot: T3ThreadSnapshot, expectedRunId: String?) -> Bool {
        if let title = snapshot.title, !title.isEmpty { threadTitle = title }
        if let link = snapshot.link { threadLink = link }

        var visible = snapshot.messages.filter { $0.role != "system" && !$0.text.isEmpty }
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
        let isOurRun = expectedRunId == nil || snapshot.latestRunId == expectedRunId
        guard isOurRun else { return false }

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
