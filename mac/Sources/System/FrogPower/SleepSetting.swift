import Darwin
public import Foundation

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
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do { continuation.resume(returning: try runSynchronously(executable, arguments)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func runSynchronously(_ executable: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        // pmset and `sudo -n` print little. The wait and the read run off the main actor, with a deadline.
        if exited.wait(timeout: .now() + 5) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                _ = exited.wait(timeout: .now() + 1)
            }
            throw SleepSettingError.timeout
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
