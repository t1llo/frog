import Darwin
import Foundation
import Testing
@testable import FrogSensors

/// What the live reader costs, so a menu bar meter at a 1–2 s interval keeps Frog's idle CPU near zero.
struct SamplerCostTests {
    private func cpuTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private func cost(_ kinds: SensorKinds, runs: Int = 40) -> Double {
        let reader = LiveSensorReader()
        _ = reader.read(kinds, reset: true)
        let start = cpuTime()
        for _ in 0..<runs { _ = reader.read(kinds, reset: false) }
        return (cpuTime() - start) / Double(runs)
    }

    @Test func aMenuBarMeterReadingIsCheap() {
        let perSample = cost(.load)
        // At a 1 s interval this is under 0.5% of one core; in practice it is far less.
        #expect(perSample < 0.005, "CPU, GPU and memory took \(perSample * 1000) ms of CPU per sample")
        print("Sampler cost, menu bar meter: \(String(format: "%.3f", perSample * 1000)) ms CPU per sample")
    }

    @Test func aFullOverviewReadingIsCheap() {
        let perSample = cost(.all)
        #expect(perSample < 0.02, "Every kind took \(perSample * 1000) ms of CPU per sample")
        print("Sampler cost, full overview: \(String(format: "%.3f", perSample * 1000)) ms CPU per sample")
    }

    @Test func liveReadingsAreSane() async throws {
        let reader = LiveSensorReader()
        _ = reader.read(.all, reset: true)
        try await Task.sleep(for: .milliseconds(600))
        let snapshot = reader.read(.all, reset: false)
        let cpu = try #require(snapshot.cpu.value)
        #expect((0...1).contains(cpu))
        #expect(snapshot.cores.count == ProcessInfo.processInfo.activeProcessorCount || snapshot.cores.count >= 1)
        #expect(snapshot.cores.allSatisfy { (0...1).contains($0) })
        let memory = try #require(snapshot.memory)
        #expect(memory.used > 0 && memory.used <= memory.total)
        #expect(memory.total == Int64(ProcessInfo.processInfo.physicalMemory))
        #expect(snapshot.storage.map { $0.total > 0 } == true)
        #expect(snapshot.network.map { $0.received >= 0 && $0.sent >= 0 } ?? true)
        if case .value(let gpu) = snapshot.gpu { #expect((0...1).contains(gpu)) }
        #expect(snapshot.power != nil)
    }
}
