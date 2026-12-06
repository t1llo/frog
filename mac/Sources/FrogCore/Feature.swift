public import SwiftUI

/// A stable, dotted name for a feature, such as `clipboard` or `window.switcher`. Settings are stored under it,
/// so it never changes once shipped.
public struct FeatureID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }
}

/// Where a feature sits in the settings sidebar.
public enum FeatureGroup: String, CaseIterable, Sendable, Codable {
    case text, keyboard, windows, status, tools

    public var title: String {
        switch self {
        case .text: "Text"
        case .keyboard: "Keyboard"
        case .windows: "Windows"
        case .status: "Status"
        case .tools: "Tools"
        }
    }
}

/// What the settings window and the command bar show about a feature, known without constructing it.
public struct FeatureInfo: Sendable {
    public let id: FeatureID
    public let name: String
    /// An SF Symbol.
    public let symbol: String
    public let group: FeatureGroup
    /// One line under the name in the features list.
    public let summary: String
    public let enabledByDefault: Bool

    public init(id: FeatureID, name: String, symbol: String, group: FeatureGroup, summary: String, enabledByDefault: Bool = true) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.group = group
        self.summary = summary
        self.enabledByDefault = enabledByDefault
    }
}

/// One of Frog's features. A switched-off feature is never constructed; switching it off calls `stop()` and drops it,
/// so nothing of it keeps running.
///
/// A feature gets everything from its `FeatureContext`: the services it needs (as protocols, so tests pass fakes),
/// its own settings, and the action registry through which it offers work to the command bar and Shortcuts.
/// Features never import each other.
@MainActor
public protocol Feature: AnyObject {
    static var info: FeatureInfo { get }
    init(context: FeatureContext)
    /// Registers actions and shortcuts and begins observing. Must return quickly: heavy work goes to a task.
    func start() async
    /// Undoes everything `start()` did.
    func stop() async
    /// The feature's page in the settings window.
    func settingsView() -> AnyView
}
