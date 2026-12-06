public import AppKit
import Observation

/// What the arrow and the helpers' menu report.
public enum OrganizerMenuAction: Equatable, Sendable { case toggle, arrange, autoHide, settings, tracking(Bool) }

/// What the helpers' menu and the arrow's tooltip show.
public struct OrganizerMenuState: Equatable, Sendable {
    public var expanded: Bool
    public var arranging: Bool
    public var autoHide: Bool
    /// Why the icons stay shown, while an arrangement problem lasts.
    public var issue: String?
}

/// Frog's helper status items, behind a small protocol so the organizer is tested without touching the menu bar.
/// The adapter observes and changes only Frog's helpers, never another app's items.
@MainActor
public protocol HelperStatusItems: AnyObject {
    /// Handed over once. The arrow and the helpers' menu report through it what was chosen.
    func setMenuAction(_ action: @escaping @MainActor (OrganizerMenuAction) -> Void)
    func install(_ item: HelperItem)
    func remove(_ item: HelperItem)
    func setLength(_ length: CGFloat, for item: HelperItem)
    func setExpanded(_ expanded: Bool)
    /// The helper's window in screen coordinates, or nil while the bar gives none.
    func frame(of item: HelperItem) -> CGRect?
    /// False when macOS or the person took the helper out of the menu bar (System Settings › Menu Bar).
    func isVisible(_ item: HelperItem) -> Bool
    func updateMenu(_ state: OrganizerMenuState)
}

/// Another organizer is usually an agent app, and the workspace announces neither the launch nor the exit of one.
/// The list of running applications is the only place that shows it leave.
@MainActor
public protocol RunningApplicationsWatcher: AnyObject {
    func watch(_ changed: @escaping @MainActor () -> Void)
    func stopWatching()
}

/// The hidden bar: an arrow, a divider whose length grows to push the icons left of it out of sight, and an optional
/// double divider whose section stays hidden until you arrange. Ported from the old app with its fixes: geometry is
/// re-checked before every hide, so the arrow can never end up hidden behind its own divider; a resize is given a
/// second to settle before its frame is judged; nothing is resized while the mouse is down (a Command-drag); a bar
/// that gives no frames keeps the intent instead of guessing.
///
/// Whatever happens, the icons come back: `stop()`, quitting and deinit restore every helper to its compact width
/// before removing it, and any doubt about the arrangement reveals everything.
@MainActor
@Observable
public final class MenuBarOrganizer {
    public private(set) var isEnabled = false
    public private(set) var isInstalled = false
    public private(set) var isExpanded = true
    public private(set) var isEditingArrangement = false
    public private(set) var issue: String?
    @ObservationIgnored public var onShowSettings: (@MainActor () -> Void)?
    @ObservationIgnored public var onSettingsChange: (@MainActor (HiddenBarSettings) -> Void)?
    /// Why the organizer is on but has taken its arrow away; nothing else in the menu bar says so then.
    public var menuNotice: String? { isEnabled && !isInstalled ? issue : nil }
    /// How often the timer looks at the bar right now; nil while no timer runs.
    public var scheduledTickInterval: TimeInterval? { timer?.timeInterval ?? plannedInterval }

    @ObservationIgnored private let items: any HelperStatusItems
    @ObservationIgnored private let applications: any RunningApplicationsWatcher
    @ObservationIgnored private let environment: @MainActor () -> MenuBarEnvironment
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private let automaticTicks: Bool
    @ObservationIgnored private var settings = HiddenBarSettings()
    @ObservationIgnored private var installed = Set<HelperItem>()
    @ObservationIgnored private var timer: Timer?
    /// The interval a test organizer (no automatic ticks) would run its timer at.
    @ObservationIgnored private var plannedInterval: TimeInterval?
    @ObservationIgnored private var screenObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var deadline: TimeInterval?
    @ObservationIgnored private var hoverStarted: TimeInterval?
    // A hide that waits for a tick that can judge the bar: at start when the icons are to start hidden, and when the
    // arrow or the shortcut asked while the bar gave no frames.
    @ObservationIgnored private var pendingCollapse = false
    // Only the hide at start yields to an open settings page; one that was asked for does not.
    @ObservationIgnored private var pendingCollapseAsked = false
    @ObservationIgnored private var settingsVisible = false
    @ObservationIgnored private var appliedLengths: [HelperItem: CGFloat] = [:]
    /// From the last layout, for a release that can no longer ask the environment.
    @ObservationIgnored private var statusItemPadding = MenuBarEnvironment.systemStatusItemPadding
    @ObservationIgnored private var menuTracking = false
    @ObservationIgnored private var awaitingCompetitorQuit = false
    // AppKit updates the width synchronously, but WindowServer moves the spacer later. That intermediate rectangle is
    // not a reversed arrangement.
    @ObservationIgnored private var layoutSettlesAt: TimeInterval = 0
    // Something may have changed the bar since the last tick that could judge it: a start, new settings, another
    // display, a drag.
    @ObservationIgnored private var validationDue = false

    public init(statusItems: (any HelperStatusItems)? = nil, applications: (any RunningApplicationsWatcher)? = nil,
                automaticTicks: Bool = true, environment: (@MainActor () -> MenuBarEnvironment)? = nil,
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.items = statusItems ?? NativeHelperStatusItems()
        self.applications = applications ?? WorkspaceApplicationsWatcher()
        self.automaticTicks = automaticTicks
        self.environment = environment ?? { MenuBarEnvironment.live() }
        self.now = now
        items.setMenuAction { [weak self] in self?.perform($0) }
    }

    /// Installs the helpers (when they aren't yet) and applies `settings`. Called at start and on every change.
    public func configure(enabled: Bool, settings: HiddenBarSettings) {
        guard enabled else { stop(); return }
        let previous = self.settings
        self.settings = settings.normalized
        isEnabled = true
        let env = environment()
        statusItemPadding = env.statusItemPadding
        guard checkAvailability(env) else { return }
        let starting = !isInstalled
        if starting {
            // Whatever kept the helpers away is over.
            if issue != nil { issue = nil }
            // New status items are inserted on the left, so the recovery arrow comes first.
            install(.toggle); install(.divider)
            isInstalled = true
            pendingCollapse = self.settings.startHidden; pendingCollapseAsked = false
            if automaticTicks {
                screenObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.screensChanged() }
                }
            }
        }
        if self.settings.alwaysHiddenSection {
            install(.permanentDivider)
            // A new double divider sits wherever macOS puts it: show everything so it can be placed.
            if !starting && !previous.alwaysHiddenSection { isEditingArrangement = true; isExpanded = true }
        } else {
            remove(.permanentDivider)
        }
        // Install at normal widths first. The first tick validates macOS's restored order.
        if !env.mouseDown {
            if !items.isVisible(.toggle) {
                isExpanded = true
                issue = Self.arrowRemoved
                applyLengths(env, allowPermanentCollapse: false)
            } else if geometryAvailable, let problem = arrangementIssue(env) {
                if now() >= layoutSettlesAt {
                    isExpanded = true
                    issue = problem
                    applyLengths(env, allowPermanentCollapse: false)
                }
            } else {
                applyLengths(env, allowPermanentCollapse: !starting && geometryAvailable)
            }
        }
        if starting || previous != self.settings { resetDeadline() }
        validationDue = true
        scheduleTicks()
    }

    /// Takes every helper away at its compact width, so every icon is in sight again.
    public func stop() {
        tearDown()
        awaitCompetitorQuit(false)
        isEnabled = false
        issue = nil
    }

    /// The arrow: hides shown icons, shows hidden ones, and ends arranging by hiding.
    public func toggle() {
        guard isInstalled else { return }
        defer { scheduleTicks() }
        if isEditingArrangement {
            guard arrangementIssue(environment()) == nil else {
                // A spacer that is still settling or a bar without frames is not yet a problem to explain.
                let judged = (!items.isVisible(.toggle) || geometryAvailable) && now() >= layoutSettlesAt
                setEditingArrangement(false)
                if judged { onShowSettings?() }
                return
            }
            // End arranging and hide with one resize. Hiding after the second divider has been resized would judge a
            // spacer that has its new width but not yet its new place.
            pendingCollapse = false
            isEditingArrangement = false
            collapse()
            // A held mouse button keeps the icons shown; arranging ends all the same.
            if isExpanded { setEditingArrangement(false) }
            return
        }
        guard isExpanded else { reveal(); return }
        collapse()
        guard isExpanded else { return }
        // Nothing was hidden. An arrangement problem is explained on the page that tells how to repair it; a bar
        // that gives no frames for a moment is asked again by the timer.
        if issue != nil { onShowSettings?() } else if !geometryAvailable { pendingCollapse = true; pendingCollapseAsked = true }
    }

    /// Hides the icons, as the arrow does, unless they are hidden already.
    public func hide() {
        guard isInstalled, isExpanded || isEditingArrangement else { return }
        toggle()
    }

    public func reveal() {
        guard isInstalled else { return }
        pendingCollapse = false
        isExpanded = true
        applyLengths(environment())
        resetDeadline()
        scheduleTicks()
    }

    /// Shows both sections and pauses auto-hide while the person Command-drags icons into place.
    public func setEditingArrangement(_ editing: Bool) {
        guard isInstalled else { return }
        pendingCollapse = false
        isExpanded = true
        isEditingArrangement = editing
        let env = environment()
        let judged = (!items.isVisible(.toggle) || geometryAvailable) && now() >= layoutSettlesAt
        if !editing {
            if judged, let problem = arrangementIssue(env) {
                isEditingArrangement = true
                issue = problem
            } else {
                issue = nil
                if !judged { validationDue = true }
            }
        } else {
            issue = nil
        }
        applyLengths(env, allowPermanentCollapse: editing || judged)
        resetDeadline()
        scheduleTicks()
    }

    /// Whether the settings page can be seen. Hidden icons stay shown while it is, and arranging ends when it goes.
    public func setSettingsVisible(_ visible: Bool) {
        guard settingsVisible != visible else { return }
        settingsVisible = visible
        if visible { pendingCollapse = false }
        if !visible && isEditingArrangement { setEditingArrangement(false) }
        resetDeadline()
        scheduleTicks()
    }

    /// A display was connected, removed or resized. The helpers' windows follow the screens a moment later, so this
    /// only brings the next tick forward instead of judging the old frames.
    public func screensChanged() {
        guard isInstalled else { return }
        validationDue = true
        scheduleTicks()
    }

    /// One bounded timer drives geometry, display changes, hover and the auto-hide deadline. Tests call it with an
    /// injected clock and fake status items.
    public func tick() {
        guard isInstalled else { return }
        defer { scheduleTicks() }
        let env = environment()
        statusItemPadding = env.statusItemPadding
        guard checkAvailability(env) else { return }
        // A dragged item temporarily crosses its neighbours or loses its window. Resizing now would fight macOS's
        // placement gesture and make the bar jump.
        if env.mouseDown { layoutSettlesAt = 0; validationDue = true; resetDeadline(); return }
        guard !menuTracking else { resetDeadline(); return }
        // An arrow taken out of the bar can't bring the icons back: show them and say why.
        if !items.isVisible(.toggle) {
            validationDue = false
            isExpanded = true
            if issue != Self.arrowRemoved { issue = Self.arrowRemoved }
            pendingCollapse = false
            applyLengths(env, allowPermanentCollapse: false)
            resetDeadline()
            return
        }
        // Auto-hidden menu bars and Space transitions may briefly supply no frames. Keep the intent until that can be
        // told apart from a genuinely unsafe order.
        guard geometryAvailable else { resetDeadline(); return }
        validationDue = false
        if let problem = arrangementIssue(env) {
            guard now() >= layoutSettlesAt else { return }
            isExpanded = true
            issue = problem
            pendingCollapse = false
            applyLengths(env, allowPermanentCollapse: false)
            resetDeadline()
            return
        }
        if issue != nil { issue = nil }
        // Hide at start before anything else is resized: the order was judged just now, and the second divider at its
        // new width would still be at its old place for collapse().
        if pendingCollapse && !env.pointerInMenuBar && !env.mouseDown {
            pendingCollapse = false
            if (pendingCollapseAsked || !settingsVisible) && !isEditingArrangement { collapse() }
        }
        applyLengths(env)
        if !isExpanded && settings.showOnHover && env.pointerInMenuBar && !env.mouseDown {
            if let start = hoverStarted, now() - start >= 0.5 { reveal(); hoverStarted = nil }
            else if hoverStarted == nil { hoverStarted = now() }
        } else { hoverStarted = nil }
        guard isExpanded, settings.autoHide, !isEditingArrangement else { return }
        if env.pointerInMenuBar || env.mouseDown || settingsVisible { resetDeadline(); return }
        if let deadline, now() >= deadline { collapse() }
    }

    /// A helper's window frame while it is in the bar, for the page's picture.
    public func helperFrame(_ item: HelperItem) -> CGRect? {
        installed.contains(item) ? items.frame(of: item) : nil
    }

    static let arrowRemoved = "Frog's arrow is turned off in System Settings › Menu Bar. Turn it back on to hide icons again."

    private func collapse() {
        let env = environment()
        guard isInstalled, !isEditingArrangement else { return }
        guard checkAvailability(env) else { return }
        if !items.isVisible(.toggle) {
            issue = Self.arrowRemoved
            updateMenu()
            return
        }
        guard !env.mouseDown, geometryAvailable else { return }
        if let problem = arrangementIssue(env) {
            if now() >= layoutSettlesAt { issue = problem; updateMenu() }
            return
        }
        issue = nil
        isExpanded = false
        deadline = nil
        applyLengths(env)
    }

    private var geometryAvailable: Bool {
        // While collapsed, the inflated single divider can push the permanent divider off-screen, where macOS may
        // report no frame for it. Only the arrow and single divider are required to judge a collapsed bar.
        let required: Set<HelperItem> = isExpanded ? installed : installed.intersection([.toggle, .divider])
        return required.allSatisfy { role in
            guard let frame = items.frame(of: role) else { return false }
            return frame.width > 0 && frame.height > 0
        }
    }

    private func arrangementIssue(_ env: MenuBarEnvironment) -> String? {
        guard items.isVisible(.toggle) else { return Self.arrowRemoved }
        guard let arrow = items.frame(of: .toggle), let divider = items.frame(of: .divider),
              arrow.width > 0, divider.width > 0 else {
            return "Waiting for the menu bar. If Frog's arrow is missing, quit other menu bar organizers, then reopen Frog."
        }
        // The arrow's window fills the bar, which may be taller than the band known here; what must hold is that it
        // sits in the bar and clears the notch sideways.
        let center = CGPoint(x: arrow.midX, y: arrow.midY)
        guard env.screens.contains(where: { $0.menuRegions.contains(where: { region in
            arrow.minX >= region.minX - 1 && arrow.maxX <= region.maxX + 1 && region.insetBy(dx: 0, dy: -2).contains(center)
        }) }) else {
            return "Frog's arrow is off-screen or behind the notch. Show all here, then Command-drag the arrow into the visible right side of the menu bar."
        }
        guard divider.maxX <= arrow.minX + 1, abs(divider.midY - arrow.midY) < 4 else {
            return "Command-drag Frog's divider to the left of its arrow. Frog keeps everything shown until the arrow is safely on the right."
        }
        if settings.alwaysHiddenSection && isExpanded {
            guard let permanent = items.frame(of: .permanentDivider), permanent.width > 0,
                  permanent.maxX <= divider.minX + 1, abs(permanent.midY - divider.midY) < 4 else {
                return "Command-drag the double divider to the left of the single divider. Frog keeps everything shown until it is there."
            }
        }
        return nil
    }

    private func checkAvailability(_ env: MenuBarEnvironment) -> Bool {
        let problem: String?
        if let competitor = env.competingOrganizer {
            problem = "\(competitor) is running. Quit it to use Frog's hidden bar."
        } else if !env.supportsLengthTechnique {
            problem = "This macOS version does not support the public status-item spacing technique. Frog has left your menu bar as it is."
        } else { problem = nil }
        // No timer runs while the helpers are removed, so the quit has to be noticed apart from it.
        awaitCompetitorQuit(env.competingOrganizer != nil)
        guard let problem else { return true }
        tearDown()
        issue = problem
        return false
    }

    private func awaitCompetitorQuit(_ waiting: Bool) {
        guard waiting != awaitingCompetitorQuit else { return }
        awaitingCompetitorQuit = waiting
        guard waiting else { applications.stopWatching(); return }
        applications.watch { [weak self] in
            guard let self, self.isEnabled, !self.isInstalled, self.environment().competingOrganizer == nil else { return }
            self.configure(enabled: true, settings: self.settings)
        }
    }

    private func install(_ item: HelperItem) {
        guard installed.insert(item).inserted else { return }
        items.install(item)
    }

    private func remove(_ item: HelperItem) {
        guard installed.remove(item) != nil else { return }
        // Compact first, so no inflated spacer outlives its item for a frame.
        items.setLength(item.revealedLength(padding: statusItemPadding), for: item)
        items.remove(item)
        appliedLengths[item] = nil
    }

    private func applyLengths(_ env: MenuBarEnvironment, allowPermanentCollapse: Bool = true) {
        statusItemPadding = env.statusItemPadding
        for item in HelperItem.allCases where installed.contains(item) {
            let revealed: Bool
            switch item {
            case .toggle: revealed = true
            case .divider: revealed = isExpanded || isEditingArrangement
            case .permanentDivider: revealed = isEditingArrangement || !allowPermanentCollapse
            }
            let length = revealed ? item.revealedLength(padding: env.statusItemPadding) : env.collapsedLength
            if appliedLengths[item] != length {
                if appliedLengths[item] != nil { layoutSettlesAt = now() + 1 }
                items.setLength(length, for: item)
                appliedLengths[item] = length
            }
        }
        items.setExpanded(isExpanded)
        updateMenu()
    }

    private func updateMenu() {
        items.updateMenu(OrganizerMenuState(expanded: isExpanded, arranging: isEditingArrangement, autoHide: settings.autoHide,
                                            issue: issue))
    }

    private func perform(_ action: OrganizerMenuAction) {
        switch action {
        case .toggle: toggle()
        case .arrange: setEditingArrangement(!isEditingArrangement)
        case .autoHide:
            var value = settings
            value.autoHide.toggle()
            onSettingsChange?(value)
        case .settings: onShowSettings?()
        case .tracking(let tracking): menuTracking = tracking; resetDeadline()
        }
    }

    private func resetDeadline() {
        deadline = isExpanded && settings.autoHide ? now() + settings.autoHideSeconds : nil
    }

    /// Half a second while something waits on the clock or the pointer. At rest only a rearranged bar or a second
    /// organizer is left to notice, and that may take longer.
    var tickInterval: TimeInterval? {
        guard isInstalled else { return nil }
        let waiting = validationDue || pendingCollapse || issue != nil || isEditingArrangement
            || now() < layoutSettlesAt || (isExpanded ? settings.autoHide : settings.showOnHover)
        return waiting ? 0.5 : 2
    }

    private func scheduleTicks() {
        let interval = tickInterval
        guard automaticTicks else { plannedInterval = interval; return }
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate(); timer = nil
        guard let interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval < 1 ? 0.1 : 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tearDown() {
        timer?.invalidate(); timer = nil
        plannedInterval = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        statusItemPadding = environment().statusItemPadding
        // Restore every helper's compact width before removing any, so no inflated spacer outlives its item or saves wide.
        for item in HelperItem.allCases where installed.contains(item) {
            items.setLength(item.revealedLength(padding: statusItemPadding), for: item)
        }
        for item in HelperItem.allCases.reversed() { remove(item) }
        isInstalled = false; isExpanded = true; isEditingArrangement = false
        deadline = nil; hoverStarted = nil; pendingCollapse = false; pendingCollapseAsked = false
        menuTracking = false
        layoutSettlesAt = 0
        validationDue = false
    }

    isolated deinit {
        timer?.invalidate()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        applications.stopWatching()
        for item in HelperItem.allCases.reversed() where installed.contains(item) {
            items.setLength(item.revealedLength(padding: statusItemPadding), for: item)
            items.remove(item)
        }
    }
}
