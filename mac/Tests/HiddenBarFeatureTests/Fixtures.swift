import AppKit
import ApplicationServices
import FrogAccessibility
import FrogCore
import Synchronization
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
    /// The double divider Command-dragged right of the single divider.
    var permanentReversed = false
    /// False while the bar gives no frames (an auto-hidden bar, a Space transition).
    var framesAvailable = true
    /// The arrow taken out of the bar in System Settings.
    var arrowHidden = false
    /// Real AppKit also stops reporting a window frame when a status item's `isVisible` is false.
    var arrowHiddenDropsFrame = false
    /// When the single divider is inflated, macOS can push `.permanentDivider` off-screen and return nil for its frame.
    var permanentDividerDropsFrame = false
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
        if item == .toggle, arrowHidden, arrowHiddenDropsFrame { return nil }
        if item == .permanentDivider, permanentDividerDropsFrame { return nil }
        let width = lengths[item] ?? 18
        let dividerRight = 1300 - (lengths[.toggle] ?? 24) - padding
        let right: CGFloat
        switch item {
        case .toggle: right = reversed ? 900 : 1300
        case .divider: right = dividerRight
        case .permanentDivider:
            right = permanentReversed ? dividerRight + 10 : dividerRight - (lengths[.divider] ?? 18) - padding - 100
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

@MainActor
final class FakeAppNavigation: AppNavigation {
    var shown: [FeatureID?] = []
    func showSettings(_ feature: FeatureID?) { shown.append(feature) }
}

/// An in-memory `AccessibilityService` for testing `MenuBarScanner` and `HiddenBarModel` without touching real apps.
/// Synthetic `AXElement` handles are minted locally via `LiveAccessibilityService.application(_:)` (which sends no IPC).
final class FakeAccessibilityService: AccessibilityService {
    struct FakeItem: Sendable {
        var frame: CGRect?
        var identifier: String?
        var description: String?
        var title: String?
        var frameError: AccessibilityError?
        var attributeError: AccessibilityError?
    }

    struct AppConfig: Sendable {
        var items: [FakeItem] = []
        var unresponsive = false
        var error: AccessibilityError?
        var delay: Duration?
    }

    private struct State: Sendable {
        var isTrusted = true
        var apps: [pid_t: AppConfig] = [:]
        var bars: [AXElement: pid_t] = [:]
        var children: [AXElement: (pid: pid_t, item: FakeItem)] = [:]
        var nextSyntheticPID: pid_t = 900_000
        var queriedPIDs: [pid_t] = []
        var queriedChildren: Int = 0
        var sawMainThread = false
    }

    private let state = Mutex(State())
    private let mint = LiveAccessibilityService()

    var isTrusted: Bool {
        get { state.withLock { $0.isTrusted } }
        set { state.withLock { $0.isTrusted = newValue } }
    }

    var queriedPIDs: [pid_t] { state.withLock { $0.queriedPIDs } }
    var queriedChildren: Int { state.withLock { $0.queriedChildren } }
    var sawMainThread: Bool { state.withLock { $0.sawMainThread } }

    func setApp(_ pid: pid_t, config: AppConfig) {
        state.withLock { $0.apps[pid] = config }
    }

    func resetLog() {
        state.withLock {
            $0.queriedPIDs = []
            $0.queriedChildren = 0
            $0.sawMainThread = false
        }
    }

    func application(_ pid: pid_t) -> AXElement { mint.application(pid) }
    func systemWide() -> AXElement { mint.systemWide() }
    func isUnresponsive(_ pid: pid_t) -> Bool { state.withLock { $0.apps[pid]?.unresponsive ?? false } }

    private func mintElement() -> AXElement {
        let synthetic = state.withLock { state -> pid_t in
            let pid = state.nextSyntheticPID
            state.nextSyntheticPID += 1
            return pid
        }
        return mint.application(synthetic)
    }

    private static func isOnMainThread() -> Bool { Thread.isMainThread }

    func read<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Value {
        let onMain = Self.isOnMainThread()
        if onMain { state.withLock { $0.sawMainThread = true } }
        if attribute.name == "AXExtrasMenuBar" {
            let pid = element.pid
            let config = state.withLock { state -> AppConfig? in
                state.queriedPIDs.append(pid)
                return state.apps[pid]
            }
            if let delay = config?.delay { try? await Task.sleep(for: delay) }
            if let error = config?.error { throw error }
            if config?.unresponsive == true { throw .unresponsive(pid: pid) }
            guard config != nil else { throw .noValue(attribute.name) }
            let bar = mintElement()
            state.withLock { $0.bars[bar] = pid }
            guard let typed = bar as? Value else { throw .typeMismatch(attribute.name) }
            return typed
        }
        if attribute.name == kAXChildrenAttribute {
            let pid = state.withLock { $0.bars[element] }
            guard let pid, let config = state.withLock({ $0.apps[pid] }) else { throw .noValue(attribute.name) }
            var elements: [AXElement] = []
            for item in config.items {
                let child = mintElement()
                state.withLock { $0.children[child] = (pid, item) }
                elements.append(child)
            }
            guard let typed = elements as? Value else { throw .typeMismatch(attribute.name) }
            return typed
        }
        guard let entry = state.withLock({ $0.children[element] }) else { throw .noValue(attribute.name) }
        if let error = entry.item.attributeError { throw error }
        let stringValue: String? = switch attribute.name {
        case kAXIdentifierAttribute: entry.item.identifier
        case kAXDescriptionAttribute: entry.item.description
        case kAXTitleAttribute: entry.item.title
        default: nil
        }
        guard let stringValue else { throw .noValue(attribute.name) }
        guard let typed = stringValue as? Value else { throw .typeMismatch(attribute.name) }
        return typed
    }

    func frame(of window: AXElement) async throws(AccessibilityError) -> CGRect {
        let onMain = Self.isOnMainThread()
        let entry = state.withLock { state -> (pid: pid_t, item: FakeItem)? in
            if onMain { state.sawMainThread = true }
            state.queriedChildren += 1
            return state.children[window]
        }
        guard let entry else { throw .noValue("AXFrame") }
        if let error = entry.item.frameError { throw error }
        guard let frame = entry.item.frame else { throw .noValue("AXFrame") }
        return frame
    }

    func read<Parameter, Value>(_ attribute: AXParameterizedAttribute<Parameter, Value>, _ parameter: Parameter,
                                of element: AXElement) async throws(AccessibilityError) -> Value {
        throw .unsupported(attribute.name)
    }

    func write<Value>(_ attribute: AXAttribute<Value>, _ value: Value, of element: AXElement) async throws(AccessibilityError) {
        throw .unsupported(attribute.name)
    }

    func isSettable<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Bool {
        false
    }

    func perform(_ action: AXAction, on element: AXElement) async throws(AccessibilityError) {
        throw .unsupported(action.rawValue)
    }

    func setFrame(_ frame: CGRect, of window: AXElement, resize: Bool) async throws(AccessibilityError) {
        throw .unsupported("AXFrame")
    }

    func windowInfo(of window: AXElement) async throws(AccessibilityError) -> AXWindowInfo {
        throw .unsupported("AXWindowInfo")
    }

    func windows(of pid: pid_t) async throws(AccessibilityError) -> AXWindowList {
        AXWindowList(windows: [], complete: true)
    }

    func windowNumber(of window: AXElement) async -> UInt32? { nil }
    func window(of pid: pid_t, number: UInt32) async throws(AccessibilityError) -> AXElement? { nil }

    func observe(pid: pid_t) async throws(AccessibilityError) -> AXObservation {
        throw .unsupported("AXObserver")
    }

    func watch(_ element: AXElement, for notifications: [AXNotification], in observation: AXObservation) async throws(AccessibilityError) {}
    func unwatch(_ element: AXElement, in observation: AXObservation) async {}
    func cancel(_ observation: AXObservation) async {}
    func resetAccessibilityMode(pid: pid_t) async {}
}
