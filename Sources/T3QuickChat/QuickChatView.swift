import SwiftUI

struct QuickChatView: View {
    @ObservedObject var store: ChatStore
    var onHeightChange: (CGFloat) -> Void
    var onDismiss: () -> Void

    @FocusState private var composerFocused: Bool
    @State private var transcriptHeight: CGFloat = 0

    static let width: CGFloat = 680
    private let maxTranscriptHeight: CGFloat = 460
    private let cornerRadius: CGFloat = 20

    var body: some View {
        VStack(spacing: 0) {
            if store.hasConversation {
                header
                Divider().opacity(0.5)
                transcript
                Divider().opacity(0.5)
            }
            composer
        }
        .frame(width: Self.width)
        .background(.regularMaterial)
        .background(Color.black.opacity(0.18))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onReceive(store.focusRequests) { _ in
            DispatchQueue.main.async { composerFocused = true }
        }
        .onAppear { composerFocused = true }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.secondary)
            Text(store.threadTitle ?? "New chat")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(store.project.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
            Spacer(minLength: 8)
            HeaderButton(systemImage: "square.and.pencil", help: "New chat (⌘N)") { store.newChat() }
                .keyboardShortcut("n", modifiers: .command)
            HeaderButton(systemImage: "arrow.up.forward.app", help: "Open in T3 Code (⌘O)") {
                store.openInT3()
                onDismiss()
            }
            .keyboardShortcut("o", modifiers: .command)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(store.messages) { message in
                        MessageRow(message: message)
                    }
                    statusRow
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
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
            StatusLine(spinner: true, text: "Sending…")
        case .working:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                StatusLine(spinner: true, text: workingText(now: context.date))
            }
        case .needsInput:
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.orange)
                Text("The agent is waiting for your answer.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button("Answer in T3 Code") {
                    store.openInT3()
                    onDismiss()
                }
                .buttonStyle(.link)
                .font(.system(size: 12, weight: .medium))
            }
        case let .failed(message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: 10) {
            TextField(
                store.hasConversation ? "Ask a follow-up…" : "Ask T3 Code anything…",
                text: $store.draft,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.system(size: 16))
            .lineLimit(1 ... 8)
            .focused($composerFocused)
            .onSubmit { store.submit() }

            HStack(spacing: 8) {
                projectPicker
                Spacer()
                Text("\(GlobalHotKey.display(store.config.hotkey)) to toggle · esc to hide")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Button(action: store.submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(canSend ? Color.black : Color.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(canSend ? Color.white : Color.primary.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("Send (Return)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var canSend: Bool {
        !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.phase != .sending
    }

    private var projectPicker: some View {
        Menu {
            ForEach(store.config.projects) { project in
                Button {
                    store.project = project
                } label: {
                    if project == store.project {
                        Label(project.name, systemImage: "checkmark")
                    } else {
                        Text(project.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                Text(store.project.name).lineLimit(1)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        // A thread stays in the project it started in.
        .disabled(store.hasConversation)
        .help(store.hasConversation ? "Start a new chat to change project" : "Project for the new thread")
    }
}

// MARK: - Pieces

private struct HeaderButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovering ? 0.1 : 0)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct StatusLine: View {
    let spinner: Bool
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            if spinner { ProgressView().controlSize(.small).scaleEffect(0.8) }
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

private struct MessageRow: View {
    let message: T3Message

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 80)
                Text(message.text)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.09)))
            }
        } else {
            MarkdownText(text: message.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
