import AppKit
import SwiftUI

/// GitHub-flavoured Markdown, laid out the way T3 Code's chat renders it: headings, paragraphs
/// (single newlines kept as line breaks), nested bullet / ordered / task lists, block quotes and
/// GitHub alerts, horizontal rules, fenced code blocks with a language header and copy button,
/// and tables with row separators that fit the lane and scroll only when they must.
struct MarkdownText: View {
    let text: String

    var body: some View {
        MarkdownBlocksView(blocks: MarkdownParser.parse(text), context: .root)
            .textSelection(.enabled)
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

    static let strong = Color.white.opacity(0.97)
    static let separator = Color.white.opacity(0.1)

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
            result[run.range].font = .system(size: size * 0.85, design: .monospaced)
            result[run.range].backgroundColor = Color.white.opacity(0.1)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block)
                    .padding(.top, index == 0 ? 0 : gap(before: block))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gap(before block: MarkdownBlock) -> CGFloat {
        if case .heading = block { return MD.headingGap }
        return MD.blockGap
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case let .heading(level, text):
            Text(MarkdownInline.attributed(text, size: MD.headingSize(level)))
                .font(.system(size: MD.headingSize(level), weight: .semibold))
                .foregroundStyle(level == 6 ? Theme.secondary : MD.strong)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        case let .paragraph(text):
            ProseText(text: text)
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
        case .rule:
            Rectangle().fill(Theme.tertiary).frame(height: 1)
        }
    }
}

private struct ProseText: View {
    let text: String

    var body: some View {
        Text(MarkdownInline.attributed(text, size: MD.body))
            .font(.system(size: MD.body))
            .lineSpacing(MD.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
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
                        Text(" ").font(.system(size: MD.body))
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
            Text(Image(systemName: checked ? "checkmark.square.fill" : "square"))
                .font(.system(size: 12))
                .foregroundStyle(checked ? Theme.accent : Theme.secondary)
        } else if list.ordered {
            Text(label(at: index))
                .font(.system(size: MD.body).monospacedDigit())
                .foregroundStyle(Theme.text)
        } else {
            // A clear glyph carries the text baseline; the disc, circle or square sits on it.
            Text("•")
                .font(.system(size: MD.body))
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
        let n = list.start + index
        switch context.orderedDepth {
        case 0: return "\(n)."
        case 1: return "\(Self.alpha(n))."
        default: return "\(Self.roman(n))."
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

    private var style: (icon: String, color: Color) {
        switch kind {
        case "TIP": ("lightbulb", Color(red: 0.25, green: 0.73, blue: 0.4))
        case "IMPORTANT": ("exclamationmark.bubble", Color(red: 0.64, green: 0.48, blue: 0.98))
        case "WARNING": ("exclamationmark.triangle", Color(red: 0.86, green: 0.65, blue: 0.2))
        case "CAUTION": ("exclamationmark.octagon", Color(red: 0.95, green: 0.38, blue: 0.36))
        default: ("info.circle", Color(red: 0.33, green: 0.58, blue: 0.98))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(String(kind.prefix(1)) + kind.dropFirst().lowercased(), systemImage: style.icon)
                .font(.system(size: MD.body, weight: .semibold))
                .foregroundStyle(style.color)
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
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.text.opacity(0.72))
                    .lineLimit(1)
                Spacer(minLength: 0)
                CopyButton(text: code, help: "Copy code")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.top, 6)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: MD.codeFont, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 11)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

private struct CopyButton: View {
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
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10, weight: .medium))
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
                    row(table.header, header: true)
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { _, cells in
                        row(cells, header: false)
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
    private func row(_ cells: [String], header: Bool) -> some View {
        ForEach(0..<columns, id: \.self) { column in
            cell(cells[column], column: column, header: header)
        }
        Rectangle().fill(MD.separator).frame(height: 1)
    }

    private func cell(_ text: String, column: Int, header: Bool) -> some View {
        let align = table.alignments[column]
        let alignment: Alignment = align == .center ? .center : align == .trailing ? .trailing : .leading
        let textAlignment: TextAlignment = align == .center ? .center : align == .trailing ? .trailing : .leading
        let padY = header ? MD.headPadY : MD.cellPadY
        return Text(MarkdownInline.attributed(text, size: MD.tableFont))
            .font(.system(size: MD.tableFont, weight: header ? .semibold : .regular))
            .foregroundStyle(header ? MD.strong : Theme.text)
            .lineSpacing(2.5)
            .multilineTextAlignment(textAlignment)
            .frame(maxWidth: .infinity, alignment: alignment)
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
