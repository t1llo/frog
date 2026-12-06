import Foundation
import Synchronization
import Testing
@testable import FrogIntelligence

// MARK: - Fakes

private final class FakeSystemLanguage: SystemLanguageBackend {
    private let avail: Mutex<ModelAvailability>
    private let response: Mutex<[LanguageModelEvent]>
    let prewarmCount = Mutex(0)

    init(availability: ModelAvailability = .available, response: [LanguageModelEvent] = [.text("From Apple")]) {
        self.avail = Mutex(availability)
        self.response = Mutex(response)
    }

    func availability() -> ModelAvailability { avail.withLock { $0 } }
    func prewarm() { prewarmCount.withLock { $0 += 1 } }
    func stream(_ messages: [ChatMessage], instructions: String, options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        let events = response.withLock { $0 }
        return AsyncThrowingStream { c in
            for e in events { c.yield(e) }
            c.finish()
        }
    }
}

private final class FakeCaptureEngine: AudioCaptureEngine {
    let started = Mutex(false)
    let stopped = Mutex(false)
    let stopCalls = Mutex(0)
    let startError = Mutex<(any Error)?>(nil)
    let stopDelay = Mutex<Duration>(.zero)
    let trailingChunkOnStop = Mutex<[Float]>([])
    private let receiver = Mutex<(@Sendable ([Float]) -> Void)?>(nil)

    func start(deviceUID: String?, receive: @escaping @Sendable ([Float]) -> Void) async throws {
        if let err = startError.withLock({ $0 }) { throw err }
        started.withLock { $0 = true }
        receiver.withLock { $0 = receive }
    }

    func emit(_ samples: [Float]) {
        receiver.withLock { $0 }?(samples)
    }

    func stop() async {
        stopCalls.withLock { $0 += 1 }
        let delay = stopDelay.withLock { $0 }
        if delay > .zero {
            try? await Task.sleep(for: delay)
        }
        let trailing = trailingChunkOnStop.withLock { $0 }
        if !trailing.isEmpty {
            receiver.withLock { $0 }?(trailing)
        }
        stopped.withLock { $0 = true }
        receiver.withLock { $0 = nil }
    }
}

private final class FakeOutputMute: OutputMuting {
    let muted = Mutex(false)
    let restored = Mutex(false)
    func mute() throws { muted.withLock { $0 = true } }
    func restore() { restored.withLock { $0 = true } }
}

private final class FakeStreamingTranscriber: StreamingTranscriber {
    let partials: AsyncStream<String>
    let partialsContinuation: AsyncStream<String>.Continuation
    let received = Mutex<[Float]>([])
    let cancelled = Mutex(false)
    let handler: @Sendable ([Float]) async throws -> String

    init(handler: @escaping @Sendable ([Float]) async throws -> String) {
        self.handler = handler
        (partials, partialsContinuation) = AsyncStream.makeStream(of: String.self)
    }

    func append(_ samples: [Float]) { received.withLock { $0.append(contentsOf: samples) } }
    func transcript(of audio: [Float]) async throws -> String { try await handler(audio) }
    func cancel() async { cancelled.withLock { $0 = true }; partialsContinuation.finish() }
}

private actor RoutingLanguageRuntime: LanguageRuntime {
    var loadedID: String?
    var pieces: [String] = ["<think>plan</think>\n", "Local answer"]
    var end: GenerationPieces.End = .stop
    func load(_ spec: ModelSpec) async throws { loadedID = spec.id }
    func generate(_ request: GenerationRequest, onPiece: @escaping @Sendable (String) -> Void) async throws -> GenerationPieces.End {
        for p in pieces { onPiece(p) }
        return end
    }
    func unload() async { loadedID = nil }
}

private actor RoutingSpeechRuntime: SpeechRuntime {
    var loadedID: String?
    var lastLanguage: String?
    func load(_ spec: ModelSpec) async throws { loadedID = spec.id }
    func transcribe(_ samples: [Float], language: String?) async throws -> String {
        lastLanguage = language
        return "local transcript"
    }
    func unload() async { loadedID = nil }
}

private final class RoutingHTTP: HTTPTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    init(_ handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) { self.handler = handler }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await handler(request) }
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        let (data, resp) = try await handler(request)
        let text = String(decoding: data, as: UTF8.self)
        return (resp, AsyncThrowingStream { c in
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) { c.yield(String(line)) }
            c.finish()
        })
    }
}

private func installFakeLocalModel(_ id: String, in folder: ModelFolder) throws {
    let model = LocalModel.find(id)!
    let dir = folder.directory(id)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = RemoteFile(path: "dummy.bin", size: 4)
    try Data([1, 2, 3, 4]).write(to: dir.appendingPathComponent("dummy.bin"))
    let manifest = InstalledManifest(model: id, repository: model.repository, files: [file])
    try JSONEncoder().encode(manifest).write(to: folder.manifestURL(id))
}

// MARK: - Tests

struct ServicesRoutingTests {
    @Test func languageServiceResolvesDefaultFallbackOrderAndRoutesAcrossBackends() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-route-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = ModelFolder(root: root)
        let provider = ProviderConfiguration(kind: .openAI)
        var settings = ModelsSettings()
        settings.providers = [provider]
        let state = IntelligenceState(settings)
        let creds = InMemoryCredentialStore([provider.id: "sk-1"])

        let llmRuntime = RoutingLanguageRuntime()
        let responder = InferenceResponder(language: llmRuntime, speech: RoutingSpeechRuntime(), pollWait: .milliseconds(50))
        let client = InferenceClient(timeout: .seconds(5)) { ResponderTransport(responder) }
        let residency = ResidencyScheduler(languageDelay: 120, speechDelay: 120) { _ in }
        let local = LocalInference(client: client, folder: folder, residency: residency)

        let http = RoutingHTTP { req in
            let body = Data(#"{"choices":[{"message":{"content":"Cloud answer"},"finish_reason":"stop"}]}"#.utf8)
            return (body, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        }

        // 1. System unavailable, no local installed -> falls back to provider
        let unavailableSystem = FakeSystemLanguage(availability: .unavailable("Off"))
        let svc1 = LiveLanguageModelService(state: state, credentials: creds, transport: http, system: unavailableSystem, local: local)
        #expect(svc1.resolve(nil, use: .writing).ref == .provider(id: provider.id, model: provider.textModels[0].id))

        // 2. Install local model -> falls back to installed local before provider
        try installFakeLocalModel("qwen3.5-2b", in: folder)
        #expect(svc1.resolve(nil, use: .writing).ref == .local(id: "qwen3.5-2b"))

        // 3. System available -> prefers system by default
        let availableSystem = FakeSystemLanguage(availability: .available, response: [.text("Apple answer")])
        let svc2 = LiveLanguageModelService(state: state, credentials: creds, transport: http, system: availableSystem, local: local)
        #expect(svc2.resolve(nil, use: .writing).ref == .system)

        // Route complete() to each backend
        #expect(try await svc2.complete("Hi", instructions: "Go", model: .system, use: .writing) == "Apple answer")
        #expect(try await svc2.complete("Hi", instructions: "Go", model: .local(id: "qwen3.5-2b"), use: .writing) == "Local answer")
        #expect(try await svc2.complete("Hi", instructions: "Go", model: .provider(id: provider.id, model: "gpt-6-luna"), use: .writing) == "Cloud answer")

        // Prewarm routes to system
        svc2.prewarm(.system, use: .writing)
        #expect(availableSystem.prewarmCount.withLock { $0 } == 1)

        // Availability checks missing key & uninstalled local
        try creds.delete(provider.id)
        let missingKeyAvail = await svc2.availability(of: .provider(id: provider.id, model: "gpt-6-luna"), use: .writing)
        #expect(!missingKeyAvail.isUsable)
        let uninstalledAvail = await svc2.availability(of: .local(id: "qwen3.5-0.8b"), use: .writing)
        #expect(!uninstalledAvail.isUsable)
    }

    @Test func thinkFilterSplitsReasoningAcrossChunks() {
        var filter = ThinkFilter()
        var events: [LanguageModelEvent] = []
        events += filter.feed("<thi")
        events += filter.feed("nk>secret thought</th")
        events += filter.feed("ink>\n\nVisible ")
        events += filter.feed("text")
        events += filter.finish()

        #expect(events.contains(.thinking))
        let texts = events.compactMap { event -> String? in
            if case .text(let s) = event { return s }
            return nil
        }.joined()
        #expect(texts == "Visible text")
        #expect(filter.sawText)
    }

    @Test func speechServiceKeepsMicClosedUntilStartRecordingAndRoutesBackends() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-speech-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = ModelFolder(root: root)
        try installFakeLocalModel("parakeet-ultra", in: folder)

        let engine = FakeCaptureEngine()
        let mute = FakeOutputMute()
        let speechRuntime = RoutingSpeechRuntime()
        let responder = InferenceResponder(language: RoutingLanguageRuntime(), speech: speechRuntime)
        let client = InferenceClient(timeout: .seconds(5)) { ResponderTransport(responder) }
        let residency = ResidencyScheduler(languageDelay: 120, speechDelay: 120) { _ in }
        let local = LocalInference(client: client, folder: folder, residency: residency)

        let openAI = ProviderConfiguration(kind: .openAI)
        var settings = ModelsSettings()
        settings.providers = [openAI]
        let state = IntelligenceState(settings)
        let creds = InMemoryCredentialStore([openAI.id: "sk-speech"])
        let http = RoutingHTTP { req in
            (Data(#"{"text":"cloud words"}"#.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let service = LiveSpeechService(state: state, credentials: creds, transport: http, local: local,
                                        engine: { engine }, mute: { mute },
                                        systemAvailable: { false },
                                        systemSpeechAvailability: { .unavailable("No") },
                                        microphoneAccess: { true },
                                        appleTranscriber: { _ in FakeStreamingTranscriber { _ in "apple" } })

        // Mic MUST stay closed before startRecording
        #expect(!engine.started.withLock { $0 })
        #expect(service.resolve(nil).ref == .local(id: "parakeet-ultra"))

        // Start recording with local model + mute
        let session = try await service.startRecording(RecordingOptions(muteOutput: true, language: "en", model: .local(id: "parakeet-ultra")))
        #expect(engine.started.withLock { $0 })
        #expect(mute.muted.withLock { $0 })

        engine.emit([Float](repeating: 0.25, count: 4_000))
        let transcript = try await session.finish()
        #expect(transcript == "local transcript")
        #expect(engine.stopped.withLock { $0 })
        #expect(mute.restored.withLock { $0 })
        #expect(await speechRuntime.lastLanguage == "en")

        // Missing API key fails BEFORE opening mic
        try creds.delete(openAI.id)
        let engine2 = FakeCaptureEngine()
        let service2 = LiveSpeechService(state: state, credentials: creds, transport: http, local: local,
                                         engine: { engine2 }, mute: { FakeOutputMute() },
                                         systemAvailable: { true },
                                         systemSpeechAvailability: { .available },
                                         microphoneAccess: { true },
                                         appleTranscriber: { _ in FakeStreamingTranscriber { _ in "apple" } })
        await #expect(throws: IntelligenceError.self) {
            _ = try await service2.startRecording(RecordingOptions(model: .provider(id: openAI.id, model: "whisper-1")))
        }
        #expect(!engine2.started.withLock { $0 })

        // Denied mic access fails BEFORE opening mic
        let denied = LiveSpeechService(state: state, credentials: creds, transport: http, local: local,
                                       engine: { engine2 }, mute: { FakeOutputMute() },
                                       microphoneAccess: { false })
        await #expect(throws: IntelligenceError.self) {
            _ = try await denied.startRecording(RecordingOptions(model: .system))
        }
        #expect(!engine2.started.withLock { $0 })
    }

    @Test func recordingSessionRetriesTransientErrorHandlesCancelAndMinimumLength() async throws {
        // Retry after transient failure preserves audio
        let attempts = Mutex(0)
        let engine = FakeCaptureEngine()
        let mute = FakeOutputMute()
        let transcriber = FakeStreamingTranscriber { _ in
            let n = attempts.withLock { $0 += 1; return $0 }
            if n == 1 { throw IntelligenceError("Transient", transient: true) }
            return "recovered"
        }
        let session = try await LiveRecordingSession(engine: engine, muting: mute, transcriber: transcriber, microphoneUID: nil)
        engine.emit([Float](repeating: 0.1, count: LiveRecordingSession.minimumSamples))
        let duration = await session.stop()
        #expect(duration >= 0.2)
        #expect(mute.restored.withLock { $0 })

        await #expect(throws: IntelligenceError.self) { _ = try await session.transcribe() }
        #expect(try await session.transcribe() == "recovered")
        // Calling stop() again after transcribe still returns recorded duration
        #expect(await session.stop() == duration)

        // Too short recording throws
        let shortEngine = FakeCaptureEngine()
        let shortSession = try await LiveRecordingSession(engine: shortEngine, muting: nil,
                                                          transcriber: FakeStreamingTranscriber { _ in "x" }, microphoneUID: nil)
        shortEngine.emit([Float](repeating: 0.1, count: 100))
        await #expect(throws: IntelligenceError.self) { _ = try await shortSession.finish() }

        // Engine failure on start restores mute
        let failEngine = FakeCaptureEngine()
        failEngine.startError.withLock { $0 = IntelligenceError("No mic") }
        let failMute = FakeOutputMute()
        await #expect(throws: IntelligenceError.self) {
            _ = try await LiveRecordingSession(engine: failEngine, muting: failMute,
                                               transcriber: FakeStreamingTranscriber { _ in "" }, microphoneUID: nil)
        }
        #expect(failMute.restored.withLock { $0 })

        // Level calculation bounds
        #expect(LiveRecordingSession.level([]) == 0)
        #expect(LiveRecordingSession.level([0, 0, 0]) == 0)
        #expect(LiveRecordingSession.level([1, 1, 1]) == 1)
    }

    @Test func windowedTranscriberWholeTranscriberAndTranscriptJoin() async throws {
        // WindowedTranscriber with small window for fast test
        let calls = Mutex<Int>(0)
        let windowed = WindowedTranscriber(windowSize: 100, tailMargin: 20) { samples in
            let idx = calls.withLock { $0 += 1; return $0 }
            return "w\(idx)(\(samples.count))"
        }

        let audio = [Float](repeating: 0.1, count: 250)
        windowed.append(Array(audio[0..<120]))
        // Let window 1 complete
        var firstPartial: String?
        for await p in windowed.partials {
            firstPartial = p
            break
        }
        #expect(firstPartial == "w1(100)")
        windowed.append(Array(audio[120..<250]))
        let final = try await windowed.transcript(of: audio)
        #expect(final.contains("w1(100)"))
        #expect(final.contains("w2(100)"))
        #expect(final.contains("w3(50)"))

        // WholeTranscriber enforces 10-minute limit
        let whole = WholeTranscriber { _ in "ok" }
        await #expect(throws: IntelligenceError.self) {
            _ = try await whole.transcript(of: [Float](repeating: 0, count: CloudSpeechClient.sampleLimit + 1))
        }

        // TranscriptJoin spaces Latin, does not insert spaces between CJK
        #expect(TranscriptJoin.join(["Hello", "world."]) == "Hello world.")
        #expect(TranscriptJoin.join(["你好", "世界"]) == "你好世界")
        #expect(TranscriptJoin.join(["Hello", "世界"]) == "Hello 世界")
        #expect(TranscriptJoin.join(["  ", "solo", ""]) == "solo")
    }

    @Test func concurrentStopAndTranscribeWaitForDrainAndUnmute() async throws {
        let engine = FakeCaptureEngine()
        engine.stopDelay.withLock { $0 = .milliseconds(80) }
        engine.trailingChunkOnStop.withLock { $0 = [Float](repeating: 0.2, count: LiveRecordingSession.minimumSamples) }
        let mute = FakeOutputMute()
        let transcribedCount = Mutex(0)
        let transcriber = FakeStreamingTranscriber { audio in
            transcribedCount.withLock { $0 = audio.count }
            return "drained ok"
        }

        let session = try await LiveRecordingSession(engine: engine, muting: mute, transcriber: transcriber, microphoneUID: nil)
        #expect(mute.muted.withLock { $0 })

        // Start stop() and transcribe() concurrently while engine.stop() is draining.
        async let firstStop = session.stop()
        try? await Task.sleep(for: .milliseconds(15))
        async let transcriptTask = session.transcribe()
        async let secondStop = session.stop()

        let (d1, transcript, d2) = try await (firstStop, transcriptTask, secondStop)
        #expect(engine.stopCalls.withLock { $0 } == 1)
        #expect(engine.stopped.withLock { $0 })
        #expect(mute.restored.withLock { $0 })
        #expect(transcript == "drained ok")
        #expect(transcribedCount.withLock { $0 } == LiveRecordingSession.minimumSamples)
        #expect(d1 >= 0.2)
        #expect(d2 == d1)
    }

    @Test func startRecordingCancelledDuringMicrophoneAccessDoesNotOpenMicOrMute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-speech-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = ModelFolder(root: root)
        let state = IntelligenceState(ModelsSettings())
        let responder = InferenceResponder(language: RoutingLanguageRuntime(), speech: RoutingSpeechRuntime())
        let client = InferenceClient(timeout: .seconds(5)) { ResponderTransport(responder) }
        let residency = ResidencyScheduler(languageDelay: 120, speechDelay: 120) { _ in }
        let local = LocalInference(client: client, folder: folder, residency: residency)
        let http = RoutingHTTP { _ in throw URLError(.cancelled) }

        let engine = FakeCaptureEngine()
        let mute = FakeOutputMute()
        let accessStarted = Mutex(false)

        let service = LiveSpeechService(
            state: state,
            credentials: InMemoryCredentialStore(),
            transport: http,
            local: local,
            engine: { engine },
            mute: { mute },
            systemAvailable: { true },
            systemSpeechAvailability: { .available },
            microphoneAccess: {
                accessStarted.withLock { $0 = true }
                try? await Task.sleep(for: .milliseconds(80))
                return true
            },
            appleTranscriber: { _ in FakeStreamingTranscriber { _ in "apple" } }
        )

        let task = Task {
            try await service.startRecording(RecordingOptions(muteOutput: true, model: .system))
        }
        for _ in 0..<50 where !accessStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()

        let result = await task.result
        #expect(throws: CancellationError.self) { _ = try result.get() }
        #expect(!engine.started.withLock { $0 })
        #expect(!mute.muted.withLock { $0 })
    }

    @Test func appleTranscriberCancelDuringStartCleansUpWithoutHanging() async {
        // Unsupported language or immediate cancel races with setup Task cleanly and finishes partials.
        let transcriber = AppleTranscriber(language: "zz-invalid-locale-test")
        transcriber.append([0.1, 0.2, 0.3])
        await transcriber.cancel()
        var receivedPartials = 0
        for await _ in transcriber.partials { receivedPartials += 1 }
        #expect(receivedPartials == 0)
    }
}
