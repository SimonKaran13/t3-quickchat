import AppKit
import Observation
import SwiftUI

/// A T3 Code theme as its file stores it: a base palette for one appearance, optionally palettes
/// for the other, and CSS applied over the app.
struct T3ThemeFile: Decodable {
    var appearance: String
    var colors: [String: String]
    var variants: [String: [String: String]]?
    var css: String?
}

/// T3 Code's look as it is set right now: the palette of its theme in the current appearance, with
/// its contrast and glass settings applied, and its interface, prompt and code fonts. Reloads when
/// T3 Code's settings, its themes or the macOS appearance change. Views read it through `Theme`;
/// reads are observed, so they redraw on a change.
@Observable
final class T3Style {
    static let shared = T3Style()

    private(set) var palette = Palette(roles: T3StyleData.stockDark, isDark: true)
    private(set) var fonts = Fonts()
    /// Counts changes to either, for views drawn by AppKit that restyle themselves when it moves.
    private(set) var revision = 0
    /// How T3 Code shows times: "locale", "12-hour" or "24-hour".
    private(set) var timestampFormat = "locale"

    struct Fonts: Equatable {
        /// T3 Code sizes its interface from this root size (16 by default), so every size scales by it.
        var interface: CGFloat = 16
        var prompt: CGFloat = 14
        var code: CGFloat = 13
        var sans: String?
        var composer: String?
        var mono: String?
        /// Lucide's stroke width, 2 unless the theme's CSS restyles `svg.lucide`.
        var iconStroke: CGFloat = 2
    }

    struct Palette: Equatable {
        let isDark: Bool
        private let key: [String: String]
        private let colors: [String: NSColor]

        /// `roles` over `fallback`, which fills in any role a theme leaves out. `contrast` is T3 Code's
        /// appearance contrast in percent (100 is the theme as written) and `glass` its glass opacity.
        init(roles: [String: String], fallback: [String: String] = [:], isDark: Bool, contrast: Double = 100, glass: Double = 100) {
            let merged = fallback.merging(roles) { _, theme in theme }
            key = merged.merging(["#contrast": "\(contrast)", "#glass": "\(glass)"]) { $1 }
            self.isDark = isDark
            colors = Self.applying(contrast: contrast, glass: glass, to: merged.compactMapValues(NSColor.init(css:)), isDark: isDark)
        }

        func color(_ role: String) -> Color { Color(nsColor: nsColor(role)) }
        func nsColor(_ role: String) -> NSColor { colors[role] ?? .gray }

        static func == (a: Palette, b: Palette) -> Bool { a.isDark == b.isDark && a.key == b.key }

        /// T3 Code's appearance contrast, as its stylesheet computes `--contrast-*`: text fades toward
        /// its background below 100% and moves toward white (black in light themes) above it; borders
        /// fade below 100% and take on the text color above it. The composer's glass surface lets the
        /// canvas through by its opacity; it's kept as `composerSurface`.
        private static func applying(contrast: Double, glass: Double, to raw: [String: NSColor], isDark: Bool) -> [String: NSColor] {
            var colors = raw
            let gray = NSColor.gray
            func role(_ name: String) -> NSColor { raw[name] ?? gray }
            let base = min(contrast, 100) / 100, boost = max(contrast - 100, 0) / 100, borderBoost = boost / 4
            let target: NSColor = isDark ? .white : .black
            let text: [(String, String)] = [
                ("text", "canvas"), ("mutedForeground", "canvas"), ("placeholder", "canvas"), ("iconMuted", "canvas"),
                ("secondaryLabel", "canvas"), ("messageForeground", "messageSurface"),
                ("secondaryForeground", "secondary"), ("accentSurfaceForeground", "accentSurface"),
            ]
            for (name, background) in text {
                colors[name] = role(name).oklabMix(role(background), base).oklabMix(target, 1 - boost)
            }
            for name in ["border", "input", "accentSurface"] {
                let faded = role(name).withAlphaComponent(role(name).alphaComponent * base)
                colors[name] = faded.premultipliedMix(role("text"), 1 - borderBoost)
            }
            colors["composerSurface"] = role("surfaceRaised").premultipliedMix(role("canvas"), glass / 100)
            return colors
        }
    }

    private static let userData = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata")
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var appearanceObservation: NSKeyValueObservation?
    private var pendingReload: DispatchWorkItem?

    private init() {
        reload()
        watch(Self.userData)
        watch(Self.userData.appendingPathComponent("themes"))
        appearanceObservation = NSApp?.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.reload() }
        }
    }

    // MARK: Loading

    func reload() {
        let settings = Self.json("settings.json")
        let client = Self.json("client-settings.json")

        let themeID = (settings["defaultTheme"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "t3-code"
        let theme = Self.theme(themeID)
        let systemDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let next = Self.palette(theme: theme, systemDark: systemDark,
                                contrast: (client["appearanceContrast"] as? Double).map { min(200, max(0, $0)) } ?? 100,
                                glass: (client["glassOpacity"] as? Double).map { min(100, max(0, $0)) } ?? 100)
        if next != palette { palette = next; revision += 1 }

        var fonts = Fonts()
        if let size = client["fontSizeInterface"] as? Double { fonts.interface = CGFloat(min(20, max(12, size))) }
        if let size = client["fontSizePrompt"] as? Double { fonts.prompt = CGFloat(min(24, max(10, size))) }
        if let size = client["fontSizeCode"] as? Double { fonts.code = CGFloat(min(24, max(10, size))) }
        // A theme's CSS sets fonts on the page itself, so it wins over the font settings.
        let css = ThemeCSS(theme?.css ?? "")
        fonts.sans = css.sans ?? Self.fontFamily(client["fontFamilySans"])
        fonts.composer = css.composer ?? Self.fontFamily(client["fontFamilyComposer"]) ?? fonts.sans
        fonts.mono = css.mono ?? Self.fontFamily(client["fontFamilyCode"])
        fonts.iconStroke = css.iconStroke ?? 2
        if fonts != self.fonts { self.fonts = fonts; revision += 1 }

        let format = client["timestampFormat"] as? String ?? "locale"
        if format != timestampFormat { timestampFormat = format }
    }

    private static func theme(_ id: String) -> T3ThemeFile? {
        if let builtIn = T3StyleData.builtInThemes[id] { return builtIn }
        let url = userData.appendingPathComponent("themes/\(id).json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T3ThemeFile.self, from: $0) }
    }

    /// The palette T3 Code shows for a theme: its base colors in the theme's own appearance, or its
    /// variant for the other one when it has that. Like T3 Code, roles a theme leaves out come from
    /// the T3 Chat palette of that appearance. No theme is stock T3 Code.
    private static func palette(theme: T3ThemeFile?, systemDark: Bool, contrast: Double, glass: Double) -> Palette {
        let wanted = systemDark ? "dark" : "light"
        guard let theme else {
            return Palette(roles: systemDark ? T3StyleData.stockDark : T3StyleData.stockLight, isDark: systemDark,
                           contrast: contrast, glass: glass)
        }
        func fallback(_ appearance: String) -> [String: String] {
            let chat = T3StyleData.builtInThemes["t3-chat"]
            return (appearance == "dark" ? chat?.variants?["dark"] : chat?.colors) ?? [:]
        }
        if theme.appearance != wanted, let variant = theme.variants?[wanted] {
            return Palette(roles: variant, fallback: fallback(wanted), isDark: systemDark, contrast: contrast, glass: glass)
        }
        return Palette(roles: theme.colors, fallback: fallback(theme.appearance), isDark: theme.appearance == "dark",
                       contrast: contrast, glass: glass)
    }

    /// What a theme's CSS changes that the bar can follow: the fonts it gives the page, the composer
    /// and code, and lucide's stroke width.
    private struct ThemeCSS {
        var sans: String?
        var composer: String?
        var mono: String?
        var iconStroke: CGFloat?

        init(_ css: String) {
            let stripped = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
            guard let rule = try? NSRegularExpression(pattern: #"([^{}]+)\{([^{}]*)\}"#) else { return }
            for match in rule.matches(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)) {
                guard let selectorRange = Range(match.range(at: 1), in: stripped),
                      let bodyRange = Range(match.range(at: 2), in: stripped) else { continue }
                let selectors = stripped[selectorRange].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                let body = String(stripped[bodyRange])
                if let family = Self.declaration("font-family", in: body).flatMap(T3Style.fontFamily) {
                    if selectors.contains("body") { sans = family }
                    if selectors.contains(".composer-tiptap") { composer = family }
                    if selectors.contains("code") || selectors.contains("pre") { mono = family }
                }
                if selectors.contains("svg.lucide"), let width = Self.declaration("stroke-width", in: body).flatMap(Double.init) {
                    iconStroke = CGFloat(width)
                }
            }
        }

        private static func declaration(_ property: String, in body: String) -> String? {
            for part in body.split(separator: ";") {
                let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if pair.count == 2, pair[0] == property {
                    return pair[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces)
                }
            }
            return nil
        }
    }

    private static func json(_ name: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: userData.appendingPathComponent(name)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    /// The first installed family in a CSS font-family list, such as `"Inter", sans-serif`.
    fileprivate static func fontFamily(_ value: Any?) -> String? {
        guard let list = value as? String else { return nil }
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        return list.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            .first { installed.contains($0) }
    }

    /// T3 Code writes its settings by replacing the files, so this watches their folders.
    private func watch(_ folder: URL) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleReload() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watchers.append(source)
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}

// MARK: - Theme

/// The colors and fonts the bar draws with, named for what they're used for and taken from T3 Code's
/// theme roles as T3 Code itself uses them (its composer, popovers, buttons and messages).
enum Theme {
    private static var palette: T3Style.Palette { T3Style.shared.palette }
    static var isDark: Bool { palette.isDark }
    static var revision: Int { T3Style.shared.revision }
    static var colorScheme: ColorScheme { isDark ? .dark : .light }

    /// The composer card (T3 Code's composer glass surface).
    static var card: Color { palette.color("composerSurface") }
    /// Its outline: the input color softened toward the canvas in dark themes, the toolbar border in light.
    static var cardOutline: Color {
        isDark
            ? Color(nsColor: palette.nsColor("input").blended(withFraction: 0.7, of: palette.nsColor("canvas")) ?? palette.nsColor("input"))
            : palette.color("toolbarBorder")
    }
    /// Chips and other controls on toolbars, such as the model button.
    static var control: Color { palette.color("toolbarControl") }
    static var controlHover: Color { palette.color("toolbarControlHover") }
    static var controlText: Color { palette.color("toolbarControlForeground") }
    /// Floating menus.
    static var popover: Color { palette.color("surfaceOverlay") }

    static var text: Color { palette.color("text") }
    static var secondary: Color { palette.color("mutedForeground") }
    static var tertiary: Color { palette.color("placeholder") }
    static var icon: Color { palette.color("iconMuted") }
    static var hairline: Color { palette.color("border") }
    static var input: Color { palette.color("input") }
    /// Hovered and selected rows and buttons.
    static var hover: Color { palette.color("accentSurface") }
    static var selected: Color { palette.color("accentSurface") }
    static var selectedText: Color { palette.color("accentSurfaceForeground") }
    static var muted: Color { palette.color("muted") }

    static var accent: Color { palette.color("accent") }
    static var focus: Color { palette.color("focus") }
    /// The primary button, such as send.
    static var primary: Color { palette.color("messageAction") }
    static var primaryText: Color { palette.color("messageActionForeground") }
    static var primaryHover: Color { palette.color("messageActionHover") }
    /// Your messages.
    static var bubble: Color { palette.color("messageSurface") }
    static var bubbleText: Color { palette.color("messageForeground") }

    static var codeBackground: Color { palette.color("codeBackground") }
    static var codeText: Color { palette.color("codeForeground") }
    static var warning: Color { palette.color("warning") }
    static var warningText: Color { palette.color("warningForeground") }
    static var error: Color { palette.color("error") }
    static var errorText: Color { palette.color("errorForeground") }

    static func nsColor(_ role: String) -> NSColor { palette.nsColor(role) }

    // MARK: Fonts

    private static var fonts: T3Style.Fonts { T3Style.shared.fonts }
    /// How much T3 Code's interface size scales the bar's text, which is laid out for its default of 16.
    static var scale: CGFloat { fonts.interface / 16 }

    /// Interface text, at a size given for T3 Code's default interface size.
    static func ui(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        if design == .monospaced { return code(size: size, weight: weight) }
        return font(family: fonts.sans, size: size * scale, weight: weight, design: design)
    }

    /// Code, at a size given for T3 Code's default code size of 13.
    static func code(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        font(family: fonts.mono, size: size * fonts.code / 13, weight: weight, design: .monospaced)
    }

    static var promptSize: CGFloat { fonts.prompt }
    /// Lucide's stroke width in this theme, on its 24pt grid.
    static var iconStroke: CGFloat { fonts.iconStroke }
    static var prompt: Font { font(family: fonts.composer, size: fonts.prompt, weight: .regular, design: .default) }

    static func nsUI(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        nsFont(family: fonts.sans, size: size * scale, weight: weight)
    }

    static var nsPrompt: NSFont { nsFont(family: fonts.composer, size: fonts.prompt, weight: .regular) }

    /// The AppKit font SwiftUI draws `ui(size:weight:)` with, for text that has to line up with it.
    /// SwiftUI rounds a custom family's size to whole points and picks the face nearest the weight.
    static func nsText(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let size = size * scale
        guard let family = fonts.sans else { return .systemFont(ofSize: size, weight: weight) }
        let rounded = size.rounded()
        let faceWeights: [(NSFont.Weight, Int)] = [
            (.ultraLight, 2), (.thin, 3), (.light, 4), (.regular, 5), (.medium, 6),
            (.semibold, 8), (.bold, 9), (.heavy, 11), (.black, 14),
        ]
        let wanted = faceWeights.min { abs($0.0.rawValue - weight.rawValue) < abs($1.0.rawValue - weight.rawValue) }?.1 ?? 5
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: wanted, size: rounded)
            ?? .systemFont(ofSize: size, weight: weight)
    }

    /// `code(size:)` as an AppKit font.
    static func nsCode(size: CGFloat) -> NSFont {
        let size = size * fonts.code / 13
        if let mono = fonts.mono, let font = NSFont(name: mono, size: size.rounded()) // rounded as SwiftUI does
            ?? NSFontManager.shared.font(withFamily: mono, traits: [], weight: 5, size: size.rounded()) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func font(family: String?, size: CGFloat, weight: Font.Weight, design: Font.Design) -> Font {
        if let family { return .custom(family, size: size).weight(weight) }
        return .system(size: size, weight: weight, design: design)
    }

    private static func nsFont(family: String?, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        if let family,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: weight >= .semibold ? 9 : 5, size: size) {
            return font
        }
        return .systemFont(ofSize: size, weight: weight)
    }
}

// MARK: - CSS colors

extension NSColor {
    /// A color as T3 Code themes write them: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa` or `oklch(L C h / a)`.
    convenience init?(css: String) {
        let text = css.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("#") {
            var hex = String(text.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else { return nil }
            let hasAlpha = hex.count == 8
            let r = (value >> (hasAlpha ? 24 : 16)) & 0xff, g = (value >> (hasAlpha ? 16 : 8)) & 0xff
            let b = (value >> (hasAlpha ? 8 : 0)) & 0xff, a = hasAlpha ? value & 0xff : 0xff
            self.init(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
            return
        }
        guard text.hasPrefix("oklch("), text.hasSuffix(")") else { return nil }
        let parts = text.dropFirst(6).dropLast().replacingOccurrences(of: "/", with: " / ")
            .split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        func number(_ part: String) -> Double? {
            part.hasSuffix("%") ? Double(part.dropLast()).map { $0 / 100 } : Double(part)
        }
        guard parts.count >= 3, let L = number(parts[0]), let C = number(parts[1]) else { return nil }
        let h = (Double(parts[2]) ?? 0) * .pi / 180
        let alpha = parts.count >= 5 && parts[3] == "/" ? number(parts[4]) ?? 1 : 1
        self.init(oklabL: L, a: C * cos(h), b: C * sin(h), alpha: CGFloat(alpha))
    }
}

extension NSColor {
    /// `self` weighted by `fraction` against `other`, mixed in Oklab as CSS `color-mix(in oklab)` does.
    func oklabMix(_ other: NSColor, _ fraction: Double) -> NSColor {
        let a = oklab, b = other.oklab, t = fraction
        return NSColor(oklabL: a.L * t + b.L * (1 - t), a: a.a * t + b.a * (1 - t), b: a.b * t + b.b * (1 - t),
                       alpha: alphaComponent * t + other.alphaComponent * (1 - t))
    }

    /// `self` weighted by `fraction` against `other` in premultiplied sRGB, as CSS `color-mix(in srgb)` does.
    func premultipliedMix(_ other: NSColor, _ fraction: Double) -> NSColor {
        let a = usingColorSpace(.sRGB) ?? self, b = other.usingColorSpace(.sRGB) ?? other, t = CGFloat(fraction)
        let alpha = a.alphaComponent * t + b.alphaComponent * (1 - t)
        guard alpha > 0 else { return .clear }
        func channel(_ x: CGFloat, _ y: CGFloat) -> CGFloat { (x * a.alphaComponent * t + y * b.alphaComponent * (1 - t)) / alpha }
        return NSColor(srgbRed: channel(a.redComponent, b.redComponent), green: channel(a.greenComponent, b.greenComponent),
                       blue: channel(a.blueComponent, b.blueComponent), alpha: alpha)
    }

    private var oklab: (L: Double, a: Double, b: Double) {
        let c = usingColorSpace(.sRGB) ?? self
        func linear(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = linear(c.redComponent), g = linear(c.greenComponent), b = linear(c.blueComponent)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s)
    }

    convenience init(oklabL L: Double, a: Double, b: Double, alpha: CGFloat) {
        let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(L - 0.0894841775 * a - 1.291485548 * b, 3)
        func gamma(_ v: Double) -> CGFloat {
            CGFloat(min(1, max(0, v <= 0.0031308 ? 12.92 * v : 1.055 * pow(abs(v), 1 / 2.4) - 0.055)))
        }
        self.init(srgbRed: gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                  green: gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                  blue: gamma(-0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s),
                  alpha: alpha)
    }
}
