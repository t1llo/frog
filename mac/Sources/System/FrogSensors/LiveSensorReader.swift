import Darwin
public import Foundation
import IOKit
import IOKit.ps

/// Reads the system. Called only by `SensorEngine`, on its actor, never on the main thread. No subprocesses, no
/// process inventory, no privileged helpers, no disk scans: each kind is a few system calls.
public protocol SensorReader: AnyObject {
    /// Reads `kinds`. `reset` drops the delta baselines (CPU, network), so time before sampling began, or a sleep,
    /// never reads as usage.
    func read(_ kinds: SensorKinds, reset: Bool) -> SensorSnapshot
}

public final class LiveSensorReader: SensorReader {
    /// Free space changes slowly, so volumes are asked at most this often.
    static let storageInterval: TimeInterval = 30

    private var cpu = CPUMeter()
    private var network = NetworkMeter()
    private var storage: StorageReading?
    private var storageTime: TimeInterval?
    private var volumes: [VolumeReading] = []
    private var volumesTime: TimeInterval?
    private let storageLogURL: URL?
    private var storageLog: StorageLog?
    private let host = mach_host_self()
    private let pageSize = UInt64(getpagesize())
    private let physicalMemory = Int64(ProcessInfo.processInfo.physicalMemory)

    /// - Parameter storageLog: where the free-space readings of the last two days are kept, so the change since
    ///   yesterday survives a restart; nil keeps none.
    public init(storageLog: URL? = nil) {
        storageLogURL = storageLog
    }

    deinit { mach_port_deallocate(mach_task_self_, host) }

    public func read(_ kinds: SensorKinds, reset: Bool) -> SensorSnapshot {
        if reset { cpu.reset(); network.reset() }
        let now = ProcessInfo.processInfo.systemUptime
        var result = SensorSnapshot(kinds: kinds, time: Date())
        if kinds.contains(.cpu) {
            (result.cpu, result.cores) = cpu.reading(Self.readTicks(host), at: now)
        }
        if kinds.contains(.gpu) { result.gpu = Self.readGPU().map(SensorMetric.value) ?? .unavailable }
        if kinds.contains(.memory) { result.memory = readMemory() }
        if kinds.contains(.network) { result.network = network.reading(Self.readNetwork(), at: now) }
        if kinds.contains(.storage) {
            if reset || storageTime.map({ now - $0 >= Self.storageInterval || now < $0 }) ?? true {
                storage = Self.readStorage().map(rememberStorage)
                storageTime = now
            }
            result.storage = storage
        }
        if kinds.contains(.volumes) {
            if reset || volumesTime.map({ now - $0 >= Self.storageInterval || now < $0 }) ?? true {
                volumes = Self.readVolumes()
                volumesTime = now
            }
            result.volumes = volumes
        }
        if kinds.contains(.power) { result.power = Self.readPower() }
        return result
    }

    // MARK: CPU

    static func readTicks(_ host: host_t) -> [CPUTicks]? {
        var processors: natural_t = 0
        var count: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processors, &info, &count) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        guard processors > 0, processors <= 4096, Int(count) >= Int(processors) * stride else { return nil }
        return (0..<Int(processors)).map { core in
            let offset = core * stride
            return CPUTicks(user: UInt32(bitPattern: info[offset + Int(CPU_STATE_USER)]),
                            system: UInt32(bitPattern: info[offset + Int(CPU_STATE_SYSTEM)]),
                            idle: UInt32(bitPattern: info[offset + Int(CPU_STATE_IDLE)]),
                            nice: UInt32(bitPattern: info[offset + Int(CPU_STATE_NICE)]))
        }
    }

    // MARK: GPU

    /// The optional "Device Utilization %" driver statistic, present on Apple silicon and some Intel GPUs.
    static func readGPU() -> Double? {
        var statistics: [[String: Any]] = []
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        for _ in 0..<16 {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            if let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                statistics.append(stats)
            }
            IOObjectRelease(service)
        }
        return GPUMath.busiest(statistics)
    }

    // MARK: Memory

    private func readMemory() -> MemoryReading? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = MemoryPages(internal: UInt64(info.internal_page_count), purgeable: UInt64(info.purgeable_count),
                                wired: UInt64(info.wire_count), compressor: UInt64(info.compressor_page_count),
                                external: UInt64(info.external_page_count), pageSize: pageSize)
        return pages.reading(total: physicalMemory, swapUsed: Self.swapUsed(), pressure: Self.pressure())
    }

    private static func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(clamping: usage.xsu_used)
    }

    private static func pressure() -> MemoryReading.Pressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPages.pressure(level: level)
    }

    // MARK: Network

    /// 64-bit byte counters of every counted interface, from one routing sysctl.
    static func readNetwork() -> NetworkCounters? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        // Room for an interface that appears between the two calls.
        length += 512
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return nil }
        var totals = NetworkCounters(received: 0, sent: 0)
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
        buffer.withUnsafeBytes { raw in
            let limit = min(length, raw.count)
            var offset = 0
            let headerSize = MemoryLayout<if_msghdr>.size
            while offset + headerSize <= limit {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0, offset + messageLength <= limit else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, messageLength >= MemoryLayout<if_msghdr2>.size {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if message.ifm_flags & IFF_UP != 0, if_indextoname(UInt32(message.ifm_index), &name) != nil,
                       NetworkCounters.counts(interface: Self.string(name)) {
                        totals.received &+= message.ifm_data.ifi_ibytes
                        totals.sent &+= message.ifm_data.ifi_obytes
                    }
                }
                offset += messageLength
            }
        }
        return totals
    }

    private static func string(_ characters: [CChar]) -> String {
        String(decoding: characters.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // MARK: Storage

    /// The writable startup volume, not the read-only sealed system snapshot. Free counts space macOS can purge, as
    /// Finder and About This Mac do.
    static func readStorage(at url: URL = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)) -> StorageReading? {
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                             .volumeAvailableCapacityForImportantUsageKey,
                                                             .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, total > 0 else { return nil }
        let important = values.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
        guard let free = important ?? values.volumeAvailableCapacity.map(Int64.init), free >= 0 else { return nil }
        return StorageReading(available: min(Int64(total), free), total: Int64(total))
    }

    /// Adds the reading to the log and fills in what was free a day ago.
    private func rememberStorage(_ reading: StorageReading) -> StorageReading {
        guard let url = storageLogURL else { return reading }
        var log = storageLog ?? StorageLog.load(url)
        let time = Date()
        if log.record(available: reading.available, total: reading.total, at: time) { log.save(to: url) }
        storageLog = log
        var reading = reading
        reading.availableDayAgo = log.availableDayAgo(at: time, total: reading.total)
        return reading
    }

    /// Local volumes as Finder lists them: the startup disk, external drives and disk images; not network shares.
    static func readVolumes() -> [VolumeReading] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeIsLocalKey,
                                      .volumeIsInternalKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsLocal == true,
                  values.volumeIsBrowsable != false, let total = values.volumeTotalCapacity, total > 0 else { return nil }
            let important = values.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
            let free = important ?? values.volumeAvailableCapacity.map(Int64.init) ?? 0
            return VolumeReading(name: values.volumeLocalizedName ?? url.lastPathComponent, path: url.path,
                                 available: min(Int64(total), max(0, free)), total: Int64(total),
                                 isInternal: values.volumeIsInternal ?? false)
        }
    }

    // MARK: Power

    static func readPower() -> PowerReading {
        var result = PowerReading()
        result.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: result.thermal = .nominal
        case .fair: result.thermal = .fair
        case .serious: result.thermal = .serious
        case .critical: result.thermal = .critical
        @unknown default: result.thermal = .nominal
        }
        if let sources = readPowerSources() {
            result.source = sources.source
            result.batteryPercent = sources.batteryPercent
            result.charging = sources.charging
            result.minutesRemaining = sources.minutesRemaining
            result.health = sources.health
        }
        // A Mac without a battery has no AppleSmartBattery to ask.
        guard result.batteryPercent != nil else { return result }
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return result }
        defer { IOObjectRelease(battery) }
        // One registry snapshot keeps voltage, current and the connection flags together.
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(battery, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = properties?.takeRetainedValue() as? [String: Any] else { return result }
        result.flow = BatteryRegistry.flow(properties: values)
        result.systemWatts = BatteryRegistry.systemWatts(properties: values)
        result.batteryCelsius = BatteryRegistry.celsius(properties: values)
        result.fullyCharged = BatteryRegistry.fullyCharged(properties: values)
        result.maximumCapacity = BatteryRegistry.maximumCapacity(properties: values)
        result.cycleCount = BatteryRegistry.cycleCount(properties: values)
        return result
    }

    /// A few system calls, no subprocess; safe on any thread.
    public static func readPowerSources() -> PowerSourcesInfo? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return PowerSourcesInfo(
            providing: IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
            descriptions: list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
    }
}
