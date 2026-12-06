public import Observation

public struct ActionID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }
}

/// Where an action may be offered.
public enum ActionSurface: Hashable, Sendable, Codable {
    /// Listed and searchable in the command bar.
    case commandBar
    /// Can be bound to a global shortcut in Shortcuts.
    case shortcut
}

/// How an action was started, with any text it was given.
public struct ActionInput: Sendable {
    public enum Source: Sendable { case commandBar, shortcut, settings, test }
    public var source: Source
    /// What was typed after the action in the command bar, if anything.
    public var text: String?

    public init(source: Source, text: String? = nil) {
        self.source = source
        self.text = text
    }
}

/// Something a feature can do, offered to the command bar and Shortcuts. This is how features cooperate without
/// importing each other.
public struct Action: Identifiable, Sendable {
    public let id: ActionID
    public let title: String
    public let subtitle: String?
    /// Extra words the command bar matches, beyond the title.
    public let keywords: [String]
    /// An SF Symbol.
    public let symbol: String
    public let surfaces: Set<ActionSurface>
    public let defaultShortcut: KeyCombo?
    public let run: @MainActor @Sendable (ActionInput) async throws -> Void

    public init(id: ActionID, title: String, subtitle: String? = nil, keywords: [String] = [], symbol: String,
                surfaces: Set<ActionSurface> = [.commandBar, .shortcut], defaultShortcut: KeyCombo? = nil,
                run: @escaping @MainActor @Sendable (ActionInput) async throws -> Void) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.symbol = symbol
        self.surfaces = surfaces
        self.defaultShortcut = defaultShortcut
        self.run = run
    }
}

/// Every action of every running feature. A feature registers its actions in `start()` and they leave with
/// `removeAll(owner:)` when it stops.
@MainActor
@Observable
public final class ActionRegistry {
    public private(set) var actions: [Action] = [] {
        didSet { index = Dictionary(uniqueKeysWithValues: actions.enumerated().map { ($1.id, $0) }) }
    }
    @ObservationIgnored private var owners: [ActionID: FeatureID] = [:]
    /// Position of each action in `actions`, so lookups by id are constant-time.
    @ObservationIgnored private var index: [ActionID: Int] = [:]

    public init() {}

    public func register(_ new: [Action], owner: FeatureID) {
        for action in new {
            precondition(owners[action.id] == nil || owners[action.id] == owner, "Action \(action.id) is registered twice.")
            owners[action.id] = owner
        }
        let ids = Set(new.map(\.id))
        actions = actions.filter { !ids.contains($0.id) } + new
    }

    public func removeAll(owner: FeatureID) {
        let gone = Set(owners.filter { $0.value == owner }.keys)
        guard !gone.isEmpty else { return }
        gone.forEach { owners[$0] = nil }
        actions.removeAll { gone.contains($0.id) }
    }

    public func action(_ id: ActionID) -> Action? { index[id].map { actions[$0] } }

    public func owner(of id: ActionID) -> FeatureID? { owners[id] }

    public func actions(on surface: ActionSurface) -> [Action] { actions.filter { $0.surfaces.contains(surface) } }

    public func run(_ id: ActionID, _ input: ActionInput) async throws {
        guard let action = action(id) else { throw ActionError.unknown(id) }
        try await Perf.measure("action \(id.rawValue)") { try await action.run(input) }
    }
}

public enum ActionError: Error, Equatable {
    case unknown(ActionID)
}
