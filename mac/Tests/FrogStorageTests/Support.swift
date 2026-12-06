import Foundation
import Testing
@testable import FrogStorage

/// A fresh folder in the temporary directory, removed when the test ends.
final class TemporaryDirectory: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("frog-storage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func files(in folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(folder).path)
    }
}

/// A clock that tests move by hand.
final class TestClock: Sendable {
    private let value: Mutex<Date>
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { value = Mutex(start) }
    var now: Date { value.withLock { $0 } }
    func advance(by seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

import Synchronization

func text(_ string: String, at date: Date = Date(timeIntervalSince1970: 1_800_000_000), source: ClipboardSource? = nil,
          types: [String] = ["public.utf8-plain-text"]) -> ClipboardItem {
    ClipboardItem(kind: .text, text: string, source: source, pasteboardTypes: types, date: date)
}

/// Waits for `body` at most `seconds`, failing the test instead of hanging it.
func withTimeout<T: Sendable>(_ seconds: Double = 5, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw TimeoutError()
        }
        let value = try await group.next()!
        group.cancelAll()
        return value
    }
}

struct TimeoutError: Error {}
