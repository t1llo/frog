public import Foundation

/// What a subscriber wants read. Ask only for what is on screen: CPU, GPU and memory are cheap; storage, power,
/// network and the other volumes cost a little more each.
public struct SensorKinds: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Busy share of all cores together, and of each core.
    public static let cpu = SensorKinds(rawValue: 1 << 0)
    /// The busiest GPU's utilisation, where its driver reports one.
    public static let gpu = SensorKinds(rawValue: 1 << 1)
    /// Memory in use as Activity Monitor counts it, its parts and the pressure.
    public static let memory = SensorKinds(rawValue: 1 << 2)
    /// Free and total space on the startup volume, read at most every 30 s.
    public static let storage = SensorKinds(rawValue: 1 << 3)
    /// Every mounted local volume, read at most every 30 s.
    public static let volumes = SensorKinds(rawValue: 1 << 4)
    /// Bytes per second in and out over the Mac's network interfaces.
    public static let network = SensorKinds(rawValue: 1 << 5)
    /// Power source, battery charge, flow, health and temperature; thermal state and Low Power Mode.
    public static let power = SensorKinds(rawValue: 1 << 6)

    /// What a menu bar meter shows.
    public static let load: SensorKinds = [.cpu, .gpu, .memory]
    public static let all: SensorKinds = [.cpu, .gpu, .memory, .storage, .volumes, .network, .power]
}

/// One reading that may still be on its way or may not exist on this Mac.
public enum SensorMetric: Equatable, Sendable {
    /// The first reading of a delta is a baseline; the value comes with the next one.
    case measuring
    /// This Mac does not report it (a GPU driver without utilisation, for example).
    case unavailable
    /// A fraction from 0 to 1.
    case value(Double)

    public var value: Double? {
        if case .value(let value) = self { return value }
        return nil
    }
}

/// Everything one sample read. Only the parts named in `kinds` were read; the rest keep their defaults.
public struct SensorSnapshot: Equatable, Sendable {
    public var kinds: SensorKinds = []
    /// When it was read.
    public var time = Date(timeIntervalSinceReferenceDate: 0)
    public var cpu: SensorMetric = .measuring
    /// Each core's busy share, in the kernel's order; empty until a delta exists.
    public var cores: [Double] = []
    public var gpu: SensorMetric = .measuring
    public var memory: MemoryReading?
    public var storage: StorageReading?
    public var volumes: [VolumeReading] = []
    public var network: NetworkReading?
    public var power: PowerReading?

    public init(kinds: SensorKinds = [], time: Date = Date(timeIntervalSinceReferenceDate: 0), cpu: SensorMetric = .measuring,
                cores: [Double] = [], gpu: SensorMetric = .measuring, memory: MemoryReading? = nil,
                storage: StorageReading? = nil, volumes: [VolumeReading] = [], network: NetworkReading? = nil,
                power: PowerReading? = nil) {
        self.kinds = kinds; self.time = time; self.cpu = cpu; self.cores = cores; self.gpu = gpu; self.memory = memory
        self.storage = storage; self.volumes = volumes; self.network = network; self.power = power
    }
}

/// Memory as Activity Monitor counts it.
public struct MemoryReading: Equatable, Sendable {
    public enum Pressure: Int, Sendable, Equatable { case normal = 1, warning = 2, critical = 4 }

    /// App memory, wired and compressed: what Activity Monitor calls Memory Used.
    public var used: Int64
    public var total: Int64
    /// Anonymous memory of apps, less what they marked purgeable.
    public var app: Int64 = 0
    public var wired: Int64 = 0
    /// What the compressor holds, in physical pages.
    public var compressed: Int64 = 0
    /// File-backed and purgeable pages macOS can drop at once.
    public var cached: Int64 = 0
    public var swapUsed: Int64 = 0
    public var pressure: Pressure?

    public init(used: Int64, total: Int64, app: Int64 = 0, wired: Int64 = 0, compressed: Int64 = 0, cached: Int64 = 0,
                swapUsed: Int64 = 0, pressure: Pressure? = nil) {
        self.used = used; self.total = total; self.app = app; self.wired = wired; self.compressed = compressed
        self.cached = cached; self.swapUsed = swapUsed; self.pressure = pressure
    }

    public var fraction: Double { total > 0 ? min(1, max(0, Double(used) / Double(total))) : 0 }
}

/// Space on the startup volume, free as Finder counts it (including what macOS can purge).
public struct StorageReading: Equatable, Sendable {
    public var available: Int64
    public var total: Int64
    /// What was free about 24 hours ago, from the readings the service keeps; nil until it has one from then.
    public var availableDayAgo: Int64?

    public init(available: Int64, total: Int64, availableDayAgo: Int64? = nil) {
        self.available = available; self.total = total; self.availableDayAgo = availableDayAgo
    }

    public var usedFraction: Double { total > 0 ? min(1, max(0, Double(total - available) / Double(total))) : 0 }
    public var freeFraction: Double { total > 0 ? min(1, max(0, Double(available) / Double(total))) : 0 }
    /// How much more is free than a day ago; negative when space was used.
    public var changeSinceDayAgo: Int64? { availableDayAgo.map { available - $0 } }
}

/// One mounted local volume.
public struct VolumeReading: Equatable, Sendable, Identifiable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var available: Int64
    public var total: Int64
    public var isInternal: Bool

    public init(name: String, path: String, available: Int64, total: Int64, isInternal: Bool) {
        self.name = name; self.path = path; self.available = available; self.total = total; self.isInternal = isInternal
    }
}

/// Network throughput over the Mac's physical interfaces (Wi-Fi, Ethernet, cellular), in bytes per second.
public struct NetworkReading: Equatable, Sendable {
    public var received: Double
    public var sent: Double
    public init(received: Double, sent: Double) { self.received = received; self.sent = sent }
}

/// Power into or out of the battery.
public enum BatteryFlow: Equatable, Sendable {
    case charging(watts: Double)
    case drawing(watts: Double)

    public var watts: Double {
        switch self {
        case .charging(let watts), .drawing(let watts): watts
        }
    }
}

public struct PowerReading: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case adapter, battery, ups }
    public enum Thermal: Equatable, Sendable { case nominal, fair, serious, critical }

    /// What the Mac draws from now; nil when macOS does not say.
    public var source: Source?
    /// The internal battery's charge; nil on a Mac without one.
    public var batteryPercent: Int?
    public var charging = false
    public var fullyCharged = false
    /// Minutes until empty on battery, or until full while charging; nil while macOS is still estimating.
    public var minutesRemaining: Int?
    /// macOS's word for the battery's condition ("Good", "Fair", "Poor"), when it gives one.
    public var health: String?
    /// The battery's full charge as a share of its design capacity.
    public var maximumCapacity: Double?
    public var cycleCount: Int?
    public var flow: BatteryFlow?
    /// What the whole Mac draws, in watts.
    public var systemWatts: Double?
    public var batteryCelsius: Double?
    public var thermal: Thermal = .nominal
    public var lowPowerMode = false

    public init(source: Source? = nil, batteryPercent: Int? = nil, charging: Bool = false, fullyCharged: Bool = false,
                minutesRemaining: Int? = nil, health: String? = nil, maximumCapacity: Double? = nil, cycleCount: Int? = nil,
                flow: BatteryFlow? = nil, systemWatts: Double? = nil, batteryCelsius: Double? = nil,
                thermal: Thermal = .nominal, lowPowerMode: Bool = false) {
        self.source = source; self.batteryPercent = batteryPercent; self.charging = charging
        self.fullyCharged = fullyCharged; self.minutesRemaining = minutesRemaining; self.health = health
        self.maximumCapacity = maximumCapacity; self.cycleCount = cycleCount; self.flow = flow
        self.systemWatts = systemWatts; self.batteryCelsius = batteryCelsius; self.thermal = thermal
        self.lowPowerMode = lowPowerMode
    }
}
