import FrogAccessibility
import FrogApps
import FrogCore
import FrogInput
import FrogPasteboard
import FrogStorage
import FrogWindows

/// The composition root: every long-lived object of the app, built once at launch.
/// Services are registered here under their protocols; tests build an environment with fakes instead.
@MainActor
final class AppEnvironment {
    let services: Services
    let actions: ActionRegistry
    let settings: SettingsStore
    let features: FeatureHost

    init(persistence: any SettingsPersistence = FileSettingsPersistence.standard(),
         catalog: [any Feature.Type] = FeatureCatalog.all,
         registerServices: @MainActor (Services, SettingsStore) -> Void = AppEnvironment.registerLiveServices) {
        services = Services()
        actions = ActionRegistry()
        settings = SettingsStore(persistence: persistence)
        registerServices(services, settings)
        features = FeatureHost(catalog: catalog, services: services, actions: actions, settings: settings)
    }

    /// The real services, registered under their protocols. Each step of the rebuild adds its services here.
    /// Building them is cheap: none starts background work (event tap, pasteboard timer, window observers) until a
    /// feature asks for it, so launch and idle stay at their budgets.
    static func registerLiveServices(_ services: Services, settings: SettingsStore) {
        services.register((any InputService).self, LiveInputService())
        services.register((any PasteboardService).self, LivePasteboardService())
        let accessibility = LiveAccessibilityService()
        services.register((any AccessibilityService).self, accessibility)
        services.register((any WindowService).self, LiveWindowService(accessibility: accessibility))
        services.register((any AppsService).self, LiveAppsService())
        services.register(StorageProvider.self, StorageProvider())
        // Each of these lives in LiveServices/, one file per service area, so parallel work never edits this file.
        registerWindows(services)
        registerSelection(services)
        registerCapture(services)
        registerPower(services)
        registerSensors(services)
        registerIntelligence(services, settings: settings)
    }
}
