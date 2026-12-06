import Foundation
import Testing
@testable import FrogSensors

struct CPUMathTests {
    @Test func usesTheIntervalsBusyShareAcrossCoresNotTheLifetimeAverage() throws {
        let before: [CPUTicks] = [.init(user: 100, system: 50, idle: 800, nice: 50), .init(user: 0, system: 0, idle: 1000, nice: 0)]
        let after: [CPUTicks] = [.init(user: 125, system: 60, idle: 850, nice: 65), .init(user: 10, system: 10, idle: 1080, nice: 0)]
        let load = try #require(CPUDelta.load(previous: before, current: after, elapsed: 2))
        #expect(load.total == 0.35)
        #expect(load.cores == [0.5, 0.2])
        #expect(CPUDelta.load(previous: before, current: after, elapsed: 120) == nil)
        #expect(CPUDelta.load(previous: before, current: after, elapsed: 0) == nil)
        #expect(CPUDelta.load(previous: before, current: after, elapsed: .nan) == nil)
        #expect(CPUDelta.load(previous: before, current: before, elapsed: 2) == nil, "No ticks at all is no reading")
        #expect(CPUDelta.load(previous: before, current: [after[0]], elapsed: 2) == nil, "A core came or went")
        #expect(CPUDelta.load(previous: after, current: before, elapsed: 2) == nil, "A counter reset is not load")
        #expect(CPUDelta.load(previous: before, current: after, elapsed: 12)?.total == 0.35, "A late wake-up is still a true average")
    }

    @Test func counterWrapIsHandledWithoutOverflow() {
        let before = CPUTicks(user: UInt32.max - 4, system: 0, idle: 5, nice: 0)
        let after = CPUTicks(user: 5, system: 0, idle: 15, nice: 0)
        #expect(CPUDelta.load(previous: [before], current: [after], elapsed: 2)?.total == 0.5)
    }

    /// Ticks from an M-series Mac two seconds apart (4 of its cores), as `host_processor_info` gave them.
    @Test func recordedTicks() throws {
        let first: [CPUTicks] = [.init(user: 1_843_211, system: 902_114, idle: 9_812_007, nice: 0),
                                 .init(user: 1_702_455, system: 851_090, idle: 10_001_212, nice: 0),
                                 .init(user: 401_222, system: 98_031, idle: 12_110_400, nice: 0),
                                 .init(user: 388_101, system: 91_877, idle: 12_131_990, nice: 0)]
        let second: [CPUTicks] = [.init(user: 1_843_291, system: 902_154, idle: 9_812_087, nice: 0),
                                  .init(user: 1_702_515, system: 851_110, idle: 10_001_332, nice: 0),
                                  .init(user: 401_226, system: 98_033, idle: 12_110_594, nice: 0),
                                  .init(user: 388_102, system: 91_878, idle: 12_132_188, nice: 0)]
        let load = try #require(CPUDelta.load(previous: first, current: second, elapsed: 2))
        // 120 + 80 + 6 + 2 busy of 800 ticks.
        #expect(abs(load.total - 208.0 / 800) < 1e-9)
        #expect(load.cores.map { ($0 * 100).rounded() } == [60, 40, 3, 1])
    }

    @Test func meterRepeatsAReadingAskedForTooSoonAndKeepsItsBaseline() {
        var meter = CPUMeter()
        func reading(_ ticks: [CPUTicks]?, at time: TimeInterval) -> (SensorMetric, [Double]) { meter.reading(ticks, at: time) }
        let start = [CPUTicks(user: 0, system: 0, idle: 100, nice: 0)]
        #expect(reading(start, at: 10).0 == .measuring)
        #expect(reading([.init(user: 50, system: 0, idle: 150, nice: 0)], at: 12).0 == .value(0.5))
        // One busy tick in a tenth of a second would read as a fully loaded Mac.
        #expect(reading([.init(user: 51, system: 0, idle: 150, nice: 0)], at: 12.1).0 == .value(0.5))
        #expect(reading([.init(user: 60, system: 0, idle: 190, nice: 0)], at: 14).0 == .value(0.2), "The baseline stayed")
        #expect(reading([.init(user: 70, system: 0, idle: 200, nice: 0)], at: 80).0 == .measuring, "Too long to trust")
        #expect(reading([.init(user: 75, system: 0, idle: 215, nice: 0)], at: 82).0 == .value(0.25))
        #expect(reading([.init(user: 75, system: 0, idle: 215, nice: 0)], at: 82.2).1 == [0.25])
        #expect(reading(nil, at: 84).0 == .unavailable)
        #expect(reading(start, at: 86).0 == .measuring)
        meter.reset()
        #expect(reading(start, at: 86.1).0 == .measuring)
    }
}

struct GPUMathTests {
    @Test func unsupportedOrInvalidStatisticsAreNotInvented() {
        #expect(GPUMath.fraction(percent: .nan) == nil)
        #expect(GPUMath.fraction(percent: .infinity) == nil)
        #expect(GPUMath.fraction(percent: -1) == nil)
        #expect(GPUMath.fraction(percent: 101) == nil)
        #expect(GPUMath.fraction(percent: 0) == 0)
        #expect(GPUMath.fraction(percent: 42) == 0.42)
        #expect(GPUMath.fraction(percent: 100) == 1)
    }

    @Test func theBusiestDeviceWins() {
        let stats: [[String: Any]] = [["Device Utilization %": NSNumber(value: 12)],
                                      ["Renderer Utilization %": NSNumber(value: 90)],
                                      ["Device Utilization %": NSNumber(value: 37)],
                                      ["Device Utilization %": NSNumber(value: 400)]]
        #expect(GPUMath.busiest(stats) == 0.37)
        #expect(GPUMath.busiest([]) == nil)
        #expect(GPUMath.busiest([["Tiler Utilization %": 5]]) == nil)
    }
}

struct NetworkMathTests {
    @Test func ratesBetweenReadingsAndNoneAcrossResetsOrPauses() {
        var meter = NetworkMeter()
        func reading(_ counters: NetworkCounters?, at time: TimeInterval) -> NetworkReading? { meter.reading(counters, at: time) }
        #expect(reading(.init(received: 1_000_000, sent: 50_000), at: 100) == nil, "A baseline")
        #expect(reading(.init(received: 3_000_000, sent: 70_000), at: 102) == NetworkReading(received: 1_000_000, sent: 10_000))
        #expect(reading(.init(received: 3_000_100, sent: 70_000), at: 102.1) == NetworkReading(received: 1_000_000, sent: 10_000),
                "Asked too soon repeats the last")
        #expect(reading(.init(received: 10, sent: 10), at: 104) == nil, "An interface went away")
        #expect(reading(.init(received: 20, sent: 30), at: 105) == NetworkReading(received: 10, sent: 20))
        #expect(reading(.init(received: 99_999, sent: 30), at: 200) == nil, "Across a long pause")
        #expect(reading(nil, at: 202) == nil)
        #expect(reading(.init(received: 0, sent: 0), at: 203) == nil, "A new baseline after nothing")
    }

    @Test func onlyPhysicalInterfacesCount() {
        #expect(["en0", "en7", "pdp_ip0"].allSatisfy(NetworkCounters.counts))
        #expect(!["lo0", "utun3", "awdl0", "llw0", "bridge0", "gif0", "anpi0", "ap1"].contains(where: NetworkCounters.counts))
    }
}

struct MemoryMathTests {
    /// `vm_stat` of a 16 GB Mac (16 KB pages) under ordinary load.
    @Test func recordedPagesReadAsActivityMonitorCountsThem() {
        let pages = MemoryPages(internal: 401_237, purgeable: 3_051, wired: 140_009, compressor: 112_532, external: 210_004,
                                pageSize: 16_384)
        let reading = pages.reading(total: 17_179_869_184, swapUsed: 1_073_741_824, pressure: .normal)
        #expect(reading.app == (401_237 - 3_051) * 16_384)
        #expect(reading.wired == 140_009 * 16_384)
        #expect(reading.compressed == 112_532 * 16_384)
        #expect(reading.used == reading.app + reading.wired + reading.compressed)
        #expect(reading.cached == (210_004 + 3_051) * 16_384)
        #expect(abs(reading.fraction - 0.6206) < 0.001)
        #expect(reading.swapUsed == 1_073_741_824)
    }

    @Test func purgeableBeyondInternalNeverGoesNegativeAndFractionIsBounded() {
        let pages = MemoryPages(internal: 10, purgeable: 20, wired: 0, compressor: 0, external: 0, pageSize: 4096)
        #expect(pages.reading(total: 1).used == 0)
        #expect(MemoryReading(used: 5, total: 0).fraction == 0)
        #expect(MemoryReading(used: 50, total: 10).fraction == 1)
    }

    @Test func pressureLevels() {
        #expect(MemoryPages.pressure(level: 1) == .normal)
        #expect(MemoryPages.pressure(level: 2) == .warning)
        #expect(MemoryPages.pressure(level: 4) == .critical)
        #expect(MemoryPages.pressure(level: 0) == nil)
        #expect(MemoryPages.pressure(level: 3) == nil)
    }
}

struct StorageTests {
    @Test func fractionsAndChange() {
        #expect(StorageReading(available: 250, total: 1000).usedFraction == 0.75)
        #expect(StorageReading(available: 250, total: 1000).freeFraction == 0.25)
        #expect(StorageReading(available: 0, total: 0).usedFraction == 0)
        #expect(StorageReading(available: 170, total: 1000, availableDayAgo: 194).changeSinceDayAgo == -24)
        #expect(StorageReading(available: 170, total: 1000).changeSinceDayAgo == nil)
    }

    @Test func readsTheVolumeAndNeverReportsMoreFreeThanTotal() throws {
        let storage = try #require(LiveSensorReader.readStorage(at: FileManager.default.temporaryDirectory))
        #expect(storage.total > 0)
        #expect(storage.available >= 0)
        #expect(storage.available <= storage.total)
        #expect(LiveSensorReader.readStorage(at: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")) == nil)
        let volumes = LiveSensorReader.readVolumes()
        #expect(!volumes.isEmpty)
        #expect(volumes.allSatisfy { $0.total > 0 && $0.available <= $0.total })
    }

    @Test func logKeepsADayAgo() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var log = StorageLog()
        func record(_ available: Int64, at time: Date) -> Bool { log.record(available: available, total: 1000, at: time) }
        #expect(record(200, at: start))
        #expect(!record(199, at: start.addingTimeInterval(60)), "One reading per half hour")
        for hour in 1...30 { _ = log.record(available: 200 - Int64(hour), total: 1000, at: start.addingTimeInterval(Double(hour) * 3600)) }
        let now = start.addingTimeInterval(30 * 3600)
        #expect(log.availableDayAgo(at: now, total: 1000) == 194, "The reading nearest 24 hours before")
        #expect(log.availableDayAgo(at: now, total: 2000) == nil, "Another disk has no yesterday")
        #expect(StorageLog().availableDayAgo(at: now, total: 1000) == nil)
        #expect(log.entries.count <= Int(StorageLog.kept / 3600) + 1, "Two days at most")
        // A clock set back drops readings that now lie ahead.
        #expect(record(1, at: start.addingTimeInterval(-10)))
        #expect(log.entries.count == 1)
    }

    @Test func logSurvivesALaunchAndGarbageStartsAnew() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("frog-sensors-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(StorageLog.fileName)
        var saved = StorageLog()
        let real = try #require(LiveSensorReader.readStorage())
        _ = saved.record(available: real.available + 1_000_000_000, total: real.total, at: Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 86_400).rounded(.down)))
        saved.save(to: file)
        #expect(StorageLog.load(file) == saved)

        let reader = LiveSensorReader(storageLog: file)
        let reading = reader.read(.storage, reset: true)
        #expect(reading.storage?.availableDayAgo == real.available + 1_000_000_000)
        #expect(StorageLog.load(file).entries.count == 2, "Today's reading was saved")

        try Data("not json".utf8).write(to: file)
        #expect(StorageLog.load(file) == StorageLog())
    }
}

struct PowerSourcesTests {
    private func battery(_ current: Int = 80, max: Int = 100, charging: Bool = false, empty: Int = 312, full: Int = 45,
                         health: String? = "Good") -> [String: Any] {
        var description: [String: Any] = ["Type": "InternalBattery", "Current Capacity": current, "Max Capacity": max,
                                          "Is Charging": charging, "Time to Empty": empty, "Time to Full Charge": full]
        description["BatteryHealth"] = health
        return description
    }

    @Test func theInternalBatteryOnBattery() {
        let info = PowerSourcesInfo(providing: "Battery Power", descriptions: [battery()])
        #expect(info.source == .battery)
        #expect(info.batteryPercent == 80)
        #expect(!info.charging)
        #expect(info.minutesRemaining == 312)
        #expect(info.health == "Good")
    }

    @Test func chargingCountsTimeToFullAndAFullBatteryOnTheAdapterHasNoTime() {
        let charging = PowerSourcesInfo(providing: "AC Power", descriptions: [battery(charging: true)])
        #expect(charging.source == .adapter)
        #expect(charging.charging)
        #expect(charging.minutesRemaining == 45)
        let full = PowerSourcesInfo(providing: "AC Power", descriptions: [battery(100)])
        #expect(full.minutesRemaining == nil)
        let estimating = PowerSourcesInfo(providing: "Battery Power", descriptions: [battery(empty: -1)])
        #expect(estimating.minutesRemaining == nil)
    }

    @Test func aUPSAndMalformedEntriesAreNotTheBattery() {
        let ups: [String: Any] = ["Type": "UPS", "Current Capacity": 50, "Max Capacity": 100]
        let info = PowerSourcesInfo(providing: "UPS Power", descriptions: [ups, battery(120, max: 100), battery(-1)])
        #expect(info.source == .ups)
        #expect(info.batteryPercent == nil)
        #expect(PowerSourcesInfo(providing: nil, descriptions: []).source == nil)
        #expect(PowerSourcesInfo(providing: "AC Power", descriptions: [battery(health: "")]).health == nil)
    }
}
