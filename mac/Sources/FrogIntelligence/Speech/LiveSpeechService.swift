import AVFoundation
import Foundation
import FrogCore
import Speech

/// The microphone and speech-to-text: Apple's SpeechAnalyzer in process, Parakeet in FrogInference, or a provider.
final class LiveSpeechService: SpeechService {
    typealias EngineFactory = @Sendable () -> any AudioCaptureEngine
    typealias MuteFactory = @Sendable () -> any OutputMuting
    typealias AppleTranscriberFactory = @Sendable (String?) -> any StreamingTranscriber

    private let state: IntelligenceState
    private let credentials: any CredentialStore
    private let cloud: CloudSpeechClient
    private let local: LocalInference
    private let engine: EngineFactory
    private let mute: MuteFactory
    private let systemAvailable: @Sendable () -> Bool
    private let systemSpeechAvailability: @Sendable () async -> ModelAvailability
    private let microphoneAccess: @Sendable () async -> Bool
    private let appleTranscriber: AppleTranscriberFactory
    private let log = Log(category: "speech")

    init(state: IntelligenceState, credentials: any CredentialStore, transport: any HTTPTransport, local: LocalInference,
         engine: @escaping EngineFactory = { CaptureMicrophone() }, mute: @escaping MuteFactory = { OutputMute() },
         systemAvailable: @escaping @Sendable () -> Bool = { SpeechTranscriber.isAvailable },
         systemSpeechAvailability: @escaping @Sendable () async -> ModelAvailability = { await AppleSpeech.availability(language: nil) },
         microphoneAccess: @escaping @Sendable () async -> Bool = LiveSpeechService.requestSystemMicrophoneAccess,
         appleTranscriber: @escaping AppleTranscriberFactory = { AppleTranscriber(language: $0) }) {
        self.state = state
        self.credentials = credentials
        cloud = CloudSpeechClient(transport: transport)
        self.local = local
        self.engine = engine
        self.mute = mute
        self.systemAvailable = systemAvailable
        self.systemSpeechAvailability = systemSpeechAvailability
        self.microphoneAccess = microphoneAccess
        self.appleTranscriber = appleTranscriber
    }

    func microphones() -> [Microphone] { CaptureMicrophone.connected() }

    func microphoneChanges() -> AsyncStream<Void> { AudioDeviceChanges.stream() }

    func requestMicrophoneAccess() async -> Bool { await microphoneAccess() }

    private static func requestSystemMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    func resolve(_ model: SpeechModelRef?) -> ResolvedSpeechModel {
        let settings = state.current
        let ref = model ?? settings.dictation ?? defaultModel()
        return Self.describe(ref, settings: settings)
    }

    static func describe(_ ref: SpeechModelRef, settings: ModelsSettings) -> ResolvedSpeechModel {
        switch ref {
        case .system:
            return ResolvedSpeechModel(ref: ref, source: "Apple", name: "Apple speech recognition")
        case .local(let id):
            return ResolvedSpeechModel(ref: ref, source: "On this Mac", name: LocalModel.find(id)?.name ?? id)
        case .provider(let id, let name):
            let provider = settings.provider(id)
            return ResolvedSpeechModel(ref: ref, source: provider?.name ?? "Removed provider", name: provider?.modelName(name) ?? name)
        }
    }

    /// Nothing chosen: Apple's recognition when this Mac has it, else a downloaded Parakeet.
    func defaultModel() -> SpeechModelRef {
        if systemAvailable() { return .system }
        let installed = LocalModel.catalog.filter { $0.kind == .speech && local.folder.isInstalled($0.id) }
        if let model = installed.first(where: \.isRecommended) ?? installed.first { return .local(id: model.id) }
        return .system
    }

    func availability(of model: SpeechModelRef?) async -> ModelAvailability {
        switch resolve(model).ref {
        case .system:
            return await systemSpeechAvailability()
        case .local(let id):
            guard let model = LocalModel.find(id) else { return .unavailable("This speech model is no longer offered. Choose another in Models.") }
            return local.folder.isInstalled(id) ? .available : .unavailable("Download \(model.name) in Models first.")
        case .provider(let id, _):
            guard let provider = state.current.provider(id) else {
                return .unavailable("The provider of this speech model was removed. Choose another in Models.")
            }
            if provider.kind.requiresKey, ((try? credentials.read(id)) ?? nil) == nil {
                return .unavailable("Add an API key for \(provider.name) in Models.")
            }
            return .available
        }
    }

    func prepare(_ model: SpeechModelRef?, language: String?) {
        switch resolve(model).ref {
        case .local(let id):
            local.prewarm(id)
        case .system:
            Task {
                guard let locale = await AppleSpeech.locale(for: language) else { return }
                do { try await AppleSpeech.installAssets(locale) } catch { log.info("Speech assets not installed: \(error)") }
            }
        case .provider:
            break
        }
    }

    func startRecording(_ options: RecordingOptions) async throws -> any RecordingSession {
        let granted = await requestMicrophoneAccess()
        try Task.checkCancellation()
        guard granted else {
            throw IntelligenceError("Frog can't use the microphone. Allow it in System Settings → Privacy & Security → Microphone.")
        }
        let transcriber = try transcriber(for: resolve(options.model).ref, language: options.language)
        do {
            return try await LiveRecordingSession(engine: engine(), muting: options.muteOutput ? mute() : nil,
                                                  transcriber: transcriber, microphoneUID: options.microphoneUID)
        } catch {
            await transcriber.cancel()
            throw error
        }
    }

    func transcriber(for ref: SpeechModelRef, language: String?) throws -> any StreamingTranscriber {
        let language = language.flatMap { $0 == "auto" || $0.isEmpty ? nil : $0 }
        switch ref {
        case .system:
            return appleTranscriber(language)
        case .local(let id):
            guard let model = LocalModel.find(id) else { throw IntelligenceError("This speech model is no longer offered. Choose another in Models.") }
            guard local.folder.isInstalled(id) else { throw IntelligenceError("Download \(model.name) in Models first.") }
            let local = local
            local.prewarm(id)
            let coldLoading = !local.isModelWarm(id)
            let waitForLoad: (@Sendable () async -> Void)? = if coldLoading {
                { await local.waitForPrewarm(id) }
            } else {
                nil
            }
            return WindowedTranscriber(
                isInitiallyLoading: coldLoading,
                waitForLoad: waitForLoad
            ) { samples in
                try await local.transcribe(samples, language: model.englishOnly ? "en" : language, modelID: id)
            }
        case .provider(let id, let name):
            guard let provider = state.current.provider(id) else {
                throw IntelligenceError("The provider of this speech model was removed. Choose another in Models.")
            }
            guard provider.kind.supportsTranscription else {
                throw IntelligenceError("\(provider.name) does not offer speech-to-text.")
            }
            _ = try ProviderRequest.endpoint(provider)
            let key = try ProviderRequest.key(try credentials.read(id), provider: provider)
            let cloud = cloud
            return WholeTranscriber { samples in
                try await cloud.transcribe(samples: samples, provider: provider, model: name, language: language, apiKey: key)
            }
        }
    }
}
