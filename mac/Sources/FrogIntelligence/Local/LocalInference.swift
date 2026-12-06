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
    private struct PrewarmState {
        var prewarming: [String: Task<Void, Never>] = [:]
        var loading: Set<String> = []
        var warm: Set<String> = []
        var warmConnection = 0
    }

    let client: InferenceClient
    let folder: ModelFolder
    let residency: ResidencyScheduler
    private let state = Mutex(PrewarmState())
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
                        await self.markWarm(spec)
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

    /// Whether `id` is currently believed warm in `FrogInference` (loaded and not since unloaded).
    func isModelWarm(_ id: String) -> Bool {
        state.withLock { $0.warm.contains(id) }
    }

    /// Whether a prewarm `.load` request for `id` is currently in flight.
    func hasInFlightLoad(_ id: String) -> Bool {
        state.withLock { $0.loading.contains(id) }
    }

    /// Waits for an in-flight `prewarm(id)` task to finish. Cancelling the caller stops waiting without cancelling the
    /// shared model load so subsequent dictations still benefit from it.
    func waitForPrewarm(_ id: String) async {
        guard let task = state.withLock({ $0.prewarming[id] }) else { return }
        struct WaitState {
            var done = false
            var continuation: CheckedContinuation<Void, Never>?
        }
        let wait = Mutex(WaitState())
        let finish: @Sendable () -> Void = {
            let cont = wait.withLock { s -> CheckedContinuation<Void, Never>? in
                s.done = true
                defer { s.continuation = nil }
                return s.continuation
            }
            cont?.resume()
        }
        let bridge = Task {
            await task.value
            finish()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let immediate = wait.withLock { s -> Bool in
                    if s.done || Task.isCancelled {
                        s.done = true
                        return true
                    }
                    s.continuation = continuation
                    return false
                }
                if immediate { continuation.resume() }
            }
        } onCancel: {
            bridge.cancel()
            finish()
        }
    }

    /// Loads a model ahead of use; coalesced per model ID so rapid callers (`prepare` + `startRecording`) never send
    /// duplicate `.load` XPC requests. Failures are left to the request that needs the model.
    func prewarm(_ id: String) {
        guard let spec = try? spec(id) else { return }
        state.withLock { state in
            guard state.prewarming[id] == nil else { return }
            if !state.warm.contains(id) {
                state.loading.insert(id)
            }
            state.prewarming[id] = Task { [weak self] in
                guard let self else { return }
                await self.runPrewarm(spec)
            }
        }
    }

    private func runPrewarm(_ spec: ModelSpec) async {
        defer {
            state.withLock { state in
                state.prewarming.removeValue(forKey: spec.id)
                state.loading.remove(spec.id)
            }
        }
        let currentConn = await client.connections
        let isResident = await residency.residentKinds.contains(spec.kind)
        let alreadyWarm = state.withLock { state -> Bool in
            if !isResident {
                state.warm = state.warm.filter { Self.kind(of: $0) != spec.kind }
            }
            if state.warmConnection != currentConn {
                state.warm.removeAll()
            }
            if state.warm.contains(spec.id) {
                return true
            }
            state.loading.insert(spec.id)
            return false
        }
        if alreadyWarm { return }

        do {
            let loaded = try await residency.holding(spec.kind) {
                try await self.client.load(spec)
            }
            let connAfter = await client.connections
            state.withLock { state in
                state.warm = Set(loaded)
                state.warmConnection = connAfter
            }
        } catch {
            log.info("Prewarming \(spec.id) failed: \(error)")
        }
    }

    func transcribe(_ samples: [Float], language: String?, modelID: String) async throws -> String {
        let spec = try spec(modelID)
        do {
            return try await residency.holding(.speech) {
                await self.waitForPrewarm(modelID)
                try Task.checkCancellation()
                let text = try await self.client.transcribe(samples, language: language, model: spec)
                await self.markWarm(spec)
                return text
            }
        } catch let error as InferenceError {
            throw error.userFacing
        }
    }

    func unload(_ kinds: [ModelSpec.Kind]? = nil) async {
        do {
            let remaining = try await client.unload(kinds)
            let conn = await client.connections
            state.withLock { state in
                state.warm = Set(remaining)
                state.warmConnection = conn
            }
        } catch {
            didUnload(kinds)
            log.info("Unloading failed: \(error)")
        }
    }

    /// Updates cached warm state when the residency scheduler unloads models directly.
    func didUnload(_ kinds: [ModelSpec.Kind]? = nil) {
        state.withLock { state in
            guard let kinds else {
                state.warm.removeAll()
                return
            }
            let unloadedKinds = Set(kinds)
            state.warm = state.warm.filter { id in
                guard let kind = Self.kind(of: id) else { return false }
                return !unloadedKinds.contains(kind)
            }
        }
    }

    private func markWarm(_ spec: ModelSpec) async {
        let conn = await client.connections
        state.withLock { state in
            if state.warmConnection != conn {
                state.warm.removeAll()
            }
            // FrogInference keeps at most one model per kind loaded at a time.
            state.warm = state.warm.filter { Self.kind(of: $0) != spec.kind }
            state.warm.insert(spec.id)
            state.warmConnection = conn
        }
    }

    private static func kind(of modelID: String) -> ModelSpec.Kind? {
        guard let model = LocalModel.find(modelID) else { return nil }
        return model.kind == .language ? .language : .speech
    }
}
