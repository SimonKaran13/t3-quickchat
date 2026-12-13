import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct QuickChatView: View {
    @ObservedObject var store: ChatStore
    @ObservedObject var viewport: QuickChatViewport
    @ObservedObject var updates: UpdateController
    var onDismiss: () -> Void
    var onLayout: (Layout) -> Void = { _ in }

    /// Opens the file picker for the + button.
    var onAttach: () -> Void = {}
    /// Called after files are dropped on the bar, so it can take keyboard focus back.
    var onDropAccepted: () -> Void = {}

    @State private var transcriptHeight: CGFloat = 0
    /// How far the transcript is scrolled, and whether it should keep up with new lines. Scrolling
    /// up to read stops it following until the reader is back at the bottom or sends something.
    @State private var transcriptOffset: CGFloat = 0
    @State private var followsTranscript = true
    @State private var headerHeight: CGFloat = 0
    @State private var composerHeight: CGFloat = 0
    @State private var dropTargeted = false
    @State private var editorHeight = ComposerEditor.lineHeight
    @State private var sendHovered = false
    @State private var modelPillHovered = false

    static let cardWidth: CGFloat = 560
    static let outerPadding: CGFloat = 40 // room for shadows inside the transparent panel
    static var width: CGFloat { cardWidth + outerPadding * 2 }
    private static let chipHeight: CGFloat = 24
    private static let rowSpacing: CGFloat = 8
    /// Distance from the top of the panel to the top of the card.
    static var cardTopInset: CGFloat { outerPadding + chipHeight + rowSpacing }
    private let maxTranscriptHeight: CGFloat = 340
    private let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    struct Layout: Equatable {
        var height: CGFloat = 0
        var upperCardHeight: CGFloat = 0
        var pickerOpen = false
    }

    private var presented: Bool { store.presented }
    private var showsGitChips: Bool { !store.hasConversation && store.isGitProject }
    private var transcriptViewportHeight: CGFloat {
        let available = viewport.contentHeightLimit - reservedCardHeight
        return min(max(transcriptHeight, 30), max(30, min(maxTranscriptHeight, available)))
    }

    private var reservedCardHeight: CGFloat {
        let chips = Self.chipHeight + 2 * Self.rowSpacing + (showsGitChips ? Self.chipHeight : 0)
        return chips + (store.hasConversation ? headerHeight : 0) + composerHeight + 1
    }

    private var pickerHeight: CGFloat {
        min(maxTranscriptHeight, max(0, viewport.contentHeightLimit - reservedCardHeight))
    }

    var body: some View {
        let pickerOpen = store.modelPickerOpen
        let upperCardHeight = pickerOpen ? pickerHeight + 1 : (store.hasConversation ? transcriptViewportHeight + 1 : 0)
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            HStack(spacing: 6) {
                if let action = updates.action {
                    Button { updates.performAction() } label: {
                        UpdateIcon(action: action)
                    }
                    .buttonStyle(PressScale())
                    .fixedSize()
                    .disabled(action == .downloading)
                    .help(updates.actionLabel)
                    .accessibilityLabel(updates.actionLabel)
                }
                Spacer()
                projectChip
                Chip(icon: "monitor", title: store.machineName, showsChevron: false)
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
                    // Suggestions can occupy the same row as the chips.
                    .opacity(store.modelPickerOpen || store.commandTrigger != nil ? 0 : 1)
                    .transition(.opacity.combined(with: .offset(y: -6)))
                }
                if !store.modelPickerOpen, store.commandTrigger != nil {
                    CommandMenu(store: store)
                        .transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity))
                }
            }
            .opacity(presented ? 1 : 0)
            .offset(y: presented ? 0 : -6)
            .animation(presented ? Motion.pop.delay(0.05) : Motion.out, value: presented)
        }
        .frame(width: Self.cardWidth)
        .onGeometryChange(for: Layout.self) {
            Layout(height: $0.size.height, upperCardHeight: upperCardHeight, pickerOpen: pickerOpen)
        } action: { onLayout($0) }
        .padding(Self.outerPadding)
        .environment(\.colorScheme, Theme.colorScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // A click on the empty canvas around the bar closes the model picker, or else the bar.
        .background(Color.clear.contentShape(Rectangle()).onTapGesture {
            if store.modelPickerOpen { closePicker() } else { onDismiss() }
        })
        .animation(Motion.layout, value: store.hasConversation)
        .animation(Motion.pop, value: store.commandTrigger != nil)
        .animation(Motion.layout, value: store.isGitProject)
    }

    private func closePicker() {
        withAnimation(Motion.out) { store.modelPickerOpen = false }
        store.focusRequests.send()
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.hasConversation {
                header.transition(.opacity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            }
            ZStack(alignment: .bottom) {
                if store.hasConversation {
                    transcript
                        .frame(height: transcriptViewportHeight)
                        .frame(height: store.modelPickerOpen ? pickerHeight : nil)
                        .opacity(store.modelPickerOpen ? 0 : 1)
                        .allowsHitTesting(!store.modelPickerOpen)
                        .accessibilityHidden(store.modelPickerOpen)
                        .transition(.opacity)
                }
                if store.modelPickerOpen {
                    ModelPicker(store: store, height: pickerHeight) { closePicker() }
                        .transition(.scale(scale: 0.97, anchor: .bottom).combined(with: .opacity))
                }
            }
            if store.hasConversation || store.modelPickerOpen {
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            composer
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
        }
        // Empty parts of the card (its edges, the header, the gap in the bottom row) drag the bar.
        .background(WindowDragArea())
        .background(Theme.card)
        .clipShape(cardShape)
        .overlay(cardShape.strokeBorder(Theme.cardOutline, lineWidth: 1))
        .overlay {
            if dropTargeted {
                cardShape
                    .fill(Theme.accent.opacity(0.1))
                    .overlay(cardShape.strokeBorder(Theme.accent.opacity(0.9), lineWidth: 1.5))
                    .overlay(
                        IconLabel("Drop to attach", icon: "paperclip", size: 12.5)
                            .font(Theme.ui(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Capsule().fill(Theme.card))
                            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(Motion.quick, value: dropTargeted)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: handleDrop)
        .shadow(color: .black.opacity(Theme.isDark ? 0.22 : 0.08), radius: 1.5, y: 1)
        .shadow(color: .black.opacity(Theme.isDark ? 0.26 : 0.12), radius: 12, y: 6)
    }

    /// Files dragged from Finder or another app, or an image dragged out of a browser.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { store.attach(urls: [url]) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    DispatchQueue.main.async { store.attach(imageData: data) }
                }
            }
        }
        if accepted { onDropAccepted() }
        return accepted
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(store.threadTitle ?? "New chat")
                .font(Theme.ui(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(Motion.quick, value: store.threadTitle)
                .allowsHitTesting(false) // so the header drags the bar
            Spacer(minLength: 8)
            IconButton(icon: "square-pen", help: "New chat (⌘N)") { store.newChat() }
                .keyboardShortcut("n", modifiers: .command)
            IconButton(icon: "external-link", help: "Open in T3 Code (⌘O)") {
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
        let queue = store.queuedMessages
        let queuedIDs = Set(queue.map(\.id))
        let shown = store.messages.filter {
            !queuedIDs.contains($0.id) && ![.queueing, .queued, .steerPending].contains($0.delivery)
        }
        let footers = MessageFooter.footers(for: shown, streaming: store.phase == .working)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(shown) { message in
                        if let change = store.modelSwitches[message.id] {
                            ModelSwitchDivider(text: change)
                                .transition(.opacity)
                        }
                        VStack(alignment: .trailing, spacing: 4) {
                            MessageRow(
                                message: message,
                                attachments: store.sentAttachments[message.id] ?? [],
                                skills: store.knownSkillNames,
                                footer: footers[message.id]
                            )
                            if store.hasFailedSend(message.id) {
                                Button("Resend") { store.resend(message.id) }
                                    .buttonStyle(ThemeLinkStyle())
                                    .font(Theme.ui(size: 12))
                                    .disabled(!store.canUpdateQueue || store.editingQueuedMessageID != nil)
                            }
                        }
                        .transition(.opacity.combined(with: .offset(y: 8)))
                    }
                    statusRow
                    // T3 places the queue after the run status in the timeline footer.
                    ForEach(queue) { item in
                        queueRow(item, first: item.id == queue.first?.id)
                    }
                    if let notice = store.queueActionNotice {
                        Text(notice)
                            .font(Theme.ui(size: 11.5))
                            .foregroundStyle(Theme.warningText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    Color.clear.frame(height: 1).id(TranscriptFollowing.bottomID)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    withAnimation(Motion.layout) { transcriptHeight = height }
                }
                .onGeometryChange(for: CGFloat.self) {
                    -$0.frame(in: .named(Self.transcriptSpace)).minY
                } action: { offset in
                    transcriptScrolled(to: offset)
                }
            }
            .coordinateSpace(.named(Self.transcriptSpace))
            .scrollIndicators(.automatic)
            .modifier(TranscriptFollowing(
                proxy: proxy,
                messages: store.messages,
                phase: store.phase,
                queue: queue.map(\.message),
                notice: store.queueActionNotice,
                pickerOpen: store.modelPickerOpen,
                follows: $followsTranscript
            ))
        }
    }

    private static let transcriptSpace = "transcript"

    /// New lines only scroll the transcript while it's at the bottom. Before, every streamed
    /// update jumped there, so a reader scrolled up to an earlier line was thrown down to the
    /// end and back on each update.
    private func transcriptScrolled(to offset: CGFloat) {
        // Lines added at the end leave the offset as it is, so a smaller one means scrolling up.
        if offset < transcriptOffset - 1 { followsTranscript = false }
        if transcriptHeight - offset - transcriptViewportHeight <= 24 { followsTranscript = true }
        transcriptOffset = offset
    }

    private func queueRow(_ item: T3Server.QueuedMessage, first: Bool) -> some View {
        let editing = store.editingQueuedMessageID == item.id
        return VStack(alignment: .trailing, spacing: 4) {
            MessageRow(
                message: item.message,
                attachments: store.sentAttachments[item.id] ?? [],
                skills: store.knownSkillNames,
                queue: .init(attachments: item.attachments, server: store.server, isEditing: editing)
            )

            HStack(spacing: 9) {
                if editing {
                    Text("Editing in the composer").foregroundStyle(Theme.secondary)
                } else {
                    if item.message.delivery == .steerPending || item.message.delivery == .queueing {
                        Text(item.message.delivery?.label ?? "").foregroundStyle(Theme.secondary)
                    }
                    if item.canSendNow {
                        Button { store.sendQueuedNow(item) } label: { IconLabel("Send now", icon: "arrow-up", size: 11) }
                            .disabled(!store.canUpdateQueue)
                            .help(first ? "Send this queued message now (⌘⇧Return)" : "Send this queued message now")
                    }
                    if item.canEdit {
                        Button { store.editQueued(item) } label: { LucideIcon("pencil", size: 12 * Theme.scale) }
                            .disabled(!store.canUpdateQueue || store.editingQueuedMessageID != nil)
                            .help("Edit queued message")
                            .accessibilityLabel("Edit queued message")
                    }
                    if item.message.runId != nil {
                        Button { store.removeQueued(item) } label: { LucideIcon("x", size: 12 * Theme.scale) }
                            .disabled(!store.canUpdateQueue)
                            .help("Remove from queue")
                            .accessibilityLabel("Remove queued message")
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.text)
            .font(Theme.ui(size: 11, weight: .medium))
            .padding(.trailing, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Queued message")
    }

    @ViewBuilder
    private var statusRow: some View {
        Group {
            switch store.phase {
            case .sending:
                ShimmerText(text: store.startingT3 ? "Starting T3 Code" : "Sending")
            case .working:
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    ShimmerText(text: workingText(now: context.date))
                }
            case .queued:
                Text("Waiting in queue").foregroundStyle(Theme.secondary)
            case .needsInput:
                HStack(spacing: 6) {
                    LucideIcon("message-circle-question-mark", size: 13 * Theme.scale).foregroundStyle(Theme.warning)
                    Text("Waiting for your answer.")
                        .foregroundStyle(Theme.secondary)
                    Button("Answer in T3 Code") {
                        store.openInT3()
                        onDismiss()
                    }
                    .buttonStyle(ThemeLinkStyle())
                }
            case let .failed(message):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    LucideIcon("triangle-alert", size: 13 * Theme.scale).foregroundStyle(Theme.error)
                        .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
                    Text(message)
                        .foregroundStyle(Theme.secondary)
                        .textSelection(.enabled)
                }
            case .idle:
                EmptyView()
            }
        }
        .font(Theme.ui(size: 12.5))
        .transition(.opacity)
    }

    private func workingText(now: Date) -> String {
        guard let since = store.workingSince else { return "Working" }
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        return seconds < 60 ? "Working  \(seconds)s" : "Working  \(seconds / 60)m \(seconds % 60)s"
    }

    // MARK: Composer

    private var canSend: Bool { store.canSubmit }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.editingQueuedMessageID != nil {
                HStack {
                    IconLabel("Editing queued message", icon: "pencil", size: 11.5)
                    Spacer()
                    Button("Cancel", action: store.cancelQueueEdit)
                        .buttonStyle(ThemeLinkStyle())
                        .disabled(store.isUpdatingQueue)
                }
                .font(Theme.ui(size: 11.5))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 18)
                .padding(.top, 10)
            }
            // Images show as thumbnails; files sit in the text as chips.
            let images = store.attachments.filter(\.isImage)
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(images) { attachment in
                            AttachmentChip(attachment: attachment) { store.removeAttachment(attachment.id) }
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 1)
                }
                .transition(.opacity)
            }
            if store.freshSessionArmed {
                HStack(spacing: 6) {
                    LucideIcon("rotate-ccw", size: 12 * Theme.scale)
                    Text("The next message starts a fresh session")
                        .font(Theme.ui(size: 11.5))
                    Button {
                        withAnimation(Motion.layout) { store.freshSessionArmed = false }
                    } label: {
                        LucideIcon("x", size: 11 * Theme.scale, lineWidth: 2.5)
                    }
                    .buttonStyle(.plain)
                    .help("Keep the current session")
                }
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .transition(.opacity)
            }
            if let notice = store.attachmentNotice {
                Text(notice)
                    .font(Theme.ui(size: 11.5))
                    .foregroundStyle(Theme.warningText)
                    .lineLimit(2)
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .transition(.opacity)
            }
            ComposerEditor(
                store: store,
                onFocus: {
                    // Clicking back into the composer leaves the picker.
                    if store.modelPickerOpen { withAnimation(Motion.out) { store.modelPickerOpen = false } }
                },
                onDragTargeted: { dropTargeted = $0 },
                onDropped: onDropAccepted,
                height: $editorHeight
            )
            .frame(height: min(editorHeight, ComposerEditor.lineHeight * 8 + 14))
            .overlay(alignment: .topLeading) {
                if store.draft.isEmpty {
                    Text(store.hasConversation ? "Ask a follow-up…" : "Do anything…")
                        .font(Theme.prompt)
                        .foregroundStyle(Theme.tertiary)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, images.isEmpty && store.attachmentNotice == nil && !store.freshSessionArmed ? 15 : 10)

            HStack(spacing: 6) {
                if store.editingQueuedMessageID == nil {
                    IconButton(icon: "plus", size: 17, help: "Attach files (or paste, or drop them here)", action: onAttach)
                }
                Spacer()
                if store.editingQueuedMessageID != nil {
                    Button(store.isUpdatingQueue ? "Saving…" : "Save edit", action: store.submit)
                        .disabled(!canSend)
                        .help("Save edit (\(shortcutLabel(for: store.composerPreferences.sendModifiers(for: store.draft))))")
                } else {
                    modelPill
                    sendButton
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
        }
    }

    private var sendButton: some View {
        let preferences = store.composerPreferences
        let primary = store.dispatchMode()
        let alternate = store.dispatchMode(alternate: true)
        let mode = viewport.commandKeyDown ? alternate : primary
        let icon: String
        switch mode {
        case .send: icon = "arrow-up"
        case .queue: icon = "list-plus"
        case .steer: icon = "corner-up-right"
        }
        let shortcut = shortcutLabel(for: preferences.alternateModifiers(for: store.draft))
        let help = primary == alternate
            ? "\(primary.label) (\(shortcutLabel(for: preferences.sendModifiers(for: store.draft))))"
            : "Click to \(primary.label.lowercased()), ⌘-click or \(shortcut) to \(alternate.label.lowercased())"

        return Button {
            // A click uses its own modifiers, even if the icon hasn't redrawn yet.
            let event = NSApp.currentEvent
            let command = event?.type == .leftMouseUp ? event?.modifierFlags.contains(.command) == true : viewport.commandKeyDown
            store.submit(mode: store.dispatchMode(alternate: command))
        } label: {
            LucideIcon(icon, size: 14, lineWidth: 2.5)
                .foregroundStyle(canSend ? Theme.primaryText : Theme.secondary)
                .frame(width: 24, height: 24)
                // T3 Code's send button: the message action color, or a faint wash of the text color while disabled.
                .background(Circle().fill(canSend ? (sendHovered ? Theme.primaryHover : Theme.primary) : Theme.text.opacity(0.12)))
                .scaleEffect(canSend && sendHovered ? 1.05 : 1)
        }
        .buttonStyle(PressScale())
        .onHover { sendHovered = $0 }
        .animation(Motion.quick, value: sendHovered)
        .disabled(!canSend)
        .help(help)
        .accessibilityLabel("\(mode.label) message")
        .frame(width: 28, height: 28)
        .animation(Motion.quick, value: canSend)
    }

    private func shortcutLabel(for modifiers: NSEvent.ModifierFlags) -> String {
        (modifiers.contains(.command) ? "⌘" : "") + (modifiers.contains(.shift) ? "⇧" : "") + "Return"
    }

    private var modelPill: some View {
        Button {
            if store.modelPickerOpen {
                closePicker()
            } else {
                withAnimation(Motion.pop) { store.modelPickerOpen = true }
            }
        } label: {
            HStack(spacing: 6) {
                if let model = store.model {
                    ProviderIcon(provider: model.driver, size: 13)
                    Text(model.triggerName)
                        .font(Theme.ui(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if let effort = store.effortLabel {
                        Text(effort)
                            .font(Theme.ui(size: 12.5))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    if let speed = store.speedLabel {
                        SpeedBolt(ultra: speed == "Ultrafast", size: 12 * Theme.scale)
                            .foregroundStyle(Theme.secondary)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                    if store.ultracodeOn {
                        LucideIcon("workflow", size: 12 * Theme.scale)
                            .foregroundStyle(Theme.secondary)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                } else {
                    Text("Default model")
                        .font(Theme.ui(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            // Like T3 Code's model button: no surface until it's hovered or open.
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(store.modelPickerOpen || modelPillHovered ? Theme.hover : .clear)
            )
            .contentShape(Rectangle())
            .animation(Motion.quick, value: store.modelKey)
            .animation(Motion.quick, value: store.picks)
        }
        .buttonStyle(PressScale())
        .onHover { modelPillHovered = $0 }
        .animation(Motion.quick, value: modelPillHovered)
        .help(store.hasConversation ? "Change the model for the next message" : "Choose model")
    }

    // MARK: Floating chips

    private var projectChip: some View {
        Menu {
            ForEach(store.projects) { project in
                Button {
                    store.select(project: project)
                } label: {
                    if project == store.project { Label(project.name, systemImage: "checkmark") } else { Text(project.name) }
                }
            }
        } label: {
            Chip(icon: "folder", title: store.project.name)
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
                icon: "git-branch",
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
                icon: store.useWorktree ? "git-fork" : "folder",
                title: store.useWorktree ? "New worktree" : "Current checkout"
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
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
            LucideIcon("cpu", size: size)
                .foregroundStyle(Theme.icon)
                .frame(width: size, height: size)
        }
    }
}

private struct UpdateIcon: View {
    let action: UpdateController.Action
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var spinning = false

    var body: some View {
        let surface = Color(nsColor: Theme.nsColor(hovering && action != .downloading ? "sidebarRowHover" : "sidebarControlSurface"))
        let foreground = Color(nsColor: Theme.nsColor("sidebarForeground"))
        ZStack {
            LucideIcon(action == .restart ? "rotate-cw" : "download", size: 14)
            switch action {
            case .download:
                Circle().frame(width: 5, height: 5)
                    .overlay(Circle().stroke(surface, lineWidth: 1.5).padding(-0.75))
                    .offset(x: 6.5, y: -6.5)
            case .downloading:
                Circle().strokeBorder(foreground.opacity(0.22), lineWidth: 1.5).padding(1)
                Circle().trim(from: 0, to: 0.25)
                    .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .padding(1.75)
                    .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : 0))
                    .animation(reduceMotion ? nil : .linear(duration: 0.85).repeatForever(autoreverses: false), value: spinning)
                    .onAppear { spinning = true }
                    .onDisappear { spinning = false }
            case .restart:
                LucideIcon("check", size: 7, lineWidth: 3)
                    .foregroundStyle(surface)
                    .frame(width: 9, height: 9)
                    .background(foreground, in: Circle())
                    .overlay(Circle().stroke(surface, lineWidth: 1.5).padding(-0.75))
                    .offset(x: 5.5, y: 5.5)
            }
        }
        .foregroundStyle(foreground)
        .frame(width: 24, height: 24)
        .background(surface, in: Circle())
        .shadow(color: .black.opacity(0.13), radius: 4, y: 2)
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

private struct Chip: View {
    let icon: String
    let title: String
    var showsChevron = true
    @State private var hovering = false
    private let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        HStack(spacing: 5) {
            LucideIcon(icon, size: 12 * Theme.scale)
                .foregroundStyle(Theme.icon)
            Text(title)
                .font(Theme.ui(size: 12, weight: .medium))
                .foregroundStyle(Theme.controlText)
                .lineLimit(1)
                .truncationMode(.middle)
            if showsChevron {
                LucideIcon("chevron-down", size: 11 * Theme.scale, lineWidth: 2.5)
                    .foregroundStyle(Theme.tertiary)
                    .padding(.leading, 1)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(hovering && showsChevron ? Theme.controlHover : Theme.control, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(Theme.isDark ? 0.18 : 0.06), radius: 5, y: 2)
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
    let icon: String
    var size: CGFloat = 15
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            LucideIcon(icon, size: size * Theme.scale)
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
                        colors: [.clear, Theme.text, .clear],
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
    struct QueuePresentation {
        let attachments: [T3Server.QueuedMessage.Attachment]
        let server: T3Server
        let isEditing: Bool
    }

    let message: T3Message
    var attachments: [ComposerAttachment] = []
    var skills: Set<String> = []
    var footer: MessageFooter?
    var queue: QueuePresentation?
    @State private var hovering = false

    private let bubbleShape = RoundedRectangle(cornerRadius: 13, style: .continuous)

    private var queueBadge: String? {
        switch message.delivery {
        case .wasQueued: return "clock"
        case .steeredFromQueue: return "corner-up-right"
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: message.role == "user" ? .trailing : .leading, spacing: 2) {
            content
            if let footer {
                footer
                    .padding(.horizontal, 4)
                    .opacity(hovering ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: hovering)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == "user" ? .trailing : .leading)
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var content: some View {
        if message.role == "user" {
            VStack(alignment: .trailing, spacing: 6) {
                if queue == nil, !attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(attachments) { AttachmentChip(attachment: $0, size: 52) }
                    }
                }
                if queue != nil || !message.text.isEmpty || queueBadge != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        if let queue {
                            queuedAttachments(queue)
                        }
                        if let icon = queueBadge, let delivery = message.delivery {
                            IconLabel(delivery.label, icon: icon, size: 11.5)
                                .font(Theme.ui(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        if !message.text.isEmpty {
                            Text(ReferenceText.attributed(message.text, skills: skills))
                                .font(Theme.ui(size: 13.5))
                                .foregroundStyle(Theme.bubbleText)
                                .textSelection(.enabled)
                        } else if let queue, queue.attachments.isEmpty, attachments.isEmpty {
                            Text("Queued message")
                                .font(Theme.ui(size: 13.5))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background {
                        if let queue {
                            bubbleShape.strokeBorder(
                                queue.isEditing ? Theme.accent : Theme.tertiary,
                                style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                            )
                        } else {
                            bubbleShape.fill(Theme.bubble)
                        }
                    }
                }
                if queue == nil, queueBadge == nil, let delivery = message.delivery {
                    Group {
                        if delivery == .steered {
                            IconLabel(delivery.label, icon: "corner-up-right", size: 11.5)
                        } else {
                            Text(delivery.label)
                        }
                    }
                    .font(Theme.ui(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 70)
        } else {
            MarkdownText(text: message.text)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func queuedAttachments(_ queue: QueuePresentation) -> some View {
        let images = queue.attachments.filter(\.isImage)
        let files = queue.attachments.filter { !$0.isImage }.map(\.name)
        if !attachments.isEmpty || !images.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if images.isEmpty {
                        ForEach(attachments) { AttachmentChip(attachment: $0, size: 29) }
                    } else {
                        ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                            if attachments.indices.contains(index), attachments[index].name == image.name {
                                AttachmentChip(attachment: attachments[index], size: 29)
                            } else {
                                QueuedImagePreview(attachment: image, server: queue.server)
                            }
                        }
                    }
                }
            }
            .frame(height: 29)
        }
        if !files.isEmpty {
            IconLabel(files.joined(separator: ", "), icon: "paperclip", size: 11)
                .font(Theme.ui(size: 11))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
        }
    }
}

/// Marks where the thread changed model, as T3 Code does.
private struct ModelSwitchDivider: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Text(text)
                .font(Theme.ui(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .fixedSize()
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .padding(.vertical, 2)
    }
}

private struct QueuedImagePreview: View {
    let attachment: T3Server.QueuedMessage.Attachment
    let server: T3Server
    @State private var url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                LucideIcon("image", size: 14).foregroundStyle(Theme.icon)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.muted)
            }
        }
        .frame(width: 29, height: 29)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .help(attachment.name)
        .accessibilityLabel(attachment.name)
        .task(id: attachment.id) {
            url = try? await server.queueImageURL(attachment)
        }
    }
}

/// An attached image as a thumbnail, or a file as a named chip. Hovering one in the composer
/// shows a button to remove it.
private struct AttachmentChip: View {
    let attachment: ComposerAttachment
    var size: CGFloat = 46
    var onRemove: (() -> Void)?
    @State private var hovering = false
    private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    var body: some View {
        Group {
            if let thumbnail = attachment.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
            } else {
                HStack(spacing: 8) {
                    LucideIcon("file-text", size: 16 * Theme.scale)
                        .foregroundStyle(Theme.icon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(attachment.name)
                            .font(Theme.ui(size: 12, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(attachment.sizeLabel)
                            .font(Theme.ui(size: 10.5))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: size)
                .frame(maxWidth: 190)
                .background(Theme.muted)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if let onRemove, hovering {
                Button(action: onRemove) {
                    LucideIcon("x", size: 10, lineWidth: 3)
                        .foregroundStyle(Theme.card)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Theme.text))
                }
                .buttonStyle(.plain)
                .padding(3)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .help(attachment.name)
    }
}

/// The time and copy button under a message, shown on hover, as T3 Code's timeline has them:
/// the time then Copy under your messages, Copy then the time under the agent's.
struct MessageFooter: View {
    let date: Date?
    /// Nil hides the copy button.
    let copyText: String?
    let trailing: Bool

    var body: some View {
        HStack(spacing: 8) {
            if trailing { time }
            if let copyText { CopyButton(text: copyText, help: "Copy message") }
            if !trailing { time }
        }
        .font(Theme.ui(size: 11).monospacedDigit())
        .foregroundStyle(Theme.secondary)
    }

    @ViewBuilder
    private var time: some View {
        if let date {
            Text(MessageTime.short(date))
                .help(MessageTime.full(date))
        }
    }

    /// Footers by message ID. As in T3 Code, every message shows its time, a user message can be
    /// copied, and so can the last agent message of each turn; the reply being written shows neither.
    static func footers(for messages: [T3Message], streaming: Bool) -> [String: MessageFooter] {
        var lastReply: [String: String] = [:]
        var turn = 0
        for message in messages {
            if message.role == "user" { turn += 1; continue }
            lastReply[message.runId.map { "run:\($0)" } ?? "turn:\(turn)"] = message.id
        }
        let replies = Set(lastReply.values)
        let writing = streaming && messages.last?.role == "assistant" ? messages.last?.id : nil
        var footers: [String: MessageFooter] = [:]
        for message in messages where message.id != writing {
            let user = message.role == "user"
            let copy = (user || replies.contains(message.id)) && !message.text.isEmpty ? message.text : nil
            guard message.date != nil || copy != nil else { continue }
            footers[message.id] = MessageFooter(date: message.date, copyText: copy, trailing: user)
        }
        return footers
    }
}

/// Message times as T3 Code writes them, in its timestamp format setting: the time today,
/// "yesterday at" the time, or the date and time.
enum MessageTime {
    static func short(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let time = format(date, template: timeTemplate)
        if days <= 0 { return time }
        if days == 1 { return "yesterday at \(time)" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return "\(format(date, template: sameYear ? "Md" : "yMd")) \(time)"
    }

    /// The tooltip: "17:28, 2nd December 2026".
    static func full(_ date: Date) -> String {
        let day = Calendar.current.component(.day, from: date)
        let suffix: String
        switch (day % 10, day % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        let month = date.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "en_US")))
        return "\(format(date, template: timeTemplate)), \(day)\(suffix) \(month)"
    }

    private static var timeTemplate: String {
        switch T3Style.shared.timestampFormat {
        case "12-hour": "hmma"
        case "24-hour": "HHmm"
        default: "jmm"
        }
    }

    private static var formatters: [String: DateFormatter] = [:]

    private static func format(_ date: Date, template: String) -> String {
        if let formatter = formatters[template] { return formatter.string(from: date) }
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[template] = formatter
        return formatter.string(from: date)
    }
}
