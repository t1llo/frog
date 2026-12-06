import Foundation
import IOKit
import IOKit.ps

/// What macOS reports about its power sources.
public struct PowerSources: Equatable, Sendable {
    public enum Source: Sendable, Equatable { case adapter, battery, ups }

    /// What the Mac draws from now.
    public var source: Source?
    /// Of the internal battery only: a UPS has a charge of its own.
    public var batteryPercent: Int?
    public var charging = false

    public init(source: Source?, batteryPercent: Int?, charging: Bool = false) {
        self.source = source
        self.batteryPercent = batteryPercent
        self.charging = charging
    }

    public var onBattery: Bool { source == .battery }

    /// A few system calls, no subprocess. Safe on any thread.
    public static func read() -> PowerSources? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return PowerSources(
            providing: IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
            descriptions: list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
    }

    /// From IOKit's dictionaries; public for tests.
    public init(providing: String?, descriptions: [[String: Any]]) {
        switch providing {
        case kIOPSACPowerValue: source = .adapter
        case kIOPSBatteryPowerValue: source = .battery
        case kIOPMUPSPowerKey: source = .ups
        default: source = nil
        }
        for description in descriptions {
            guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int,
                  current >= 0, maximum > 0, current <= maximum else { continue }
            batteryPercent = Int((Double(current) / Double(maximum) * 100).rounded())
            charging = description[kIOPSIsChargingKey] as? Bool ?? false
            break
        }
    }
}

/// The battery as the lid-closed setting judges it.
public struct PowerBattery: Equatable, Sendable {
    public let onBattery: Bool
    public let percent: Int?

    public init(onBattery: Bool, percent: Int?) {
        self.onBattery = onBattery
        self.percent = percent
    }

    /// The lid-closed setting is never turned on, and is turned off, on battery below this charge.
    public static let lowPercent = 20

    public var isLow: Bool {
        guard onBattery, let percent else { return false }
        return percent < Self.lowPercent
    }

    /// A Mac on battery whose charge cannot be read is unreadable, not above the limit.
    public static func from(_ sources: PowerSources?) throws(SleepSettingError) -> PowerBattery {
        guard let sources, let source = sources.source else { throw .unreadable }
        if source == .battery, sources.batteryPercent == nil { throw .unreadable }
        return PowerBattery(onBattery: source == .battery, percent: sources.batteryPercent)
    }
}

/// Calls back on the main thread when macOS posts a power source change. Exists only while someone observes.
final class PowerSourceNotifier {
    private var source: CFRunLoopSource?
    private let box: Box

    private final class Box {
        let changed: () -> Void
        init(changed: @escaping () -> Void) { self.changed = changed }
    }

    init(changed: @escaping () -> Void) {
        box = Box(changed: changed)
        let context = Unmanaged.passUnretained(box).toOpaque()
        guard let created = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<Box>.fromOpaque(context).takeUnretainedValue().changed()
        }, context)?.takeRetainedValue() else { return }
        source = created
        CFRunLoopAddSource(CFRunLoopGetMain(), created, .defaultMode)
    }

    func invalidate() {
        guard let source else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        CFRunLoopSourceInvalidate(source)
        self.source = nil
    }

    deinit { invalidate() }
}
