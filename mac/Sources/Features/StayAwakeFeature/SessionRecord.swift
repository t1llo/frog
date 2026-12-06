public import Foundation
public import FrogPower
import Synchronization

/// A running session as written to disk, so a session that Frog did not end (a crash, a force quit) can be picked up
/// again at the next launch. macOS releases a crashed process's assertions by itself; this brings them back for the
/// time the person asked for.
public struct SessionRecord: Codable, Equatable, Sendable {
    public var startedAt: Date
    public var deadline: Date?
    public var owner: ProcessIdentity
    /// When the Mac started, in seconds since 1970. A session never outlives a restart of the Mac.
    public var boot: Int64?

    public init(startedAt: Date, deadline: Date?, owner: ProcessIdentity, boot: Int64?) {
        self.startedAt = startedAt
        self.deadline = deadline
        self.owner = owner
        self.boot = boot
    }

    public enum Verdict: Equatable, Sendable {
        /// Resume it: Frog ended without stopping it, on this boot, and its time is not up.
        case resume
        /// Another copy of Frog that still runs owns it; leave its record alone.
        case foreign
        /// A leftover: remove it.
        case discard
    }

    public func verdict(now: Date, boot currentBoot: Int64?, current: ProcessIdentity) -> Verdict {
        if owner.pid != current.pid, owner.runsElsewhere { return .foreign }
        guard owner != current, let boot, boot == currentBoot else { return .discard }
        if let deadline, deadline <= now { return .discard }
        return .resume
    }
}

/// Where the session record lives. Writes are queued in order off the main actor.
public protocol SessionRecordStore: Sendable {
    /// Writes `record`, or removes it with nil.
    func save(_ record: SessionRecord?)
    /// What was saved, after every earlier `save` has landed.
    func load() async -> SessionRecord?
    /// Removes the record before returning, after every earlier `save`. For quitting, when nothing queued would run.
    func removeNow()
}

public final class FileSessionRecordStore: SessionRecordStore {
    public let url: URL
    private let queue = DispatchQueue(label: "xyz.beffa.frog.stay-awake.record", qos: .utility)

    public init(url: URL) { self.url = url }

    public func save(_ record: SessionRecord?) {
        let url = url
        queue.async { Self.write(record, to: url) }
    }

    public func removeNow() {
        let url = url
        queue.sync { Self.write(nil, to: url) }
    }

    private static func write(_ record: SessionRecord?, to url: URL) {
        do {
            if let record {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(record).write(to: url, options: .atomic)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            // Worst case a crashed session is not resumed, or a stopped one is resumed within its time.
        }
    }

    public func load() async -> SessionRecord? {
        let url = url
        return await withCheckedContinuation { continuation in
            queue.async {
                let record = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SessionRecord.self, from: $0) }
                continuation.resume(returning: record)
            }
        }
    }
}

public final class MemorySessionRecordStore: SessionRecordStore {
    private let stored: Mutex<SessionRecord?>

    public init(_ record: SessionRecord? = nil) { stored = Mutex(record) }

    public var record: SessionRecord? { stored.withLock { $0 } }
    public func save(_ record: SessionRecord?) { stored.withLock { $0 = record } }
    public func load() async -> SessionRecord? { stored.withLock { $0 } }
    public func removeNow() { save(nil) }
}
