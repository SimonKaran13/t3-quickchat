import AppKit
import SwiftUI

/// GitHub-flavoured Markdown, laid out the way T3 Code's chat renders it: headings, paragraphs
/// (single newlines kept as line breaks), nested bullet / ordered / task lists, block quotes and
/// GitHub alerts, horizontal rules, fenced code blocks with a language header and copy button,
/// and tables with row separators that fit the lane and scroll only when they must.
struct MarkdownText: View {
    let text: String
    /// One selection across the reply's text views: prose, code blocks and table cells.
    @State private var selection = ProseSelection()

    var body: some View {
        MarkdownBlocksView(blocks: MarkdownParser.parse(text), context: .root)
            .environment(\.proseSelection, selection)
    }
}

// MARK: - Metrics

/// T3 Code's chat CSS, scaled from its 15px prose to this bar's 13.5pt.
private enum MD {
    static let body: CGFloat = 13.5
    static let lineSpacing: CGFloat = 3.5
    static let blockGap: CGFloat = 9 // 0.65rem
    static let headingGap: CGFloat = 18 // 1.25rem above a heading
    static let itemGap: CGFloat = 4 // li + li
    static let gutter: CGFloat = 18 // list padding-inline-start
    static let quoteInset: CGFloat = 11
    static let tableFont: CGFloat = 12.6 // one step under prose
    static let cellPadX: CGFloat = 10.5
    static let cellPadY: CGFloat = 6.5
    static let headPadY: CGFloat = 8
    static let cellMaxWidth: CGFloat = 345 // 24rem
    static let codeFont: CGFloat = 11.5

    static var strong: Color { Theme.text }
    static var separator: Color { Theme.hairline }

    static func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: 18
        case 2: 16.2
        case 3: 14.4
        default: 12.6
        }
    }
}

// MARK: - Model

indirect enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case code(language: String, code: String)
    case list(MarkdownList)
    case quote([MarkdownBlock])
    case alert(kind: String, blocks: [MarkdownBlock])
    case table(MarkdownTable)
    case rule
}

struct MarkdownList {
    var ordered: Bool
    var start: Int
    var items: [MarkdownListItem]
}

struct MarkdownListItem {
    var checked: Bool?
    var blocks: [MarkdownBlock]
}

struct MarkdownTable {
    enum Align { case leading, center, trailing }
    var header: [String]
    var alignments: [Align]
    var rows: [[String]]
    var source: String
}

// MARK: - Parser

enum MarkdownParser {
    static func parse(_ text: String) -> [MarkdownBlock] {
        // Lines stay raw all the way down, so fenced code keeps its tabs (a copied Makefile
        // still works) even inside lists and quotes. Block tests read tabs as four spaces.
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        return parseBlocks(lines)
    }

    static func parseBlocks(_ lines: [String]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var i = 0

        func flushParagraph() {
            let joined = paragraph
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }

        while i < lines.count {
            let line = expandTabs(lines[i])
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // Fenced code.
            if let fence = fenceOpening(line) {
                flushParagraph()
                var code: [String] = []
                i += 1
                while i < lines.count {
                    let candidate = lines[i]
                    let t = expandTabs(candidate).trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(fence.marker), t.allSatisfy({ $0 == fence.marker.first }) {
                        i += 1
                        break
                    }
                    code.append(dropIndent(candidate, upTo: fence.indent))
                    i += 1
                }
                blocks.append(.code(language: fence.language, code: code.joined(separator: "\n")))
                continue
            }

            // Setext headings (a line of = or - under paragraph text).
            if !paragraph.isEmpty, indentation(line) < 4,
               trimmed.allSatisfy({ $0 == "=" }) || trimmed.allSatisfy({ $0 == "-" }) {
                let level = trimmed.first == "=" ? 1 : 2
                let title = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                paragraph = []
                blocks.append(.heading(level: level, text: title))
                i += 1
                continue
            }

            // ATX headings.
            if let heading = atxHeading(line) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            // Thematic break.
            if isRule(line) {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            // Table: a row with pipes followed by a delimiter row.
            if i + 1 < lines.count, line.contains("|"), let alignments = delimiterRow(expandTabs(lines[i + 1])) {
                let header = splitRow(line)
                if header.count == alignments.count {
                    flushParagraph()
                    var rows: [[String]] = []
                    var source = [line, lines[i + 1]]
                    i += 2
                    while i < lines.count {
                        let row = expandTabs(lines[i])
                        let t = row.trimmingCharacters(in: .whitespaces)
                        if t.isEmpty || !row.contains("|") || startsBlock(row) { break }
                        var cells = splitRow(row)
                        if cells.count < header.count {
                            cells += Array(repeating: "", count: header.count - cells.count)
                        } else if cells.count > header.count {
                            cells = Array(cells.prefix(header.count))
                        }
                        rows.append(cells)
                        source.append(row)
                        i += 1
                    }
                    blocks.append(.table(MarkdownTable(
                        header: header,
                        alignments: alignments,
                        rows: rows,
                        source: source.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
                    )))
                    continue
                }
            }

            // Block quote (and GitHub alerts).
            if quoteContent(line) != nil {
                flushParagraph()
                var inner: [String] = []
                while i < lines.count {
                    if let content = quoteContent(lines[i]) {
                        inner.append(content)
                    } else if !lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                              !startsBlock(lines[i]),
                              let last = inner.last, !last.trimmingCharacters(in: .whitespaces).isEmpty {
                        inner.append(lines[i]) // lazy continuation
                    } else {
                        break
                    }
                    i += 1
                }
                if let first = inner.first?.trimmingCharacters(in: .whitespaces),
                   let match = first.wholeMatch(of: #/\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]/#.ignoresCase()) {
                    blocks.append(.alert(kind: match.1.uppercased(), blocks: parseBlocks(Array(inner.dropFirst()))))
                } else {
                    blocks.append(.quote(parseBlocks(inner)))
                }
                continue
            }

            // Lists.
            if let marker = listMarker(line), paragraph.isEmpty || marker.canInterruptParagraph {
                flushParagraph()
                let (list, next) = parseList(lines, from: i, first: marker)
                blocks.append(.list(list))
                i = next
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    // MARK: Lists

    struct ListMarker {
        var indent: Int
        var ordered: Bool
        var number: Int
        var contentIndent: Int
        var content: String

        var canInterruptParagraph: Bool {
            !content.trimmingCharacters(in: .whitespaces).isEmpty && (!ordered || number == 1)
        }
    }

    static func listMarker(_ line: String) -> ListMarker? {
        let line = expandTabs(line)
        guard let match = line.wholeMatch(of: #/( *)([-*+]|\d{1,9}[.)])( +|$)(.*)/#) else { return nil }
        let indent = match.1.count
        let marker = String(match.2)
        var spacing = match.3.count
        var content = String(match.4)
        if spacing > 4 { // Indented code inside an item: keep one space as the separator.
            content = String(repeating: " ", count: spacing - 1) + content
            spacing = 1
        }
        let ordered = marker.first!.isNumber
        return ListMarker(
            indent: indent,
            ordered: ordered,
            number: ordered ? Int(marker.dropLast()) ?? 1 : 0,
            contentIndent: indent + marker.count + max(spacing, 1),
            content: content
        )
    }

    static func parseList(_ lines: [String], from start: Int, first: ListMarker) -> (MarkdownList, Int) {
        var items: [(marker: ListMarker, lines: [String])] = []
        var current = first
        var body: [String] = [first.content]
        // How much indentation the item's own lines carry. Normally the content column, but
        // models often nest with two spaces under `1. `, so the first shallower line sets it.
        var itemIndent: Int?
        var i = start + 1

        while i < lines.count {
            let line = lines[i]
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank {
                body.append("")
                i += 1
                continue
            }
            let indent = indentation(line)
            let previousBlank = body.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? false
            let width = itemIndent ?? current.contentIndent

            if indent >= width {
                body.append(dropIndent(line, upTo: width))
            } else if isRule(line) {
                break // `- - -` is a rule, not another item.
            } else if let marker = listMarker(line), indent <= current.indent + 1 {
                // A sibling item, or the start of a different list.
                guard marker.ordered == first.ordered else { break }
                items.append((current, body))
                current = marker
                body = [marker.content]
                itemIndent = nil
            } else if indent > current.indent {
                if itemIndent == nil { itemIndent = indent }
                body.append(dropIndent(line, upTo: indent))
            } else if !previousBlank, !startsBlock(line) {
                body.append(line.trimmingCharacters(in: .whitespaces)) // lazy continuation
            } else {
                break
            }
            i += 1
        }
        items.append((current, body))

        // Blank lines after the last item belong to whatever follows.
        var listItems: [MarkdownListItem] = []
        for (_, itemLines) in items {
            var itemLines = itemLines
            while let last = itemLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { itemLines.removeLast() }
            var checked: Bool?
            if let firstLine = itemLines.first,
               let task = firstLine.wholeMatch(of: #/\[([ xX])\](?: +(.*))?/#) {
                checked = task.1 != " "
                itemLines[0] = String(task.2 ?? "")
            }
            listItems.append(MarkdownListItem(checked: checked, blocks: parseBlocks(itemLines)))
        }
        return (MarkdownList(ordered: first.ordered, start: first.number, items: listItems), i)
    }

    // MARK: Line tests

    static func expandTabs(_ line: String) -> String {
        line.replacingOccurrences(of: "\t", with: "    ")
    }

    /// Leading indentation in columns, a tab counting as four.
    static func indentation(_ line: String) -> Int {
        var columns = 0
        for ch in line {
            if ch == " " { columns += 1 } else if ch == "\t" { columns += 4 } else { break }
        }
        return columns
    }

    /// Removes up to `count` columns of indentation; a tab only partly removed leaves spaces.
    static func dropIndent(_ line: String, upTo count: Int) -> String {
        var removed = 0
        var rest = Substring(line)
        while removed < count, let ch = rest.first, ch == " " || ch == "\t" {
            let width = ch == "\t" ? 4 : 1
            rest = rest.dropFirst()
            if removed + width > count {
                return String(repeating: " ", count: removed + width - count) + rest
            }
            removed += width
        }
        return String(rest)
    }

    static func fenceOpening(_ line: String) -> (marker: String, language: String, indent: Int)? {
        let line = expandTabs(line)
        guard let match = line.wholeMatch(of: #/( {0,3})(`{3,}|~{3,})\s*([^`\s]*).*/#) else { return nil }
        return (String(match.2), String(match.3), match.1.count)
    }

    static func atxHeading(_ line: String) -> (level: Int, text: String)? {
        let line = expandTabs(line)
        guard let match = line.wholeMatch(of: #/ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*/#) else { return nil }
        return (match.1.count, String(match.2 ?? ""))
    }

    static func isRule(_ line: String) -> Bool {
        let line = expandTabs(line)
        guard indentation(line) < 4 else { return false }
        let compact = line.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    static func quoteContent(_ line: String) -> String? {
        guard let match = line.wholeMatch(of: #/ {0,3}> ?(.*)/#) else { return nil }
        return String(match.1)
    }

    /// Whether a line opens a block that ends a paragraph, quote or table.
    static func startsBlock(_ line: String) -> Bool {
        fenceOpening(line) != nil || atxHeading(line) != nil || isRule(line)
            || quoteContent(line) != nil || (listMarker(line)?.canInterruptParagraph ?? false)
    }

    // MARK: Tables

    static func delimiterRow(_ line: String) -> [MarkdownTable.Align]? {
        guard line.contains("-"), line.contains("|") else { return nil }
        let cells = splitRow(line)
        guard !cells.isEmpty else { return nil }
        var alignments: [MarkdownTable.Align] = []
        for cell in cells {
            guard cell.wholeMatch(of: #/:?-+:?/#) != nil else { return nil }
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            alignments.append(left && right ? .center : right ? .trailing : .leading)
        }
        return alignments
    }

    /// Splits a table row on unescaped pipes. As in GFM, a pipe inside a code span splits too
    /// unless escaped.
    static func splitRow(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row.removeLast() }

        var cells: [String] = []
        var cell = ""
        var escaped = false
        for ch in row {
            if escaped {
                if ch != "|" { cell.append("\\") }
                cell.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(ch)
            }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }
}

// MARK: - Inline

enum MarkdownInline {
    static func attributed(_ text: String, size: CGFloat) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in result.runs {
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            result[run.range].font = Theme.ui(size: size * 0.85, design: .monospaced)
            result[run.range].backgroundColor = Theme.muted
            result[run.range].foregroundColor = MD.strong
        }
        return result
    }

    /// The text a reader sees, without Markdown syntax.
    static func plain(_ text: String) -> String {
        String(attributed(text, size: MD.body).characters)
    }
}

// MARK: - Blocks

private struct BlockContext {
    var bulletDepth = 0
    var orderedDepth = 0
    static let root = BlockContext()
}

private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let context: BlockContext

    /// Runs of text-only blocks share one text view, so a drag selects across paragraphs, headings,
    /// lists and quotes; code blocks and tables (and blocks holding them) stand on their own.
    private enum Segment {
        case prose([MarkdownBlock])
        case block(MarkdownBlock)

        var first: MarkdownBlock {
            switch self {
            case let .prose(blocks): blocks[0]
            case let .block(block): block
            }
        }
    }

    private var segments: [Segment] {
        var segments: [Segment] = []
        for block in blocks {
            if block.flowsAsProse {
                if case let .prose(run) = segments.last {
                    segments[segments.count - 1] = .prose(run + [block])
                } else {
                    segments.append(.prose([block]))
                }
            } else {
                segments.append(.block(block))
            }
        }
        return segments
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                Group {
                    switch segment {
                    case let .prose(run):
                        ProseView(blocks: run, blockContext: context, revision: Theme.revision)
                    case let .block(block):
                        blockView(block)
                    }
                }
                .padding(.top, index == 0 ? 0 : ProseBuilder.gap(before: segment.first))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading, .paragraph, .rule:
            ProseView(blocks: [block], blockContext: context, revision: Theme.revision)
        case let .code(language, code):
            CodeBlockView(language: language, code: code)
        case let .list(list):
            ListView(list: list, context: context)
        case let .quote(blocks):
            MarkdownBlocksView(blocks: blocks, context: context)
                .padding(.leading, MD.quoteInset)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.text.opacity(0.35)).frame(width: 2)
                }
        case let .alert(kind, blocks):
            AlertView(kind: kind, blocks: blocks, context: context)
        case let .table(table):
            TableView(table: table)
        }
    }
}

// MARK: Lists

private struct ListView: View {
    let list: MarkdownList
    let context: BlockContext

    var body: some View {
        VStack(alignment: .leading, spacing: MD.itemGap) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    // Markers sit in the list's padding, as the browser's outside markers do.
                    marker(for: item, index: index)
                        .frame(width: gutter - 5, alignment: markerAlignment(item))
                        .padding(.trailing, 5)
                    if item.blocks.isEmpty {
                        Text(" ").font(Theme.ui(size: MD.body))
                    } else {
                        MarkdownBlocksView(blocks: item.blocks, context: childContext)
                    }
                }
            }
        }
    }

    private var childContext: BlockContext {
        var next = context
        if list.ordered { next.orderedDepth += 1 } else { next.bulletDepth += 1 }
        return next
    }

    private var gutter: CGFloat {
        guard list.ordered else { return MD.gutter }
        let widest = (0..<list.items.count).map { label(at: $0) }.map(\.count).max() ?? 2
        return max(MD.gutter, CGFloat(widest) * 7.4 + 5) // tabular digits, the period, a gap
    }

    private func markerAlignment(_ item: MarkdownListItem) -> Alignment {
        item.checked != nil ? .leading : list.ordered ? .trailing : .center
    }

    @ViewBuilder
    private func marker(for item: MarkdownListItem, index: Int) -> some View {
        if let checked = item.checked {
            LucideIcon(checked ? "square-check" : "square", size: 14 * Theme.scale)
                .foregroundStyle(checked ? Theme.accent : Theme.secondary)
                .padding(.top, 2 * Theme.scale)
        } else if list.ordered {
            Text(label(at: index))
                .font(Theme.ui(size: MD.body).monospacedDigit())
                .foregroundStyle(Theme.text)
        } else {
            // A clear glyph carries the text baseline; the disc, circle or square sits on it.
            Text("•")
                .font(Theme.ui(size: MD.body))
                .foregroundStyle(.clear)
                .overlay { bullet.offset(y: 0.5) }
        }
    }

    @ViewBuilder
    private var bullet: some View {
        switch context.bulletDepth {
        case 0: Circle().fill(Theme.text).frame(width: 5, height: 5)
        case 1: Circle().strokeBorder(Theme.text, lineWidth: 1).frame(width: 5.5, height: 5.5)
        default: Rectangle().fill(Theme.text).frame(width: 4.5, height: 4.5)
        }
    }

    private func label(at index: Int) -> String {
        Self.label(list.start + index, depth: context.orderedDepth)
    }

    /// An ordered list's marker: numbers, then letters, then roman numerals as lists nest.
    static func label(_ n: Int, depth: Int) -> String {
        switch depth {
        case 0: "\(n)."
        case 1: "\(alpha(n))."
        default: "\(roman(n))."
        }
    }

    static func alpha(_ n: Int) -> String {
        var n = max(n, 1)
        var out = ""
        while n > 0 {
            n -= 1
            out = String(UnicodeScalar(UInt8(97 + n % 26))) + out
            n /= 26
        }
        return out
    }

    static func roman(_ n: Int) -> String {
        let table: [(Int, String)] = [
            (1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"),
            (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i"),
        ]
        var n = max(n, 1)
        var out = ""
        for (value, numeral) in table {
            while n >= value { out += numeral; n -= value }
        }
        return out
    }
}

// MARK: Alerts

private struct AlertView: View {
    let kind: String
    let blocks: [MarkdownBlock]
    let context: BlockContext

    private var style: (icon: String, color: Color) { Self.style(kind) }

    static func style(_ kind: String) -> (icon: String, color: Color) {
        switch kind {
        case "TIP": ("lightbulb", Color(red: 0.25, green: 0.73, blue: 0.4))
        case "IMPORTANT": ("message-square-warning", Color(red: 0.64, green: 0.48, blue: 0.98))
        case "WARNING": ("triangle-alert", Theme.warning)
        case "CAUTION": ("octagon-alert", Theme.error)
        default: ("info", Theme.accent)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SelectableText(key: "\(Theme.revision)|\(kind)", role: .prose) { ProseBuilder.alertTitle(kind) }
            MarkdownBlocksView(blocks: blocks, context: context)
        }
        .padding(.leading, MD.quoteInset)
        .overlay(alignment: .leading) {
            Rectangle().fill(style.color).frame(width: 2)
        }
    }
}

// MARK: Code blocks

private struct CodeBlockView: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "text" : language)
                    .font(Theme.ui(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                CopyButton(text: code, help: "Copy code")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.top, 6)

            ScrollView(.horizontal, showsIndicators: false) {
                SelectableText(key: "\(Theme.revision)|\(code)", role: .code) { Self.attributed(code) }
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 11)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.codeBackground))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private static func attributed(_ code: String) -> NSAttributedString {
        let font = Theme.nsCode(size: MD.codeFont)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.tabStops = []
        style.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: font]).width
        return NSAttributedString(string: code.isEmpty ? "\u{200B}" : code, attributes: [
            .font: font, .foregroundColor: Theme.nsColor("codeForeground"), .paragraphStyle: style,
        ])
    }
}

struct CopyButton: View {
    let text: String
    let help: String
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            LucideIcon(copied ? "check" : "copy", size: 12 * Theme.scale)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(copied ? "Copied" : help)
        .onHover { hovering = $0 }
    }
}

// MARK: Tables

private struct TableView: View {
    let table: MarkdownTable
    @State private var laneWidth: CGFloat = 0
    /// Tells this table's cells from another's when a selection is copied.
    @State private var id = UUID()

    private var columns: Int { table.header.count }

    /// Each column's narrowest width: its longest word plus the cell padding.
    private var minWidths: [CGFloat] {
        let font = NSFont.systemFont(ofSize: MD.tableFont, weight: .semibold)
        return (0..<columns).map { column in
            let cells = [table.header[column]] + table.rows.map { $0[column] }
            let longest = cells.flatMap { MarkdownInline.plain($0).split(whereSeparator: \.isWhitespace) }
                .map { ceil((String($0) as NSString).size(withAttributes: [.font: font]).width) + 1 }
                .max() ?? 0
            return longest + horizontalPadding(column)
        }
    }

    private func horizontalPadding(_ column: Int) -> CGFloat {
        (column == 0 ? 0 : MD.cellPadX) + (column == columns - 1 ? 0 : MD.cellPadX)
    }

    var body: some View {
        let minimums = minWidths
        let overflows = minimums.reduce(0, +) > laneWidth + 0.5
        VStack(alignment: .trailing, spacing: 2) {
            ScrollView(.horizontal, showsIndicators: overflows) {
                TableLayout(columns: columns, minWidths: minimums, laneWidth: laneWidth) {
                    row(table.header, index: 0)
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { index, cells in
                        row(cells, index: index + 1)
                    }
                }
                .frame(minWidth: laneWidth, alignment: .leading)
            }
            .scrollDisabled(!overflows)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { laneWidth = $0 }

            CopyButton(text: table.source, help: "Copy table as Markdown")
        }
    }

    @ViewBuilder
    private func row(_ cells: [String], index: Int) -> some View {
        ForEach(0..<columns, id: \.self) { column in
            cell(cells[column], column: column, row: index)
        }
        Rectangle().fill(MD.separator).frame(height: 1)
    }

    private func cell(_ text: String, column: Int, row: Int) -> some View {
        let header = row == 0
        let align = table.alignments[column]
        let padY = header ? MD.headPadY : MD.cellPadY
        return SelectableText(key: "\(Theme.revision)|\(header)|\(align)|\(text)", role: .cell(table: id, row: row)) {
            let content = NSMutableAttributedString(attributedString: ProseInline.attributed(
                text, size: MD.tableFont, weight: header ? .semibold : .regular, color: Theme.nsColor("text")))
            if content.length == 0 {
                // An empty cell still takes a line, as an empty table cell does.
                content.append(NSAttributedString(string: "\u{200B}", attributes: [.font: Theme.nsText(size: MD.tableFont)]))
            }
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2.5
            style.alignment = align == .center ? .center : align == .trailing ? .right : .left
            content.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: content.length))
            return content
        }
            .padding(.leading, column == 0 ? 0 : MD.cellPadX)
            .padding(.trailing, column == columns - 1 ? 0 : MD.cellPadX)
            .padding(.vertical, padY)
    }
}

/// HTML's automatic table layout: columns get their natural width when everything fits and
/// stretch to fill the lane; otherwise they shrink toward their longest word, and only a table
/// wider than that overflows (the surrounding scroll view then scrolls it).
///
/// Subviews come row by row: `columns` cells, then the row's separator.
private struct TableLayout: Layout {
    let columns: Int
    let minWidths: [CGFloat]
    let laneWidth: CGFloat

    struct Metrics {
        var widths: [CGFloat]
        var rowHeights: [CGFloat]
    }

    private func metrics(for proposedWidth: CGFloat?, subviews: Subviews) -> Metrics {
        let stride = columns + 1
        let rowCount = subviews.count / stride
        // Natural width: the widest cell on one line, with its content capped at 24rem.
        var natural = minWidths
        for column in 0..<columns {
            let padding = (column == 0 ? 0 : MD.cellPadX) + (column == columns - 1 ? 0 : MD.cellPadX)
            for row in 0..<rowCount {
                let ideal = subviews[row * stride + column].sizeThatFits(.unspecified).width
                natural[column] = max(natural[column], min(ideal, MD.cellMaxWidth + padding))
            }
        }

        let lane = max(proposedWidth ?? laneWidth, laneWidth)
        let minSum = minWidths.reduce(0, +)
        let naturalSum = natural.reduce(0, +)
        let widths: [CGFloat]
        if naturalSum <= lane, naturalSum > 0 {
            widths = natural.map { $0 + (lane - naturalSum) * $0 / naturalSum }
        } else if minSum >= lane || naturalSum <= minSum {
            widths = minWidths
        } else {
            let share = (lane - minSum) / (naturalSum - minSum)
            widths = zip(minWidths, natural).map { $0 + ($1 - $0) * share }
        }

        var heights: [CGFloat] = []
        for row in 0..<rowCount {
            var height: CGFloat = 0
            for column in 0..<columns {
                let size = subviews[row * stride + column].sizeThatFits(ProposedViewSize(width: widths[column], height: nil))
                height = max(height, size.height)
            }
            heights.append(height)
        }
        return Metrics(widths: widths, rowHeights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let m = metrics(for: proposal.width, subviews: subviews)
        let height = m.rowHeights.reduce(0, +) + CGFloat(m.rowHeights.count) // one point per separator
        return CGSize(width: m.widths.reduce(0, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let m = metrics(for: bounds.width, subviews: subviews)
        let stride = columns + 1
        var y = bounds.minY
        for (row, height) in m.rowHeights.enumerated() {
            var x = bounds.minX
            for column in 0..<columns {
                let width = m.widths[column]
                subviews[row * stride + column].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: width, height: height)
                )
                x += width
            }
            y += height
            subviews[row * stride + columns].place(
                at: CGPoint(x: bounds.minX, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: 1)
            )
            y += 1
        }
    }
}

// MARK: - Selectable prose

extension MarkdownBlock {
    /// Whether the block is text all the way down, so it can share a text view with its neighbours.
    fileprivate var flowsAsProse: Bool {
        switch self {
        case .heading, .paragraph, .rule: true
        case .code, .table: false
        case let .list(list): list.items.allSatisfy { $0.blocks.allSatisfy(\.flowsAsProse) }
        case let .quote(blocks), let .alert(_, blocks): blocks.allSatisfy(\.flowsAsProse)
        }
    }
}

/// Text-only blocks drawn in one AppKit text view. SwiftUI selects within a single `Text` only, so
/// a reply built from one `Text` per paragraph couldn't be selected across paragraphs.
private struct ProseView: View {
    let blocks: [MarkdownBlock]
    let blockContext: BlockContext
    /// `Theme.revision`, so a theme change restyles the text.
    let revision: Int

    var body: some View {
        SelectableText(key: "\(revision)|\(blockContext.bulletDepth),\(blockContext.orderedDepth)|\(blocks)", role: .prose) {
            ProseBuilder.build(blocks, context: blockContext)
        }
    }
}

/// Attributed text in the selectable text view: prose, a code block's code, a table cell, an alert's
/// title. `make` runs only when `key` changes.
private struct SelectableText: View {
    let key: String
    let role: ProseRole
    let make: () -> NSAttributedString
    /// The first line's baseline, which the text view records as SwiftUI measures it.
    @State private var baseline = Baseline()

    final class Baseline { var offset: CGFloat = 0 }

    var body: some View {
        Representable(key: key, role: role, make: make, baseline: baseline)
            // SwiftUI doesn't ask an AppKit view for its baseline, so list markers line up by this guide.
            .alignmentGuide(.firstTextBaseline) { [baseline] _ in baseline.offset }
    }

    private struct Representable: NSViewRepresentable {
        let key: String
        let role: ProseRole
        let make: () -> NSAttributedString
        let baseline: Baseline

        func makeNSView(context: Context) -> ProseTextView { ProseTextView() }

        func updateNSView(_ view: ProseTextView, context: Context) {
            view.join(context.environment.proseSelection, as: role)
            guard key != view.contentKey else { return }
            view.contentKey = key
            view.setProse(make())
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ProseTextView, context: Context) -> CGSize? {
            let size = nsView.size(fitting: proposal.width)
            baseline.offset = nsView.measuredBaseline
            return size
        }
    }
}

/// What a text view holds, for joining the pieces of a selection that spans several.
enum ProseRole: Equatable {
    case prose
    case code
    case cell(table: UUID, row: Int)
}

private struct ProseSelectionKey: EnvironmentKey {
    static let defaultValue: ProseSelection? = nil
}

extension EnvironmentValues {
    var proseSelection: ProseSelection? {
        get { self[ProseSelectionKey.self] }
        set { self[ProseSelectionKey.self] = newValue }
    }
}

/// One selection over a reply's text views, as a browser selects across a page's elements: a drag
/// that starts in one view selects through the others in reading order, and copying joins them.
@MainActor
final class ProseSelection {
    private let views = NSHashTable<ProseTextView>.weakObjects()
    /// Where the current drag started.
    private var anchor: (view: ProseTextView, index: Int)?
    private var observers: [NSObjectProtocol] = []

    init() {
        // A selection is drawn in the active color only while its window is key.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for view in self.views.allObjects where view.window === note.object as? NSWindow {
                        view.needsDisplay = true
                    }
                }
            })
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    fileprivate func add(_ view: ProseTextView) { views.add(view) }

    /// Whether the selection belongs to the window's focus, so it's drawn in the active color.
    fileprivate func isActive(in window: NSWindow?) -> Bool {
        guard let window, window.isKeyWindow, let focused = window.firstResponder as? ProseTextView else { return false }
        return focused.selection === self
    }

    private typealias Placed = (view: ProseTextView, rect: CGRect)

    /// The views in `window`, in reading order: top to bottom, then left to right along a table row.
    private func ordered(in window: NSWindow) -> [Placed] {
        views.allObjects
            .filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
            .map { ($0, $0.convert($0.bounds, to: nil)) } // window coordinates, y up
            .sorted { a, b in
                abs(a.rect.maxY - b.rect.maxY) > 0.5 ? a.rect.maxY > b.rect.maxY : a.rect.minX < b.rect.minX
            }
    }

    /// The view and character a window point selects up to. Between views it's the start of the
    /// next one down, which selects the same as the end of the one above.
    private func position(at point: NSPoint, in list: [Placed]) -> (view: Int, index: Int)? {
        guard let last = list.last else { return nil }
        func distance(_ rect: CGRect) -> CGFloat { max(rect.minX - point.x, 0, point.x - rect.maxX) }
        let row = list.indices.filter { list[$0].rect.minY <= point.y && point.y <= list[$0].rect.maxY }
        if let i = row.min(by: { distance(list[$0].rect) < distance(list[$1].rect) }) {
            let view = list[i].view
            return (i, view.characterIndexForInsertion(at: view.convert(point, from: nil)))
        }
        if let i = list.firstIndex(where: { $0.rect.maxY < point.y }) { return (i, 0) }
        return (list.count - 1, last.view.textLength)
    }

    private func select(from a: (view: Int, index: Int), to b: (view: Int, index: Int), in list: [Placed]) {
        let (start, end) = (a.view, a.index) <= (b.view, b.index) ? (a, b) : (b, a)
        for (i, item) in list.enumerated() {
            let length = item.view.textLength
            let range: NSRange = if i < start.view || i > end.view {
                NSRange(location: 0, length: 0)
            } else if i == start.view, i == end.view {
                NSRange(location: start.index, length: end.index - start.index)
            } else if i == start.view {
                NSRange(location: start.index, length: length - start.index)
            } else if i == end.view {
                NSRange(location: 0, length: end.index)
            } else {
                NSRange(location: 0, length: length)
            }
            if item.view.selectedRange() != range { item.view.setSelectedRange(range) }
        }
    }

    /// Follows a drag from `event`, a mouse-down in `view`, until the button comes up.
    fileprivate func track(_ event: NSEvent, in view: ProseTextView) {
        guard let window = view.window else { return }
        let extending = event.modifierFlags.contains(.shift) && anchor.map { views.contains($0.view) && $0.view.window === window } == true
        if !extending {
            anchor = (view, view.characterIndexForInsertion(at: view.convert(event.locationInWindow, from: nil)))
        }
        window.makeFirstResponder(view)

        // The outermost scroll view, the transcript's, scrolls when a drag leaves it.
        var scroller = view.enclosingScrollView
        while let outer = scroller?.enclosingScrollView { scroller = outer }

        func update(_ point: NSPoint) {
            let list = ordered(in: window)
            guard let anchor, let a = list.firstIndex(where: { $0.view === anchor.view }),
                  let focus = position(at: point, in: list) else { return }
            select(from: (a, anchor.index), to: focus, in: list)
        }
        update(event.locationInWindow)

        let down = event.locationInWindow
        var dragged = extending
        var lastDrag = event
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents() }
        tracking: while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            switch next.type {
            case .leftMouseUp:
                if dragged { update(next.locationInWindow) }
                break tracking
            case .periodic:
                // Keeps scrolling while the pointer rests past the edge.
                guard dragged, scroller?.contentView.autoscroll(with: lastDrag) == true else { continue }
                update(window.mouseLocationOutsideOfEventStream)
            default:
                lastDrag = next
                if !dragged, hypot(next.locationInWindow.x - down.x, next.locationInWindow.y - down.y) < 3 { continue }
                dragged = true
                _ = scroller?.contentView.autoscroll(with: next)
                update(next.locationInWindow)
            }
        }
        if !dragged { view.followLink(at: view.convert(down, from: nil)) }
    }

    fileprivate func clear() {
        for view in views.allObjects where view.selectedRange().length > 0 {
            view.setSelectedRange(NSRange(location: view.selectedRange().location, length: 0))
        }
    }

    fileprivate func selectAll(in window: NSWindow) {
        for item in ordered(in: window) {
            item.view.setSelectedRange(NSRange(location: 0, length: item.view.textLength))
        }
    }

    fileprivate func hasSelection(in window: NSWindow) -> Bool {
        views.allObjects.contains { $0.window === window && $0.selectedRange().length > 0 }
    }

    /// The selected text across the views: table cells joined by tabs and rows by newlines,
    /// everything else by a blank line.
    fileprivate func copiedText(in window: NSWindow) -> String {
        var out = ""
        var previous: ProseRole?
        for item in ordered(in: window) {
            let range = item.view.selectedRange()
            guard range.length > 0 else { continue }
            let role = item.view.role
            if let previous {
                if case let .cell(table, row) = previous, case let .cell(nextTable, nextRow) = role, table == nextTable {
                    out += row == nextRow ? "\t" : "\n"
                } else {
                    out += "\n\n"
                }
            }
            out += item.view.copiedText(in: range)
            previous = role
        }
        return out
    }
}

private extension NSAttributedString.Key {
    /// `[ProseBar]`: the quote and alert bars beside a paragraph.
    static let proseBars = NSAttributedString.Key("T3QuickChat.proseBars")
    /// `NSColor`: the paragraph is a horizontal rule in this color.
    static let proseRule = NSAttributedString.Key("T3QuickChat.proseRule")
    /// `String`: what the run reads as when copied, such as a list marker drawn as an image.
    static let proseCopyText = NSAttributedString.Key("T3QuickChat.proseCopyText")
}

/// The bar down the leading edge of a block quote or alert, `x` points from the text view's edge.
private final class ProseBar: NSObject {
    let x: CGFloat
    let color: NSColor

    init(x: CGFloat, color: NSColor) {
        self.x = x
        self.color = color
    }
}

final class ProseTextView: NSTextView {
    fileprivate var contentKey = ""
    fileprivate private(set) weak var selection: ProseSelection?
    fileprivate private(set) var role = ProseRole.prose
    /// A text view made from its container doesn't own the text it shows.
    private let storage = NSTextStorage()

    init() {
        let layout = ProseLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        usesFontPanel = false
        allowsUndo = false
        focusRingType = .none
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    fileprivate func join(_ selection: ProseSelection?, as role: ProseRole) {
        self.role = role
        guard selection !== self.selection else { return }
        self.selection = selection
        selection?.add(self)
    }

    fileprivate var textLength: Int { textStorage?.length ?? 0 }
    /// The first line's baseline, from the top, as of the last measurement.
    fileprivate private(set) var measuredBaseline: CGFloat = 0

    /// Replaces the text, keeping what's selected of it, so a reply still streaming in doesn't
    /// drop the selection on each update.
    fileprivate func setProse(_ text: NSAttributedString) {
        linkTextAttributes = [.foregroundColor: Theme.nsColor("accent"), .cursor: NSCursor.pointingHand]
        let kept = selectedRange()
        textStorage?.setAttributedString(text)
        let start = min(kept.location, text.length), end = min(NSMaxRange(kept), text.length)
        setSelectedRange(NSRange(location: start, length: end - start))
        needsDisplay = true
    }

    fileprivate func size(fitting width: CGFloat?) -> CGSize {
        guard let layoutManager, let textContainer else { return .zero }
        let bounded = width.map { $0.isFinite } ?? false
        setLayoutWidth(bounded ? max(width!, 1) : 100_000)
        layoutManager.ensureLayout(for: textContainer)
        let height = layoutManager.usedRect(for: textContainer).height
        if layoutManager.numberOfGlyphs > 0 {
            let line = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            measuredBaseline = line.minY + layoutManager.location(forGlyphAt: 0).y
        }
        // The natural width is the widest line's glyphs: the used rect can span the container.
        var natural: CGFloat = 0
        if !bounded {
            let text = string as NSString
            layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: textContainer)) { _, _, container, glyphs, _ in
                // Without the line's break, whose glyph reaches the container's edge.
                var chars = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                while chars.length > 0, "\n\u{2028}".utf16.contains(text.character(at: NSMaxRange(chars) - 1)) { chars.length -= 1 }
                guard chars.length > 0 else { return }
                let line = layoutManager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
                natural = max(natural, layoutManager.boundingRect(forGlyphRange: line, in: container).width)
            }
        }
        // Measuring for another width mustn't change how the text is drawn at its current one.
        if bounds.width > 0 {
            setLayoutWidth(bounds.width)
        }
        return CGSize(width: bounded ? width! : ceil(natural), height: ceil(height))
    }

    // MARK: Selection

    override func mouseDown(with event: NSEvent) {
        // A drag selects across the reply; double and triple clicks pick a word or line in this view.
        guard let selection, event.clickCount == 1 else {
            selection?.clear()
            super.mouseDown(with: event)
            return
        }
        selection.track(event, in: self)
    }

    fileprivate func followLink(at point: NSPoint) {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return }
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard rect.contains(point) else { return }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        guard index < textStorage.length, let link = textStorage.attribute(.link, at: index, effectiveRange: nil) else { return }
        clicked(onLink: link, at: index)
    }

    override func copy(_ sender: Any?) {
        guard let selection, let window else { return super.copy(sender) }
        let text = selection.copiedText(in: window)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func selectAll(_ sender: Any?) {
        guard let selection, let window else { return super.selectAll(sender) }
        selection.selectAll(in: window)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)), let selection, let window {
            return selection.hasSelection(in: window)
        }
        return super.validateUserInterfaceItem(item)
    }

    override func setFrameSize(_ newSize: NSSize) {
        // Layout itself calls this with the current size, which mustn't undo a measurement's width.
        let resized = newSize.width != frame.width
        super.setFrameSize(newSize)
        if resized { setLayoutWidth(newSize.width) }
    }

    /// TextKit can keep line fragments laid out for the old width, so changing it lays the text out anew.
    private func setLayoutWidth(_ width: CGFloat) {
        guard let textContainer, let layoutManager, textContainer.containerSize.width != width else { return }
        textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: textLength), actualCharacterRange: nil)
    }

    // Copy as plain text: list markers drawn as images read as text, and line breaks as newlines.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return super.writeSelection(to: pboard, type: type) }
        let text = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
            .map { copiedText(in: $0) }
            .joined(separator: "\n")
        return pboard.setString(text, forType: .string)
    }

    fileprivate func copiedText(in range: NSRange) -> String {
        guard let textStorage else { return "" }
        let text = textStorage.attributedSubstring(from: range)
        var out = ""
        let string = text.string as NSString
        text.enumerateAttribute(.proseCopyText, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            out += (value as? String) ?? string.substring(with: range)
        }
        return out.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{200B}", with: "")
    }

    /// One selection at a time: focus moving elsewhere clears this one, and the rest of the reply's.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            selection?.clear()
        }
        return resigned
    }

    /// Escape still closes the panel rather than asking for completions.
    override func cancelOperation(_ sender: Any?) {
        window?.cancelOperation(sender)
    }
}

/// Draws the quote bars and horizontal rules the text's attributes ask for.
private final class ProseLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let textStorage, let container = textContainers.first else { return }
        let all = NSRange(location: 0, length: textStorage.length)

        var bars: [ObjectIdentifier: (bar: ProseBar, rect: CGRect)] = [:]
        textStorage.enumerateAttribute(.proseBars, in: all) { value, range, _ in
            guard let list = value as? [ProseBar] else { return }
            let rect = usedRect(forCharacters: range)
            for bar in list {
                let union = bars[ObjectIdentifier(bar)].map { $0.rect.union(rect) } ?? rect
                bars[ObjectIdentifier(bar)] = (bar, union)
            }
        }
        for (bar, rect) in bars.values where !rect.isNull {
            bar.color.setFill()
            NSRect(x: origin.x + bar.x, y: origin.y + rect.minY, width: 2, height: rect.height).fill()
        }

        textStorage.enumerateAttribute(.proseRule, in: all) { value, range, _ in
            guard let color = value as? NSColor else { return }
            let rect = usedRect(forCharacters: range)
            guard !rect.isNull else { return }
            let style = textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let indent = style?.headIndent ?? 0
            color.setFill()
            NSRect(x: origin.x + indent, y: origin.y + rect.midY - 0.5, width: container.size.width - indent, height: 1).fill()
        }
    }

    /// A text view that isn't first responder draws its selection in the inactive color, but one
    /// selection spans several views here, so each draws it as the focused one does.
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        var color = color
        if let view = firstTextView as? ProseTextView, let selection = view.selection, let textStorage,
           charRange.location < textStorage.length, NSIntersectionRange(charRange, view.selectedRange()).length > 0,
           // A run's own background, such as inline code's, keeps its color.
           (textStorage.attribute(.backgroundColor, at: charRange.location, effectiveRange: nil) as? NSColor) != color {
            let active = MainActor.assumeIsolated { selection.isActive(in: view.window) }
            color = active ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
        }
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
    }

    private func usedRect(forCharacters range: NSRange) -> CGRect {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = CGRect.null
        enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in rect = rect.union(used) }
        return rect
    }
}

/// Lays Markdown blocks out as attributed text with the metrics the SwiftUI views use.
private final class ProseBuilder {
    private let out = NSMutableAttributedString()
    /// Space above the next paragraph.
    private var gap: CGFloat = 0
    /// AppKit adds line spacing below a paragraph's last line too, where SwiftUI doesn't, so the
    /// next paragraph's space above takes it back.
    private var lastLineSpacing: CGFloat = 0
    /// Copied text gets a blank line before the next paragraph, as between blocks outside lists.
    private var blankLineBefore = false
    private var listDepth = 0
    /// A list item's marker, waiting for the item's first line.
    private var marker: (text: NSAttributedString, indent: CGFloat, tabs: [NSTextTab])?

    static func build(_ blocks: [MarkdownBlock], context: BlockContext) -> NSAttributedString {
        let builder = ProseBuilder()
        builder.blocks(blocks, indent: 0, bars: [], context: context)
        builder.flushMarker()
        if builder.out.string.hasSuffix("\n") {
            builder.out.deleteCharacters(in: NSRange(location: builder.out.length - 1, length: 1))
        }
        return builder.out
    }

    static func gap(before block: MarkdownBlock) -> CGFloat {
        if case .heading = block { return MD.headingGap }
        return MD.blockGap
    }

    private func blocks(_ blocks: [MarkdownBlock], indent: CGFloat, bars: [ProseBar], context: BlockContext) {
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                gap = Self.gap(before: block)
                blankLineBefore = listDepth == 0
            }
            self.block(block, indent: indent, bars: bars, context: context)
        }
    }

    private func block(_ block: MarkdownBlock, indent: CGFloat, bars: [ProseBar], context: BlockContext) {
        switch block {
        case let .heading(level, text):
            let size = MD.headingSize(level)
            let color = level == 6 ? Theme.nsColor("mutedForeground") : Theme.nsColor("text")
            paragraph(ProseInline.attributed(text, size: size, weight: .semibold, color: color),
                      font: Theme.nsText(size: size, weight: .semibold), indent: indent, bars: bars, lineSpacing: 2)
        case let .paragraph(text):
            paragraph(ProseInline.attributed(text, size: MD.body, weight: .regular, color: Theme.nsColor("text")),
                      font: Theme.nsText(size: MD.body), indent: indent, bars: bars, lineSpacing: MD.lineSpacing)
        case .rule:
            let font = NSFont.systemFont(ofSize: 1)
            paragraph(NSAttributedString(string: " ", attributes: [.font: font, .proseCopyText: "---"]), font: font, indent: indent, bars: bars,
                      lineSpacing: 0, lineHeight: 1, extra: [.proseRule: Theme.nsColor("placeholder")])
        case let .list(list):
            self.list(list, indent: indent, bars: bars, context: context)
        case let .quote(inner):
            let bar = ProseBar(x: indent, color: Theme.nsColor("text").withAlphaComponent(0.35))
            blocks(inner, indent: indent + MD.quoteInset, bars: bars + [bar], context: context)
        case let .alert(kind, inner):
            let bar = ProseBar(x: indent, color: NSColor(AlertView.style(kind).color))
            paragraph(Self.alertTitle(kind), font: Theme.nsText(size: MD.body, weight: .semibold), indent: indent + MD.quoteInset,
                      bars: bars + [bar], lineSpacing: MD.lineSpacing)
            gap = 6
            blocks(inner, indent: indent + MD.quoteInset, bars: bars + [bar], context: context)
        case .code, .table:
            assertionFailure("Code blocks and tables are drawn by their own views")
        }
    }

    /// An alert's icon and title, as AlertView's IconLabel draws them.
    static func alertTitle(_ kind: String) -> NSAttributedString {
        let style = AlertView.style(kind)
        let color = NSColor(style.color)
        let font = Theme.nsText(size: MD.body, weight: .semibold)
        let title = NSMutableAttributedString(attributedString: ProseGlyph.icon(style.icon, size: MD.body * 1.05 * Theme.scale, color: color, font: font))
        // IconLabel's spacing, as a space widened to match.
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        title.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: MD.body * 0.35 - space]))
        title.addAttribute(.proseCopyText, value: "", range: NSRange(location: 0, length: title.length))
        title.append(NSAttributedString(string: String(kind.prefix(1)) + kind.dropFirst().lowercased(),
                                        attributes: [.font: font, .foregroundColor: color]))
        return title
    }

    private func list(_ list: MarkdownList, indent: CGFloat, bars: [ProseBar], context: BlockContext) {
        var child = context
        if list.ordered { child.orderedDepth += 1 } else { child.bulletDepth += 1 }
        let labels = list.items.indices.map { ListView.label(list.start + $0, depth: context.orderedDepth) }
        // As ListView: tabular digits, the period, a gap.
        let gutter = list.ordered ? max(MD.gutter, CGFloat(labels.map(\.count).max() ?? 2) * 7.4 + 5) : MD.gutter
        let font = Theme.nsText(size: MD.body)
        let textColor = Theme.nsColor("text")
        listDepth += 1
        defer { listDepth -= 1 }

        for (index, item) in list.items.enumerated() {
            if index > 0 { gap = MD.itemGap }
            flushMarker()
            let text = NSMutableAttributedString()
            var tabs = [NSTextTab(textAlignment: .left, location: indent + gutter)]
            let copy: String
            if let checked = item.checked {
                text.append(ProseGlyph.icon(checked ? "square-check" : "square", size: 14 * Theme.scale,
                                            color: Theme.nsColor(checked ? "accent" : "mutedForeground"), font: font, onBaseline: true))
                copy = checked ? "☑ " : "☐ "
            } else if list.ordered {
                text.append(NSAttributedString(string: "\t" + labels[index],
                                               attributes: [.font: font.monospacedDigits, .foregroundColor: textColor]))
                tabs.insert(NSTextTab(textAlignment: .right, location: indent + gutter - 5), at: 0)
                copy = labels[index] + " "
            } else {
                text.append(NSAttributedString(string: "\t", attributes: [.font: font]))
                text.append(ProseGlyph.bullet(depth: context.bulletDepth, color: textColor, font: font))
                tabs.insert(NSTextTab(textAlignment: .center, location: indent + (gutter - 5) / 2), at: 0)
                copy = ["• ", "◦ ", "▪ "][min(context.bulletDepth, 2)]
            }
            text.append(NSAttributedString(string: "\t", attributes: [.font: font]))
            text.addAttribute(.proseCopyText, value: copy, range: NSRange(location: 0, length: text.length))
            marker = (text, indent, tabs)

            if item.blocks.isEmpty {
                paragraph(NSAttributedString(), font: font, indent: indent + gutter, bars: bars, lineSpacing: MD.lineSpacing)
            } else {
                blocks(item.blocks, indent: indent + gutter, bars: bars, context: child)
            }
        }
    }

    /// A marker whose item opened with something other than a line of text gets a line of its own.
    private func flushMarker() {
        guard let marker else { return }
        paragraph(NSAttributedString(), font: Theme.nsText(size: MD.body), indent: marker.tabs.last?.location ?? marker.indent,
                  bars: [], lineSpacing: MD.lineSpacing)
    }

    private func paragraph(_ content: NSAttributedString, font: NSFont, indent: CGFloat, bars: [ProseBar],
                           lineSpacing: CGFloat, lineHeight: CGFloat? = nil, extra: [NSAttributedString.Key: Any] = [:]) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.paragraphSpacingBefore = out.length == 0 ? 0 : max(0, gap - lastLineSpacing)
        style.tabStops = []
        if let lineHeight {
            style.minimumLineHeight = lineHeight
            style.maximumLineHeight = lineHeight
        }
        if blankLineBefore, out.length > 0 {
            out.addAttribute(.proseCopyText, value: "\n\n", range: NSRange(location: out.length - 1, length: 1))
        }
        blankLineBefore = false
        let line = NSMutableAttributedString()
        if let marker {
            style.firstLineHeadIndent = marker.indent
            style.tabStops = marker.tabs
            line.append(marker.text)
            self.marker = nil
        }
        line.append(content)
        line.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        let range = NSRange(location: 0, length: line.length)
        line.addAttribute(.paragraphStyle, value: style, range: range)
        if !bars.isEmpty { line.addAttribute(.proseBars, value: bars, range: range) }
        for (key, value) in extra { line.addAttribute(key, value: value, range: range) }
        out.append(line)
        gap = 0
        lastLineSpacing = lineSpacing
    }
}

/// Inline Markdown (emphasis, code, links, strikethrough) as AppKit attributes.
private enum ProseInline {
    static func attributed(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        let base = Theme.nsText(size: size, weight: weight)
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            // A line separator keeps a soft break inside its paragraph.
            let string = String(parsed[run.range].characters).replacingOccurrences(of: "\n", with: "\u{2028}")
            let intent = run.inlinePresentationIntent ?? []
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            var font = base
            if intent.contains(.code) {
                font = Theme.nsCode(size: size * 0.85)
                attributes[.backgroundColor] = Theme.nsColor("muted")
                attributes[.foregroundColor] = Theme.nsColor("text")
            } else {
                var traits = NSFontDescriptor.SymbolicTraits()
                if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if intent.contains(.emphasized) { traits.insert(.italic) }
                if !traits.isEmpty { font = font.adding(traits) }
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            attributes[.font] = font
            out.append(NSAttributedString(string: string, attributes: attributes))
        }
        return out
    }
}

/// List markers and icons, drawn as ListView and LucideIcon draw them and set on the text's line.
private enum ProseGlyph {
    static func bullet(depth: Int, color: NSColor, font: NSFont) -> NSAttributedString {
        switch depth {
        case 0:
            image(size: CGSize(width: 5, height: 5), font: font, nudge: 0.5) { context, rect in
                context.setFillColor(color.cgColor)
                context.fillEllipse(in: rect)
            }
        case 1:
            image(size: CGSize(width: 5.5, height: 5.5), font: font, nudge: 0.5) { context, rect in
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(1)
                context.strokeEllipse(in: rect.insetBy(dx: 0.5, dy: 0.5))
            }
        default:
            image(size: CGSize(width: 4.5, height: 4.5), font: font, nudge: 0.5) { context, rect in
                context.setFillColor(color.cgColor)
                context.fill(rect)
            }
        }
    }

    /// `onBaseline` sits the icon on the baseline with `size / 7` above it, as ListView's checkboxes
    /// do; otherwise it's centred on the line.
    static func icon(_ name: String, size: CGFloat, color: NSColor, font: NSFont, onBaseline: Bool = false) -> NSAttributedString {
        let stroke = Theme.iconStroke * size / 24
        let height = onBaseline ? size * 8 / 7 : size
        return image(size: CGSize(width: size, height: height), font: font, y: onBaseline ? 0 : nil) { context, rect in
            let square = CGRect(x: rect.minX, y: rect.maxY - size, width: size, height: size)
            context.addPath(LucideShape(name: name).path(in: square).cgPath)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(stroke)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
    }

    /// An image `y` points above the baseline, or by default centred on the font's line and `nudge`
    /// points lower, as SwiftUI centres an overlay on a glyph.
    private static func image(size: CGSize, font: NSFont, nudge: CGFloat = 0, y: CGFloat? = nil,
                              draw: @escaping (CGContext, CGRect) -> Void) -> NSAttributedString {
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(context, rect)
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        let y = y ?? (font.ascender + font.descender) / 2 - size.height / 2 - nudge
        attachment.bounds = CGRect(x: 0, y: y, width: size.width, height: size.height)
        let text = NSMutableAttributedString(attachment: attachment)
        text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
        return text
    }
}

private extension NSFont {
    func adding(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
        let descriptor = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits))
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }

    var monospacedDigits: NSFont {
        let descriptor = fontDescriptor.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]],
        ])
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}
