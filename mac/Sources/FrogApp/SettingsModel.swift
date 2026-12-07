import FrogCore
import FrogIntelligence
import FrogKit
import Observation

/// A page of the settings window.
enum SettingsRoute: Hashable {
    case general
    case appearance
    case models
    case feature(FeatureID)
}

/// What the settings window shows: which page is open, what the sidebar's search narrows to, and the features with
/// their on/off state. Reads the feature host and settings store, which are observable, so a switch flipped anywhere
/// (the window, the menu bar) shows everywhere.
@MainActor
@Observable
final class SettingsModel {
    var route: SettingsRoute = .general
    var query = ""
    private(set) var backStack: [SettingsRoute] = []
    private(set) var forwardStack: [SettingsRoute] = []
    @ObservationIgnored let host: FeatureHost
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let modelManager: ModelManager?
    @ObservationIgnored private let log = Log(category: "settings-window")
    @ObservationIgnored private var toggleTasks: [FeatureID: Task<Void, Never>] = [:]
    @ObservationIgnored private var toggleGenerations: [FeatureID: UInt64] = [:]

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// Moves to `next`, recording the current page on the back stack and clearing forward history.
    func navigate(to next: SettingsRoute) {
        guard next != route else { return }
        backStack.append(route)
        forwardStack.removeAll()
        route = next
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(route)
        route = previous
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(route)
        route = next
    }

    init(host: FeatureHost, settings: SettingsStore, modelManager: ModelManager? = nil) {
        self.host = host
        self.settings = settings
        self.modelManager = modelManager
    }

    /// Every feature in the build, in catalog order.
    var features: [FeatureInfo] { host.catalog.map { $0.info } }

    func info(_ id: FeatureID) -> FeatureInfo? { host.info(id) }

    /// The features in sidebar order, grouped, narrowed to the search. Empty groups are left out.
    func groups(matching query: String) -> [(group: FeatureGroup, features: [FeatureInfo])] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return FeatureGroup.allCases.compactMap { group in
            let features = features.filter { $0.group == group && Self.matches($0, query) }
            return features.isEmpty ? nil : (group, features)
        }
    }

    static func matches(_ info: FeatureInfo, _ query: String) -> Bool {
        query.isEmpty || info.name.localizedCaseInsensitiveContains(query) || info.summary.localizedCaseInsensitiveContains(query)
            || info.group.title.localizedCaseInsensitiveContains(query)
    }

    static func matches(_ title: String, _ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || title.localizedCaseInsensitiveContains(query)
    }

    func isEnabled(_ id: FeatureID) -> Bool { host.isEnabled(id) }

    func isRunning(_ id: FeatureID) -> Bool { host.running[id] != nil }

    /// Switches a feature on or off: saved at once, started or stopped right after.
    func setEnabled(_ on: Bool, _ id: FeatureID) {
        settings.setEnabled(on, for: id)
        let previous = toggleTasks[id]
        let generation = (toggleGenerations[id] ?? 0) &+ 1
        toggleGenerations[id] = generation
        let host = self.host
        toggleTasks[id] = Task { [weak self] in
            await previous?.value
            if let self, self.toggleGenerations[id] != generation { return }
            await host.setEnabled(on, id)
            if let self, self.toggleGenerations[id] == generation {
                self.toggleTasks[id] = nil
            }
        }
    }

    var enabledCount: Int { features.filter { isEnabled($0.id) }.count }

    /// The page's title in the toolbar.
    func title(_ route: SettingsRoute) -> String {
        switch route {
        case .general: "General"
        case .appearance: "Appearance"
        case .models: "Models"
        case .feature(let id): info(id)?.name ?? id.rawValue
        }
    }

    /// The page's one-line subtitle in the toolbar.
    func subtitle(_ route: SettingsRoute) -> String? {
        switch route {
        case .general: "Frog and its features"
        case .appearance: "Theme, colours and glass"
        case .models: "Which models Frog uses, on this Mac and in the cloud"
        case .feature(let id): info(id)?.summary
        }
    }

    /// Opens the first page the search finds, as Return in the search field does.
    func openFirstMatch() {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        if Self.matches("General", query) { navigate(to: .general) }
        else if Self.matches("Appearance", query) { navigate(to: .appearance) }
        else if Self.matches("Models", query) { navigate(to: .models) }
        else if let first = groups(matching: query).first?.features.first { navigate(to: .feature(first.id)) }
        else { return }
        self.query = ""
    }
}

/// Each feature's colour, as the old Frog drew it. `FeatureInfo` has no tint yet, so the app keeps them here.
enum FeatureTints {
    static func tint(for id: FeatureID) -> FrogTint {
        switch id.rawValue {
        case "writing": .green
        case "explain": .teal
        case "dictation": .red
        case "command-bar": .indigo
        case "shortcuts": .blue
        case "clipboard": .orange
        case "window-switcher": .indigo
        case "windows": .purple
        case "system-monitor": .teal
        case "llm-usage": .pink
        case "stay-awake": .orange
        case "hidden-bar": .blue
        case "screenshots": .teal
        case "app-cleaner": .red
        case "phone": .green
        default: .gray
        }
    }
}
