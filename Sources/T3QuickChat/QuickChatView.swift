import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Theme {
    static let card = Color(red: 0.078, green: 0.086, blue: 0.106)
    static let chip = Color(red: 0.105, green: 0.115, blue: 0.14)
    static let text = Color.white.opacity(0.92)
    static let secondary = Color.white.opacity(0.56)
    static let tertiary = Color.white.opacity(0.34)
    static let hairline = Color.white.opacity(0.07)
    static let hover = Color.white.opacity(0.07)
    static let selected = Color.white.opacity(0.1)
    static let accent = Color(red: 0.36, green: 0.5, blue: 0.98)
}

struct QuickChatView: View {
    @ObservedObject var store: ChatStore
    @ObservedObject var viewport: QuickChatViewport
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
    @State private var queueHeight: CGFloat = 0
    @State private var queueRowsHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0
    @State private var composerHeight: CGFloat = 0
    @State private var dropTargeted = false
    @State private var editorHeight = ComposerEditor.lineHeight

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
    private var showsQueue: Bool { !store.queuedMessages.isEmpty || store.queueActionNotice != nil }
    private var visibleQueueHeight: CGFloat { showsQueue ? queueHeight : 0 }
    private var transcriptViewportHeight: CGFloat {
        let available = viewport.contentHeightLimit - reservedCardHeight
        return min(max(transcriptHeight, 30), max(30, min(maxTranscriptHeight, available) - visibleQueueHeight))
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
        let upperCardHeight = pickerOpen ? pickerHeight + 1 : (store.hasConversation ? transcriptViewportHeight + visibleQueueHeight + 1 : 0)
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
        .environment(\.colorScheme, .dark)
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
                    VStack(spacing: 0) {
                        transcript.frame(height: transcriptViewportHeight)
                        if showsQueue {
                            queueLane
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { queueHeight = $0 }
                        }
                    }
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
        .overlay(
            cardShape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.13), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
        )
        .overlay {
            if dropTargeted {
                cardShape
                    .fill(Theme.accent.opacity(0.1))
                    .overlay(cardShape.strokeBorder(Theme.accent.opacity(0.9), lineWidth: 1.5))
                    .overlay(
                        Label("Drop to attach", systemImage: "paperclip")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Capsule().fill(Theme.card))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(Motion.quick, value: dropTargeted)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: handleDrop)
        .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
        .shadow(color: .black.opacity(0.26), radius: 12, y: 6)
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
                    ForEach(store.messages.filter { ![.queueing, .queued, .steerPending].contains($0.delivery) }) { message in
                        if let change = store.modelSwitches[message.id] {
                            ModelSwitchDivider(text: change)
                                .transition(.opacity)
                        }
                        VStack(alignment: .trailing, spacing: 4) {
                            MessageRow(
                                message: message,
                                attachments: store.sentAttachments[message.id] ?? [],
                                skills: store.knownSkillNames
                            )
                            if store.hasFailedSend(message.id) {
                                Button("Resend") { store.resend(message.id) }
                                    .buttonStyle(.link)
                                    .font(.system(size: 12))
                                    .disabled(!store.canUpdateQueue || store.editingQueuedMessageID != nil)
                            }
                        }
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
                .onGeometryChange(for: CGFloat.self) {
                    -$0.frame(in: .named(Self.transcriptSpace)).minY
                } action: { offset in
                    transcriptScrolled(to: offset)
                }
            }
            .coordinateSpace(.named(Self.transcriptSpace))
            .scrollIndicators(.automatic)
            .onChange(of: store.messages) { old, new in
                // Your own message always brings the transcript back down.
                if new.count > old.count, new.last?.role == "user" { followsTranscript = true }
                guard followsTranscript else { return }
                withAnimation(Motion.layout) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: store.phase) { _, _ in
                if followsTranscript { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: visibleQueueHeight) { _, _ in
                if followsTranscript && !store.modelPickerOpen { proxy.scrollTo("bottom", anchor: .bottom) }
            }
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

    private var queueLane: some View {
        let queue = store.queuedMessages
        let noticeHeight: CGFloat = store.queueActionNotice == nil ? 0 : 30
        let rowLimit = min(116, max(24, viewport.contentHeightLimit - reservedCardHeight - 60 - noticeHeight))
        return VStack(alignment: .trailing, spacing: 4) {
            if !queue.isEmpty {
                Text("\(queue.count) queued")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                ScrollView {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(queue) { item in queueRow(item, first: item.id == queue.first?.id) }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { queueRowsHeight = $0 }
                }
                .frame(height: min(max(queueRowsHeight, 36), rowLimit))
            }
            if let notice = store.queueActionNotice {
                Text(notice).font(.system(size: 11.5)).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private func queueRow(_ item: T3Server.QueuedMessage, first: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let editing = store.editingQueuedMessageID == item.id
        let localImages = store.sentAttachments[item.id] ?? []
        let images = item.attachments.filter(\.isImage)
        let files = item.attachments.filter { !$0.isImage }.map(\.name)
        return VStack(alignment: .trailing, spacing: 2) {
            VStack(alignment: .leading, spacing: 5) {
                if !localImages.isEmpty || !images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            if images.isEmpty {
                                ForEach(localImages) { AttachmentChip(attachment: $0, size: 29) }
                            } else {
                                ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                                    if localImages.indices.contains(index), localImages[index].name == image.name {
                                        AttachmentChip(attachment: localImages[index], size: 29)
                                    } else {
                                        QueuedImagePreview(attachment: image, server: store.server)
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: 29)
                }
                if !files.isEmpty {
                    Label(files.joined(separator: ", "), systemImage: "paperclip")
                        .font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                if !item.message.text.isEmpty {
                    Text(ReferenceText.attributed(item.message.text, skills: store.knownSkillNames))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                        .lineLimit(3)
                        .textSelection(.enabled)
                } else if localImages.isEmpty && item.attachments.isEmpty {
                    Text("Queued message").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(shape.strokeBorder(editing ? Theme.accent : Theme.tertiary, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))

            HStack(spacing: 9) {
                if editing {
                    Text("Editing in the composer").foregroundStyle(Theme.secondary)
                } else {
                    if item.message.delivery == .steerPending || item.message.delivery == .queueing {
                        Text(item.message.delivery?.label ?? "").foregroundStyle(Theme.secondary)
                    }
                    if item.canSendNow {
                        Button { store.sendQueuedNow(item) } label: { Label("Send now", systemImage: "arrow.up") }
                            .disabled(!store.canUpdateQueue)
                            .help(first ? "Send this queued message now (⌘⇧Return)" : "Send this queued message now")
                    }
                    if item.canEdit {
                        Button { store.editQueued(item) } label: { Image(systemName: "pencil") }
                            .disabled(!store.canUpdateQueue || store.editingQueuedMessageID != nil)
                            .help("Edit queued message")
                            .accessibilityLabel("Edit queued message")
                    }
                    if item.message.runId != nil {
                        Button { store.removeQueued(item) } label: { Image(systemName: "xmark") }
                            .disabled(!store.canUpdateQueue)
                            .help("Remove from queue")
                            .accessibilityLabel("Remove queued message")
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.text)
            .font(.system(size: 11, weight: .medium))
            .padding(.trailing, 5)
            .padding(.vertical, 3)
        }
        .frame(maxWidth: Self.cardWidth * 0.78, alignment: .trailing)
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

    private var canSend: Bool { store.canSubmit }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.editingQueuedMessageID != nil {
                HStack {
                    Label("Editing queued message", systemImage: "pencil")
                    Spacer()
                    Button("Cancel", action: store.cancelQueueEdit)
                        .buttonStyle(.link)
                        .disabled(store.isUpdatingQueue)
                }
                .font(.system(size: 11.5))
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
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("The next message starts a fresh session")
                        .font(.system(size: 11.5))
                    Button {
                        withAnimation(Motion.layout) { store.freshSessionArmed = false }
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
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
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.orange.opacity(0.9))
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
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.tertiary)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, images.isEmpty && store.attachmentNotice == nil && !store.freshSessionArmed ? 15 : 10)

            HStack(spacing: 6) {
                if store.editingQueuedMessageID == nil {
                    IconButton(systemImage: "plus", size: 14, help: "Attach files (or paste, or drop them here)", action: onAttach)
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
        case .send: icon = "arrow.up"
        case .queue: icon = "text.badge.plus"
        case .steer: icon = "arrow.turn.up.right"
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
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(canSend ? Color.black : Theme.tertiary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(canSend ? Color.white : Color.white.opacity(0.08)))
        }
        .buttonStyle(PressScale())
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
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if let effort = store.effortLabel {
                        Text(effort)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    if let speed = store.speedLabel {
                        SpeedBolt(ultra: speed == "Ultrafast")
                            .foregroundStyle(Theme.secondary)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                    if store.ultracodeOn {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.secondary)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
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
            .animation(Motion.quick, value: store.modelKey)
            .animation(Motion.quick, value: store.picks)
        }
        .buttonStyle(PressScale())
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
    var attachments: [ComposerAttachment] = []
    var skills: Set<String> = []

    private var queueBadge: String? {
        switch message.delivery {
        case .wasQueued: return "clock"
        case .steeredFromQueue: return "arrow.turn.up.right"
        default: return nil
        }
    }

    var body: some View {
        if message.role == "user" {
            VStack(alignment: .trailing, spacing: 6) {
                if !attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(attachments) { AttachmentChip(attachment: $0, size: 52) }
                    }
                }
                if !message.text.isEmpty || queueBadge != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        if let icon = queueBadge, let delivery = message.delivery {
                            Label(delivery.label, systemImage: icon)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        if !message.text.isEmpty {
                            Text(ReferenceText.attributed(message.text, skills: skills))
                                .font(.system(size: 13.5))
                                .foregroundStyle(Theme.text)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.075)))
                }
                if queueBadge == nil, let delivery = message.delivery {
                    Group {
                        if delivery == .steered {
                            Label(delivery.label, systemImage: "arrow.turn.up.right")
                        } else {
                            Text(delivery.label)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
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
}

/// Marks where the thread changed model, as T3 Code does.
private struct ModelSwitchDivider: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .fixedSize()
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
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
                Image(systemName: "photo").foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.chip)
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
                    Image(systemName: "doc.text")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(attachment.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(attachment.sizeLabel)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: size)
                .frame(maxWidth: 190)
                .background(Color.white.opacity(0.06))
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if let onRemove, hovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(.white))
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
