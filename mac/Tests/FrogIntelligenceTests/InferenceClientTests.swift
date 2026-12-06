import Foundation
import Synchronization
import Testing
@testable import FrogIntelligence

// The inference client's connection logic, with a fake transport instead of XPC.

/// A transport whose behavior a test scripts per call.
final class FakeTransport: InferenceTransport {
    enum Behavior: Sendable {
        case answer
        case hang
        case fail
        case error(String)
    }

    private struct State {
        var connected = true
        var closed = false
        var sent: [InferenceRequest.Command] = []
    }

    let behavior: Behavior
    private let state = Mutex(State())

    init(_ behavior: Behavior) { self.behavior = behavior }

    var isConnected: Bool { state.withLock { $0.connected } }
    var closed: Bool { state.withLock { $0.closed } }
    var sent: [InferenceRequest.Command] { state.withLock { $0.sent } }

    /// What the XPC session's cancellation handler does when the service dies between calls.
    func invalidate() { state.withLock { $0.connected = false } }

    func send(_ request: InferenceRequest) async throws -> InferenceReply {
        state.withLock { $0.sent.append(request.command) }
        switch behavior {
        case .answer:
            return await InferenceResponder(version: "test").reply(to: request)
        case .hang:
            // Ignores cancellation, like an XPC reply that never comes.
            try? await Task.sleep(for: .seconds(30))
            return InferenceReply()
        case .fail:
            invalidate()
            throw InferenceError.connectionFailed("interrupted")
        case .error(let message):
            return InferenceReply(error: message)
        }
    }

    func close() { state.withLock { $0.closed = true; $0.connected = false } }
}

/// Custom transport whose behavior is supplied per request for testing concurrency & transient flags.
private final class ScriptedTransport: InferenceTransport {
    private let connected = Mutex(true)
    private let closedFlag = Mutex(false)
    let handler: @Sendable (InferenceRequest) async throws -> InferenceReply

    init(_ handler: @escaping @Sendable (InferenceRequest) async throws -> InferenceReply) {
        self.handler = handler
    }

    var isConnected: Bool { connected.withLock { $0 } }
    var closed: Bool { closedFlag.withLock { $0 } }

    func send(_ request: InferenceRequest) async throws -> InferenceReply {
        try await handler(request)
    }

    func close() {
        closedFlag.withLock { $0 = true }
        connected.withLock { $0 = false }
    }
}

/// Hands out the scripted transports in order, one per connection.
final class FakeConnector: Sendable {
    private let queue: Mutex<[FakeTransport]>
    private let made = Mutex<[FakeTransport]>([])

    init(_ transports: [FakeTransport]) { queue = Mutex(transports) }

    var transports: [FakeTransport] { made.withLock { $0 } }

    func connect() throws -> any InferenceTransport {
        let next = queue.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        guard let next else { throw InferenceError.connectionFailed("no service") }
        made.withLock { $0.append(next) }
        return next
    }
}

func client(_ connector: FakeConnector, timeout: Duration = .seconds(2)) -> InferenceClient {
    InferenceClient(timeout: timeout) { try connector.connect() }
}

struct InferenceClientTests {
    @Test func connectsLazilyAndReusesTheConnection() async throws {
        let connector = FakeConnector([FakeTransport(.answer), FakeTransport(.answer)])
        let client = client(connector)
        #expect(await client.connections == 0)
        try await client.ping()
        let status = try await client.status()
        #expect(status.processID == ProcessInfo.processInfo.processIdentifier)
        #expect(status.version == "test")
        #expect(await client.connections == 1)
        #expect(connector.transports[0].sent == [.ping, .status])
    }

    @Test func reconnectsAfterTheServiceWasInvalidatedBetweenCalls() async throws {
        let connector = FakeConnector([FakeTransport(.answer), FakeTransport(.answer)])
        let client = client(connector)
        try await client.ping()
        connector.transports[0].invalidate()
        try await client.ping()
        #expect(await client.connections == 2)
        #expect(connector.transports[0].closed)
    }

    @Test func retriesOnceOnANewConnectionWhenTheServiceCrashesMidCall() async throws {
        let connector = FakeConnector([FakeTransport(.fail), FakeTransport(.answer)])
        let client = client(connector)
        try await client.ping()
        #expect(await client.connections == 2)
        #expect(connector.transports[1].sent == [.ping])
    }

    @Test func givesUpAfterOneRetry() async {
        let connector = FakeConnector([FakeTransport(.fail), FakeTransport(.fail), FakeTransport(.answer)])
        let client = client(connector)
        await #expect(throws: InferenceError.connectionFailed("interrupted")) { try await client.ping() }
        // The next call starts over on a fresh connection.
        _ = try? await client.ping()
        #expect(await client.connections == 3)
    }

    @Test func requestsThatAreNotSafeToRepeatAreNotRetried() async {
        let connector = FakeConnector([FakeTransport(.fail), FakeTransport(.answer)])
        let client = client(connector)
        await #expect(throws: InferenceError.self) {
            try await client.call(.status, timeout: .seconds(1), retry: false)
        }
        #expect(await client.connections == 1)
    }

    @Test func timesOutAHungServiceAndReconnectsOnTheNextCall() async throws {
        let connector = FakeConnector([FakeTransport(.hang), FakeTransport(.answer)])
        let client = client(connector, timeout: .milliseconds(100))
        let clock = ContinuousClock(), start = clock.now
        await #expect(throws: InferenceError.timedOut) { try await client.ping() }
        #expect(clock.now - start < .seconds(2), "The timeout must not wait for the hung reply.")
        #expect(connector.transports[0].closed)
        try await client.ping()
        #expect(await client.connections == 2)
    }

    @Test func aServiceErrorKeepsTheConnection() async {
        let connector = FakeConnector([FakeTransport(.error("no model")), FakeTransport(.answer)])
        let client = client(connector)
        await #expect(throws: InferenceError.service("no model")) { try await client.ping() }
        await #expect(throws: InferenceError.service("no model")) { try await client.ping() }
        #expect(await client.connections == 1)
    }

    @Test func aServiceThatCannotBeReachedThrows() async {
        let client = client(FakeConnector([]))
        await #expect(throws: InferenceError.connectionFailed("no service")) { try await client.ping() }
    }

    @Test func cancellingTheCallerEndsAHungCall() async {
        let connector = FakeConnector([FakeTransport(.hang)])
        let client = client(connector, timeout: .seconds(20))
        let task = Task { try await client.ping() }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
    }

    @Test func messagesRoundTripThroughCodable() async throws {
        let reply = await InferenceResponder(version: "7").reply(to: .status)
        let decoded = try JSONDecoder().decode(InferenceReply.self, from: JSONEncoder().encode(reply))
        #expect(decoded == reply)
        #expect(InferenceService.serviceName(appBundleIdentifier: "xyz.beffa.frog.next") == "xyz.beffa.frog.next.inference")
    }

    @Test func serviceErrorPreservesTransientFlagInUserFacingError() async {
        let transientTransport = ScriptedTransport { _ in
            InferenceReply(error: "Model busy, try again.", transient: true)
        }
        let transientClient = InferenceClient(timeout: .seconds(2)) { transientTransport }
        do {
            _ = try await transientClient.ping()
            Issue.record("Expected transient service error")
        } catch let error as InferenceError {
            #expect(error == .service("Model busy, try again.", transient: true))
            #expect(error.userFacing.isTransient == true)
            #expect(error.userFacing.message == "Model busy, try again.")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let permanentTransport = ScriptedTransport { _ in
            InferenceReply(error: "Unsupported model.", transient: false)
        }
        let permanentClient = InferenceClient(timeout: .seconds(2)) { permanentTransport }
        do {
            _ = try await permanentClient.ping()
            Issue.record("Expected non-transient service error")
        } catch let error as InferenceError {
            #expect(error == .service("Unsupported model.", transient: false))
            #expect(error.userFacing.isTransient == false)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func isolatedTimeoutDoesNotDropSharedConnectionWhileConcurrentCallRuns() async throws {
        let transport = ScriptedTransport { request in
            switch request.command {
            case .status:
                try? await Task.sleep(for: .milliseconds(300))
                return InferenceReply(status: InferenceStatus(processID: 1, uptime: 1, memoryFootprint: 0, loadedModels: [], version: "1"))
            case .transcribe:
                try? await Task.sleep(for: .milliseconds(120))
                return InferenceReply(transcript: "survived concurrent timeout")
            case .ping:
                return InferenceReply()
            default:
                return InferenceReply()
            }
        }
        let client = InferenceClient(timeout: .seconds(2)) { transport }
        let spec = ModelSpec(id: "parakeet-ultra", name: "Parakeet", kind: .speech, runtime: .parakeet, path: "/tmp/p")

        // Start a concurrent transcribe and a short-timeout status on the same client.
        async let transcriptTask = client.transcribe([0.1, 0.2], language: "en", model: spec, timeout: .seconds(2))
        try? await Task.sleep(for: .milliseconds(15))
        await #expect(throws: InferenceError.timedOut) {
            _ = try await client.status(timeout: .milliseconds(30))
        }
        // The shared connection must remain open so the concurrent transcribe finishes cleanly.
        #expect(!transport.closed)
        let transcript = try await transcriptTask
        #expect(transcript == "survived concurrent timeout")
        #expect(await client.connections == 1)

        // When status times out with no other call in flight, ping probe succeeds -> transport stays open.
        await #expect(throws: InferenceError.timedOut) {
            _ = try await client.status(timeout: .milliseconds(30))
        }
        #expect(!transport.closed)
        #expect(await client.connections == 1)
    }
}

// MARK: - InferenceResponder & streaming

private actor FakeLanguageRuntime: LanguageRuntime {
    var loadedID: String?
    var loadCount = 0
    var unloadCount = 0
    var chunks: [String] = ["Hello", ", ", "world!"]
    var end: GenerationPieces.End = .stop
    var chunkDelay: Duration = .zero
    var failLoad: (any Error)?
    var failGenerate: (any Error)?
    var cancellationCount = 0
    var emittedChunks = 0

    func configure(chunks: [String]? = nil, end: GenerationPieces.End? = nil,
                   chunkDelay: Duration? = nil, failLoad: (any Error)? = nil, failGenerate: (any Error)? = nil) {
        if let chunks { self.chunks = chunks }
        if let end { self.end = end }
        if let chunkDelay { self.chunkDelay = chunkDelay }
        self.failLoad = failLoad
        self.failGenerate = failGenerate
    }

    func load(_ spec: ModelSpec) async throws {
        if let failLoad { throw failLoad }
        loadCount += 1
        loadedID = spec.id
    }

    func generate(_ request: GenerationRequest, onPiece: @escaping @Sendable (String) -> Void) async throws -> GenerationPieces.End {
        if let failGenerate { throw failGenerate }
        do {
            for chunk in chunks {
                try Task.checkCancellation()
                if chunkDelay > .zero { try await Task.sleep(for: chunkDelay) }
                emittedChunks += 1
                onPiece(chunk)
            }
            return end
        } catch is CancellationError {
            cancellationCount += 1
            throw CancellationError()
        }
    }

    func unload() async {
        unloadCount += 1
        loadedID = nil
    }
}

private actor FakeSpeechRuntime: SpeechRuntime {
    var loadedID: String?
    var loadCount = 0
    var unloadCount = 0
    var lastSamples: [Float] = []
    var lastLanguage: String?
    var transcript = "hello from parakeet"
    var failTranscribe: (any Error)?

    func load(_ spec: ModelSpec) async throws {
        loadCount += 1
        loadedID = spec.id
    }

    func transcribe(_ samples: [Float], language: String?) async throws -> String {
        lastSamples = samples
        lastLanguage = language
        if let failTranscribe { throw failTranscribe }
        return transcript
    }

    func unload() async {
        unloadCount += 1
        loadedID = nil
    }
}

/// A transport backed directly by an `InferenceResponder` actor.
final class ResponderTransport: InferenceTransport {
    let responder: InferenceResponder
    private let connected = Mutex(true)

    init(_ responder: InferenceResponder) { self.responder = responder }

    var isConnected: Bool { connected.withLock { $0 } }

    func send(_ request: InferenceRequest) async throws -> InferenceReply {
        await responder.reply(to: request)
    }

    func close() { connected.withLock { $0 = false } }
}

struct InferenceResponderTests {
    private let llmSpec = ModelSpec(id: "qwen3.5-2b", name: "Qwen3.5 2B", kind: .language, runtime: .mlx, path: "/tmp/qwen")
    private let asrSpec = ModelSpec(id: "parakeet-ultra", name: "Parakeet Ultra", kind: .speech, runtime: .parakeet, path: "/tmp/parakeet", variant: "ultra")

    @Test func loadStatusAndUnloadByKind() async {
        let idleCalls = Mutex(0)
        let language = FakeLanguageRuntime()
        let speech = FakeSpeechRuntime()
        let responder = InferenceResponder(language: language, speech: speech, version: "42",
                                           onIdle: { idleCalls.withLock { $0 += 1 } })

        let loaded1 = await responder.reply(to: InferenceRequest(.load, model: llmSpec))
        #expect(loaded1.error == nil)
        #expect(loaded1.loaded == ["qwen3.5-2b"])
        #expect(await responder.isIdle == false)

        let loaded2 = await responder.reply(to: InferenceRequest(.load, model: asrSpec))
        #expect(loaded2.loaded == ["qwen3.5-2b", "parakeet-ultra"])

        let status = await responder.reply(to: .status)
        #expect(status.status?.loadedModels == ["qwen3.5-2b", "parakeet-ultra"])
        #expect(status.status?.version == "42")

        let afterSpeechUnload = await responder.reply(to: InferenceRequest(.unload, kinds: [.speech]))
        #expect(afterSpeechUnload.loaded == ["qwen3.5-2b"])
        #expect(await speech.unloadCount == 1)
        #expect(await language.unloadCount == 0)

        let afterAllUnload = await responder.reply(to: InferenceRequest(.unload))
        #expect(afterAllUnload.loaded == [])
        #expect(await responder.isIdle == true)

        try? await Task.sleep(for: .milliseconds(30))
        #expect(idleCalls.withLock { $0 } >= 1)
    }

    @Test func generateAndPollStreamsPiecesThroughClient() async throws {
        let language = FakeLanguageRuntime()
        let responder = InferenceResponder(language: language, speech: FakeSpeechRuntime(), pollWait: .milliseconds(50))
        let transport = ResponderTransport(responder)
        let client = InferenceClient(timeout: .seconds(5)) { transport }

        let request = GenerationRequest(messages: [.user("Hi")], instructions: "Be brief.", options: .answer)
        var collected: [String] = []
        var sawEnd: GenerationPieces.End?
        for try await pieces in client.generate(request, model: llmSpec) {
            collected += pieces.texts
            if let end = pieces.end { sawEnd = end }
        }
        #expect(collected.joined() == "Hello, world!")
        #expect(sawEnd == .stop)
        #expect(await language.loadedID == "qwen3.5-2b")
    }

    @Test func cancellingGenerationStopsRuntimeAndReachesIdle() async throws {
        let idleCalls = Mutex(0)
        let language = FakeLanguageRuntime()
        await language.configure(chunks: Array(repeating: "tok", count: 50), chunkDelay: .milliseconds(30))
        let responder = InferenceResponder(language: language, speech: FakeSpeechRuntime(), pollWait: .milliseconds(50),
                                           onIdle: { idleCalls.withLock { $0 += 1 } })
        let session = UUID()
        let request = GenerationRequest(session: session, messages: [.user("Hi")], instructions: "Go", options: .answer)

        let startReply = await responder.reply(to: InferenceRequest(.generate, model: llmSpec, generation: request))
        #expect(startReply.error == nil)
        // Wait for first piece then cancel without polling again (matching InferenceClient.generate onTermination).
        _ = await responder.reply(to: InferenceRequest(.poll, session: session, after: 0))
        _ = await responder.reply(to: InferenceRequest(.cancel, session: session))

        // Wait for the runtime to observe cancellation and for the responder to remove the cancelled generation.
        for _ in 0..<40 {
            if await language.cancellationCount == 1 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await language.cancellationCount == 1)
        #expect(await language.emittedChunks < 50)

        // Unloading the model now reaches idle (cancelled generation must not leak in `generations`) and fires `onIdle`.
        _ = await responder.reply(to: InferenceRequest(.unload))
        for _ in 0..<40 {
            if await responder.isIdle && idleCalls.withLock({ $0 }) >= 1 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await responder.isIdle == true)
        #expect(idleCalls.withLock { $0 } >= 1)
    }

    @Test func transcribeLoadsSpeechModelAndRoundTripsFloats() async throws {
        let speech = FakeSpeechRuntime()
        let responder = InferenceResponder(language: FakeLanguageRuntime(), speech: speech)
        let client = InferenceClient(timeout: .seconds(5)) { ResponderTransport(responder) }

        let samples: [Float] = [0.25, -0.5, 0.75, 0.0]
        let text = try await client.transcribe(samples, language: "de", model: asrSpec)
        #expect(text == "hello from parakeet")
        #expect(await speech.lastSamples == samples)
        #expect(await speech.lastLanguage == "de")
        #expect(await speech.loadedID == "parakeet-ultra")
    }

    @Test func validatesMissingFieldsAndWrongKinds() async {
        let responder = InferenceResponder(language: FakeLanguageRuntime(), speech: FakeSpeechRuntime())

        let missingModel = await responder.reply(to: InferenceRequest(.load))
        #expect(missingModel.error?.contains("model") == true)

        let wrongGenKind = await responder.reply(to: InferenceRequest(.generate, model: asrSpec,
                                                                      generation: GenerationRequest(messages: [.user("x")], instructions: "y", options: .writing)))
        #expect(wrongGenKind.error?.contains("not a language model") == true)

        let wrongAsrKind = await responder.reply(to: InferenceRequest(.transcribe, model: llmSpec, audio: AudioRequest(samples: [0.1])))
        #expect(wrongAsrKind.error?.contains("not a speech model") == true)

        let unknownPoll = await responder.reply(to: InferenceRequest(.poll, session: UUID(), after: 0))
        #expect(unknownPoll.transient == true)
    }

    @Test func unavailableRuntimeReportsClearErrors() async {
        let responder = InferenceResponder()
        let reply = await responder.reply(to: InferenceRequest(.load, model: llmSpec))
        #expect(reply.error?.contains("cannot run") == true)
    }
}
