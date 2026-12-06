import Foundation
import FrogSensors

/// The newest load, as the menu bar meter shows it, rounded to the finest step the chosen style draws, so a change
/// too small to see publishes nothing.
struct MenuReading: Equatable, Sendable {
    var cpu: SensorMetric = .measuring
    var gpu: SensorMetric = .measuring
    var memory: SensorMetric = .measuring

    init(cpu: SensorMetric = .measuring, gpu: SensorMetric = .measuring, memory: SensorMetric = .measuring) {
        self.cpu = cpu; self.gpu = gpu; self.memory = memory
    }

    init(_ snapshot: SensorSnapshot, style: MenuBarMeterStyle) {
        cpu = Self.quantised(snapshot.cpu, style: style)
        gpu = Self.quantised(snapshot.gpu, style: style)
        memory = Self.quantised(snapshot.memory.map { .value($0.fraction) } ?? .unavailable, style: style)
    }

    init(raw snapshot: SensorSnapshot) {
        cpu = snapshot.cpu
        gpu = snapshot.gpu
        memory = snapshot.memory.map { .value($0.fraction) } ?? .unavailable
    }

    func quantised(style: MenuBarMeterStyle) -> MenuReading {
        MenuReading(cpu: Self.quantised(cpu, style: style),
                    gpu: Self.quantised(gpu, style: style),
                    memory: Self.quantised(memory, style: style))
    }

    /// Whole percents, or 5% steps for bars and columns, whose fill moves by less than a point below that.
    static func quantised(_ metric: SensorMetric, style: MenuBarMeterStyle) -> SensorMetric {
        guard case .value(let fraction) = metric else { return metric }
        guard fraction.isFinite else { return .unavailable }
        let clamped = min(1, max(0, fraction))
        let steps: Double = style == .bars || style == .columns ? 20 : 100
        return .value((clamped * steps).rounded() / steps)
    }
}

enum MonitorFormat {
    /// The chosen readings, top to bottom. A Mac whose GPU driver gives no load leaves GPU out.
    static func face(_ reading: MenuReading?, settings: SystemMonitorSettings, dark: Bool) -> MenuBarMeterFace {
        let readings = settings.menuBarReadings
        var rows = [MenuBarMeterRow(label: "CPU", fraction: reading?.cpu.value)]
        if readings.gpu, reading?.gpu != .unavailable { rows.append(MenuBarMeterRow(label: "GPU", fraction: reading?.gpu.value)) }
        if readings.memory { rows.append(MenuBarMeterRow(label: "MEM", fraction: reading?.memory.value)) }
        return MenuBarMeterFace(rows: rows, style: settings.menuBarStyle, palette: settings.menuBarPalette,
                                dark: settings.menuBarPalette != .clean && dark)
    }

    /// The item's tooltip and VoiceOver label.
    static func description(_ reading: MenuReading?) -> String {
        func text(_ metric: SensorMetric?) -> String {
            switch metric {
            case .value(let fraction): "\(Int((fraction * 100).rounded()))%"
            case .unavailable: "unavailable"
            default: "measuring…"
            }
        }
        return "System monitor\nCPU \(text(reading?.cpu)) · GPU \(text(reading?.gpu)) · Memory \(text(reading?.memory))"
    }

    static func percent(_ metric: SensorMetric) -> String {
        switch metric {
        case .measuring: "Measuring…"
        case .unavailable: "Unavailable"
        case .value(let fraction): "\(Int((fraction * 100).rounded()))%"
        }
    }

    /// A recorded moment; one without a reading has nothing to show.
    static func percent(_ recorded: Double?) -> String {
        recorded.map { percent(.value($0)) } ?? "—"
    }

    /// Memory in binary units, as Activity Monitor shows it.
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .memory)
    }

    /// Disk sizes in decimal units, as Finder shows them.
    static func diskBytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// "1.2 MB/s", "340 KB/s", "0 KB/s".
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 1 else { return "0 KB/s" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond.rounded()), countStyle: .file) + "/s"
    }

    static func watts(_ value: Double) -> String {
        value < 0.1 ? "<0.1 W" : value.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US"))) + " W"
    }

    /// "−3.4 GB since yesterday", "+1.2 GB since yesterday", "Same as yesterday" within 50 MB, or what to expect
    /// before there is a reading from a day ago.
    static func storageChange(_ change: Int64?, format: (Int64) -> String = diskBytes) -> String {
        guard let change else { return "Change since yesterday shows after a day" }
        if abs(change) < 50_000_000 { return "Same as yesterday" }
        return "\(change < 0 ? "−" : "+")\(format(abs(change))) since yesterday"
    }

    /// "Now", "45 s ago", "10 min ago".
    static func ago(_ seconds: TimeInterval) -> String {
        let seconds = Int(max(0, seconds).rounded())
        if seconds < 5 { return "Now" }
        if seconds < 90 { return "\(seconds) s ago" }
        return "\(Int((Double(seconds) / 60).rounded())) min ago"
    }

    /// "2 h 05 min", "45 min".
    static func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) min" : "\(minutes) min"
    }

    /// The battery's state beside its title, or nil when there is no battery.
    static func batteryState(_ power: PowerReading) -> String? {
        guard power.batteryPercent != nil else { return nil }
        if power.charging {
            return power.minutesRemaining.map { "Charging · \(duration(minutes: $0)) to full" } ?? "Charging"
        }
        if power.source == .battery {
            return power.minutesRemaining.map { "\(duration(minutes: $0)) left" } ?? "On battery"
        }
        if power.fullyCharged { return "Fully charged" }
        return power.source == nil ? nil : "Not charging"
    }

    /// The thermal state or Low Power Mode, only while they say something.
    static func powerNotes(_ power: PowerReading) -> [String] {
        var notes: [String] = []
        switch power.thermal {
        case .nominal: break
        case .fair: notes.append("Warm")
        case .serious: notes.append("Serious")
        case .critical: notes.append("Critical")
        }
        if power.lowPowerMode { notes.append("Low Power Mode") }
        return notes
    }

    /// A word for a battery temperature. Batteries are happiest between about 16 and 22 °C around the Mac; inside,
    /// the low thirties are usual under light work.
    static func temperatureState(_ celsius: Double) -> String {
        switch celsius {
        case ..<10: "Cold"
        case ..<20: "Cool"
        case ..<36: "Normal"
        case ..<42: "Warm"
        default: "Hot"
        }
    }

    /// The memory figure's tooltip: its parts, as Activity Monitor names them.
    static func memoryDetail(_ memory: MemoryReading) -> String {
        var lines = ["Memory in use as Activity Monitor counts it: app memory, wired and compressed.",
                     "App memory \(bytes(memory.app)) · Wired \(bytes(memory.wired)) · Compressed \(bytes(memory.compressed))"]
        if memory.swapUsed > 0 { lines.append("Swap used \(bytes(memory.swapUsed))") }
        switch memory.pressure {
        case .warning: lines.append("Memory pressure is high")
        case .critical: lines.append("Memory pressure is critical")
        default: break
        }
        return lines.joined(separator: "\n")
    }

    /// The battery card's tooltip: its condition, when macOS gives it.
    static func batteryDetail(_ power: PowerReading) -> String? {
        var parts: [String] = []
        if let health = power.health { parts.append("Condition \(health)") }
        if let capacity = power.maximumCapacity { parts.append("Maximum capacity \(Int((capacity * 100).rounded()))%") }
        if let cycles = power.cycleCount { parts.append("\(cycles) cycles") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
