import AppKit
import Foundation

/// The real power service. Building it is cheap: it watches power sources and sleep only while someone observes,
/// and the lid-closed setting reads nothing until it is used or a marker from a crash asks for cleanup.
@MainActor
public final class LivePowerService: PowerService {
    public let lidClosedSleep: LidClosedSleep
    private let backend: any AssertionBackend
    private let sourceObservers = Observers<PowerSources?>()
    private let sleepObservers = Observers<SleepWakeEvent>()
    private var notifier: PowerSourceNotifier?
    private var sleepTokens: [any NSObjectProtocol] = []
    private var readTask: Task<Void, Never>?
    private var pendingRescan = false
    private let readSources: @Sendable () -> PowerSources?

    public init(backend: any AssertionBackend = IOKitAssertionBackend(), lidClosedSleep: LidClosedSleep = LidClosedSleep()) {
        self.backend = backend
        self.lidClosedSleep = lidClosedSleep
        self.readSources = { PowerSources.read() }
    }

    init(backend: any AssertionBackend = IOKitAssertionBackend(), lidClosedSleep: LidClosedSleep = LidClosedSleep(),
         readSources: @escaping @Sendable () -> PowerSources?) {
        self.backend = backend
        self.lidClosedSleep = lidClosedSleep
        self.readSources = readSources
    }

    isolated deinit {
        notifier?.invalidate()
        notifier = nil
        readTask?.cancel()
        readTask = nil
        let center = NSWorkspace.shared.notificationCenter
        sleepTokens.forEach(center.removeObserver)
        sleepTokens = []
    }

    /// At launch, before any feature starts: restores sleep if an earlier run of Frog left the lid-closed setting on.
    /// Costs one file check when there is nothing to restore.
    public func recoverAtLaunch() {
        lidClosedSleep.start()
    }

    public func holdAwake(screen: Bool, reason: String) -> AwakeHold {
        AwakeHold(screen: screen, reason: reason, backend: backend)
    }

    public func powerSources() async -> PowerSources? {
        let readSources = readSources
        return await Task.detached(priority: .utility) { readSources() }.value
    }

    public func observePowerSources(_ handler: @escaping @MainActor (PowerSources?) -> Void) -> PowerObservation {
        sourceObservers.add(handler) { [weak self] in self?.updateSourceWatching() }
    }

    public func observeSleepWake(_ handler: @escaping @MainActor (SleepWakeEvent) -> Void) -> PowerObservation {
        sleepObservers.add(handler) { [weak self] in self?.updateSleepWatching() }
    }

    public func prepareToQuit() async -> Bool {
        await lidClosedSleep.prepareToQuit()
    }

    private func updateSourceWatching() {
        if sourceObservers.isEmpty {
            notifier?.invalidate()
            notifier = nil
            readTask?.cancel()
            readTask = nil
            pendingRescan = false
        } else if notifier == nil {
            notifier = PowerSourceNotifier { [weak self] in
                MainActor.assumeIsolated { self?.sourcesChanged() }
            }
        }
    }

    /// IOKit posts several changes in a row (charge, time remaining); one read answers them all, and any change that
    /// arrives while a read is in flight triggers one follow-up read so transitions are never dropped.
    func sourcesChanged() {
        if readTask != nil {
            pendingRescan = true
            return
        }
        startSourceRead()
    }

    private func startSourceRead() {
        let readSources = readSources
        readTask = Task { [weak self] in
            let sources = await Task.detached(priority: .utility) { readSources() }.value
            guard let self, !Task.isCancelled else { return }
            self.readTask = nil
            self.sourceObservers.send(sources)
            if self.pendingRescan {
                self.pendingRescan = false
                if !self.sourceObservers.isEmpty {
                    self.startSourceRead()
                }
            }
        }
    }

    private func updateSleepWatching() {
        let center = NSWorkspace.shared.notificationCenter
        if sleepObservers.isEmpty {
            sleepTokens.forEach(center.removeObserver)
            sleepTokens = []
        } else if sleepTokens.isEmpty {
            let pairs: [(Notification.Name, SleepWakeEvent)] = [(NSWorkspace.willSleepNotification, .willSleep),
                                                                (NSWorkspace.didWakeNotification, .didWake)]
            sleepTokens = pairs.map { name, event in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sleepObservers.send(event) }
                }
            }
        }
    }
}
