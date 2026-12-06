import Darwin
import Foundation
import Observation

/// Everything the App cleaner reads and changes, so the whole page runs against a fixture folder and fakes in tests.
struct CleanerDependencies {
    var roots: CleanerRoots
    var safety: CleanerSafety
    var inspector: AppBundleInspector
    var trash: any CleanerTrash
    var system: any CleanerSystemControl
    var store: CleanerStore
    /// Every app bundle Frog knows, system ones included (they still claim names and IDs).
    var applications: @MainActor () async -> [URL]
    var displayName: @Sendable (URL) -> String
    /// The running Frog's bundle ID. Any `xyz.beffa.frog` app is refused too, so neither the old nor the new Frog
    /// ever offers to remove the other or itself.
    var ownBundleID: String
}

/// The App cleaner's state: the app list, the review of one app, the confirmation, the force-quit question,
/// the removal and its outcome, and Recently moved. Disk work runs off the main actor; this only publishes results.
@MainActor
@Observable
final class CleanerModel {
    enum Phase: Equatable { case idle, scanning, reviewing, removing(done: Int, total: Int) }

    private(set) var apps: [CleanerAppRow] = []
    private(set) var loadingApps = false
    /// How many app bundles the running load found and is reading; nil while it still looks for them.
    private(set) var foundAppCount: Int?
    var search = ""
    var sort: CleanerAppSort = .name
    private(set) var review: CleanerReview?
    private(set) var phase: Phase = .idle
    /// The app whose files a scan is looking for; nil when no scan runs.
    private(set) var scanningApp: AppIdentity?
    var pending: PendingRemoval?
    private(set) var forceQuit: ForceQuitQuestion?
    private(set) var outcome: RemovalOutcome?
    var issue: String?
    private(set) var fullDiskAccess: Bool?
    /// Whether the app under review is running now; read when the review opens and when Frog comes to the front.
    private(set) var reviewedAppRunning = false
    /// Files whose names only resemble the app, never ticked.
    var showPossibleMatches = false {
        didSet { if !showPossibleMatches { untickHidden() } }
    }

    @ObservationIgnored let dependencies: CleanerDependencies

    nonisolated static let notAnApp = "Drop an app from Finder."
    nonisolated static let unreadable = "Frog cannot read this app."
    nonisolated static let appleApp = "Frog leaves Apple's apps alone. Remove them in Finder."
    nonisolated static let frogItself = "Frog cannot remove itself. Quit Frog, then move it to the Trash in Finder."
    nonisolated static let outsideApplications = "Frog removes apps from the Applications folders. Move this one to the Trash in Finder."
    nonisolated static let nothingTicked = "Tick at least one item."
    nonisolated static func installedAgain(_ name: String) -> String { "\(name) is installed again." }
    nonisolated static func didNotQuit(_ name: String) -> String { "\(name) did not quit. Force quit it?" }
    nonisolated static func unsavedChanges(_ name: String) -> String { "Unsaved changes in \(name) may be lost." }
    nonisolated static func noApp(_ query: String) -> String { "No app named \(query) in the Applications folders." }

    /// Every identity the last load inspected, Apple's and Frog's included.
    @ObservationIgnored private var identities: [AppIdentity] = []
    @ObservationIgnored private var identitiesLoaded = false
    @ObservationIgnored private var identityCache: [String: CachedIdentity] = [:]
    /// Bundle sizes, by resolved path, kept while the feature runs and dropped when the app's Info.plist changes.
    @ObservationIgnored private var appSizes: [String: CleanerSize] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var appSizeTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var sizeTask: Task<Void, Never>?
    @ObservationIgnored private var forceQuitAnswer: CheckedContinuation<Bool, Never>?
    /// Changes with `stop`, so work that started before never publishes after it.
    @ObservationIgnored private var generation = 0
    /// Increments for each `reloadApps` run so a cancelled load cannot clobber a newer one's state.
    @ObservationIgnored private var loadToken = 0

    init(dependencies: CleanerDependencies) { self.dependencies = dependencies }

    var isRemoving: Bool {
        if case .removing = phase { return true }
        return false
    }

    // MARK: - App list

    var visibleApps: [CleanerAppRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty ? apps : apps.filter { row in
            let identity = row.identity
            return [identity.name, identity.bundleName, identity.displayName, identity.bundleID].compactMap { $0 }
                .contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return matching.sorted { first, second in
            if sort == .size, first.size?.bytes != second.size?.bytes {
                guard let one = first.size?.bytes else { return false }
                guard let other = second.size?.bytes else { return true }
                return one > other
            }
            return first.identity.name.localizedStandardCompare(second.identity.name) == .orderedAscending
        }
    }

    /// Reads the installed apps again (unchanged bundles come from the cache). Callers that arrive during a load share it.
    func loadApps() async {
        if let loadTask { return await loadTask.value }
        loadingApps = true
        loadToken += 1
        let token = loadToken
        let task = Task { await reloadApps(token: token) }
        loadTask = task
        await task.value
    }

    /// Every identity `loadApps` inspected, system apps included (they still claim IDs and names),
    /// loading them first when needed.
    func allIdentities() async -> [AppIdentity] {
        if !identitiesLoaded { await loadApps() }
        return identities
    }

    /// Measures the listed bundles not measured yet, off the main actor, and publishes them together.
    func measureAppSizes() async {
        if let appSizeTask { return await appSizeTask.value }
        let urls = apps.filter { appSizes[key($0.identity.path)] == nil }.map(\.identity.url)
        guard !urls.isEmpty else { return }
        let generation = self.generation
        let task = Task {
            defer { if generation == self.generation { appSizeTask = nil } }
            guard let sizes = try? await Self.offMain(.utility, { CleanerSizer().measure(urls) }),
                  !Task.isCancelled, generation == self.generation else { return }
            for url in urls { appSizes[key(url.path)] = sizes[url.path] }
            apps = apps.map { row in
                var row = row
                row.size = appSizes[key(row.identity.path)]
                return row
            }
        }
        appSizeTask = task
        await task.value
    }

    private func reloadApps(token: Int) async {
        let generation = self.generation
        defer {
            if generation == self.generation, token == self.loadToken {
                loadingApps = false
                foundAppCount = nil
                loadTask = nil
            }
        }
        let urls = await dependencies.applications()
        guard !Task.isCancelled, generation == self.generation, token == self.loadToken else { return }
        foundAppCount = urls.count
        let context = ListContext(roots: dependencies.roots, safety: dependencies.safety, inspector: dependencies.inspector,
                                  displayName: dependencies.displayName, ownBundleID: dependencies.ownBundleID)
        let cache = identityCache
        guard let found = try? await Self.offMain(.utility, { try Self.inspect(urls, context: context, cache: cache) }),
              !Task.isCancelled, generation == self.generation, token == self.loadToken else { return }
        // A bundle whose Info.plist changed was updated: its size is measured again.
        for (path, entry) in identityCache where found.cache[path]?.stamp != entry.stamp { appSizes[path] = nil }
        identityCache = found.cache
        identities = found.identities
        identitiesLoaded = true
        apps = found.listed.map { CleanerAppRow(identity: $0, size: appSizes[key($0.path)]) }
    }

    // MARK: - Review

    /// For list clicks, drops and the command bar. Refused apps leave the open review as it is.
    func open(_ url: URL) async {
        await runScan { [weak self] in await self?.checkAndScan(url) }
    }

    /// Opens the review of an app Frog has already identified, such as one whose bundle is gone.
    func openReview(of app: AppIdentity, removedApp: Bool) async {
        await runScan { [weak self] in await self?.scan(app, removedApp: removedApp) }
    }

    /// From the command bar: a path or an app's exact name or bundle ID opens its review; anything else
    /// becomes the list's search, so the user picks the app.
    func open(query: String) async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isRemoving else { return }
        if query.contains("/") || query.lowercased().hasSuffix(".app") {
            await open(URL(fileURLWithPath: (query as NSString).expandingTildeInPath))
            return
        }
        func matches(_ identity: AppIdentity) -> Bool {
            [identity.name, identity.displayName, identity.bundleName, identity.bundleID].compactMap { $0 }
                .contains { $0.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        }
        let all = await allIdentities()
        let listed = apps.map(\.identity).filter(matches)
        if listed.count == 1, let app = listed.first {
            await open(app.url)
            return
        }
        closeReview()
        issue = nil
        search = query
        guard listed.isEmpty else { return }
        if let other = all.first(where: matches), let refusal = refusal(for: other) {
            issue = refusal
        } else if visibleApps.isEmpty {
            issue = Self.noApp(query)
        }
    }

    /// The sentence that keeps an app out of the cleaner, or nil when Frog may remove it.
    func refusal(for app: AppIdentity) -> String? {
        Self.refusal(for: app, roots: dependencies.roots, safety: dependencies.safety, ownBundleID: dependencies.ownBundleID)
    }

    func closeReview() {
        scanTask?.cancel(); scanTask = nil
        sizeTask?.cancel(); sizeTask = nil
        review = nil
        scanningApp = nil
        reviewedAppRunning = false
        guard !isRemoving else { return }
        pending = nil
        phase = .idle
    }

    /// Ticking is the user's choice, so any item may be ticked here, shared ones too.
    func toggle(_ id: String) {
        guard var review, review.items.contains(where: { $0.id == id }) else { return }
        if review.selected.remove(id) == nil { review.selected.insert(id) }
        self.review = review
    }

    func setGroup(_ kind: CleanerGroupKind, selected: Bool) {
        guard var review else { return }
        let ids = review.groups(showPossible: showPossibleMatches).first { $0.kind == kind }?.items.map(\.id) ?? []
        if selected { review.selected.formUnion(ids) } else { review.selected.subtract(ids) }
        self.review = review
    }

    /// Ticks or clears every item the review shows, from the footer's one Select all.
    func setAll(selected: Bool) {
        guard var review else { return }
        let ids = review.groups(showPossible: showPossibleMatches).flatMap { $0.items.map(\.id) }
        if selected { review.selected.formUnion(ids) } else { review.selected.subtract(ids) }
        self.review = review
    }

    func refreshFullDiskAccess() async {
        let generation = self.generation
        let granted = await dependencies.system.hasFullDiskAccess()
        guard generation == self.generation else { return }
        fullDiskAccess = granted
        guard var review, review.fullDiskAccess != granted else { return }
        let measuredBefore = review.items.filter(review.measures).count
        review.fullDiskAccess = granted
        self.review = review
        // Access granted in System Settings: the items Frog could not measure get their sizes now, and so do
        // those a measuring still under way had not finished.
        guard review.items.filter(review.measures).count > measuredBefore else { return }
        sizeTask?.cancel(); sizeTask = nil
        measureReviewSizes(review.items.filter { review.measures($0) && review.sizes[$0.id] == nil })
    }

    /// Whether the reviewed app runs now, for the review's "Frog quits it first" notice.
    func refreshRunning() async {
        guard let app = review?.app, review?.removedApp == false else {
            reviewedAppRunning = false
            return
        }
        let found = await dependencies.system.running(bundleIDs: [app.bundleID], inside: nil)
        guard review?.app == app else { return }
        reviewedAppRunning = found.contains { $0.bundleID == app.bundleID }
    }

    /// For tests: waits until the open review's sizes are published.
    func waitForSizes() async { await sizeTask?.value }

    private func runScan(_ work: @escaping @MainActor () async -> Void) async {
        guard !isRemoving else { return }
        scanTask?.cancel()
        let task = Task { await work() }
        scanTask = task
        await task.value
        if scanTask == task { scanTask = nil }
    }

    private func checkAndScan(_ url: URL) async {
        issue = nil
        let url = url.standardizedFileURL
        let inspector = dependencies.inspector, displayName = dependencies.displayName
        let identity: AppIdentity?
        do {
            identity = try await Self.offMain(.userInitiated) { () -> AppIdentity? in
                var isFolder: ObjCBool = false
                guard url.pathExtension.lowercased() == "app", FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder),
                      isFolder.boolValue else { return nil }
                return try inspector.identity(of: url, displayName: displayName(url))
            }
        } catch {
            guard !Task.isCancelled else { return }
            issue = Self.unreadable
            return
        }
        guard !Task.isCancelled else { return }
        guard let identity else {
            issue = Self.notAnApp
            return
        }
        if let refusal = refusal(for: identity) {
            issue = refusal
            return
        }
        await scan(identity, removedApp: false)
    }

    private func scan(_ app: AppIdentity, removedApp: Bool) async {
        sizeTask?.cancel(); sizeTask = nil
        review = nil; pending = nil; outcome = nil; issue = nil
        reviewedAppRunning = false
        phase = .scanning
        scanningApp = app
        defer { if scanningApp == app { scanningApp = nil } }
        let found: CleanerReview?
        do { found = try await leftovers(of: app, removedApp: removedApp) } catch {
            guard !Task.isCancelled else { return }
            phase = .idle
            issue = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        guard let found, !Task.isCancelled else {
            if phase == .scanning, review == nil { phase = .idle }
            return
        }
        fullDiskAccess = found.fullDiskAccess
        review = found
        phase = .reviewing
        measureReviewSizes(found.items)
        await refreshRunning()
    }

    /// The app's bundle and leftovers with the default ticks, publishing nothing. Nil when cancelled.
    private func leftovers(of app: AppIdentity, removedApp: Bool) async throws -> CleanerReview? {
        let granted = await dependencies.system.hasFullDiskAccess()
        guard !Task.isCancelled else { return nil }
        let path = key(app.path)
        let others = await allIdentities().filter { key($0.path) != path }
        guard !Task.isCancelled else { return nil }
        let scanner = LeftoverScanner(roots: dependencies.roots, safety: dependencies.safety, hasFullDiskAccess: granted ?? false)
        var items = try await Self.offMain(.userInitiated) { try scanner.scan(app: app, otherApps: others) }
        if removedApp { items.removeAll { $0.kind == .application } }
        // Group containers hold data other apps of the developer may share, so Frog never ticks them.
        let selected = items.filter { $0.kind == .application || ($0.isPreselected && $0.kind != .groupContainer) }
        return CleanerReview(app: app, removedApp: removedApp, items: items, selected: Set(selected.map(\.id)),
                             sizes: [:], fullDiskAccess: granted)
    }

    /// Containers are not measured without Full Disk Access (`CleanerReview.measures`).
    private func measureReviewSizes(_ items: [CleanerItem]) {
        guard let shown = review else { return }
        let app = shown.app
        let urls = items.filter(shown.measures).map(\.url)
        guard !urls.isEmpty else { return }
        sizeTask = Task {
            defer { if !Task.isCancelled { sizeTask = nil } }
            guard let sizes = try? await Self.offMain(.utility, { CleanerSizer().measure(urls) }),
                  !Task.isCancelled, review?.app == app else { return }
            review?.sizes.merge(sizes) { $1 }
        }
    }

    private func untickHidden() {
        guard var review else { return }
        let shown = Set(review.groups(showPossible: showPossibleMatches).flatMap(\.items).map(\.id))
        let kept = review.selected.intersection(shown)
        guard kept != review.selected else { return }
        review.selected = kept
        self.review = review
    }

    // MARK: - Removal

    func prepareRemoval() async {
        guard let review else { return }
        if review.removedApp, await isInstalledAgain(review.app) {
            issue = Self.installedAgain(review.app.name)
            closeReview()
            return
        }
        await prepare(RemovalRequest(app: review.app, items: review.items, selected: review.selected, purpose: .leftover,
                                     title: review.app.name, sizes: review.sizes))
    }

    /// A removed app whose bundle ID is installed again: its leftovers are the new copy's now.
    private func isInstalledAgain(_ app: AppIdentity) async -> Bool {
        let gone = key(app.path)
        identitiesLoaded = false
        loadTask?.cancel()
        loadTask = nil
        await loadApps()
        return identities.contains { $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame || key($0.path) == gone }
    }

    func prepare(_ request: RemovalRequest) async {
        guard !isRemoving else { return }
        issue = nil
        // The record and the outcome count bytes from the items themselves.
        let items = request.items.map { item in
            var item = item
            if let size = request.sizes[item.id] { item.size = size.bytes }
            return item
        }
        let plan = RemovalPlan.make(app: request.app, items: items, selected: request.selected, purpose: request.purpose,
                                    safety: dependencies.safety, sizes: request.sizes)
        guard !plan.isEmpty else {
            issue = plan.refused.first?.reason ?? Self.nothingTicked
            return
        }
        var appIsRunning = false, helpers = 0
        let generation = self.generation
        if let app = request.app, !plan.quitBundleIDs.isEmpty {
            let running = await dependencies.system.running(bundleIDs: Set(plan.quitBundleIDs),
                                                            inside: plan.removesApp ? app.path : nil)
            guard generation == self.generation, !isRemoving else { return }
            let main = running.filter { $0.bundleID == app.bundleID || $0.bundlePath.map(key) == key(app.path) }
            appIsRunning = !main.isEmpty
            helpers = running.count - main.count
        }
        // Only read, never asked: the sheet says whether macOS will ask, or that Finder will refuse.
        let automation = plan.finderCount > 0 ? await dependencies.trash.finderAutomation() : nil
        guard generation == self.generation, !isRemoving else { return }
        pending = PendingRemoval(request: request, plan: plan,
                                 prompt: RemovalPrompt(plan: plan, appIsRunning: appIsRunning, runningHelpers: helpers,
                                                       finderAutomation: automation))
    }

    func confirmRemoval() async {
        guard let pending, !isRemoving else { return }
        let generation = self.generation, app = pending.request.app
        phase = .removing(done: 0, total: pending.plan.removals.count)
        let result = await makeRemover().perform(pending.plan, title: pending.request.title, confirmForceQuit: { [weak self] running in
            await self?.askForceQuit(running, app: app, generation: generation) ?? false
        }, progress: { [weak self] done, total in
            Task { @MainActor in self?.progressed(done: done, total: total, generation: generation) }
        })
        guard generation == self.generation else { return }
        finish(pending, result)
    }

    func answerForceQuit(_ forceQuit: Bool) {
        self.forceQuit = nil
        let answer = forceQuitAnswer
        forceQuitAnswer = nil
        answer?.resume(returning: forceQuit)
    }

    /// Only before anything ran; a removal under way finishes.
    func cancelRemoval() {
        guard !isRemoving else { return }
        pending = nil
    }

    func dismissOutcome() { outcome = nil }

    private func askForceQuit(_ running: [RunningAppInfo], app: AppIdentity?, generation: Int) async -> Bool {
        guard generation == self.generation, forceQuitAnswer == nil else { return false }
        let name = app?.name ?? running.first?.name ?? ""
        return await withCheckedContinuation { continuation in
            forceQuitAnswer = continuation
            forceQuit = ForceQuitQuestion(title: Self.didNotQuit(name), message: Self.unsavedChanges(name))
        }
    }

    private func progressed(done: Int, total: Int, generation: Int) {
        // Progress hops here in tasks of its own, so a late or out-of-order one never moves the bar back.
        guard generation == self.generation, case .removing(let shown, _) = phase, done > shown else { return }
        phase = .removing(done: done, total: total)
    }

    private func finish(_ pending: PendingRemoval, _ result: RemovalOutcome) {
        // Declining the force quit is a Cancel: back to the review, with no card saying nothing moved.
        let declined = result.cancelled && result.moved.isEmpty && result.failures.isEmpty
        outcome = declined ? nil : result
        self.pending = nil
        phase = .idle
        let moved = result.moved.map(\.original)
        guard !moved.isEmpty else { return }
        func isMoved(_ path: String) -> Bool { moved.contains { path == $0 || path.hasPrefix($0 + "/") } }

        var appMoved = false
        if let app = pending.request.app,
           pending.plan.removals.contains(where: { $0.item.kind == .application && isMoved($0.item.id) }) {
            let path = key(app.path)
            apps.removeAll { key($0.identity.path) == path }
            identities.removeAll { key($0.path) == path }
            identityCache[path] = nil
            appSizes[path] = nil
            appMoved = review.map { key($0.app.path) == path } ?? false
        }
        // Whatever moved leaves the open review, items inside moved folders too.
        guard var review else { return }
        review.items.removeAll { isMoved($0.id) }
        review.selected = review.selected.filter { !isMoved($0) }
        if appMoved {
            // The app is in the Trash. Its items that did not move stay listed and ticked, so the user can try
            // again, for example after allowing Full Disk Access; with none of them left, the list comes back.
            let failed = Set(result.failures.map(\.path))
            guard review.items.contains(where: { failed.contains($0.id) }) else {
                closeReview()
                return
            }
            review.removedApp = true
            reviewedAppRunning = false
        }
        self.review = review
    }

    // MARK: - Recently moved

    /// What Frog moved in the last 30 days, newest first; read when the list opens.
    private(set) var records: [RemovalRecord] = []
    /// By record: the original paths of items that left the Trash since they moved (it was emptied, or they
    /// were dragged out), so the list does not offer to put them back.
    private(set) var missingFromTrash: [UUID: Set<String>] = [:]
    var showsRecent = false
    private(set) var putBackSummary: PutBackSummary?
    /// The record whose items are moving back; nil otherwise.
    private(set) var puttingBack: UUID?

    nonisolated static let recordsUnreadable = "Frog could not read the list of moved items."
    nonisolated static let recordsUnchanged = "Frog could not change the list of moved items."

    /// Reads the records and checks the Trash off the main actor.
    func loadRecords() async {
        let store = dependencies.store, remover = makeRemover(), generation = self.generation
        let read = try? await Self.offMain(.userInitiated) { () -> ([RemovalRecord], [UUID: Set<String>])? in
            guard let records = try? store.records() else { return nil }
            let missing = records.reduce(into: [UUID: Set<String>]()) { missing, record in
                let gone = record.entries.filter { !$0.restored && !remover.isInTrash($0) }.map(\.original)
                if !gone.isEmpty { missing[record.id] = Set(gone) }
            }
            return (records, missing)
        }
        guard generation == self.generation else { return }
        guard let found = read else {
            issue = Self.recordsUnreadable
            return
        }
        records = found.0
        missingFromTrash = found.1
    }

    /// The rows of Recently moved, newest first.
    var recentRows: [RecentlyMovedRow] { records.map { RecentlyMovedRow($0, missing: missingFromTrash[$0.id] ?? []) } }

    /// Moves the record's own items back that Frog may restore; the rest are explained in the summary.
    func putBack(_ id: UUID) async {
        guard puttingBack == nil else { return }
        let store = dependencies.store
        // A removal's outcome may name a record the list was not read for yet, or one that could not be saved.
        var stored = records.first { $0.id == id }
        if stored == nil { stored = (try? await Self.offMain(.userInitiated) { try store.records() })?.first { $0.id == id } }
        guard let record = stored ?? outcome?.record.flatMap({ $0.id == id ? $0 : nil }) else { return }
        let generation = self.generation
        puttingBack = id
        let result = await makeRemover().putBack(record)
        guard generation == self.generation else { return }
        puttingBack = nil
        putBackSummary = PutBackSummary(before: record, after: result.record, failures: result.failures)
        await loadRecords()
        let earlier = Set(record.entries.filter(\.restored).map(\.original))
        let returned = result.record.entries.filter { $0.restored && !earlier.contains($0.original) }
        // An open review no longer lists what is back; the list shows the app again, and opening it reads anew.
        if !returned.isEmpty, review != nil, !isRemoving { closeReview() }
        // An app that came back belongs in the list again.
        if identitiesLoaded, returned.contains(where: { $0.original.lowercased().hasSuffix(".app") }) { await loadApps() }
    }

    /// Forgets the record only; whatever is in the Trash stays there.
    func forget(_ id: UUID) async {
        let store = dependencies.store
        do { try await Self.offMain(.userInitiated) { try store.delete(id: id) } } catch {
            issue = Self.recordsUnchanged
            return
        }
        records.removeAll { $0.id == id }
        missingFromTrash[id] = nil
    }

    func dismissPutBack() { putBackSummary = nil }

    // MARK: - Stop

    /// Called when the feature is turned off: nothing keeps running and nothing stays in memory.
    func stop() {
        generation += 1
        loadToken += 1
        for task in [loadTask, appSizeTask, scanTask, sizeTask] { task?.cancel() }
        loadTask = nil; appSizeTask = nil; scanTask = nil; sizeTask = nil
        answerForceQuit(false)
        review = nil; pending = nil; outcome = nil; issue = nil; scanningApp = nil
        apps = []; identities = []; identitiesLoaded = false; identityCache = [:]; appSizes = [:]
        loadingApps = false; foundAppCount = nil
        fullDiskAccess = nil; reviewedAppRunning = false
        records = []; missingFromTrash = [:]; showsRecent = false; putBackSummary = nil; puttingBack = nil
        search = ""
        phase = .idle
    }

    /// Nothing runs and nothing is kept; for tests of start/stop cycles.
    var isIdle: Bool {
        loadTask == nil && appSizeTask == nil && scanTask == nil && sizeTask == nil && forceQuitAnswer == nil
            && apps.isEmpty && identities.isEmpty && review == nil && pending == nil && records.isEmpty
    }

    // MARK: - Helpers

    private func makeRemover() -> CleanerRemover {
        CleanerRemover(trash: dependencies.trash, system: dependencies.system, store: dependencies.store,
                       safety: dependencies.safety)
    }

    /// Paths compare in the roots' resolved spelling (`/private/var`, not `/var`).
    private func key(_ path: String) -> String { dependencies.roots.resolved(URL(fileURLWithPath: path)).path }

    private struct CachedIdentity: Sendable {
        var stamp: Double
        var identity: AppIdentity
    }

    private struct ListContext: Sendable {
        var roots: CleanerRoots
        var safety: CleanerSafety
        var inspector: AppBundleInspector
        var displayName: @Sendable (URL) -> String
        var ownBundleID: String
    }

    /// Frog's own bundle IDs: the running one and every `xyz.beffa.frog` build (the old app, Frog Next, betas).
    nonisolated static func isFrog(_ bundleID: String, ownBundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return id == ownBundleID.lowercased() || id == "xyz.beffa.frog" || id.hasPrefix("xyz.beffa.frog.")
    }

    nonisolated static func refusal(for app: AppIdentity, roots: CleanerRoots, safety: CleanerSafety,
                                    ownBundleID: String) -> String? {
        if app.isAppleApp || CleanerSafety.isAppleName(app.bundleID) { return appleApp }
        if isFrog(app.bundleID, ownBundleID: ownBundleID) { return frogItself }
        let path = roots.resolved(app.url).path
        guard roots.applicationFolders.contains(where: { CleanerRoots.isInside(path, $0.path, orEqual: false) }) else { return outsideApplications }
        return safety.refusal(for: app.url, purpose: .application)
    }

    /// Inspects each bundle once per change of its Info.plist; unreadable bundles are left out.
    nonisolated private static func inspect(_ urls: [URL], context: ListContext, cache: [String: CachedIdentity]) throws
        -> (identities: [AppIdentity], listed: [AppIdentity], cache: [String: CachedIdentity]) {
        var identities: [AppIdentity] = [], listed: [AppIdentity] = []
        var fresh: [String: CachedIdentity] = [:]
        for url in urls {
            try Task.checkCancellation()
            let url = url.standardizedFileURL
            let path = context.roots.resolved(url).path
            guard fresh[path] == nil, let stamp = infoStamp(url) else { continue }
            let identity: AppIdentity
            if let cached = cache[path], cached.stamp == stamp {
                identity = cached.identity
            } else {
                guard let inspected = try? context.inspector.identity(of: url, displayName: context.displayName(url)) else { continue }
                identity = inspected
            }
            fresh[path] = CachedIdentity(stamp: stamp, identity: identity)
            identities.append(identity)
            if refusal(for: identity, roots: context.roots, safety: context.safety, ownBundleID: context.ownBundleID) == nil {
                listed.append(identity)
            }
        }
        return (identities, listed, fresh)
    }

    /// The Info.plist's modification time, or nil when it is missing.
    nonisolated private static func infoStamp(_ bundle: URL) -> Double? {
        var info = stat()
        guard lstat(bundle.appendingPathComponent("Contents/Info.plist").path, &info) == 0 else { return nil }
        return Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
    }

    /// Runs blocking disk work off the main actor and cancels it with the caller.
    nonisolated static func offMain<T: Sendable>(_ priority: TaskPriority,
                                                 _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: priority) { try work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

/// Apps inside suite folders, such as `/Applications/Adobe Photoshop 2025/Adobe Photoshop 2025.app`, which a
/// look at the top of the Applications folders misses. Up to three folders deep, never inside another app.
enum SuiteApps {
    static func find(in folders: [URL]) -> [URL] {
        var found: [URL] = []
        let manager = FileManager.default
        func walk(_ folder: URL, depth: Int) {
            guard depth <= 3, let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names.sorted() where !name.hasPrefix(".") {
                let url = folder.appendingPathComponent(name, isDirectory: true)
                var info = stat()
                // Links are not followed: a link into another tree is not this folder's app.
                guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
                if name.lowercased().hasSuffix(".app") {
                    if depth > 0 { found.append(url) }
                } else {
                    walk(url, depth: depth + 1)
                }
            }
        }
        for folder in folders { walk(folder, depth: 0) }
        return found
    }
}
