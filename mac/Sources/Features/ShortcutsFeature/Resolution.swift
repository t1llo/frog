public import FrogCore
import Foundation

/// Where a binding stands against the actions running now. Recomputed whenever the registry changes, so a
/// binding to an action of a feature that is off waits, saved, and works again when that feature starts.
public enum BindingState: Equatable, Sendable {
    /// Its key is registered (or will be, once it has one).
    case ready
    /// Its action isn't offered now: the feature that has it is off, or it no longer exists.
    case unavailable
    /// Its action exists but can't run from a shortcut.
    case notForShortcuts
}

/// What a binding shows on the page and in the shortcut reference.
public struct BindingLabel: Equatable, Sendable {
    public var title: String
    public var symbol: String
    /// The feature the action belongs to, for actions.
    public var featureName: String?
}

/// Resolution against the registry. Pure over the registry's current actions, so tests build any registry.
@MainActor
enum BindingResolver {
    static func state(of binding: ShortcutBinding, in registry: ActionRegistry) -> BindingState {
        guard let id = binding.actionID else { return .ready }
        guard let action = registry.action(id) else { return .unavailable }
        return action.surfaces.contains(.shortcut) ? .ready : .notForShortcuts
    }

    static func label(of binding: ShortcutBinding, in registry: ActionRegistry,
                      featureName: (FeatureID) -> String) -> BindingLabel {
        switch binding.target {
        case .app(let app):
            return BindingLabel(title: app.name, symbol: "app", featureName: nil)
        case .action(let id):
            if let action = registry.action(id) {
                return BindingLabel(title: action.title, symbol: action.symbol,
                                    featureName: registry.owner(of: id).map(featureName))
            }
            if let command = MacCommand(actionID: id) {
                return BindingLabel(title: command.title, symbol: command.symbol, featureName: nil)
            }
            return BindingLabel(title: readable(id), symbol: "bolt", featureName: featureName(owner(guessedFrom: id)))
        }
    }

    /// What the page says under a binding that can't run now.
    static func explanation(_ state: BindingState, binding: ShortcutBinding, featureName: (FeatureID) -> String) -> String? {
        switch state {
        case .ready: return nil
        case .unavailable:
            guard let id = binding.actionID else { return nil }
            return "Unavailable while \(featureName(owner(guessedFrom: id))) is off. Kept for when it's back."
        case .notForShortcuts: return "This action can't run from a shortcut."
        }
    }

    /// The feature an action most likely belongs to when it isn't registered: actions are named after their
    /// feature ("clipboard.open", "window.switcher.show").
    static func owner(guessedFrom id: ActionID) -> FeatureID {
        FeatureID(rawValue: String(id.rawValue.prefix { $0 != "." }))
    }

    /// "Open history" from "clipboard.open-history", for an action that isn't registered and has no title.
    static func readable(_ id: ActionID) -> String {
        let last = id.rawValue.split(separator: ".").last.map(String.init) ?? id.rawValue
        let words = last.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// A feature's name from its id when nothing better is known: "window.switcher" is "Window switcher".
    static func readable(_ id: FeatureID) -> String {
        let words = id.rawValue.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// Every action that can be bound, grouped by the feature that offers it, features in sidebar order.
public struct ActionGroup: Identifiable, Equatable, Sendable {
    public let feature: FeatureID
    public let name: String
    public let actions: [ActionID]
    public var id: FeatureID { feature }
}

@MainActor
enum ActionCatalog {
    /// The actions on the `.shortcut` surface, by feature. Shortcuts' own Mac commands come last, as "Mac".
    static func groups(_ registry: ActionRegistry, own: FeatureID, info: (FeatureID) -> FeatureInfo?) -> [ActionGroup] {
        var byOwner: [FeatureID: [Action]] = [:]
        for action in registry.actions(on: .shortcut) {
            guard let owner = registry.owner(of: action.id) else { continue }
            byOwner[owner, default: []].append(action)
        }
        let order = FeatureGroup.allCases
        let features = byOwner.keys.filter { $0 != own }.sorted { left, right in
            let a = info(left), b = info(right)
            let ga = a.flatMap { order.firstIndex(of: $0.group) } ?? order.count
            let gb = b.flatMap { order.firstIndex(of: $0.group) } ?? order.count
            if ga != gb { return ga < gb }
            let na = a?.name ?? BindingResolver.readable(left), nb = b?.name ?? BindingResolver.readable(right)
            return na.localizedStandardCompare(nb) == .orderedAscending
        }
        var groups = features.map { feature in
            ActionGroup(feature: feature, name: info(feature)?.name ?? BindingResolver.readable(feature),
                        actions: (byOwner[feature] ?? []).sorted {
                            $0.title.localizedStandardCompare($1.title) == .orderedAscending
                        }.map(\.id))
        }
        if let mine = byOwner[own], !mine.isEmpty {
            groups.append(ActionGroup(feature: own, name: "Mac", actions: mine.map(\.id)))
        }
        return groups
    }
}
