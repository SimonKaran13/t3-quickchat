import AppKit
import SwiftUI

enum Theme {
    static let card = Color(red: 0.078, green: 0.086, blue: 0.106)
    static let chip = Color(red: 0.105, green: 0.115, blue: 0.14)
    static let text = Color.white.opacity(0.92)
    static let secondary = Color.white.opacity(0.56)
    static let tertiary = Color.white.opacity(0.34)
    static let hairline = Color.white.opacity(0.07)
    static let hover = Color.white.opacity(0.07)
    static let selected = Color.white.opacity(0.1)
}

struct QuickChatView: View {
    @ObservedObject var store: ChatStore
    var onDismiss: () -> Void
    /// Reports the height of everything drawn, so the panel can stay on screen as it grows.
    var onContentHeight: (CGFloat) -> Void = { _ in }

    @FocusState private var composerFocused: Bool
    @State private var transcriptHeight: CGFloat = 0

    static let cardWidth: CGFloat = 560
    static let outerPadding: CGFloat = 40 // room for shadows inside the transparent panel
    static var width: CGFloat { cardWidth + outerPadding * 2 }
    private static let chipHeight: CGFloat = 24
    private static let rowSpacing: CGFloat = 8
    /// Distance from the top of the panel to the top of the card.
    static var cardTopInset: CGFloat { outerPadding + chipHeight + rowSpacing }
    private let maxTranscriptHeight: CGFloat = 340
    private let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    private var presented: Bool { store.presented }
    private var showsGitChips: Bool { !store.hasConversation && store.isGitProject }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            HStack(spacing: 6) {
                Spacer()
                projectChip
                Chip(systemImage: "desktopcomputer", title: store.machineName, showsChevron: false)
            }
            .padding(.horizontal, 14)
            .opacity(presented ? 1 : 0)
            .offset(y: presented ? 0 : 6)
            .animation(presented ? Motion.pop.delay(0.03) : Motion.out, value: presented)

            card
                .scaleEffect(presented ? 1 : 0.965, anchor: .top)
                .opacity(presented ? 1 : 0)
                .blur(radius: presented ? 0 : 5)
                .offset(y: presented ? 0 : -6)

            ZStack(alignment: .top) {
                if showsGitChips {
                    HStack(spacing: 6) {
                        branchChip
                        checkoutChip
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    // The picker drops over this row, so the chips step aside while it's open.
                    .opacity(store.modelPickerOpen ? 0 : 1)
                    .transition(.opacity.combined(with: .offset(y: -6)))
                }
                if store.modelPickerOpen {
                    HStack {
                        Spacer(minLength: 0)
                        ModelPicker(store: store) { closePicker() }
                    }
                    .padding(.trailing, 44)
                    .transition(.scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity))
                }
            }
            .opacity(presented ? 1 : 0)
            .offset(y: presented ? 0 : -6)
            .animation(presented ? Motion.pop.delay(0.05) : Motion.out, value: presented)
        }
        .frame(width: Self.cardWidth)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
        .padding(Self.outerPadding)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Clicks on the empty canvas around the bar dismiss it.
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { onDismiss() })
        .animation(Motion.layout, value: store.hasConversation)
        .animation(Motion.layout, value: store.isGitProject)
        .onReceive(store.focusRequests) { _ in
            DispatchQueue.main.async { composerFocused = true }
        }
        .onAppear { composerFocused = true }
    }

    private func closePicker() {
        withAnimation(Motion.out) { store.modelPickerOpen = false }
        composerFocused = true
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.hasConversation {
                header.transition(.opacity)
                transcript.transition(.opacity)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            composer
        }
        // Empty parts of the card (its edges, the header, the gap in the bottom row) drag the bar.
        .background(WindowDragArea())
        .background(Theme.card)
        .clipShape(cardShape)
        .overlay(
            cardShape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.13), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
        .shadow(color: .black.opacity(0.26), radius: 12, y: 6)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(store.threadTitle ?? "New chat")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(Motion.quick, value: store.threadTitle)
                .allowsHitTesting(false) // so the header drags the bar
            Spacer(minLength: 8)
            IconButton(systemImage: "square.and.pencil", help: "New chat (⌘N)") { store.newChat() }
                .keyboardShortcut("n", modifiers: .command)
            IconButton(systemImage: "arrow.up.forward.app", help: "Open in T3 Code (⌘O)") {
                store.openInT3()
                onDismiss()
            }
            .keyboardShortcut("o", modifiers: .command)
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.top, 9)
        .padding(.bottom, 1)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(store.messages) { message in
                        MessageRow(message: message)
                            .transition(.opacity.combined(with: .offset(y: 8)))
                    }
                    statusRow
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    withAnimation(Motion.layout) { transcriptHeight = height }
                }
            }
            .scrollIndicators(.automatic)
            .frame(height: min(max(transcriptHeight, 30), maxTranscriptHeight))
            .onChange(of: store.messages) { _, _ in
                withAnimation(Motion.layout) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: store.phase) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        Group {
            switch store.phase {
            case .sending:
                ShimmerText(text: "Sending")
            case .working:
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    ShimmerText(text: workingText(now: context.date))
                }
            case .needsInput:
                HStack(spacing: 6) {
                    Image(systemName: "questionmark.bubble").foregroundStyle(.orange)
                    Text("Waiting for your answer.")
                        .foregroundStyle(Theme.secondary)
                    Button("Answer in T3 Code") {
                        store.openInT3()
                        onDismiss()
                    }
                    .buttonStyle(.link)
                }
            case let .failed(message):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red.opacity(0.9))
                    Text(message)
                        .foregroundStyle(Theme.secondary)
                        .textSelection(.enabled)
                }
            case .idle:
                EmptyView()
            }
        }
        .font(.system(size: 12.5))
        .transition(.opacity)
    }

    private func workingText(now: Date) -> String {
        guard let since = store.workingSince else { return "Working" }
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        return seconds < 60 ? "Working  \(seconds)s" : "Working  \(seconds / 60)m \(seconds % 60)s"
    }

    // MARK: Composer

    private var canSend: Bool {
        !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.phase != .sending
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField(
                "",
                text: $store.draft,
                prompt: Text(store.hasConversation ? "Ask a follow-up…" : "Do anything…").foregroundStyle(Theme.tertiary),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .foregroundStyle(Theme.text)
            .lineLimit(1 ... 8)
            .focused($composerFocused)
            .onSubmit { store.submit() }
            .padding(.horizontal, 18)
            .padding(.top, 15)

            HStack(spacing: 6) {
                plusMenu
                Spacer()
                modelPill
                ZStack {
                    if canSend {
                        Button(action: store.submit) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(.white))
                        }
                        .buttonStyle(PressScale())
                        .help("Send (Return)")
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                    } else {
                        IconButton(systemImage: "mic", size: 13, help: "Dictate") {
                            composerFocused = true
                            DispatchQueue.main.async {
                                NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
                            }
                        }
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
                .frame(width: 28, height: 28)
                .animation(Motion.pop, value: canSend)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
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
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var modelPill: some View {
        Button {
            withAnimation(store.modelPickerOpen ? Motion.out : Motion.pop) { store.modelPickerOpen.toggle() }
        } label: {
            HStack(spacing: 6) {
                if let model = store.model {
                    ProviderIcon(provider: model.provider, size: 13)
                    Text(model.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                    if let effort = store.effortLabel {
                        Text(effort)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.secondary)
                            .contentTransition(.opacity)
                    }
                } else {
                    Text("Default model")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(store.modelPickerOpen ? 0.12 : 0.06))
            )
            .animation(Motion.quick, value: store.model)
            .animation(Motion.quick, value: store.effort)
        }
        .buttonStyle(PressScale())
        // A thread keeps the model it started with.
        .disabled(store.hasConversation)
        .opacity(store.hasConversation ? 0.55 : 1)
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
                title: (store.useWorktree ? store.baseBranch : store.currentBranch) ?? "detached"
            )
            .frame(maxWidth: 170)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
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
            Chip(
                systemImage: store.useWorktree ? "square.on.square" : "folder",
                title: store.useWorktree ? "New worktree" : "Current checkout"
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

// MARK: - Model picker

private struct ModelPicker: View {
    @ObservedObject var store: ChatStore
    var onClose: () -> Void

    @State private var providerId = ""
    @State private var query = ""
    @State private var highlighted: String?
    @FocusState private var searchFocused: Bool
    @Namespace private var selection

    private let rowHeight: CGFloat = 30
    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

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
            HStack(spacing: 2) {
                ForEach(store.catalog.providers) { provider in
                    Button {
                        show(provider: provider.id)
                    } label: {
                        ProviderIcon(provider: provider.id, size: 14)
                            .frame(width: 32, height: 26)
                            .background {
                                if provider.id == providerId && query.isEmpty {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Theme.selected)
                                        .matchedGeometryEffect(id: "provider", in: selection)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(provider.name)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
                TextField("", text: $query, prompt: Text("Search models…").foregroundStyle(Theme.tertiary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .onSubmit {
                        let models = visibleModels
                        if let pick = models.first(where: { $0.id == highlighted }) ?? models.first { choose(pick) }
                    }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.tab) { cycleProvider(); return .handled }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(visibleModels) { model in row(model).id(model.id) }
                        if visibleModels.isEmpty {
                            Text("No models")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.tertiary)
                                .frame(height: rowHeight)
                        }
                    }
                    .padding(5)
                }
                .frame(height: min(CGFloat(max(visibleModels.count, 1)) * (rowHeight + 1) + 9, 228))
                .onChange(of: highlighted) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }

            if let model = store.model, !model.efforts.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack(spacing: 1) {
                    ForEach(model.efforts) { option in
                        Button {
                            withAnimation(Motion.pop) { store.effort = option.id }
                        } label: {
                            Text(option.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(store.effort == option.id ? Theme.text : Theme.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 7)
                                .frame(height: 22)
                                .background {
                                    if store.effort == option.id {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.white.opacity(0.13))
                                            .matchedGeometryEffect(id: "effort", in: selection)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .transition(.opacity)
            }
        }
        .frame(width: 288)
        .background(.ultraThinMaterial, in: shape)
        .background(Theme.chip.opacity(0.82), in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
        .animation(Motion.layout, value: providerId)
        .animation(Motion.layout, value: query)
        .animation(Motion.layout, value: store.model)
        .onAppear {
            providerId = store.model?.provider ?? store.catalog.providers.first?.id ?? ""
            highlighted = store.model?.id
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: query) { _, _ in highlighted = visibleModels.first?.id }
    }

    private func row(_ model: ModelChoice) -> some View {
        let selected = model.id == store.model?.id
        let isHighlighted = model.id == highlighted
        return Button { choose(model) } label: {
            HStack(spacing: 8) {
                ProviderIcon(provider: model.provider, size: 13)
                Text(model.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if model.id == store.catalog.defaultModel?.id {
                    Text("Default")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 4)
                if store.catalog.favorites.contains(model.id) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.tertiary)
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Theme.text)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? Theme.selected : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = model.id } }
        .animation(Motion.quick, value: isHighlighted)
    }

    private func show(provider id: String) {
        query = ""
        providerId = id
        let models = store.catalog.providers.first { $0.id == id }?.models ?? []
        highlighted = models.first { $0.id == store.model?.id }?.id ?? models.first?.id
    }

    private func cycleProvider() {
        let ids = store.catalog.providers.map(\.id)
        guard let index = ids.firstIndex(of: providerId), !ids.isEmpty else { return }
        show(provider: ids[(index + 1) % ids.count])
    }

    private func move(_ delta: Int) {
        let models = visibleModels
        guard !models.isEmpty else { return }
        let current = models.firstIndex { $0.id == highlighted } ?? (delta > 0 ? -1 : models.count)
        highlighted = models[min(max(current + delta, 0), models.count - 1)].id
    }

    private func choose(_ model: ModelChoice) {
        store.select(model: model)
        onClose()
    }
}

// MARK: - Pieces

struct ProviderIcon: View {
    let provider: String
    var size: CGFloat = 14

    var body: some View {
        if let image = ProviderLogo.image(for: provider) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "cpu")
                .font(.system(size: size * 0.9))
                .foregroundStyle(Theme.secondary)
                .frame(width: size, height: size)
        }
    }
}

private struct Chip: View {
    let systemImage: String
    let title: String
    var showsChevron = true
    @State private var hovering = false
    private let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.secondary)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.leading, 1)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Theme.chip.opacity(0.96), in: shape)
        .overlay(shape.fill(Color.white.opacity(hovering && showsChevron ? 0.06 : 0)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

/// Mouse-downs that reach this view (nothing interactive is above it) drag the window.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

/// Shrinks slightly while pressed.
private struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

private struct IconButton: View {
    let systemImage: String
    var size: CGFloat = 12
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .help(help)
    }
}

/// Secondary text with a highlight sweeping across it while the agent works.
private struct ShimmerText: View {
    let text: String
    @State private var phase: CGFloat = -0.6

    var body: some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(Theme.tertiary)
            .overlay {
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.9), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: max(geo.size.width * 0.6, 40))
                    .offset(x: geo.size.width * phase)
                }
                .mask(Text(text).monospacedDigit())
            }
            .onAppear {
                withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) { phase = 1.1 }
            }
    }
}

private struct MessageRow: View {
    let message: T3Message

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 70)
                Text(message.text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.075)))
            }
        } else {
            MarkdownText(text: message.text)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
