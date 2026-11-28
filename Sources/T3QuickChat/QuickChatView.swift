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
    var onDismiss: () -> Void
    /// Reports the height of everything drawn, so the panel can stay on screen as it grows.
    var onContentHeight: (CGFloat) -> Void = { _ in }

    /// Opens the file picker for the + button.
    var onAttach: () -> Void = {}
    /// Called after files are dropped on the bar, so it can take keyboard focus back.
    var onDropAccepted: () -> Void = {}

    @State private var transcriptHeight: CGFloat = 0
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
                    // The picker and the suggestion menu drop over this row, so the chips step aside.
                    .opacity(store.modelPickerOpen || store.commandTrigger != nil ? 0 : 1)
                    .transition(.opacity.combined(with: .offset(y: -6)))
                }
                if store.modelPickerOpen {
                    ModelPicker(store: store) { closePicker() }
                        .transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity))
                } else if store.commandTrigger != nil {
                    CommandMenu(store: store)
                        .transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity))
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
                    ForEach(store.messages) { message in
                        if let change = store.modelSwitches[index(of: message)] {
                            ModelSwitchDivider(text: change)
                                .transition(.opacity)
                        }
                        MessageRow(
                            message: message,
                            attachments: store.sentAttachments[index(of: message)] ?? [],
                            skills: store.knownSkillNames
                        )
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

    private var canSend: Bool { store.canSubmit }

    /// Message ids follow position ("m3"), which is how sent attachments are keyed.
    private func index(of message: T3Message) -> Int {
        Int(message.id.dropFirst()) ?? -1
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                IconButton(systemImage: "plus", size: 14, help: "Attach files (or paste, or drop them here)", action: onAttach)
                Spacer()
                modelPill
                Button(action: store.submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(canSend ? Color.black : Theme.tertiary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(canSend ? Color.white : Color.white.opacity(0.08)))
                }
                .buttonStyle(PressScale())
                .disabled(!canSend)
                .help("Send (Return)")
                .frame(width: 28, height: 28)
                .animation(Motion.quick, value: canSend)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
        }
    }

    private var modelPill: some View {
        Button {
            withAnimation(store.modelPickerOpen ? Motion.out : Motion.pop) { store.modelPickerOpen.toggle() }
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

    var body: some View {
        if message.role == "user" {
            VStack(alignment: .trailing, spacing: 6) {
                if !attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(attachments) { AttachmentChip(attachment: $0, size: 52) }
                    }
                }
                if !message.text.isEmpty {
                    Text(ReferenceText.attributed(message.text, skills: skills))
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.075)))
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
