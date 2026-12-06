public import Foundation

/// The services Frog talks to over HTTP. Keys live in the Keychain, never in settings.
public enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI, anthropic, gemini, openRouter, ollama, lmStudio, compatible

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        case .openRouter: "OpenRouter"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .compatible: "OpenAI-compatible"
        }
    }

    /// One line in the list of services to add.
    public var pitch: String {
        switch self {
        case .openAI: "GPT models and speech-to-text"
        case .anthropic: "Claude models"
        case .gemini: "Gemini models and speech-to-text"
        case .openRouter: "Hundreds of models with one key"
        case .ollama: "Models served by Ollama on this Mac"
        case .lmStudio: "Models served by LM Studio on this Mac"
        case .compatible: "Any server with the OpenAI API"
        }
    }

    public var symbol: String {
        switch self {
        case .openAI: "sparkle"
        case .anthropic: "asterisk"
        case .gemini: "diamond"
        case .openRouter: "arrow.triangle.branch"
        case .ollama, .lmStudio: "desktopcomputer"
        case .compatible: "server.rack"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .openAI, .compatible: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .ollama: "http://localhost:11434"
        case .lmStudio: "http://localhost:1234/v1"
        }
    }

    /// Runs on this Mac: no key needed, HTTP allowed, models discovered from the server.
    public var isLocalServer: Bool { self == .ollama || self == .lmStudio }
    /// Must use HTTPS and needs a key.
    public var isCloud: Bool { [.openAI, .anthropic, .gemini, .openRouter].contains(self) }
    public var requiresKey: Bool { isCloud }
    /// Speaks the OpenAI chat completions API.
    public var isOpenAIStyle: Bool { [.openAI, .openRouter, .lmStudio, .compatible].contains(self) }
    public var supportsTranscription: Bool { [.openAI, .gemini, .compatible].contains(self) }
    /// Lists its models over HTTP, so the editor can offer "Find models".
    public var discoversModels: Bool { [.ollama, .lmStudio, .openRouter, .compatible].contains(self) }

    /// Text models checked against the providers' catalogs on 2026-09-22.
    public var suggestedModels: [ProviderModel] {
        switch self {
        case .openAI: [.init(id: "gpt-6-luna", name: "GPT-6 Luna"), .init(id: "gpt-6-sol", name: "GPT-6 Sol"),
                       .init(id: "gpt-6-astra", name: "GPT-6 Astra"),
                       .init(id: "gpt-4o-transcribe", name: "GPT-4o Transcribe", category: .speech),
                       .init(id: "whisper-1", name: "Whisper", category: .speech)]
        case .anthropic: [.init(id: "claude-sonnet-5", name: "Claude Sonnet 5"),
                          .init(id: "claude-haiku-4-5-20251001", name: "Claude Haiku 4.5"),
                          .init(id: "claude-opus-5-5", name: "Claude Opus 5.5"),
                          .init(id: "claude-fable-5-1", name: "Claude Fable 5.1")]
        case .gemini: [.init(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash"),
                       .init(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite"),
                       .init(id: "gemini-3.1-pro-preview", name: "Gemini 3.1 Pro (preview)")]
        case .openRouter: [.init(id: "anthropic/claude-sonnet-5", name: "Claude Sonnet 5"),
                           .init(id: "openai/gpt-6-luna", name: "GPT-6 Luna"),
                           .init(id: "google/gemini-3.8-flash", name: "Gemini 3.8 Flash")]
        case .ollama: [.init(id: "llama3.2", name: "Llama 3.2")]
        case .lmStudio, .compatible: []
        }
    }

    public var setupURL: URL {
        switch self {
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        case .gemini: URL(string: "https://aistudio.google.com/apikey")!
        case .openRouter: URL(string: "https://openrouter.ai/settings/keys")!
        case .ollama: URL(string: "https://ollama.com/download")!
        case .lmStudio: URL(string: "https://lmstudio.ai/docs/developer/core/server")!
        case .compatible: URL(string: "https://platform.openai.com/docs/api-reference")!
        }
    }

    /// How long a request may stay silent. A non-streaming answer is silent until it is complete, so it covers the
    /// whole generation and, on a server that loads models on demand, the load before it.
    var timeout: TimeInterval {
        switch self {
        case .ollama, .lmStudio, .compatible, .anthropic: 600
        default: 300
        }
    }
}

public struct ProviderModel: Codable, Identifiable, Hashable, Sendable {
    public enum Category: String, Codable, Sendable { case text, speech }
    public var id: String
    public var name: String
    public var category: Category

    public init(id: String, name: String? = nil, category: Category = .text) {
        self.id = id
        self.name = name ?? id
        self.category = category
    }

    private enum CodingKeys: String, CodingKey { case id, name, category }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? id
        category = (try? values.decodeIfPresent(Category.self, forKey: .category)) ?? .text
    }
}

/// A connected provider. Its key is in the Keychain under `id`.
public struct ProviderConfiguration: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: ProviderKind
    public var endpoint: String
    public var models: [ProviderModel]

    public init(id: UUID = UUID(), kind: ProviderKind, name: String? = nil, endpoint: String? = nil, models: [ProviderModel]? = nil) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.title
        self.endpoint = endpoint ?? kind.defaultEndpoint
        self.models = models ?? kind.suggestedModels
    }

    public var textModels: [ProviderModel] { models.filter { $0.category == .text } }
    /// Gemini transcribes with its text models, so they all count as speech models too.
    public var speechModels: [ProviderModel] {
        guard kind.supportsTranscription else { return [] }
        return kind == .gemini ? textModels : models.filter { $0.category == .speech }
    }

    public func modelName(_ id: String) -> String { models.first { $0.id == id }?.name ?? id }

    private enum CodingKeys: String, CodingKey { case id, name, kind, endpoint, models }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        kind = try values.decode(ProviderKind.self, forKey: .kind)
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? kind.title
        endpoint = (try? values.decodeIfPresent(String.self, forKey: .endpoint)) ?? kind.defaultEndpoint
        models = (try? values.decodeIfPresent([ProviderModel].self, forKey: .models)) ?? kind.suggestedModels
    }
}
