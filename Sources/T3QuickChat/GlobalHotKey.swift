import Carbon
import Foundation

/// A system-wide shortcut registered with Carbon's RegisterEventHotKey.
/// Needs no Accessibility permission and fires while any app is frontmost.
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    init?(shortcut: String, action: @escaping () -> Void) {
        self.action = action
        guard let (keyCode, modifiers) = GlobalHotKey.parse(shortcut) else { return nil }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &spec, userData, &handlerRef)
        guard installed == noErr else { return nil }

        let id = EventHotKeyID(signature: OSType(0x5433_5143), id: 1) // "T3QC"
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            return nil
        }
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    /// Shortcuts offered in the menu and by `t3qc hotkey --ask`. Any other can be typed.
    static let presets = ["option+space", "ctrl+space", "option+cmd+space", "shift+cmd+space", "cmd+space"]

    /// In words, e.g. "Option+Space".
    static func spelledOut(_ shortcut: String) -> String {
        shortcut.lowercased().split(separator: "+").map { part -> String in
            switch part.trimmingCharacters(in: .whitespaces) {
            case "ctrl", "control": return "Control"
            case "option", "opt", "alt": return "Option"
            case "shift": return "Shift"
            case "cmd", "command": return "Command"
            case let key: return key.count == 1 ? key.uppercased() : key.capitalized
            }
        }.joined(separator: "+")
    }

    /// Human-readable form, e.g. "⌥Space".
    static func display(_ shortcut: String) -> String {
        let parts = shortcut.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        var out = ""
        for part in parts.dropLast() {
            switch part {
            case "ctrl", "control": out += "⌃"
            case "option", "opt", "alt": out += "⌥"
            case "shift": out += "⇧"
            case "cmd", "command": out += "⌘"
            default: break
            }
        }
        if let key = parts.last { out += key.count == 1 ? key.uppercased() : key.capitalized }
        return out
    }

    static func parse(_ shortcut: String) -> (UInt32, UInt32)? {
        let parts = shortcut.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, let keyCode = keyCodes[keyName] else { return nil }
        var modifiers: UInt32 = 0
        for part in parts.dropLast() {
            switch part {
            case "ctrl", "control": modifiers |= UInt32(controlKey)
            case "option", "opt", "alt": modifiers |= UInt32(optionKey)
            case "shift": modifiers |= UInt32(shiftKey)
            case "cmd", "command": modifiers |= UInt32(cmdKey)
            default: return nil
            }
        }
        return (keyCode, modifiers)
    }

    private static let keyCodes: [String: UInt32] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19,
        "7": 0x1A, "8": 0x1C, "0": 0x1D, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25,
        "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E, ".": 0x2F, "/": 0x2C, ";": 0x29, "'": 0x27,
        ",": 0x2B, "`": 0x32, "\\": 0x2A, "[": 0x21, "]": 0x1E, "-": 0x1B, "=": 0x18,
        "space": 0x31, "return": 0x24, "enter": 0x24, "tab": 0x30, "escape": 0x35, "esc": 0x35,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62,
        "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
    ]
}
