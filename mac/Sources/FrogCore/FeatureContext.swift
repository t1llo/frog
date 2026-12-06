/// What a feature is handed when it is constructed.
@MainActor
public struct FeatureContext {
    public let id: FeatureID
    public let services: Services
    public let actions: ActionRegistry
    public let settingsStore: SettingsStore

    public init(id: FeatureID, services: Services, actions: ActionRegistry, settingsStore: SettingsStore) {
        self.id = id
        self.services = services
        self.actions = actions
        self.settingsStore = settingsStore
    }

    /// This feature's settings, observable and saved on change.
    public func settings<S: FeatureSettings>(_ type: S.Type = S.self) -> SettingsBox<S> {
        settingsStore.box(for: id, type)
    }

    /// A service the composition root registered. A missing service is a programming error.
    public func service<T>(_ type: T.Type = T.self) -> T {
        services.resolve(type)
    }

    public var log: Log { Log(category: id.rawValue) }
}
