import Foundation
import FrogCore

/// Runs a language model wherever it lives: Apple's model in the OS, a provider over HTTP, or a downloaded model in
/// FrogInference.
final class LiveLanguageModelService: LanguageModelService {
    private let state: IntelligenceState
    private let credentials: any CredentialStore
    private let cloud: CloudLanguageClient
    private let system: any SystemLanguageBackend
    private let local: LocalInference

    init(state: IntelligenceState, credentials: any CredentialStore, transport: any HTTPTransport,
         system: any SystemLanguageBackend, local: LocalInference) {
        self.state = state
        self.credentials = credentials
        cloud = CloudLanguageClient(transport: transport)
        self.system = system
        self.local = local
    }

    func resolve(_ model: LanguageModelRef?, use: ModelUse) -> ResolvedModel {
        let settings = state.current
        let ref = model ?? settings.choice(for: use) ?? defaultModel(settings)
        return Self.describe(ref, settings: settings)
    }

    static func describe(_ ref: LanguageModelRef, settings: ModelsSettings) -> ResolvedModel {
        switch ref {
        case .system:
            return ResolvedModel(ref: ref, source: "Apple Intelligence", name: "Apple Intelligence")
        case .provider(let id, let model):
            let provider = settings.provider(id)
            return ResolvedModel(ref: ref, source: provider?.name ?? "Removed provider", name: provider?.modelName(model) ?? model)
        case .local(let id):
            return ResolvedModel(ref: ref, source: "On this Mac", name: LocalModel.find(id)?.name ?? id)
        }
    }

    /// Nothing chosen: Apple's model when it can run, else a downloaded model, else a provider's first text model.
    /// Apple's model stays the answer when none of those exist, so the error explains how to turn it on.
    func defaultModel(_ settings: ModelsSettings) -> LanguageModelRef {
        if system.availability().isUsable { return .system }
        let installed = LocalModel.catalog.filter { $0.kind == .language && local.folder.isInstalled($0.id) }
        if let model = installed.first(where: \.isRecommended) ?? installed.first { return .local(id: model.id) }
        if let provider = settings.providers.first(where: { !$0.textModels.isEmpty }), let model = provider.textModels.first {
            return .provider(id: provider.id, model: model.id)
        }
        return .system
    }

    func availability(of model: LanguageModelRef?, use: ModelUse) async -> ModelAvailability {
        let settings = state.current
        switch resolve(model, use: use).ref {
        case .system:
            return system.availability()
        case .provider(let id, _):
            guard let provider = settings.provider(id) else {
                return .unavailable("The provider of this model was removed. Choose another model in Models.")
            }
            if provider.kind.requiresKey, ((try? credentials.read(id)) ?? nil) == nil {
                return .unavailable("Add an API key for \(provider.name) in Models.")
            }
            return .available
        case .local(let id):
            guard let model = LocalModel.find(id) else { return .unavailable("This local model is no longer offered. Choose another in Models.") }
            return local.folder.isInstalled(id) ? .available : .unavailable("Download \(model.name) in Models first.")
        }
    }

    func prewarm(_ model: LanguageModelRef?, use: ModelUse) {
        switch resolve(model, use: use).ref {
        case .system: system.prewarm()
        case .local(let id): local.prewarm(id)
        case .provider: break
        }
    }

    func complete(_ prompt: String, instructions: String, model: LanguageModelRef?, use: ModelUse,
                  options: GenerationOptions) async throws -> String {
        let resolved = resolve(model, use: use)
        if case .provider(let id, let name) = resolved.ref {
            let (provider, key) = try providerAndKey(id)
            return try await cloud.complete(prompt, instructions: instructions, model: name, provider: provider, apiKey: key, options: options)
        }
        var text = ""
        for try await event in stream([.user(prompt)], instructions: instructions, model: resolved.ref, use: use, options: options) {
            switch event {
            case .text(let piece): text += piece
            case .truncated: throw IntelligenceError("The model stopped before completing the text. Try a smaller selection.")
            case .loading, .thinking: break
            }
        }
        try Task.checkCancellation()
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw IntelligenceError("\(resolved.name) returned no text. Try again or choose another model.") }
        return result
    }

    func stream(_ messages: [ChatMessage], instructions: String, model: LanguageModelRef?, use: ModelUse,
                options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        guard !messages.isEmpty, messages.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return AsyncThrowingStream { $0.finish(throwing: IntelligenceError("Select or enter some text first.")) }
        }
        switch resolve(model, use: use).ref {
        case .system:
            return system.stream(messages, instructions: instructions, options: options)
        case .local(let id):
            return local.stream(messages, instructions: instructions, modelID: id, options: options)
        case .provider(let id, let name):
            do {
                let (provider, key) = try providerAndKey(id)
                return cloud.stream(messages, instructions: instructions, model: name, provider: provider, apiKey: key, options: options)
            } catch {
                return AsyncThrowingStream { $0.finish(throwing: error) }
            }
        }
    }

    private func providerAndKey(_ id: UUID) throws -> (ProviderConfiguration, String?) {
        guard let provider = state.current.provider(id) else {
            throw IntelligenceError("The provider of this model was removed. Choose another model in Models.")
        }
        return (provider, try credentials.read(id))
    }
}
