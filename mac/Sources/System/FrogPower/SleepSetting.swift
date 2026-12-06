import Darwin
public import Foundation
import Synchronization

/// The system-wide sleep setting (`pmset disablesleep`) and the battery, as `LidClosedSleep` reads and changes them.
/// The live one runs two fixed commands; tests pass `FakeSleepSettingSystem`.
public protocol SleepSettingSystem: Sendable {
    /// Whether both `pmset -a disablesleep 0` and `1` may run through `sudo` without a password.
    func hasAccess() async throws -> Bool
    func sleepDisabled() async throws -> Bool
    func battery() async throws -> PowerBattery
    func setSleepDisabled(_ disabled: Bool) async throws
}

public enum SleepSettingError: LocalizedError, Equatable, Sendable {
    case permission, command, timeout, unreadable, notApplied, lowBattery
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .permission: "Allow Frog's two power commands with Set up… on the Stay awake page, then try again."
        case .command: "macOS could not change the sleep setting. Try again."
        case .timeout: "The power command timed out. Check the current setting before trying again."
        case .unreadable: "Could not read the Mac's power settings."
        case .notApplied: "macOS did not apply the sleep setting."
        case .lowBattery: "Connect power or charge above 20% before starting a stay-awake session."
        case .message(let text): text
        }
    }
}

/// Only these fixed pmset operations can be executed. No shell, no password input.
public struct NativeSleepSettingSystem: SleepSettingSystem {
    public init() {}

    public func hasAccess() async throws -> Bool {
        for value in ["0", "1"] {
            // The command-scoped verbose listing reports the effective rule without running pmset. `-k` ignores cached
            // sudo credentials, so an admin login is never mistaken for lasting passwordless access.
            let result = try await Self.run("/usr/bin/sudo", ["-n", "-k", "-ll", "/usr/bin/pmset", "-a", "disablesleep", value])
            guard result.status == 0, Self.allowsWithoutPassword(result.output) else { return false }
        }
        return true
    }

    public func sleepDisabled() async throws -> Bool {
        let result = try await Self.run("/usr/bin/pmset", ["-g"])
        guard result.status == 0 else { throw SleepSettingError.unreadable }
        return try Self.parseSleepDisabled(result.output)
    }

    public func battery() async throws -> PowerBattery {
        let sources = await Task.detached(priority: .utility) { PowerSources.read() }.value
        return try PowerBattery.from(sources)
    }

    public func setSleepDisabled(_ disabled: Bool) async throws {
        let result = try await Self.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"])
        guard result.status == 0 else {
            if result.output.contains("sudo:") { throw SleepSettingError.permission }
            throw SleepSettingError.command
        }
    }

    /// Every `Options:` line of the effective policy must turn authentication off, explicitly.
    public static func allowsWithoutPassword(_ output: String) -> Bool {
        let options = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("Options:") }
        guard !options.isEmpty else { return false }
        return options.allSatisfy { line in
            let tokens = line.dropFirst("Options:".count).split { $0.isWhitespace || $0 == "," }
            return tokens.contains("!authenticate") && !tokens.contains("authenticate")
        }
    }

    public static func parseSleepDisabled(_ output: String) throws(SleepSettingError) -> Bool {
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0.isWhitespace })
            if fields.first == "SleepDisabled" || fields.first == "disablesleep" {
                guard fields.count == 2, ["0", "1"].contains(fields[1]) else { throw .unreadable }
                return fields[1] == "1"
            }
        }
        // macOS leaves SleepDisabled out entirely while the default (off) is in use.
        guard output.contains("System-wide power settings:"), output.contains("Currently in use:") else { throw .unreadable }
        return false
    }

    private static func run(_ executable: String, _ arguments: [String]) async throws -> (status: Int32, output: String) {
        try await runProcess(executable, arguments, timeout: .seconds(5))
    }

    private final class ProcessHandle: @unchecked Sendable {
        private struct State {
            var process: Process?
            var cancelled = false
            var finished = false
        }
        private let state = Mutex(State())

        var isCancelled: Bool { state.withLock { $0.cancelled } }

        func attach(_ process: Process) -> Bool {
            state.withLock { state in
                if state.cancelled { return false }
                state.process = process
                return true
            }
        }

        func cancel() {
            let process: Process? = state.withLock { state in
                state.cancelled = true
                guard !state.finished else { return nil }
                return state.process
            }
            if let process, process.isRunning {
                process.terminate()
                let pid = process.processIdentifier
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }
        }

        func markFinished() -> Bool {
            state.withLock { state in
                state.finished = true
                state.process = nil
                return state.cancelled
            }
        }
    }

    /// Runs a subprocess off the cooperative thread pool with null stdin, concurrent stdout/stderr draining (preventing
    /// >16 KB pipe buffer deadlocks), a hard timeout, and immediate termination on Swift task cancellation.
    static func runProcess(_ executable: String, _ arguments: [String],
                           timeout: Duration = .seconds(5)) async throws -> (status: Int32, output: String) {
        try Task.checkCancellation()
        let handle = ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        continuation.resume(returning: try runSynchronously(executable, arguments, timeout: timeout, handle: handle))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    private static func runSynchronously(_ executable: String, _ arguments: [String],
                                         timeout: Duration, handle: ProcessHandle) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        guard handle.attach(process) else { throw CancellationError() }
        do {
            try process.run()
        } catch {
            _ = handle.markFinished()
            throw error
        }
        // Close the parent's write end so EOF arrives as soon as the child exits.
        try? output.fileHandleForWriting.close()
        // If cancellation arrived between attach() and run(), terminate immediately.
        if handle.isCancelled { handle.cancel() }

        // Drain stdout/stderr concurrently while waiting for process exit so >16 KB output never deadlocks.
        let readGroup = DispatchGroup()
        let readData = Mutex(Data())
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            readData.withLock { $0 = data }
            readGroup.leave()
        }

        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let timedOut = exited.wait(timeout: .now() + seconds) == .timedOut
        if timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                _ = exited.wait(timeout: .now() + 1)
            }
        }
        let wasCancelled = handle.markFinished()
        if readGroup.wait(timeout: .now() + 1) == .timedOut {
            try? output.fileHandleForReading.close()
        }
        if wasCancelled { throw CancellationError() }
        if timedOut { throw SleepSettingError.timeout }
        let data = readData.withLock { $0 }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
