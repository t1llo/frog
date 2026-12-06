public import FrogCore

/// System monitor's settings, stored under `system-monitor`.
public struct SystemMonitorSettings: FeatureSettings {
    /// Which readings the menu bar meter shows, top to bottom.
    public enum Readings: String, Codable, CaseIterable, Sendable {
        case cpu
        case cpuGpu = "cpu-gpu"
        case cpuMemory = "cpu-memory"
        case cpuGpuMemory = "cpu-gpu-memory"

        public var gpu: Bool { self == .cpuGpu || self == .cpuGpuMemory }
        public var memory: Bool { self == .cpuMemory || self == .cpuGpuMemory }
        public var title: String {
            switch self {
            case .cpu: "CPU"
            case .cpuGpu: "CPU and GPU"
            case .cpuMemory: "CPU and memory"
            case .cpuGpuMemory: "CPU, GPU and memory"
            }
        }
    }

    /// How often the readings refresh, in seconds.
    public static let intervals: [Double] = [1, 2, 5]

    /// An item of its own in the menu bar. On by default: without Frog's old menu tab it is where the overview opens.
    public var menuBarItem = true
    public var menuBarReadings = Readings.cpuGpu
    public var menuBarStyle = MenuBarMeterStyle.segments
    public var menuBarPalette = MenuBarMeterPalette.spectrum
    public var interval: Double = 2

    public init() {}

    enum CodingKeys: String, CodingKey { case menuBarItem, menuBarReadings, menuBarStyle, menuBarPalette, interval }

    /// Every field falls back to its default on its own, so an old, partial or garbled file keeps what it can.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        menuBarItem = (try? container.decodeIfPresent(Bool.self, forKey: .menuBarItem)) ?? true
        menuBarReadings = (try? container.decodeIfPresent(Readings.self, forKey: .menuBarReadings)) ?? .cpuGpu
        menuBarStyle = (try? container.decodeIfPresent(MenuBarMeterStyle.self, forKey: .menuBarStyle)) ?? .segments
        menuBarPalette = (try? container.decodeIfPresent(MenuBarMeterPalette.self, forKey: .menuBarPalette)) ?? .spectrum
        let interval = (try? container.decodeIfPresent(Double.self, forKey: .interval)) ?? 2
        self.interval = Self.intervals.contains(interval) ? interval : Self.nearestInterval(interval)
    }

    /// The offered interval closest to `seconds`; 2 for nonsense.
    static func nearestInterval(_ seconds: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return 2 }
        return intervals.min { abs($0 - seconds) < abs($1 - seconds) } ?? 2
    }

    var duration: Duration { .milliseconds(Int(Self.nearestInterval(interval) * 1000)) }
}
