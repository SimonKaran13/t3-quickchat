import SwiftUI

/// T3 Code's model picker, rebuilt natively: a provider rail with Favorites on top, a
/// searchable model list with stars and ⌘1–9 jumps, the selected model's reasoning levels
/// and other options beside it, and speed in the footer. Everything comes from the running
/// T3 Code server, and stars are saved back to it.
///
/// Like T3 Code's, it stays open after a pick so the options can be set; Escape or a click
/// outside closes it.
struct ModelPicker: View {
    @ObservedObject var store: ChatStore
    let height: CGFloat
    var onClose: () -> Void

    enum Tab: Hashable {
        case favorites
        case provider(String)
    }

    private enum Row: Identifiable, Hashable {
        case model(T3Model)
        case legacyToggle(instanceId: String, expanded: Bool)

        var id: String {
            switch self {
            case let .model(model): return model.id
            case let .legacyToggle(instanceId, _): return "legacy:\(instanceId)"
            }
        }
    }

    private enum OptionRow: Identifiable {
        case level(T3OptionDescriptor, T3OptionChoice)
        case onOff(T3OptionDescriptor, Bool)
        case menu(T3OptionDescriptor)
        case toggle(T3OptionDescriptor)

        var id: String {
            switch self {
            case let .level(descriptor, choice): return "\(descriptor.id)=\(choice.id)"
            case let .onOff(descriptor, value): return "\(descriptor.id)=\(value)"
            case let .menu(descriptor), let .toggle(descriptor): return descriptor.id
            }
        }
    }

    private enum Area { case list, options }

    @State private var tab: Tab = .favorites
    @State private var query = ""
    @State private var highlighted: String?
    @State private var expandedLegacy: Set<String> = []
    @State private var area: Area = .list
    @State private var optionIndex = 0
    @State private var hoveredOption: String?
    @FocusState private var searchFocused: Bool
    @Namespace private var namespace

    static let width: CGFloat = 560
    private let railWidth: CGFloat = 44
    private let optionsWidth: CGFloat = 192
    private let rowHeight: CGFloat = 32

    private enum Palette {
        static var background: Color { Theme.card }
        static var border: Color { Theme.hairline }
        static var hover: Color { Theme.hover }
        static var star: Color { Theme.warning }
        static var new: Color { Theme.accent }
    }

    // MARK: Rows

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Inside a thread only its own provider can be picked, as in T3 Code.
    private var lockedDriver: String? { store.hasConversation ? store.threadDriver : nil }

    private func selectable(_ provider: T3Provider) -> Bool {
        provider.ready && (lockedDriver == nil || provider.driver == lockedDriver)
    }

    private var readyProviders: [T3Provider] { store.catalog.providers.filter(selectable) }

    private var rows: [Row] {
        let favorites = store.catalog.favoriteKeys
        if isSearching {
            return ranked(readyProviders.flatMap(\.models), favorites: favorites).map(Row.model)
        }
        switch tab {
        case .favorites:
            // Provider order, then each provider's own order.
            return readyProviders.flatMap { $0.models.filter { favorites.contains($0.id) } }.map(Row.model)
        case let .provider(instanceId):
            guard let provider = store.catalog.provider(instanceId) else { return [] }
            let starred = provider.models.filter { favorites.contains($0.id) }
            let rest = provider.models.filter { !favorites.contains($0.id) }
            let current = starred + rest.filter { !$0.isLegacy }
            let legacy = rest.filter(\.isLegacy)
            guard !legacy.isEmpty else { return current.map(Row.model) }
            let expanded = expandedLegacy.contains(instanceId)
            return (current + (expanded ? legacy : [])).map(Row.model) + [.legacyToggle(instanceId: instanceId, expanded: expanded)]
        }
    }

    /// Every word of the query must appear somewhere; names that start with it come first.
    private func ranked(_ models: [T3Model], favorites: Set<String>) -> [T3Model] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let words = needle.split(separator: " ").map(String.init)
        let providerNames = Dictionary(uniqueKeysWithValues: store.catalog.providers.map { ($0.instanceId, $0.displayName.lowercased()) })
        let scored = models.enumerated().compactMap { index, model -> (Double, Int, T3Model)? in
            let name = model.name.lowercased()
            let haystack = [name, model.slug.lowercased(), model.subProvider?.lowercased() ?? "", providerNames[model.instanceId] ?? "", model.driver.lowercased()]
                .joined(separator: " ")
            guard words.allSatisfy({ haystack.contains($0) }) else { return nil }
            var score: Double
            if name.hasPrefix(needle) || model.triggerName.lowercased().hasPrefix(needle) { score = 0 }
            else if name.split(whereSeparator: { " -./".contains($0) }).contains(where: { $0.hasPrefix(needle) }) { score = 1 }
            else if name.contains(needle) { score = 2 }
            else { score = 3 }
            if favorites.contains(model.id) { score -= 0.5 }
            if model.isLegacy { score += 0.25 }
            return (score, index, model)
        }
        return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    /// The first nine models answer ⌘1–⌘9.
    private var jumpModels: [T3Model] {
        rows.compactMap { if case let .model(model) = $0 { return model } else { return nil } }.prefix(9).map { $0 }
    }

    private var optionRows: [OptionRow] {
        guard let model = store.model else { return [] }
        var result: [OptionRow] = []
        if let reasoning = model.reasoning {
            switch reasoning.kind {
            case .select: result += reasoning.selectableChoices.map { .level(reasoning, $0) }
            case .boolean: result += [.onOff(reasoning, true), .onOff(reasoning, false)]
            }
        }
        for descriptor in model.otherOptions {
            result.append(descriptor.kind == .boolean ? .toggle(descriptor) : .menu(descriptor))
        }
        return result
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !isSearching {
                    rail
                    Rectangle().fill(Palette.border).frame(width: 1)
                }
                listColumn
                Rectangle().fill(Palette.border).frame(width: 1)
                optionsColumn
            }
            .frame(maxHeight: .infinity)
            footer
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: Self.width, height: height)
        .background(Palette.background)
        .clipped()
        .background(shortcuts)
        .onAppear(perform: open)
        .onChange(of: query) { _, _ in
            area = .list
            highlighted = rows.first?.id
        }
        .onChange(of: store.catalog) { _, _ in
            if !rows.contains(where: { $0.id == highlighted }) { highlighted = rows.first?.id }
        }
    }

    private func open() {
        store.refreshCatalog()
        let favorites = store.catalog.favoriteKeys
        let hasFavorite = readyProviders.contains { $0.models.contains { favorites.contains($0.id) } }
        if lockedDriver != nil, let instanceId = store.model?.instanceId {
            // In a thread, open on its provider.
            tab = .provider(instanceId)
        } else if hasFavorite {
            tab = .favorites
        } else if let instanceId = store.model?.instanceId ?? readyProviders.first?.instanceId {
            tab = .provider(instanceId)
        }
        // The selected model's older siblings open expanded, so it's visible.
        if let model = store.model, model.isLegacy, !favorites.contains(model.id) { expandedLegacy.insert(model.instanceId) }
        highlighted = rows.first { $0.id == store.modelKey }?.id ?? rows.first?.id
        DispatchQueue.main.async { searchFocused = true }
    }

    // MARK: Provider rail

    private var rail: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 4) {
                railButton(tab: .favorites, help: "Favorites", enabled: true) {
                    LucideIcon("star", size: 18, filled: true)
                        .foregroundStyle(Theme.text)
                }
                Rectangle().fill(Palette.border).frame(height: 1)
                ForEach(store.catalog.providers) { provider in
                    railButton(
                        tab: .provider(provider.instanceId),
                        help: !provider.ready
                            ? "\(provider.displayName): \(provider.statusMessage ?? "Not ready.")"
                            : selectable(provider)
                                ? provider.displayName
                                : "\(provider.displayName) is unavailable in this thread. Start a new chat to switch providers.",
                        enabled: selectable(provider)
                    ) {
                        ProviderIcon(provider: provider.driver, size: 20)
                    }
                }
            }
            .padding(4)
        }
        .frame(width: railWidth)
    }

    private func railButton<Label: View>(tab target: Tab, help: String, enabled: Bool, @ViewBuilder label: @escaping () -> Label) -> some View {
        RailButton(selected: tab == target, enabled: enabled, namespace: namespace, action: { show(target) }, label: label)
            .help(help)
    }

    // MARK: Model list

    private var listColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                LucideIcon("search", size: 14 * Theme.scale)
                    .foregroundStyle(Theme.tertiary)
                TextField("", text: $query, prompt: Text("Search models...").foregroundStyle(Theme.tertiary))
                    .textFieldStyle(.plain)
                    .font(Theme.ui(size: 13.5))
                    .foregroundStyle(Theme.text)
                    .focused($searchFocused)
                    .onKeyPress(phases: [.down, .repeat], action: handleKey)
            }
            .padding(.horizontal, 12)
            .frame(height: 41)
            Rectangle().fill(Palette.border).frame(height: 1)

            let rows = rows
            let jumps = Dictionary(uniqueKeysWithValues: jumpModels.enumerated().map { ($1.id, "⌘\($0 + 1)") })
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(rows) { row in
                            rowView(row, jump: jumps[row.id]).id(row.id)
                        }
                        if rows.isEmpty {
                            Text(tab == .favorites && !isSearching ? "No favorites yet" : "No models found")
                                .font(Theme.ui(size: 13))
                                .foregroundStyle(Theme.tertiary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 22)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .onChange(of: highlighted) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func rowView(_ row: Row, jump: String?) -> some View {
        let isHighlighted = row.id == highlighted && area == .list
        switch row {
        case let .model(model):
            ModelRow(
                model: model,
                selected: model.id == store.modelKey,
                favorite: store.isFavorite(model),
                starOnHoverOnly: tab == .favorites && !isSearching,
                highlighted: isHighlighted,
                jump: jump,
                height: rowHeight,
                starColor: Palette.star,
                newColor: Palette.new,
                hoverColor: Palette.hover,
                onHover: { highlight(row.id) },
                onPick: { choose(model) },
                onToggleFavorite: { store.toggleFavorite(model) }
            )
        case let .legacyToggle(instanceId, expanded):
            Text(expanded ? "Show less" : "Show more")
                .font(Theme.ui(size: 13.5))
                .foregroundStyle(isHighlighted ? Theme.text : Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: rowHeight)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHighlighted ? Palette.hover : .clear))
                .contentShape(Rectangle())
                .onHover { if $0 { highlight(row.id) } }
                .onTapGesture { toggleLegacy(instanceId) }
        }
    }

    // MARK: Options column

    private var optionsColumn: some View {
        let model = store.model
        let rows = optionRows
        let others = model?.otherOptions ?? []
        let heading = model?.reasoning?.label ?? (others.isEmpty ? "Effort" : "Options")
        let levelCount = rows.count - others.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(heading)
                    .font(Theme.ui(size: 13.5))
                    .foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
                Text(model?.triggerName ?? "")
                    .font(Theme.ui(size: 11.5))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 12)
            .frame(height: 41)
            Rectangle().fill(Palette.border).frame(height: 1).padding(.horizontal, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if rows.isEmpty {
                        Text("No effort levels")
                            .font(Theme.ui(size: 13.5))
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: rowHeight)
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index == levelCount, levelCount > 0 {
                            Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 3)
                        }
                        optionRowView(row, index: index)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, 6)
            }
        }
        .frame(width: optionsWidth)
        .animation(Motion.quick, value: store.modelKey)
    }

    @ViewBuilder
    private func optionRowView(_ row: OptionRow, index: Int) -> some View {
        if let model = store.model {
            let focused = (area == .options && optionIndex == index) || hoveredOption == row.id
            let background = RoundedRectangle(cornerRadius: 6, style: .continuous).fill(focused ? Palette.hover : .clear)
            Group {
                switch row {
                case let .level(descriptor, choice):
                    let selected = store.value(of: descriptor, for: model) == .string(choice.id)
                    levelRow(label: choice.label, selected: selected, isDefault: choice.isDefault)
                        .help(choice.description ?? "")
                case let .onOff(descriptor, value):
                    levelRow(label: value ? "On" : "Off", selected: store.value(of: descriptor, for: model) == .bool(value), isDefault: false)
                case let .menu(descriptor):
                    let current = store.value(of: descriptor, for: model)?.stringValue
                    Menu {
                        ForEach(descriptor.selectableChoices) { choice in
                            Button {
                                store.setOption(descriptor, to: .string(choice.id))
                            } label: {
                                if choice.id == current { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            optionText(label: descriptor.label, value: descriptor.choices.first { $0.id == current }?.label ?? "")
                            LucideIcon("chevron-right", size: 12 * Theme.scale, lineWidth: 2.5)
                                .foregroundStyle(Theme.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                case let .toggle(descriptor):
                    let on = store.value(of: descriptor, for: model) == .bool(true)
                    HStack(spacing: 6) {
                        optionText(label: descriptor.label, value: on ? "On" : "Off")
                        Toggle("", isOn: Binding(get: { on }, set: { store.setOption(descriptor, to: .bool($0)) }))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .contentShape(Rectangle())
            .onHover { hoveredOption = $0 ? row.id : (hoveredOption == row.id ? nil : hoveredOption) }
            .onTapGesture { activate(row) }
            .animation(Motion.quick, value: focused)
        }
    }

    private func levelRow(label: String, selected: Bool, isDefault: Bool) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(Theme.ui(size: 13.5))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: 0)
            if selected {
                LucideIcon("check", size: 14 * Theme.scale, lineWidth: 2.5)
                    .foregroundStyle(Theme.text)
            } else if isDefault {
                Text("Default")
                    .font(Theme.ui(size: 11.5))
                    .foregroundStyle(Theme.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
    }

    private func optionText(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(Theme.ui(size: 11.5))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            Text(value)
                .font(Theme.ui(size: 13.5))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Footer (speed, Ultracode)

    @ViewBuilder
    private var footer: some View {
        let model = store.model
        let notice = store.pickerNotice ?? (store.catalog.isLive ? nil : "T3 Code isn't reachable. Showing its saved models.")
        let hasSpeed = model?.serviceTier != nil || model?.fastMode != nil
        if hasSpeed || model?.ultracode != nil || notice != nil {
            VStack(spacing: 0) {
                Rectangle().fill(Palette.border).frame(height: 1)
                HStack(spacing: 8) {
                    if let model {
                        if let tier = model.serviceTier {
                            let current = store.value(of: tier, for: model)?.stringValue
                            SegmentGroup {
                                ForEach(tier.selectableChoices) { choice in
                                    Segment(label: choice.label, bolts: Self.bolts(choice.label), checked: choice.id == current) {
                                        store.setOption(tier, to: .string(choice.id))
                                    }
                                    .help(choice.description ?? "")
                                }
                            }
                        } else if let fast = model.fastMode {
                            let on = store.value(of: fast, for: model) == .bool(true)
                            SegmentGroup {
                                Segment(label: "Standard", bolts: 0, checked: !on) { store.setOption(fast, to: .bool(false)) }
                                Segment(label: "Fast", bolts: 1, checked: on) { store.setOption(fast, to: .bool(true)) }
                            }
                        }
                        if let ultracode = model.ultracode {
                            let on = store.value(of: ultracode, for: model) == .bool(true)
                            SegmentGroup {
                                Segment(label: ultracode.label, symbol: "workflow", checked: on) {
                                    store.setOption(ultracode, to: .bool(!on))
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if let notice {
                        Text(notice)
                            .font(Theme.ui(size: 11.5))
                            .foregroundStyle(store.pickerNotice == nil ? Theme.tertiary : Theme.warningText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            }
    }

    private static func bolts(_ label: String) -> Int {
        label == "Ultrafast" ? 2 : (label == "Fast" ? 1 : 0)
    }

    // MARK: Keyboard

    /// ⌘1–⌘9 pick a model; ⌘⇧↑ and ⌘⇧↓ switch provider, as in T3 Code.
    private var shortcuts: some View {
        ZStack {
            ForEach(1 ... 9, id: \.self) { number in
                Button("") { jump(number - 1) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
            }
            Button("") { stepProvider(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .shift])
            Button("") { stepProvider(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .shift])
        }
        .buttonStyle(.plain)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.command) || press.modifiers.contains(.control) { return .ignored }
        switch area {
        case .list:
            switch press.key {
            case .downArrow: moveHighlight(1); return .handled
            case .upArrow: moveHighlight(-1); return .handled
            case .return: activateHighlighted(); return .handled
            case .tab: enterOptions(); return .handled
            case .rightArrow:
                // Only with nothing typed, so the arrow still moves through search text.
                guard query.isEmpty else { return .ignored }
                if let row = rows.first(where: { $0.id == highlighted }), case let .model(model) = row, model.id != store.modelKey {
                    choose(model)
                } else {
                    enterOptions()
                }
                return .handled
            default: return .ignored
            }
        case .options:
            let rows = optionRows
            switch press.key {
            case .downArrow: optionIndex = min(optionIndex + 1, max(rows.count - 1, 0)); return .handled
            case .upArrow: optionIndex = max(optionIndex - 1, 0); return .handled
            case .leftArrow, .tab: area = .list; return .handled
            case .return, .space:
                if rows.indices.contains(optionIndex) { activate(rows[optionIndex]) }
                return .handled
            default:
                // A typed letter finds a level by its label; nothing reaches the search field.
                if let letter = press.characters.lowercased().first, letter.isLetter || letter.isNumber {
                    let order = Array(rows.indices.dropFirst(optionIndex + 1)) + Array(rows.indices.prefix(optionIndex + 1))
                    if let match = order.first(where: { index in
                        if case let .level(_, choice) = rows[index] { return choice.label.lowercased().hasPrefix(String(letter)) }
                        return false
                    }) {
                        optionIndex = match
                    }
                }
                return .handled
            }
        }
    }

    private func highlight(_ id: String) {
        highlighted = id
        area = .list
    }

    private func moveHighlight(_ delta: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == highlighted } ?? (delta > 0 ? -1 : rows.count)
        highlighted = rows[min(max(current + delta, 0), rows.count - 1)].id
    }

    private func activateHighlighted() {
        guard let row = rows.first(where: { $0.id == highlighted }) ?? rows.first else { return }
        switch row {
        case let .model(model): choose(model)
        case let .legacyToggle(instanceId, _): toggleLegacy(instanceId)
        }
    }

    private func toggleLegacy(_ instanceId: String) {
        withAnimation(Motion.quick) {
            if !expandedLegacy.insert(instanceId).inserted { expandedLegacy.remove(instanceId) }
        }
    }

    /// Picks the model and moves to its levels, leaving the picker open.
    private func choose(_ model: T3Model) {
        store.select(model: model)
        highlighted = model.id
        enterOptions()
    }

    private func enterOptions() {
        let rows = optionRows
        guard !rows.isEmpty, let model = store.model else { return }
        optionIndex = rows.firstIndex { row in
            if case let .level(descriptor, choice) = row { return store.value(of: descriptor, for: model) == .string(choice.id) }
            if case let .onOff(descriptor, value) = row { return store.value(of: descriptor, for: model) == .bool(value) }
            return false
        } ?? 0
        area = .options
        searchFocused = true
    }

    private func activate(_ row: OptionRow) {
        guard let model = store.model else { return }
        switch row {
        case let .level(descriptor, choice):
            store.setOption(descriptor, to: .string(choice.id))
        case let .onOff(descriptor, value):
            store.setOption(descriptor, to: .bool(value))
        case let .toggle(descriptor):
            store.setOption(descriptor, to: .bool(store.value(of: descriptor, for: model) != .bool(true)))
        case let .menu(descriptor):
            // From the keyboard, step to the next choice; the mouse opens the menu.
            let choices = descriptor.selectableChoices
            guard !choices.isEmpty else { return }
            let current = choices.firstIndex { .string($0.id) == store.value(of: descriptor, for: model) } ?? -1
            store.setOption(descriptor, to: .string(choices[(current + 1) % choices.count].id))
        }
        searchFocused = true
    }

    private func show(_ target: Tab) {
        withAnimation(Motion.pop) { tab = target }
        if !query.isEmpty { query = "" }
        area = .list
        highlighted = rows.first { $0.id == store.modelKey }?.id ?? rows.first?.id
        searchFocused = true
    }

    private func stepProvider(_ delta: Int) {
        let tabs: [Tab] = [.favorites] + readyProviders.map { .provider($0.instanceId) }
        let index = tabs.firstIndex(of: tab) ?? (delta > 0 ? -1 : tabs.count)
        show(tabs[(index + delta + tabs.count) % tabs.count])
    }

    private func jump(_ index: Int) {
        let models = jumpModels
        guard models.indices.contains(index) else { return }
        choose(models[index])
    }
}

// MARK: - Pieces

private struct RailButton<Label: View>: View {
    let selected: Bool
    let enabled: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering && enabled ? Theme.hover : .clear))
                .overlay(alignment: .trailing) {
                    if selected {
                        Capsule()
                            .fill(Theme.accent)
                            .frame(width: 3, height: 20)
                            .matchedGeometryEffect(id: "rail-indicator", in: namespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

private struct ModelRow: View {
    let model: T3Model
    let selected: Bool
    let favorite: Bool
    let starOnHoverOnly: Bool
    let highlighted: Bool
    let jump: String?
    let height: CGFloat
    let starColor: Color
    let newColor: Color
    let hoverColor: Color
    let onHover: () -> Void
    let onPick: () -> Void
    let onToggleFavorite: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            ProviderIcon(provider: model.driver, size: 16)
            Text(model.displayName)
                .font(Theme.ui(size: 13.5))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if selected {
                LucideIcon("check", size: 14 * Theme.scale, lineWidth: 2.5)
                    .foregroundStyle(Theme.secondary)
            }
            if let subProvider = model.subProvider {
                Text(subProvider)
                    .font(Theme.ui(size: 11.5))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            if model.isNew {
                Text("NEW")
                    .font(Theme.ui(size: 8.5, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(newColor)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 3).fill(newColor.opacity(0.15)))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(newColor.opacity(0.35), lineWidth: 1))
            }
            Spacer(minLength: 4)
            Button(action: onToggleFavorite) {
                LucideIcon("star", size: 13 * Theme.scale, filled: favorite)
                    .foregroundStyle(favorite ? starColor : Theme.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity((favorite && !starOnHoverOnly) || hovering || highlighted ? 1 : 0)
            .help(favorite ? "Remove from favorites" : "Add to favorites")
            if let jump {
                Text(jump)
                    .font(Theme.ui(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 4)
                    .frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.muted))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(highlighted ? hoverColor : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
        .onHover { inside in
            hovering = inside
            if inside { onHover() }
        }
        .animation(Motion.quick, value: highlighted)
    }
}

private struct SegmentGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.muted))
    }
}

private struct Segment: View {
    let label: String
    var bolts = 0
    var symbol: String?
    let checked: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if bolts > 0 { SpeedBolt(ultra: bolts > 1, size: 12 * Theme.scale) }
                if let symbol { LucideIcon(symbol, size: 12 * Theme.scale) }
                Text(label).font(Theme.ui(size: 11.5))
            }
            .foregroundStyle(checked || hovering ? Theme.text : Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(checked ? Theme.selected : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: checked)
        .animation(Motion.quick, value: hovering)
    }
}

/// The bolt T3 Code shows for Fast. For Ultrafast it draws, as T3 Code does,
/// an outlined bolt 3pt behind a filled one, with a gap cut around the front bolt.
struct SpeedBolt: View {
    var ultra = false
    var size: CGFloat = 12

    var body: some View {
        if ultra {
            let unit = size / 24 // lucide draws on a 24pt grid with 2pt strokes
            let bolt = LucideShape(name: "zap")
            ZStack(alignment: .topLeading) {
                bolt.stroke(style: StrokeStyle(lineWidth: Theme.iconStroke * unit, lineCap: .round, lineJoin: .round))
                    .frame(width: size, height: size)
                    .offset(x: size / 4)
                bolt.stroke(style: StrokeStyle(lineWidth: 4 * unit, lineCap: .round, lineJoin: .round))
                    .frame(width: size, height: size)
                    .blendMode(.destinationOut)
                bolt.fill()
                    .frame(width: size, height: size)
            }
            .frame(width: size * 1.25, height: size, alignment: .topLeading)
            .compositingGroup()
        } else {
            LucideIcon("zap", size: size, filled: true)
        }
    }
}
