public import os
public import Foundation

/// Signposts around the paths with a budget (docs/rebuild/architecture.md, "Budgets, measured"), visible in
/// Instruments' Points of Interest, and a record of recent durations that the perf tests read.
public enum Perf {
    /// The paths with a budget, in milliseconds.
    public enum Budget {
        public static let launchToMenuBar: Double = 300
        public static let shortcutToPanel: Double = 50
        public static let commandBarKeystroke: Double = 16
        public static let dictationStopToText: Double = 500
    }

    public static let signposter = OSSignposter(subsystem: Log.subsystem, category: .pointsOfInterest)

    /// The process start, read from the kernel, so launch time includes everything before `main`.
    public static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    /// Maximum number of samples kept in memory per metric key so long-running sessions never grow unbounded.
    public static let maxSamplesPerKey = 256

    private static let records = Mutex<[String: [Double]]>([:])

    /// Times `body`, emits a signpost interval, and records the duration under `name`.
    @discardableResult
    public static func measure<T>(_ name: String, isolation: isolated (any Actor)? = #isolation,
                                  _ body: () async throws -> T) async rethrows -> T {
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("measure", id: id, "\(name, privacy: .public)")
        let clock = ContinuousClock(), start = clock.now
        defer {
            signposter.endInterval("measure", state)
            record(name, milliseconds: (clock.now - start).milliseconds)
        }
        return try await body()
    }

    public static func measureSync<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("measure", id: id, "\(name, privacy: .public)")
        let clock = ContinuousClock(), start = clock.now
        defer {
            signposter.endInterval("measure", state)
            record(name, milliseconds: (clock.now - start).milliseconds)
        }
        return try body()
    }

    /// Marks a moment, such as the menu bar item appearing.
    public static func event(_ name: StaticString) {
        signposter.emitEvent(name)
    }

    public static func record(_ name: String, milliseconds: Double) {
        records.withLock { store in
            var samples = store[name, default: []]
            if samples.count >= maxSamplesPerKey {
                samples.removeFirst(samples.count - maxSamplesPerKey + 1)
            }
            samples.append(milliseconds)
            store[name] = samples
        }
    }

    public static func durations(_ name: String) -> [Double] {
        records.withLock { $0[name] ?? [] }
    }

    public static func reset() {
        records.withLock { $0.removeAll() }
    }
}

import Synchronization

extension Duration {
    public var milliseconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}
