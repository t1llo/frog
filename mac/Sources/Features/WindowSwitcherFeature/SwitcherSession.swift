public import FrogWindows

/// One open switcher, as a pure state machine: the frozen list, the search, the selection, and when the panel
/// shows. The controller feeds it what happened and carries out the commands it returns, so every sequence of keys,
/// timers and window list changes is tested without a screen.
///
/// A session is either held (the shortcut's modifiers are down; releasing them switches) or a list (opened by
/// Show window list: no key held, Return or a click switches).
struct SwitcherSession {
    enum Mode: Equatable, Sendable { case held, list }

    enum Command: Equatable {
        /// Ask for `panelDue(token)` after `after`; a session that ends first never shows its panel.
        case schedulePanel(token: UInt64, after: Duration)
        case showPanel
        case hidePanel
        /// Bring this window forward. The session is closed already.
        case focus(WindowInfo)
    }

    /// A release that waited for the first window list longer than this no longer switches: whatever was meant
    /// is out of date by then.
    static let staleCommit: Duration = .milliseconds(1500)

    private(set) var mode: Mode?
    /// Rises with every session, so a timer of an earlier one is told apart.
    private(set) var token: UInt64 = 0
    /// The first window list is not read yet (Accessibility just allowed, Frog just started).
    private(set) var isLoading = false
    /// Every listed window in the frozen order.
    private(set) var all: [WindowInfo] = []
    /// The rows shown: `all`, or the matches of the search, best first.
    private(set) var rows: [WindowInfo] = []
    private(set) var query = ""
    private(set) var current: WindowID?
    private(set) var isComplete = true
    private(set) var panelShown = false
    /// When the modifiers came up while the list was still loading.
    private(set) var releasedAt: ContinuousClock.Instant?
    private var selection = SwitcherSelection<WindowID>()
    private var backwards = false
    private var pendingSteps: [Bool] = []
    private var panelDue = false

    var isOpen: Bool { mode != nil }
    var selected: WindowID? { selection.selected }
    var selectedWindow: WindowInfo? { selected.flatMap { id in rows.first { $0.id == id } } }
    /// Takes keys: open and not yet released.
    private var isLive: Bool { mode != nil && releasedAt == nil }

    // MARK: Opening and closing

    /// Opens a session on `list`, or on nothing yet when the first list is still being read (`nil`). A held
    /// session schedules its panel after `showDelay`; a list shows at once.
    mutating func begin(_ mode: Mode, backwards: Bool, list: SwitcherList?, showDelay: Duration) -> [Command] {
        var commands: [Command] = []
        if self.mode != nil { commands.append(.hidePanel) }
        close()
        token &+= 1
        self.mode = mode
        self.backwards = backwards
        if let list { apply(list) } else { isLoading = true }
        switch mode {
        case .list:
            panelShown = true
            commands.append(.showPanel)
        case .held:
            commands.append(.schedulePanel(token: token, after: max(.zero, showDelay)))
        }
        return commands
    }

    /// The show delay of session `token` ran out.
    mutating func panelDue(_ token: UInt64) -> [Command] {
        guard token == self.token, mode == .held, releasedAt == nil, !panelShown else { return [] }
        if isLoading { panelDue = true; return [] }
        panelShown = true
        return [.showPanel]
    }

    /// The modifiers came up, Return was pressed, or a row was clicked: switch to the selected window. Released
    /// while still loading, the switch waits for the list (see `staleCommit`).
    mutating func commit(now: ContinuousClock.Instant) -> [Command] {
        guard isLive else { return [] }
        if isLoading {
            releasedAt = now
            let shown = panelShown
            panelShown = false
            return shown ? [.hidePanel] : []
        }
        let target = selectedWindow
        close()
        return [.hidePanel] + (target.map { [.focus($0)] } ?? [])
    }

    /// Escape, the panel closing, another app coming forward, or the input lost track.
    mutating func cancel() -> [Command] {
        guard mode != nil else { return [] }
        close()
        return [.hidePanel]
    }

    private mutating func close() {
        mode = nil
        isLoading = false
        all = []; rows = []; query = ""; current = nil; isComplete = true
        panelShown = false; panelDue = false; releasedAt = nil
        pendingSteps = []
        selection.reset()
    }

    // MARK: The window list

    /// The first window list arrived.
    mutating func loaded(_ list: SwitcherList, now: ContinuousClock.Instant) -> [Command] {
        guard mode != nil else { return [] }
        guard isLoading else { return update(list) }
        isLoading = false
        apply(list)
        if let releasedAt {
            self.releasedAt = nil
            guard releasedAt.duration(to: now) < Self.staleCommit else { close(); return [.hidePanel] }
            return commit(now: now)
        }
        if (mode == .list || panelDue) && !panelShown {
            panelShown = true
            return [.showPanel]
        }
        return []
    }

    /// A new reading while the list is open: rows that closed leave, new ones join at the end, titles follow,
    /// and the selection stays on its window (or the row that took its place).
    mutating func update(_ list: SwitcherList) -> [Command] {
        guard isLive, !isLoading else { return [] }
        var byID: [WindowID: WindowInfo] = [:]
        for window in list.windows where byID[window.id] == nil { byID[window.id] = window }
        let previous = Set(all.map(\.id))
        all = all.compactMap { byID[$0.id] } + list.windows.filter { !previous.contains($0.id) }
        isComplete = list.isComplete
        let matches = WindowSearch.filter(all, query: query)
        selection.reconcile(matches.map(\.id))
        rows = selection.ids.compactMap { byID[$0] }
        return []
    }

    private mutating func apply(_ list: SwitcherList) {
        var seen = Set<WindowID>()
        all = list.windows.filter { seen.insert($0.id).inserted }
        current = list.current
        isComplete = list.isComplete
        refilter()
        for reverse in pendingSteps { selection.step(backwards: reverse) }
        pendingSteps = []
    }

    // MARK: Keys and the pointer

    mutating func step(backwards: Bool) {
        guard isLive else { return }
        if isLoading { pendingSteps.append(backwards); return }
        selection.step(backwards: backwards)
    }

    /// Up and Left go back, Down and Right forward.
    mutating func move(up: Bool) { step(backwards: up) }

    mutating func type(_ text: String) {
        guard isLive, !text.isEmpty else { return }
        query += text
        if !isLoading { refilter() }
    }

    mutating func deleteBackward() {
        guard isLive, !query.isEmpty else { return }
        query.removeLast()
        if !isLoading { refilter() }
    }

    /// The list's search field changed.
    mutating func setQuery(_ text: String) {
        guard isLive, text != query else { return }
        query = text
        if !isLoading { refilter() }
    }

    /// The pointer rests on a row.
    mutating func select(_ id: WindowID) {
        guard isLive, !isLoading else { return }
        selection.select(id)
    }

    /// A row was clicked.
    mutating func choose(_ id: WindowID, now: ContinuousClock.Instant) -> [Command] {
        guard isLive, !isLoading, rows.contains(where: { $0.id == id }) else { return [] }
        selection.select(id)
        return commit(now: now)
    }

    private mutating func refilter() {
        rows = WindowSearch.filter(all, query: query)
        selection.search(rows.map(\.id), query: query, current: current, backwards: backwards)
    }
}
