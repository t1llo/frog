import AppKit
import FrogApps
import FrogCore
import FrogKit
import Observation

/// Everything the bar reaches outside itself, as values, so a test builds a bar with fakes in one line.
@MainActor
struct CommandBarDependencies {
    var registry: ActionRegistry
    var apps: AppCatalog
    var settingsIndex: MacSettingsIndex
    var files: any FileSearching
    var system: any SystemCommandPerforming
    var openApp: @MainActor (CatalogApp) async throws -> Void
    var openURL: @MainActor (URL) async throws -> Void
    /// Opens a System Settings pane; false when nothing opened.
    var openSetting: @MainActor (SystemSetting) -> Bool
    var reveal: @MainActor ([URL]) -> Void
    var copy: @MainActor (String) -> Void
    /// The clipboard's current text and whether it carries a secret marker.
    var readClipboard: @MainActor () -> (text: String?, isSecret: Bool) = { (nil, false) }
    /// A learned file as a hit, or nil when it is gone. Runs off the main actor.
    var existingFile: @Sendable (String) -> FileHit?
    var now: @Sendable () -> Date
    /// Waits until the keys that chose a row are up, so an action that types or pastes does not get ⌘ with it.
    var waitForRelease: @MainActor () async -> Void
    var frontmostApp: @MainActor () -> pid_t?
    /// Reads the old app's learned choices, once.
    var legacyChoices: @Sendable () -> CommandChoices?
    /// Something went wrong after the bar closed.
    var report: @MainActor (String) -> Void
    var fileDelay: Duration = .milliseconds(150)
}

/// The command bar's state: the query, the ranked rows, the selection and what Return does. Pure enough to drive in a
/// test without a panel; the view only draws it and forwards keys.
@MainActor
@Observable
final class CommandBarModel {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            queryChanged()
        }
    }
    private(set) var results: [CommandResult] = []
    private(set) var selection = 0
    /// The caption above a row that starts a group, by the row's id: "Suggestions", "Applications", "Results".
    private(set) var headers: [String: String] = [:]
    /// The selected row's actions, listed over the footer by ⌘K.
    private(set) var actionsShown = false
    private(set) var actionSelection = 0
    private(set) var isOpen = false

    @ObservationIgnored let settings: SettingsBox<CommandBarSettings>
    @ObservationIgnored private(set) var dependencies: CommandBarDependencies
    /// Asks whoever shows the bar to hide it; that in turn calls `close()`.
    @ObservationIgnored var requestHide: () -> Void = {}
    @ObservationIgnored private let log = Log(category: "command-bar")

    // MARK: Catalogue

    @ObservationIgnored private var installed: [CatalogApp] = []
    @ObservationIgnored private var appEntries: [CommandEntry] = []
    @ObservationIgnored private var macSettings: [SystemSetting] = SystemSettingsCatalog.defaults
    @ObservationIgnored private var settingEntries: [CommandEntry] = []
    @ObservationIgnored private var actionEntries: [CommandEntry] = []
    /// Pre-trimmed names for text-taking actions (`"translate hello"`), rebuilt only when the registry changes.
    @ObservationIgnored private var actionTextEntries: [(id: ActionID, title: String, symbol: String, names: [String])] = []
    /// What the action entries were built from, so an unchanged registry costs nothing on open.
    @ObservationIgnored private var actionSignature: [String] = []
    @ObservationIgnored private var systemEntries: [CommandEntry] = []
    @ObservationIgnored private var emojiEntries: [CommandEntry] = []
    @ObservationIgnored private var toolEntries: [CommandEntry] = []
    /// Every listed source's rows in order, by id, and their records for the ranking.
    @ObservationIgnored private var entries: [String: CommandEntry] = [:]
    @ObservationIgnored private var records: [SearchRecord] = []
    /// Rows built for the typed text (a calculation, an action given text), listed but not part of the catalogue.
    @ObservationIgnored private var queryEntries: [String: CommandEntry] = [:]
    @ObservationIgnored private var suggestionIDs = Set<String>()
    @ObservationIgnored private var leadingIDs = Set<String>()

    // MARK: Files

    @ObservationIgnored private var fileEntries: [String: CommandEntry] = [:]
    @ObservationIgnored private var fileRecords: [SearchRecord] = []
    @ObservationIgnored private var recentFiles: [FileHit] = []
    @ObservationIgnored private var pickedFiles: [FileHit] = []
    @ObservationIgnored private var learnedFiles: [FileHit] = []
    @ObservationIgnored private var fileTask: Task<Void, Never>?
    @ObservationIgnored private var learnedFileCheck: Task<Void, Never>?

    // MARK: Choosing

    @ObservationIgnored private(set) var choiceIndex: CommandChoiceIndex = .empty
    @ObservationIgnored private var sessionRecents: [String] = []
    @ObservationIgnored private var selectionWasMoved = false
    @ObservationIgnored private var confirmation = CommandConfirmation()
    /// The armed row as it is listed when it is not waiting for its second Return.
    @ObservationIgnored private var armed: CommandResult?
    @ObservationIgnored private var disarming: Task<Void, Never>?
    @ObservationIgnored private var frontApp: pid_t?
    /// Bumped on every `open()`, so a launch still waiting for modifier release never fires behind a freshly opened bar.
    @ObservationIgnored private var openGeneration = 0
    @ObservationIgnored private var warming: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private(set) var delivery: Task<Void, Never>?
    @ObservationIgnored private var deliveries: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var latestDeliveryID: UUID?

    var activeDeliveryCount: Int { deliveries.count }

    init(settings: SettingsBox<CommandBarSettings>, dependencies: CommandBarDependencies) {
        self.settings = settings
        self.dependencies = dependencies
        settingEntries = macSettings.map { settingEntry($0) }
        systemEntries = SystemCommand.allCases.map { systemEntry($0) }
        emojiEntries = EmojiTable.entries.map { emojiEntry($0) }
        toolEntries = makeToolEntries()
    }

    private var sources: CommandBarSettings.Sources { settings.value.sources }
    private var learning: Bool { settings.value.learnChoices }

    // MARK: Lifecycle

    /// Reads the apps and the settings panes in the background, and the old app's choices once, so the first open
    /// lists them.
    func warm() {
        guard warming == nil else { return }
        rebuildChoiceIndex()
        let apps = dependencies.apps, panes = dependencies.settingsIndex, readLegacy = dependencies.legacyChoices
        let needsLegacy = !settings.value.importedLegacyChoices
        warming = Task { [weak self] in
            async let foundApps = apps.load()
            async let foundPanes = panes.load()
            let legacy = needsLegacy ? await Task.detached(priority: .utility) { readLegacy() }.value : nil
            let (installed, settingsPanes) = await (foundApps, foundPanes)
            guard let self, !Task.isCancelled else { return }
            if needsLegacy { importLegacy(legacy) }
            setApps(installed)
            setSettings(settingsPanes)
            checkLearnedFiles()
            warming = nil
        }
    }

    /// For tests: returns once the background reads `warm()` started have landed, and the files of the last search.
    func settled() async {
        await warming?.value
        await refreshing?.value
        await fileTask?.value
        await learnedFileCheck?.value
    }

    /// The icons the opening list shows first, to read before the first open.
    var openingIconKeys: [String] {
        appEntries.prefix(8).compactMap(\.icon.cacheKey) + [SystemSettingsCatalog.fallbackIconPath]
    }

    /// Stops everything the bar started. The caches stay for a later start only in memory.
    func stop() {
        close()
        warming?.cancel(); warming = nil
        refreshing?.cancel(); refreshing = nil
        learnedFileCheck?.cancel(); learnedFileCheck = nil
        for task in deliveries.values { task.cancel() }
        deliveries = [:]
        latestDeliveryID = nil
        delivery = nil
    }

    /// Prepares the rows for a new presentation, before the panel is ordered in, so its first frame lists them.
    func open() {
        isOpen = true
        openGeneration &+= 1
        frontApp = dependencies.frontmostApp()
        // Strengths fade with time: an index built more than an hour ago is built again.
        if dependencies.now().timeIntervalSince(choiceIndex.builtAt) > 3_600 {
            rebuildChoiceIndex()
        }
        rebuildActions()
        rebuildCatalogue()
        queryEntries = [:]
        actionsShown = false
        disarm()
        selectionWasMoved = false
        fileRecords = []; fileEntries = [:]
        addPickedFiles()
        for file in recentFiles { addFile(file) }
        if query.isEmpty {
            updateResults(preserveSelection: false)
            searchFiles()
        } else {
            // Ranks and searches the empty query.
            query = ""
        }
        refresh()
    }

    /// The panel went away: drop what belongs to this presentation.
    func close() {
        guard isOpen else { return }
        isOpen = false
        fileTask?.cancel(); fileTask = nil
        disarm()
        actionsShown = false
        queryEntries = [:]
        fileRecords = []; fileEntries = [:]
        results = []; headers = [:]; selection = 0
    }

    /// Reads the apps again while the bar is shown (a scan younger than a minute answers from memory) and the
    /// registry's actions, and replaces the rows only when something changed.
    private func refresh() {
        refreshing?.cancel()
        let catalog = dependencies.apps
        refreshing = Task { [weak self] in
            let apps = await catalog.load()
            guard let self, !Task.isCancelled, isOpen else { return }
            setApps(apps)
        }
    }

    private func setApps(_ apps: [CatalogApp]) {
        guard apps != installed else { return }
        installed = apps
        appEntries = apps.map { appEntry($0) }
        if isOpen { rebuildCatalogue(); updateResults() }
    }

    private func setSettings(_ panes: [SystemSetting]) {
        guard panes != macSettings else { return }
        macSettings = panes
        settingEntries = panes.map { settingEntry($0) }
        if isOpen { rebuildCatalogue(); updateResults() }
    }

    // MARK: Building rows

    private func rebuildActions() {
        let ownID = CommandBarFeature.info.id
        let listed = dependencies.registry.actions(on: .commandBar).filter { dependencies.registry.owner(of: $0.id) != ownID }
        let signature = listed.map {
            let shortcut = $0.defaultShortcut.map { "\($0.keyCode):\($0.modifiers.rawValue)" } ?? ""
            return "\($0.id)\u{1}\($0.title)\u{1}\($0.subtitle ?? "")\u{1}\($0.keywords.joined(separator: " "))\u{1}\($0.symbol)\u{1}\(shortcut)"
        }
        guard signature != actionSignature else { return }
        actionSignature = signature
        actionEntries = listed.map { actionEntry($0) }
        actionTextEntries = listed.map { action in
            let names = ([action.title] + action.keywords)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return (action.id, action.title, action.symbol, names)
        }
    }

    /// Every source's rows in source order; a row listed twice keeps its first place and its last content.
    private func rebuildCatalogue() {
        var groups: [[CommandEntry]] = []
        if sources.applications { groups.append(appEntries) }
        if sources.commands { groups.append(actionEntries) }
        if sources.system { groups.append(systemEntries) }
        groups.append(toolEntries)
        if sources.emoji { groups.append(emojiEntries) }
        if sources.systemSettings { groups.append(settingEntries) }
        var records: [SearchRecord] = [], entries: [String: CommandEntry] = [:], positions: [String: Int] = [:]
        for entry in groups.joined() {
            if let position = positions[entry.id] { records[position] = entry.record } else {
                positions[entry.id] = records.count
                records.append(entry.record)
            }
            entries[entry.id] = entry
        }
        self.records = records
        self.entries = entries
    }

    private func appEntry(_ app: CatalogApp) -> CommandEntry {
        // The last part of the identifier finds an app too; the rest (`com.`) would match every one.
        let identifier = app.bundleID.split(separator: ".").last.map(String.init) ?? ""
        let record = SearchRecord(id: "app:\(app.path)", title: app.name, subtitle: "Application", keywords: identifier,
                                  symbol: "app", aliases: app.alternativeNames, prominent: true)
        let open = dependencies.openApp, reveal = dependencies.reveal
        return CommandEntry(record: record, kind: .application, icon: .file(key: app.path, fallback: "app"),
                            primary: CommandRun("Open") { try await open(app) },
                            secondary: CommandRun("Show in Finder") { reveal([app.url]) })
    }

    private func actionEntry(_ action: Action) -> CommandEntry {
        let record = SearchRecord(id: "action:\(action.id.rawValue)", title: action.title, subtitle: action.subtitle ?? "",
                                  keywords: action.keywords.joined(separator: " "), symbol: action.symbol)
        let tint = dependencies.registry.owner(of: action.id).flatMap(FrogFeatureTint.optionalTint(for:))
        return CommandEntry(record: record, kind: .command, icon: .symbol(action.symbol, tint),
                            primary: runAction(action.id, text: nil), shortcut: action.defaultShortcut)
    }

    private func runAction(_ id: ActionID, text: String?) -> CommandRun {
        let registry = dependencies.registry
        return CommandRun("Run") { try await registry.run(id, ActionInput(source: .commandBar, text: text)) }
    }

    private func settingEntry(_ setting: SystemSetting) -> CommandEntry {
        let record = SearchRecord(id: setting.id, title: setting.title, subtitle: "System Settings", keywords: setting.keywords,
                                  symbol: setting.symbol, aliases: setting.aliases, queryStyle: .command)
        let open = dependencies.openSetting
        return CommandEntry(record: record, kind: .setting,
                            icon: .file(key: setting.icon?.key ?? SystemSettingsCatalog.fallbackIconPath, fallback: setting.symbol),
                            primary: CommandRun("Open") {
                                guard open(setting) else { throw SystemCommandError.failed("Could not open System Settings.") }
                            })
    }

    private func systemEntry(_ command: SystemCommand) -> CommandEntry {
        let record = SearchRecord(id: command.id, title: command.title, subtitle: command.scope, keywords: command.keywords,
                                  symbol: command.symbol)
        let system = dependencies.system
        return CommandEntry(record: record, kind: .system, icon: .symbol(command.symbol, .gray),
                            primary: CommandRun("Run", confirm: command.confirmation) { [weak self] in
                                try await system.perform(command, frontApp: self?.frontApp)
                            })
    }

    private func emojiEntry(_ emoji: EmojiTable.Emoji) -> CommandEntry {
        let record = SearchRecord(id: "emoji:\(emoji.symbol)", title: emoji.words.capitalized, keywords: "emoji \(emoji.words)",
                                  symbol: "face.smiling")
        let copy = dependencies.copy
        return CommandEntry(record: record, kind: .emoji, icon: .emoji(emoji.symbol),
                            primary: CommandRun("Copy") { copy(emoji.symbol) })
    }

    private func makeToolEntries() -> [CommandEntry] {
        let copy = dependencies.copy, readClipboard = dependencies.readClipboard
        func tool(_ id: String, _ title: String, _ subtitle: String, _ symbol: String, keywords: String = "",
                  run: @escaping @MainActor () throws -> Void) -> CommandEntry {
            CommandEntry(record: SearchRecord(id: "quick:\(id)", title: title, subtitle: subtitle, keywords: keywords, symbol: symbol),
                         kind: .tool, icon: .symbol(symbol, .gray), primary: CommandRun("Copy") { try run() })
        }
        return [
            tool("uuid", "Generate UUID", "Copy a new UUID", "number", keywords: "guid id") {
                copy(UUID().uuidString)
            },
            tool("url", "Clean clipboard URL", "Remove tracking parameters and copy", "link", keywords: "utm tracking strip") {
                let clip = readClipboard()
                guard !clip.isSecret else { throw SystemCommandError.failed("The clipboard holds text marked as sensitive.") }
                guard let cleaned = LinkCleaning.clean(clip.text ?? "") else {
                    throw SystemCommandError.failed("Copy an HTTP or HTTPS URL first.")
                }
                copy(cleaned)
            },
            tool("base64-encode", "Base64 encode clipboard", "Copy the clipboard text as Base64", "lock.doc") {
                let clip = readClipboard()
                guard !clip.isSecret else { throw SystemCommandError.failed("The clipboard holds text marked as sensitive.") }
                guard let text = clip.text, !text.isEmpty else { throw SystemCommandError.failed("Copy some text first.") }
                copy(Base64Text.encoded(text))
            },
            tool("base64-decode", "Base64 decode clipboard", "Copy the decoded text", "lock.open") {
                let clip = readClipboard()
                guard !clip.isSecret else { throw SystemCommandError.failed("The clipboard holds text marked as sensitive.") }
                guard let decoded = Base64Text.decoded(clip.text ?? ""), !decoded.isEmpty else {
                    throw SystemCommandError.failed("The clipboard does not hold Base64 text.")
                }
                copy(decoded)
            },
        ]
    }

    private func fileEntry(_ file: FileHit) -> CommandEntry {
        let id = "file:\(file.path)"
        let record = SearchRecord(id: id, title: file.name, subtitle: file.location, symbol: file.isFolder ? "folder" : "doc")
        let open = dependencies.openURL, reveal = dependencies.reveal, existing = dependencies.existingFile
        return CommandEntry(record: record, kind: .file, icon: .file(key: file.path, fallback: file.isFolder ? "folder" : "doc"),
                            primary: CommandRun("Open") { [weak self] in
                                let exists = await Task.detached(priority: .userInitiated) { existing(id) != nil }.value
                                guard exists else {
                                    // A learned file that has gone is not suggested again.
                                    self?.forget(id)
                                    throw SystemCommandError.failed("\(file.name) is no longer there.")
                                }
                                try await open(file.url)
                            },
                            secondary: CommandRun("Show in Finder") { reveal([file.url]) })
    }

    // MARK: Ranking

    private func queryChanged() {
        guard isOpen else { return }
        disarm()
        actionsShown = false
        if query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
            fileTask?.cancel(); fileTask = nil
            fileRecords = []; fileEntries = [:]
            addPickedFiles()
            for file in recentFiles { addFile(file) }
        }
        updateResults(preserveSelection: false)
        searchFiles()
    }

    private func entry(_ id: String) -> CommandEntry? { entries[id] ?? queryEntries[id] ?? fileEntries[id] }
    private func record(_ id: String) -> SearchRecord? { entries[id]?.record ?? fileEntries[id]?.record }

    private func updateResults(preserveSelection: Bool = true) {
        Perf.measureSync("command bar results") {
            let keep = preserveSelection && selectionWasMoved
            let selectedID = keep && results.indices.contains(selection) ? results[selection].id : nil
            var next = rankedResults()
            if let armed {
                if let index = next.firstIndex(where: { $0.id == armed.id }), let confirm = entry(armed.id)?.primary?.confirm {
                    self.armed = next[index]
                    next[index].record = next[index].record.with(subtitle: confirm)
                } else {
                    disarm()
                }
            }
            if results != next { results = next }
            let nextHeaders = sectionHeaders(next)
            if headers != nextHeaders { headers = nextHeaders }
            let nextSelection = selectedID.flatMap { id in next.firstIndex { $0.id == id } } ?? 0
            if selection != nextSelection { selection = nextSelection }
            selectionWasMoved = keep
        }
    }

    /// Learned rows lead, those picked for this text with their frecency; one may be latched above everything. With
    /// learning off, the rows picked in this session only break ties.
    private func rankedResults() -> [CommandResult] {
        let typed = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var preferred: [SearchRecord] = [], latched: String?, boosts: [String: Double] = [:]
        if learning {
            let suggestions = choiceIndex.suggestions(for: query)
            var listed = Set<String>()
            preferred = (suggestions.leading + choiceIndex.frequentItems(limit: 40)).compactMap { listed.insert($0).inserted ? record($0) : nil }
            latched = suggestions.latched
            if typed { boosts = choiceIndex.frecency(for: query) }
        } else {
            preferred = sessionRecents.compactMap { record($0) }
        }
        if !typed {
            preferred += fileRecords.prefix(4)
            preferred += starterSuggestions()
            preferred += appEntries.prefix(8).map(\.record).filter { entries[$0.id] != nil }
        }
        suggestionIDs = typed ? [] : Set(preferred.map(\.id))
        // Late Spotlight results must not bury an equally good app or command.
        let ranked = CommandSearch.results(records, query: query, preferred: preferred, trailing: typed ? fileRecords : [],
                                           latched: latched, boosts: boosts)
        queryEntries = typed ? leadingEntries() : [:]
        // The answer to a calculation first, then commands given text, in a stable order.
        let leading = queryEntries.values.sorted { lhs, rhs in
            let left = lhs.kind == .calculation ? 0 : 1, right = rhs.kind == .calculation ? 0 : 1
            return left != right ? left < right : lhs.id < rhs.id
        }
        leadingIDs = Set(leading.map(\.id))
        return leading.map { CommandResult(record: $0.record, kind: $0.kind, icon: $0.icon, shortcut: $0.shortcut) }
            + ranked.compactMap { record in entry(record.id).map { CommandResult(record: record, kind: $0.kind, icon: $0.icon, shortcut: $0.shortcut) } }
    }

    /// A mix of what the bar can do before anything is typed or learned: a few commands, so the first rows are not
    /// all apps.
    private func starterSuggestions() -> [SearchRecord] {
        guard sources.commands else { return [] }
        return actionEntries.prefix(3).map(\.record)
    }

    /// The rows for the typed text itself: the answer to a calculation, and each command whose name the text starts
    /// with, given the rest of the text.
    private func leadingEntries() -> [String: CommandEntry] {
        var rows: [String: CommandEntry] = [:]
        if sources.calculator, let answer = QuickCalculation.result(query) {
            let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let copy = dependencies.copy
            let entry = CommandEntry(record: SearchRecord(id: "calculation:\(typed)", title: answer, subtitle: typed, symbol: "equal"),
                                     kind: .calculation, icon: .symbol("equal", .orange),
                                     primary: CommandRun("Copy result") { copy(answer) })
            rows[entry.id] = entry
        }
        if sources.commands, query.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isWhitespace) {
            for action in actionTextEntries {
                guard let argument = ActionText.split(query, names: action.names) else { continue }
                let record = SearchRecord(id: "action-text:\(action.id.rawValue)", title: action.title,
                                          subtitle: "“\(argument.text)”", symbol: action.symbol)
                let tint = dependencies.registry.owner(of: action.id).flatMap(FrogFeatureTint.optionalTint(for:))
                rows[record.id] = CommandEntry(record: record, kind: .command, icon: .symbol(action.symbol, tint),
                                               primary: runAction(action.id, text: argument.text),
                                               learnedID: "action:\(action.id.rawValue)", learnedText: argument.name)
            }
        }
        return rows
    }

    /// A caption over the first row of each group. Before anything is typed: the suggestions, then the catalogue by
    /// kind. With text: what was built for the text first, then the ranked rows under one caption.
    private func sectionHeaders(_ list: [CommandResult]) -> [String: String] {
        let typed = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var headers: [String: String] = [:], previous: String?, suggesting = !typed
        for result in list {
            let group: String
            if suggesting, suggestionIDs.contains(result.id) {
                group = "Suggestions"
            } else {
                suggesting = false
                group = typed && !leadingIDs.contains(result.id) ? "Results" : result.kind.group
            }
            if group != previous { headers[result.id] = group; previous = group }
        }
        return headers
    }

    // MARK: Selection and keys

    func move(by step: Int) {
        if actionsShown {
            let count = selectedActions.count
            actionSelection = min(max(0, count - 1), max(0, actionSelection + step))
            return
        }
        guard !results.isEmpty else { return }
        select(min(results.count - 1, max(0, selection + step)))
    }

    func select(_ index: Int) {
        guard results.indices.contains(index), index != selection else { return }
        selection = index
        selectionWasMoved = true
        actionsShown = false
        if let armed, results[selection].id != armed.id { disarm() }
    }

    /// Escape: closes the actions list, else the bar.
    func cancel() {
        if actionsShown { actionsShown = false } else { requestHide() }
    }

    /// Return, or ⌘Return for the row's second action.
    func submit(secondary: Bool = false) {
        if actionsShown { runAction(actionSelection); return }
        choose(selection, secondary: secondary)
    }

    /// ⌘1 to ⌘9: the row at that place in the list.
    func quickPick(_ number: Int) {
        guard (1...9).contains(number) else { return }
        choose(number - 1, secondary: false)
    }

    /// The selected row's actions: Return's, then ⌘Return's when the row has one.
    var selectedActions: [CommandRowAction] {
        guard results.indices.contains(selection), let entry = entry(results[selection].id) else { return [] }
        var actions: [CommandRowAction] = []
        if let primary = entry.primary { actions.append(CommandRowAction(title: primary.title, keys: "↩", secondary: false)) }
        if let secondary = entry.secondary { actions.append(CommandRowAction(title: secondary.title, keys: "⌘↩", secondary: true)) }
        return actions
    }

    var primaryTitle: String? {
        guard results.indices.contains(selection) else { return nil }
        return entry(results[selection].id)?.primary?.title
    }

    func toggleActions() {
        guard actionsShown || !selectedActions.isEmpty else { return }
        actionSelection = 0
        actionsShown.toggle()
    }

    func runAction(_ index: Int) {
        let actions = selectedActions
        actionsShown = false
        guard actions.indices.contains(index) else { return }
        choose(selection, secondary: actions[index].secondary)
    }

    /// Runs a row by its stable identifier, so clicking a row whose index shifted after an async update still runs
    /// the clicked item.
    func choose(id: String, secondary: Bool) {
        guard let index = results.firstIndex(where: { $0.id == id }) else { return }
        choose(index, secondary: secondary)
    }

    /// Runs a row: hides the bar, waits for the keys to come up, then runs it and learns the pick. A row that asks for
    /// confirmation is armed by the first Return and runs on the second.
    func choose(_ index: Int, secondary: Bool) {
        guard isOpen, results.indices.contains(index), let entry = entry(results[index].id) else { return }
        let usesSecondary = secondary && entry.secondary != nil
        guard let run = usesSecondary ? entry.secondary : entry.primary else { return }
        if !usesSecondary, let confirm = run.confirm, !confirmation.press(entry.id, now: dependencies.now()) {
            if selection != index { select(index) }
            arm(index, confirm: confirm)
            return
        }
        let pickedID = entry.learnedID ?? entry.id
        let typed = entry.learnedText ?? query
        let learnable = entry.kind != .calculation
        let file = entry.kind == .file ? fileHit(entry) : nil
        let title = entry.record.title
        let generation = openGeneration
        requestHide()
        let deliveryID = UUID()
        latestDeliveryID = deliveryID
        let task = Task { [weak self, dependencies] in
            defer {
                if let self {
                    self.deliveries[deliveryID] = nil
                    if self.latestDeliveryID == deliveryID {
                        self.latestDeliveryID = nil
                        self.delivery = nil
                    }
                }
            }
            await dependencies.waitForRelease()
            guard !Task.isCancelled, self?.openGeneration == generation else { return }
            do {
                try await run.perform()
                guard let self, learnable else { return }
                remember(typed: typed, id: pickedID, file: file)
            } catch is CancellationError {
            } catch {
                let message = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
                self?.log.error("\(title) failed: \(message)")
                dependencies.report(message)
            }
        }
        deliveries[deliveryID] = task
        delivery = task
    }

    private func fileHit(_ entry: CommandEntry) -> FileHit {
        FileHit(path: String(entry.id.dropFirst("file:".count)), isFolder: entry.record.symbol == "folder")
    }

    private func arm(_ index: Int, confirm: String) {
        let id = results[index].id
        if let armed, armed.id != id, let previous = results.firstIndex(where: { $0.id == armed.id }) { results[previous] = armed }
        if armed?.id != id { armed = results[index] }
        results[index].record = results[index].record.with(subtitle: confirm)
        disarming?.cancel()
        disarming = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(CommandConfirmation.window)) } catch { return }
            guard let self, self.armed?.id == id else { return }
            disarm()
        }
    }

    /// Forgets the first Return and lists the armed row as it was.
    private func disarm() {
        confirmation.disarm()
        disarming?.cancel(); disarming = nil
        guard let armed else { return }
        self.armed = nil
        if let index = results.firstIndex(where: { $0.id == armed.id }) { results[index] = armed }
    }

    // MARK: Learning

    private func remember(typed: String, id: String, file: FileHit?) {
        sessionRecents.removeAll { $0 == id }
        sessionRecents.insert(id, at: 0)
        sessionRecents = Array(sessionRecents.prefix(40))
        if let file {
            pickedFiles.removeAll { $0.path == file.path }
            pickedFiles.insert(file, at: 0)
            pickedFiles = Array(pickedFiles.prefix(8))
        }
        guard learning, CommandChoices.isRememberable(id) else { return }
        settings.value.choices.record(typed: typed, id: id, now: dependencies.now())
        rebuildChoiceIndex()
        if id.hasPrefix("file:") { checkLearnedFiles() }
    }

    private func forget(_ id: String) {
        sessionRecents.removeAll { $0 == id }
        pickedFiles.removeAll { "file:\($0.path)" == id }
        learnedFiles.removeAll { "file:\($0.path)" == id }
        guard settings.value.choices.pairs.contains(where: { $0.id == id }) || settings.value.choices.items.contains(where: { $0.id == id }) else { return }
        settings.value.choices.forget(id: id)
        rebuildChoiceIndex()
    }

    /// Forgets every learned choice; ranking starts again from nothing.
    func resetRanking() {
        settings.value.choices = CommandChoices()
        sessionRecents = []
        pickedFiles = []
        learnedFiles = []
        rebuildChoiceIndex()
    }

    /// Learning off forgets what was learned, as in the old app.
    func setLearning(_ on: Bool) {
        guard on != settings.value.learnChoices else { return }
        settings.value.learnChoices = on
        if !on { resetRanking() } else { rebuildChoiceIndex() }
    }

    var learnedCount: Int { settings.value.choices.count }

    private func rebuildChoiceIndex() {
        let now = dependencies.now()
        if learning {
            var pruned = settings.value.choices
            pruned.prune(now: now)
            if pruned != settings.value.choices { settings.value.choices = pruned }
            choiceIndex = pruned.index(now: now)
        } else {
            choiceIndex = CommandChoices().index(now: now)
        }
    }

    private func importLegacy(_ legacy: CommandChoices?) {
        settings.value.importedLegacyChoices = true
        guard let legacy, legacy.version == CommandChoices.currentVersion,
              settings.value.choices.pairs.isEmpty, settings.value.choices.items.isEmpty else { return }
        var choices = legacy
        choices.prune(now: dependencies.now())
        settings.value.choices = choices
        rebuildChoiceIndex()
        if isOpen { updateResults() }
    }

    /// Looks for the strongest learned files off the main actor, after a load or a pick, never per keystroke.
    private func checkLearnedFiles() {
        learnedFileCheck?.cancel()
        let ids = learning ? Array(choiceIndex.items(withPrefix: "file:").prefix(30)) : []
        guard !ids.isEmpty else { learnedFiles = []; return }
        let existing = dependencies.existingFile
        learnedFileCheck = Task { [weak self] in
            let files = await Task.detached(priority: .utility) { ids.compactMap(existing) }.value
            guard let self, !Task.isCancelled else { return }
            learnedFiles = files
            if isOpen, sources.files, !files.isEmpty {
                for file in files { addFile(file) }
                updateResults()
            }
        }
    }

    // MARK: Files

    private func searchFiles() {
        fileTask?.cancel(); fileTask = nil
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOpen, sources.files, text.isEmpty || text.count >= 2 else { return }
        let files = dependencies.files, delay = dependencies.fileDelay
        fileTask = Task { [weak self] in
            if !text.isEmpty {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            for await hits in files.search(text) {
                guard !Task.isCancelled, let self else { return }
                listFiles(hits, recent: text.isEmpty)
            }
        }
    }

    /// Lists what the file search reports now in place of what it reported before.
    func listFiles(_ hits: [FileHit], recent: Bool) {
        guard isOpen else { return }
        // Spotlight reports its first rows as they stand while it gathers. A file the choice was moved to keeps its
        // row while it is chosen, so a report without it does not hand Return to whatever is listed first.
        let chosen = selectionWasMoved && results.indices.contains(selection) ? fileRecords.firstIndex { $0.id == results[selection].id } : nil
        let kept = chosen.flatMap { fileEntries[fileRecords[$0].id] }
        fileRecords = []; fileEntries = [:]
        addPickedFiles()
        for hit in hits { addFile(hit) }
        if let chosen, let kept, fileEntries[kept.id] == nil {
            fileEntries[kept.id] = kept
            fileRecords.insert(kept.record, at: min(chosen, fileRecords.count))
        }
        if recent { recentFiles = Array(hits.prefix(8)) }
        updateResults()
    }

    /// Files picked before are listed before Spotlight answers: those of this session and the learned ones that
    /// still exist.
    private func addPickedFiles() {
        guard sources.files else { return }
        for file in pickedFiles { addFile(file) }
        if learning { for file in learnedFiles { addFile(file) } }
    }

    private func addFile(_ hit: FileHit) {
        let id = "file:\(hit.path)"
        guard entries[id] == nil, fileEntries[id] == nil else { return }
        let entry = fileEntry(hit)
        fileEntries[id] = entry
        fileRecords.append(entry.record)
    }
}

/// The command a query names, and the text after it: "translate hello there" is Translate given "hello there".
enum ActionText {
    /// The longest of `names` the query starts with (case and accents aside), followed by a space and some text.
    static func split(_ query: String, names: [String]) -> (name: String, text: String)? {
        let trimmed = query.drop { $0.isWhitespace }
        var best: (name: String, text: String)?
        for name in names {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let length = name.count, longest = best?.name.count ?? 0
            guard !name.isEmpty, length > longest, length < trimmed.count,
                  let range = trimmed.range(of: name, options: [.anchored, .caseInsensitive, .diacriticInsensitive]),
                  range.upperBound < trimmed.endIndex, trimmed[range.upperBound].isWhitespace else { continue }
            let text = trimmed[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            best = (name, text)
        }
        return best
    }
}

/// A few common emoji to copy, as the old bar had.
enum EmojiTable {
    struct Emoji: Sendable { let symbol: String; let words: String }

    static let entries: [Emoji] = [
        ("😀", "grinning smile happy"), ("🙂", "slightly smiling happy"), ("😂", "laugh tears joy"), ("❤️", "red heart love"),
        ("👍", "thumbs up yes"), ("👎", "thumbs down no"), ("🎉", "party celebrate"), ("✅", "check done yes"),
        ("❌", "cross no cancel"), ("🚀", "rocket launch"), ("🔥", "fire hot"), ("🐸", "frog"), ("🙏", "thank you please"),
        ("🤔", "thinking"), ("👀", "eyes look"), ("✨", "sparkles"), ("💡", "idea bulb"), ("📌", "pin"), ("☕️", "coffee"),
        ("💻", "computer laptop"),
    ].map { Emoji(symbol: $0.0, words: $0.1) }
}

/// Base64 encoding and decoding for the quick clipboard tools.
enum Base64Text {
    /// Spaces and line breaks from wrapped text are dropped; any other character outside the alphabet still makes
    /// the input invalid rather than being skipped into different bytes.
    static func decoded(_ input: String) -> String? {
        Data(base64Encoded: String(input.filter { !$0.isWhitespace })).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func encoded(_ input: String) -> String { Data(input.utf8).base64EncodedString() }
}

/// Strips common tracking parameters from an HTTP or HTTPS URL.
enum LinkCleaning {
    static func clean(_ text: String) -> String? {
        guard var url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        let trackers: Set<String> = ["fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "si"]
        url.queryItems = url.queryItems?.filter { !$0.name.lowercased().hasPrefix("utm_") && !trackers.contains($0.name.lowercased()) }
        if url.queryItems?.isEmpty == true { url.queryItems = nil }
        return url.string
    }
}
