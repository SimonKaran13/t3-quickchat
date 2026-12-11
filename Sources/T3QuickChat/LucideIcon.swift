import SwiftUI

/// A lucide icon, the icon set T3 Code uses, drawn as T3 Code draws it: round strokes on a 24pt
/// grid, scaled to the frame. `lineWidth` is relative to lucide's default of 2, which the theme's
/// CSS may change. `filled` also fills it, as T3 Code does for the Fast bolt.
struct LucideIcon: View {
    let name: String
    var size: CGFloat = 14
    var filled = false
    var lineWidth: CGFloat = 2

    init(_ name: String, size: CGFloat = 14, filled: Bool = false, lineWidth: CGFloat = 2) {
        self.name = name
        self.size = size
        self.filled = filled
        self.lineWidth = lineWidth
    }

    var body: some View {
        let shape = LucideShape(name: name)
        ZStack {
            if filled { shape.fill() }
            shape.stroke(style: StrokeStyle(lineWidth: lineWidth * Theme.iconStroke / 2 * size / 24, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A lucide icon's outline, scaled from its 24pt grid to the rect.
struct LucideShape: Shape {
    let name: String

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        return LucideShape.unitPath(name).applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale)
        )
    }

    private static var cache: [String: Path] = [:]
    private static let lock = NSLock()

    static func unitPath(_ name: String) -> Path {
        lock.lock()
        defer { lock.unlock() }
        if let path = cache[name] { return path }
        var path = Path()
        for d in T3StyleData.icons[name] ?? [] { SVGPath.append(d, to: &path) }
        assert(T3StyleData.icons[name] != nil, "Unknown lucide icon \(name); add it to scripts/extract-t3-style.mjs")
        cache[name] = path
        return path
    }
}

/// Reads SVG path data, the commands lucide icons are written in.
private enum SVGPath {
    static func append(_ d: String, to path: inout Path) {
        var scanner = Tokens(d)
        var current = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?, lastCommand: Character = " "
        var command: Character = "M"

        while let next = scanner.nextCommand(or: command) {
            command = next
            let relative = command.isLowercase
            let base = relative ? current : .zero
            func point() -> CGPoint {
                let x = scanner.number(), y = scanner.number()
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            switch command.uppercased().first! {
            case "M":
                current = point(); start = current
                path.move(to: current)
                command = relative ? "l" : "L" // further pairs are lines
            case "L":
                current = point(); path.addLine(to: current)
            case "H":
                let x = scanner.number(); current.x = relative ? current.x + x : x; path.addLine(to: current)
            case "V":
                let y = scanner.number(); current.y = relative ? current.y + y : y; path.addLine(to: current)
            case "C":
                let c1 = point(), c2 = point(), end = point()
                path.addCurve(to: end, control1: c1, control2: c2)
                lastControl = c2; current = end
            case "S":
                let c1 = "CcSs".contains(lastCommand) ? reflect(lastControl, around: current) : current
                let c2 = point(), end = point()
                path.addCurve(to: end, control1: c1, control2: c2)
                lastControl = c2; current = end
            case "Q":
                let c = point(), end = point()
                path.addQuadCurve(to: end, control: c)
                lastControl = c; current = end
            case "T":
                let c = "QqTt".contains(lastCommand) ? reflect(lastControl, around: current) : current
                let end = point()
                path.addQuadCurve(to: end, control: c)
                lastControl = c; current = end
            case "A":
                let rx = scanner.number(), ry = scanner.number(), rotation = scanner.number()
                let large = scanner.flag(), sweep = scanner.flag()
                let end = point()
                arc(from: current, to: end, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep, path: &path)
                current = end
            case "Z":
                path.closeSubpath(); current = start
            default:
                return
            }
            lastCommand = command
        }
    }

    private static func reflect(_ point: CGPoint?, around center: CGPoint) -> CGPoint {
        guard let point else { return center }
        return CGPoint(x: 2 * center.x - point.x, y: 2 * center.y - point.y)
    }

    /// An SVG elliptical arc as cubic curves (the endpoint parameterization of SVG 1.1, appendix F.6).
    private static func arc(from p1: CGPoint, to p2: CGPoint, rx: CGFloat, ry: CGFloat, rotation: CGFloat,
                            large: Bool, sweep: Bool, path: inout Path) {
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0, p1 != p2 else { path.addLine(to: p2); return }
        let phi = rotation * .pi / 180, cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p1.x - p2.x) / 2, dy = (p1.y - p2.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy, y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let coefficient = (large == sweep ? -1 : 1) * sqrt(max(0, numerator / denominator))
        let cx1 = coefficient * rx * y1 / ry, cy1 = -coefficient * ry * x1 / rx
        let cx = cosPhi * cx1 - sinPhi * cy1 + (p1.x + p2.x) / 2
        let cy = sinPhi * cx1 + cosPhi * cy1 + (p1.y + p2.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        func onEllipse(_ t: CGFloat) -> (point: CGPoint, derivative: CGPoint) {
            let x = rx * cos(t), y = ry * sin(t), dx = -rx * sin(t), dy = ry * cos(t)
            return (CGPoint(x: cx + cosPhi * x - sinPhi * y, y: cy + sinPhi * x + cosPhi * y),
                    CGPoint(x: cosPhi * dx - sinPhi * dy, y: sinPhi * dx + cosPhi * dy))
        }
        for i in 0..<segments {
            let t1 = theta + delta * CGFloat(i) / CGFloat(segments)
            let t2 = theta + delta * CGFloat(i + 1) / CGFloat(segments)
            let k = 4 / 3 * tan((t2 - t1) / 4)
            let a = onEllipse(t1), b = onEllipse(t2)
            path.addCurve(
                to: b.point,
                control1: CGPoint(x: a.point.x + k * a.derivative.x, y: a.point.y + k * a.derivative.y),
                control2: CGPoint(x: b.point.x - k * b.derivative.x, y: b.point.y - k * b.derivative.y)
            )
        }
    }

    /// Splits path data into commands and numbers, including the compact forms such as `1.5.5` and `-1-2`.
    private struct Tokens {
        private let chars: [Character]
        private var i = 0

        init(_ d: String) { chars = Array(d) }

        private mutating func skipSeparators() {
            while i < chars.count, chars[i] == " " || chars[i] == "," || chars[i] == "\n" || chars[i] == "\t" { i += 1 }
        }

        /// The next command letter, or `implicit` when numbers follow (a repeated command).
        mutating func nextCommand(or implicit: Character) -> Character? {
            skipSeparators()
            guard i < chars.count else { return nil }
            if chars[i].isLetter { defer { i += 1 }; return chars[i] }
            return implicit
        }

        mutating func number() -> CGFloat {
            skipSeparators()
            var text = ""
            var seenDot = false, seenExponent = false
            while i < chars.count {
                let c = chars[i]
                if c.isNumber {
                    text.append(c)
                } else if (c == "-" || c == "+") && (text.isEmpty || text.last == "e" || text.last == "E") {
                    text.append(c)
                } else if c == "." && !seenDot && !seenExponent {
                    seenDot = true; text.append(c)
                } else if (c == "e" || c == "E") && !seenExponent && !text.isEmpty {
                    seenExponent = true; text.append(c)
                } else {
                    break
                }
                i += 1
            }
            return CGFloat(Double(text) ?? 0)
        }

        /// Arc flags may be written without separators, as in `a1 1 0 011 1`.
        mutating func flag() -> Bool {
            skipSeparators()
            guard i < chars.count else { return false }
            defer { i += 1 }
            return chars[i] == "1"
        }
    }
}

/// A label with a lucide icon before its title, sized for text of `size` points at T3 Code's
/// default interface size.
struct IconLabel: View {
    let title: String
    let icon: String
    var size: CGFloat = 12

    init(_ title: String, icon: String, size: CGFloat = 12) {
        self.title = title
        self.icon = icon
        self.size = size
    }

    var body: some View {
        HStack(spacing: size * 0.35) {
            LucideIcon(icon, size: size * 1.05 * Theme.scale)
            Text(title)
        }
    }
}

/// A text button in the theme's accent color, where AppKit's link style would use the system's.
struct ThemeLinkStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.accent)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}
