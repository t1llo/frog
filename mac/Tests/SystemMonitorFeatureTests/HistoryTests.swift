import Foundation
import SwiftUI
import Testing
@testable import SystemMonitorFeature

struct HistoryTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1000)
    private func sample(_ seconds: Double, _ cpu: Double? = 0.4) -> HistorySample {
        HistorySample(time: start.addingTimeInterval(seconds), cpu: cpu, gpu: nil)
    }

    @Test func coversOnlyTheWindowAndKeepsOrder() {
        var buffer = HistoryBuffer()
        for minute in 0...30 { buffer.append(sample(Double(minute) * 60)) }
        let samples = buffer.samples
        #expect(samples.count == Int(HistoryBuffer.window / 60) + 1)
        #expect(samples.last!.time.timeIntervalSince(samples.first!.time) == HistoryBuffer.window)
        #expect(samples.map(\.time) == samples.map(\.time).sorted())
    }

    @Test func isBoundedByItsCapacity() {
        var buffer = HistoryBuffer(capacity: 5, window: 10_000)
        for second in 0..<12 { buffer.append(sample(Double(second))) }
        #expect(buffer.count == 5)
        #expect(buffer.samples.map { $0.time.timeIntervalSince(start) } == [7, 8, 9, 10, 11])
        #expect(buffer.first?.time == start.addingTimeInterval(7))
        #expect(buffer.last?.time == start.addingTimeInterval(11))
        var big = HistoryBuffer()
        for second in 0..<(HistoryBuffer.capacity + 50) { big.append(sample(Double(second) * 0.01)) }
        #expect(big.count == HistoryBuffer.capacity)
    }

    @Test func aClockSetBackLeavesNoSampleAheadOfTheNewest() {
        var buffer = HistoryBuffer()
        for second in 0..<10 { buffer.append(sample(Double(second) * 2)) }
        buffer.append(sample(7))
        #expect(buffer.samples.map { $0.time.timeIntervalSince(start) } == [0, 2, 4, 6, 7])
        buffer.append(sample(-3600))
        #expect(buffer.count == 1)
        buffer.removeAll()
        #expect(buffer.isEmpty && buffer.samples.isEmpty && buffer.last == nil)
    }

    @Test func theLineBreaksAtMissingReadingsAndPauses() {
        let history = [(0.0, 0.1), (5, 0.2), (10, nil), (15, 1.4), (20, 0.3), (120, 0.5), (125, 0.6)].map { sample($0.0, $0.1) }
        let runs = HistoryRun.runs(history, pause: 30, value: \.cpu)
        #expect(runs.map { $0.points.map(\.value) } == [[0.1, 0.2], [1, 0.3], [0.5, 0.6]])
        #expect(runs.map { $0.points.map(\.offset) } == [[-125, -120], [-110, -105], [-5, 0]])
        #expect(HistoryRun.runs(history, pause: 30, value: \.gpu).isEmpty)
        #expect(HistoryRun.runs([], value: \.cpu).isEmpty)
    }

    @Test func thinningKeepsTheNewestPointExactAndBoundsTheCount() {
        let history = (0..<600).map { sample(Double($0), Double($0 % 10) / 10) }
        let runs = HistoryRun.runs(history, value: \.cpu)
        let thinned = HistoryRun.thinned(runs, maxPoints: 90)
        let count = thinned.reduce(0) { $0 + $1.points.count }
        #expect(count <= 91)
        #expect(thinned.last?.points.last == runs.last?.points.last)
        #expect(thinned[0].points.map(\.offset) == thinned[0].points.map(\.offset).sorted())
        #expect(HistoryRun.thinned(runs, maxPoints: 1000) == runs)
    }

    @Test func chipAlignmentKeepsAwayFromPointer() {
        #expect(MonitorChart.chipAlignment(pointerAt: 0.2) == .topTrailing)
        #expect(MonitorChart.chipAlignment(pointerAt: 0.5) == .topTrailing)
        #expect(MonitorChart.chipAlignment(pointerAt: 0.8) == .topLeading)
    }
}
