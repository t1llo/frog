public import Foundation

// The arithmetic behind every reading, apart from the system calls, so counter resets, wraparound, sleep gaps and
// malformed registry values are tested with recorded numbers and never turn into spikes or invented zeros.

/// One core's tick counters, as `host_processor_info` gives them.
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user; self.system = system; self.idle = idle; self.nice = nice
    }
}

public enum CPUDelta {
    /// The longest gap between two tick readings that still makes an honest average. A background wake-up can come
    /// late; the busy share of a longer stretch is still a true average.
    public static let maximumInterval: TimeInterval = 30

    /// The busy share of all cores together and of each, between two readings; nil when the readings do not belong
    /// together (a core added or removed, a counter reset, a stretch too long or empty).
    public static func load(previous: [CPUTicks], current: [CPUTicks], elapsed: TimeInterval) -> (total: Double, cores: [Double])? {
        guard elapsed.isFinite, elapsed > 0, elapsed <= maximumInterval, !current.isEmpty,
              previous.count == current.count else { return nil }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        var cores: [Double] = []
        cores.reserveCapacity(current.count)
        for (old, new) in zip(previous, current) {
            // The kernel's counters are unsigned 32-bit: subtraction allows wraparound, but a reset (a jump of
            // millions of ticks) is not a reading.
            let user = UInt64(new.user &- old.user)
            let system = UInt64(new.system &- old.system)
            let idle = UInt64(new.idle &- old.idle)
            let nice = UInt64(new.nice &- old.nice)
            let sum = user + system + idle + nice
            guard sum < 1_000_000 else { return nil }
            let coreBusy = user + system + nice
            busy += coreBusy
            total += sum
            cores.append(sum > 0 ? Double(coreBusy) / Double(sum) : 0)
        }
        guard total > 0 else { return nil }
        return (Double(busy) / Double(total), cores)
    }
}

/// CPU load between successive tick readings. Ticks step in hundredths of a second per core, so a reading asked for
/// a moment after the last one repeats it instead of measuring a sliver (one busy tick in a tenth of a second would
/// read as a fully loaded Mac).
public struct CPUMeter: Sendable {
    public static let minimumInterval: TimeInterval = 0.5
    private var ticks: [CPUTicks]?
    private var time: TimeInterval?
    private var last: (total: Double, cores: [Double])?

    public init() {}

    public mutating func reset() { ticks = nil; time = nil; last = nil }

    /// `now` is a monotonic time in seconds.
    public mutating func reading(_ current: [CPUTicks]?, at now: TimeInterval) -> (SensorMetric, [Double]) {
        guard let current else { reset(); return (.unavailable, []) }
        if let time, ticks != nil, now >= time, now - time < Self.minimumInterval {
            return (last.map { .value($0.total) } ?? .measuring, last?.cores ?? [])
        }
        if let ticks, let time {
            last = CPUDelta.load(previous: ticks, current: current, elapsed: now - time)
        }
        ticks = current
        time = now
        return (last.map { .value($0.total) } ?? .measuring, last?.cores ?? [])
    }
}

public enum GPUMath {
    /// A driver's "Device Utilization %", or nil when it is not a percentage. Other counters have other units; their
    /// scale is never guessed.
    public static func fraction(percent: Double) -> Double? {
        guard percent.isFinite, (0...100).contains(percent) else { return nil }
        return percent / 100
    }

    /// The busiest supported device on a Mac with several, not a made-up sum.
    public static func busiest(_ statistics: [[String: Any]]) -> Double? {
        statistics.compactMap { stats in
            (stats["Device Utilization %"] as? NSNumber).flatMap { fraction(percent: $0.doubleValue) }
        }.max()
    }
}

/// Bytes in and out, summed over the counted interfaces.
public struct NetworkCounters: Equatable, Sendable {
    public var received: UInt64
    public var sent: UInt64
    public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }

    /// Physical interfaces only: Ethernet and Wi-Fi (`en`) and cellular (`pdp_ip`). Loopback, VPN tunnels (`utun`,
    /// which would count VPN traffic twice), AirDrop (`awdl`, `llw`), bridges and gateways are left out.
    public static func counts(interface name: String) -> Bool {
        name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }
}

/// Throughput between successive counter readings.
public struct NetworkMeter: Sendable {
    private var counters: NetworkCounters?
    private var time: TimeInterval?
    private var last: NetworkReading?

    public init() {}

    public mutating func reset() { counters = nil; time = nil; last = nil }

    public mutating func reading(_ current: NetworkCounters?, at now: TimeInterval) -> NetworkReading? {
        guard let current else { reset(); return nil }
        if let time, counters != nil, now >= time, now - time < 0.5 { return last }
        defer { counters = current; time = now }
        guard let previous = counters, let time else { return nil }
        let elapsed = now - time
        // A rate across a long pause is not a rate; a counter that went back (an interface gone) is no reading.
        guard elapsed > 0, elapsed <= CPUDelta.maximumInterval,
              current.received >= previous.received, current.sent >= previous.sent else { last = nil; return nil }
        last = NetworkReading(received: Double(current.received - previous.received) / elapsed,
                              sent: Double(current.sent - previous.sent) / elapsed)
        return last
    }
}

/// The page counts `host_statistics64` gives, turned into what Activity Monitor shows.
public struct MemoryPages: Equatable, Sendable {
    public var internalPages: UInt64
    public var purgeable: UInt64
    public var wired: UInt64
    public var compressor: UInt64
    public var external: UInt64
    public var pageSize: UInt64

    public init(internal internalPages: UInt64, purgeable: UInt64, wired: UInt64, compressor: UInt64, external: UInt64, pageSize: UInt64) {
        self.internalPages = internalPages; self.purgeable = purgeable; self.wired = wired; self.compressor = compressor
        self.external = external; self.pageSize = pageSize
    }

    public func reading(total: Int64, swapUsed: Int64 = 0, pressure: MemoryReading.Pressure? = nil) -> MemoryReading {
        let size = Int64(clamping: pageSize)
        let app = max(0, Int64(clamping: internalPages) - Int64(clamping: purgeable)) * size
        let wired = Int64(clamping: self.wired) * size
        let compressed = Int64(clamping: compressor) * size
        let cached = (Int64(clamping: external) + Int64(clamping: purgeable)) * size
        return MemoryReading(used: app + wired + compressed, total: total, app: app, wired: wired, compressed: compressed,
                             cached: cached, swapUsed: max(0, swapUsed), pressure: pressure)
    }

    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
    public static func pressure(level: Int32) -> MemoryReading.Pressure? { MemoryReading.Pressure(rawValue: Int(level)) }
}

/// What the AppleSmartBattery registry entry says, read from one snapshot of its properties.
///
/// IOPMPowerSource.h gives Voltage in mV and signed Amperage in mA. AppleSmartBattery.cpp publishes InstantAmperage as
/// a sign-extended int32_t, which IOKit/NSNumber may hand over as an unsigned two's-complement value.
public enum BatteryRegistry {
    public static func flow(properties: [String: Any]) -> BatteryFlow? {
        guard flag(properties["BatteryInstalled"]) == true,
              let external = flag(properties["ExternalConnected"]),
              let charging = flag(properties["IsCharging"]),
              let voltage = integer(properties["Voltage"]),
              (6_000...25_000).contains(voltage.int64Value) else { return nil }
        // Prefer the instantaneous current. A zero or invalid instant reading must not fall back to a stale average.
        let rawCurrent = properties["InstantAmperage"] ?? properties["Amperage"]
        guard let current = signedMilliamps(rawCurrent), current != 0 else { return nil }
        let watts = Double(voltage.int64Value) * Double(abs(current)) / 1_000_000
        // Conservative laptop-battery bounds: unsupported hardware stays unavailable instead of inventing watts.
        guard watts > 0, watts <= 300 else { return nil }
        if current > 0 {
            guard charging, external else { return nil }
            return .charging(watts: watts)
        }
        guard !charging else { return nil }
        // A battery can supplement an undersized adapter: negative current is battery draw even on the adapter.
        return .drawing(watts: watts)
    }

    /// What the whole Mac draws, in watts, from the adapter or the battery. Apple silicon laptops publish it as
    /// SystemLoad, in milliwatts, inside PowerTelemetryData.
    public static func systemWatts(properties: [String: Any]) -> Double? {
        guard let telemetry = properties["PowerTelemetryData"] as? [String: Any],
              let load = integer(telemetry["SystemLoad"]) else { return nil }
        let watts = Double(load.int64Value) / 1_000
        return watts > 0 && watts <= 500 ? watts : nil
    }

    /// The battery's temperature in °C; the registry gives hundredths of a degree.
    public static func celsius(properties: [String: Any]) -> Double? {
        guard flag(properties["BatteryInstalled"]) != false, let raw = integer(properties["Temperature"]) else { return nil }
        let celsius = Double(raw.int64Value) / 100
        return (-30...90).contains(celsius) ? celsius : nil
    }

    public static func fullyCharged(properties: [String: Any]) -> Bool {
        flag(properties["FullyCharged"]) == true
    }

    /// Full charge capacity over design capacity, both in mAh. Apple silicon names the first AppleRawMaxCapacity
    /// (MaxCapacity there is a percentage); Intel names it MaxCapacity.
    public static func maximumCapacity(properties: [String: Any]) -> Double? {
        guard let design = integer(properties["DesignCapacity"])?.int64Value, design > 500 else { return nil }
        let raw = integer(properties["AppleRawMaxCapacity"])?.int64Value
            ?? integer(properties["MaxCapacity"]).map(\.int64Value).flatMap { $0 > 100 ? $0 : nil }
        guard let raw, raw > 0 else { return nil }
        let share = Double(raw) / Double(design)
        return (0.05...1.5).contains(share) ? min(1, share) : nil
    }

    public static func cycleCount(properties: [String: Any]) -> Int? {
        guard let count = integer(properties["CycleCount"])?.int64Value, (0...100_000).contains(count) else { return nil }
        return Int(count)
    }

    private static func signedMilliamps(_ value: Any?) -> Int64? {
        guard let number = integer(value) else { return nil }
        var signed = number.int64Value
        if signed > Int64(Int32.max), signed <= Int64(UInt32.max) {
            signed = Int64(Int32(bitPattern: UInt32(signed)))
        }
        // int64Value also decodes an unsigned, sign-extended 64-bit number. No 16-bit reinterpretation: the
        // published contract is 32-bit.
        guard (-20_000...20_000).contains(signed) else { return nil }
        return signed
    }

    private static func integer(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)) else { return nil }
        return number
    }

    private static func flag(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

/// What IOPS says about the power sources: which one the Mac draws from and the internal battery's charge.
public struct PowerSourcesInfo: Equatable, Sendable {
    public var source: PowerReading.Source?
    public var batteryPercent: Int?
    public var charging = false
    public var minutesRemaining: Int?
    public var health: String?

    /// `providing` is IOPSGetProvidingPowerSourceType's answer ("AC Power", "Battery Power", "UPS Power");
    /// `descriptions` are IOPSGetPowerSourceDescription's dictionaries.
    public init(providing: String?, descriptions: [[String: Any]]) {
        switch providing {
        case "AC Power": source = .adapter
        case "Battery Power": source = .battery
        case "UPS Power": source = .ups
        default: source = nil
        }
        for description in descriptions {
            guard description["Type"] as? String == "InternalBattery",
                  let current = description["Current Capacity"] as? Int,
                  let maximum = description["Max Capacity"] as? Int,
                  current >= 0, maximum > 0, current <= maximum else { continue }
            batteryPercent = Int((Double(current) / Double(maximum) * 100).rounded())
            charging = description["Is Charging"] as? Bool ?? false
            // Minutes, or -1 while macOS is still estimating. Only the direction the battery is going counts.
            let key = charging ? "Time to Full Charge" : "Time to Empty"
            if let minutes = description[key] as? Int, minutes > 0, minutes < 100 * 60,
               charging || source == .battery {
                minutesRemaining = minutes
            }
            health = (description["BatteryHealth"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            break
        }
    }
}

/// Free space on the startup disk about every half hour over the last two days, so the monitor can say how free
/// space changed since about this time yesterday, across launches.
public struct StorageLog: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let time: Date
        public let available: Int64
        public let total: Int64
    }

    public static let fileName = "system-monitor-storage.json"
    /// One reading per half hour is enough for a change over a day.
    public static let spacing: TimeInterval = 1_800
    /// Older readings are dropped.
    public static let kept: TimeInterval = 2 * 86_400
    public static let day: TimeInterval = 86_400
    /// A reading from 20 to 28 hours ago stands for yesterday; the one nearest 24 hours wins.
    public static let tolerance: TimeInterval = 4 * 3_600

    public private(set) var entries: [Entry] = []

    public init() {}

    /// Keeps the reading when the newest kept one is at least `spacing` old. True when the log changed and should be
    /// saved. A clock set back drops readings that now lie ahead of it.
    public mutating func record(available: Int64, total: Int64, at time: Date) -> Bool {
        let count = entries.count
        entries.removeAll { $0.time > time || time.timeIntervalSince($0.time) > Self.kept }
        var changed = entries.count != count
        if entries.last.map({ time.timeIntervalSince($0.time) >= Self.spacing }) ?? true {
            entries.append(Entry(time: time, available: available, total: total))
            changed = true
        }
        return changed
    }

    /// What was free about a day before `time` on a disk of the same size, or nil without a reading from then.
    public func availableDayAgo(at time: Date, total: Int64) -> Int64? {
        entries.filter { $0.total == total && abs(time.timeIntervalSince($0.time) - Self.day) <= Self.tolerance }
            .min { abs(time.timeIntervalSince($0.time) - Self.day) < abs(time.timeIntervalSince($1.time) - Self.day) }?
            .available
    }

    public static func load(_ url: URL) -> StorageLog {
        guard let data = try? Data(contentsOf: url), data.count < 256 * 1024 else { return StorageLog() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(StorageLog.self, from: data)) ?? StorageLog()
    }

    public func save(to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
