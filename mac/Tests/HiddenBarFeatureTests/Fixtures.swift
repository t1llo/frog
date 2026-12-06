import AppKit
@testable import HiddenBarFeature

/// An organizer with fake status items, a fake list of running apps, a settable clock and a settable environment.
/// Nothing touches the real menu bar, and no timer runs: tests call `tick()` themselves.
@MainActor
final class OrganizerFixture {
    let items = FakeHelperItems()
    let applications = FakeApplications()
    var time: TimeInterval = 0
    var env = MenuBarEnvironment(screens: [MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                                         menuRegions: [CGRect(x: 0, y: 876, width: 1440, height: 24)])])
    lazy var organizer = makeOrganizer()

    func makeOrganizer() -> MenuBarOrganizer {
        MenuBarOrganizer(statusItems: items, applications: applications, automaticTicks: false,
                         environment: { [unowned self] in self.env }, now: { [unowned self] in self.time })
    }
}

/// Helper items as a real bar lays them out: the arrow's right edge at x 1300, the divider's window ending where the
/// arrow's begins, the double divider 100 points further left.
@MainActor
final class FakeHelperItems: HelperStatusItems {
    var created: [HelperItem] = []
    var active = Set<HelperItem>()
    var lengths: [HelperItem: CGFloat] = [:]
    /// The arrow Command-dragged left of its divider.
    var reversed = false
    /// False while the bar gives no frames (an auto-hidden bar, a Space transition).
    var framesAvailable = true
    /// The arrow taken out of the bar in System Settings.
    var arrowHidden = false
    /// Width changes keep the old origin until `settleLayout()`, as WindowServer does.
    var delaysLayout = false
    var bar: (y: CGFloat, height: CGFloat) = (876, 24)
    /// What the system adds around an item's own length.
    var padding: CGFloat = 0
    private var pendingOrigins: [HelperItem: CGFloat] = [:]
    func settleLayout() { pendingOrigins.removeAll() }
    var menuState: OrganizerMenuState?
    var menuAction: (@MainActor (OrganizerMenuAction) -> Void)?
    var menuActionsSet = 0
    var expanded: Bool?
    /// The length each helper had when it was taken out of the bar.
    var removedLengths: [HelperItem: CGFloat] = [:]

    func setMenuAction(_ action: @escaping @MainActor (OrganizerMenuAction) -> Void) { menuAction = action; menuActionsSet += 1 }
    func updateMenu(_ state: OrganizerMenuState) { menuState = state }
    func install(_ item: HelperItem) { created.append(item); active.insert(item) }
    func remove(_ item: HelperItem) { removedLengths[item] = lengths[item]; active.remove(item); lengths[item] = nil }
    func setLength(_ length: CGFloat, for item: HelperItem) {
        if delaysLayout, lengths[item] != length, let old = frame(of: item) { pendingOrigins[item] = old.minX }
        lengths[item] = length
    }
    func setExpanded(_ expanded: Bool) { self.expanded = expanded }
    func isVisible(_ item: HelperItem) -> Bool { item == .toggle ? !arrowHidden : true }

    func frame(of item: HelperItem) -> CGRect? {
        guard framesAvailable, active.contains(item) else { return nil }
        let width = lengths[item] ?? 18
        let dividerRight = 1300 - (lengths[.toggle] ?? 24) - padding
        let right: CGFloat
        switch item {
        case .toggle: right = reversed ? 900 : 1300
        case .divider: right = dividerRight
        case .permanentDivider: right = dividerRight - (lengths[.divider] ?? 18) - padding - 100
        }
        return CGRect(x: pendingOrigins[item] ?? right - width - padding, y: bar.y, width: width + padding, height: bar.height)
    }
}

@MainActor
final class FakeApplications: RunningApplicationsWatcher {
    var changed: (@MainActor () -> Void)?
    func watch(_ changed: @escaping @MainActor () -> Void) { self.changed = changed }
    func stopWatching() { changed = nil }
}
