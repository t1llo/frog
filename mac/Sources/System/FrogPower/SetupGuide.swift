import AppKit
public import Foundation

/// The Terminal guide that allows (or removes) Frog's two passwordless power commands. Frog writes the guide to a
/// private temporary folder and opens it in Terminal with a session-only profile. The administrator password goes
/// to `sudo` in Terminal, never to Frog. Frog learns the outcome from a result file the guide writes, and notices a
/// guide that was killed from its process id.
public enum SetupGuide {
    public enum Mode: String, Sendable { case setup, reset }
    public enum Result: String, Sendable { case success, cancelled, failed }

    public struct Session: Sendable {
        public let folder: URL
        public var script: URL { folder.appendingPathComponent("StayAwakeSetup.command") }
        public var launcher: URL { folder.appendingPathComponent("Frog Stay Awake.terminal") }
        public var resultFile: URL { folder.appendingPathComponent("result") }
        /// The guide writes its process id here when it starts.
        public var processFile: URL { folder.appendingPathComponent("result.pid") }

        public init(folder: URL) { self.folder = folder }

        /// The guide has no time limit: reading it and editing with visudo take as long as they take. The wait ends
        /// with its result, with its process, or when the task is cancelled.
        public func waitForResult(poll: Duration = .milliseconds(250)) async throws -> Result {
            var guide: (pid: pid_t, started: Int64?)?
            while true {
                try Task.checkCancellation()
                if let result { return result }
                if guide == nil, let pid = process { guide = (pid, ProcessIdentity.processStart(pid)) }
                // A guide that was killed never reports. One that ends in order writes its result first, so a last
                // look after its process is gone cannot miss it.
                if let guide, guide.started == nil || ProcessIdentity.processStart(guide.pid) != guide.started {
                    return result ?? .failed
                }
                try await Task.sleep(for: poll)
            }
        }

        private var result: Result? {
            (try? String(contentsOf: resultFile, encoding: .utf8))
                .flatMap { Result(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }

        private var process: pid_t? {
            (try? String(contentsOf: processFile, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.flatMap { $0 > 0 ? $0 : nil }
        }

        public func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    /// Prepares the guide and opens it in Terminal.
    @MainActor
    public static func open(_ mode: Mode) async throws -> Session {
        let session = try await Task.detached(priority: .userInitiated) { try prepare(mode) }.value
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            session.remove()
            throw SleepSettingError.message("Terminal is required to set up stay-awake access.")
        }
        do {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.addsToRecentItems = false
            _ = try await NSWorkspace.shared.open([session.launcher], withApplicationAt: terminal, configuration: configuration)
            return session
        } catch {
            session.remove()
            throw error
        }
    }

    /// Writes the guide and its Terminal profile to a new private folder in `directory`.
    public static func prepare(_ mode: Mode, directory: URL = FileManager.default.temporaryDirectory) throws -> Session {
        let folder = directory.appendingPathComponent("Frog-power-setup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let session = Session(folder: folder)
        do {
            try Data(script.utf8).write(to: session.script, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: session.script.path)
            let command = "exec " + ["/bin/bash", session.script.path, mode.rawValue, session.resultFile.path]
                .map(shellQuote).joined(separator: " ")
            // A session-only Terminal profile closes this window on success, without changing the default profile or
            // closing other Terminal windows. Terminal's direct-command mode does not parse shell quoting, so the
            // command runs through the shell and then execs the guide, whose exit still ends the session.
            let profile: [String: Any] = ["name": "Frog Stay Awake", "type": "Window Settings",
                                          "CommandString": command, "RunCommandAsShell": false, "shellExitAction": 0,
                                          "rowCount": 24, "columnCount": 100]
            let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
            try data.write(to: session.launcher, options: .atomic)
        } catch {
            session.remove()
            throw error
        }
        return session
    }

    static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
