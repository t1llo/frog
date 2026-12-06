import Foundation

/// One recorded moment of the graph. A missing reading stays a gap.
struct HistorySample: Equatable, Sendable {
    let time: Date
    let cpu: Double?
    let gpu: Double?
    var memory: Double? = nil
}

/// The graph's recent readings, oldest first, in a fixed ring: appending is constant time and nothing grows
/// past `capacity` or older than `window`.
struct HistoryBuffer: Sendable {
    /// The stretch of time the graph covers.
    static let window: TimeInterval = 600
    static let capacity = 600
    /// Samples further apart than this were not recorded back to back; the line breaks there.
    static let pause: TimeInterval = 30

    private var storage: [HistorySample?]
    private var head = 0
    private(set) var count = 0
    let capacity: Int
    let window: TimeInterval

    init(capacity: Int = HistoryBuffer.capacity, window: TimeInterval = HistoryBuffer.window) {
        self.capacity = max(1, capacity)
        self.window = window
        storage = Array(repeating: nil, count: self.capacity)
    }

    var isEmpty: Bool { count == 0 }
    var first: HistorySample? { count > 0 ? storage[head] : nil }
    var last: HistorySample? { count > 0 ? storage[(head + count - 1) % capacity] : nil }

    /// Adds a sample. Samples older than the window go, and so do any at or after `sample.time`: a clock set back
    /// must not leave samples ahead of the newest one.
    mutating func append(_ sample: HistorySample) {
        while let last, last.time >= sample.time { removeLast() }
        let oldest = sample.time.addingTimeInterval(-window)
        while let first, first.time < oldest { removeFirst() }
        if count == capacity { removeFirst() }
        storage[(head + count) % capacity] = sample
        count += 1
    }

    mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        head = 0
        count = 0
    }

    /// Oldest first.
    var samples: [HistorySample] {
        (0..<count).compactMap { storage[(head + $0) % capacity] }
    }

    private mutating func removeFirst() {
        storage[head] = nil
        head = (head + 1) % capacity
        count -= 1
    }

    private mutating func removeLast() {
        storage[(head + count - 1) % capacity] = nil
        count -= 1
    }
}

/// A stretch of consecutive readings; the line breaks where one is missing or recording paused.
struct HistoryRun: Identifiable, Equatable {
    struct Point: Identifiable, Equatable {
        let time: Date
        /// Seconds from the newest sample, zero or less.
        let offset: Double
        let value: Double
        var id: Date { time }
    }
    let id: Int
    var points: [Point]

    static func runs(_ history: [HistorySample], pause: TimeInterval = HistoryBuffer.pause,
                     value: (HistorySample) -> Double?) -> [HistoryRun] {
        guard let end = history.last?.time else { return [] }
        var runs: [HistoryRun] = []
        var previous: Date?
        for sample in history {
            guard let reading = value(sample), reading.isFinite else { previous = nil; continue }
            let point = Point(time: sample.time, offset: sample.time.timeIntervalSince(end), value: min(1, max(0, reading)))
            if let previous, sample.time.timeIntervalSince(previous) <= pause {
                runs[runs.count - 1].points.append(point)
            } else {
                runs.append(.init(id: runs.count, points: [point]))
            }
            previous = sample.time
        }
        return runs
    }

    /// Averages neighbouring points of every run down to about `maxPoints` in all. Chunks are counted back from each
    /// run's newest point, which stays exact, so a new sample scrolls the line instead of regrouping every chunk.
    static func thinned(_ runs: [HistoryRun], maxPoints: Int) -> [HistoryRun] {
        let total = runs.reduce(0) { $0 + $1.points.count }
        guard total > maxPoints, maxPoints > 0 else { return runs }
        let step = Int((Double(total) / Double(maxPoints)).rounded(.up))
        return runs.map { run in
            var run = run
            let points = run.points
            guard let newest = points.last else { return run }
            var thinned = [newest]
            var end = points.count - 1
            while end > 0 {
                let chunk = points[max(0, end - step)..<end]
                let count = Double(chunk.count)
                thinned.append(Point(time: chunk[chunk.startIndex + chunk.count / 2].time,
                                     offset: chunk.reduce(0) { $0 + $1.offset } / count,
                                     value: chunk.reduce(0) { $0 + $1.value } / count))
                end -= step
            }
            run.points = thinned.reversed()
            return run
        }
    }
}
