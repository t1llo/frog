import Foundation
import FrogCore
import Testing

/// Times a piece of work in-process and checks it against a budget.
///
/// Budgets are meant for `swift test -c release` (what CI runs): lenient enough for a shared CI runner, tight enough
/// that an accidental O(n²) or a blocking call on the launch path fails. A debug build gets 5× the budget, and
/// `FROG_PERF_BUDGET_SCALE` scales every budget further (for example `2` on a slow machine).
enum Budget {
    static var scale: Double {
        let environment = Double(ProcessInfo.processInfo.environment["FROG_PERF_BUDGET_SCALE"] ?? "") ?? 1
        #if DEBUG
        return environment * 5
        #else
        return environment
        #endif
    }

    /// Runs `body` `iterations` times after `warmup` unmeasured runs, and returns every duration in milliseconds.
    static func durations(iterations: Int, warmup: Int = 1, _ body: () throws -> Void) rethrows -> [Double] {
        let clock = ContinuousClock()
        for _ in 0..<warmup { try body() }
        return try (0..<iterations).map { _ in
            let start = clock.now
            try body()
            return (clock.now - start).milliseconds
        }
    }

    static func durations(iterations: Int, warmup: Int = 1, _ body: () async throws -> Void) async rethrows -> [Double] {
        let clock = ContinuousClock()
        for _ in 0..<warmup { try await body() }
        var result: [Double] = []
        for _ in 0..<iterations {
            let start = clock.now
            try await body()
            result.append((clock.now - start).milliseconds)
        }
        return result
    }

    /// Expects the median of `durations` under `milliseconds` (scaled), and prints the numbers either way.
    static func expect(_ name: String, _ durations: [Double], under milliseconds: Double,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let sorted = durations.sorted()
        let median = sorted[sorted.count / 2]
        let budget = milliseconds * scale
        print(String(format: "perf: %@: median %.3f ms, max %.3f ms, budget %.1f ms", name, median, sorted.last ?? 0, budget))
        #expect(median < budget, "\(name): median \(median) ms is over its budget of \(budget) ms",
                sourceLocation: sourceLocation)
    }
}
