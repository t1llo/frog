public import Foundation

/// Builds the HTTP request for one answer from a provider, and reads a non-streamed answer. Pure, so every provider's
/// request and response can be checked with recorded fixtures and no network.
public enum ProviderRequest {
    /// Instructions and text larger than these are refused before anything is sent.
    static let instructionLimit = 100_000
    static let textLimit = 1_000_000
    static let responseLimit = 8 * 1_024 * 1_024

    public static func make(messages: [ChatMessage], instructions: String, model: String, provider: ProviderConfiguration,
                            apiKey: String?, stream: Bool, maxTokens: Int) throws -> URLRequest {
        guard !messages.isEmpty, messages.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw IntelligenceError("Select or enter some text first.")
        }
        guard messages.reduce(0, { $0 + $1.text.utf8.count }) <= textLimit else {
            throw IntelligenceError("The text is too large. Try a smaller selection.")
        }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count <= 256,
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw IntelligenceError("Choose a valid model for \(provider.name) in Models.")
        }
        guard !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, instructions.utf8.count <= instructionLimit else {
            throw IntelligenceError("Enter instructions of at most 100,000 bytes.")
        }
        let baseURL = try endpoint(provider)
        let key = try key(apiKey, provider: provider)
        let path: String
        let body: [String: Any]
        let conversation: [[String: String]] = messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        let withSystem: [[String: String]] = [["role": "system", "content": instructions]] + conversation
        switch provider.kind {
        case .openAI, .openRouter, .compatible, .lmStudio:
            path = "chat/completions"
            body = ["model": model, "messages": withSystem, "stream": stream]
        case .anthropic:
            path = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix("v1") ? "messages" : "v1/messages"
            // The limit covers the model's thinking as well as the text.
            body = ["model": model, "system": instructions, "messages": conversation, "max_tokens": maxTokens, "stream": stream]
        case .gemini:
            let name = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
            guard !name.isEmpty, name.unicodeScalars.allSatisfy({ geminiNameCharacters.contains($0) }) else {
                throw IntelligenceError("Enter a valid Gemini model name.")
            }
            path = "models/\(name):\(stream ? "streamGenerateContent" : "generateContent")"
            body = ["system_instruction": ["parts": [["text": instructions]]],
                    "contents": messages.map { ["role": $0.role == .assistant ? "model" : "user", "parts": [["text": $0.text]]] }]
        case .ollama:
            path = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix("api") ? "chat" : "api/chat"
            body = ["model": model, "messages": withSystem, "stream": stream]
        }
        var url = baseURL.appendingPathComponent(path)
        if stream, provider.kind == .gemini {
            // Without alt=sse Gemini streams one JSON array instead of server-sent events.
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "alt", value: "sse")]
            guard let streamURL = components?.url else { throw IntelligenceError("Enter a valid Gemini model name.") }
            url = streamURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: provider.kind.timeout)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let accept = !stream ? "application/json" : provider.kind == .ollama ? "application/x-ndjson" : "text/event-stream"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        authorize(&request, key: key, kind: provider.kind)
        if provider.kind == .anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        if provider.kind == .openRouter { request.setValue("Frog", forHTTPHeaderField: "X-Title") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// The request that lists a server's models: Ollama's tags, the OpenAI-style `models`.
    public static func models(provider: ProviderConfiguration, apiKey: String?) throws -> URLRequest {
        let base = try endpoint(provider)
        let path = provider.kind == .ollama
            ? (base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix("api") ? "tags" : "api/tags")
            : "models"
        var request = URLRequest(url: base.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        authorize(&request, key: try key(apiKey, provider: provider), kind: provider.kind)
        return request
    }

    /// Reads a model list. Names are checked: they end up in menus and requests.
    public static func decodeModels(_ data: Data, kind: ProviderKind) throws -> [ProviderModel] {
        guard data.count <= responseLimit,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object[kind == .ollama ? "models" : "data"] as? [[String: Any]] else {
            throw IntelligenceError("The server returned a model list Frog cannot read.")
        }
        var seen = Set<String>()
        return entries.compactMap { entry -> ProviderModel? in
            guard let id = entry[kind == .ollama ? "name" : "id"] as? String, !id.isEmpty, id.utf8.count <= 256,
                  !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  seen.insert(id).inserted else { return nil }
            let name = (entry["name"] as? String).flatMap { $0.isEmpty || $0.utf8.count > 256 ? nil : $0 } ?? id
            return ProviderModel(id: id, name: kind == .ollama ? id : name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        .prefix(500).map { $0 }
    }

    /// Reads the answer of a request that did not stream. Throws when it was cut off at the limit, declined or empty.
    public static func decode(_ data: Data, kind: ProviderKind) throws -> String {
        let (text, truncated) = try decodeAnswer(data, kind: kind)
        guard !truncated else { throw IntelligenceError("The model stopped before completing the text. Try a smaller selection.") }
        return text
    }

    /// The text of a whole answer, and whether the model stopped at its limit.
    static func decodeAnswer(_ data: Data, kind: ProviderKind) throws -> (text: String, truncated: Bool) {
        guard data.count <= responseLimit,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw IntelligenceError("The provider returned an answer Frog cannot read.")
        }
        if let error = object["error"] { throw StreamDecoder.providerError(error) }
        var output: String?
        var truncated = false
        switch kind {
        case .openAI, .openRouter, .compatible, .lmStudio:
            let choice = (object["choices"] as? [[String: Any]])?.first
            output = (choice?["message"] as? [String: Any])?["content"] as? String
            let reason = choice?["finish_reason"] as? String
            truncated = reason == "length"
            if reason == "content_filter" { throw IntelligenceError("The provider declined to return text for this request.") }
        case .anthropic:
            output = (object["content"] as? [[String: Any]])?.filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined()
            truncated = object["stop_reason"] as? String == "max_tokens"
            if object["stop_reason"] as? String == "refusal" { throw IntelligenceError("The provider declined to answer this request.") }
        case .gemini:
            let candidate = (object["candidates"] as? [[String: Any]])?.first
            output = ((candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]])?
                .filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
            let reason = candidate?["finishReason"] as? String
            truncated = reason == "MAX_TOKENS"
            if let reason, !["STOP", "MAX_TOKENS"].contains(reason) {
                throw IntelligenceError("The provider declined to return complete text for this request.")
            }
        case .ollama:
            output = (object["message"] as? [String: Any])?["content"] as? String
            truncated = object["done"] as? Bool == false || object["done_reason"] as? String == "length"
        }
        guard let output = stripReasoning(output ?? ""), !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if truncated { throw IntelligenceError("The model stopped before completing the text. Try a smaller selection.") }
            throw IntelligenceError("The provider returned no text. Check the model and try again.")
        }
        // Intentional indentation and trailing newlines stay for the replacement.
        return (output, truncated)
    }

    /// Drops a `<think>…</think>` block that some models write before the answer. nil when the text is only reasoning.
    static func stripReasoning(_ text: String) -> String? {
        if let end = text.range(of: "</think>") {
            let start = text.range(of: "<think>")
            if start == nil || start!.lowerBound < end.lowerBound {
                return String(text[end.upperBound...]).replacingOccurrences(of: #"^\s*\n"#, with: "", options: .regularExpression)
            }
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<think>") { return nil }
        return text
    }

    /// A sentence for an HTTP status. Provider bodies are not shown: they can echo the request.
    public static func statusError(_ status: Int) -> IntelligenceError {
        switch status {
        case 300...399: IntelligenceError("The provider redirected the request. Update its endpoint to the final address.")
        case 401, 403: IntelligenceError("The provider rejected the API key. Check the key and your access to the model.")
        case 404: IntelligenceError("The provider endpoint or model was not found. Check the endpoint and the model name.")
        case 408, 504: IntelligenceError("The provider request timed out. Try again later.", transient: true)
        case 429: IntelligenceError("The provider's rate limit or quota was reached. Try again later.", transient: true)
        case 500...599: IntelligenceError("The provider is temporarily unavailable (HTTP \(status)). Try again later.", transient: true)
        default: IntelligenceError("The provider rejected the request (HTTP \(status)). Check the model and provider settings.")
        }
    }

    /// The provider's base URL: HTTP(S), a host, no credentials, query or fragment. Cloud providers need HTTPS.
    public static func endpoint(_ provider: ProviderConfiguration) throws -> URL {
        guard let base = URLComponents(string: provider.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = base.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = base.host, !host.isEmpty, base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil, let url = base.url else {
            throw IntelligenceError("Enter an HTTP or HTTPS endpoint without credentials, a query or a fragment.")
        }
        if provider.kind.isCloud, scheme != "https" { throw IntelligenceError("\(provider.kind.title) needs an HTTPS endpoint.") }
        return url
    }

    static func key(_ apiKey: String?, provider: ProviderConfiguration) throws -> String? {
        let key: String?
        if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            key = try Credentials.validated(apiKey)
        } else {
            key = nil
        }
        if provider.kind.requiresKey, key == nil {
            throw IntelligenceError("Add an API key for \(provider.name) in Models.")
        }
        return key
    }

    static func authorize(_ request: inout URLRequest, key: String?, kind: ProviderKind) {
        guard let key else { return }
        switch kind {
        case .anthropic: request.setValue(key, forHTTPHeaderField: "x-api-key")
        case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        default: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    private static let geminiNameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
}
