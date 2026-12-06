import Foundation
import Synchronization
import Testing
@testable import FrogIntelligence

// MARK: - Helpers

private final class AsyncGate: Sendable {
    private struct State {
        var open = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let alreadyOpen = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiters.append(continuation)
                return false
            }
            if alreadyOpen { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open = true
            let current = state.waiters
            state.waiters = []
            return current
        }
        for waiter in waiters { waiter.resume() }
    }

    func reset() {
        state.withLock { state in
            state.open = false
        }
    }
}

private final class GatedCaptureEngine: AudioCaptureEngine {
    let started = Mutex(false)
    let stopped = Mutex(false)
    private let receiver = Mutex<(@Sendable ([Float]) -> Void)?>(nil)

    func start(deviceUID: String?, receive: @escaping @Sendable ([Float]) -> Void) async throws {
        started.withLock { $0 = true }
        receiver.withLock { $0 = receive }
    }

    func emit(_ samples: [Float]) {
        receiver.withLock { $0 }?(samples)
    }

    func stop() async {
        stopped.withLock { $0 = true }
        receiver.withLock { $0 = nil }
    }
}

private actor GatedSpeechRuntime: SpeechRuntime {
    var loadedID: String?
    var loadCalls = 0
    var transcribeCalls = 0
    var receivedSamples: [[Float]] = []
    private let loadGate: AsyncGate
    private let onLoadEntered: @Sendable () -> Void

    init(loadGate: AsyncGate, onLoadEntered: @escaping @Sendable () -> Void = {}) {
        self.loadGate = loadGate
        self.onLoadEntered = onLoadEntered
    }

    func load(_ spec: ModelSpec) async throws {
        if loadedID == spec.id { return }
        loadCalls += 1
        onLoadEntered()
        await loadGate.wait()
        loadedID = spec.id
    }

    func transcribe(_ samples: [Float], language: String?) async throws -> String {
        transcribeCalls += 1
        receivedSamples.append(samples)
        return "chunk-\(transcribeCalls)(\(samples.count))"
    }

    func unload() async {
        loadedID = nil
    }
}

private final class CountingTransport: InferenceTransport {
    private let responder: InferenceResponder
    private let connected = Mutex(true)
    let commands = Mutex<[InferenceRequest.Command]>([])

    init(_ responder: InferenceResponder) { self.responder = responder }

    var isConnected: Bool { connected.withLock { $0 } }

    func send(_ request: InferenceRequest) async throws -> InferenceReply {
        commands.withLock { $0.append(request.command) }
        return await responder.reply(to: request)
    }

    func close() { connected.withLock { $0 = false } }
}

private final class NoopHTTP: HTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.cancelled) }
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        throw URLError(.cancelled)
    }
}

private func installLocalSpeechModel(_ id: String, in folder: ModelFolder) throws {
    let model = LocalModel.find(id)!
    let dir = folder.directory(id)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = RemoteFile(path: "dummy.bin", size: 4)
    try Data([1, 2, 3, 4]).write(to: dir.appendingPathComponent("dummy.bin"))
    let manifest = InstalledManifest(model: id, repository: model.repository, files: [file])
    try JSONEncoder().encode(manifest).write(to: folder.manifestURL(id))
}

private func waitUntil(_ seconds: Double = 3, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

// MARK: - Tests

struct InstantDictationTests {
    @Test func startRecordingReturnsImmediatelyWhileColdLocalModelLoadsAndTranscribesBufferedAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-instant-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = ModelFolder(root: root)
        try installLocalSpeechModel("parakeet-ultra", in: folder)

        let loadGate = AsyncGate()
        let loadEntered = Mutex(false)
        let speechRuntime = GatedSpeechRuntime(loadGate: loadGate) {
            loadEntered.withLock { $0 = true }
        }
        let responder = InferenceResponder(speech: speechRuntime)
        let transport = CountingTransport(responder)
        let client = InferenceClient(timeout: .seconds(5)) { transport }
        let residency = ResidencyScheduler(languageDelay: 120, speechDelay: 120) { kinds in
            _ = try? await client.unload(kinds)
        }
        let local = LocalInference(client: client, folder: folder, residency: residency)

        let engine1 = GatedCaptureEngine()
        let engine2 = GatedCaptureEngine()
        let engines = Mutex<[GatedCaptureEngine]>([engine1, engine2])

        let service = LiveSpeechService(
            state: IntelligenceState(ModelsSettings()),
            credentials: InMemoryCredentialStore(),
            transport: NoopHTTP(),
            local: local,
            engine: { engines.withLock { $0.removeFirst() } },
            mute: { OutputMute() },
            systemAvailable: { false },
            systemSpeechAvailability: { .unavailable("No") },
            microphoneAccess: { true }
        )

        // Key-down prewarm starts the cold load; startRecording immediately after must return < 50 ms
        // without waiting for `.load` AND without sending a duplicate `.load`.
        service.prepare(.local(id: "parakeet-ultra"), language: "en")
        let clock = ContinuousClock()
        let start = clock.now
        let session = try await service.startRecording(RecordingOptions(language: "en", model: .local(id: "parakeet-ultra")))
        let startElapsed = clock.now - start

        #expect(startElapsed < .milliseconds(50), "startRecording took \(startElapsed) while model was cold-loading")
        #expect(engine1.started.withLock { $0 })
        #expect(session.isModelLoading == true)
        #expect(local.hasInFlightLoad("parakeet-ultra") == true)

        // Wait until the single `.load` request reaches the runtime (still blocked on `loadGate`).
        #expect(await waitUntil { loadEntered.withLock { $0 } })
        #expect(transport.commands.withLock { $0.filter { $0 == .load }.count } == 1)

        // Observe modelLoadingUpdates across stop() -> transcribe().
        let observedLoading = Mutex<[Bool]>([])
        let observeTask = Task {
            for await loading in session.modelLoadingUpdates {
                observedLoading.withLock { $0.append(loading) }
            }
        }

        // Record audio while the model is still cold-loading!
        let recorded: [Float] = (0..<4_000).map { Float($0) / 4_000.0 * 0.5 + 0.1 }
        engine1.emit(recorded)

        // User stops speaking while the model is still loading; transcribe() waits cleanly for the load.
        let transcriptTask = Task { try await session.finish() }
        #expect(await waitUntil { engine1.stopped.withLock { $0 } })
        #expect(await residency.isHeld(.speech))
        #expect(session.isModelLoading == true)

        // Release the cold model load -> buffered audio transcribes immediately!
        loadGate.open()
        let transcript = try await transcriptTask.value
        await observeTask.value

        #expect(transcript == "chunk-1(4000)")
        #expect(await speechRuntime.receivedSamples == [recorded])
        #expect(transport.commands.withLock { $0.filter { $0 == .load }.count } == 1)
        #expect(session.isModelLoading == false)
        #expect(local.isModelWarm("parakeet-ultra") == true)
        let transitions = observedLoading.withLock { $0 }
        #expect(transitions.first == true)
        #expect(transitions.last == false)

        // Second recording while warm reports isModelLoading == false and sends zero extra `.load` requests.
        service.prepare(.local(id: "parakeet-ultra"), language: "en")
        let session2 = try await service.startRecording(RecordingOptions(language: "en", model: .local(id: "parakeet-ultra")))
        #expect(session2.isModelLoading == false)
        engine2.emit([Float](repeating: 0.2, count: 3_500))
        #expect(try await session2.finish() == "chunk-2(3500)")
        #expect(transport.commands.withLock { $0.filter { $0 == .load }.count } == 1)
    }

    @Test func duplicatePrewarmCallsCoalesceIntoSingleLoadRequestAndReloadAfterUnload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frog-prewarm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = ModelFolder(root: root)
        try installLocalSpeechModel("parakeet-ultra", in: folder)

        let loadGate = AsyncGate()
        let loadEntered = Mutex(0)
        let speechRuntime = GatedSpeechRuntime(loadGate: loadGate) {
            loadEntered.withLock { $0 += 1 }
        }
        let responder = InferenceResponder(speech: speechRuntime)
        let transport = CountingTransport(responder)
        let client = InferenceClient(timeout: .seconds(5)) { transport }
        let residency = ResidencyScheduler(languageDelay: 120, speechDelay: 120) { kinds in
            _ = try? await client.unload(kinds)
        }
        let local = LocalInference(client: client, folder: folder, residency: residency)

        // Fire 5 concurrent prewarm calls for the same model ID.
        for _ in 0..<5 {
            local.prewarm("parakeet-ultra")
        }
        #expect(local.hasInFlightLoad("parakeet-ultra") == true)
        #expect(await waitUntil { loadEntered.withLock { $0 } == 1 })
        try? await Task.sleep(for: .milliseconds(25))
        #expect(transport.commands.withLock { $0.filter { $0 == .load }.count } == 1)

        // Release and await prewarm completion.
        loadGate.open()
        await local.waitForPrewarm("parakeet-ultra")
        #expect(local.isModelWarm("parakeet-ultra") == true)
        #expect(local.hasInFlightLoad("parakeet-ultra") == false)
        #expect(await speechRuntime.loadCalls == 1)

        // Another prewarm while still warm and resident must skip redundant `.load`.
        local.prewarm("parakeet-ultra")
        await local.waitForPrewarm("parakeet-ultra")
        #expect(transport.commands.withLock { $0.filter { $0 == .load }.count } == 1)

        // Unloading clears warm state so a subsequent prewarm reloads.
        await local.unload([.speech])
        await residency.unloadNow([.speech])
        #expect(local.isModelWarm("parakeet-ultra") == false)

        loadGate.reset()
        local.prewarm("parakeet-ultra")
        #expect(await waitUntil { loadEntered.withLock { $0 } == 2 })
        loadGate.open()
        await local.waitForPrewarm("parakeet-ultra")
        #expect(transport.commands.withLock { $0.filter { $0 == .load }.count } == 2)
        #expect(local.isModelWarm("parakeet-ultra") == true)
    }

    @Test func windowedTranscriberSplitsAtSilenceMidpointEmitsPartialsAndPreservesEverySample() async throws {
        let received = Mutex<[[Float]]>([])
        let windowed = WindowedTranscriber(
            windowSize: 3_000,
            tailMargin: 100,
            minChunkSamples: 800,
            silenceSamples: 100,
            frameSamples: 20
        ) { chunk in
            let idx = received.withLock { list -> Int in
                list.append(chunk)
                return list.count
            }
            return "s\(idx)(\(chunk.count))"
        }

        // Construct tagged audio with two clear pauses:
        // [0..<800] speech, [800..<900] silence (midpoint 850),
        // [900..<1700] speech, [1700..<1820] silence (relative to 850: pause begins at 850; when 50-sample callbacks
        // reach abs 1800 / rel 950, 100 samples of silence have accumulated -> midpoint 900 => abs 1750),
        // [1820..<2100] trailing speech (tail from abs 1750 = 350).
        var audio: [Float] = []
        for i in 0..<2_100 {
            let silent = (800..<900).contains(i) || (1_700..<1_820).contains(i)
            audio.append(silent ? 0.0 : 0.2 + Float(i) * 1e-5)
        }

        // Feed in small 50-sample callbacks like a live microphone.
        var offset = 0
        while offset < 900 {
            let end = min(900, offset + 50)
            windowed.append(Array(audio[offset..<end]))
            offset = end
        }
        var iterator = windowed.partials.makeAsyncIterator()
        let firstPartial = await iterator.next()
        #expect(firstPartial == "s1(850)")

        while offset < 1_850 {
            let end = min(1_850, offset + 50)
            windowed.append(Array(audio[offset..<end]))
            offset = end
        }
        let secondPartial = await iterator.next()
        #expect(secondPartial == "s1(850) s2(900)")

        windowed.append(Array(audio[1_850..<2_100]))
        let final = try await windowed.transcript(of: audio)
        #expect(final == "s1(850) s2(900) s3(350)")

        // Exact zero-drop, zero-duplication sample verification!
        let chunks = received.withLock { $0 }
        #expect(chunks.map(\.count) == [850, 900, 350])
        #expect(chunks.flatMap { $0 } == audio)
    }

    @Test func windowedTranscriberFallsBackToMaxWindowOnContinuousSpeechWithoutPauses() async throws {
        let received = Mutex<[[Float]]>([])
        let windowed = WindowedTranscriber(
            windowSize: 600,
            tailMargin: 60,
            minChunkSamples: 200,
            silenceSamples: 40,
            frameSamples: 10
        ) { chunk in
            let idx = received.withLock { list -> Int in
                list.append(chunk)
                return list.count
            }
            return "c\(idx)(\(chunk.count))"
        }

        // Continuous loud speech with only brief 20-sample dips (< silenceSamples = 40), which must NOT split early.
        var audio: [Float] = []
        for i in 0..<1_400 {
            let briefDip = (250..<270).contains(i) || (900..<920).contains(i)
            audio.append(briefDip ? 0.0 : 0.25 + Float(i) * 1e-5)
        }

        windowed.append(Array(audio[0..<660]))
        var iterator = windowed.partials.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first == "c1(600)")

        windowed.append(Array(audio[660..<1_400]))
        let final = try await windowed.transcript(of: audio)
        #expect(final == "c1(600) c2(600) c3(200)")

        let chunks = received.withLock { $0 }
        #expect(chunks.map(\.count) == [600, 600, 200])
        #expect(chunks.flatMap { $0 } == audio)
    }

    @Test func windowedTranscriberBuffersDuringSlowColdLoadEmitsPartialAndDrainsNextChunk() async throws {
        let coldGate = AsyncGate()
        let secondGate = AsyncGate()
        let firstStarted = Mutex(false)
        let secondStarted = Mutex(false)
        let received = Mutex<[[Float]]>([])

        let windowed = WindowedTranscriber(
            windowSize: 3_000,
            tailMargin: 100,
            minChunkSamples: 400,
            silenceSamples: 60,
            frameSamples: 15,
            isInitiallyLoading: true,
            waitForLoad: { await coldGate.wait() }
        ) { chunk in
            let idx = received.withLock { list -> Int in
                list.append(chunk)
                return list.count
            }
            if idx == 1 {
                firstStarted.withLock { $0 = true }
                await coldGate.wait()
            } else if idx == 2 {
                secondStarted.withLock { $0 = true }
                await secondGate.wait()
            }
            return "b\(idx)(\(chunk.count))"
        }

        #expect(windowed.isModelLoading == true)

        // Segment 1: [0..<400] speech + [400..<460] silence (midpoint 430)
        // Segment 2: [460..<860] speech + [860..<920] silence (relative to 430: [430..<490], midpoint 460 => abs 890)
        // Segment 3: [920..<1100] trailing speech (tail = 210)
        var audio: [Float] = []
        for i in 0..<1_100 {
            let silent = (400..<460).contains(i) || (860..<920).contains(i)
            audio.append(silent ? 0.0 : 0.3 + Float(i) * 1e-5)
        }

        // Feed segment 1 -> triggers background chunk 1 while model is cold-loading!
        windowed.append(Array(audio[0..<460]))
        #expect(await waitUntil { firstStarted.withLock { $0 } })

        // Keep speaking (segments 2 & 3) while chunk 1 is still waiting on cold model load!
        windowed.append(Array(audio[460..<1_100]))
        #expect(received.withLock { $0.count } == 1)

        // Release cold load -> chunk 1 finishes & emits partial immediately, and chunk 2 starts draining automatically!
        var iterator = windowed.partials.makeAsyncIterator()
        coldGate.open()

        let partial1 = await iterator.next()
        #expect(partial1 == "b1(430)")
        #expect(await waitUntil { secondStarted.withLock { $0 } })
        #expect(windowed.isModelLoading == false)

        secondGate.open()
        let partial2 = await iterator.next()
        #expect(partial2 == "b1(430) b2(460)")

        let final = try await windowed.transcript(of: audio)
        #expect(final == "b1(430) b2(460) b3(210)")
        #expect(received.withLock { $0 }.flatMap { $0 } == audio)
    }

    @Test func inferenceClientTranscribeUsesGenerousTimeoutBeyondShortClientTimeout() async throws {
        final class SlowTranscribeTransport: InferenceTransport {
            var isConnected: Bool { true }
            func send(_ request: InferenceRequest) async throws -> InferenceReply {
                if request.command == .transcribe {
                    try? await Task.sleep(for: .milliseconds(150))
                    return InferenceReply(transcript: "finished after cold load")
                }
                return InferenceReply()
            }
            func close() {}
        }

        // Client's short default timeout (40 ms) is much shorter than the 150 ms transcribe,
        // but transcribe()'s own generous default timeout (240 s) lets it wait cleanly without timing out.
        let client = InferenceClient(timeout: .milliseconds(40)) { SlowTranscribeTransport() }
        let spec = ModelSpec(id: "parakeet-ultra", name: "Parakeet", kind: .speech, runtime: .parakeet, path: "/tmp/p")
        let result = try await client.transcribe([0.1, 0.2, 0.3], language: "en", model: spec)
        #expect(result == "finished after cold load")
    }
}
