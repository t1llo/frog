import Foundation

/// What Writing and Explain use to run a language model. Register under `(any LanguageModelService).self`.
///
/// `model: nil` uses the model chosen for `use` in Models (Apple Intelligence when nothing was chosen and it is
/// available). Every call is cancellable: cancelling the task, or ending the iteration of a stream, stops the request
/// or the generation in FrogInference.
public protocol LanguageModelService: AnyObject, Sendable {
    /// The whole answer, for replacing a selection. Throws when the model stopped at its limit (a cut-off rewrite
    /// would replace text with part of it), drops reasoning (`<think>…</think>`), and refuses an empty answer.
    /// Whitespace at the edges is kept for cloud models, which preserve indentation on purpose.
    func complete(_ prompt: String, instructions: String, model: LanguageModelRef?, use: ModelUse,
                  options: GenerationOptions) async throws -> String

    /// An answer as it is generated, for the Explain panel. `messages` is the conversation so far, ending with the
    /// person's message. Text that reached the limit is kept and followed by `.truncated`.
    func stream(_ messages: [ChatMessage], instructions: String, model: LanguageModelRef?, use: ModelUse,
                options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error>

    /// Whether the model can run, with the reason when it cannot.
    func availability(of model: LanguageModelRef?, use: ModelUse) async -> ModelAvailability

    /// Starts loading a local model (or Apple's) without waiting, for work that is about to need it: a Writing rule
    /// loads its model while it reads the selection.
    func prewarm(_ model: LanguageModelRef?, use: ModelUse)

    /// The model `nil` resolves to for `use` right now, and a name to show and to record in history.
    func resolve(_ model: LanguageModelRef?, use: ModelUse) -> ResolvedModel
}

extension LanguageModelService {
    public func complete(_ prompt: String, instructions: String, model: LanguageModelRef? = nil,
                         use: ModelUse = .writing) async throws -> String {
        try await complete(prompt, instructions: instructions, model: model, use: use, options: .writing)
    }

    public func stream(_ prompt: String, instructions: String, model: LanguageModelRef? = nil,
                       use: ModelUse = .explain) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        stream([.user(prompt)], instructions: instructions, model: model, use: use, options: .answer)
    }

    public func stream(_ messages: [ChatMessage], instructions: String, model: LanguageModelRef? = nil,
                       use: ModelUse = .explain) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        stream(messages, instructions: instructions, model: model, use: use, options: .answer)
    }
}

/// A model reference made concrete: what runs, and how to name it.
public struct ResolvedModel: Equatable, Sendable {
    public var ref: LanguageModelRef
    /// "Apple Intelligence", "Anthropic", "Local".
    public var source: String
    /// "Claude Sonnet 5", "Qwen3.5 2B · 4-bit".
    public var name: String

    public init(ref: LanguageModelRef, source: String, name: String) {
        self.ref = ref
        self.source = source
        self.name = name
    }
}

/// What Dictation uses: the microphone and speech-to-text. Register under `(any SpeechService).self`.
///
/// The microphone stays closed until `startRecording`. A recording streams its audio to the transcriber while it
/// runs (SpeechAnalyzer in process; Parakeet chunks at natural speech pauses or 30-second bounds in FrogInference),
/// so stopping leaves only the last moments to recognise.
public protocol SpeechService: AnyObject, Sendable {
    /// The inputs the person can choose, sorted by name.
    func microphones() -> [Microphone]
    /// Yields when a microphone or headset is connected or removed.
    func microphoneChanges() -> AsyncStream<Void>
    /// Whether Frog may use the microphone; asks the first time.
    func requestMicrophoneAccess() async -> Bool
    /// Whether the model can transcribe now, with the reason when it cannot.
    func availability(of model: SpeechModelRef?) async -> ModelAvailability
    /// Loads the speech model (or installs Apple's language asset) without waiting, so the first words are not late.
    /// Call when the dictation key goes down.
    func prepare(_ model: SpeechModelRef?, language: String?)
    /// Opens the microphone and starts recognising. Throws with a sentence when the microphone or model is not usable.
    func startRecording(_ options: RecordingOptions) async throws -> any RecordingSession
    /// The model `nil` resolves to right now, and a name to show and to record in history.
    func resolve(_ model: SpeechModelRef?) -> ResolvedSpeechModel
}

public struct ResolvedSpeechModel: Equatable, Sendable {
    public var ref: SpeechModelRef
    public var source: String
    public var name: String

    public init(ref: SpeechModelRef, source: String, name: String) {
        self.ref = ref
        self.source = source
        self.name = name
    }
}

/// A microphone. `uid` is the device's persistent Core Audio UID: it names the same device after a reconnection or a
/// restart, unlike the numeric device id.
public struct Microphone: Identifiable, Hashable, Sendable, Codable {
    public let uid: String
    public let name: String
    public var id: String { uid }

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

public struct RecordingOptions: Sendable, Equatable {
    /// A `Microphone.uid`; nil records from the macOS default input.
    public var microphoneUID: String?
    /// Mutes the Mac's sound output while recording, and restores only what this recording muted.
    public var muteOutput: Bool
    /// A language code such as "en" or "de"; nil or "auto" lets the model detect it (or uses the system language for
    /// Apple's model, which needs one).
    public var language: String?
    /// nil uses the dictation model chosen in Models.
    public var model: SpeechModelRef?

    public init(microphoneUID: String? = nil, muteOutput: Bool = false, language: String? = nil, model: SpeechModelRef? = nil) {
        self.microphoneUID = microphoneUID
        self.muteOutput = muteOutput
        self.language = language
        self.model = model
    }
}

/// What a recording reports while it runs.
public enum RecordingUpdate: Equatable, Sendable {
    /// The input level, 0…1, about twenty times a second, for a meter.
    case level(Float)
    /// The text recognised so far. It may still change.
    case partial(String)
    /// Whether transcription is waiting on a cold speech model load.
    case modelLoading(Bool)
}

/// One recording, from the microphone opening to its transcript.
public protocol RecordingSession: AnyObject, Sendable {
    /// Levels and partial text until the recording stops. Ends after `stop()` or `cancel()`.
    var updates: AsyncStream<RecordingUpdate> { get }
    /// Whether transcription is currently waiting on a cold speech model load.
    var isModelLoading: Bool { get }
    /// Reports cold model-loading transitions across recording and transcription until finished or cancelled.
    var modelLoadingUpdates: AsyncStream<Bool> { get }
    /// Closes the microphone and keeps the audio. Safe to call twice. Returns the seconds recorded.
    @discardableResult func stop() async -> Double
    /// The transcript. Stops first when still recording. After a failure that can pass (a network drop, a busy
    /// service, a crashed FrogInference) the audio is kept and calling it again tries again.
    func transcribe() async throws -> String
    /// Closes the microphone and drops the audio. Nothing is transcribed.
    func cancel() async
}

extension RecordingSession {
    public var isModelLoading: Bool { false }

    public var modelLoadingUpdates: AsyncStream<Bool> {
        AsyncStream { $0.finish() }
    }

    /// Stops and transcribes: the dictation key's release.
    public func finish() async throws -> String {
        await stop()
        return try await transcribe()
    }
}
