public import FrogCore
import Foundation

/// Builds FrogIntelligence's live objects and registers them. The composition root calls `register` once at launch;
/// it is cheap: nothing connects to FrogInference, reads the Keychain or touches the network until a feature asks.
public enum Intelligence {
    @MainActor
    public static func register(_ services: Services, settings: SettingsStore) {
        let live = make(settings: settings.box(for: ModelsSettings.id, ModelsSettings.self))
        services.register(ModelManager.self, live.manager)
        services.register((any LanguageModelService).self, live.language)
        services.register((any SpeechService).self, live.speech)
    }

    @MainActor
    static func make(settings: SettingsBox<ModelsSettings>)
        -> (manager: ModelManager, language: any LanguageModelService, speech: any SpeechService) {
        let state = IntelligenceState(settings.value)
        let credentials = KeychainCredentialStore()
        let client = InferenceClient.live()
        final class UnloadSink: @unchecked Sendable {
            private let lock = NSLock()
            private weak var local: LocalInference?
            func set(_ local: LocalInference) { lock.withLock { self.local = local } }
            func notify(_ kinds: [ModelSpec.Kind]) { lock.withLock { local }?.didUnload(kinds) }
        }
        let unloadSink = UnloadSink()
        let residency = ResidencyScheduler(languageDelay: settings.value.unloadDelay,
                                           speechDelay: settings.value.effectiveSpeechUnloadDelay) { kinds in
            _ = try? await client.unload(kinds)
            unloadSink.notify(kinds)
        }
        let folder = ModelFolder(root: ModelFolder.standard)
        let local = LocalInference(client: client, folder: folder, residency: residency)
        unloadSink.set(local)
        let http = URLSessionTransport()
        let system = AppleLanguageBackend()
        let manager = ModelManager(settings: settings, state: state, credentials: credentials, folder: folder, local: local,
                                   downloads: HuggingFaceTransport(), http: http, system: system)
        let language = LiveLanguageModelService(state: state, credentials: credentials, transport: http, system: system, local: local)
        let speech = LiveSpeechService(state: state, credentials: credentials, transport: http, local: local)
        return (manager, language, speech)
    }
}
