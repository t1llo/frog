public import FrogCore
public import FrogInput
import Foundation

/// A global shortcut Frog has registered, and the action it belongs to.
public struct RegisteredShortcut: Equatable, Sendable {
    public let combo: KeyCombo
    public let action: ActionID
    public init(combo: KeyCombo, action: ActionID) { self.combo = combo; self.action = action }
}

/// What the shortcut reference needs to list every shortcut in Frog, not only Shortcuts' own: the composition
/// root registers one (`services.register((any ShortcutDirectory).self, …)`) built on `InputService`'s
/// registrations and the feature catalog. Without one, the reference lists Shortcuts' keys and the default keys
/// that features hold now.
@MainActor
public protocol ShortcutDirectory: AnyObject {
    /// Every combo registered with `InputService` now.
    func registeredShortcuts() -> [RegisteredShortcut]
    /// A feature's name, symbol and group, for its caption in the reference and the action picker.
    func featureInfo(_ id: FeatureID) -> FeatureInfo?
}

/// A `ShortcutDirectory` backed by `InputService.registeredShortcuts()` and a mutable `infoLookup` closure that the
/// composition root / `AppDelegate` connects to the feature catalog.
@MainActor
public final class InputShortcutDirectory: ShortcutDirectory {
    private let input: any InputService
    public var infoLookup: @MainActor (FeatureID) -> FeatureInfo?

    public init(input: any InputService, infoLookup: @escaping @MainActor (FeatureID) -> FeatureInfo? = { _ in nil }) {
        self.input = input
        self.infoLookup = infoLookup
    }

    public func registeredShortcuts() -> [RegisteredShortcut] {
        input.registeredShortcuts().map { RegisteredShortcut(combo: $0.combo, action: $0.action) }
    }

    public func featureInfo(_ id: FeatureID) -> FeatureInfo? {
        infoLookup(id)
    }
}

/// One row of the shortcut reference.
public struct ReferenceItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let combo: KeyCombo
    /// The app an app shortcut opens, whose icon the row shows.
    public let appPath: String?
}

/// One group of the shortcut reference: a feature and its keys.
public struct ReferenceGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let items: [ReferenceItem]
}

@MainActor
enum ReferenceBuilder {
    /// The groups the reference shows: each feature's keys under its name, features in sidebar order, Shortcuts'
    /// own keys (apps, actions bound here, the reference's own key) under Shortcuts. A combo is listed once.
    static func groups(registered: [RegisteredShortcut], registry: ActionRegistry, own: FeatureInfo,
                       bindings: [(binding: ShortcutBinding, label: BindingLabel)], referenceShortcut: KeyCombo?,
                       info: (FeatureID) -> FeatureInfo?) -> [ReferenceGroup] {
        var seen = Set<KeyCombo>()
        var mine: [ReferenceItem] = []
        for (binding, label) in bindings {
            guard let key = binding.key, seen.insert(key).inserted else { continue }
            mine.append(ReferenceItem(id: binding.id.uuidString, title: label.title, symbol: label.symbol, combo: key,
                                      appPath: binding.app?.path))
        }
        if let referenceShortcut, seen.insert(referenceShortcut).inserted {
            mine.append(ReferenceItem(id: ShortcutsFeature.referenceActionID.rawValue, title: "Show shortcuts",
                                      symbol: "command", combo: referenceShortcut, appPath: nil))
        }

        var byFeature: [FeatureID: [ReferenceItem]] = [:]
        for entry in registered where !entry.action.rawValue.hasPrefix("shortcuts.") {
            guard seen.insert(entry.combo).inserted else { continue }
            let owner = registry.owner(of: entry.action) ?? BindingResolver.owner(guessedFrom: entry.action)
            let action = registry.action(entry.action)
            byFeature[owner, default: []].append(ReferenceItem(
                id: entry.action.rawValue, title: action?.title ?? BindingResolver.readable(entry.action),
                symbol: action?.symbol ?? info(owner)?.symbol ?? "command", combo: entry.combo, appPath: nil))
        }
        if !mine.isEmpty { byFeature[own.id, default: []].insert(contentsOf: mine, at: 0) }

        let order = FeatureGroup.allCases
        func lookup(_ id: FeatureID) -> FeatureInfo? { id == own.id ? own : info(id) }
        let features = byFeature.keys.sorted { left, right in
            let a = lookup(left), b = lookup(right)
            let ga = a.flatMap { order.firstIndex(of: $0.group) } ?? order.count
            let gb = b.flatMap { order.firstIndex(of: $0.group) } ?? order.count
            if ga != gb { return ga < gb }
            let na = a?.name ?? BindingResolver.readable(left), nb = b?.name ?? BindingResolver.readable(right)
            return na.localizedStandardCompare(nb) == .orderedAscending
        }
        return features.map { feature in
            let items = byFeature[feature] ?? []
            return ReferenceGroup(id: feature.rawValue, title: lookup(feature)?.name ?? BindingResolver.readable(feature),
                                  // Shortcuts' keys keep the page's order; another feature's are by title.
                                  items: feature == own.id ? items : items.sorted {
                                      $0.title.localizedStandardCompare($1.title) == .orderedAscending
                                  })
        }
    }

    /// The keys features hold by their declared default, when no `ShortcutDirectory` lists them all: an action
    /// whose default combo is registered to it now.
    static func defaults(registry: ActionRegistry, owner: (KeyCombo) -> ActionID?) -> [RegisteredShortcut] {
        registry.actions.compactMap { action in
            guard let combo = action.defaultShortcut, owner(combo) == action.id else { return nil }
            return RegisteredShortcut(combo: combo, action: action.id)
        }
    }
}

/// How tall the reference panel is for its groups: as tall as its rows, up to what the display allows (it is read
/// while a key is held, so it can't be scrolled), never shorter than the empty state.
enum ReferenceLayout {
    static let width: CGFloat = 420
    static let padding: CGFloat = 20
    static let titleHeight: CGFloat = 22
    static let titleGap: CGFloat = 12
    static let rowHeight: CGFloat = 30
    static let firstCaption: CGFloat = 10 + 15 + 4
    static let caption: CGFloat = 16 + 15 + 4
    static let cardBottom: CGFloat = 6
    static let emptyHeight: CGFloat = 250

    static func height(for groups: [ReferenceGroup], maximum: CGFloat) -> CGFloat {
        let content: CGFloat
        if groups.isEmpty {
            content = emptyHeight
        } else {
            let rows = CGFloat(groups.reduce(0) { $0 + $1.items.count })
            content = padding * 2 + titleHeight + titleGap + firstCaption + caption * CGFloat(groups.count - 1)
                + rows * rowHeight + cardBottom
        }
        return min(max(maximum, 320), content.rounded(.up))
    }
}
