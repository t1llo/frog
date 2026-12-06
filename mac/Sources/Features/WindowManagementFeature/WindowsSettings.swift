import CoreGraphics
public import FrogCore
public import FrogWindows

/// The Windows feature's settings, stored under `windows`. Every field has a default and decodes leniently, so an old,
/// partial or broken file still loads.
public struct WindowsSettings: FeatureSettings {
    public static let gapRange = 0...40

    /// Each layout's shortcut. A layout left out has none; a file without this key gets `WindowShortcutScheme`'s.
    public var shortcuts: [WindowAction: KeyCombo] = WindowShortcutScheme.layouts
    /// Points around the display edge and between windows that layouts place side by side, 0 to 40.
    public var gap = 0
    /// A half shortcut pressed again cycles through ½, ⅔ and ⅓.
    public var cycleSizes = false
    /// Thirds run top to bottom on a display taller than wide.
    public var portraitThirds = true
    /// Layouts keep Stage Manager's strip free while it is on.
    public var respectStageManager = true
    /// A window dropped on a screen edge or corner fills that part of the screen.
    public var dragToSnap = false
    /// A snapped window gets its earlier size back when it is dragged away.
    public var restoreOnDrag = true
    /// Holding Shift while dragging a window shows zones to drop it into.
    public var zoneOverlay = false
    /// The zones the overlay shows.
    public var zones = ZoneGrid.default
    /// The layout picker opens from its shortcut and the command bar.
    public var layoutPicker = false
    public var layoutPickerShortcut: KeyCombo?
    /// Held, shows every window shortcut.
    public var cheatSheetShortcut: KeyCombo?

    public init() {}

    /// The gap kept to its range.
    public var clampedGap: Int { min(Self.gapRange.upperBound, max(Self.gapRange.lowerBound, gap)) }

    /// Window drags are watched: for drag to snap, the zone overlay, or both.
    public var watchesDrags: Bool { dragToSnap || zoneOverlay }

    /// How layouts use the displays, given macOS's own window settings.
    public func layoutOptions(_ macOS: MacWindowManagerSettings, cycling: Bool = true) -> WindowLayoutOptions {
        WindowLayoutOptions(gap: CGFloat(clampedGap), portraitThirds: portraitThirds,
                            leadingInset: respectStageManager && macOS.stageManager ? WindowLayoutOptions.stageManagerInset : 0,
                            cycleSizes: cycling && cycleSizes)
    }

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case shortcuts, gap, cycleSizes, portraitThirds, respectStageManager, dragToSnap, restoreOnDrag, zoneOverlay, zones
        case layoutPicker, layoutPickerShortcut, cheatSheetShortcut
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: any Decoder) throws {
        self.init()
        guard let values = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        func read<T: Decodable>(_ key: CodingKeys, _ type: T.Type = T.self) -> T? { (try? values.decodeIfPresent(T.self, forKey: key)) ?? nil }
        if values.contains(.shortcuts) {
            var shortcuts: [WindowAction: KeyCombo] = [:]
            // One unreadable or unknown entry drops only itself.
            if let table = try? values.nestedContainer(keyedBy: AnyKey.self, forKey: .shortcuts) {
                for key in table.allKeys {
                    guard let action = WindowAction(rawValue: key.stringValue),
                          let combo = (try? table.decodeIfPresent(KeyCombo.self, forKey: key)) ?? nil else { continue }
                    shortcuts[action] = combo
                }
            }
            self.shortcuts = shortcuts
        }
        gap = read(.gap) ?? gap
        gap = clampedGap
        cycleSizes = read(.cycleSizes) ?? cycleSizes
        portraitThirds = read(.portraitThirds) ?? portraitThirds
        respectStageManager = read(.respectStageManager) ?? respectStageManager
        dragToSnap = read(.dragToSnap) ?? dragToSnap
        restoreOnDrag = read(.restoreOnDrag) ?? restoreOnDrag
        zoneOverlay = read(.zoneOverlay) ?? zoneOverlay
        zones = read(.zones) ?? zones
        layoutPicker = read(.layoutPicker) ?? layoutPicker
        layoutPickerShortcut = read(.layoutPickerShortcut)
        cheatSheetShortcut = read(.cheatSheetShortcut)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        var table = values.nestedContainer(keyedBy: AnyKey.self, forKey: .shortcuts)
        for (action, combo) in shortcuts.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            try table.encode(combo, forKey: AnyKey(stringValue: action.rawValue))
        }
        try values.encode(gap, forKey: .gap)
        try values.encode(cycleSizes, forKey: .cycleSizes)
        try values.encode(portraitThirds, forKey: .portraitThirds)
        try values.encode(respectStageManager, forKey: .respectStageManager)
        try values.encode(dragToSnap, forKey: .dragToSnap)
        try values.encode(restoreOnDrag, forKey: .restoreOnDrag)
        try values.encode(zoneOverlay, forKey: .zoneOverlay)
        try values.encode(zones, forKey: .zones)
        try values.encode(layoutPicker, forKey: .layoutPicker)
        try values.encodeIfPresent(layoutPickerShortcut, forKey: .layoutPickerShortcut)
        try values.encodeIfPresent(cheatSheetShortcut, forKey: .cheatSheetShortcut)
    }
}

/// The window shortcuts Frog gives out: ⌃⌥ with arrows and letters for the layouts, ⌃⌥⌘ arrows for displays.
public enum WindowShortcutScheme {
    private static let controlOption: KeyCombo.Modifiers = [.control, .option]
    private static let controlOptionCommand: KeyCombo.Modifiers = [.control, .option, .command]

    public static let layouts: [WindowAction: KeyCombo] = [
        .leftHalf: KeyCombo(keyCode: 123, modifiers: controlOption),
        .rightHalf: KeyCombo(keyCode: 124, modifiers: controlOption),
        .topHalf: KeyCombo(keyCode: 126, modifiers: controlOption),
        .bottomHalf: KeyCombo(keyCode: 125, modifiers: controlOption),
        .topLeft: KeyCombo(keyCode: 32, modifiers: controlOption),        // U
        .topRight: KeyCombo(keyCode: 34, modifiers: controlOption),       // I
        .bottomLeft: KeyCombo(keyCode: 38, modifiers: controlOption),     // J
        .bottomRight: KeyCombo(keyCode: 40, modifiers: controlOption),    // K
        .leftThird: KeyCombo(keyCode: 2, modifiers: controlOption),       // D
        .centerThird: KeyCombo(keyCode: 3, modifiers: controlOption),     // F
        .rightThird: KeyCombo(keyCode: 5, modifiers: controlOption),      // G
        .leftTwoThirds: KeyCombo(keyCode: 14, modifiers: controlOption),  // E
        .rightTwoThirds: KeyCombo(keyCode: 17, modifiers: controlOption), // T
        .maximize: KeyCombo(keyCode: 36, modifiers: controlOption),       // Return
        .center: KeyCombo(keyCode: 8, modifiers: controlOption),          // C
        .restore: KeyCombo(keyCode: 51, modifiers: controlOption),        // Delete
        .nextDisplay: KeyCombo(keyCode: 124, modifiers: controlOptionCommand),
        .previousDisplay: KeyCombo(keyCode: 123, modifiers: controlOptionCommand),
    ]

    public static let layoutPicker = KeyCombo(keyCode: 13, modifiers: controlOption) // W
    public static let cheatSheet = KeyCombo(keyCode: 44, modifiers: controlOption)   // /

    /// What "Suggested shortcuts" did.
    public struct Result: Equatable, Sendable {
        public var settings: WindowsSettings
        /// Titles of the layouts and commands that got a shortcut, in order.
        public var added: [String]
        /// Titles of those left out because their shortcut is in use.
        public var skipped: [String]

        /// The line shown under the button.
        public var summary: String {
            guard !added.isEmpty else { return "Every suggested shortcut is already assigned or in use" }
            let count = added.count == 1 ? "Added 1 shortcut." : "Added \(added.count) shortcuts."
            guard !skipped.isEmpty else { return count }
            let listed = skipped.prefix(3).joined(separator: ", ")
            let rest = skipped.count > 3 ? " and \(skipped.count - 3) more" : ""
            return "\(count) Skipped \(skipped.count) already in use: \(listed)\(rest)"
        }
    }

    /// Gives every layout and command without a shortcut its suggested one, unless `inUse` says another holds it.
    /// Never changes a shortcut that is set.
    public static func apply(to settings: WindowsSettings, inUse: (KeyCombo) -> Bool) -> Result {
        var result = settings
        var used = Set(settings.shortcuts.values)
        if let key = settings.layoutPickerShortcut { used.insert(key) }
        if let key = settings.cheatSheetShortcut { used.insert(key) }
        var added: [String] = [], skipped: [String] = []
        func take(_ key: KeyCombo, title: String) -> Bool {
            guard !used.contains(key), !inUse(key) else { skipped.append(title); return false }
            used.insert(key)
            added.append(title)
            return true
        }
        for action in WindowAction.allCases {
            guard let key = layouts[action], settings.shortcuts[action] == nil else { continue }
            if take(key, title: action.title) { result.shortcuts[action] = key }
        }
        if settings.layoutPickerShortcut == nil, take(layoutPicker, title: WindowCommand.layoutPicker.title) {
            result.layoutPickerShortcut = layoutPicker
        }
        if settings.cheatSheetShortcut == nil, take(cheatSheet, title: WindowCommand.cheatSheet.title) {
            result.cheatSheetShortcut = cheatSheet
        }
        return Result(settings: result, added: added, skipped: skipped)
    }
}
