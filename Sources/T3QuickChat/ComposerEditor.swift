import AppKit
import Combine
import SwiftUI

/// T3 Code writes an attached file into the message text as a link to a context record:
/// `[notes.txt](t3-context://v1/file/file_<id>)`, with `!` in front for an image. The composer
/// shows each one as an inline chip, and the draft string holds this markup.
enum ContextReference {
    static let pattern = try! NSRegularExpression(
        pattern: #"(!?)\[([^\[\]\n]{0,512})\]\(t3-context://v1/([a-z][a-z0-9-]{0,39})/([A-Za-z0-9_-]{1,128})\)"#
    )

    struct Match {
        let range: NSRange
        let label: String
        let kind: String
        let contextId: String
    }

    static func matches(in text: String) -> [Match] {
        let string = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: string.length)).map {
            Match(
                range: $0.range,
                label: string.substring(with: $0.range(at: 2)),
                kind: string.substring(with: $0.range(at: 3)),
                contextId: string.substring(with: $0.range(at: 4))
            )
        }
    }

    static func contextIds(in text: String) -> Set<String> { Set(matches(in: text).map(\.contextId)) }

    /// The text with every reference taken out, to tell whether anything else was written.
    static func stripped(_ text: String) -> String {
        pattern.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
    }

    static func removing(contextId: String, from text: String) -> String {
        var result = text as NSString
        for match in matches(in: text).reversed() where match.contextId == contextId {
            var range = match.range
            // Take the space that followed the chip with it.
            if NSMaxRange(range) < result.length, result.character(at: NSMaxRange(range)) == 0x20 { range.length += 1 }
            result = result.replacingCharacters(in: range, with: "") as NSString
        }
        return result as String
    }
}

/// An inline chip: an attachment, a mentioned file or folder, or a skill. `markup` is what
/// it stands for in the message text.
final class ChipAttachment: NSTextAttachment {
    let markup: String

    convenience init(_ attachment: ComposerAttachment) {
        self.init(markup: attachment.markup, title: attachment.name, symbol: attachment.isImage ? "image" : "file-text", thumbnail: attachment.thumbnail)
    }

    convenience init(mention path: String, isDirectory: Bool) {
        self.init(markup: ComposerMarkup.fileLink(path: path), title: (path as NSString).lastPathComponent, symbol: isDirectory ? "folder" : "file")
    }

    convenience init(skill name: String, displayName: String) {
        self.init(markup: ComposerMarkup.skill(name: name), title: displayName, symbol: "wand-sparkles")
    }

    init(markup: String, title: String, symbol: String, thumbnail: NSImage? = nil) {
        self.markup = markup
        super.init(data: nil, ofType: nil)
        let chip = ChipAttachment.render(name: title, thumbnail: thumbnail, symbol: symbol)
        image = chip
        bounds = CGRect(x: 0, y: -5, width: chip.size.width, height: chip.size.height)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not coded") }

    private static func render(name: String, thumbnail: NSImage?, symbol: String) -> NSImage {
        let font = Theme.nsUI(size: 12.5, weight: .medium)
        let shown = name.count > 30 ? "\(name.prefix(16))…\(name.suffix(11))" : name
        let text = NSAttributedString(string: shown, attributes: [.font: font, .foregroundColor: Theme.nsColor("text")])
        let textSize = text.size()
        let iconSide = (13 * Theme.scale).rounded()
        let size = NSSize(width: ceil(7 + iconSide + 5 + textSize.width + 8), height: max(21, ceil(textSize.height + 5)))
        let fill = Theme.nsColor("secondary"), stroke = Theme.nsColor("border"), iconColor = Theme.nsColor("iconMuted")
        return NSImage(size: size, flipped: false) { rect in
            let body = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            fill.setFill()
            body.fill()
            stroke.setStroke()
            body.lineWidth = 1
            body.stroke()

            let iconRect = NSRect(x: 7, y: (rect.height - iconSide) / 2, width: iconSide, height: iconSide)
            if let thumbnail {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: iconRect, xRadius: 3, yRadius: 3).addClip()
                let side = min(thumbnail.size.width, thumbnail.size.height)
                let source = NSRect(x: (thumbnail.size.width - side) / 2, y: (thumbnail.size.height - side) / 2, width: side, height: side)
                thumbnail.draw(in: iconRect, from: source, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
            } else if let context = NSGraphicsContext.current?.cgContext {
                // Lucide draws on a 24pt grid with y down; this context has y up.
                context.saveGState()
                context.translateBy(x: iconRect.minX, y: iconRect.maxY)
                context.scaleBy(x: iconSide / 24, y: -iconSide / 24)
                context.addPath(LucideShape.unitPath(symbol).cgPath)
                context.setStrokeColor(iconColor.cgColor)
                context.setLineWidth(Theme.iconStroke)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.strokePath()
                context.restoreGState()
            }
            text.draw(at: NSPoint(x: iconRect.maxX + 5, y: (rect.height - textSize.height) / 2))
            return true
        }
    }

}

/// The composer's text view: Return sends, files and images dropped on it land where they're
/// dropped, and pasted text arrives unstyled.
final class ComposerTextView: NSTextView {
    var onReturn: (NSEvent.ModifierFlags, Bool) -> Bool = { _, _ in false }
    var onEditLastQueued: () -> Bool = { false }
    var onCancel: () -> Void = {}
    var onFocus: () -> Void = {}
    var onDropFiles: ([URL]) -> Void = { _ in }
    var onDropImage: (Data) -> Void = { _ in }
    var onDragTargeted: (Bool) -> Void = { _ in }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus() }
        return became
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func keyDown(with event: NSEvent) {
        guard isEditable else { return super.keyDown(with: event) }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.keyCode == 126, modifiers == .option, !hasMarkedText(), !event.isARepeat, onEditLastQueued() { return }
        // Handle Return and keypad Enter before the text system interprets their modifiers.
        if (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() {
            if onReturn(modifiers, event.isARepeat) { return }
            if modifiers == .shift || modifiers == .option {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
        }
        super.keyDown(with: event)
    }

    // MARK: Drops

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .png, .tiff]
    }

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func imageData(_ info: NSDraggingInfo) -> Data? {
        let pasteboard = info.draggingPasteboard
        guard !(pasteboard.types ?? []).contains(.string) else { return nil }
        return pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
    }

    private func carriesAttachment(_ info: NSDraggingInfo) -> Bool {
        !fileURLs(info).isEmpty || imageData(info) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard carriesAttachment(sender) else { return super.draggingEntered(sender) }
        onDragTargeted(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard carriesAttachment(sender) else { return super.draggingUpdated(sender) }
        // Show where the chip will land.
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        setSelectedRange(NSRange(location: index, length: 0))
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragTargeted(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        carriesAttachment(sender) ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard carriesAttachment(sender) else { return super.performDragOperation(sender) }
        onDragTargeted(false)
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        setSelectedRange(NSRange(location: index, length: 0))
        let urls = fileURLs(sender)
        if !urls.isEmpty {
            onDropFiles(urls)
        } else if let data = imageData(sender) {
            onDropImage(data)
        }
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        onDragTargeted(false)
    }
}

/// The message field. It keeps `store.draft` (text with reference markup) in step with what's
/// shown (text with chips), and grows with its content up to `maxHeight`.
struct ComposerEditor: NSViewRepresentable {
    @ObservedObject var store: ChatStore
    var onFocus: () -> Void
    var onDragTargeted: (Bool) -> Void
    var onDropped: () -> Void
    @Binding var height: CGFloat
    /// `Theme.revision` when the parent drew; a change restyles the text.
    var styleRevision = Theme.revision

    /// T3 Code's prompt font.
    static var font: NSFont { Theme.nsPrompt }
    static var lineHeight: CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: font)) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder

        let textView = ComposerTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = true // chips are text attachments
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.insertionPointColor = Theme.nsColor("focus")
        textView.typingAttributes = Coordinator.baseAttributes
        scroll.documentView = textView

        context.coordinator.attach(to: textView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.restyleIfNeeded()
        context.coordinator.syncFromStore()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        private weak var textView: ComposerTextView?
        private var focusSubscription: AnyCancellable?
        /// What the text view currently serializes to; a different `store.draft` is an outside change.
        private var shown = ""

        static var baseAttributes: [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            return [.font: ComposerEditor.font, .foregroundColor: Theme.nsColor("text"), .paragraphStyle: paragraph]
        }

        private var appliedStyle: Int?

        /// After T3 Code's theme or fonts change, rebuilds the text and its chips in the new style.
        func restyleIfNeeded() {
            guard let textView, appliedStyle != parent.styleRevision else { return }
            let first = appliedStyle == nil
            appliedStyle = parent.styleRevision
            textView.insertionPointColor = Theme.nsColor("focus")
            textView.typingAttributes = Self.baseAttributes
            if !first { shown = "\u{0}" } // makes syncFromStore rebuild from the draft
        }

        init(_ parent: ComposerEditor) { self.parent = parent }

        func attach(to textView: ComposerTextView) {
            self.textView = textView
            let store = parent.store
            textView.onReturn = { [weak self] modifiers, repeated in
                guard let store = self?.parent.store else { return false }
                let preferences = store.composerPreferences
                if store.editingQueuedMessageID != nil {
                    guard modifiers == preferences.sendModifiers(for: store.draft) else { return false }
                    if !repeated { store.submit() }
                    return true
                }
                if modifiers.isEmpty, let item = store.highlightedCommand {
                    if !repeated { store.selectCommand(item) }
                    return true
                }
                let alternate = store.showsFollowUpActions && modifiers == preferences.alternateModifiers(for: store.draft)
                if modifiers == [.command, .shift], (!alternate || !store.canSubmit) {
                    if repeated || store.sendFirstQueued() { return true }
                }
                guard alternate || modifiers == preferences.sendModifiers(for: store.draft) else { return false }
                if !repeated { store.submit(mode: store.dispatchMode(alternate: alternate)) }
                return true
            }
            textView.onEditLastQueued = { [weak self] in self?.parent.store.editLastQueued() ?? false }
            textView.onFocus = { [weak self] in self?.parent.onFocus() }
            textView.onDragTargeted = { [weak self] targeted in self?.parent.onDragTargeted(targeted) }
            textView.onDropFiles = { [weak self] urls in
                store.attach(urls: urls)
                self?.parent.onDropped()
            }
            textView.onDropImage = { [weak self] data in
                store.attach(imageData: data)
                self?.parent.onDropped()
            }
            store.insertChips = { [weak self] attachments in self?.insert(attachments) }
            store.applyCommand = { [weak self] insertion in self?.apply(insertion) }
            focusSubscription = store.focusRequests.sink { [weak textView] in
                DispatchQueue.main.async {
                    guard let textView, let window = textView.window else { return }
                    window.makeFirstResponder(textView)
                }
            }
            syncFromStore()
        }

        // MARK: Store → view

        func syncFromStore() {
            guard let textView else { return }
            let store = parent.store
            textView.isEditable = store.editingQueuedMessageID == nil || !store.isUpdatingQueue
            guard store.draft != shown else { return }
            let draft = parent.store.draft
            let content = NSMutableAttributedString(string: draft, attributes: Self.baseAttributes)
            let byContext = Dictionary(parent.store.attachments.map { ($0.contextId, $0) }, uniquingKeysWith: { first, _ in first })
            for (range, token) in ComposerMarkup.tokens(in: draft, skills: parent.store.knownSkillNames).reversed() {
                let replacement: NSAttributedString
                switch token {
                case let .attachment(match):
                    if let attachment = byContext[match.contextId] {
                        replacement = chip(for: attachment)
                    } else if parent.store.editingQueuedMessageID != nil {
                        let markup = (draft as NSString).substring(with: range)
                        replacement = chip(ChipAttachment(markup: markup, title: match.label,
                                                          symbol: match.kind == "image" ? "image" : "file-text"))
                    } else {
                        // An attachment that's gone leaves its name as plain text.
                        replacement = NSAttributedString(string: match.label, attributes: Self.baseAttributes)
                    }
                case let .file(path):
                    replacement = chip(ChipAttachment(mention: path, isDirectory: path.hasSuffix("/")))
                case let .skill(name):
                    replacement = chip(ChipAttachment(skill: name, displayName: name))
                }
                content.replaceCharacters(in: range, with: replacement)
            }
            textView.textStorage?.setAttributedString(content)
            textView.typingAttributes = Self.baseAttributes
            textView.setSelectedRange(NSRange(location: content.length, length: 0))
            shown = serialize()
            if shown != draft { parent.store.draftEdited(shown) }
            reportHeight()
        }

        private func chip(for attachment: ComposerAttachment) -> NSAttributedString {
            chip(ChipAttachment(attachment))
        }

        private func chip(_ attachment: ChipAttachment) -> NSAttributedString {
            let chip = NSMutableAttributedString(attachment: attachment)
            chip.addAttributes(Self.baseAttributes, range: NSRange(location: 0, length: chip.length))
            return chip
        }

        // MARK: "/" commands, "$" skills, "@" files

        /// The trigger word's range in the text view, while the menu is up.
        private var triggerRange: NSRange?
        /// The word the menu was dismissed on with Escape; it stays closed until the word changes.
        private var dismissed: (location: Int, token: String)?

        private func updateTrigger() {
            guard let textView else { return }
            let selection = textView.selectedRange()
            let string = textView.string as NSString
            guard selection.length == 0, selection.location <= string.length else {
                triggerRange = nil
                publish(nil)
                return
            }
            func breaks(_ unit: unichar) -> Bool {
                unit == 0xFFFC || (UnicodeScalar(unit).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false)
            }
            var start = selection.location
            while start > 0, !breaks(string.character(at: start - 1)) { start -= 1 }
            var end = selection.location
            while end < string.length, !breaks(string.character(at: end)) { end += 1 }
            let token = string.substring(with: NSRange(location: start, length: selection.location - start))
            let word = string.substring(with: NSRange(location: start, length: end - start))
            // "At the start" ignores leading whitespace, as the message is trimmed when sent.
            let atStart = string.substring(to: start).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            if let dismissed, dismissed.location != start || dismissed.token != token { self.dismissed = nil }
            guard dismissed == nil, let trigger = ComposerTrigger.detect(token: token, word: word, atStart: atStart) else {
                triggerRange = nil
                publish(nil)
                return
            }
            triggerRange = NSRange(location: start, length: selection.location - start)
            publish(trigger)
        }

        /// Tells the store on the next run-loop turn, so it never changes inside a view update.
        private func publish(_ trigger: ComposerTrigger?) {
            let store = parent.store
            DispatchQueue.main.async { store.setTrigger(trigger) }
        }

        private func dismissMenu() {
            guard let textView, let range = triggerRange else { return }
            dismissed = (range.location, (textView.string as NSString).substring(with: range))
            triggerRange = nil
            publish(nil)
        }

        /// Replaces the trigger word with what was picked from the menu.
        private func apply(_ insertion: CommandInsertion) {
            guard let textView, let storage = textView.textStorage, var range = triggerRange,
                  NSMaxRange(range) <= storage.length else { return }
            let replacement = NSMutableAttributedString()
            let space = NSAttributedString(string: " ", attributes: Self.baseAttributes)
            switch insertion {
            case .remove:
                break
            case let .text(text):
                replacement.append(NSAttributedString(string: text, attributes: Self.baseAttributes))
            case let .skill(name, displayName):
                replacement.append(chip(ChipAttachment(skill: name, displayName: displayName)))
                replacement.append(space)
            case let .mention(path, isDirectory):
                replacement.append(chip(ChipAttachment(mention: path, isDirectory: isDirectory)))
                replacement.append(space)
            }
            // A replacement ending in a space takes the place of one already there.
            if replacement.string.hasSuffix(" "), NSMaxRange(range) < storage.length,
               (storage.string as NSString).character(at: NSMaxRange(range)) == 0x20 {
                range.length += 1
            }
            triggerRange = nil
            guard textView.shouldChangeText(in: range, replacementString: replacement.string) else { return }
            storage.replaceCharacters(in: range, with: replacement)
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: range.location + replacement.length, length: 0))
            textView.typingAttributes = Self.baseAttributes
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            updateTrigger()
        }

        /// Puts chips at the cursor, spaced from the text around them as T3 Code does.
        private func insert(_ attachments: [ComposerAttachment]) {
            guard let textView, let storage = textView.textStorage, !attachments.isEmpty else { return }
            let range = textView.selectedRange()
            let insertion = NSMutableAttributedString()
            let space = NSAttributedString(string: " ", attributes: Self.baseAttributes)
            if range.location > 0 {
                let before = (storage.string as NSString).character(at: range.location - 1)
                if !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(before) ?? " ") { insertion.append(space) }
            }
            for (index, attachment) in attachments.enumerated() {
                if index > 0 { insertion.append(space) }
                insertion.append(chip(for: attachment))
            }
            insertion.append(space)
            guard textView.shouldChangeText(in: range, replacementString: insertion.string) else { return }
            storage.replaceCharacters(in: range, with: insertion)
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: range.location + insertion.length, length: 0))
            textView.typingAttributes = Self.baseAttributes
        }

        // MARK: View → store

        private func serialize() -> String {
            guard let storage = textView?.textStorage else { return "" }
            var result = ""
            let string = storage.string as NSString
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if let chip = value as? ChipAttachment {
                    result += chip.markup
                } else {
                    result += string.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
                }
            }
            return result
        }

        func textDidChange(_ notification: Notification) {
            textView?.typingAttributes = Self.baseAttributes
            shown = serialize()
            parent.store.draftEdited(shown)
            updateTrigger()
            reportHeight()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Return is handled in keyDown; the arrows, Tab and Escape also drive the menu.
            if parent.store.commandTrigger != nil {
                switch selector {
                case #selector(NSResponder.moveUp(_:)):
                    parent.store.moveCommandHighlight(-1)
                    return true
                case #selector(NSResponder.moveDown(_:)):
                    parent.store.moveCommandHighlight(1)
                    return true
                case #selector(NSResponder.insertTab(_:)):
                    if let item = parent.store.highlightedCommand {
                        parent.store.selectCommand(item)
                        return true
                    }
                case #selector(NSResponder.cancelOperation(_:)):
                    dismissMenu()
                    return true
                default:
                    break
                }
            }
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)):
                textView.window?.cancelOperation(nil)
                return true
            default:
                return false
            }
        }

        private func reportHeight() {
            guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let used = ceil(layoutManager.usedRect(for: container).height)
            let height = max(used, ComposerEditor.lineHeight)
            if abs(parent.height - height) > 0.5 {
                DispatchQueue.main.async { [parent] in
                    withAnimation(Motion.quick) { parent.height = height }
                }
            }
        }
    }
}

/// Message text for the transcript, with attachments, mentioned files and skills shown as tags.
enum ReferenceText {
    static func attributed(_ text: String, skills: Set<String> = []) -> AttributedString {
        var result = AttributedString()
        let string = text as NSString
        var cursor = 0
        for (range, token) in ComposerMarkup.tokens(in: text, skills: skills) {
            if range.location > cursor {
                result += AttributedString(string.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            }
            let label: String
            switch token {
            case let .attachment(match): label = match.label
            case let .file(path): label = (path as NSString).lastPathComponent
            case let .skill(name): label = "$\(name)"
            }
            var tag = AttributedString(" \(label) ")
            tag.backgroundColor = Theme.input
            tag.font = Theme.ui(size: 12.5, weight: .medium)
            result += tag
            cursor = NSMaxRange(range)
        }
        if cursor < string.length { result += AttributedString(string.substring(from: cursor)) }
        return result
    }
}
