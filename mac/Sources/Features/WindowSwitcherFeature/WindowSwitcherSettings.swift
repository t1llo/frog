public import FrogCore
import Foundation

/// The window switcher's settings, under `window-switcher` in settings.json. Every field has a default, and a field
/// that is missing or unreadable falls back to it without losing the others.
public struct WindowSwitcherSettings: FeatureSettings {
    /// ⌘Tab, the old app's default: hold Command, press Tab to step.
    public static let defaultShortcut = KeyCombo(keyCode: 48, modifiers: .command)
    public static let showDelayRange = 0...1000
    public static let defaultShowDelay = 80

    /// The chord that opens the switcher while its modifiers are held; nil turns it off (Show window list stays).
    public var shortcut: KeyCombo? = WindowSwitcherSettings.defaultShortcut
    public var includeMinimized = true
    /// Windows parked on other Desktops (Spaces).
    public var includeOtherSpaces = true
    /// Windows of apps hidden with ⌘H.
    public var includeHiddenApps = true
    /// How long the shortcut must be held before the panel shows. A press released sooner switches to the previous
    /// window without showing it. 80 ms, as the old app waited; 0 shows it at once.
    public var showDelayMilliseconds = WindowSwitcherSettings.defaultShowDelay

    public init() {}

    public init(shortcut: KeyCombo?, includeMinimized: Bool = true, includeOtherSpaces: Bool = true,
                includeHiddenApps: Bool = true, showDelayMilliseconds: Int = WindowSwitcherSettings.defaultShowDelay) {
        self.shortcut = shortcut
        self.includeMinimized = includeMinimized
        self.includeOtherSpaces = includeOtherSpaces
        self.includeHiddenApps = includeHiddenApps
        self.showDelayMilliseconds = Self.clampDelay(showDelayMilliseconds)
    }

    enum CodingKeys: String, CodingKey {
        case shortcut, includeMinimized, includeOtherSpaces, includeHiddenApps, showDelayMilliseconds
    }

    public init(from decoder: any Decoder) throws {
        let defaults = WindowSwitcherSettings()
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { self = defaults; return }
        if container.contains(.shortcut) {
            // An explicit null is "no shortcut"; anything unreadable is the default.
            if (try? container.decodeNil(forKey: .shortcut)) == true {
                shortcut = nil
            } else {
                shortcut = (try? container.decode(KeyCombo.self, forKey: .shortcut)) ?? defaults.shortcut
            }
        }
        includeMinimized = (try? container.decodeIfPresent(Bool.self, forKey: .includeMinimized)) ?? defaults.includeMinimized
        includeOtherSpaces = (try? container.decodeIfPresent(Bool.self, forKey: .includeOtherSpaces)) ?? defaults.includeOtherSpaces
        includeHiddenApps = (try? container.decodeIfPresent(Bool.self, forKey: .includeHiddenApps)) ?? defaults.includeHiddenApps
        let delay = (try? container.decodeIfPresent(Int.self, forKey: .showDelayMilliseconds))
            ?? (try? container.decodeIfPresent(Double.self, forKey: .showDelayMilliseconds)).map { $0.isFinite ? Int(max(-1_000_000, min(1_000_000, $0))) : 0 }
        showDelayMilliseconds = Self.clampDelay(delay ?? defaults.showDelayMilliseconds)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Written even when nil, so "no shortcut" survives a reload instead of turning back into the default.
        try container.encode(shortcut, forKey: .shortcut)
        try container.encode(includeMinimized, forKey: .includeMinimized)
        try container.encode(includeOtherSpaces, forKey: .includeOtherSpaces)
        try container.encode(includeHiddenApps, forKey: .includeHiddenApps)
        try container.encode(showDelayMilliseconds, forKey: .showDelayMilliseconds)
    }

    static func clampDelay(_ value: Int) -> Int {
        min(showDelayRange.upperBound, max(showDelayRange.lowerBound, value))
    }

    var showDelay: Duration { .milliseconds(Self.clampDelay(showDelayMilliseconds)) }

    var inclusion: SwitcherInclusion {
        SwitcherInclusion(minimized: includeMinimized, otherSpaces: includeOtherSpaces, hiddenApps: includeHiddenApps)
    }

    /// The modifiers a held session needs: the chord's, without Shift (Shift steps backwards).
    static func isUsableChord(_ combo: KeyCombo) -> Bool {
        !combo.modifiers.subtracting([.shift, .function]).isEmpty && !combo.modifiers.contains(.function)
    }
}
