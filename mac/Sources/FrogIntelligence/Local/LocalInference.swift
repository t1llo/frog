import Foundation
import FrogCore
import Synchronization

/// Splits a model's raw text into visible text and reasoning: a `<think>…</think>` block becomes `.thinking`. A tag split
/// across pieces is held back until it is complete.
struct ThinkFilter {
    private var inside = false
    private var pending = ""
    private(set) var sawText = false

    mutating func feed(_ piece: String) -> [LanguageModelEvent] {
        pending += piece
        var events: [LanguageModelEvent] = []
        while !pending.isEmpty {
            if inside {
                guard let end = pending.range(of: "</think>") else {
                    if events.last != .thinking { events.append(.thinking) }
                    pending = String(pending.suffix(7))
                    return events
                }
                pending = String(pending[end.upperBound...])
                inside = false
                if !sawText { pending = String(pending.drop(while: \.isWhitespace)) }
                continue
            }
            if let start = pending.range(of: "<think>") {
                let before = String(pending[..<start.lowerBound])
                if let event = text(before) { events.append(event) }
                pending = String(pending[start.upperBound...])
                inside = true
                events.append(.thinking)
                continue
            }
            let hold = StreamDecoder.partialTagSuffix(pending, tag: "<think>")
            let ready = String(pending.dropLast(hold))
            pending = String(pending.suffix(hold))
            if let event = text(ready) { events.append(event) }
            return events
        }
        return events
    }

    mutating func finish() -> [LanguageModelEvent] {
        defer { pending = "" }
        guard !inside, let event = text(pending) else { return [] }
        return [event]
    }

    private mutating func text(_ value: String) -> LanguageModelEvent? {
        guard !value.isEmpty else { return nil }
        // Leading blank lines before the first words are dropped (they follow a reasoning block).
        let value = sawText ? value : String(value.drop(while: \.isNewline))
        guard !value.isEmpty else { return nil }
        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sawText = true }
        return .text(value)
    }
}

/// Runs downloaded models in FrogInference: builds their specs from the model folder, streams answers and
/// transcribes, and keeps models loaded for the unload delay.
final class LocalInference: Sendable {
    let client: InferenceClient
    let folder: ModelFolder
    let residency: ResidencyScheduler
    private let log = Log(category: "local-models")

    init(client: InferenceClient, folder: ModelFolder, residency: ResidencyScheduler) {
        self.client = client
        self.folder = folder
        self.residency = residency
    }

    func spec(_ id: String) throws -> ModelSpec {
        guard let model = LocalModel.find(id) else { throw IntelligenceError("The local model \(id) is no longer offered. Choose another model in Models.") }
        guard folder.isInstalled(id) else { throw IntelligenceError("Download \(model.name) in Models first.") }
        return Self.spec(model, folder: folder)
    }

    static func spec(_ model: LocalModel, folder: ModelFolder) -> ModelSpec {
        ModelSpec(id: model.id, name: model.name, kind: model.kind == .language ? .language : .speech,
                  runtime: model.runtime == .mlx ? .mlx : .parakeet, path: folder.directory(model.id).path, variant: model.variant)
    }

    /// An answer as it is generated. Unloading waits while it runs; the delay starts when it ends.
    func stream(_ messages: [ChatMessage], instructions: String, modelID: String,
                options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let spec = try spec(modelID)
                    try await residency.holding(.language) {
                        try await self.run(spec, messages: messages, instructions: instructions, options: options, into: continuation)
                    }
                    continuation.finish()
                } catch let error as InferenceError {
                    continuation.finish(throwing: error.userFacing)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ spec: ModelSpec, messages: [ChatMessage], instructions: String, options: GenerationOptions,
                     into continuation: AsyncThrowingStream<LanguageModelEvent, any Error>.Continuation) async throws {
        var filter = ThinkFilter()
        var announced = false
        let generation = GenerationRequest(messages: messages, instructions: instructions, options: options)
        for try await pieces in client.generate(generation, model: spec) {
            if pieces.loading, !announced {
                announced = true
                continuation.yield(.loading(spec.name))
            }
            if pieces.thinking { continuation.yield(.thinking) }
            for text in pieces.texts { for event in filter.feed(text) { continuation.yield(event) } }
            switch pieces.end {
            case nil: continue
            case .stop, .length:
                for event in filter.finish() { continuation.yield(event) }
                guard filter.sawText || pieces.end == .length else {
                    throw IntelligenceError("The local model returned no text. Try again or choose another model.")
                }
                if pieces.end == .length { continuation.yield(.truncated) }
            case .cancelled:
                throw CancellationError()
            case .failed:
                throw IntelligenceError(pieces.error ?? "The local model could not answer.")
            }
        }
    }

    /// Loads a model ahead of use; failures are left to the request that needs it.
    func prewarm(_ id: String) {
        guard let spec = try? spec(id) else { return }
        Task {
            do {
                _ = try await residency.holding(spec.kind) { try await self.client.load(spec) }
            } catch {
                log.info("Prewarming \(id) failed: \(error)")
            }
        }
    }

    func transcribe(_ samples: [Float], language: String?, modelID: String) async throws -> String {
        let spec = try spec(modelID)
        do {
            return try await residency.holding(.speech) {
                try await self.client.transcribe(samples, language: language, model: spec)
            }
        } catch let error as InferenceError {
            throw error.userFacing
        }
    }

    func unload(_ kinds: [ModelSpec.Kind]? = nil) async {
        do { try await client.unload(kinds) } catch { log.info("Unloading failed: \(error)") }
    }
}
