import FrogCore
import FrogKit

/// What a row is: the word on its trailing side and the group it is listed in before anything is typed.
enum CommandKind: Sendable, Equatable {
    case application, command, setting, system, file, calculation, emoji, tool

    var label: String {
        switch self {
        case .application: "Application"
        case .command, .system, .tool: "Command"
        case .setting: "System Settings"
        case .file: "File"
        case .calculation: "Calculator"
        case .emoji: "Emoji"
        }
    }

    var group: String {
        switch self {
        case .application: "Applications"
        case .command: "Commands"
        case .setting: "System Settings"
        case .system: "Mac"
        case .file: "Files"
        case .calculation: "Calculator"
        case .emoji: "Emoji"
        case .tool: "Tools"
        }
    }
}

/// What a row draws in its icon column.
enum CommandIcon: Equatable, Sendable {
    /// An SF Symbol on a tile, in a tint or neutral.
    case symbol(String, FrogTint?)
    /// The Finder icon of a file, folder or app, or of a `uttype:` key; `fallback` until it is read.
    case file(key: String, fallback: String)
    /// An emoji drawn in the icon's place.
    case emoji(String)

    var cacheKey: String? {
        if case .file(let key, _) = self { return key }
        return nil
    }
}

/// What Return (or ⌘Return) does to a row.
struct CommandRun {
    /// What it does, in a word or two, for the footer and the ⌘K list: "Open", "Run", "Copy result".
    var title: String
    /// When set, Return must be pressed twice within `CommandConfirmation.window`; the row says this meanwhile.
    var confirm: String?
    var perform: @MainActor () async throws -> Void

    init(_ title: String, confirm: String? = nil, perform: @escaping @MainActor () async throws -> Void) {
        self.title = title
        self.confirm = confirm
        self.perform = perform
    }
}

/// One row the bar can list.
struct CommandEntry {
    var record: SearchRecord
    var kind: CommandKind
    var icon: CommandIcon
    /// Nil for an informational row: choosing it does nothing.
    var primary: CommandRun?
    /// What ⌘Return runs instead, such as Show in Finder.
    var secondary: CommandRun?
    /// The id a pick is learned under, when it differs from the row's (an action given text is a pick of the action).
    var learnedID: String?
    /// The typed text a pick is learned for, when it differs from the query (the action's name, not its text).
    var learnedText: String?
    /// An assigned global shortcut shown beside the row's kind label when present.
    var shortcut: KeyCombo?

    init(record: SearchRecord, kind: CommandKind, icon: CommandIcon, primary: CommandRun?, secondary: CommandRun? = nil,
         learnedID: String? = nil, learnedText: String? = nil, shortcut: KeyCombo? = nil) {
        self.record = record
        self.kind = kind
        self.icon = icon
        self.primary = primary
        self.secondary = secondary
        self.learnedID = learnedID
        self.learnedText = learnedText
        self.shortcut = shortcut
    }

    var id: String { record.id }
}

/// One of the selected row's actions, as the ⌘K list shows it.
struct CommandRowAction: Equatable {
    let title: String
    /// The keys that run it without the list: "↩" or "⌘↩".
    let keys: String
    let secondary: Bool
}

/// A row as the list draws it.
struct CommandResult: Identifiable, Equatable {
    var record: SearchRecord
    var kind: CommandKind
    var icon: CommandIcon
    var shortcut: KeyCombo? = nil
    var id: String { record.id }
}
