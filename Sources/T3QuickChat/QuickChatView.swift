import AppKit
import SwiftUI

enum Theme {
    static let card = Color(red: 0.075, green: 0.082, blue: 0.098)
    static let cardStroke = Color.white.opacity(0.07)
    static let chipFill = Color.black.opacity(0.42)
    static let primaryText = Color.white.opacity(0.92)
    static let secondaryText = Color.white.opacity(0.55)
    static let tertiaryText = Color.white.opacity(0.35)
    static let hover = Color.white.opacity(0.08)
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
}

struct QuickChatView: View {
    @ObservedObject var store: ChatStore
    var onHeightChange: (CGFloat) -> Void
    var onDismiss: () -> Void

    @FocusState private var composerFocused: Bool
    @State private var transcriptHeight: CGFloat = 0

    static let cardWidth: CGFloat = 720
    static let outerPadding: CGFloat = 28
    static var width: CGFloat { cardWidth + outerPadding * 2 }
    private let maxTranscriptHeight: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Spacer()
                projectChip
                Chip(systemImage: "desktopcomputer", title: store.machineName, showsChevron: false)
            }
            .padding(.horizontal, 22)

            card

            if (!store.hasConversation && store.isGitProject) || store.modelPickerOpen {
                HStack(alignment: .top, spacing: 8) {
                    if !store.hasConversation && store.isGitProject {
                        branchChip
                        checkoutChip
                    }
                    Spacer(minLength: 0)
                    if store.modelPickerOpen {
                        ModelPicker(store: store) {
                            store.modelPickerOpen = false
                            composerFocused = true
                        }
                        .padding(.trailing, 70)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        .frame(width: Self.cardWidth)
        .padding(Self.outerPadding)
        .environment(\.colorScheme, .dark)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onReceive(store.focusRequests) { _ in
            DispatchQueue.main.async { composerFocused = true }
        }
        .onAppear { composerFocused = true }
        .animation(.easeOut(duration: 0.14), value: store.modelPickerOpen)
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.hasConversation {
                header
                transcript
                Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
            }
            composer
        }
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(store.threadTitle ?? "New chat")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            IconButton(systemImage: "square.and.pencil", help: "New chat (⌘N)") { store.newChat() }
                .keyboardShortcut("n", modifiers: .command)
            IconButton(systemImage: "arrow.up.forward.app", help: "Open in T3 Code (⌘O)") {
                store.openInT3()
                onDismiss()
            }
            .keyboardShortcut("o", modifiers: .command)
        }
        .padding(.leading, 26)
        .padding(.trailing, 16)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(store.messages) { MessageRow(message: $0) }
                    statusRow
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transcriptHeight = $0 }
            }
            .scrollIndicators(.automatic)
            .frame(height: min(max(transcriptHeight, 44), maxTranscriptHeight))
            .onChange(of: store.messages) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: store.phase) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch store.phase {
        case .sending:
            StatusLine(text: "Sending…")
        case .working:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                StatusLine(text: workingText(now: context.date))
            }
        case .needsInput:
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.orange)
                Text("The agent is waiting for your answer.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                Button("Answer in T3 Code") {
                    store.openInT3()
                    onDismiss()
                }
                .buttonStyle(.link)
                .font(.system(size: 13, weight: .medium))
            }
        case let .failed(message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .textSelection(.enabled)
            }
        case .idle:
            EmptyView()
        }
    }

    private func workingText(now: Date) -> String {
        guard let since = store.workingSince else { return "Working…" }
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        return seconds < 60 ? "Working… \(seconds)s" : "Working… \(seconds / 60)m \(seconds % 60)s"
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField(
                "",
                text: $store.draft,
                prompt: Text(store.hasConversation ? "Ask a follow-up…" : "Do anything…").foregroundStyle(Theme.tertiaryText),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.system(size: 17))
            .foregroundStyle(Theme.primaryText)
            .lineLimit(2 ... 10)
            .focused($composerFocused)
            .onSubmit { store.submit() }
            .padding(.horizontal, 26)
            .padding(.top, 22)

            HStack(spacing: 10) {
                plusMenu
                Spacer()
                modelPill
                IconButton(systemImage: "mic", size: 17, help: "Dictate") {
                    composerFocused = true
                    DispatchQueue.main.async {
                        NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
    }

    private var plusMenu: some View {
        Menu {
            Button("New chat") { store.newChat() }
            Button("Open T3 Code") {
                store.openInT3()
                onDismiss()
            }
            Divider()
            Button("Edit Quick Chat config…") {
                NSWorkspace.shared.open(QuickChatConfig.fileURL)
                onDismiss()
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Theme.primaryText.opacity(0.85))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var modelPill: some View {
        Button {
            store.modelPickerOpen.toggle()
        } label: {
            HStack(spacing: 7) {
                if let model = store.model {
                    ProviderIcon(provider: model.provider, size: 16)
                    Text(model.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                    if let effort = store.effortLabel {
                        Text(effort)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.secondaryText)
                    }
                } else {
                    Text("Default model")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(store.modelPickerOpen ? 0.12 : 0.07))
            )
        }
        .buttonStyle(.plain)
        // A thread keeps the model it started with.
        .disabled(store.hasConversation)
        .opacity(store.hasConversation ? 0.6 : 1)
        .help(store.hasConversation ? "The model is set when the thread starts" : "Choose model")
    }

    // MARK: Floating chips

    private var projectChip: some View {
        Menu {
            ForEach(store.config.projects) { project in
                Button {
                    store.select(project: project)
                } label: {
                    if project == store.project { Label(project.name, systemImage: "checkmark") } else { Text(project.name) }
                }
            }
        } label: {
            Chip(systemImage: "folder", title: store.project.name)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(store.hasConversation)
    }

    private var branchChip: some View {
        Menu {
            if store.useWorktree {
                Section("Base branch for the new worktree") {
                    ForEach(store.branches, id: \.self) { branch in
                        Button {
                            store.baseBranch = branch
                        } label: {
                            if branch == store.baseBranch { Label(branch, systemImage: "checkmark") } else { Text(branch) }
                        }
                    }
                }
            } else {
                Section("Runs on the checked-out branch") {
                    Button("Use a new worktree to pick a base branch") { store.useWorktree = true }
                }
            }
        } label: {
            Chip(
                systemImage: "arrow.triangle.branch",
                title: (store.useWorktree ? store.baseBranch : store.currentBranch) ?? "No git"
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(store.currentBranch == nil && store.branches.isEmpty)
    }

    private var checkoutChip: some View {
        Menu {
            Button {
                store.useWorktree = false
            } label: {
                if !store.useWorktree { Label("Current checkout", systemImage: "checkmark") } else { Text("Current checkout") }
            }
            Button {
                store.useWorktree = true
            } label: {
                if store.useWorktree { Label("New worktree", systemImage: "checkmark") } else { Text("New worktree") }
            }
        } label: {
            Chip(systemImage: store.useWorktree ? "square.stack.3d.up" : "folder", title: store.useWorktree ? "New worktree" : "Current checkout")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(store.currentBranch == nil && store.branches.isEmpty)
    }
}

// MARK: - Model picker

private struct ModelPicker: View {
    @ObservedObject var store: ChatStore
    var onClose: () -> Void

    @State private var providerId: String = ""
    @State private var query = ""
    @State private var hovered: String?
    @FocusState private var searchFocused: Bool

    private var visibleModels: [ModelChoice] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            return store.catalog.providers.flatMap(\.models).filter {
                $0.name.lowercased().contains(q) || $0.slug.lowercased().contains(q)
            }
        }
        return store.catalog.providers.first { $0.id == providerId }?.models ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                IconButton(systemImage: "chevron.left", size: 13, help: "Close") { onClose() }
                ForEach(store.catalog.providers) { provider in
                    Button {
                        providerId = provider.id
                        query = ""
                    } label: {
                        ProviderIcon(provider: provider.id, size: 18)
                            .frame(width: 38, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.white.opacity(provider.id == providerId ? 0.12 : 0))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(provider.name)
                }
                Spacer(minLength: 0)
            }
            .padding(8)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                TextField("", text: $query, prompt: Text("Search models…").foregroundStyle(Theme.tertiaryText))
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
                    .onSubmit {
                        if let first = visibleModels.first { choose(first) }
                    }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(visibleModels) { model in row(model) }
                    if visibleModels.isEmpty {
                        Text("No models")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.tertiaryText)
                            .padding(.vertical, 16)
                    }
                }
                .padding(6)
            }
            .frame(height: min(CGFloat(max(visibleModels.count, 1)) * 42 + 12, 300))

            if let model = store.model, !model.efforts.isEmpty {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                HStack(spacing: 4) {
                    Text("Reasoning")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.trailing, 4)
                    ForEach(model.efforts) { option in
                        Button {
                            store.effort = option.id
                        } label: {
                            Text(option.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(store.effort == option.id ? Theme.primaryText : Theme.secondaryText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.white.opacity(store.effort == option.id ? 0.14 : 0))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
        }
        .frame(width: 380)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
        .onAppear {
            providerId = store.model?.provider ?? store.catalog.providers.first?.id ?? ""
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private func row(_ model: ModelChoice) -> some View {
        let selected = model.id == store.model?.id
        let favorite = store.catalog.favorites.contains(model.id)
        return Button { choose(model) } label: {
            HStack(spacing: 10) {
                ProviderIcon(provider: model.provider, size: 16)
                Text(model.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                if model.id == store.catalog.defaultModel?.id {
                    Text("Default")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)) }
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 12))
                    .foregroundStyle(favorite ? Color.yellow.opacity(0.85) : Theme.tertiaryText)
                    .opacity(favorite || hovered == model.id ? 1 : 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.12 : (hovered == model.id ? 0.07 : 0)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? model.id : (hovered == model.id ? nil : hovered) }
    }

    private func choose(_ model: ModelChoice) {
        store.select(model: model)
        onClose()
    }
}

// MARK: - Pieces

struct ProviderIcon: View {
    let provider: String
    var size: CGFloat = 16

    var body: some View {
        switch provider {
        case "claudeAgent":
            Image(systemName: "asterisk")
                .font(.system(size: size, weight: .heavy))
                .foregroundStyle(Theme.claude)
        case "codex":
            Image(systemName: "hexagon")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
        case "antigravity":
            Image(systemName: "sparkle")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Color(red: 0.45, green: 0.65, blue: 1.0))
        case "opencode":
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
        default:
            Image(systemName: "cpu")
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(Theme.primaryText)
        }
    }
}

private struct Chip: View {
    let systemImage: String
    let title: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.leading, 2)
            }
        }
        .foregroundStyle(Theme.primaryText)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .background(Theme.chipFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

private struct IconButton: View {
    let systemImage: String
    var size: CGFloat = 14
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(Theme.primaryText.opacity(0.85))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct StatusLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).scaleEffect(0.8)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .monospacedDigit()
        }
    }
}

private struct MessageRow: View {
    let message: T3Message

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 90)
                Text(message.text)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.primaryText)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.08)))
            }
        } else {
            MarkdownText(text: message.text)
                .foregroundStyle(Theme.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
