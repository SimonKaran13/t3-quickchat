import Foundation

/// What the text before the cursor is asking for, as in T3 Code's composer:
/// `/` commands, `$` skills and `@` files.
struct ComposerTrigger: Equatable {
    enum Kind: Equatable { case slash, skill, path }

    let kind: Kind
    let query: String
    /// The trigger opens the message. Provider commands only work there.
    let atStart: Bool

    /// Reads the word ending at `cursor`. `word` is that word through to its end, which
    /// tells a path such as `/usr/bin` from a command.
    static func detect(token: String, word: String, atStart: Bool) -> ComposerTrigger? {
        guard let first = token.unicodeScalars.first else { return nil }
        let rest = String(token.unicodeScalars.dropFirst())
        if first == "/" {
            // A second slash or a backslash makes the whole word a path.
            if word.dropFirst().contains(where: { $0 == "/" || $0 == "\\" }) { return nil }
            return ComposerTrigger(kind: .slash, query: rest, atStart: atStart)
        }
        if first.properties.generalCategory == .currencySymbol {
            // "$5" and "$1,200.50" are amounts, not skills.
            if rest.range(of: #"^\.?[0-9][0-9,._]*(?:[kKmMbBtT]|[eE][0-9]+)?[.,;:!?)]*$"#, options: .regularExpression) != nil { return nil }
            return ComposerTrigger(kind: .skill, query: rest, atStart: atStart)
        }
        if first == "@" { return ComposerTrigger(kind: .path, query: rest, atStart: atStart) }
        return nil
    }
}

/// One row of the suggestion menu.
struct CommandItem: Identifiable, Equatable {
    enum Kind: Equatable {
        /// `/model`: opens the model picker.
        case model
        /// `/clear`: the next message starts a fresh session.
        case clear
        case providerCommand(name: String)
        case skill(name: String, displayName: String)
        case path(String, isDirectory: Bool)
    }

    let id: String
    let kind: Kind
    let label: String
    let detail: String
}

/// What picking a row puts in place of the trigger text.
enum CommandInsertion {
    case remove
    case text(String)
    case skill(name: String, displayName: String)
    case mention(path: String, isDirectory: Bool)
}

/// How mentions and skills are written into the message text, matching T3 Code.
enum ComposerMarkup {
    /// A file mention is a Markdown link to the path: `[ChatStore.swift](Sources/ChatStore.swift)`.
    static func fileLink(path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let label = name.unicodeScalars.reduce(into: "") { result, scalar in
            switch scalar {
            case "[": result += "&#91;"
            case "]": result += "&#93;"
            case "\\", "*", "_", "~", "&": result += "\\\(scalar)"
            default: result.unicodeScalars.append(scalar)
            }
        }
        // JavaScript's encodeURI, then the characters Markdown would trip over.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: ";,/:@=+$-_.!~*'")
        let destination = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        // A bare name, or one that reads as a URL scheme, needs "./" to count as a file.
        let needsPrefix = !path.hasPrefix("/") && (!path.contains("/") || path.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil)
        return "[\(label)](\(needsPrefix ? "./" : "")\(destination))"
    }

    static func skill(name: String) -> String { "$\(name)" }

    enum Token {
        case attachment(ContextReference.Match)
        case file(path: String)
        case skill(name: String)
    }

    private static let fileLinkPattern = try! NSRegularExpression(
        pattern: #"(?<!!)\[((?:[^\[\]\\\n]|\\.)+)\]\(([^\s()]+)\)"#
    )
    private static let skillPattern = try! NSRegularExpression(
        pattern: #"(?<=^|\s)\p{Sc}([A-Za-z0-9][A-Za-z0-9:_-]*)(?=\s|$)"#, options: [.anchorsMatchLines]
    )

    /// Every chip-worthy span in `text`, in order. A `$name` counts only for a known skill.
    static func tokens(in text: String, skills: Set<String>) -> [(range: NSRange, token: Token)] {
        let string = text as NSString
        let whole = NSRange(location: 0, length: string.length)
        var found: [(NSRange, Token)] = ContextReference.matches(in: text).map { ($0.range, .attachment($0)) }
        for match in fileLinkPattern.matches(in: text, range: whole) {
            let destination = string.substring(with: match.range(at: 2))
            // Web links and context references aren't files.
            let withoutDot = destination.hasPrefix("./") ? String(destination.dropFirst(2)) : destination
            if !destination.hasPrefix("./"), withoutDot.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil { continue }
            if destination.hasPrefix("#") || destination.hasPrefix("//") { continue }
            found.append((match.range, .file(path: withoutDot.removingPercentEncoding ?? withoutDot)))
        }
        if !skills.isEmpty {
            for match in skillPattern.matches(in: text, range: whole) {
                let name = string.substring(with: match.range(at: 1))
                if skills.contains(name.lowercased()) { found.append((match.range, .skill(name: name))) }
            }
        }
        // Earlier spans win where two overlap.
        var result: [(range: NSRange, token: Token)] = []
        for (range, token) in found.sorted(by: { $0.0.location < $1.0.location }) {
            if let last = result.last, NSMaxRange(last.range) > range.location { continue }
            result.append((range, token))
        }
        return result
    }
}

/// T3 Code's ranking for menu searches: an exact name first, then a prefix, a match at a word
/// boundary, a match anywhere, and last the letters in order with gaps.
enum CommandSearch {
    struct Bases {
        var exact: Int
        var prefix: Int
        var boundary: Int?
        var includes: Int
        var fuzzy: Int?
    }

    static func score(_ value: String, _ query: String, _ bases: Bases, markers: Set<Character> = []) -> Int? {
        guard !value.isEmpty, !query.isEmpty else { return nil }
        if value == query { return bases.exact }
        if value.hasPrefix(query) { return bases.prefix }
        if let boundary = bases.boundary {
            var searchStart = value.startIndex
            while let range = value.range(of: query, range: searchStart ..< value.endIndex) {
                if range.lowerBound > value.startIndex {
                    let before = value[value.index(before: range.lowerBound)]
                    if before.isWhitespace || markers.contains(before) { return boundary }
                }
                searchStart = value.index(after: range.lowerBound)
            }
        }
        if value.contains(query) { return bases.includes }
        if let fuzzy = bases.fuzzy {
            var gaps = 0
            var position = value.startIndex
            for character in query {
                guard let found = value[position...].firstIndex(of: character) else { return nil }
                gaps += value.distance(from: position, to: found)
                position = value.index(after: found)
            }
            return fuzzy + gaps
        }
        return nil
    }

    private static let nameMarkers: Set<Character> = ["-", "_", "/"]

    static func commandScore(name: String, description: String, query: String) -> Int? {
        [
            score(name.lowercased(), query, Bases(exact: 0, prefix: 2, boundary: 4, includes: 6, fuzzy: 100), markers: nameMarkers),
            score(description.lowercased(), query, Bases(exact: 20, prefix: 22, boundary: 24, includes: 26)),
        ].compactMap { $0 }.min()
    }

    static func skillScore(_ skill: T3Skill, query: String) -> Int? {
        [
            score(skill.name.lowercased(), query, Bases(exact: 0, prefix: 2, boundary: 4, includes: 6, fuzzy: 100), markers: nameMarkers),
            score(skill.displayName.lowercased(), query, Bases(exact: 1, prefix: 3, boundary: 5, includes: 7, fuzzy: 110)),
            score(skill.shortDescription?.lowercased() ?? "", query, Bases(exact: 20, prefix: 22, boundary: 24, includes: 26)),
            score(skill.description?.lowercased() ?? "", query, Bases(exact: 30, prefix: 32, boundary: 34, includes: 36)),
            score(skill.scope?.lowercased() ?? "", query, Bases(exact: 40, prefix: 42, includes: 44)),
        ].compactMap { $0 }.min()
    }
}
