import SwiftUI

/// Lightweight Markdown: inline styles via AttributedString, fenced code blocks as
/// monospaced boxes, and headings / list bullets kept readable line by line.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.segments(text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case let .prose(prose):
                    Text(Self.attributed(prose))
                        .font(.system(size: 13.5))
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case let .code(code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
                }
            }
        }
    }

    enum Segment {
        case prose(String)
        case code(String)
    }

    static func segments(_ text: String) -> [Segment] {
        var result: [Segment] = []
        var buffer: [Substring] = []
        var inCode = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                let chunk = buffer.joined(separator: "\n")
                if inCode {
                    result.append(.code(chunk))
                } else if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result.append(.prose(chunk.trimmingCharacters(in: .newlines)))
                }
                buffer = []
                inCode.toggle()
            } else {
                buffer.append(line)
            }
        }
        let rest = buffer.joined(separator: "\n")
        if inCode {
            result.append(.code(rest))
        } else if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(.prose(rest.trimmingCharacters(in: .newlines)))
        }
        return result
    }

    static func attributed(_ prose: String) -> AttributedString {
        // Turn block syntax into something inline Markdown renders well.
        let lines = prose.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var s = String(line)
            if let match = s.firstMatch(of: #/^(\s*)#{1,6}\s+(.*)$/#) {
                s = "\(match.1)**\(match.2)**"
            } else if let match = s.firstMatch(of: #/^(\s*)[-*+]\s+(.*)$/#) {
                s = "\(match.1)•  \(match.2)"
            }
            return s
        }
        let joined = lines.joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: joined, options: options)) ?? AttributedString(joined)
    }
}
