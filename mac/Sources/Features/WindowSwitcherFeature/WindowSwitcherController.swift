import AppKit
import FrogCore
import FrogInput
import FrogWindows
import Synchronization

/// Runs the switcher: turns the input service's session events and Show window list into a `SwitcherSession`,
/// carries out its commands (the panel, focusing a window), and keeps the panel's model in step. Everything it
/// reads on the shortcut path is in memory: the window list is `WindowService.snapshot`.
@MainActor
final class WindowSwitcherController {
    let model: SwitcherModel
    private(set) var session = SwitcherSession()
    private let windows: any WindowService
    private let input: any InputService
    private let icons: AppIconCache
    private let makePresenter: @MainActor (SwitcherModel) -> any SwitcherPresenter
    private let log = Log(category: "window-switcher")
    private(set) var presenter: (any SwitcherPresenter)?
    private(set) var settings = WindowSwitcherSettings()

    private var gesture: InputSubscription?
    private(set) var subscribedChord: KeyCombo?
    private var updates: Task<Void, Never>?
    private var showTimer: Task<Void, Never>?
    private var heldWatchdog: Task<Void, Never>?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var pointer = SwitcherPointer()

    // Activation: the window last chosen, and whether its focus is still wanted.
    private let gate = ActivationGate()
    private var activation: Task<Void, Never>?
    private var activationPID: pid_t?
    private var frontRequests = FrontRequests()
    /// The window last brought forward, until its focus is recorded or another app comes forward.
    private var chosen: (id: WindowID, pid: pid_t)?

    // The outside world, replaceable in tests.
    var frontmostPID: @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var pointerLocation: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
    var now: @MainActor () -> ContinuousClock.Instant = { .now }
    var keyText: @MainActor (UInt16) -> String? = { KeyboardLayoutText.text(forKeyCode: $0) }
    var areModifiersDown: @MainActor (KeyCombo.Modifiers) -> Bool = WindowSwitcherController.modifiersPhysicallyDown
    var heldWatchdogInterval: Duration = .milliseconds(150)
    var observesWorkspace = true

    init(model: SwitcherModel = SwitcherModel(), windows: any WindowService, input: any InputService,
         icons: AppIconCache = AppIconCache(pointSize: 28),
         makePresenter: @escaping @MainActor (SwitcherModel) -> any SwitcherPresenter) {
        self.model = model
        self.windows = windows
        self.input = input
        self.icons = icons
        self.makePresenter = makePresenter
        model.onChoose = { [weak self] id in self?.choose(id) }
        model.onHover = { [weak self] id in self?.hover(id) }
        model.onQuery = { [weak self] text in self?.setQuery(text) }
        model.onStep = { [weak self] backwards in self?.keyStep(backwards: backwards) }
        model.onCommit = { [weak self] in self?.commit() }
        model.onCancel = { [weak self] in self?.cancel() }
        model.onToggleActions = { [weak self] in self?.toggleActions() }
        model.onMoveAction = { [weak self] offset in self?.moveAction(by: offset) }
        model.onRunAction = { [weak self] kind in self?.runAction(kind) }
    }

    var isRunning: Bool { presenter != nil }

    // MARK: Running

    func start(settings: WindowSwitcherSettings) {
        guard presenter == nil else { apply(settings); return }
        self.settings = settings
        let presenter = makePresenter(model)
        presenter.onHide = { [weak self] in self?.panelClosed() }
        self.presenter = presenter
        subscribe()
        let stream = windows.updates()
        updates = Task { [weak self] in
            for await snapshot in stream {
                guard let self, !Task.isCancelled else { return }
                self.received(snapshot)
            }
        }
        if observesWorkspace { observeWorkspace() }
    }

    func stop() {
        if session.mode == .held { input.endSwitcherSession() }
        heldWatchdog?.cancel(); heldWatchdog = nil
        run(session.cancel())
        gesture?.cancel(); gesture = nil; subscribedChord = nil
        updates?.cancel(); updates = nil
        showTimer?.cancel(); showTimer = nil
        gate.invalidate()
        activation?.cancel(); activation = nil; activationPID = nil
        chosen = nil; frontRequests = FrontRequests()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        presenter?.onHide = nil
        presenter?.hide()
        if let panel = presenter as? PanelSwitcherPresenter { panel.tearDown() }
        presenter = nil
        icons.clear()
        model.rows = []; model.icons = [:]; model.selected = nil; model.query = ""
        model.actionsShown = false; model.actionSelection = 0
    }

    /// Follows a settings change: a new chord is subscribed at once; the list options apply to the next session.
    func apply(_ settings: WindowSwitcherSettings) {
        let old = self.settings
        self.settings = settings
        guard presenter != nil else { return }
        if old.shortcut != settings.shortcut || gesture == nil { subscribe() }
        if old.inclusion != settings.inclusion, !session.isOpen { preload(windows.snapshot) }
    }

    private func subscribe() {
        gesture?.cancel(); gesture = nil; subscribedChord = nil
        guard let chord = settings.shortcut, WindowSwitcherSettings.isUsableChord(chord) else { return }
        // A session closes before its chord changes; its events would otherwise go nowhere.
        if session.mode == .held {
            heldWatchdog?.cancel(); heldWatchdog = nil
            input.endSwitcherSession()
            run(session.cancel())
        }
        gesture = input.subscribe(.switcher(keyCode: chord.keyCode, modifiers: chord.modifiers),
                                  for: WindowSwitcherFeature.switchAction) { [weak self] event in
            self?.handle(event)
        }
        subscribedChord = chord
    }

    // MARK: Input

    func handle(_ event: GestureEvent) {
        guard presenter != nil, case .switcher(let step) = event else { return }
        switch step {
        case .began(let backwards):
            begin(.held, backwards: backwards)
        case .step(let backwards):
            guard session.mode == .held else { return }
            keyStep(backwards: backwards)
        case .move(let arrow):
            guard session.mode == .held else { return }
            keyStep(backwards: arrow == .up || arrow == .left)
        case .key(let code):
            guard session.mode == .held else { return }
            switch SwitcherKey.classify(keyCode: code, text: keyText(code)) {
            case .deleteBackward: session.deleteBackward()
            case .text(let text): session.type(text)
            case .ignore: return
            }
            keyMoved()
        case .commit:
            guard session.mode == .held else { return }
            heldWatchdog?.cancel(); heldWatchdog = nil
            run(session.commit(now: now()))
        case .cancel:
            guard session.mode == .held else { return }
            heldWatchdog?.cancel(); heldWatchdog = nil
            run(session.cancel())
        }
    }

    /// Opens the list with no key held, for the command bar and Shortcuts: type to search, Return or a click
    /// switches, Escape closes. False while the feature is stopped.
    @discardableResult
    func showList() -> Bool {
        guard presenter != nil else { return false }
        begin(.list, backwards: false)
        return true
    }

    private func begin(_ mode: SwitcherSession.Mode, backwards: Bool) {
        Perf.measureSync("window switcher open") {
            if session.mode == .held, mode != .held { input.endSwitcherSession() }
            heldWatchdog?.cancel(); heldWatchdog = nil
            // A new session retires a switch still on its way: the next choice knows better.
            gate.invalidate()
            activation?.cancel(); activation = nil; activationPID = nil
            let list = currentList()
            if let list { requestIcons(list.windows) }
            model.set(\.selectionFromPointer, false)
            model.set(\.actionsShown, false)
            model.set(\.actionSelection, 0)
            run(session.begin(mode, backwards: backwards, list: list, showDelay: settings.showDelay))
            if session.mode == .held { startHeldWatchdog() }
        }
    }

    private func keyStep(backwards: Bool) {
        session.step(backwards: backwards)
        keyMoved()
    }

    /// A key moved the selection or the search: the pointer must travel again before it selects.
    private func keyMoved() {
        model.set(\.selectionFromPointer, false)
        model.set(\.actionsShown, false)
        model.set(\.actionSelection, 0)
        pointer.rest(at: pointerLocation(), now: now())
        sync()
    }

    private func setQuery(_ text: String) {
        session.setQuery(text)
        keyMoved()
    }

    private func hover(_ id: WindowID) {
        guard presenter?.isShown == true, session.isOpen, !session.isLoading,
              pointer.selects(at: pointerLocation(), now: now()) else { return }
        session.select(id)
        model.set(\.selectionFromPointer, true)
        model.set(\.actionsShown, false)
        model.set(\.actionSelection, 0)
        sync()
    }

    private func choose(_ id: WindowID) {
        model.set(\.actionsShown, false)
        model.set(\.actionSelection, 0)
        let wasHeld = session.mode == .held
        let commands = session.choose(id, now: now())
        if wasHeld, !commands.isEmpty {
            heldWatchdog?.cancel(); heldWatchdog = nil
            input.endSwitcherSession()
        }
        run(commands)
    }

    func toggleActions() {
        guard model.actionsShown || !model.selectedActions.isEmpty else { return }
        model.actionSelection = 0
        model.actionsShown.toggle()
    }

    func moveAction(by offset: Int) {
        let count = model.selectedActions.count
        guard count > 0 else { return }
        model.actionSelection = min(count - 1, max(0, model.actionSelection + offset))
    }

    func runAction(_ kind: SwitcherRowAction.Kind) {
        model.set(\.actionsShown, false)
        model.set(\.actionSelection, 0)
        guard let row = model.selectedRow else { return }
        switch kind {
        case .switchToWindow:
            commit()
        case .copyTitle:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.title, forType: .string)
            cancel()
        case .hideApp:
            NSRunningApplication(processIdentifier: row.pid)?.hide()
            cancel()
        }
    }

    func commit() {
        model.set(\.actionsShown, false)
        model.set(\.actionSelection, 0)
        let wasHeld = session.mode == .held
        let commands = session.commit(now: now())
        if wasHeld, !commands.isEmpty {
            heldWatchdog?.cancel(); heldWatchdog = nil
            input.endSwitcherSession()
        }
        run(commands)
    }

    func cancel() {
        model.set(\.actionsShown, false)
        model.set(\.actionSelection, 0)
        let wasHeld = session.mode == .held
        let commands = session.cancel()
        if wasHeld {
            heldWatchdog?.cancel(); heldWatchdog = nil
            input.endSwitcherSession()
        }
        run(commands)
    }

    /// The panel closed on its own (Escape in the field, or another window took the keyboard).
    private func panelClosed() {
        guard session.isOpen else { return }
        cancel()
    }

    // MARK: Commands

    private func run(_ commands: [SwitcherSession.Command]) {
        for command in commands {
            switch command {
            case .schedulePanel(let token, let delay):
                showTimer?.cancel()
                showTimer = Task { [weak self] in
                    if delay > .zero {
                        do { try await Task.sleep(for: delay) } catch { return }
                    } else {
                        // A release already queued behind the press comes first, so a quick tap shows nothing.
                        await Task.yield()
                    }
                    guard !Task.isCancelled, let self else { return }
                    self.showTimer = nil
                    self.run(self.session.panelDue(token))
                }
            case .showPanel:
                if session.mode == .held, let modifiers = subscribedChord?.modifiers, !areModifiersDown(modifiers) {
                    heldWatchdog?.cancel(); heldWatchdog = nil
                    input.endSwitcherSession()
                    run(session.commit(now: now()))
                    return
                }
                sync()
                pointer.rest(at: pointerLocation(), now: now())
                presenter?.show(takingKeyboard: session.mode == .list)
            case .hidePanel:
                showTimer?.cancel(); showTimer = nil
                if !session.isOpen || session.releasedAt != nil {
                    heldWatchdog?.cancel(); heldWatchdog = nil
                }
                presenter?.hide()
            case .focus(let window):
                focus(window)
            }
        }
        sync()
    }

    /// Copies what the panel shows from the session, writing only what changed.
    private func sync() {
        guard session.isOpen else { return }
        model.set(\.mode, session.mode == .list ? .list : .held)
        model.set(\.rows, session.rows.map(SwitcherRow.init))
        model.set(\.selected, session.selected)
        model.set(\.query, session.query)
        model.set(\.isLoading, session.isLoading)
        model.set(\.isComplete, session.isComplete)
        model.set(\.needsAccessibility, input.status.permission == .missing)
        presenter?.resize(to: SwitcherLayout.size(rowCount: session.rows.count))
    }

    // MARK: The window list

    /// The list as a session opens on it, or nil while the first reading is not done.
    func currentList() -> SwitcherList? {
        let snapshot = windows.snapshot
        guard snapshot.isReady else { return nil }
        let front = frontRequests.front(frontmostPID())
        let chosenID = chosen.flatMap { $0.pid == front ? $0.id : nil }
        return SwitcherOrdering.list(snapshot, include: settings.inclusion, frontPID: front, chosen: chosenID)
    }

    private func received(_ snapshot: WindowListSnapshot) {
        // The chosen window's focus is recorded: the list knows it from here on.
        if let chosen, snapshot.focused == chosen.id { self.chosen = nil }
        guard session.isOpen else { preload(snapshot); return }
        guard let list = currentList() else { return }
        requestIcons(list.windows)
        run(session.loaded(list, now: now()))
    }

    /// Keeps the hidden panel's rows close to the next opening, so showing it changes little. Rows hold only what
    /// they draw, so a window moving changes nothing here.
    private func preload(_ snapshot: WindowListSnapshot) {
        guard snapshot.isReady, presenter?.isShown != true, let list = currentList() else { return }
        requestIcons(list.windows)
        model.set(\.rows, list.windows.map(SwitcherRow.init))
        presenter?.resize(to: SwitcherLayout.size(rowCount: list.windows.count))
    }

    /// Icons of the listed apps, in list order so the top rows get theirs first and keep them longest.
    private func requestIcons(_ windows: [WindowInfo]) {
        var seen = Set<pid_t>()
        let pids = windows.map(\.pid).filter { seen.insert($0).inserted }
        icons.request(pids) { [weak self] loaded in self?.model.set(\.icons, loaded) }
        model.set(\.icons, icons.images)
    }

    // MARK: Focusing

    private func focus(_ window: WindowInfo) {
        let token = gate.next()
        activation?.cancel()
        chosen = (window.id, window.pid)
        frontRequests.requested(window.pid)
        activationPID = window.pid
        let windows = windows, gate = gate, id = window.id
        activation = Task { [weak self] in
            let brought = await windows.focus(id, isCurrent: { gate.isCurrent(token) })
            guard let self, gate.isCurrent(token) else { return }
            self.activation = nil
            self.activationPID = nil
            if brought {
                self.model.set(\.problem, nil)
            } else {
                self.frontRequests.withdraw(window.pid)
                if self.chosen?.id == id { self.chosen = nil }
                self.model.problem = "macOS could not bring “\(window.displayTitle)” to the front. It may have closed or its app is not responding."
                self.log.info("Could not switch to window \(id) of app \(window.pid).")
            }
        }
    }

    /// An app came forward. One the switcher asked for changes nothing; any other closes a held list (the person
    /// went elsewhere) and stops a switch on its way to another app.
    func appActivated(_ pid: pid_t) {
        if frontRequests.activated(pid) { return }
        chosen = nil
        if let target = activationPID, target != pid {
            gate.invalidate()
            activation?.cancel(); activation = nil; activationPID = nil
        }
        if session.mode == .held { cancel() }
    }

    /// Watches the physical modifier keys while a held session is open, so an off-tap release never leaves the panel stuck.
    private func startHeldWatchdog() {
        heldWatchdog?.cancel()
        guard session.mode == .held, let modifiers = subscribedChord?.modifiers, !modifiers.isEmpty else {
            heldWatchdog = nil
            return
        }
        let interval = heldWatchdogInterval
        heldWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.session.mode == .held, self.session.releasedAt == nil else {
                    self.heldWatchdog = nil
                    return
                }
                if !self.areModifiersDown(modifiers) {
                    self.heldWatchdog = nil
                    self.input.endSwitcherSession()
                    self.run(self.session.commit(now: self.now()))
                    return
                }
            }
        }
    }

    static func modifiersPhysicallyDown(_ modifiers: KeyCombo.Modifiers) -> Bool {
        guard !modifiers.isEmpty else { return false }
        let flags = CGEventSource.flagsState(.combinedSessionState)
        if modifiers.contains(.command), !flags.contains(.maskCommand) { return false }
        if modifiers.contains(.option), !flags.contains(.maskAlternate) { return false }
        if modifiers.contains(.control), !flags.contains(.maskControl) { return false }
        if modifiers.contains(.shift), !flags.contains(.maskShift) { return false }
        if modifiers.contains(.function), !flags.contains(.maskSecondaryFn) { return false }
        return true
    }

    private func observeWorkspace() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { controller, note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            controller.appActivated(app.processIdentifier)
        }
        // The release of the modifiers would go unseen: never leave the panel up.
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification] {
            observe(workspace, name) { controller, _ in controller.cancel() }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor (WindowSwitcherController, Notification) -> Void) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            let box = NotificationBox(note: note)
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self, box.note)
            }
        }
        observers.append((center, observer))
    }
}

/// Whether a switch is still wanted, read from the activation's own task: a new session or another app coming
/// forward retires it.
final class ActivationGate: Sendable {
    private let current = Mutex<UInt64>(0)

    func next() -> UInt64 { current.withLock { $0 &+= 1; return $0 } }
    func invalidate() { current.withLock { $0 &+= 1 } }
    func isCurrent(_ token: UInt64) -> Bool { current.withLock { $0 == token } }
}

/// A notification handed to the main actor inside the observer block that already runs there.
private struct NotificationBox: @unchecked Sendable { let note: Notification }
