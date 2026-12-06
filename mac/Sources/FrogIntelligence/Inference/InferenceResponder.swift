public import Foundation

/// A language model runtime in the service (MLX). Tests pass a fake.
public protocol LanguageRuntime: Sendable {
    /// Loads the model, replacing another; does nothing when it is loaded already.
    func load(_ spec: ModelSpec) async throws
    /// Generates an answer with the loaded model, passing each piece of text on. Returns how it ended (`.stop` or
    /// `.length`); cancelling the task stops it.
    func generate(_ request: GenerationRequest, onPiece: @escaping @Sendable (String) -> Void) async throws -> GenerationPieces.End
    /// Drops the model and gives its memory back.
    func unload() async
    var loadedID: String? { get async }
}

/// A speech model runtime in the service (Parakeet on FluidAudio). Tests pass a fake.
public protocol SpeechRuntime: Sendable {
    func load(_ spec: ModelSpec) async throws
    func transcribe(_ samples: [Float], language: String?) async throws -> String
    func unload() async
    var loadedID: String? { get async }
}

/// The service side: answers each request. Lives here, not in FrogInference's main.swift, so tests can drive it with
/// fake runtimes.
///
/// One language model and one speech model at most are loaded; work on each runs one request at a time, in order
/// (the second dictation waits for the first instead of failing). A generation outlives its `generate` request and
/// hands its pieces out through `poll`.
public actor InferenceResponder {
    private let started: Date
    private let version: String
    private let language: any LanguageRuntime
    private let speech: any SpeechRuntime
    private let pollWait: Duration
    /// Called when the service holds no model and does no work, so it can exit and give every byte back.
    private let onIdle: @Sendable () -> Void
    private let languageLock = AsyncLock()
    private let speechLock = AsyncLock()
    private var generations: [UUID: Generation] = [:]
    private var inFlight = 0
    /// Generations whose pieces nobody fetched for this long are dropped.
    private let abandonAfter: Duration

    private struct Generation {
        var pieces = GenerationPieces()
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        var lastPoll = ContinuousClock.now
        var cancelledByClient = false
    }

    public init(language: any LanguageRuntime = UnavailableRuntime(), speech: any SpeechRuntime = UnavailableRuntime(),
                started: Date = Date(),
                version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev",
                pollWait: Duration = InferenceService.pollWait, abandonAfter: Duration = .seconds(60),
                onIdle: @escaping @Sendable () -> Void = {}) {
        self.language = language
        self.speech = speech
        self.started = started
        self.version = version
        self.pollWait = pollWait
        self.abandonAfter = abandonAfter
        self.onIdle = onIdle
    }

    public func reply(to request: InferenceRequest) async -> InferenceReply {
        inFlight += 1
        defer {
            inFlight -= 1
            if request.command == .unload || request.command == .poll || request.command == .cancel {
                Task { await self.reportIfIdle() }
            }
        }
        do {
            return try await handle(request)
        } catch is CancellationError {
            return InferenceReply(error: "The request was cancelled.")
        } catch let error as IntelligenceError {
            return InferenceReply(error: error.message, transient: error.isTransient)
        } catch {
            return InferenceReply(error: "FrogInference could not do this: \(error.localizedDescription)")
        }
    }

    private func handle(_ request: InferenceRequest) async throws -> InferenceReply {
        switch request.command {
        case .ping:
            return InferenceReply()
        case .status:
            return InferenceReply(status: InferenceStatus(processID: ProcessInfo.processInfo.processIdentifier,
                                                          uptime: Date().timeIntervalSince(started),
                                                          memoryFootprint: Self.memoryFootprint(),
                                                          loadedModels: await loadedModels(), version: version))
        case .load:
            let spec = try required(request.model, "model")
            try await load(spec)
            return InferenceReply(loaded: await loadedModels())
        case .unload:
            let kinds = request.kinds ?? ModelSpec.Kind.allCases
            if kinds.contains(.language) { await languageLock.run { await self.language.unload() } }
            if kinds.contains(.speech) { await speechLock.run { await self.speech.unload() } }
            return InferenceReply(loaded: await loadedModels())
        case .generate:
            let spec = try required(request.model, "model")
            let generation = try required(request.generation, "generation")
            guard spec.kind == .language else { throw IntelligenceError("\(spec.name) is not a language model.") }
            start(generation, spec: spec)
            return InferenceReply()
        case .poll:
            let session = try required(request.session, "session")
            return InferenceReply(pieces: try await poll(session, after: max(0, request.after ?? 0)))
        case .cancel:
            if let session = request.session, generations[session] != nil {
                generations[session]?.cancelledByClient = true
                if let task = generations[session]?.task {
                    task.cancel()
                } else {
                    wake(session)
                    generations[session] = nil
                    Task { await self.reportIfIdle() }
                }
            }
            return InferenceReply()
        case .transcribe:
            let spec = try required(request.model, "model")
            let audio = try required(request.audio, "audio")
            guard spec.kind == .speech else { throw IntelligenceError("\(spec.name) is not a speech model.") }
            let samples = audio.floats
            let text = try await speechLock.run {
                try await self.speech.load(spec)
                try Task.checkCancellation()
                return try await self.speech.transcribe(samples, language: audio.language)
            }
            return InferenceReply(transcript: text)
        }
    }

    private func load(_ spec: ModelSpec) async throws {
        switch spec.kind {
        case .language: try await languageLock.run { try await self.language.load(spec) }
        case .speech: try await speechLock.run { try await self.speech.load(spec) }
        }
    }

    private func loadedModels() async -> [String] {
        [await language.loadedID, await speech.loadedID].compactMap { $0 }
    }

    private func required<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw IntelligenceError("FrogInference got a request without its \(name). Update Frog.") }
        return value
    }

    // MARK: Generations

    private func start(_ request: GenerationRequest, spec: ModelSpec) {
        // A repeated `generate` (the app reconnected and sent it again) starts nothing twice.
        guard generations[request.session] == nil else { return }
        dropAbandoned()
        generations[request.session] = Generation()
        let session = request.session
        let task = Task {
            // Pieces pass through one stream, so they land in the order the model wrote them.
            let (pieces, sink) = AsyncStream.makeStream(of: String.self)
            let consumer = Task { for await piece in pieces { self.append(piece, to: session) } }
            var end = GenerationPieces.End.stop
            var failure: String?
            do {
                end = try await self.languageLock.run { () async throws -> GenerationPieces.End in
                    if await self.language.loadedID != spec.id {
                        await self.update(session) { $0.loading = true }
                        try await self.language.load(spec)
                        await self.update(session) { $0.loading = false }
                    }
                    try Task.checkCancellation()
                    return try await self.language.generate(request) { sink.yield($0) }
                }
                if Task.isCancelled { end = .cancelled }
            } catch is CancellationError {
                end = .cancelled
            } catch let error as IntelligenceError {
                end = .failed
                failure = error.message
            } catch {
                end = .failed
                failure = "The local model could not answer: \(error.localizedDescription)"
            }
            sink.finish()
            await consumer.value
            self.finish(session, end: end, error: failure)
        }
        generations[session]?.task = task
    }

    private func update(_ session: UUID, _ change: (inout GenerationPieces) -> Void) {
        guard generations[session] != nil else { return }
        change(&generations[session]!.pieces)
        wake(session)
    }

    private func append(_ piece: String, to session: UUID) {
        update(session) { $0.texts.append(piece) }
    }

    private func finish(_ session: UUID, end: GenerationPieces.End, error: String?) {
        update(session) {
            $0.end = end
            $0.error = error
            $0.loading = false
        }
        generations[session]?.task = nil
        if generations[session]?.cancelledByClient == true {
            generations[session] = nil
            Task { await self.reportIfIdle() }
        }
    }

    private func wake(_ session: UUID) {
        guard let waiters = generations[session]?.waiters, !waiters.isEmpty else { return }
        generations[session]?.waiters = [:]
        for waiter in waiters.values { waiter.resume() }
    }

    private func poll(_ session: UUID, after: Int) async throws -> GenerationPieces {
        guard generations[session] != nil else {
            throw IntelligenceError("The answer was lost because FrogInference restarted. Try again.", transient: true)
        }
        generations[session]?.lastPoll = .now
        if let pieces = generations[session]?.pieces, pieces.texts.count <= after, pieces.end == nil {
            await wait(session)
        }
        guard let generation = generations[session] else {
            throw IntelligenceError("The answer was lost because FrogInference restarted. Try again.", transient: true)
        }
        var reply = generation.pieces
        reply.texts = after < reply.texts.count ? Array(reply.texts[after...]) : []
        // Every piece is delivered with the end, so the generation can go.
        if reply.end != nil { generations[session] = nil }
        return reply
    }

    /// Waits for a new piece, or `pollWait`.
    private func wait(_ session: UUID) async {
        let token = UUID()
        let timer = Task {
            try? await Task.sleep(for: pollWait)
            self.resumeWaiter(session, token)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if generations[session] == nil { continuation.resume(); return }
                generations[session]?.waiters[token] = continuation
            }
        } onCancel: {
            Task { await self.resumeWaiter(session, token) }
        }
        timer.cancel()
    }

    private func resumeWaiter(_ session: UUID, _ token: UUID) {
        generations[session]?.waiters.removeValue(forKey: token)?.resume()
    }

    /// Generations whose app stopped polling (it quit or crashed) are cancelled and dropped.
    private func dropAbandoned() {
        let now = ContinuousClock.now
        for (id, generation) in generations where now - generation.lastPoll > abandonAfter {
            generation.task?.cancel()
            for waiter in generation.waiters.values { waiter.resume() }
            generations[id] = nil
        }
    }

    private func reportIfIdle() async {
        guard inFlight == 0, generations.isEmpty, await loadedModels().isEmpty else { return }
        onIdle()
    }

    /// Whether the service holds nothing and does nothing now.
    public var isIdle: Bool {
        get async {
            guard inFlight == 0, generations.isEmpty else { return false }
            return await loadedModels().isEmpty
        }
    }

    /// The process's physical footprint, the number Activity Monitor shows as Memory.
    public static func memoryFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

/// A runtime that this build lacks.
public struct UnavailableRuntime: LanguageRuntime, SpeechRuntime {
    public init() {}
    public func load(_ spec: ModelSpec) async throws { throw IntelligenceError("This build of FrogInference cannot run \(spec.name).") }
    public func generate(_ request: GenerationRequest, onPiece: @escaping @Sendable (String) -> Void) async throws -> GenerationPieces.End {
        throw IntelligenceError("This build of FrogInference cannot run language models.")
    }
    public func transcribe(_ samples: [Float], language: String?) async throws -> String {
        throw IntelligenceError("This build of FrogInference cannot run speech models.")
    }
    public func unload() async {}
    public var loadedID: String? { get async { nil } }
}

/// Runs work one at a time, in the order it asked.
final class AsyncLock: Sendable {
    private let state = MutexBox()

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
        await state.acquire()
        defer { state.release() }
        return try await work()
    }
}

import Synchronization

private final class MutexBox: Sendable {
    private struct State {
        var locked = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let acquired = state.withLock { state -> Bool in
                if !state.locked {
                    state.locked = true
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if acquired { continuation.resume() }
        }
    }

    func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.waiters.isEmpty {
                state.locked = false
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.resume()
    }
}
