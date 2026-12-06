public import Foundation
import FrogCore
import Synchronization

public enum InferenceError: Error, Equatable, Sendable, LocalizedError {
    /// The service did not answer within the call's timeout. The connection is dropped; the next call reconnects.
    case timedOut
    /// The service could not be reached, crashed, or was interrupted. The next call reconnects.
    case connectionFailed(String)
    /// The service answered with an error.
    case service(String, transient: Bool = false)

    public var errorDescription: String? {
        switch self {
        case .timedOut: "FrogInference stopped answering. Try again; it restarts on its own."
        case .connectionFailed: "FrogInference stopped. Try again; it restarts on its own."
        case .service(let message, _): message
        }
    }

    /// Worded for the person, and marked as worth repeating when the service went away.
    var userFacing: IntelligenceError {
        switch self {
        case .timedOut, .connectionFailed: IntelligenceError(errorDescription ?? "", transient: true)
        case .service(let message, let transient): IntelligenceError(message, transient: transient)
        }
    }
}

/// One connection to the inference service. `XPCInferenceTransport` is the real one; tests pass a fake.
public protocol InferenceTransport: AnyObject, Sendable {
    /// False once the connection was cancelled or invalidated, so the client makes a new one.
    var isConnected: Bool { get }
    func send(_ request: InferenceRequest) async throws -> InferenceReply
    func close()
}

/// The app's way to the FrogInference XPC service.
///
/// Connects on the first call, not at launch, so the service (and its models) cost nothing until a feature needs them.
/// When the service crashes, is interrupted or stops answering, the connection is dropped and the next call makes a new
/// one, which relaunches the service. Calls that are safe to repeat (`ping`, `status`) are retried once on a fresh
/// connection when the old one turns out to be dead. Every call has a timeout, so a hung model never hangs a feature.
public actor InferenceClient {
    public typealias Connect = @Sendable () throws -> any InferenceTransport

    private let connect: Connect
    private let timeout: Duration
    private var transport: (any InferenceTransport)?
    private var inFlight = 0
    private let log = Log(category: "inference")
    /// How many connections this client has made; tests read it to see reconnects.
    public private(set) var connections = 0

    public init(timeout: Duration = .seconds(10), connect: @escaping Connect) {
        self.timeout = timeout
        self.connect = connect
    }

    /// A client for the service embedded in this app's bundle.
    public static func live(serviceName: String = InferenceService.serviceName(), timeout: Duration = .seconds(10))
        -> InferenceClient {
        InferenceClient(timeout: timeout) { try XPCInferenceTransport(serviceName: serviceName) }
    }

    /// Asks the service whether it is up, and returns the round trip.
    @discardableResult
    public func ping(timeout: Duration? = nil) async throws -> Duration {
        let clock = ContinuousClock(), start = clock.now
        _ = try await call(.ping, timeout: timeout ?? self.timeout, retry: true)
        let elapsed = clock.now - start
        log.info("Inference service answered ping in \(Int(elapsed.milliseconds)) ms")
        return elapsed
    }

    public func status(timeout: Duration? = nil) async throws -> InferenceStatus {
        let reply = try await call(.status, timeout: timeout ?? self.timeout, retry: true)
        guard let status = reply.status else { throw InferenceError.service("The service sent no status.") }
        return status
    }

    /// Loads a model and returns the ids loaded afterwards. The first load of a Core ML model compiles it for this
    /// Mac, which can take a while, hence the long timeout.
    @discardableResult
    public func load(_ model: ModelSpec, timeout: Duration = .seconds(240)) async throws -> [String] {
        try await call(InferenceRequest(.load, model: model), timeout: timeout, retry: true).loaded ?? []
    }

    /// Unloads the models of `kinds` (every model when nil) and returns the ids still loaded.
    @discardableResult
    public func unload(_ kinds: [ModelSpec.Kind]? = nil, timeout: Duration? = nil) async throws -> [String] {
        let effectiveTimeout = timeout ?? max(self.timeout, .seconds(60))
        return try await call(InferenceRequest(.unload, kinds: kinds), timeout: effectiveTimeout, retry: true).loaded ?? []
    }

    /// Transcribes 16 kHz mono samples, loading the model first when needed. Safe to repeat, so a crashed service is
    /// retried once on a fresh connection.
    public func transcribe(_ samples: [Float], language: String?, model: ModelSpec,
                           timeout: Duration = .seconds(240)) async throws -> String {
        let reply = try await call(InferenceRequest(.transcribe, model: model, audio: AudioRequest(samples: samples, language: language)),
                                   timeout: timeout, retry: true)
        return reply.transcript ?? ""
    }

    /// Streams an answer from a local model. Ending the iteration cancels the generation in the service.
    public nonisolated func generate(_ generation: GenerationRequest, model: ModelSpec,
                                     pollTimeout: Duration = InferenceService.pollWait + .seconds(15))
        -> AsyncThrowingStream<GenerationPieces, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    _ = try await self.call(InferenceRequest(.generate, model: model, generation: generation),
                                            timeout: .seconds(30), retry: true)
                    var after = 0
                    while true {
                        try Task.checkCancellation()
                        let reply = try await self.call(InferenceRequest(.poll, session: generation.session, after: after),
                                                        timeout: pollTimeout, retry: true)
                        guard let pieces = reply.pieces else { throw InferenceError.service("The service sent no answer.") }
                        after += pieces.texts.count
                        continuation.yield(pieces)
                        if pieces.end != nil { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { termination in
                task.cancel()
                if case .cancelled = termination {
                    Task { _ = try? await self.call(InferenceRequest(.cancel, session: generation.session), timeout: .seconds(5), retry: false) }
                }
            }
        }
    }

    /// Closes the connection. The service exits on its own when no app holds a connection; the next call reconnects.
    public func disconnect() {
        transport?.close()
        transport = nil
    }

    /// Sends one request. `retry` repeats it once on a new connection when the first one failed to connect, so only
    /// requests that are safe to run twice may set it.
    func call(_ request: InferenceRequest, timeout: Duration, retry: Bool) async throws -> InferenceReply {
        do {
            return try await attempt(request, timeout: timeout)
        } catch InferenceError.connectionFailed(let reason) where retry {
            log.info("Inference \(request.command.rawValue) failed (\(reason)), retrying on a new connection")
            return try await attempt(request, timeout: timeout)
        }
    }

    private func attempt(_ request: InferenceRequest, timeout: Duration) async throws -> InferenceReply {
        let transport = try current()
        inFlight += 1
        let reply: InferenceReply
        do {
            reply = try await withTimeout(timeout) { try await transport.send(request) }
            inFlight -= 1
        } catch InferenceError.timedOut {
            inFlight -= 1
            log.error("Inference \(request.command.rawValue) timed out after \(Int(timeout.milliseconds)) ms")
            if inFlight == 0 {
                if request.command == .ping {
                    drop(transport)
                } else {
                    await dropIfUnresponsive(transport)
                }
            }
            throw InferenceError.timedOut
        } catch let error as CancellationError {
            inFlight -= 1
            throw error
        } catch {
            inFlight -= 1
            drop(transport)
            if let error = error as? InferenceError { throw error }
            throw InferenceError.connectionFailed(String(describing: error))
        }
        if let message = reply.error { throw InferenceError.service(message, transient: reply.transient ?? false) }
        return reply
    }

    private func dropIfUnresponsive(_ candidate: any InferenceTransport) async {
        guard transport === candidate else { return }
        let probeTimeout = min(timeout, .seconds(2))
        do {
            _ = try await withTimeout(probeTimeout) { try await candidate.send(.ping) }
        } catch is CancellationError {
            return
        } catch {
            if inFlight == 0 {
                drop(candidate)
            }
        }
    }

    private func current() throws -> any InferenceTransport {
        if let transport, transport.isConnected { return transport }
        transport?.close()
        transport = nil
        do {
            let new = try connect()
            connections += 1
            transport = new
            return new
        } catch let error as InferenceError {
            throw error
        } catch {
            throw InferenceError.connectionFailed(String(describing: error))
        }
    }

    /// Forgets a connection that failed, unless a concurrent call already replaced it.
    private func drop(_ failed: any InferenceTransport) {
        failed.close()
        if transport === failed { transport = nil }
    }
}

/// Runs `operation`, throwing `InferenceError.timedOut` when it takes longer than `timeout`. Unlike a task group race,
/// it returns at the deadline even when the operation ignores cancellation (an XPC reply that never comes).
func withTimeout<T: Sendable>(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let outcome = Outcome<T>()
    let work = Task {
        do { outcome.resume(.success(try await operation())) } catch { outcome.resume(.failure(error)) }
    }
    let timer = Task {
        try await Task.sleep(for: timeout)
        outcome.resume(.failure(InferenceError.timedOut))
    }
    defer {
        work.cancel()
        timer.cancel()
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { outcome.install($0) }
    } onCancel: {
        outcome.resume(.failure(CancellationError()))
    }
}

/// The first result wins; it may arrive before the continuation is installed.
private final class Outcome<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, any Error>?
        var pending: Result<T, any Error>?
        var done = false
    }

    private let state = Mutex(State())

    func install(_ continuation: CheckedContinuation<T, any Error>) {
        state.withLock { state in
            if let pending = state.pending {
                state.pending = nil
                state.done = true
                continuation.resume(with: pending)
            } else {
                state.continuation = continuation
            }
        }
    }

    func resume(_ result: Result<T, any Error>) {
        state.withLock { state in
            guard !state.done, state.pending == nil else { return }
            if let continuation = state.continuation {
                state.continuation = nil
                state.done = true
                continuation.resume(with: result)
            } else {
                state.pending = result
            }
        }
    }
}
