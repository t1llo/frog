import Foundation
import FoundationModels

/// Apple's on-device language model (Foundation Models). The OS hosts it, so nothing loads in Frog or FrogInference.
protocol SystemLanguageBackend: Sendable {
    func availability() -> ModelAvailability
    func stream(_ messages: [ChatMessage], instructions: String, options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error>
    func prewarm()
}

struct AppleLanguageBackend: SystemLanguageBackend {
    func availability() -> ModelAvailability {
        Self.availability(SystemLanguageModel.default.availability)
    }

    static func availability(_ availability: SystemLanguageModel.Availability) -> ModelAvailability {
        switch availability {
        case .available:
            return .available
        case .unavailable(.deviceNotEligible):
            return .unavailable("This Mac cannot run Apple Intelligence. Connect a provider or download a local model.")
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable("Apple Intelligence is turned off. Turn it on in System Settings → Apple Intelligence & Siri, or choose another model.")
        case .unavailable(.modelNotReady):
            return .needsPreparation("Apple Intelligence is still downloading its model. Try again in a few minutes.")
        case .unavailable:
            return .unavailable("Apple Intelligence is not available right now. Choose another model.")
        }
    }

    func prewarm() {
        guard case .available = SystemLanguageModel.default.availability else { return }
        LanguageModelSession(instructions: nil as String?).prewarm()
    }

    func stream(_ messages: [ChatMessage], instructions: String, options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard case .available = availability() else {
                        throw IntelligenceError(availability().reason ?? "Apple Intelligence is not available.")
                    }
                    // Earlier turns go into the instructions as a transcript; the last message is the prompt.
                    var system = instructions
                    let history = messages.dropLast()
                    if !history.isEmpty {
                        system += "\n\nThe conversation so far:\n" + history.map {
                            ($0.role == .user ? "User: " : "Assistant: ") + $0.text
                        }.joined(separator: "\n\n")
                    }
                    let prompt = messages.last?.text ?? ""
                    let session = LanguageModelSession(instructions: system)
                    let generation = FoundationModels.GenerationOptions(temperature: options.temperature,
                                                                        maximumResponseTokens: options.maxTokens)
                    var shown = ""
                    for try await snapshot in session.streamResponse(to: prompt, options: generation) {
                        try Task.checkCancellation()
                        let content = snapshot.content
                        // Snapshots hold the whole answer so far; pass on what is new.
                        if content.hasPrefix(shown) {
                            let delta = String(content.dropFirst(shown.count))
                            if !delta.isEmpty { continuation.yield(.text(delta)) }
                        } else {
                            // The model revised earlier text; it is rare, and the panel shows the full new text.
                            continuation.yield(.text(String(content.dropFirst(min(shown.count, content.count)))))
                        }
                        shown = content
                    }
                    try Task.checkCancellation()
                    guard !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw IntelligenceError("Apple Intelligence returned no text. Try again or choose another model.")
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.error(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Words the framework's errors for the person. Its own descriptions are developer text.
    static func error(_ error: any Error) -> any Error {
        if error is CancellationError || error is IntelligenceError { return error }
        let text = String(describing: error)
        if text.contains("exceededContextWindowSize") || text.contains("contextSizeExceeded") {
            return IntelligenceError("The text is too long for Apple Intelligence. Select less text or choose another model.")
        }
        if text.contains("guardrailViolation") || text.contains("refusal") {
            return IntelligenceError("Apple Intelligence declined this request. Choose another model for it.")
        }
        if text.contains("unsupportedLanguageOrLocale") {
            return IntelligenceError("Apple Intelligence does not support this language yet. Choose another model.")
        }
        if text.contains("rateLimited") || text.contains("concurrentRequests") {
            return IntelligenceError("Apple Intelligence is busy. Try again in a moment.", transient: true)
        }
        if text.contains("assetsUnavailable") {
            return IntelligenceError("Apple Intelligence's model is not ready yet. Try again in a few minutes.", transient: true)
        }
        return IntelligenceError("Apple Intelligence could not answer. Try again or choose another model.", transient: true)
    }
}
