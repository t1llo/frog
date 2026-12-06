import Foundation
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
