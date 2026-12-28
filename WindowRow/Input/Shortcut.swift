import Carbon.HIToolbox
import CoreGraphics
import Foundation

struct Shortcut: Hashable, Sendable {
    private let keyCode: Int
    private let modifiers: CGEventFlags

    private static let relevantFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(modifiers.rawValue)
    }

    init?(keyCode: Int, modifiers: CGEventFlags) {
        let flags = modifiers.intersection(Self.relevantFlags)
        guard (0 ... 127).contains(keyCode), !flags.subtracting(.maskShift).isEmpty else { return nil }

        self.keyCode = keyCode
        self.modifiers = flags
    }

    var displayString: String {
        var result = ""
        if modifiers.contains(.maskControl) { result += "⌃" }
        if modifiers.contains(.maskAlternate) { result += "⌥" }
        if modifiers.contains(.maskShift) { result += "⇧" }
        if modifiers.contains(.maskCommand) { result += "⌘" }
        result += Self.displayName(for: keyCode)
        return result
    }

    var configString: String {
        var parts: [String] = []

        if modifiers.contains(.maskControl) { parts.append("ctrl") }
        if modifiers.contains(.maskAlternate) { parts.append("alt") }
        if modifiers.contains(.maskShift) { parts.append("shift") }
        if modifiers.contains(.maskCommand) { parts.append("cmd") }
        parts.append(Self.configName(for: keyCode))
        return parts.joined(separator: "+")
    }

    init?(configString: String) {
        let tokens = configString
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard tokens.count >= 2, let keyToken = tokens.last,
              let code = Self.keyCode(for: keyToken)
        else { return nil }

        var mods: CGEventFlags = []
        for token in tokens.dropLast() {
            switch token {
            case "control", "ctrl": mods.insert(.maskControl)
            case "alt", "opt", "option": mods.insert(.maskAlternate)
            case "shift": mods.insert(.maskShift)
            case "cmd", "command", "super": mods.insert(.maskCommand)
            default: return nil
            }
        }
        self.init(keyCode: code, modifiers: mods)
    }

    private static let namedKeys: [(code: Int, config: String, display: String)] = [
        (kVK_LeftArrow, "left", "←"),
        (kVK_RightArrow, "right", "→"),
        (kVK_UpArrow, "up", "↑"),
        (kVK_DownArrow, "down", "↓"),
        (kVK_Space, "space", "Space"),
        (kVK_Return, "return", "↩"),
        (kVK_Tab, "tab", "⇥"),
        (kVK_Delete, "delete", "⌫"),
        (kVK_ForwardDelete, "forwarddelete", "⌦"),
        (kVK_Home, "home", "↖"),
        (kVK_End, "end", "↘"),
        (kVK_PageUp, "pageup", "⇞"),
        (kVK_PageDown, "pagedown", "⇟"),
        (kVK_ANSI_A, "a", "A"), (kVK_ANSI_B, "b", "B"), (kVK_ANSI_C, "c", "C"),
        (kVK_ANSI_D, "d", "D"), (kVK_ANSI_E, "e", "E"), (kVK_ANSI_F, "f", "F"),
        (kVK_ANSI_G, "g", "G"), (kVK_ANSI_H, "h", "H"), (kVK_ANSI_I, "i", "I"),
        (kVK_ANSI_J, "j", "J"), (kVK_ANSI_K, "k", "K"), (kVK_ANSI_L, "l", "L"),
        (kVK_ANSI_M, "m", "M"), (kVK_ANSI_N, "n", "N"), (kVK_ANSI_O, "o", "O"),
        (kVK_ANSI_P, "p", "P"), (kVK_ANSI_Q, "q", "Q"), (kVK_ANSI_R, "r", "R"),
        (kVK_ANSI_S, "s", "S"), (kVK_ANSI_T, "t", "T"), (kVK_ANSI_U, "u", "U"),
        (kVK_ANSI_V, "v", "V"), (kVK_ANSI_W, "w", "W"), (kVK_ANSI_X, "x", "X"),
        (kVK_ANSI_Y, "y", "Y"), (kVK_ANSI_Z, "z", "Z"),
        (kVK_ANSI_0, "0", "0"), (kVK_ANSI_1, "1", "1"), (kVK_ANSI_2, "2", "2"),
        (kVK_ANSI_3, "3", "3"), (kVK_ANSI_4, "4", "4"), (kVK_ANSI_5, "5", "5"),
        (kVK_ANSI_6, "6", "6"), (kVK_ANSI_7, "7", "7"), (kVK_ANSI_8, "8", "8"),
        (kVK_ANSI_9, "9", "9"),
        (kVK_ANSI_Minus, "minus", "-"),
        (kVK_ANSI_Equal, "equal", "="),
        (kVK_ANSI_LeftBracket, "leftbracket", "["),
        (kVK_ANSI_RightBracket, "rightbracket", "]"),
        (kVK_ANSI_Semicolon, "semicolon", ";"),
        (kVK_ANSI_Quote, "quote", "'"),
        (kVK_ANSI_Comma, "comma", ","),
        (kVK_ANSI_Period, "period", "."),
        (kVK_ANSI_Slash, "slash", "/"),
        (kVK_ANSI_Backslash, "backslash", "\\"),
        (kVK_ANSI_Grave, "grave", "`"),
        (kVK_F1, "f1", "F1"), (kVK_F2, "f2", "F2"), (kVK_F3, "f3", "F3"),
        (kVK_F4, "f4", "F4"), (kVK_F5, "f5", "F5"), (kVK_F6, "f6", "F6"),
        (kVK_F7, "f7", "F7"), (kVK_F8, "f8", "F8"), (kVK_F9, "f9", "F9"),
        (kVK_F10, "f10", "F10"), (kVK_F11, "f11", "F11"), (kVK_F12, "f12", "F12")
    ]

    private static let byCode: [Int: (config: String, display: String)] = Dictionary(
        uniqueKeysWithValues: namedKeys.map { ($0.code, ($0.config, $0.display)) }
    )

    private static let byConfig: [String: Int] = Dictionary(
        uniqueKeysWithValues: namedKeys.map { ($0.config, $0.code) }
    )

    private static func displayName(for keyCode: Int) -> String {
        byCode[keyCode]?.display ?? "Key \(keyCode)"
    }

    private static func configName(for keyCode: Int) -> String {
        byCode[keyCode]?.config ?? "key\(keyCode)"
    }

    private static func keyCode(for name: String) -> Int? {
        if let code = byConfig[name] {
            return code
        }

        if name.hasPrefix("key"), let code = Int(name.dropFirst(3)), (0 ... 127).contains(code) {
            return code
        }
        return nil
    }
}
