import CryptoKit
import Foundation
import FrogCore
import Synchronization
import Testing
@testable import FrogIntelligence

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private struct StubSystemBackend: SystemLanguageBackend {
    var result: ModelAvailability = .available
    func availability() -> ModelAvailability { result }
    func stream(_ messages: [ChatMessage], instructions: String, options: GenerationOptions) -> AsyncThrowingStream<LanguageModelEvent, any Error> {
        AsyncThrowingStream { $0.yield(.text("ok")); $0.finish() }
    }
    func prewarm() {}
}

private final class ScriptedDownloadTransport: DownloadTransport {
    private let filesHandler: @Sendable (String) async throws -> [RemoteFile]
    private let fetchHandler: @Sendable (String, String, Int64) async throws -> DownloadResponse

    init(files: @escaping @Sendable (String) async throws -> [RemoteFile],
         fetch: @escaping @Sendable (String, String, Int64) async throws -> DownloadResponse) {
        self.filesHandler = files
        self.fetchHandler = fetch
    }

    func files(in repository: String) async throws -> [RemoteFile] { try await filesHandler(repository) }
    func fetch(repository: String, path: String, from offset: Int64) async throws -> DownloadResponse {
        try await fetchHandler(repository, path, offset)
    }
}

private final class StubHTTP: HTTPTransport {
    let dataHandler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    init(data: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) { self.dataHandler = data }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await dataHandler(request) }
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        throw URLError(.unsupportedURL)
    }
}

private final class CountingTransport: InferenceTransport {
    let responder: InferenceResponder
    let unloadedKinds = Mutex<[[ModelSpec.Kind]?]>([])
    private let connected = Mutex(true)

    init(_ responder: InferenceResponder) { self.responder = responder }
    var isConnected: Bool { connected.withLock { $0 } }

    func send(_ request: InferenceRequest) async throws -> InferenceReply {
        if request.command == .unload { unloadedKinds.withLock { $0.append(request.kinds) } }
        return await responder.reply(to: request)
    }
    func close() { connected.withLock { $0 = false } }
}

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("frog-mgr-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func mlxFixture() -> ([RemoteFile], [String: Data]) {
    let config = Data(#"{"model_type":"qwen"}"#.utf8)
    let tokenizer = Data(#"{"version":"1.0"}"#.utf8)
    let tokConfig = Data(#"{"bos_token":"<s>"}"#.utf8)
    let weights = Data((0..<128).map { UInt8($0) })
    let files = [
        RemoteFile(path: "config.json", size: Int64(config.count)),
        RemoteFile(path: "tokenizer.json", size: Int64(tokenizer.count)),
        RemoteFile(path: "tokenizer_config.json", size: Int64(tokConfig.count)),
        RemoteFile(path: "model.safetensors", size: Int64(weights.count), sha256: sha256Hex(weights)),
    ]
    let payloads = [
        "config.json": config,
        "tokenizer.json": tokenizer,
        "tokenizer_config.json": tokConfig,
        "model.safetensors": weights,
    ]
    return (files, payloads)
}

@MainActor
struct ModelManagerTests {
    private func makeManager(root: URL,
                             downloads: any DownloadTransport,
                             http: any HTTPTransport = StubHTTP(data: { _ in (Data(), HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }),
                             credentials: any CredentialStore = InMemoryCredentialStore(),
                             responder: InferenceResponder = InferenceResponder(),
                             system: any SystemLanguageBackend = StubSystemBackend(),
                             initialSettings: ModelsSettings? = nil) -> (ModelManager, CountingTransport, SettingsStore) {
        let persistence = MemorySettingsPersistence()
        let store = SettingsStore(persistence: persistence)
        let box = store.box(for: ModelsSettings.id, ModelsSettings.self)
        if let initialSettings { box.value = initialSettings }
        let state = IntelligenceState(box.value)
        let transport = CountingTransport(responder)
        let client = InferenceClient(timeout: .seconds(5)) { transport }
        let residency = ResidencyScheduler(languageDelay: box.value.unloadDelay, speechDelay: box.value.effectiveSpeechUnloadDelay) { kinds in
            _ = try? await client.unload(kinds)
        }
        let folder = ModelFolder(root: root)
        let local = LocalInference(client: client, folder: folder, residency: residency)
        let manager = ModelManager(settings: box, state: state, credentials: credentials, folder: folder,
                                   local: local, downloads: downloads, http: http, system: system,
                                   freeSpace: { _ in 10_000_000_000 },
                                   systemSpeechAvailability: { .available })
        return (manager, transport, store)
    }

    @Test func downloadCheckRepairAndDeleteResetsChoices() async throws {
        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        let (files, payloads) = mlxFixture()
        let transport = ScriptedDownloadTransport(files: { _ in files }, fetch: { _, path, offset in
            let data = payloads[path]!
            let slice = offset > 0 ? data[Int(offset)...] : data[...]
            return DownloadResponse(status: offset > 0 ? 206 : 200, chunks: AsyncThrowingStream { c in
                c.yield(Data(slice))
                c.finish()
            })
        })

        let (manager, _, _) = makeManager(root: root, downloads: transport)
        await manager.waitForInventory()
        let id = "qwen3.5-0.8b"
        #expect(manager.downloadState(id) == .notDownloaded)
        #expect(manager.visibleModels.map(\.id).contains(id))

        manager.download(id)
        await manager.waitForDownload(id)
        await manager.waitForInventory()
        #expect(manager.downloadState(id) == .installed)
        #expect(manager.diskUse[id, default: 0] > 0)
        #expect(manager.languageChoices.contains { $0.source == "On this Mac" && $0.models.contains { $0.ref == .local(id: id) } })

        // Choose it for writing & explain, then verify checkFiles -> damage -> checkFiles -> repair
        manager.setChoice(.local(id: id), for: .writing)
        manager.setChoice(.local(id: id), for: .explain)
        #expect(manager.state.current.writing == .local(id: id))

        let weightsURL = manager.folder.directory(id).appendingPathComponent("model.safetensors")
        try Data(repeating: 0xFF, count: payloads["model.safetensors"]!.count).write(to: weightsURL)
        manager.checkFiles(id)
        for _ in 0..<100 {
            if case .finished = manager.checks[id] { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard case .finished(let check) = manager.checks[id] else {
            Issue.record("Expected finished check")
            return
        }
        #expect(!check.passed)
        #expect(check.damaged == ["model.safetensors"])

        await manager.repair(id)
        await manager.waitForDownload(id)
        await manager.waitForInventory()
        #expect(manager.downloadState(id) == .installed)
        #expect(manager.folder.check(LocalModel.find(id)!).passed)

        // Delete removes files and resets feature choices back to default
        await manager.delete(id)
        #expect(manager.downloadState(id) == .notDownloaded)
        #expect(manager.choice(for: .writing) == nil)
        #expect(manager.choice(for: .explain) == nil)
        #expect(manager.state.current.writing == nil)
        #expect(!FileManager.default.fileExists(atPath: manager.folder.directory(id).path))
    }

    @Test func cancelDownloadRemovesFilesAndEarlyFailureDoesNotMarkUnfinished() async throws {
        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Failure before creating folder/marker (listing fails) does NOT mark unfinished
        let offline = ScriptedDownloadTransport(files: { _ in throw URLError(.notConnectedToInternet) },
                                                fetch: { _, _, _ in throw URLError(.notConnectedToInternet) })
        let (manager1, _, _) = makeManager(root: root, downloads: offline)
        await manager1.waitForInventory()
        manager1.download("qwen3.5-0.8b")
        await manager1.waitForDownload("qwen3.5-0.8b")
        await manager1.waitForInventory()
        #expect(manager1.downloadState("qwen3.5-0.8b") == .notDownloaded)
        #expect(manager1.errors["qwen3.5-0.8b"] != nil)

        // 2. Cancelling an in-progress download removes its folder
        let (files, _) = mlxFixture()
        let started = Mutex(false)
        let slow = ScriptedDownloadTransport(files: { _ in files }, fetch: { _, _, _ in
            started.withLock { $0 = true }
            return DownloadResponse(status: 200, chunks: AsyncThrowingStream { continuation in
                Task {
                    try? await Task.sleep(for: .seconds(10))
                    continuation.finish()
                }
            })
        })
        let root2 = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root2) }
        let (manager2, _, _) = makeManager(root: root2, downloads: slow)
        await manager2.waitForInventory()
        manager2.download("qwen3.5-0.8b")
        for _ in 0..<100 where !started.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        manager2.cancelDownload("qwen3.5-0.8b")
        await manager2.waitForDownload("qwen3.5-0.8b")
        await manager2.waitForInventory()
        #expect(manager2.downloadState("qwen3.5-0.8b") == .notDownloaded)
        #expect(!FileManager.default.fileExists(atPath: manager2.folder.directory("qwen3.5-0.8b").path))
    }

    @Test func providersSaveDeleteTestDiscoverAndResetChoices() async throws {
        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        let http = StubHTTP { req in
            let url = req.url!
            if url.path.hasSuffix("/models") {
                return (Data(#"{"data":[{"id":"m-1","name":"Model One"}]}"#.utf8),
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(#"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#.utf8),
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let creds = InMemoryCredentialStore()
        let emptyDownloads = ScriptedDownloadTransport(files: { _ in [] }, fetch: { _, _, _ in throw URLError(.cancelled) })
        let (manager, _, _) = makeManager(root: root, downloads: emptyDownloads, http: http, credentials: creds)
        await manager.waitForInventory()

        let provider = ProviderConfiguration(kind: .openAI)
        try manager.save(provider, key: "sk-secret")
        #expect(manager.providers.count == 1)
        #expect(manager.hasKey(provider.id))
        #expect(manager.languageChoices.contains { $0.source == "OpenAI" })
        #expect(manager.speechChoices.contains { $0.source == "OpenAI" })

        // Saving with nil key keeps the saved key; empty key deletes it
        try manager.save(provider, key: nil)
        #expect(manager.hasKey(provider.id))

        let testResult = try await manager.test(provider, key: nil)
        #expect(testResult.contains("Connected"))

        let discovered = try await manager.discoverModels(provider, key: nil)
        #expect(discovered.map(\.id) == ["m-1"])

        manager.setChoice(.provider(id: provider.id, model: "gpt-6-luna"), for: .writing)
        manager.setDictationModel(.provider(id: provider.id, model: "whisper-1"))
        try manager.delete(provider: provider.id)
        #expect(manager.providers.isEmpty)
        #expect(!manager.hasKey(provider.id))
        #expect(manager.choice(for: .writing) == nil)
        #expect(manager.settings.value.dictation == nil)

        // Unload delays clamp and propagate
        manager.setUnloadDelay(999_999)
        #expect(manager.settings.value.unloadDelay == 28_800)
        manager.setSpeechUnloadDelay(-5)
        #expect(manager.settings.value.speechUnloadDelay == ModelsSettings.keepLoaded)

        await manager.refreshSystemAvailability()
        #expect(manager.systemLanguage == .available)
        #expect(manager.systemSpeech == .available)
    }

    @Test func testAndDiscoverRespectExplicitEmptyKeyAndHasKeyUsesInMemoryCache() async throws {
        final class CountingCredentialStore: CredentialStore {
            private let inner = InMemoryCredentialStore()
            let readCount = Mutex(0)
            init(_ seed: [UUID: String] = [:]) {
                for (k, v) in seed { try? inner.save(v, for: k) }
            }
            func save(_ key: String, for provider: UUID) throws { try inner.save(key, for: provider) }
            func read(_ provider: UUID) throws -> String? {
                readCount.withLock { $0 += 1 }
                return try inner.read(provider)
            }
            func delete(_ provider: UUID) throws { try inner.delete(provider) }
        }

        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        let seenAuthHeaders = Mutex<[String?]>([])
        let http = StubHTTP { req in
            seenAuthHeaders.withLock { $0.append(req.value(forHTTPHeaderField: "Authorization")) }
            let url = req.url!
            if url.path.hasSuffix("/models") {
                return (Data(#"{"data":[{"id":"m-1","name":"Model One"}]}"#.utf8),
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(#"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#.utf8),
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let preSaved = ProviderConfiguration(kind: .compatible, name: "Custom", endpoint: "http://localhost:8080/v1",
                                             models: [ProviderModel(id: "m-1")])
        let creds = CountingCredentialStore([preSaved.id: "sk-existing"])
        var initial = ModelsSettings()
        initial.providers = [preSaved]
        let emptyDownloads = ScriptedDownloadTransport(files: { _ in [] }, fetch: { _, _, _ in throw URLError(.cancelled) })
        let (manager, _, _) = makeManager(root: root, downloads: emptyDownloads, http: http,
                                          credentials: creds, initialSettings: initial)
        await manager.waitForKeys()
        await manager.waitForInventory()

        // hasKey must use the cached providersWithKeys set with ZERO additional Keychain reads.
        let readsAfterInit = creds.readCount.withLock { $0 }
        #expect(manager.hasKey(preSaved.id) == true)
        #expect(manager.hasKey(UUID()) == false)
        #expect(creds.readCount.withLock { $0 } == readsAfterInit)

        // Passing empty/whitespace key to test() and discoverModels() must NOT fall back to the saved Keychain key.
        _ = try await manager.test(preSaved, key: "")
        _ = try await manager.discoverModels(preSaved, key: "   ")
        #expect(seenAuthHeaders.withLock { $0 } == [nil, nil])
        #expect(creds.readCount.withLock { $0 } == readsAfterInit)

        // Passing nil uses the saved key.
        _ = try await manager.test(preSaved, key: nil)
        #expect(seenAuthHeaders.withLock { $0.last } == "Bearer sk-existing")

        // Saving empty key updates cache without Keychain read on hasKey.
        try manager.save(preSaved, key: "")
        let readsAfterClear = creds.readCount.withLock { $0 }
        #expect(manager.hasKey(preSaved.id) == false)
        #expect(creds.readCount.withLock { $0 } == readsAfterClear)
    }

    @Test func deleteRefusesWhileModelIsHeldAndRepairGuardsReentrancy() async throws {
        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        let (files, payloads) = mlxFixture()
        let downloadStarts = Mutex(0)
        let transport = ScriptedDownloadTransport(files: { _ in
            downloadStarts.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(30))
            return files
        }, fetch: { _, path, offset in
            let data = payloads[path]!
            let slice = offset > 0 ? data[Int(offset)...] : data[...]
            return DownloadResponse(status: offset > 0 ? 206 : 200, chunks: AsyncThrowingStream { c in
                c.yield(Data(slice))
                c.finish()
            })
        })

        let (manager, _, _) = makeManager(root: root, downloads: transport)
        await manager.waitForInventory()
        let id = "qwen3.5-0.8b"

        manager.download(id)
        await manager.waitForDownload(id)
        await manager.waitForInventory()
        #expect(manager.downloadState(id) == .installed)

        // Hold the language kind: delete must refuse with a clear error and preserve the files.
        await manager.local.residency.begin(.language)
        await manager.delete(id)
        #expect(manager.downloadState(id) == .installed)
        #expect(manager.errors[id]?.contains("in use") == true)
        #expect(FileManager.default.fileExists(atPath: manager.folder.directory(id).path))

        // Damage weights and verify repair also refuses while held, then guards concurrent reentrancy when released.
        let weightsURL = manager.folder.directory(id).appendingPathComponent("model.safetensors")
        try Data(repeating: 0xFF, count: payloads["model.safetensors"]!.count).write(to: weightsURL)
        manager.checkFiles(id)
        for _ in 0..<100 {
            if case .finished = manager.checks[id] { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        await manager.repair(id)
        #expect(manager.errors[id]?.contains("in use") == true)

        await manager.local.residency.end(.language)
        let startsBeforeRepair = downloadStarts.withLock { $0 }
        async let r1: Void = manager.repair(id)
        async let r2: Void = manager.repair(id)
        _ = await (r1, r2)
        await manager.waitForDownload(id)
        await manager.waitForInventory()
        #expect(downloadStarts.withLock { $0 } == startsBeforeRepair + 1)
        #expect(manager.downloadState(id) == .installed)

        // Once released and idle, delete succeeds.
        await manager.delete(id)
        #expect(manager.downloadState(id) == .notDownloaded)
    }
}
