public import SwiftUI
public import FrogCore

/// One key of a shortcut, drawn as a small cap: 18 points tall and at least as wide, so ⌘ and K are the same square
/// and a word key (Space, esc) grows only sideways.
public struct KeyCap: View {
    public static let size: CGFloat = 18
    public static let compactSize: CGFloat = 15
    let key: String
    var compact: Bool

    public init(_ key: String, compact: Bool = false) { self.key = key; self.compact = compact }

    public var body: some View {
        let size = compact ? Self.compactSize : Self.size
        let single = key.count == 1
        Text(key).font(compact ? FrogType.caption : FrogType.label).foregroundStyle(FrogStyle.ink.opacity(0.8))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, single ? 0 : compact ? FrogStyle.space2 : FrogStyle.space4)
            .frame(minWidth: size, maxWidth: single ? size : nil, minHeight: size, maxHeight: size)
            .background(FrogStyle.control, in: RoundedRectangle(cornerRadius: FrogStyle.smallRadius, style: .continuous))
    }
}

/// A whole shortcut as caps, one per key: "⌃⌥Space" is ⌃, ⌥ and Space.
public struct KeyCaps: View {
    let keys: [String]
    var compact: Bool

    public init(_ shortcut: String, compact: Bool = false) { keys = Self.split(shortcut); self.compact = compact }
    public init(keys: [String], compact: Bool = false) { self.keys = keys; self.compact = compact }
    public init(_ combo: KeyCombo, compact: Bool = false) { keys = KeyNames.keys(combo); self.compact = compact }

    public var body: some View {
        HStack(spacing: compact ? FrogStyle.space2 : 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { KeyCap($0.element, compact: compact) }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(keys.joined())
    }

    /// Modifier glyphs each take a cap; what follows them is the key.
    nonisolated public static func split(_ shortcut: String) -> [String] {
        let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘", "🌐"]
        var keys: [String] = [], rest = Substring(shortcut.trimmingCharacters(in: .whitespaces))
        while let first = rest.first, modifiers.contains(first) {
            keys.append(String(first))
            rest = rest.dropFirst()
        }
        let key = rest.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { keys.append(key) }
        return keys
    }
}

/// A shortcut shown where it cannot be changed: the same caps as every other shortcut.
public struct ShortcutBadge: View {
    let keys: [String]
    public init(_ text: String) { keys = KeyCaps.split(text) }
    public init(_ combo: KeyCombo) { keys = KeyNames.keys(combo) }

    public var body: some View {
        KeyCaps(keys: keys).accessibilityLabel("Shortcut: \(keys.joined())")
    }
}

/// The names Frog shows for keys, independent of the keyboard layout for the keys that are not letters.
public enum KeyNames {
    /// The caps of a shortcut: its modifiers in macOS's order (⌃⌥⇧⌘), then its key.
    public static func keys(_ combo: KeyCombo) -> [String] {
        var keys: [String] = []
        if combo.modifiers.contains(.function) { keys.append("fn") }
        if combo.modifiers.contains(.control) { keys.append("⌃") }
        if combo.modifiers.contains(.option) { keys.append("⌥") }
        if combo.modifiers.contains(.shift) { keys.append("⇧") }
        if combo.modifiers.contains(.command) { keys.append("⌘") }
        keys.append(name(keyCode: combo.keyCode))
        return keys
    }

    /// The shortcut as one string, such as "⌥⌘Space".
    public static func text(_ combo: KeyCombo) -> String { keys(combo).joined() }

    /// A key's name on a US layout, by virtual key code (`kVK_*`).
    public static func name(keyCode: UInt16) -> String {
        if let name = names[keyCode] { return name }
        return "Key \(keyCode)"
    }

    private static let names: [UInt16: String] = [
        0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F", 0x05: "G", 0x04: "H", 0x22: "I", 0x26: "J",
        0x28: "K", 0x25: "L", 0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P", 0x0C: "Q", 0x0F: "R", 0x01: "S", 0x11: "T",
        0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X", 0x10: "Y", 0x06: "Z",
        0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9",
        0x18: "=", 0x1B: "-", 0x1E: "]", 0x21: "[", 0x27: "'", 0x29: ";", 0x2A: "\\", 0x2B: ",", 0x2C: "/",
        0x2F: ".", 0x32: "`",
        0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x35: "esc", 0x75: "⌦", 0x4C: "⌤",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x73: "↖", 0x77: "↘", 0x74: "⇞", 0x79: "⇟",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8",
        0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14", 0x71: "F15",
        0x6A: "F16", 0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
    ]
}

/// A hint that names keys ("⌥Space to stop · esc to cancel"), each shortcut drawn as caps.
public struct KeyHintLine: View {
    let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        HStack(spacing: FrogStyle.space4) {
            ForEach(Array(Self.parts(text).enumerated()), id: \.offset) { index, part in
                if index > 0 { Text("·").padding(.horizontal, FrogStyle.space2) }
                ForEach(Array(part.enumerated()), id: \.offset) { _, word in
                    if Self.isShortcut(word) { KeyCaps(word == "Esc" ? "esc" : word) } else { Text(word) }
                }
            }
        }
        .font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }

    /// The parts of the hint, each a list of runs: a shortcut, or the words between shortcuts.
    nonisolated public static func parts(_ text: String) -> [[String]] {
        text.components(separatedBy: " · ").map { part in
            var runs: [String] = [], words: [String] = []
            for word in part.split(separator: " ").map(String.init) {
                if isShortcut(word) {
                    if !words.isEmpty { runs.append(words.joined(separator: " ")); words = [] }
                    runs.append(word)
                } else {
                    words.append(word)
                }
            }
            if !words.isEmpty { runs.append(words.joined(separator: " ")) }
            return runs
        }
    }

    nonisolated public static func isShortcut(_ word: String) -> Bool {
        guard let first = word.first else { return false }
        return "⌃⌥⇧⌘".contains(first) || ["Esc", "esc", "Return", "↩", "Tab", "⇥"].contains(word)
    }
}
