public import Foundation

/// What a model is used for. Each use has its own model choice in the Models page.
public enum ModelUse: String, Codable, Sendable, CaseIterable {
    case writing, explain, dictation

    public var title: String {
        switch self {
        case .writing: "Writing"
        case .explain: "Explain"
        case .dictation: "Dictation"
        }
    }
}

/// A language model Frog can run: Apple's on-device model, a model of a connected provider, or a downloaded MLX
/// model that runs in the FrogInference service.
public enum LanguageModelRef: Codable, Hashable, Sendable {
    /// Apple Foundation Models, on device. No download, no key.
    case system
    /// A model of a provider in Models → Providers, by the provider's id and the model's id at that provider.
    case provider(id: UUID, model: String)
    /// A downloaded model from the local catalog, by its catalog id.
    case local(id: String)
}

/// A speech-to-text model: Apple's SpeechAnalyzer, a downloaded Parakeet model in FrogInference, or a provider's
/// transcription model.
public enum SpeechModelRef: Codable, Hashable, Sendable {
    /// Apple SpeechAnalyzer, in process. Its language assets are installed by macOS.
    case system
    /// A downloaded speech model from the local catalog, by its catalog id.
    case local(id: String)
    /// A transcription model of a provider (OpenAI, Gemini or an OpenAI-compatible endpoint).
    case provider(id: UUID, model: String)
}

/// One message of a conversation with a model. The instructions travel separately.
public struct ChatMessage: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public var role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }

    public static func user(_ text: String) -> ChatMessage { ChatMessage(role: .user, text: text) }
    public static func assistant(_ text: String) -> ChatMessage { ChatMessage(role: .assistant, text: text) }
}

/// What a streamed answer reports while it is generated.
public enum LanguageModelEvent: Equatable, Sendable {
    /// A local model is loading first; the name to show ("Loading Qwen3.5 2B…").
    case loading(String)
    /// The model is reasoning. Its text is never shown.
    case thinking
    /// Visible text, in order. Append the pieces.
    case text(String)
    /// The model stopped at its token limit; the text so far is all there is.
    case truncated
}

/// A failure the person can act on, worded for them. Provider and library messages never pass through unfiltered:
/// they can echo the request or an API key.
public struct IntelligenceError: LocalizedError, Equatable, Sendable {
    public let message: String
    /// Sending the same request again can succeed (a network drop, a busy service, a rate limit).
    public let isTransient: Bool

    public init(_ message: String, transient: Bool = false) {
        self.message = message
        isTransient = transient
    }

    public var errorDescription: String? { message }
}

/// Whether a model can run now, and if not, why, in a sentence for the Models page or a feature's panel.
public enum ModelAvailability: Equatable, Sendable {
    case available
    /// Usable, but it must load or download a little first (a speech language asset, a local model).
    case needsPreparation(String)
    case unavailable(String)

    public var isUsable: Bool {
        if case .unavailable = self { return false }
        return true
    }

    public var reason: String? {
        switch self {
        case .available: nil
        case .needsPreparation(let reason), .unavailable(let reason): reason
        }
    }
}

/// Options for one generation. Defaults suit rewriting and short answers.
public struct GenerationOptions: Codable, Equatable, Sendable {
    /// The most tokens the model may write, thinking included.
    public var maxTokens: Int
    /// 0…1. Writing uses a low temperature, answers a little more.
    public var temperature: Double

    public init(maxTokens: Int = 4_096, temperature: Double = 0.2) {
        self.maxTokens = maxTokens
        self.temperature = temperature
    }

    public static let writing = GenerationOptions(maxTokens: 4_096, temperature: 0.1)
    public static let answer = GenerationOptions(maxTokens: 4_096, temperature: 0.3)
}
