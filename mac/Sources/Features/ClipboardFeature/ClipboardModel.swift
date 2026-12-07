import AppKit
import FrogCore
import FrogPasteboard
import FrogStorage
import Observation

/// One row of the history as lists show it: the stored row and what kind of copy it looks like, worked out once.
struct ClipboardListItem: Identifiable, Hashable, Sendable {
    let row: ClipboardRow
    let kind: ClipboardContentKind
    var id: Int64 { row.id }

    init(_ row: ClipboardRow) {
        self.row = row
        kind = ClipboardContentKind(row: row)
    }

    /// The title a row shows: its first line, or what it is when it has no text.
    var title: String {
        if !row.preview.isEmpty { return row.preview }
        return kind.title
    }

    @concurrent static func items(_ rows: [ClipboardRow]) async -> [ClipboardListItem] { rows.map(ClipboardListItem.init) }
}

/// One of the selected clipboard item's actions, listed over the footer by ⌘K.
struct ClipboardRowAction: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case paste
        case pastePlainText
        case copy
        case togglePin
        case delete
    }

    let title: String
    let keys: String
    let kind: Kind
}

/// Clipboard history in memory for the panel and the page: the pinned and latest rows (kept current by the store's
/// observation, so the panel opens on rows already there), the panel's search and selection, and what its keys do.
/// Rows never carry payloads; the selected item's full text and thumbnail load on their own, off the main actor.
@MainActor
@Observable
final class ClipboardModel {
    /// The most rows the panel lists without a search; the search reaches every entry.
    static let listLimit = 1000
    static let searchLimit = 300
    /// Full entries and thumbnails kept for the preview card.
    static let detailCacheSize = 24

    // MARK: Rows

    private(set) var pinned: [ClipboardListItem] = []
    /// The latest rows, pinned ones included (they also show above, in `pinned`).
    private(set) var latest: [ClipboardListItem] = []
    private(set) var isLoaded = false
    /// The history could not be opened.
    private(set) var unavailable = false

    // MARK: Panel

    /// What the panel lists: pinned first, then the rest, newest first; or the search's matches, pinned first.
    private(set) var visible: [ClipboardListItem] = []
    /// How many of `visible` lead as pinned.
    private(set) var pinnedLeading = 0
    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    private(set) var selectedIndex = 0
    /// The pointer chose the selected row; the list then does not scroll it out from under the pointer.
    private(set) var selectionFromPointer = false
    /// Rises each time the panel opens, which puts the cursor in the search.
    private(set) var focusRequest = 0
    /// When the panel last opened; rows count their times from then.
    private(set) var openedAt: Date
    private(set) var isOpen = false
    /// The selected row's actions, listed over the footer by ⌘K.
    private(set) var actionsShown = false
    private(set) var actionSelection = 0
    /// The full entry of the selected row, once loaded.
    private(set) var details: [Int64: ClipboardEntry] = [:]
    private(set) var thumbnails: [Int64: NSImage] = [:]
    /// The last thing that went wrong, for the page.
    private(set) var lastError: String?
    /// Why the shortcut is not registered, for the page.
    var shortcutProblem: String?

    var selected: ClipboardListItem? { visible.indices.contains(selectedIndex) ? visible[selectedIndex] : nil }
    /// Entries listed without a search, pinned ones once. Cached in `refresh()`.
    private(set) var total = 0

    // MARK: Wiring

    @ObservationIgnored private(set) var store: ClipboardStore?
    @ObservationIgnored let pasteboard: any PasteboardService
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored private(set) var target: PasteTarget?
    @ObservationIgnored private var observations: [Task<Void, Never>] = []
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var searchResults: [ClipboardListItem]?
    @ObservationIgnored private var detailLoad: Task<Void, Never>?
    @ObservationIgnored private var detailOrder: [Int64] = []
    @ObservationIgnored private(set) var delivery: Task<Void, Never>?
    @ObservationIgnored private var operation = 0
    /// Hides the panel. Set by the feature.
    @ObservationIgnored var hidePanel: () -> Void = {}
    /// Tells the person a paste or copy failed. The default beeps; the message goes to the log either way.
    @ObservationIgnored var onError: (any Error) -> Void = { _ in NSSound.beep() }
    /// Test hook to simulate search errors deterministically.
    @ObservationIgnored var searchOverride: (@Sendable (String, Int) async throws -> [ClipboardRow])?
    @ObservationIgnored private let log = Log(category: "clipboard")

    init(pasteboard: any PasteboardService, now: @escaping @Sendable () -> Date = Date.init) {
        self.pasteboard = pasteboard
        self.now = now
        self.openedAt = now()
    }

    // MARK: Store

    /// Starts listing from `store`: the pinned and the latest rows now and after every change.
    func attach(_ store: ClipboardStore) {
        detach()
        self.store = store
        unavailable = false
        let pinnedStream = store.latestUpdates(limit: Self.listLimit, pinnedOnly: true)
        let latestStream = store.latestUpdates(limit: Self.listLimit)
        observations = [
            Task.detached(priority: .userInitiated) { [weak self] in
                await Self.follow(pinnedStream) { items in self?.apply(pinned: items) }
            },
            Task.detached(priority: .userInitiated) { [weak self] in
                await Self.follow(latestStream) { items in self?.apply(latest: items) }
            },
        ]
    }

    /// Converts each update off the main actor, then hands it over.
    nonisolated private static func follow(_ stream: AsyncThrowingStream<[ClipboardRow], any Error>,
                                           apply: @escaping @MainActor ([ClipboardListItem]) -> Void) async {
        do {
            for try await rows in stream {
                let items = rows.map(ClipboardListItem.init)
                await apply(items)
            }
        } catch {
            Log(category: "clipboard").error("Clipboard history stopped updating: \(error.localizedDescription)")
        }
    }

    func markUnavailable() { unavailable = true }

    /// Stops listing and forgets everything, as when the feature stops.
    func detach() {
        observations.forEach { $0.cancel() }
        observations = []
        search?.cancel(); search = nil
        detailLoad?.cancel(); detailLoad = nil
        delivery?.cancel(); delivery = nil
        operation += 1
        store = nil
        target = nil
        pinned = []; latest = []; searchResults = nil
        details = [:]; thumbnails = [:]; detailOrder = []
        isLoaded = false
        isOpen = false
        actionsShown = false
        actionSelection = 0
        query = ""
        refresh()
    }

    func apply(pinned items: [ClipboardListItem]) {
        pinned = items
        listsChanged()
    }

    func apply(latest items: [ClipboardListItem]) {
        latest = items
        isLoaded = true
        listsChanged()
    }

    private func listsChanged() {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { refresh() } else { runSearch() }
    }

    // MARK: Opening and closing

    /// Gets ready to open: remembers the app in front, to paste into later, before the panel shows.
    func prepareToOpen() async {
        delivery?.cancel(); delivery = nil
        operation += 1
        target = await pasteboard.captureTarget()
        query = ""
        searchResults = nil
        actionsShown = false
        actionSelection = 0
        refresh()
        select(index: 0)
        openedAt = now()
        focusRequest &+= 1
    }

    func panelDidShow() {
        isOpen = true
        loadDetail()
    }

    func panelDidHide() {
        isOpen = false
        actionsShown = false
        actionSelection = 0
        query = ""
        target = nil
    }

    // MARK: Search

    private func queryChanged() {
        actionsShown = false
        actionSelection = 0
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            search?.cancel(); search = nil
            searchResults = nil
            refresh()
            select(index: 0)
        } else {
            runSearch(resetSelection: true)
        }
    }

    private func runSearch(resetSelection: Bool = false) {
        guard let store else { return }
        let query = query
        let searchOverride = searchOverride
        search?.cancel()
        search = Task { [weak self] in
            do {
                let rows = if let searchOverride {
                    try await searchOverride(query, Self.searchLimit)
                } else {
                    try await store.search(query, limit: Self.searchLimit)
                }
                let items = await ClipboardListItem.items(rows)
                guard !Task.isCancelled, let self, self.query == query else { return }
                self.searchResults = items
                self.refresh()
                if resetSelection { self.select(index: 0) }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, let self, self.query == query else { return }
                self.log.error("Clipboard search failed: \(error.localizedDescription)")
                self.searchResults = []
                self.refresh()
                if resetSelection { self.select(index: 0) }
            }
        }
    }

    /// Lays out `visible` again and keeps the selection on its item: a copy arriving on top moves it down with its
    /// row. When the item went, the selection stays at its place.
    func refresh() {
        let previous = selected?.id
        let pinnedIDs = Set(pinned.map(\.id))
        let unpinnedLatest = latest.filter { !pinnedIDs.contains($0.id) }
        let nextTotal = pinned.count + unpinnedLatest.count
        if total != nextTotal { total = nextTotal }
        let lead: [ClipboardListItem], rest: [ClipboardListItem]
        if let searchResults, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lead = searchResults.filter(\.row.pinned)
            rest = searchResults.filter { !$0.row.pinned }
        } else {
            lead = pinned
            rest = unpinnedLatest
        }
        let next = lead + rest
        if next != visible { visible = next }
        if pinnedLeading != lead.count { pinnedLeading = lead.count }
        if let previous, let index = visible.firstIndex(where: { $0.id == previous }) {
            if index != selectedIndex { selectedIndex = index; loadDetail() }
        } else {
            let clamped = max(0, min(selectedIndex, visible.count - 1))
            if clamped != selectedIndex { selectedIndex = clamped }
            loadDetail()
        }
    }

    // MARK: Selection

    /// The arrow keys: one row down or up, stopping at the ends.
    func moveSelection(by offset: Int) {
        guard !visible.isEmpty else { return }
        select(index: max(0, min(visible.count - 1, selectedIndex + offset)))
    }

    func select(index: Int, byPointer: Bool = false) {
        guard visible.isEmpty || visible.indices.contains(index) else { return }
        selectionFromPointer = byPointer
        let changed = selectedIndex != index
        selectedIndex = visible.isEmpty ? 0 : index
        if changed {
            actionsShown = false
            actionSelection = 0
            loadDetail()
        }
    }

    func select(id: Int64, byPointer: Bool = false) {
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return }
        select(index: index, byPointer: byPointer)
    }

    // MARK: Details

    /// Loads the selected entry's full text (and thumbnail) for the preview card, keeping a few.
    private func loadDetail() {
        guard isOpen, let store, let item = selected else { return }
        let id = item.id
        let needsThumbnail = item.row.hasThumbnail && thumbnails[id] == nil
        guard details[id] == nil || needsThumbnail else { return }
        detailLoad?.cancel()
        detailLoad = Task { [weak self] in
            let entry = try? await store.entry(id: id)
            let image = needsThumbnail ? await Self.thumbnail(id: id, store: store) : nil
            guard !Task.isCancelled, let self else { return }
            if let entry { self.details[id] = entry }
            if let image { self.thumbnails[id] = image }
            self.remember(id)
        }
    }

    @concurrent private static func thumbnail(id: Int64, store: ClipboardStore) async -> NSImage? {
        guard let data = try? await store.payload(entryID: id, type: ClipboardPayload.thumbnail) else { return nil }
        return NSImage(data: data)
    }

    private func remember(_ id: Int64) {
        detailOrder.removeAll { $0 == id }
        detailOrder.append(id)
        while detailOrder.count > Self.detailCacheSize {
            let old = detailOrder.removeFirst()
            details[old] = nil
            thumbnails[old] = nil
        }
    }

    // MARK: Acting on items

    var selectedActions: [ClipboardRowAction] {
        guard let selected else { return [] }
        return [
            ClipboardRowAction(title: "Paste", keys: "↩", kind: .paste),
            ClipboardRowAction(title: "Paste as plain text", keys: "⇧↩", kind: .pastePlainText),
            ClipboardRowAction(title: "Copy", keys: "⌘C", kind: .copy),
            ClipboardRowAction(title: selected.row.pinned ? "Unpin" : "Pin", keys: "⌘P", kind: .togglePin),
            ClipboardRowAction(title: "Delete", keys: "⌘⌫", kind: .delete),
        ]
    }

    func toggleActions() {
        guard actionsShown || !selectedActions.isEmpty else { return }
        actionSelection = 0
        actionsShown.toggle()
    }

    func dismissActions() {
        actionsShown = false
        actionSelection = 0
    }

    func moveActionSelection(by offset: Int) {
        let count = selectedActions.count
        guard count > 0 else { return }
        actionSelection = min(count - 1, max(0, actionSelection + offset))
    }

    func runAction(_ index: Int) {
        let actions = selectedActions
        actionsShown = false
        actionSelection = 0
        guard actions.indices.contains(index) else { return }
        runAction(actions[index])
    }

    func runAction(_ action: ClipboardRowAction) {
        actionsShown = false
        actionSelection = 0
        switch action.kind {
        case .paste:
            chooseSelected(.original)
        case .pastePlainText:
            chooseSelected(.plainText)
        case .copy:
            copySelected()
        case .togglePin:
            togglePinSelected()
        case .delete:
            deleteSelected()
        }
    }

    /// Return: pastes the selected row into the app captured when the panel opened.
    func chooseSelected(_ mode: PasteMode = .original) {
        guard let selected else { return }
        choose(selected, mode: mode)
    }

    /// ⌘1 to ⌘9: pastes the row with that number.
    func choose(number: Int) {
        let index = number - 1
        guard visible.indices.contains(index) else { return }
        choose(visible[index], mode: .original)
    }

    func choose(_ item: ClipboardListItem, mode: PasteMode) {
        let target = target
        hidePanel()
        deliver(item.id, mode: mode, into: target)
    }

    /// Writes the entry and pastes it into `target`, through FrogPasteboard's per-app strategies; then moves it to
    /// the top. The pasteboard does not report Frog's own write, so the paste is not recorded again.
    func deliver(_ id: Int64, mode: PasteMode, into target: PasteTarget?) {
        delivery?.cancel()
        operation += 1
        let token = operation
        guard let store else { report(ClipboardError.unavailable); return }
        let pasteboard = pasteboard
        delivery = Task { [weak self] in
            do {
                let content = try await ClipboardContentLoader.content(id: id, mode: mode, store: store)
                try Task.checkCancellation()
                do {
                    try await pasteboard.paste(content, into: target, options: .keep)
                } catch {
                    // The item is on the clipboard all the same, so it still moves up.
                    try? await store.moveToTop(id: id)
                    throw error
                }
                try? await store.moveToTop(id: id)
            } catch is CancellationError {
            } catch {
                self?.report(error)
            }
            if let self, self.operation == token { self.delivery = nil }
        }
    }

    /// ⌘C: puts the selected row on the clipboard without pasting, and closes.
    func copySelected() {
        guard let selected else { return }
        copy(selected.id)
        hidePanel()
    }

    func copy(_ id: Int64, mode: PasteMode = .original) {
        guard let store else { report(ClipboardError.unavailable); return }
        let pasteboard = pasteboard
        Task { [weak self] in
            do {
                let content = try await ClipboardContentLoader.content(id: id, mode: mode, store: store)
                try await pasteboard.write(content, options: WriteOptions())
                try? await store.moveToTop(id: id)
            } catch {
                self?.report(error)
            }
        }
    }

    /// ⌘P: pins the selected row, or unpins it.
    func togglePinSelected() {
        guard let selected else { return }
        setPinned(!selected.row.pinned, id: selected.id)
    }

    func setPinned(_ pinned: Bool, id: Int64) {
        guard let store else { return }
        Task { [weak self] in
            do { try await store.setPinned(pinned, id: id) } catch { self?.report(error) }
        }
    }

    /// ⌘⌫: removes the selected row from the history.
    func deleteSelected() {
        guard let selected else { return }
        delete(selected.id)
    }

    func delete(_ id: Int64) {
        guard let store else { return }
        Task { [weak self] in
            do { try await store.delete(id: id) } catch { self?.report(error) }
        }
    }

    /// Removes every unpinned entry.
    func clear() async {
        guard let store else { report(ClipboardError.unavailable); return }
        do { try await store.clear(keepingPinned: true) } catch { report(error) }
    }

    private func report(_ error: any Error) {
        let message = error.localizedDescription
        log.info("Clipboard: \(message)")
        lastError = message
        onError(error)
    }
}
