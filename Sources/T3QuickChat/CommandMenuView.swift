import SwiftUI

/// The suggestion list for "/" commands, "$" skills and "@" files, shown under the bar while
/// one is being typed. The arrows, Return, Tab and Escape in the composer drive it.
struct CommandMenu: View {
    @ObservedObject var store: ChatStore

    private let rowHeight: CGFloat = 34
    private let maxRows = 7
    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    private var emptyText: String {
        if store.commandSearching { return "Searching…" }
        switch store.commandTrigger?.kind {
        case .skill: return "No skills found. Try / to browse provider commands."
        case .path: return store.projectDirectory == nil ? "Files can't be searched in this project." : "No matching files or folders."
        default: return "No matching command."
        }
    }

    var body: some View {
        let items = store.commandItems
        VStack(spacing: 0) {
            if items.isEmpty {
                Text(emptyText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .frame(height: rowHeight + 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                CommandRow(item: item, highlighted: index == store.commandHighlight, height: rowHeight)
                                    .id(item.id)
                                    .onHover { if $0 { store.commandHighlight = index } }
                                    .onTapGesture { store.selectCommand(item) }
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: min(CGFloat(items.count), CGFloat(maxRows)) * (rowHeight + 2) + 10)
                    .onChange(of: store.commandHighlight) { _, index in
                        if items.indices.contains(index) { proxy.scrollTo(items[index].id) }
                    }
                }
            }
        }
        .frame(width: QuickChatView.cardWidth)
        .background(Theme.card)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.13), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
    }
}

private struct CommandRow: View {
    let item: CommandItem
    let highlighted: Bool
    let height: CGFloat

    private var symbol: String {
        switch item.kind {
        case .model: return "cpu"
        case .clear: return "arrow.counterclockwise"
        case .providerCommand: return "terminal"
        case .skill: return "wand.and.stars"
        case let .path(_, isDirectory): return isDirectory ? "folder" : "doc"
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .frame(width: 18)
            Text(item.label)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .layoutPriority(1)
            Text(item.detail)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(highlighted ? Theme.hover.opacity(1.3) : .clear))
        .contentShape(Rectangle())
        .animation(Motion.quick, value: highlighted)
    }
}
