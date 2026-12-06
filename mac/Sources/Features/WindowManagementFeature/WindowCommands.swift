import Foundation
public import FrogCore
public import FrogWindows

/// A window command that is not a layout: it shows something rather than moving the front window.
public enum WindowCommand: String, CaseIterable, Sendable, Identifiable {
    case layoutPicker
    case cheatSheet

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .layoutPicker: "Arrange window…"
        case .cheatSheet: "Window cheat sheet"
        }
    }

    public var symbol: String {
        switch self {
        case .layoutPicker: "rectangle.split.2x1"
        case .cheatSheet: "keyboard"
        }
    }

    /// The id its shortcut is registered under.
    public var actionID: ActionID {
        switch self {
        case .layoutPicker: "windows.arrange"
        case .cheatSheet: "windows.cheat-sheet"
        }
    }
}

extension WindowAction {
    /// The layout's action id, `windows.<slug>`, kept from the old app so saved shortcuts keep working.
    public var actionID: ActionID { ActionID(rawValue: "windows.\(actionSlug)") }

    /// The slug in the layout's action id, kept from the names layouts had when the ids were first given out.
    public var actionSlug: String {
        switch self {
        case .topLeft: "top-left-quarter"
        case .topRight: "top-right-quarter"
        case .bottomLeft: "bottom-left-quarter"
        case .bottomRight: "bottom-right-quarter"
        case .maximize: "maximize-on-display"
        case .restore: "restore-previous-size"
        case .nextDisplay: "move-to-next-display"
        case .previousDisplay: "move-to-previous-display"
        case .toggleFullScreen: "toggle-full-screen"
        case .centeredSmall: "centered-50"
        case .centeredMedium: "centered-70"
        case .centeredLarge: "centered-90"
        default: Self.slug(title)
        }
    }

    /// Lowercase words joined by hyphens: "Left two-thirds" is `left-two-thirds`.
    static func slug(_ title: String) -> String {
        title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
    }

    /// The layout whose action id this is.
    public static func layout(for id: ActionID) -> WindowAction? { allCases.first { $0.actionID == id } }
}

/// How the cheat sheet, the page and the picker group layouts.
public enum WindowLayoutGroups {
    /// The groups in the order they are shown.
    public static let order = ["Halves", "Quarters", "Thirds", "Sizes", "Displays", "Undo"]

    public static func group(for action: WindowAction) -> String {
        switch action {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: "Halves"
        case .topLeft, .topRight, .bottomLeft, .bottomRight: "Quarters"
        case .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds: "Thirds"
        case .maximize, .minimize, .center, .toggleFullScreen, .centeredSmall, .centeredMedium, .centeredLarge: "Sizes"
        case .nextDisplay, .previousDisplay: "Displays"
        case .restore: "Undo"
        }
    }

    /// The settings page's groups, one layout per row. Restore joins Displays rather than standing alone.
    public static let page: [(title: String, actions: [WindowAction])] = [
        ("Halves", [.leftHalf, .rightHalf, .topHalf, .bottomHalf]),
        ("Quarters", [.topLeft, .topRight, .bottomLeft, .bottomRight]),
        ("Thirds", [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds]),
        ("Sizes", [.maximize, .toggleFullScreen, .minimize, .center, .centeredSmall, .centeredMedium, .centeredLarge]),
        ("Displays", [.nextDisplay, .previousDisplay, .restore]),
    ]
}

/// What the window cheat sheet lists: every layout and window command that has a shortcut, grouped.
public enum WindowCheatSheet {
    public struct Item: Equatable, Sendable, Identifiable {
        public var title: String
        public var action: WindowAction?
        public var command: WindowCommand?
        public var combo: KeyCombo
        public var id: String { action?.rawValue ?? command?.rawValue ?? title }
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public var title: String
        public var items: [Item]
        public var id: String { title }
    }

    static let commandsTitle = "Windows"

    /// Sections in group order, each in `WindowAction.allCases` order, then the commands. Empty sections are left out.
    public static func sections(_ settings: WindowsSettings) -> [Section] {
        var items: [String: [Item]] = [:]
        for action in WindowAction.allCases {
            guard let key = settings.shortcuts[action] else { continue }
            items[WindowLayoutGroups.group(for: action), default: []]
                .append(Item(title: action.title, action: action, command: nil, combo: key))
        }
        if settings.layoutPicker, let key = settings.layoutPickerShortcut {
            items[commandsTitle, default: []].append(Item(title: WindowCommand.layoutPicker.title, action: nil, command: .layoutPicker, combo: key))
        }
        if let key = settings.cheatSheetShortcut {
            items[commandsTitle, default: []].append(Item(title: WindowCommand.cheatSheet.title, action: nil, command: .cheatSheet, combo: key))
        }
        return (WindowLayoutGroups.order + [commandsTitle]).compactMap { title in
            items[title].map { Section(title: title, items: $0) }
        }
    }
}

/// What the layout picker lists and which tile is selected: the layouts that place the window, grouped, four tiles to
/// a row in every section, filtered by the typed text.
public struct LayoutPickerModel: Equatable, Sendable {
    public struct Tile: Equatable, Sendable, Identifiable {
        public var action: WindowAction
        public var combo: KeyCombo?
        public var title: String { action.title }
        public var id: String { action.rawValue }
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public var title: String
        public var tiles: [Tile]
        public var id: String { title }
        /// The tiles in rows of `columns`. The two-thirds start a row of their own under the three thirds.
        public var rows: [[Tile]] {
            var rows: [[Tile]] = []
            for tile in tiles {
                let startsRow = tile.action == .leftTwoThirds
                    || (tile.action == .rightTwoThirds && !tiles.contains { $0.action == .leftTwoThirds })
                if rows.isEmpty || rows[rows.count - 1].count == LayoutPickerModel.columns || (startsRow && !rows[rows.count - 1].isEmpty) {
                    rows.append([])
                }
                rows[rows.count - 1].append(tile)
            }
            return rows
        }
    }

    public enum Direction: Sendable { case left, right, up, down }

    public static let columns = 4
    /// The groups, with the two short ones, Displays and Undo, and Center, which keeps the window's size, in one row.
    public static let sectionTitles = ["Halves", "Quarters", "Thirds", "Sizes", "More"]
    static func group(for action: WindowAction) -> String {
        let group = WindowLayoutGroups.group(for: action)
        return group == "Displays" || group == "Undo" || action == .center ? "More" : group
    }
    /// Minimize and full screen leave nothing to place, so the picker does not offer them.
    public static let offered = WindowAction.allCases.filter { $0 != .minimize && $0 != .toggleFullScreen }

    public private(set) var query = ""
    public private(set) var sections: [Section] = []
    public private(set) var selection: WindowAction?
    private let combos: [WindowAction: KeyCombo]

    public init(combos: [WindowAction: KeyCombo] = [:]) {
        self.combos = combos
        sections = Self.sections(query: "", combos: combos)
        selection = sections.first?.tiles.first?.action
    }

    /// Every visible tile's action, in reading order.
    public var visibleActions: [WindowAction] { sections.flatMap { $0.tiles.map(\.action) } }

    public mutating func setQuery(_ text: String) {
        query = text
        sections = Self.sections(query: text, combos: combos)
        if let selection, visibleActions.contains(selection) { return }
        selection = visibleActions.first
    }

    public mutating func select(_ action: WindowAction) {
        guard visibleActions.contains(action) else { return }
        selection = action
    }

    /// Left and right step through the tiles in reading order, across rows and sections; up and down go to the row
    /// above or below, keeping the column where that row is long enough. Both stop at the first and last tile.
    public mutating func move(_ direction: Direction) {
        let rows = sections.flatMap { $0.rows.map { $0.map(\.action) } }
        let order = rows.flatMap { $0 }
        guard let first = order.first else { selection = nil; return }
        guard let selection, let index = order.firstIndex(of: selection),
              let row = rows.firstIndex(where: { $0.contains(selection) }),
              let column = rows[row].firstIndex(of: selection) else { self.selection = first; return }
        switch direction {
        case .left: self.selection = order[max(0, index - 1)]
        case .right: self.selection = order[min(order.count - 1, index + 1)]
        case .up, .down:
            let target = direction == .up ? max(0, row - 1) : min(rows.count - 1, row + 1)
            self.selection = rows[target][min(column, rows[target].count - 1)]
        }
    }

    static func sections(query: String, combos: [WindowAction: KeyCombo]) -> [Section] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sectionTitles.compactMap { title in
            let tiles = offered.filter { group(for: $0) == title }
                .map { Tile(action: $0, combo: combos[$0]) }
                .filter { tile in
                    // The layout's own group too, which More folds in: "undo" still finds Restore.
                    text.isEmpty || ([tile.title, title, WindowLayoutGroups.group(for: tile.action)] + tile.action.keywords)
                        .contains { $0.localizedCaseInsensitiveContains(text) }
                }
            return tiles.isEmpty ? nil : Section(title: title, tiles: tiles)
        }
    }
}
