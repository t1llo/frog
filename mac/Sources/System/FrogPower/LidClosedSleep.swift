public import FrogCore
public import Foundation
public import Observation

/// "Stay awake with the lid closed": the system-wide `pmset disablesleep` setting, changed through the two
/// passwordless commands the setup guide allows. Only this part of Stay awake needs setup; a plain session holds
/// power assertions (`AwakeHold`) and needs none.
///
/// It reads nothing until it is turned on (`configureFeature(enabled: true)`), and its once-a-minute check runs only
/// while the setting is on. The setting outlives Frog, so before turning it on Frog writes a marker file naming its
/// process; quitting restores sleep, and the next launch (`start()`) restores it after a crash. Never resumes a
/// session by itself.
@MainActor
@Observable
public final class LidClosedSleep {
    public enum AccessState: Equatable, Sendable {
        case checking, ready, needsSetup, unavailable(String)

        public var title: String {
            switch self {
            case .checking: "Checking access…"
            case .ready: "Ready"
            case .needsSetup: "Setup needed"
            case .unavailable: "Could not check access"
            }
        }
    }

    /// Whether sleep is disabled system-wide, by Frog or anything else.
    public private(set) var isEnabled = false
    public private(set) var isBusy = false
    public private(set) var hasReadState = false
    public private(set) var accessState: AccessState = .checking
    public private(set) var isConfiguringAccess = false
    public private(set) var accessNotice: String?
    public private(set) var error: String?
    public private(set) var notice: String?
    /// Frog turned the setting on and has not restored it yet (its marker file exists).
    public private(set) var ownsSession = false
    public private(set) var featureEnabled: Bool

    @ObservationIgnored private let system: any SleepSettingSystem
    @ObservationIgnored public let sessionFile: URL
    @ObservationIgnored private let monitorInterval: Duration
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var quitTask: Task<Bool, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var accessCheck: Task<Void, Never>?
    @ObservationIgnored private var accessRevision = 0
    @ObservationIgnored private var permissionError = false
    /// The error came from reading the setting, not from a change that was asked for, so the next read that works
    /// takes it away again.
    @ObservationIgnored private var readError = false
    @ObservationIgnored private var accessGuide: Task<Void, Never>?
    @ObservationIgnored private let openGuide: @MainActor (SetupGuide.Mode) async throws -> SetupGuide.Session
    @ObservationIgnored private let log = Log(category: "power")

    /// `enabled`: whether it reads the setting from the start. The app starts with it off, until Stay awake's
    /// lid-closed switch is on.
    public init(system: any SleepSettingSystem = NativeSleepSettingSystem(), directory: URL = AppDirectories.support,
                monitorInterval: Duration = .seconds(60), enabled: Bool = false,
                openGuide: @escaping @MainActor (SetupGuide.Mode) async throws -> SetupGuide.Session = { try await SetupGuide.open($0) }) {
        self.system = system
        self.monitorInterval = monitorInterval
        self.openGuide = openGuide
        featureEnabled = enabled
        sessionFile = directory.appendingPathComponent("stay-awake-session.json")
    }

    public var needsQuitCleanup: Bool { ownsSession || isBusy }
    public var needsSetup: Bool { accessState == .needsSetup }
    /// An open guide keeps the setting from being turned on, never from being turned off.
    public var canSwitch: Bool { !isBusy && hasReadState && (isEnabled || !isConfiguringAccess) }

    public func configureFeature(enabled: Bool) {
        featureEnabled = enabled
        if !enabled, !ownsSession, !isBusy {
            monitor?.cancel(); monitor = nil
            // Nothing reads the setting while the feature is off. Do not keep showing a state that is no longer
            // checked, and drop a read that is still under way.
            revision += 1
            if isEnabled { isEnabled = false }
            if hasReadState { hasReadState = false }
        }
        if enabled, started, !hasReadState {
            // The launch cleanup may still be restoring sleep. Follow it instead of replacing it: quitting and
            // disabling the feature wait for `operation`.
            let previous = operation
            operation = Task {
                await previous?.value
                guard !quitting else { return }
                await refresh()
                if !quitting { await refreshAccess() }
            }
        }
    }

    /// For checks nobody asked for: opening the popup and returning to Frog. Each check runs `sudo`, and access that
    /// is ready is checked again before switching on and on the Stay awake page, so only access still to be set up
    /// is looked at here.
    public func refreshAccessUnlessReady() async {
        guard accessState != .ready else { return }
        await refreshAccess()
    }

    public func refreshAccess(force: Bool = false) async {
        guard featureEnabled || ownsSession else { return }
        if force { accessRevision += 1; accessCheck?.cancel(); accessCheck = nil }
        if let accessCheck { await accessCheck.value; return }
        let token = accessRevision
        let check = Task {
            do {
                let allowed = try await system.hasAccess()
                guard !Task.isCancelled, token == accessRevision else { return }
                accessState = allowed ? .ready : .needsSetup
                if allowed, permissionError { error = nil; permissionError = false }
            } catch {
                if !Task.isCancelled, token == accessRevision { accessState = .unavailable(error.localizedDescription) }
            }
        }
        accessCheck = check
        await check.value
        if token == accessRevision { accessCheck = nil }
    }

    /// Opens the Terminal guide. A reset restores sleep first, while the permission still exists.
    public func configureAccess(_ mode: SetupGuide.Mode = .setup) {
        guard !isConfiguringAccess, !quitting else { return }
        isConfiguringAccess = true
        accessNotice = nil
        accessGuide = Task {
            defer { isConfiguringAccess = false }
            do {
                var endedSession = false
                if mode == .reset {
                    await operation?.value
                    guard !Task.isCancelled, !quitting else { return }
                    // The restore runs as `operation`, so quitting and disabling the feature wait for it.
                    endedSession = isEnabled || ownsSession
                    isBusy = true
                    revision += 1
                    let restore = Task { await change(false) }
                    operation = Task { _ = await restore.value }
                    guard await restore.value else {
                        accessNotice = error ?? "Restore sleep before resetting access."
                        return
                    }
                }
                // Quit may have arrived meanwhile. Do not open Terminal as Frog exits.
                guard !quitting else { return }
                // Nor after Cancel: nothing would wait for that window.
                var result: SetupGuide.Result? = .cancelled
                if !Task.isCancelled {
                    let session = try await openGuide(mode)
                    // Only Cancel ends the wait without a result.
                    result = try? await session.waitForResult()
                    session.remove()
                    // Also then: the guide may have changed the rule before the wait ended.
                    await refreshAccess(force: true)
                    await refresh()
                }
                switch result {
                case .success:
                    if mode == .reset {
                        accessNotice = accessState == .ready
                            ? "Frog's access file is empty. Another system rule still allows stay awake." : "Access reset."
                    } else {
                        accessNotice = accessState == .ready
                            ? "Access verified."
                            : "Setup finished, but both power commands are not yet allowed. Review the setup and try again."
                    }
                // Answering no in the reset guide keeps the permission, not the session.
                case .cancelled: accessNotice = endedSession ? "Sleep restored. Access guide cancelled." : "Access guide cancelled."
                // A guide that ends early may have saved the rule already. A reset that fails has removed nothing.
                // Closing the window or Control-C also ends a reset guide this way.
                case .failed:
                    accessNotice = mode == .setup && accessState == .ready
                        ? "Setup did not finish, but both power commands are allowed."
                        : (endedSession ? "Sleep restored. " : "") + "Setup did not finish. Review the Terminal window and try again."
                case nil:
                    accessNotice = (endedSession ? "Sleep restored. " : "")
                        + "Stopped waiting for the guide. Close its Terminal window if it is still open."
                }
            } catch is CancellationError {
            } catch {
                accessNotice = error.localizedDescription
            }
        }
    }

    /// For a guide that never reports back, for example because Terminal could not run it.
    public func cancelAccessGuide() { accessGuide?.cancel() }

    public func waitForAccessGuide() async { await accessGuide?.value }

    /// At launch: restores sleep after a session that an earlier run of Frog did not end. Without a marker it reads
    /// nothing unless the feature is on. Safe to call before any feature starts.
    public func start() {
        guard !started else { return }
        started = true
        let marker = FileManager.default.fileExists(atPath: sessionFile.path)
        guard marker || featureEnabled else { return }
        operation = Task {
            if marker {
                // A marker that cannot be read still says that Frog started a session.
                let previous = try? JSONDecoder().decode(ProcessIdentity.self, from: Data(contentsOf: sessionFile))
                if previous?.runsElsewhere == true {
                    // Another copy of Frog is running and owns this session, for example an installed and a
                    // development build. Show it, do not end it.
                    await refresh()
                } else {
                    ownsSession = true
                    log.info("Restoring sleep after a lid-closed session an earlier run did not end")
                    // A previous process did not finish cleanup. Never resume an enabled session after a crash or
                    // restart.
                    _ = await change(false)
                }
            } else {
                await refresh()
            }
            if !quitting { await refreshAccess() }
            updateMonitoring()
        }
    }

    public func setEnabled(_ enabled: Bool) {
        guard !isBusy, !quitting, hasReadState, !enabled || (featureEnabled && !isConfiguringAccess) else { return }
        isBusy = true
        revision += 1
        operation = Task { _ = await change(enabled) }
    }

    public func waitForOperation() async { await operation?.value }

    /// Ends Frog's own session whenever its marker says Frog turned the setting on, also after a failed read:
    /// `change` reads the setting first. `setEnabled` would skip it while the state is unknown.
    public func restoreOwnSession() async {
        while isBusy, let operation { await operation.value }
        guard ownsSession, !quitting else { return }
        isBusy = true
        revision += 1
        let task = Task { _ = await change(false) }
        operation = task
        await task.value
    }

    public func refresh() async {
        guard !isBusy, !quitting, featureEnabled || ownsSession else { return }
        let token = revision
        defer { updateMonitoring() }
        do {
            let enabled: Bool
            do {
                enabled = try await system.sleepDisabled()
            } catch {
                if token == revision, !isBusy, !quitting { hasReadState = false }
                throw error
            }
            guard token == revision, !isBusy, !quitting else { return }
            isEnabled = enabled
            hasReadState = true
            if !enabled, ownsSession { try clearSession() }
            guard enabled, ownsSession else { clearReadError(); return }
            let battery = try await system.battery()
            guard token == revision, !isBusy, !quitting else { return }
            if battery.isLow {
                setEnabled(false)
                await waitForOperation()
                if !isEnabled { notice = "Low battery · Sleep restored" }
            } else {
                clearReadError()
            }
        } catch {
            if token == revision, !quitting { self.error = error.localizedDescription; readError = true }
        }
    }

    /// Clears a notice the page has shown.
    public func clearNotice() { notice = nil }

    /// Only after everything was read: a battery that still cannot be read keeps its message.
    private func clearReadError() {
        if readError { error = nil; readError = false }
    }

    /// Restores sleep if Frog changed it. False when it could not; Frog stays able to try again.
    public func prepareToQuit() async -> Bool {
        if let quitTask { return await quitTask.value }
        quitting = true
        monitor?.cancel(); monitor = nil
        accessGuide?.cancel()
        let task = Task {
            await operation?.value
            guard ownsSession else { return true }
            let restored = await change(false)
            if !restored { quitting = false; updateMonitoring() }
            return restored
        }
        quitTask = task
        let restored = await task.value
        if quitTask == task { quitTask = nil }
        return restored
    }

    private func change(_ enabled: Bool) async -> Bool {
        isBusy = true
        revision += 1
        error = nil
        permissionError = false
        readError = false
        notice = nil
        defer { isBusy = false; updateMonitoring() }
        do {
            let current = try await system.sleepDisabled()
            isEnabled = current
            hasReadState = true
            if current == enabled {
                if !enabled { try clearSession() }
                return true
            }
            if enabled {
                guard try await system.hasAccess() else { throw SleepSettingError.permission }
                let battery = try await system.battery()
                if battery.isLow { throw SleepSettingError.lowBattery }
                try FileManager.default.createDirectory(at: sessionFile.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                // Save intent first, so a crash between the command and its readback cannot leave an untracked
                // system-wide setting behind.
                try JSONEncoder().encode(ProcessIdentity.current).write(to: sessionFile, options: .atomic)
                ownsSession = true
            }
            try await system.setSleepDisabled(enabled)
            let actual = try await system.sleepDisabled()
            isEnabled = actual
            guard actual == enabled else { throw SleepSettingError.notApplied }
            if enabled { accessState = .ready }
            if !enabled { try clearSession() }
            return true
        } catch {
            self.error = error.localizedDescription
            log.error("Lid-closed setting not changed to \(enabled): \(error.localizedDescription)")
            if case SleepSettingError.permission = error {
                accessRevision += 1
                accessCheck?.cancel(); accessCheck = nil
                permissionError = true
                accessState = .needsSetup
            }
            if let actual = try? await system.sleepDisabled() {
                isEnabled = actual
                hasReadState = true
                if !actual { try? clearSession() }
            } else {
                hasReadState = false
            }
            return false
        }
    }

    private func clearSession() throws {
        if FileManager.default.fileExists(atPath: sessionFile.path) { try FileManager.default.removeItem(at: sessionFile) }
        ownsSession = false
    }

    /// The check runs only while the setting is on, Frog owns a session, or the last read failed: it notices another
    /// tool switching the setting off and an unplugged battery running low. With the setting off, nothing runs.
    private func updateMonitoring() {
        let wanted = !quitting && (featureEnabled || ownsSession) && (ownsSession || isEnabled || !hasReadState)
        if !wanted { monitor?.cancel(); monitor = nil; return }
        guard monitor == nil else { return }
        monitor = Task { [weak self, monitorInterval] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: monitorInterval) } catch { return }
                guard let self else { return }
                if !(self.ownsSession || self.isEnabled || !self.hasReadState) { self.monitor = nil; return }
                await self.refresh()
            }
        }
    }

    isolated deinit {
        monitor?.cancel(); operation?.cancel(); accessCheck?.cancel(); accessGuide?.cancel(); quitTask?.cancel()
    }
}
