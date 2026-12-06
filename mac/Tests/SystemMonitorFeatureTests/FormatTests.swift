import AppKit
import Foundation
import FrogSensors
import Testing
@testable import SystemMonitorFeature

struct FormatTests {
    @Test func storageChange() {
        #expect(MonitorFormat.storageChange(-3_400_000_000) == "−3.4 GB since yesterday")
        #expect(MonitorFormat.storageChange(1_200_000_000) == "+1.2 GB since yesterday")
        #expect(MonitorFormat.storageChange(10_000_000) == "Same as yesterday")
        #expect(MonitorFormat.storageChange(nil) == "Change since yesterday shows after a day")
    }

    @Test func timesRatesAndWatts() {
        #expect(MonitorFormat.ago(2) == "Now")
        #expect(MonitorFormat.ago(45) == "45 s ago")
        #expect(MonitorFormat.ago(600) == "10 min ago")
        #expect(MonitorFormat.ago(-5) == "Now")
        #expect(MonitorFormat.duration(minutes: 125) == "2 h 05 min")
        #expect(MonitorFormat.duration(minutes: 45) == "45 min")
        #expect(MonitorFormat.watts(0.05) == "<0.1 W")
        #expect(MonitorFormat.watts(26.778) == "26.8 W")
        #expect(MonitorFormat.rate(0) == "0 KB/s")
        #expect(MonitorFormat.rate(.nan) == "0 KB/s")
        #expect(MonitorFormat.rate(1_200_000) == "1.2 MB/s")
        #expect(MonitorFormat.percent(.measuring) == "Measuring…")
        #expect(MonitorFormat.percent(.unavailable) == "Unavailable")
        #expect(MonitorFormat.percent(.value(0.426)) == "43%")
        #expect(MonitorFormat.percent(nil as Double?) == "—")
    }

    @Test func batteryStatesAndNotes() {
        #expect(MonitorFormat.batteryState(PowerReading()) == nil, "No battery, no state")
        #expect(MonitorFormat.batteryState(PowerReading(source: .adapter, batteryPercent: 50, charging: true)) == "Charging")
        #expect(MonitorFormat.batteryState(PowerReading(source: .adapter, batteryPercent: 50, charging: true, minutesRemaining: 40))
                == "Charging · 40 min to full")
        #expect(MonitorFormat.batteryState(PowerReading(source: .battery, batteryPercent: 50, minutesRemaining: 200)) == "3 h 20 min left")
        #expect(MonitorFormat.batteryState(PowerReading(source: .battery, batteryPercent: 50)) == "On battery")
        #expect(MonitorFormat.batteryState(PowerReading(source: .adapter, batteryPercent: 100, fullyCharged: true)) == "Fully charged")
        #expect(MonitorFormat.batteryState(PowerReading(source: .adapter, batteryPercent: 80)) == "Not charging")
        #expect(MonitorFormat.batteryState(PowerReading(source: nil, batteryPercent: 80)) == nil)
        #expect(MonitorFormat.powerNotes(PowerReading(thermal: .fair)) == ["Warm"])
        #expect(MonitorFormat.powerNotes(PowerReading(thermal: .serious, lowPowerMode: true)) == ["Serious", "Low Power Mode"])
        #expect(MonitorFormat.powerNotes(PowerReading(thermal: .critical)) == ["Critical"])
        #expect(MonitorFormat.powerNotes(PowerReading()).isEmpty)
        #expect([5, 18, 30.7, 38, 45].map(MonitorFormat.temperatureState) == ["Cold", "Cool", "Normal", "Warm", "Hot"])
        #expect(MonitorFormat.batteryDetail(PowerReading(health: "Good", maximumCapacity: 0.9, cycleCount: 212))
                == "Condition Good · Maximum capacity 90% · 212 cycles")
        #expect(MonitorFormat.batteryDetail(PowerReading()) == nil)
    }

    @Test func memoryDetailIncludesSwapAndPressureOnlyWhenRelevant() {
        let base = MemoryReading(used: 10_000_000_000, total: 16_000_000_000, app: 6_000_000_000, wired: 2_000_000_000,
                                 compressed: 2_000_000_000, swapUsed: 0, pressure: .normal)
        let normal = MonitorFormat.memoryDetail(base)
        #expect(normal.contains("App memory") && normal.contains("Wired") && normal.contains("Compressed"))
        #expect(!normal.contains("Swap used") && !normal.contains("pressure"))

        var high = base
        high.swapUsed = 1_073_741_824
        high.pressure = .warning
        let warned = MonitorFormat.memoryDetail(high)
        #expect(warned.contains("Swap used") && warned.contains("Memory pressure is high"))

        high.pressure = .critical
        #expect(MonitorFormat.memoryDetail(high).contains("Memory pressure is critical"))
    }

    @Test func faceRowsFollowTheChosenReadings() {
        var settings = SystemMonitorSettings()
        let reading = MenuReading(cpu: .value(0.3), gpu: .value(0.6), memory: .value(0.5))
        #expect(MonitorFormat.face(reading, settings: settings, dark: false).rows.map(\.label) == ["CPU", "GPU"])
        settings.menuBarReadings = .cpuGpuMemory
        #expect(MonitorFormat.face(reading, settings: settings, dark: false).rows.map(\.label) == ["CPU", "GPU", "MEM"])
        let noGPU = MenuReading(cpu: .value(0.3), gpu: .unavailable, memory: .value(0.5))
        #expect(MonitorFormat.face(noGPU, settings: settings, dark: false).rows.map(\.label) == ["CPU", "MEM"],
                "A GPU without a load reading leaves CPU alone")
        settings.menuBarReadings = .cpu
        #expect(MonitorFormat.face(nil, settings: settings, dark: true).rows == [MenuBarMeterRow(label: "CPU", fraction: nil)])
        settings.menuBarPalette = .clean
        #expect(!MonitorFormat.face(reading, settings: settings, dark: true).dark, "A clean meter is a template")
        #expect(MonitorFormat.description(reading) == "System monitor\nCPU 30% · GPU 60% · Memory 50%")
        #expect(MonitorFormat.description(MenuReading(cpu: .value(0.1), gpu: .unavailable, memory: .measuring))
                == "System monitor\nCPU 10% · GPU unavailable · Memory measuring…")
        #expect(MonitorFormat.description(nil) == "System monitor\nCPU measuring… · GPU measuring… · Memory measuring…")
        #expect(MenuBarMeterStyle(choice: "unknown") == .numbers)
        #expect(MenuBarMeterPalette(choice: "unknown") == .clean)
    }
}

/// Menu bar meters are drawn on every visible change; equal faces must not draw again, and the item must keep its
/// width while readings change.
@MainActor
struct MeterTests {
    @Test func readingsTooCloseToSeeMakeTheSameFace() {
        #expect(MenuBarMeterRow(label: "CPU", fraction: 0.421) == MenuBarMeterRow(label: "CPU", fraction: 0.424))
        #expect(MenuBarMeterRow(label: "CPU", fraction: 0.42) != MenuBarMeterRow(label: "CPU", fraction: 0.43))
        #expect(MenuBarMeterRow(label: "GPU", fraction: 1.7).fraction == 1)
        #expect(MenuBarMeterRow(label: "GPU", fraction: .nan).fraction == nil)
        #expect(MenuBarMeterRow(label: "GPU", fraction: nil).value == "—")
        #expect(MenuBarMeterRow(label: "GPU", fraction: 0.078).value == "8%")
    }

    @Test func onlyACleanMeterIsATemplate() {
        let rows = [MenuBarMeterRow(label: "CPU", fraction: 0.3)]
        for style in MenuBarMeterStyle.allCases {
            #expect(MenuBarMeter.image(.init(rows: rows, style: style, palette: .clean)).isTemplate)
            #expect(!MenuBarMeter.image(.init(rows: rows, style: style, palette: .spectrum, dark: true)).isTemplate)
        }
    }

    @Test func theItemKeepsItsWidthAsReadingsChange() {
        for style in MenuBarMeterStyle.allCases {
            let widths = [0.0, 0.05, 0.5, 1].map { load in
                MenuBarMeter.image(.init(rows: [.init(label: "CPU", fraction: load), .init(label: "GPU", fraction: nil)],
                                         style: style, palette: .level)).size.width
            }
            #expect(Set(widths).count == 1, "\(style.rawValue): \(widths)")
            #expect(MenuBarMeter.image(.init(rows: [.init(label: "CPU", fraction: 0.2)], style: style, palette: .clean)).size.height == 22)
        }
    }

    @Test func stepsAreLitWholeOrNotAtAll() {
        #expect([nil, 0, 0.01, 0.24, 0.42, 0.5, 0.78, 0.95, 1].map(MenuBarMeter.litSteps) == [0, 0, 1, 1, 2, 3, 4, 5, 5])
    }

    @Test func threeReadingsStandSideBySide() {
        let two = [MenuBarMeterRow(label: "CPU", fraction: 0.4), MenuBarMeterRow(label: "GPU", fraction: 0.7)]
        let three = two + [MenuBarMeterRow(label: "MEM", fraction: 0.6)]
        for style in MenuBarMeterStyle.allCases {
            let narrow = MenuBarMeter.image(.init(rows: two, style: style, palette: .clean))
            let wide = MenuBarMeter.image(.init(rows: three, style: style, palette: .clean))
            #expect(wide.size.width > narrow.size.width)
            #expect(wide.size.height == MenuBarMeter.height)
        }
        #expect(MenuBarMeter.captionSize >= 9)
    }

    @Test func everyLookDrawsWithoutTrouble() {
        let rows = [MenuBarMeterRow(label: "CPU", fraction: 0.42), MenuBarMeterRow(label: "GPU", fraction: 0.78),
                    MenuBarMeterRow(label: "MEM", fraction: nil)]
        for style in MenuBarMeterStyle.allCases {
            for palette in MenuBarMeterPalette.allCases {
                for dark in [false, true] {
                    let image = MenuBarMeter.image(.init(rows: rows, style: style, palette: palette, dark: dark))
                    #expect(image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil)
                }
            }
        }
    }

    @Test func coloursAreCleanStops() {
        #expect(MenuBarMeter.spectrum(0, dark: false) == MenuBarMeter.spectrumStops(dark: false)[0])
        #expect(MenuBarMeter.spectrum(1, dark: true) == MenuBarMeter.spectrumStops(dark: true)[4])
        #expect(MenuBarMeter.level(0.5, dark: false) != MenuBarMeter.level(0.95, dark: false))
    }
}
