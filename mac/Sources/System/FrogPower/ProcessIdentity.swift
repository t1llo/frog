import Darwin
public import Foundation

/// One run of one process: its id and when the kernel started it. A process id alone is reused, also across
/// restarts of the Mac; together with the start time it names exactly one run. Session markers record it, so a later
/// launch can tell whether the process that wrote one still runs.
public struct ProcessIdentity: Codable, Equatable, Sendable {
    public var pid: Int32
    /// Microseconds since 1970.
    public var started: Int64?

    public init(pid: Int32, started: Int64?) {
        self.pid = pid
        self.started = started
    }

    public static var current: ProcessIdentity {
        let pid = getpid()
        return ProcessIdentity(pid: pid, started: processStart(pid))
    }

    /// Only an owner proven to be another process that still runs counts as running; in every other case a marker
    /// it left is a leftover.
    public var runsElsewhere: Bool {
        guard let started, pid != getpid() else { return false }
        return Self.processStart(pid) == started
    }

    /// When the kernel started `pid`, in microseconds since 1970, or nil when no such process runs.
    public static func processStart(_ pid: pid_t) -> Int64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_pid == pid, Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
        let time = info.kp_proc.p_un.__p_starttime
        return Int64(time.tv_sec) * 1_000_000 + Int64(time.tv_usec)
    }

    /// When the Mac last started, in seconds since 1970, or nil when it cannot be read.
    public static var bootTime: Int64? {
        var time = timeval()
        var size = MemoryLayout<timeval>.stride
        var name = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&name, UInt32(name.count), &time, &size, nil, 0) == 0, size > 0 else { return nil }
        return Int64(time.tv_sec)
    }
}
