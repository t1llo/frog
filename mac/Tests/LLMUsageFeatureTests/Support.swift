import Foundation
import FrogCore
import FrogStorage
@testable import LLMUsageFeature

/// A new empty folder under the temporary directory; the caller removes it.
func fixtureDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("llm-usage-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

/// One JSON line, as the logs write them.
func jsonLine(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: .sortedKeys) + Data([10])
}

func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

func append(_ data: Data, to file: URL) throws {
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
    try handle.close()
}

extension UsageRecordCollector {
    /// Everything collected, as records, by key.
    var tokenRecords: [String: TokenRecord] { records.compactMapValues(TokenRecord.init) }
}

/// A clock a test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var now: Date { lock.withLock { current } }
    func set(_ date: Date) { lock.withLock { current = date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// Thread-safe counter for tests.
final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

/// Recorded HTTP answers for tests; never touches the network.
final class FakeUsageHTTP: UsageHTTP, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (URLRequest) throws -> (Data, Int, [String: String])
    private var recorded: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int, [String: String])) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let (data, status, headers) = try handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return (data, response)
    }
}

/// Builds an isolated `FeatureContext` backed by an in-memory `StorageProvider` and `MemorySettingsPersistence`.
@MainActor
func makeTestContext(storage: StorageProvider = .inMemory(),
                     settingsJSON: Data? = nil) -> (context: FeatureContext, actions: ActionRegistry, settings: SettingsStore) {
    let services = Services()
    services.register(StorageProvider.self, storage)
    let actions = ActionRegistry()
    let persistence = MemorySettingsPersistence(settingsJSON)
    let settings = SettingsStore(persistence: persistence, debounce: .milliseconds(10))
    let context = FeatureContext(id: LLMUsageFeature.info.id, services: services, actions: actions, settingsStore: settings)
    return (context, actions, settings)
}

/// Waits up to `timeout` for a main-actor condition to become true.
@MainActor
func waitUntil(timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}
