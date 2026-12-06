import AppKit
import Foundation
import Network
import Observation
import Sparkle

/// Sparkle 2 automatic updates, using Observation instead of Combine. Never starts outside a `.app` bundle or when
/// `FROG_SUPPORT_DIR` is set (tests and `check-launch.py`).
@MainActor
@Observable
final class UpdateService: NSObject, SPUUpdaterDelegate {
    static let shared = UpdateService()

    private(set) var isStarted = false
    private(set) var canCheck = false
    private(set) var automaticChecks = false
    private(set) var automaticDownloads = false
    /// Version Sparkle has downloaded and will install when Frog quits.
    private(set) var readyVersion: String?

    @ObservationIgnored private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )
    @ObservationIgnored private let connectivityRecovery = UpdateConnectivityRecovery()
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    private override init() {
        super.init()
    }

    func start() {
        guard !isStarted,
              Bundle.main.bundleURL.pathExtension == "app",
              ProcessInfo.processInfo.environment["FROG_SUPPORT_DIR"] == nil else { return }
        attachObservations()
        controller.startUpdater()
        isStarted = controller.updater.canCheckForUpdates
        syncState()
        if isStarted, controller.updater.automaticallyChecksForUpdates {
            controller.updater.checkForUpdatesInBackground()
        }
    }

    func check() {
        guard isStarted else { return }
        NSApp?.activate()
        controller.checkForUpdates(nil)
    }

    /// From the menu bar, Frog is not the active app, so activate before opening Sparkle's install window.
    func installReadyUpdate() {
        check()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        guard isStarted else { return }
        if !enabled { connectivityRecovery.cancel() }
        controller.updater.automaticallyChecksForUpdates = enabled
        automaticChecks = controller.updater.automaticallyChecksForUpdates
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        guard isStarted else { return }
        controller.updater.automaticallyDownloadsUpdates = enabled
        automaticDownloads = controller.updater.automaticallyDownloadsUpdates
    }

    private func attachObservations() {
        guard observations.isEmpty else { return }
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.syncState() }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.syncState() }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.syncState() }
            },
        ]
    }

    private func syncState() {
        canCheck = controller.updater.canCheckForUpdates
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        automaticDownloads = controller.updater.automaticallyDownloadsUpdates
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        Task { @MainActor [weak self, weak updater] in
            guard let self, let updater else { return }
            let isAutomatic = updateCheck == .updatesInBackground && updater.automaticallyChecksForUpdates
            self.connectivityRecovery.updateCycleFinished(error: error, isAutomaticCheck: isAutomatic) { [weak updater] in
                guard let updater, updater.automaticallyChecksForUpdates, !updater.sessionInProgress else { return false }
                updater.checkForUpdatesInBackground()
                return true
            }
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping @Sendable () -> Void) -> Bool {
        let version = item.displayVersionString
        Task { @MainActor in
            self.readyVersion = version.isEmpty ? nil : version
        }
        // Sparkle keeps the update: it installs on quit, and checking offers to install and relaunch now.
        return false
    }
}

/// Retries a failed automatic update check once network connectivity returns, instead of waiting a full interval.
@MainActor
final class UpdateConnectivityRecovery {
    typealias Monitor = (@escaping @MainActor (Bool) -> Void) -> (() -> Void)
    private let monitor: Monitor
    private let retryDelay: Duration
    private var stopMonitoring: (() -> Void)?
    private var retryTask: Task<Void, Never>?
    private var generation = 0
    private var waiting = false
    private var retrying = false

    init(retryDelay: Duration = .seconds(5), monitor: Monitor? = nil) {
        self.retryDelay = retryDelay
        self.monitor = monitor ?? { changed in
            let pathMonitor = NWPathMonitor()
            pathMonitor.pathUpdateHandler = { path in
                let connected = path.status == .satisfied
                Task { @MainActor in changed(connected) }
            }
            pathMonitor.start(queue: DispatchQueue(label: "xyz.beffa.frog.updates.connectivity"))
            return { pathMonitor.cancel() }
        }
    }

    isolated deinit {
        stopMonitoring?()
        retryTask?.cancel()
    }

    func updateCycleFinished(error: (any Error)?, isAutomaticCheck: Bool, retry: @escaping @MainActor () -> Bool) {
        let wasRetrying = retrying
        cancel()
        // One recovery attempt per scheduled check; a failing server must not create a retry loop.
        guard !wasRetrying, isAutomaticCheck, Self.isConnectionError(error) else { return }
        waiting = true
        let currentGeneration = generation
        stopMonitoring = monitor { [weak self] connected in
            guard let self, self.waiting, self.generation == currentGeneration else { return }
            self.retryTask?.cancel()
            self.retryTask = nil
            guard connected else { return }
            self.retryTask = Task { @MainActor [weak self] in
                guard let self else { return }
                // A usable route can appear before DNS/Wi-Fi has finished coming online.
                do { try await Task.sleep(for: self.retryDelay) } catch { return }
                guard !Task.isCancelled, self.waiting, self.generation == currentGeneration else { return }
                self.waiting = false
                self.stopMonitoring?()
                self.stopMonitoring = nil
                self.retryTask = nil
                self.retrying = true
                if !retry() { self.retrying = false }
            }
        }
    }

    func cancel() {
        generation += 1
        waiting = false
        retrying = false
        stopMonitoring?()
        stopMonitoring = nil
        retryTask?.cancel()
        retryTask = nil
    }

    static func isConnectionError(_ error: (any Error)?) -> Bool {
        var underlying = error as NSError?
        // Sparkle wraps URLSession errors in multiple feed/download errors.
        for _ in 0..<10 {
            guard let error = underlying else { return false }
            if error.domain == NSURLErrorDomain,
               [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                NSURLErrorDNSLookupFailed].contains(error.code) { return true }
            underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
