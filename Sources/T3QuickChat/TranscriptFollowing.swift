import SwiftUI

/// Keeps the transcript at its last line while the reader follows it: new lines, a change of
/// run status, a change to the queue or a queue notice bring it down. `follows` is turned off by scrolling up.
///
/// It jumps rather than animates. An animated scroll runs on AppKit's scroll animation, and when
/// a non-animated scroll of the same view lands while that animation is starting (the end of a
/// turn changes the lines and the run status in one pass), AppKit loses track of it: it never
/// stops, puts the transcript back at its old position every frame so the reader can't scroll,
/// and keeps using CPU until the app quits.
struct TranscriptFollowing: ViewModifier {
    /// The id of the marker after the last line.
    static let bottomID = "bottom"

    let proxy: ScrollViewProxy
    let messages: [T3Message]
    let phase: ChatStore.Phase
    /// The queued messages, shown after the run status.
    let queue: [T3Message]
    /// A note about a queue action that failed, shown after the queue.
    let notice: String?
    let pickerOpen: Bool
    @Binding var follows: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: messages) { old, new in
                // Your own message always brings the transcript back down.
                if new.count > old.count, new.last?.role == "user" { follows = true }
                if follows { scrollToBottom() }
            }
            .onChange(of: phase) { _, _ in
                if follows { scrollToBottom() }
            }
            // Queueing a message is like sending one: it brings the transcript back down.
            .onChange(of: queue) { _, _ in
                guard !pickerOpen else { return }
                follows = true
                scrollToBottom()
            }
            .onChange(of: notice) { _, notice in
                guard notice != nil, !pickerOpen else { return }
                follows = true
                scrollToBottom()
            }
    }

    /// The store changes the lines inside `withAnimation`, so the scroll would inherit it.
    private func scrollToBottom() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
    }
}
