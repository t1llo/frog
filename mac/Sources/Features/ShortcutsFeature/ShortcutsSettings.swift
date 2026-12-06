public import Foundation
public import FrogCore

/// An app a shortcut opens: its bundle ID finds it wherever it moves, and its path tells apart copies that share
/// one (Xcode and Xcode-beta).
public struct AppTarget: Codable, Hashable, Sendable {
    public var bundleID: String?
    public var path: String?
    /// The app's name when it was chosen, shown while it can't be found.
    public var name: String

    public init(bundleID: String?, path: String?, name: String) {
        self.bundleID = bundleID
        self.path = path
        self.name = name
    }

    private enum CodingKeys: String, CodingKey { case bundleID, path, name }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = (try? container.decodeIfPresent(String.self, forKey: .bundleID))?.nonEmpty
        path = (try? container.decodeIfPresent(String.self, forKey: .path))?.nonEmpty
        let stored = (try? container.decodeIfPresent(String.self, forKey: .name))?.nonEmpty
        guard bundleID != nil || path != nil else {
            throw DecodingError.dataCorruptedError(forKey: .bundleID, in: container,
                                                   debugDescription: "An app needs a bundle ID or a path.")
        }
        name = stored ?? AppTarget.name(fromPath: path) ?? bundleID ?? ""
    }

    /// "Safari" from "/Applications/Safari.app".
    static func name(fromPath path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.nonEmpty
    }
}

/// One global shortcut: a key and what it does. A binding without a key is kept, so a target chosen before its
/// key was recorded stays on the page.
public struct ShortcutBinding: Codable, Hashable, Sendable, Identifiable {
    public enum Target: Hashable, Sendable {
        /// Opens the app, or deals with it when it is already in front (`FrontmostBehavior`).
        case app(AppTarget)
        /// Runs an action from the `ActionRegistry`, offered on the `.shortcut` surface.
        case action(ActionID)
    }

    public var id: UUID
    public var key: KeyCombo?
    public var target: Target

    public init(id: UUID = UUID(), key: KeyCombo? = nil, target: Target) {
        self.id = id
        self.key = key
        self.target = target
    }

    /// The id the binding's key is registered under with `InputService`, unique to the binding, so another
    /// feature's recorder never takes it for its own.
    public var inputID: ActionID { ActionID(rawValue: "\(ShortcutBinding.inputPrefix)\(id.uuidString)") }
    static let inputPrefix = "shortcuts.binding."

    public var app: AppTarget? { if case .app(let app) = target { app } else { nil } }
    public var actionID: ActionID? { if case .action(let id) = target { id } else { nil } }

    private enum CodingKeys: String, CodingKey { case id, key, app, action }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        // A key that doesn't read is dropped; the binding stays, so the key can be recorded again.
        key = (try? container.decodeIfPresent(KeyCombo.self, forKey: .key)) ?? nil
        if let app = (try? container.decodeIfPresent(AppTarget.self, forKey: .app)) ?? nil {
            target = .app(app)
        } else if let action = (try? container.decodeIfPresent(String.self, forKey: .action))?.nonEmpty {
            target = .action(ActionID(rawValue: action))
        } else {
            throw DecodingError.dataCorruptedError(forKey: .action, in: container,
                                                   debugDescription: "A shortcut needs an app or an action.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(key, forKey: .key)
        switch target {
        case .app(let app): try container.encode(app, forKey: .app)
        case .action(let id): try container.encode(id.rawValue, forKey: .action)
        }
    }
}

/// What an app's shortcut does when that app is already in front.
public enum FrontmostBehavior: String, Codable, CaseIterable, Sendable {
    /// Brings its next window forward; hides the app when it has only one.
    case nextWindow
    /// Hides it, so the shortcut toggles the app.
    case hide
    /// Leaves it in front (and lets it open a window when it has none).
    case stay

    public var title: String {
        switch self {
        case .nextWindow: "Show its next window"
        case .hide: "Hide it"
        case .stay: "Keep it in front"
        }
    }
}

/// `shortcuts` in settings.json.
public struct ShortcutsSettings: FeatureSettings {
    public var bindings: [ShortcutBinding] = []
    /// Shows every Frog shortcut while held.
    public var referenceShortcut: KeyCombo?
    public var whenAppIsFrontmost: FrontmostBehavior = .nextWindow

    public init() {}

    public init(bindings: [ShortcutBinding], referenceShortcut: KeyCombo? = nil,
                whenAppIsFrontmost: FrontmostBehavior = .nextWindow) {
        self.bindings = bindings
        self.referenceShortcut = referenceShortcut
        self.whenAppIsFrontmost = whenAppIsFrontmost
    }

    private enum CodingKeys: String, CodingKey { case bindings, referenceShortcut, whenAppIsFrontmost }

    /// Reads whatever it can: a binding that doesn't read is skipped, the others are kept; a field that doesn't
    /// read takes its default. Two bindings with one id get ids of their own.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let lossy = (try? container.decodeIfPresent([Lossy<ShortcutBinding>].self, forKey: .bindings)) ?? nil
        var seen = Set<UUID>()
        bindings = (lossy ?? []).compactMap(\.value).map { binding in
            var binding = binding
            if !seen.insert(binding.id).inserted {
                binding.id = UUID()
                seen.insert(binding.id)
            }
            return binding
        }
        referenceShortcut = (try? container.decodeIfPresent(KeyCombo.self, forKey: .referenceShortcut)) ?? nil
        whenAppIsFrontmost = (try? container.decodeIfPresent(FrontmostBehavior.self, forKey: .whenAppIsFrontmost))
            ?? .nextWindow
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bindings, forKey: .bindings)
        try container.encodeIfPresent(referenceShortcut, forKey: .referenceShortcut)
        try container.encode(whenAppIsFrontmost, forKey: .whenAppIsFrontmost)
    }

    // MARK: Editing

    public func binding(_ id: UUID) -> ShortcutBinding? { bindings.first { $0.id == id } }

    /// Gives a binding a key. A key another binding had moves here and leaves that one without a key.
    public mutating func setKey(_ key: KeyCombo?, for id: UUID) {
        guard let index = bindings.firstIndex(where: { $0.id == id }) else { return }
        if let key {
            for other in bindings.indices where other != index && bindings[other].key == key { bindings[other].key = nil }
            if referenceShortcut == key { referenceShortcut = nil }
        }
        bindings[index].key = key
    }

    /// Adds a binding for `target`, without a key until one is recorded. An app or action that already has a
    /// binding gets no second one: its id is returned instead.
    @discardableResult
    public mutating func add(_ target: ShortcutBinding.Target) -> UUID {
        if let existing = bindings.first(where: { Self.sameTarget($0.target, target) }) { return existing.id }
        let binding = ShortcutBinding(target: target)
        bindings.append(binding)
        return binding.id
    }

    public mutating func remove(_ id: UUID) { bindings.removeAll { $0.id == id } }

    public mutating func setReferenceShortcut(_ key: KeyCombo?) {
        if let key { for index in bindings.indices where bindings[index].key == key { bindings[index].key = nil } }
        referenceShortcut = key
    }

    static func sameTarget(_ left: ShortcutBinding.Target, _ right: ShortcutBinding.Target) -> Bool {
        switch (left, right) {
        case (.action(let a), .action(let b)): a == b
        case (.app(let a), .app(let b)):
            // Same copy, or the same app by ID when neither names a copy.
            if let pathA = a.path, let pathB = b.path { pathA == pathB } else { a.bundleID != nil && a.bundleID == b.bundleID }
        default: false
        }
    }
}

/// Decodes an element of a list or nothing, so one bad element doesn't lose the list.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
