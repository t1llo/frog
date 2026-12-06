import Foundation

/// Turns the lines of one streamed response into answer events: server-sent events for the cloud and OpenAI-style
/// servers, newline-delimited JSON for Ollama. Pure, so every provider's format is checked without a network. One
/// instance per response.
public struct StreamDecoder: Sendable {
    /// More streamed text than this ends the answer with an error.
    public static let textLimit = 8 * 1_024 * 1_024

    private let kind: ProviderKind
    private var event: String?
    private var textBytes = 0
    private var sawText = false
    private var truncated = false
    /// Inside a `<think>` block that a model writes into its visible text.
    private var inThinkTag = false
    private var pending = ""
    /// The response said it is complete; later lines are ignored.
    public private(set) var isFinished = false

    public init(kind: ProviderKind) { self.kind = kind }

    public mutating func feed(line: String) throws -> [LanguageModelEvent] {
        guard !isFinished else { return [] }
        let line = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if kind == .ollama {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
            return try ollama(Self.object(line))
        }
        if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix(":") { return [] }
        if line.hasPrefix("event:") {
            event = Self.value(line.dropFirst(6))
            return []
        }
        let payload: String
        if line.hasPrefix("data:") {
            payload = Self.value(line.dropFirst(5))
        } else if line.hasPrefix("{") {
            // Some compatible servers write a bare JSON error into the stream.
            payload = line
        } else {
            return []
        }
        if payload.trimmingCharacters(in: .whitespaces) == "[DONE]" {
            isFinished = true
            return []
        }
        let object = try Self.object(payload)
        switch kind {
        case .openAI, .openRouter, .compatible, .lmStudio: return try openAI(object)
        case .anthropic: return try anthropic(object)
        case .gemini: return try gemini(object)
        case .ollama: return try ollama(object)
        }
    }

    /// The end of the response. Throws when it brought no text.
    public mutating func finish() throws -> [LanguageModelEvent] {
        var events: [LanguageModelEvent] = []
        if !pending.isEmpty, !inThinkTag {
            events.append(try emit(pending))
            pending = ""
        }
        guard sawText || truncated else { throw IntelligenceError("The provider returned no text. Check the model and try again.") }
        return events
    }

    // MARK: Formats

    private mutating func openAI(_ object: [String: Any]) throws -> [LanguageModelEvent] {
        if let error = object["error"] { throw Self.providerError(error) }
        guard let choice = (object["choices"] as? [[String: Any]])?.first else { return [] }
        var events: [LanguageModelEvent] = []
        let delta = choice["delta"] as? [String: Any] ?? choice["message"] as? [String: Any]
        if let reasoning = delta?["reasoning_content"] as? String ?? delta?["reasoning"] as? String, !reasoning.isEmpty {
            events.append(.thinking)
        }
        if let content = delta?["content"] as? String, !content.isEmpty { events += try text(content) }
        switch choice["finish_reason"] as? String {
        case "length": events.append(markTruncated())
        case "content_filter": throw Self.declined
        default: break
        }
        return events
    }

    private mutating func anthropic(_ object: [String: Any]) throws -> [LanguageModelEvent] {
        switch object["type"] as? String ?? event {
        case "content_block_start":
            let block = object["content_block"] as? [String: Any]
            switch block?["type"] as? String {
            case "thinking", "redacted_thinking": return [.thinking]
            case "text":
                guard let initial = block?["text"] as? String, !initial.isEmpty else { return [] }
                return try text(initial)
            default: return []
            }
        case "content_block_delta":
            let delta = object["delta"] as? [String: Any]
            switch delta?["type"] as? String {
            case "text_delta":
                guard let value = delta?["text"] as? String, !value.isEmpty else { return [] }
                return try text(value)
            case "thinking_delta": return [.thinking]
            default: return []
            }
        case "message_delta":
            switch (object["delta"] as? [String: Any])?["stop_reason"] as? String {
            case "max_tokens": return [markTruncated()]
            case "refusal": throw Self.declined
            default: return []
            }
        case "message_stop":
            isFinished = true
            return []
        case "error":
            throw Self.providerError(object["error"] ?? object)
        default:
            // ping, message_start, content_block_stop
            return []
        }
    }

    private mutating func gemini(_ object: [String: Any]) throws -> [LanguageModelEvent] {
        if let error = object["error"] { throw Self.providerError(error) }
        if (object["promptFeedback"] as? [String: Any])?["blockReason"] != nil { throw Self.declined }
        guard let candidate = (object["candidates"] as? [[String: Any]])?.first else { return [] }
        var events: [LanguageModelEvent] = []
        for part in (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? [] {
            guard let value = part["text"] as? String, !value.isEmpty else { continue }
            if part["thought"] as? Bool == true { events.append(.thinking) } else { events += try text(value) }
        }
        switch candidate["finishReason"] as? String {
        case nil, "STOP", "FINISH_REASON_UNSPECIFIED": break
        case "MAX_TOKENS": events.append(markTruncated())
        case "SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "RECITATION", "SPII", "IMAGE_SAFETY": throw Self.declined
        default: throw Self.stoppedWithError
        }
        return events
    }

    private mutating func ollama(_ object: [String: Any]) throws -> [LanguageModelEvent] {
        if let error = object["error"] { throw Self.providerError(error) }
        var events: [LanguageModelEvent] = []
        let message = object["message"] as? [String: Any]
        if let thinking = message?["thinking"] as? String, !thinking.isEmpty { events.append(.thinking) }
        if let content = message?["content"] as? String, !content.isEmpty { events += try text(content) }
        if object["done"] as? Bool == true {
            isFinished = true
            if object["done_reason"] as? String == "length" { events.append(markTruncated()) }
        }
        return events
    }

    // MARK: Helpers

    /// Visible text, with a `<think>…</think>` block (written inline by some local servers) turned into `.thinking`.
    /// A tag split across chunks is held back until it is complete.
    private mutating func text(_ value: String) throws -> [LanguageModelEvent] {
        pending += value
        var events: [LanguageModelEvent] = []
        while !pending.isEmpty {
            if inThinkTag {
                if let end = pending.range(of: "</think>") {
                    pending = String(pending[end.upperBound...])
                    inThinkTag = false
                    if !sawText { pending = String(pending.drop(while: \.isNewline)) }
                    continue
                }
                if events.last != .thinking { events.append(.thinking) }
                // Keep what might be the start of "</think>".
                pending = String(pending.suffix(7))
                return events
            }
            if let start = pending.range(of: "<think>") {
                let before = String(pending[..<start.lowerBound])
                if !before.isEmpty { events.append(try emit(before)) }
                pending = String(pending[start.upperBound...])
                inThinkTag = true
                events.append(.thinking)
                continue
            }
            // Hold back a tail that could be the start of "<think>".
            let hold = Self.partialTagSuffix(pending, tag: "<think>")
            let ready = String(pending.dropLast(hold))
            pending = String(pending.suffix(hold))
            if !ready.isEmpty { events.append(try emit(ready)) }
            return events
        }
        return events
    }

    private mutating func emit(_ value: String) throws -> LanguageModelEvent {
        textBytes += value.utf8.count
        guard textBytes <= Self.textLimit else { throw IntelligenceError("The answer was too long.") }
        if !sawText, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sawText = true }
        return .text(value)
    }

    /// The length of the longest suffix of `text` that is a proper prefix of `tag`.
    static func partialTagSuffix(_ text: String, tag: String) -> Int {
        let maxLength = min(text.count, tag.count - 1)
        guard maxLength > 0 else { return 0 }
        for length in stride(from: maxLength, through: 1, by: -1) where tag.hasPrefix(text.suffix(length)) {
            return length
        }
        return 0
    }

    private mutating func markTruncated() -> LanguageModelEvent {
        truncated = true
        return .truncated
    }

    private static func value(_ field: Substring) -> String {
        String(field.hasPrefix(" ") ? field.dropFirst() : field)
    }

    private static func object(_ payload: String) throws -> [String: Any] {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else {
            throw IntelligenceError("The provider returned an answer Frog cannot read.")
        }
        return object
    }

    private static var declined: IntelligenceError { IntelligenceError("The provider declined to answer this request.") }
    private static var stoppedWithError: IntelligenceError { IntelligenceError("The provider stopped with an error. Try again.", transient: true) }

    /// Names the kind of failure only: provider messages can echo the request.
    static func providerError(_ error: Any) -> IntelligenceError {
        let fields = error as? [String: Any] ?? [:]
        let names = [fields["type"], fields["status"], fields["code"]].compactMap { $0 as? String }.map { $0.lowercased() }
        let code = fields["code"] as? Int
        if code == 529 || code == 503 || names.contains(where: { $0.contains("overloaded") || $0 == "unavailable" }) {
            return IntelligenceError("The provider is overloaded. Try again shortly.", transient: true)
        }
        if code == 429 || names.contains(where: { $0.contains("rate_limit") || $0 == "resource_exhausted" }) {
            return IntelligenceError("The provider's rate limit was reached. Try again later.", transient: true)
        }
        if code == 401 || code == 403 || names.contains(where: { $0.contains("authentication") || $0.contains("permission") || $0 == "invalid_api_key" }) {
            return IntelligenceError("The provider rejected the API key. Check the key and your access to the model.")
        }
        return stoppedWithError
    }
}
