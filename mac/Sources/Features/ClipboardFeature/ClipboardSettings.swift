public import FrogCore
public import Foundation
import FrogStorage

/// What Clipboard history keeps and how it opens, stored under `clipboard` in settings.json. Every field has a
/// default and decodes on its own, so an old, partial or damaged file never loses the rest.
public struct ClipboardSettings: FeatureSettings {
    /// ⇧⌘V, the old app's default.
    public static let defaultShortcut = KeyCombo(keyCode: 9, modifiers: [.command, .shift])

    /// Opens the history panel. Nil when the person cleared it.
    public var shortcut: KeyCombo? = ClipboardSettings.defaultShortcut
    /// How many unpinned copies are kept, `itemChoices` range.
    public var maxItems: Int = 200
    /// How long an unpinned copy is kept since it was last copied.
    public var keepFor: KeepFor = .month
    public var keepText = true
    public var keepLinks = true
    public var keepImages = true
    public var keepFiles = true
    /// Apps whose copies are never kept.
    public var ignoredApps: [IgnoredApp] = []

    public init() {}

    /// The item counts the page offers.
    public static let itemChoices = [50, 100, 200, 500, 1000]
    public static let itemRange = 1...1000

    public enum KeepFor: String, Codable, CaseIterable, Sendable {
        case day, week, month, quarter, year, forever

        public var title: String {
            switch self {
            case .day: "1 day"
            case .week: "1 week"
            case .month: "1 month"
            case .quarter: "3 months"
            case .year: "1 year"
            case .forever: "Forever"
            }
        }

        public var seconds: TimeInterval? {
            switch self {
            case .day: 86_400
            case .week: 7 * 86_400
            case .month: 30 * 86_400
            case .quarter: 90 * 86_400
            case .year: 365 * 86_400
            case .forever: nil
            }
        }
    }

    public struct IgnoredApp: Codable, Hashable, Sendable, Identifiable {
        public var bundleID: String
        public var name: String
        public var id: String { bundleID }

        public init(bundleID: String, name: String) {
            self.bundleID = bundleID
            self.name = name
        }
    }

    /// The store's limits for these settings.
    var retention: ClipboardRetention {
        ClipboardRetention(maxCount: Self.clamp(maxItems), maxAge: keepFor.seconds)
    }

    /// Which copies get recorded.
    var policy: RecordingPolicy {
        var kinds: Set<ClipboardKind> = []
        if keepText { kinds.insert(.text) }
        if keepLinks { kinds.insert(.link) }
        if keepImages { kinds.insert(.image) }
        if keepFiles { kinds.insert(.files) }
        return RecordingPolicy(kinds: kinds, ignoredBundleIDs: Set(ignoredApps.map(\.bundleID)))
    }

    static func clamp(_ items: Int) -> Int { min(max(items, itemRange.lowerBound), itemRange.upperBound) }

    // MARK: Lenient coding

    enum CodingKeys: String, CodingKey {
        case shortcut, maxItems, keepFor, keepText, keepLinks, keepImages, keepFiles, ignoredApps
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Absent: the default. Present and null: cleared on purpose.
        if container.contains(.shortcut) {
            shortcut = (try? container.decodeNil(forKey: .shortcut)) == true
                ? nil : (try? container.decode(KeyCombo.self, forKey: .shortcut)) ?? Self.defaultShortcut
        }
        if let value = try? container.decode(Int.self, forKey: .maxItems) { maxItems = Self.clamp(value) }
        if let value = try? container.decode(KeepFor.self, forKey: .keepFor) { keepFor = value }
        if let value = try? container.decode(Bool.self, forKey: .keepText) { keepText = value }
        if let value = try? container.decode(Bool.self, forKey: .keepLinks) { keepLinks = value }
        if let value = try? container.decode(Bool.self, forKey: .keepImages) { keepImages = value }
        if let value = try? container.decode(Bool.self, forKey: .keepFiles) { keepFiles = value }
        // One damaged entry drops only itself.
        if var list = try? container.nestedUnkeyedContainer(forKey: .ignoredApps) {
            var apps: [IgnoredApp] = []
            while !list.isAtEnd {
                if let app = try? list.decode(IgnoredApp.self), !app.bundleID.isEmpty, !apps.contains(where: { $0.bundleID == app.bundleID }) {
                    apps.append(app)
                } else if (try? list.decode(JSONValue.self)) == nil {
                    break
                }
            }
            ignoredApps = apps
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(shortcut, forKey: .shortcut)
        try container.encode(maxItems, forKey: .maxItems)
        try container.encode(keepFor, forKey: .keepFor)
        try container.encode(keepText, forKey: .keepText)
        try container.encode(keepLinks, forKey: .keepLinks)
        try container.encode(keepImages, forKey: .keepImages)
        try container.encode(keepFiles, forKey: .keepFiles)
        try container.encode(ignoredApps, forKey: .ignoredApps)
    }
}

/// The part of the settings the recorder reads, off the main actor.
struct RecordingPolicy: Sendable, Equatable {
    var kinds: Set<ClipboardKind> = Set(ClipboardKind.allCases)
    var ignoredBundleIDs: Set<String> = []
}
