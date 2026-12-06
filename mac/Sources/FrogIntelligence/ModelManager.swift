public import Foundation
public import FrogCore
public import Observation
import Synchronization

/// Models in one place: the catalog and its downloads, the providers and their keys, the choice of model per use and
/// the unload delays. The Models page reads it; the language and speech services share its settings.
///
/// Register it under `ModelManager.self`, and the services under their protocols (`Intelligence.register`).
@MainActor
@Observable
public final class ModelManager {
    public enum DownloadState: Equatable, Sendable {
        case notDownloaded
        case downloading(DownloadProgress)
        /// Stopped part-way; its files are kept for resuming.
        case unfinished
        case installed
    }

    public enum CheckState: Equatable, Sendable { case checking, finished(ModelFileCheck) }

    public let settings: SettingsBox<ModelsSettings>
    public private(set) var installed: Set<String> = []
    public private(set) var unfinished: Set<String> = []
    public private(set) var progress: [String: DownloadProgress] = [:]
    public private(set) var errors: [String: String] = [:]
    public private(set) var checks: [String: CheckState] = [:]
    /// What each downloaded model's folder takes on disk, once measured.
    public private(set) var diskUse: [String: Int64] = [:]
    /// Models loaded in FrogInference, as of the last status.
    public private(set) var loaded: [String] = []
    /// Memory FrogInference uses, as of the last status; nil when it isn't running.
    public private(set) var serviceMemory: UInt64?
    public private(set) var systemLanguage: ModelAvailability = .available
    public private(set) var systemSpeech: ModelAvailability = .available
    /// Providers that currently have a saved API key in Keychain (cached in memory so `hasKey` never blocks `@MainActor`).
    public private(set) var providersWithKeys: Set<UUID> = []

    @ObservationIgnored let state: IntelligenceState
    @ObservationIgnored let credentials: any CredentialStore
    @ObservationIgnored let folder: ModelFolder
    @ObservationIgnored let local: LocalInference
    @ObservationIgnored private let downloader: ModelDownloader
    @ObservationIgnored private let cloud: CloudLanguageClient
    @ObservationIgnored private let system: any SystemLanguageBackend
    @ObservationIgnored private let systemSpeechAvailability: @Sendable () async -> ModelAvailability
    @ObservationIgnored private var downloads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var discarding: Set<String> = []
    @ObservationIgnored private var repairing: Set<String> = []
    @ObservationIgnored private var inventoryTask: Task<Void, Never>?
    @ObservationIgnored private var keyCacheTask: Task<Void, Never>?
    @ObservationIgnored private var pendingKeyChanges: [UUID: Bool] = [:]
    @ObservationIgnored private let log = Log(category: "models")

    init(settings: SettingsBox<ModelsSettings>, state: IntelligenceState, credentials: any CredentialStore,
         folder: ModelFolder, local: LocalInference, downloads: any DownloadTransport, http: any HTTPTransport,
         system: any SystemLanguageBackend, freeSpace: (@Sendable (URL) -> Int64?)? = nil,
         systemSpeechAvailability: @escaping @Sendable () async -> ModelAvailability = { await AppleSpeech.availability(language: nil) }) {
        self.settings = settings
        self.state = state
        self.credentials = credentials
        self.folder = folder
        self.local = local
        var downloader = ModelDownloader(transport: downloads, folder: folder)
        if let freeSpace { downloader.freeSpace = freeSpace }
        self.downloader = downloader
        cloud = CloudLanguageClient(transport: http)
        self.system = system
        self.systemSpeechAvailability = systemSpeechAvailability
        state.update(settings.value)
        observeSettings()
        refreshInventory()
        refreshKeyStatus()
    }

    // MARK: Settings

    /// Pushes every settings change to the services and the unload timers.
    private func observeSettings() {
        withObservationTracking {
            _ = settings.value
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                applySettings()
                observeSettings()
            }
        }
    }

    func applySettings() {
        let value = settings.value
        state.update(value)
        let residency = local.residency
        Task { await residency.setDelays(language: value.unloadDelay, speech: value.effectiveSpeechUnloadDelay) }
    }

    public func choice(for use: ModelUse) -> LanguageModelRef? { settings.value.choice(for: use) }

    public func setChoice(_ ref: LanguageModelRef?, for use: ModelUse) {
        settings.value.setChoice(ref, for: use)
        applySettings()
    }

    public func setDictationModel(_ ref: SpeechModelRef?) {
        settings.value.dictation = ref
        applySettings()
    }

    public func setUnloadDelay(_ seconds: Int) {
        settings.value.unloadDelay = ModelsSettings.clamp(seconds)
        applySettings()
    }

    /// nil follows the language model's delay.
    public func setSpeechUnloadDelay(_ seconds: Int?) {
        settings.value.speechUnloadDelay = seconds.map(ModelsSettings.clamp)
        applySettings()
    }

    // MARK: Catalog

    /// The models the page lists: the shown ones, and any downloaded, unfinished or chosen.
    public var visibleModels: [LocalModel] {
        let value = settings.value
        var chosen: Set<String> = []
        for ref in [value.writing, value.explain] { if case .local(let id) = ref { chosen.insert(id) } }
        if case .local(let id) = value.dictation { chosen.insert(id) }
        let visible = LocalModel.shownIDs.union(installed).union(unfinished).union(chosen).union(progress.keys)
        return LocalModel.catalog.filter { visible.contains($0.id) }
    }

    public var hiddenModels: [LocalModel] {
        let shown = Set(visibleModels.map(\.id))
        return LocalModel.catalog.filter { !shown.contains($0.id) }
    }

    public func downloadState(_ id: String) -> DownloadState {
        if let progress = progress[id] { return .downloading(progress) }
        if installed.contains(id) { return .installed }
        if unfinished.contains(id) { return .unfinished }
        return .notDownloaded
    }

    /// Reads the model folder again (off the main actor) and measures what each model takes.
    public func refreshInventory() {
        let folder = folder
        inventoryTask?.cancel()
        inventoryTask = Task {
            let (installed, unfinished, sizes) = await Task.detached(priority: .utility) {
                let installed = Set(LocalModel.catalog.map(\.id).filter(folder.isInstalled))
                let unfinished = Set(LocalModel.catalog.map(\.id).filter(folder.isUnfinished))
                let sizes = Dictionary(uniqueKeysWithValues: installed.map { ($0, folder.allocatedSize($0)) })
                return (installed, unfinished, sizes)
            }.value
            guard !Task.isCancelled else { return }
            // Downloads under way own their entries.
            self.installed = installed.subtracting(downloads.keys)
            self.unfinished = unfinished.subtracting(downloads.keys)
            if sizes != diskUse { diskUse = sizes }
        }
    }

    func waitForInventory() async { await inventoryTask?.value }

    // MARK: Downloads

    /// Starts or resumes a download. Its row shows the progress; a failure keeps the files for the next attempt.
    public func download(_ id: String) {
        guard let model = LocalModel.find(id), downloads[id] == nil, !installed.contains(id) else { return }
        errors[id] = nil
        checks[id] = nil
        progress[id] = DownloadProgress(bytesReceived: 0, bytesExpected: model.downloadBytes)
        let downloader = downloader
        let shown = ShownProgressBox()
        downloads[id] = Task {
            do {
                try await downloader.download(model) { update in
                    // A download reports many times a second; the row redraws only for a new percent, every half second.
                    guard shown.shouldShow(update) else { return }
                    Task { @MainActor in
                        guard self.downloads[id] != nil else { return }
                        self.progress[id] = update
                    }
                }
                installed.insert(id)
                unfinished.remove(id)
                log.info("Downloaded \(id)")
            } catch {
                if discarding.contains(id) {
                    await Self.remove(folder.directory(id))
                    unfinished.remove(id)
                } else {
                    if folder.isUnfinished(id) { unfinished.insert(id) }
                    if !(error is CancellationError) { errors[id] = error.localizedDescription }
                }
            }
            downloads[id] = nil
            progress[id] = nil
            discarding.remove(id)
            refreshInventory()
        }
    }

    /// Cancelling is the person's decision against this download: its files go too.
    public func cancelDownload(_ id: String) {
        guard let task = downloads[id] else { return }
        discarding.insert(id)
        task.cancel()
    }

    /// Removes what an unfinished download left behind, and only that.
    public func discardDownload(_ id: String) {
        guard downloads[id] == nil, folder.isUnfinished(id) else { return }
        let directory = folder.directory(id)
        Task {
            await Self.remove(directory)
            unfinished.remove(id)
            errors[id] = nil
        }
    }

    public func waitForDownload(_ id: String) async { await downloads[id]?.value }

    /// Deletes a downloaded model after unloading it from FrogInference. Choices that used it go back to the default.
    public func delete(_ id: String) async {
        guard downloads[id] == nil, !repairing.contains(id) else { return }
        if let model = LocalModel.find(id) {
            let kind: ModelSpec.Kind = model.kind == .language ? .language : .speech
            if await local.residency.isHeld(kind) {
                errors[id] = "\(model.name) is in use right now. Wait for it to finish, then delete it."
                return
            }
            await local.residency.unloadNow([kind])
        }
        await Self.remove(folder.directory(id))
        installed.remove(id)
        unfinished.remove(id)
        errors[id] = nil
        checks[id] = nil
        diskUse[id] = nil
        var value = settings.value
        var changed = false
        for use in [ModelUse.writing, .explain] where value.choice(for: use) == .local(id: id) {
            value.setChoice(nil, for: use)
            changed = true
        }
        if value.dictation == .local(id: id) {
            value.dictation = nil
            changed = true
        }
        if changed {
            settings.value = value
            applySettings()
        }
        await refreshStatus()
    }

    /// Checks a downloaded model's files (sizes and SHA-256) off the main actor.
    public func checkFiles(_ id: String) {
        guard let model = LocalModel.find(id), installed.contains(id), checks[id] != .checking else { return }
        checks[id] = .checking
        let folder = folder
        Task {
            let result = await Task.detached(priority: .userInitiated) { folder.check(model) }.value
            guard checks[id] == .checking else { return }
            checks[id] = .finished(result)
        }
    }

    /// Fetches again what a check found missing or damaged; the rest is kept.
    public func repair(_ id: String) async {
        guard case .finished(let check) = checks[id], !check.passed,
              downloads[id] == nil, !repairing.contains(id) else { return }
        repairing.insert(id)
        defer { repairing.remove(id) }
        if let model = LocalModel.find(id) {
            let kind: ModelSpec.Kind = model.kind == .language ? .language : .speech
            if await local.residency.isHeld(kind) {
                errors[id] = "\(model.name) is in use right now. Wait for it to finish, then try again."
                return
            }
            await local.residency.unloadNow([kind])
        }
        checks[id] = nil
        let directory = folder.directory(id)
        let marker = folder.markerURL(id)
        let manifest = folder.manifestURL(id)
        await Task.detached {
            try? Data().write(to: marker)
            try? FileManager.default.removeItem(at: manifest)
            for path in check.damaged { try? FileManager.default.removeItem(at: directory.appendingPathComponent(path)) }
        }.value
        installed.remove(id)
        download(id)
    }

    nonisolated private static func remove(_ folder: URL) async {
        await Task.detached(priority: .utility) {
            do { try FileManager.default.removeItem(at: folder) } catch CocoaError.fileNoSuchFile {} catch {}
        }.value
    }

    // MARK: Residency

    /// Unloads every local model now.
    public func unloadAll() async {
        await local.residency.unloadNow()
        await refreshStatus()
    }

    /// Asks FrogInference what it holds, without starting it when nothing is loaded.
    public func refreshStatus() async {
        guard !(await local.residency.residentKinds.isEmpty) else {
            loaded = []
            serviceMemory = nil
            return
        }
        do {
            let status = try await local.client.status(timeout: .seconds(3))
            loaded = status.loadedModels
            serviceMemory = status.memoryFootprint
        } catch {
            loaded = []
            serviceMemory = nil
        }
    }

    // MARK: Apple's models

    public func refreshSystemAvailability() async {
        systemLanguage = system.availability()
        systemSpeech = await systemSpeechAvailability()
    }

    // MARK: Providers

    public var providers: [ProviderConfiguration] { settings.value.providers }

    public func hasKey(_ provider: UUID) -> Bool { providersWithKeys.contains(provider) }

    /// Loads which saved providers have a Keychain key off `@MainActor` so `hasKey(_:)` stays O(1) in memory.
    public func refreshKeyStatus() {
        let credentials = credentials
        let ids = settings.value.providers.map(\.id)
        keyCacheTask?.cancel()
        pendingKeyChanges = [:]
        keyCacheTask = Task {
            let found = await Task.detached(priority: .utility) {
                var result: Set<UUID> = []
                for id in ids {
                    if ((try? credentials.read(id)) ?? nil) != nil {
                        result.insert(id)
                    }
                }
                return result
            }.value
            guard !Task.isCancelled else { return }
            var merged = found
            for (id, present) in self.pendingKeyChanges {
                if present { merged.insert(id) } else { merged.remove(id) }
            }
            self.providersWithKeys = merged
            self.pendingKeyChanges = [:]
            self.keyCacheTask = nil
        }
    }

    func waitForKeys() async { await keyCacheTask?.value }

    private func recordKeyPresence(_ present: Bool, for id: UUID) {
        if present {
            providersWithKeys.insert(id)
        } else {
            providersWithKeys.remove(id)
        }
        if keyCacheTask != nil {
            pendingKeyChanges[id] = present
        }
    }

    /// Saves a provider and its key. `key` nil keeps the saved key; an empty key removes it.
    public func save(_ provider: ProviderConfiguration, key: String?) throws {
        _ = try ProviderRequest.endpoint(provider)
        if let key {
            if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try credentials.delete(provider.id)
                recordKeyPresence(false, for: provider.id)
            } else {
                try credentials.save(key, for: provider.id)
                recordKeyPresence(true, for: provider.id)
            }
        }
        if let index = settings.value.providers.firstIndex(where: { $0.id == provider.id }) {
            settings.value.providers[index] = provider
        } else {
            settings.value.providers.append(provider)
        }
        applySettings()
    }

    /// Removes a provider and its key. Choices that used it go back to the default.
    public func delete(provider id: UUID) throws {
        try credentials.delete(id)
        recordKeyPresence(false, for: id)
        var value = settings.value
        value.providers.removeAll { $0.id == id }
        for use in [ModelUse.writing, .explain] {
            if case .provider(let provider, _) = value.choice(for: use), provider == id { value.setChoice(nil, for: use) }
        }
        if case .provider(let provider, _) = value.dictation, provider == id { value.dictation = nil }
        settings.value = value
        applySettings()
    }

    /// Sends a short request with these settings. `key` nil uses the saved key; an empty/whitespace key sends no key.
    public func test(_ provider: ProviderConfiguration, key: String?) async throws -> String {
        let resolvedKey = try await resolvedAPIKey(for: provider.id, override: key)
        return try await cloud.test(provider: provider, apiKey: resolvedKey)
    }

    /// Lists a server's models (Ollama, LM Studio, OpenRouter, compatible servers).
    /// `key` nil uses the saved key; an empty/whitespace key sends no key.
    public func discoverModels(_ provider: ProviderConfiguration, key: String?) async throws -> [ProviderModel] {
        let resolvedKey = try await resolvedAPIKey(for: provider.id, override: key)
        return try await cloud.models(provider: provider, apiKey: resolvedKey)
    }

    private func resolvedAPIKey(for providerID: UUID, override key: String?) async throws -> String? {
        if let key {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let credentials = credentials
        return try await Task.detached(priority: .userInitiated) {
            try credentials.read(providerID)
        }.value
    }

    /// The language models to choose from, by source.
    public var languageChoices: [(source: String, models: [ResolvedModel])] {
        var groups: [(String, [ResolvedModel])] = [("Apple", [ResolvedModel(ref: .system, source: "Apple Intelligence", name: "Apple Intelligence")])]
        let local = LocalModel.catalog.filter { $0.kind == .language && installed.contains($0.id) }
        if !local.isEmpty {
            groups.append(("On this Mac", local.map { ResolvedModel(ref: .local(id: $0.id), source: "On this Mac", name: $0.name) }))
        }
        for provider in providers where !provider.textModels.isEmpty {
            groups.append((provider.name, provider.textModels.map {
                ResolvedModel(ref: .provider(id: provider.id, model: $0.id), source: provider.name, name: $0.name)
            }))
        }
        return groups
    }

    /// The speech models to choose from, by source.
    public var speechChoices: [(source: String, models: [ResolvedSpeechModel])] {
        var groups: [(String, [ResolvedSpeechModel])] = [("Apple", [ResolvedSpeechModel(ref: .system, source: "Apple", name: "Apple speech recognition")])]
        let local = LocalModel.catalog.filter { $0.kind == .speech && installed.contains($0.id) }
        if !local.isEmpty {
            groups.append(("On this Mac", local.map { ResolvedSpeechModel(ref: .local(id: $0.id), source: "On this Mac", name: $0.name) }))
        }
        for provider in providers where !provider.speechModels.isEmpty {
            groups.append((provider.name, provider.speechModels.map {
                ResolvedSpeechModel(ref: .provider(id: provider.id, model: $0.id), source: provider.name, name: $0.name)
            }))
        }
        return groups
    }

    public func describe(_ ref: LanguageModelRef) -> ResolvedModel {
        LiveLanguageModelService.describe(ref, settings: settings.value)
    }

    public func describe(_ ref: SpeechModelRef) -> ResolvedSpeechModel {
        LiveSpeechService.describe(ref, settings: settings.value)
    }
}

/// Decides which progress updates reach the row: a new whole percent, the verifying step, or a new line every 0.5 s.
struct ShownProgress {
    var last: DownloadProgress?
    var shownAt: TimeInterval = 0

    mutating func shouldShow(_ update: DownloadProgress, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let last, Int(last.fraction * 100) == Int(update.fraction * 100), last.verifying == update.verifying,
           now - shownAt < 0.5 {
            return false
        }
        last = update
        shownAt = now
        return true
    }
}

final class ShownProgressBox: Sendable {
    private let state = Mutex(ShownProgress())
    func shouldShow(_ update: DownloadProgress) -> Bool { state.withLock { $0.shouldShow(update) } }
}
