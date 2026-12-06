import FrogCore
import FrogIntelligence

extension AppEnvironment {
    /// Registers FrogIntelligence's live services: `ModelManager` (the Models page and downloads),
    /// `any LanguageModelService` and `any SpeechService`. Nothing starts until a feature asks: FrogInference launches
    /// on the first local model use, the Keychain is read on the first provider request.
    static func registerIntelligence(_ services: Services, settings: SettingsStore) {
        Intelligence.register(services, settings: settings)
    }

    /// Until the composition root passes its settings store, the Models choices live in their own file next to
    /// settings.json, so they never race the main store's writes.
    static func registerIntelligence(_ services: Services) {
        let file = FileSettingsPersistence(url: AppDirectories.support.appendingPathComponent("models-settings.json"))
        registerIntelligence(services, settings: SettingsStore(persistence: file))
    }
}
