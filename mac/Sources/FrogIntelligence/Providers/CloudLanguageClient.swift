import Foundation

/// Answers from providers over HTTP: one request per answer, streamed or whole.
struct CloudLanguageClient: Sendable {
    let transport: any HTTPTransport

    func complete(_ prompt: String, instructions: String, model: String, provider: ProviderConfiguration,
                  apiKey: String?, options: GenerationOptions) async throws -> String {
        try Task.checkCancellation()
        let request = try ProviderRequest.make(messages: [.user(prompt)], instructions: instructions, model: model,
                                               provider: provider, apiKey: apiKey, stream: false,
                                               maxTokens: max(options.maxTokens, 16_000))
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            throw Transport.error(error, what: provider.name)
        }
        try Task.checkCancellation()
        guard (200...299).contains(response.statusCode) else { throw ProviderRequest.statusError(response.statusCode) }
        return try ProviderRequest.decode(data, kind: provider.kind)
    }

    func stream(_ messages: [ChatMessage], instructions: String, model: String, provider: ProviderConfiguration,
                apiKey: String?, options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await streamAnswer(messages, instructions: instructions, model: model, provider: provider,
                                           apiKey: apiKey, options: options) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamAnswer(_ messages: [ChatMessage], instructions: String, model: String, provider: ProviderConfiguration,
                              apiKey: String?, options: GenerationOptions,
                              yield: (LanguageModelEvent) -> Void) async throws {
        try Task.checkCancellation()
        let request = try ProviderRequest.make(messages: messages, instructions: instructions, model: model, provider: provider,
                                               apiKey: apiKey, stream: true, maxTokens: options.maxTokens)
        let response: HTTPURLResponse
        let lines: AsyncThrowingStream<String, any Error>
        do {
            (response, lines) = try await transport.lines(for: request)
        } catch {
            throw Transport.error(error, what: provider.name)
        }
        try Task.checkCancellation()
        guard (200...299).contains(response.statusCode) else { throw ProviderRequest.statusError(response.statusCode) }
        let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        var decoder = StreamDecoder(kind: provider.kind)
        do {
            if type.contains("text/event-stream") || type.contains("application/x-ndjson") {
                for try await line in lines {
                    for event in try decoder.feed(line: line) { yield(event) }
                    if decoder.isFinished { break }
                }
            } else {
                // A compatible server that ignores "stream" answers in one piece, or sends events without the type.
                var body: [String] = []
                var size = 0
                for try await line in lines {
                    size += line.utf8.count + 1
                    guard size <= StreamDecoder.textLimit else { throw IntelligenceError("The answer was too long.") }
                    body.append(line)
                }
                try Task.checkCancellation()
                if body.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?.hasPrefix("data:") == true {
                    for line in body { for event in try decoder.feed(line: line) { yield(event) } }
                } else {
                    let data = Data(body.joined(separator: "\n").utf8)
                    let text = try Self.wholeAnswer(data, kind: provider.kind)
                    for event in text { yield(event) }
                    return
                }
            }
        } catch let error as IntelligenceError {
            throw error
        } catch {
            throw Transport.error(error, what: provider.name)
        }
        try Task.checkCancellation()
        for event in try decoder.finish() { yield(event) }
    }

    /// A whole answer read as stream events: its text, and `.truncated` when it was cut off (kept for answers).
    static func wholeAnswer(_ data: Data, kind: ProviderKind) throws -> [LanguageModelEvent] {
        let (text, truncated) = try ProviderRequest.decodeAnswer(data, kind: kind)
        return truncated ? [.text(text), .truncated] : [.text(text)]
    }

    /// The models a server offers (Ollama, LM Studio, OpenRouter, compatible servers). Sends no text.
    func models(provider: ProviderConfiguration, apiKey: String?) async throws -> [ProviderModel] {
        let request = try ProviderRequest.models(provider: provider, apiKey: apiKey)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            if provider.kind.isLocalServer, !(Transport.error(error) is CancellationError) {
                throw IntelligenceError("Could not reach \(provider.kind.title). Start it, turn on its server, and check the endpoint.")
            }
            throw Transport.error(error, what: provider.name)
        }
        try Task.checkCancellation()
        guard (200...299).contains(response.statusCode) else { throw ProviderRequest.statusError(response.statusCode) }
        return try ProviderRequest.decodeModels(data, kind: provider.kind)
    }

    /// Checks a provider's endpoint, key and first text model with a short request, or, for a provider with only speech
    /// models, by listing its models. Returns a sentence for the editor.
    func test(provider: ProviderConfiguration, apiKey: String?) async throws -> String {
        if let model = provider.textModels.first {
            _ = try await complete("Reply with OK.", instructions: "Reply briefly to the user.", model: model.id,
                                   provider: provider, apiKey: apiKey, options: GenerationOptions(maxTokens: 64, temperature: 0))
            return "Connected using \(model.name)."
        }
        _ = try await models(provider: provider, apiKey: apiKey)
        return "Connected. Transcription is checked when you record."
    }
}
