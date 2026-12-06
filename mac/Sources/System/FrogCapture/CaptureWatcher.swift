public import Foundation

/// Everything the watcher touches outside itself, so tests run it on temp folders, a fake clock and fake events.
public struct CaptureEnvironment: Sendable {
    public var location: any CaptureLocationSource
    public var events: any FileEventSource
    public var probe: any CaptureFileProbe
    /// Under which screencaptureui keeps a screenshot while its thumbnail floats (resolved).
    public var temporaryRoot: URL
    public var settle: WriteSettle
    public var sleep: WriteSettle.Sleep
    public var now: @Sendable () -> Date

    public init(location: any CaptureLocationSource = SystemCaptureLocation(),
                events: any FileEventSource = FSEventSource(),
                probe: any CaptureFileProbe = LiveFileProbe(),
                temporaryRoot: URL = CaptureEnvironment.systemTemporaryRoot,
                settle: WriteSettle = WriteSettle(),
                sleep: @escaping WriteSettle.Sleep = { try await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.location = location
        self.events = events
        self.probe = probe
        self.temporaryRoot = temporaryRoot.realPath
        self.settle = settle
        self.sleep = sleep
        self.now = now
    }

    /// `TemporaryItems` in this user's temporary folder, where `screencaptureui` creates its
    /// `NSIRD_screencaptureui_…` folders. Watching only it, not the whole temporary folder, keeps other apps' temporary
    /// files from waking Frog.
    public static var systemTemporaryRoot: URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let base = length > 0
            ? URL(fileURLWithPath: String(decoding: buffer.prefix(length - 1).map(UInt8.init(bitPattern:)), as: UTF8.self), isDirectory: true)
            : URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.realPath.appendingPathComponent("TemporaryItems", isDirectory: true)
    }
}

/// Watches the save folder and screencaptureui's temporary folder while anyone listens, and reports each new capture
/// once it is fully written. Runs on its own actor; the event callbacks only hand paths over.
public actor CaptureWatcher {
    private let environment: CaptureEnvironment

    private var subscribers: [UUID: AsyncStream<CapturedFile>.Continuation] = [:]
    /// Streams that ended before their subscription reached the actor.
    private var endedEarly: Set<UUID> = []

    private var fileWatch: (any CaptureSubscription)?
    private var locationWatch: (any CaptureSubscription)?
    private var current: CaptureLocation?
    /// Bumped on every start and stop, so a late callback or write from an earlier run changes nothing.
    private var run = 0
    /// Bumped whenever the folders are watched anew, so a late event from an old stream changes nothing.
    private var stream = 0
    /// Files already handled (by path), with when, so each copy counts once.
    private var seen: [String: Date] = [:]
    private var pending: [String: Task<Void, Never>] = [:]

    public init(environment: CaptureEnvironment = CaptureEnvironment()) {
        self.environment = environment
    }

    isolated deinit {
        stop()
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    public var isRunning: Bool { fileWatch != nil }
    public var subscriberCount: Int { subscribers.count }
    /// The folders being watched now: the temporary root and the save folder.
    public var watchedFolders: [URL] {
        guard isRunning, let current else { return [] }
        return [environment.temporaryRoot, current.folder]
    }

    // MARK: Subscribers

    public nonisolated func captures() -> AsyncStream<CapturedFile> {
        let (stream, continuation) = AsyncStream.makeStream(of: CapturedFile.self, bufferingPolicy: .bufferingNewest(16))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        Task { await self.subscribe(id, continuation) }
        return stream
    }

    private func subscribe(_ id: UUID, _ continuation: AsyncStream<CapturedFile>.Continuation) {
        if endedEarly.remove(id) != nil { return }
        subscribers[id] = continuation
        if fileWatch == nil { start() }
    }

    private func unsubscribe(_ id: UUID) {
        if subscribers.removeValue(forKey: id) == nil { endedEarly.insert(id) }
        if subscribers.isEmpty { stop() }
    }

    // MARK: Start and stop

    private func start() {
        run += 1
        let run = run
        locationWatch = environment.location.watch { [weak self] in
            Task { await self?.locationMayHaveChanged(run: run) }
        }
        let location = environment.location.current()
        current = location
        // FSEvents needs the folder to exist; screencaptureui would create it anyway.
        try? FileManager.default.createDirectory(at: environment.temporaryRoot, withIntermediateDirectories: true)
        watchFolders(location.folder)
    }

    private func stop() {
        run += 1
        fileWatch?.cancel(); fileWatch = nil
        locationWatch?.cancel(); locationWatch = nil
        pending.values.forEach { $0.cancel() }
        pending = [:]
        seen = [:]
        current = nil
    }

    private func watchFolders(_ folder: URL) {
        fileWatch?.cancel()
        stream += 1
        let stream = stream
        fileWatch = environment.events.watch([environment.temporaryRoot, folder]) { [weak self] paths in
            Task { await self?.handle(paths, stream: stream) }
        }
    }

    /// Reads the preferences again and follows a new save folder.
    func locationMayHaveChanged(run: Int? = nil) {
        guard isRunning, run == nil || run == self.run else { return }
        let location = environment.location.current()
        guard location != current else { return }
        let folderChanged = location.folder != current?.folder
        current = location
        if folderChanged { watchFolders(location.folder) }
    }

    // MARK: Events

    /// Looks at changed files and reports the captures among them once they are written. Internal for tests.
    func handle(_ paths: [String], stream: Int? = nil) {
        guard isRunning, stream == nil || stream == self.stream else { return }
        let now = environment.now()
        seen = seen.filter { now.timeIntervalSince($0.value) < 120 }
        for path in paths {
            guard seen[path] == nil, pending[path] == nil else { continue }
            let url = URL(fileURLWithPath: path)
            guard CaptureRules.kind(of: url) != nil, !url.lastPathComponent.hasPrefix(".") else { continue }
            // A screenshot is being taken: the save folder is read again in case it just changed, since cfprefsd may
            // write the preferences file late.
            if CaptureRules.isInTemporaryFolder(url, temporaryRoot: environment.temporaryRoot) {
                locationMayHaveChanged()
            }
            guard let current, let info = environment.probe.info(url),
                  let file = CaptureRules.classify(url, info: info, temporaryRoot: environment.temporaryRoot,
                                                   saveFolder: current.folder, namePrefix: current.namePrefix, now: now)
            else { continue }
            seen[path] = now
            let environment = environment
            let run = run
            pending[path] = Task { [weak self] in
                let written = await environment.settle.waitUntilWritten(file, probe: environment.probe, sleep: environment.sleep)
                await self?.finish(path, file: file, written: written, run: run)
            }
        }
    }

    private func finish(_ path: String, file: CapturedFile, written: Bool, run: Int) {
        guard run == self.run else { return }
        pending[path] = nil
        guard written else {
            // Moved away or never finished: a later event for the same path may try again.
            seen[path] = nil
            return
        }
        let reported = CapturedFile(url: file.url, kind: file.kind, isTemporary: file.isTemporary,
                                    finalURL: file.finalURL, date: environment.now())
        for continuation in subscribers.values { continuation.yield(reported) }
    }

    /// Waits for every capture being written to be reported. For tests.
    func settled() async {
        while let task = pending.values.first {
            await task.value
        }
    }

    // MARK: Reads

    public func location() -> CaptureLocation {
        if isRunning, let current { return current }
        return environment.location.current()
    }

    /// The newest marked screenshot in the save folder.
    public func latestScreenshot() -> CapturedFile? {
        let folder = location().folder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? []
        var latest: (url: URL, created: Date)?
        for url in files where CaptureRules.kind(of: url) == .screenshot {
            guard let info = environment.probe.info(url), info.isRegularFile, info.size > 0, info.hasScreenCaptureMark else { continue }
            let created = info.created ?? .distantPast
            if created > latest?.created ?? .distantPast { latest = (url, created) }
        }
        guard let latest else { return nil }
        return CapturedFile(url: latest.url, kind: .screenshot, isTemporary: false, finalURL: latest.url, date: environment.now())
    }
}
