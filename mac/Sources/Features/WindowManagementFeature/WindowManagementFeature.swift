import AppKit
public import FrogCore
import FrogInput
import FrogKit
import FrogWindows
import Observation
public import SwiftUI

/// Snap and tile windows with keys: a shortcut per layout, the layout picker, the cheat sheet and drag to snap with
/// zones. Its panels and its mouse monitor exist only while it runs and their switches are on.
@MainActor
public final class WindowManagementFeature: Feature {
    public static let info = FeatureInfo(id: "windows", name: "Windows", symbol: "rectangle.split.2x1", group: .windows,
                                         summary: "Snap and tile windows with keys")
    static let noTarget = "There is no window to arrange. Click a window first."

    private let context: FeatureContext
    let settings: SettingsBox<WindowsSettings>
    let model = WindowsModel()
    private let environment: WindowsEnvironment
    private var windows: (any WindowService)?
    private var input: (any InputService)?

    private(set) var running = false
    /// Goes up with every start, so an observation left from an earlier run never acts.
    private var generation = 0
    /// What is registered, by action: its combo and the token that keeps it.
    private(set) var registered: [ActionID: (combo: KeyCombo, token: InputSubscription)] = [:]
    private var actionsOffered: Set<ActionID> = []
    private(set) var dragMonitor: WindowDragMonitor?
    private var moveTask: Task<Void, Never>?
    private var leaseTask: Task<WindowLease, Never>?
    private var stopTask: Task<Void, Never>?

    private var picker: (any WindowPanelPresenting)?
    let pickerState = LayoutPickerState()
    private var pickerTarget: WindowID?
    private var pickerTask: Task<Void, Never>?
    private var pickerApplyTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var cheatSheet: (any CheatSheetPanelPresenting)?
    private let cheatSheetState = CheatSheetState()
    private var cheatSheetEscape: InputSubscription?
    private var cheatSheetWatchdog: Task<Void, Never>?
    private var cheatSheetObservers: [any NSObjectProtocol] = []
    private var previewOverlay: WindowPreviewOverlay?
    private var zoneOverlays: SnapZoneOverlays?

    public convenience init(context: FeatureContext) {
        self.init(context: context, environment: .live)
    }

    init(context: FeatureContext, environment: WindowsEnvironment) {
        self.context = context
        self.environment = environment
        settings = context.settings(WindowsSettings.self)
    }

    // MARK: Running

    public func start() async {
        guard !running || stopTask != nil else { return }
        let targetGeneration = generation &+ 1
        generation = targetGeneration
        if let stopTask {
            await stopTask.value
            guard generation == targetGeneration else { return }
        }
        guard !running else { return }
        running = true
        let windows = context.service((any WindowService).self)
        self.windows = windows
        input = context.service((any InputService).self)
        // The window list is shared with the switcher; leases keep it running until the last feature stops.
        leaseTask = Task { await windows.lease() }
        model.macOS = environment.macOS()
        apply()
        observeSettings()
    }

    public func stop() async {
        guard running || stopTask != nil else { return }
        generation &+= 1
        running = false
        for entry in registered.values { entry.token.cancel() }
        registered = [:]
        model.shortcutProblems = [:]
        context.actions.removeAll(owner: Self.info.id)
        actionsOffered = []
        dragMonitor?.stop()
        dragMonitor = nil
        pickerTask?.cancel(); pickerTask = nil
        pickerApplyTask?.cancel(); pickerApplyTask = nil
        previewTask?.cancel(); previewTask = nil
        closePicker()
        closeCheatSheet()
        previewOverlay?.close(); previewOverlay = nil
        zoneOverlays?.close(); zoneOverlays = nil
        pickerTarget = nil
        // Clear state before awaiting lease release so an overlapping start() is never wiped out.
        moveTask = nil
        windows = nil
        input = nil
        let pendingLease = leaseTask
        leaseTask = nil
        let previousStop = stopTask
        let task = Task {
            await previousStop?.value
            if let pendingLease {
                let lease = await pendingLease.value
                await lease.release()
            }
        }
        stopTask = task
        await task.value
        if stopTask == task { stopTask = nil }
    }

    /// The input service, for the page's recorders; there whether or not the feature runs.
    var inputService: (any InputService)? { context.services.resolveIfPresent((any InputService).self) }

    public func settingsView() -> AnyView {
        AnyView(WindowsPage(feature: self))
    }

    /// Brings what runs in line with the settings: actions, shortcuts, panels and the drag monitor.
    func apply() {
        guard running else { return }
        let value = settings.value
        offerActions(value)
        registerShortcuts(value)
        if value.layoutPicker { preparePicker() } else { closePicker() }
        if value.cheatSheetShortcut != nil { prepareCheatSheet() } else { closeCheatSheet() }
        if value.watchesDrags { startDragMonitor(watchesModifiers: value.zoneOverlay) } else { stopDragMonitor() }
    }

    private func observeSettings() {
        guard running else { return }
        let generation = generation
        withObservationTracking { _ = settings.value } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.running, self.generation == generation else { return }
                self.apply()
                self.observeSettings()
            }
        }
    }

    // MARK: Actions

    private func offerActions(_ value: WindowsSettings) {
        var wanted = Set(WindowAction.allCases.map(\.actionID))
        if value.layoutPicker { wanted.insert(WindowCommand.layoutPicker.actionID) }
        guard wanted != actionsOffered else { return }
        context.actions.removeAll(owner: Self.info.id)
        context.actions.register(actions(layoutPicker: value.layoutPicker), owner: Self.info.id)
        actionsOffered = wanted
    }

    func actions(layoutPicker: Bool) -> [Action] {
        var actions = WindowAction.allCases.map { layout in
            Action(id: layout.actionID, title: layout.title, subtitle: "Window layout",
                   keywords: ["window", "layout", "move", "resize", "snap"] + layout.keywords, symbol: layout.symbol) { [weak self] input in
                guard let self else { return }
                // Only a shortcut pressed again cycles a half; the command bar asks for the same layout each time.
                try await self.perform(layout, cycling: input.source == .shortcut)
            }
        }
        if layoutPicker {
            actions.append(Action(id: WindowCommand.layoutPicker.actionID, title: WindowCommand.layoutPicker.title,
                                  keywords: ["window", "layout", "arrange", "snap", "picker"],
                                  symbol: WindowCommand.layoutPicker.symbol) { [weak self] _ in self?.togglePicker() })
        }
        return actions
    }

    /// Applies a layout to a window (the front app's focused window when `id` is nil), after any move still under way,
    /// so a half pressed twice cycles from where the first press put it.
    func perform(_ action: WindowAction, on id: WindowID? = nil, cycling: Bool) async throws {
        guard let windows else { return }
        let options = settings.value.layoutOptions(environment.macOS(), cycling: cycling)
        let previous = moveTask
        let move = Task { @MainActor () -> WindowError? in
            await previous?.value
            do throws(WindowError) {
                try await windows.perform(action, on: id, options: options)
                return nil
            } catch { return error }
        }
        moveTask = Task { _ = await move.value }
        if let error = await move.value {
            model.lastProblem = error.description
            context.log.info("\(action.title): \(error.description)")
            throw error
        }
        model.lastProblem = nil
        // Chosen from a Frog window, Frog is in front: give the moved window's app its focus back.
        environment.refocus(windows.snapshot.frontPID)
    }

    // MARK: Shortcuts

    /// The shortcuts that should be registered now, with what each does.
    private func wantedShortcuts(_ value: WindowsSettings) -> [ActionID: (combo: KeyCombo, press: @MainActor () -> Void, release: (@MainActor () -> Void)?)] {
        var wanted: [ActionID: (combo: KeyCombo, press: @MainActor () -> Void, release: (@MainActor () -> Void)?)] = [:]
        for (action, combo) in value.shortcuts {
            wanted[action.actionID] = (combo, { [weak self] in self?.pressed(action) }, nil)
        }
        if value.layoutPicker, let combo = value.layoutPickerShortcut {
            wanted[WindowCommand.layoutPicker.actionID] = (combo, { [weak self] in self?.togglePicker() }, nil)
        }
        if let combo = value.cheatSheetShortcut {
            wanted[WindowCommand.cheatSheet.actionID] = (combo, { [weak self] in self?.showCheatSheet() },
                                                         { [weak self] in self?.hideCheatSheet() })
        }
        return wanted
    }

    private func registerShortcuts(_ value: WindowsSettings) {
        guard let input else { return }
        let wanted = wantedShortcuts(value)
        // Every change goes first, so two layouts can swap keys.
        for (id, entry) in registered where wanted[id]?.combo != entry.combo {
            entry.token.cancel()
            registered[id] = nil
            // Registering again forgets a held cheat sheet key, whose release then never comes.
            if id == WindowCommand.cheatSheet.actionID { hideCheatSheet() }
        }
        var problems: [ActionID: String] = [:]
        for (id, entry) in wanted.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where registered[id] == nil {
            do {
                let token = try input.register(entry.combo, for: id, onPress: entry.press, onRelease: entry.release)
                registered[id] = (entry.combo, token)
            } catch {
                problems[id] = error.description
            }
        }
        if model.shortcutProblems != problems { model.shortcutProblems = problems }
    }

    private func pressed(_ action: WindowAction) {
        Task { [weak self] in try? await self?.perform(action, cycling: true) }
    }

    /// Gives every layout and command without a shortcut its suggested one, where it is free.
    func useSuggestedShortcuts() {
        let input = inputService
        let result = WindowShortcutScheme.apply(to: settings.value) { combo in
            guard let input else { return false }
            if let owner = input.owner(of: combo) { return !owner.rawValue.hasPrefix("windows.") }
            return input.validate(combo, for: nil) != nil
        }
        model.suggestion = result.summary
        if result.settings != settings.value { settings.value = result.settings }
    }

    // MARK: Layout picker

    private func preparePicker() {
        guard picker == nil else { return }
        let state = pickerState
        let panel: any WindowPanelPresenting
        if let make = environment.makePickerPanel {
            panel = make(state)
        } else if environment.panels {
            panel = LivePickerPanel(state: state)
        } else {
            return
        }
        state.onSelect = { [weak self] in self?.showPreview($0) }
        state.onApply = { [weak self] in self?.applyPicker($0) }
        panel.onHide = { [weak self] in self?.pickerClosed() }
        picker = panel
    }

    private func closePicker() {
        picker?.tearDown()
        picker = nil
    }

    var pickerVisible: Bool { picker?.isShown == true }

    func togglePicker() {
        guard running, settings.value.layoutPicker else { return }
        preparePicker()
        guard let picker else { return }
        if picker.isShown { picker.hide(); return }
        pickerTarget = nil
        pickerApplyTask?.cancel(); pickerApplyTask = nil
        pickerState.reset(combos: settings.value.shortcuts, appName: environment.frontAppName(), status: nil)
        picker.show()
        // The window it arranges: read off the main thread, while the panel is already up.
        pickerTask?.cancel()
        pickerTask = Task { [weak self] in
            guard let windows = self?.windows else { return }
            let target = await windows.targetWindow()
            guard let self, !Task.isCancelled, self.pickerVisible else { return }
            self.pickerTarget = target?.id
            self.pickerTask = nil
            if let target { self.pickerState.appName = target.appName } else { self.pickerState.status = Self.noTarget }
            self.showPreview(self.pickerState.picker.selection)
        }
    }

    private func pickerClosed() {
        pickerTask?.cancel(); pickerTask = nil
        pickerApplyTask?.cancel(); pickerApplyTask = nil
        previewTask?.cancel(); previewTask = nil
        previewOverlay?.hide()
        pickerTarget = nil
    }

    /// Shows where the selected layout puts the target window, or nothing.
    private func showPreview(_ action: WindowAction?) {
        previewTask?.cancel()
        guard let action, let id = pickerTarget, let windows else { previewOverlay?.hide(); return }
        let options = settings.value.layoutOptions(environment.macOS(), cycling: false)
        previewTask = Task { [weak self] in
            let frame = await windows.preview(action, on: id, options: options)
            guard let self, !Task.isCancelled, self.pickerVisible else { return }
            guard let frame else { self.previewOverlay?.hide(); return }
            let overlay = self.previewOverlay ?? WindowPreviewOverlay()
            self.previewOverlay = overlay
            overlay.show(frame, below: self.picker?.nativePanel)
        }
    }

    private func applyPicker(_ action: WindowAction) {
        if let id = pickerTarget {
            picker?.hide()
            Task { [weak self] in try? await self?.perform(action, on: id, cycling: false) }
            return
        }
        guard let pending = pickerTask else {
            pickerState.status = Self.noTarget
            return
        }
        pickerApplyTask?.cancel()
        pickerApplyTask = Task { [weak self] in
            await pending.value
            guard let self, !Task.isCancelled, self.pickerVisible else { return }
            self.pickerApplyTask = nil
            guard let id = self.pickerTarget else {
                self.pickerState.status = Self.noTarget
                return
            }
            self.picker?.hide()
            try? await self.perform(action, on: id, cycling: false)
        }
    }

    // MARK: Cheat sheet

    var cheatSheetVisible: Bool { cheatSheet?.isShown == true }

    private func prepareCheatSheet() {
        guard cheatSheet == nil else { return }
        if let make = environment.makeCheatSheetPanel {
            cheatSheet = make(cheatSheetState)
        } else if environment.panels {
            cheatSheet = LiveCheatSheetPanel(state: cheatSheetState)
        }
    }

    private func showCheatSheet() {
        if let combo = settings.value.cheatSheetShortcut, !combo.modifiers.isEmpty,
           !environment.areModifiersDown(combo.modifiers) {
            return
        }
        prepareCheatSheet()
        guard let cheatSheet else { return }
        let sections = WindowCheatSheet.sections(settings.value)
        cheatSheet.show(sections: sections)
        if let input {
            cheatSheetEscape?.cancel()
            cheatSheetEscape = input.subscribe(.nextEscape) { [weak self] _ in self?.hideCheatSheet() }
        }
        observeCheatSheetDismissal()
        if let combo = settings.value.cheatSheetShortcut, !combo.modifiers.isEmpty {
            startCheatSheetWatchdog(modifiers: combo.modifiers)
        }
    }

    func hideCheatSheet() {
        cheatSheetEscape?.cancel(); cheatSheetEscape = nil
        cheatSheetWatchdog?.cancel(); cheatSheetWatchdog = nil
        for observer in cheatSheetObservers { environment.workspaceCenter.removeObserver(observer) }
        cheatSheetObservers = []
        cheatSheet?.hide()
    }

    private func closeCheatSheet() {
        hideCheatSheet()
        cheatSheet?.tearDown()
        cheatSheet = nil
    }

    private func observeCheatSheetDismissal() {
        for observer in cheatSheetObservers { environment.workspaceCenter.removeObserver(observer) }
        cheatSheetObservers = []
        let names = [NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification]
        for name in names {
            let observer = environment.workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hideCheatSheet() }
            }
            cheatSheetObservers.append(observer)
        }
    }

    private func startCheatSheetWatchdog(modifiers: KeyCombo.Modifiers) {
        cheatSheetWatchdog?.cancel()
        let interval = environment.heldWatchdogInterval
        let areModifiersDown = environment.areModifiersDown
        cheatSheetWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.cheatSheet?.isShown == true else {
                    self.cheatSheetWatchdog = nil
                    return
                }
                if !areModifiersDown(modifiers) {
                    self.hideCheatSheet()
                    return
                }
            }
        }
    }

    // MARK: Drag to snap

    private func startDragMonitor(watchesModifiers: Bool) {
        if let dragMonitor, dragMonitor.watchesModifiers == watchesModifiers { return }
        stopDragMonitor()
        let tracker = WindowDragTracker(environment: dragEnvironment())
        let input = input
        let monitor = WindowDragMonitor(tracker: tracker, watchesModifiers: watchesModifiers, source: environment.mouse(),
                                        escape: { handler in
                                            input?.subscribe(.nextEscape) { _ in handler() }
                                        })
        monitor.start()
        dragMonitor = monitor
    }

    private func stopDragMonitor() {
        dragMonitor?.stop()
        dragMonitor = nil
        zoneOverlays?.hide()
        if !pickerVisible { previewOverlay?.hide() }
    }

    /// The tracker's view of the system: WindowServer for the window under the pointer and its frame, the window
    /// service for moves and Restore, Frog's overlays for the preview and the zones.
    private func dragEnvironment() -> WindowDragEnvironment {
        let environment = environment
        return WindowDragEnvironment(
            probe: { await environment.probe($0) },
            frame: { await environment.frame($0) },
            apply: { [weak self] action, window, display, start in await self?.snap(action, window: window, display: display, from: start) },
            setFrame: { [weak self] frame, window in await self?.setFrame(frame, of: window) },
            forget: { [weak self] window in await self?.forget(window) },
            preview: { [weak self] frame in self?.showDragPreview(frame) },
            displays: { [weak self] in
                let displays = environment.displays()
                self?.zoneOverlays?.keep(displays: Set(displays.map(\.id)))
                return displays
            },
            options: { [weak self] in self?.settings.value.layoutOptions(environment.macOS(), cycling: false) ?? .plain },
            macOS: { environment.macOS() },
            lastMove: { [weak self] window in await self?.lastMove(of: window) },
            shouldIgnore: { $0.pid == ProcessInfo.processInfo.processIdentifier },
            restoreOnDrag: { [weak self] in self.map { $0.settings.value.dragToSnap && $0.settings.value.restoreOnDrag } ?? false },
            dragToSnap: { [weak self] in self?.settings.value.dragToSnap ?? false },
            zoneGrid: { [weak self] in self.flatMap { $0.settings.value.zoneOverlay ? $0.settings.value.zones : nil } },
            modifiers: { environment.modifiers() },
            showZones: { [weak self] layout in self?.showZones(layout) })
    }

    /// The listed window a drag moves: by its WindowServer number, else the front app's focused window when the
    /// dragged window belongs to that app (the list may not know a window that just opened).
    enum DragTarget: Equatable { case window(WindowID), focused, unknown }

    func target(of window: DragWindow) -> DragTarget {
        guard let windows else { return .unknown }
        let snapshot = windows.snapshot
        if let info = snapshot.windows.first(where: { $0.number == window.number && $0.pid == window.pid }) { return .window(info.id) }
        return snapshot.frontPID == window.pid ? .focused : .unknown
    }

    private func lastMove(of window: DragWindow) async -> (CGRect, CGSize?)? {
        guard let windows, case .window(let id) = target(of: window) else { return nil }
        return Self.dragPlacement(await windows.lastMove(of: id))
    }

    /// Where Frog last put a window and the size a drag away gives back. Nothing after Restore: the window is back
    /// at its own size, and dragging it must not shrink it to the layout it came from.
    static func dragPlacement(_ entry: WindowFrameHistory.Entry?) -> (CGRect, CGSize?)? {
        guard let entry, entry.action != .restore else { return nil }
        return (entry.move.applied, entry.frame.size)
    }

    /// Moves the dragged window to the layout on the display under the pointer, recording `start` so Restore returns
    /// to where the drag began rather than where the window was dropped.
    private func snap(_ action: WindowAction, window: DragWindow, display: DisplayInfo, from start: CGRect) async {
        let target = target(of: window)
        guard let windows, target != .unknown else { return }
        let options = settings.value.layoutOptions(environment.macOS(), cycling: false)
        let id: WindowID? = if case .window(let id) = target { id } else { nil }
        do throws(WindowError) {
            try await windows.perform(action, on: id, displays: [display], options: options, from: start)
            model.lastProblem = nil
        } catch {
            model.lastProblem = error.description
            context.log.info("Snap to \(action.title): \(error.description)")
        }
    }

    private func setFrame(_ frame: CGRect, of window: DragWindow) async {
        let target = target(of: window)
        guard let windows, target != .unknown else { return }
        let id: WindowID? = if case .window(let id) = target { id } else { nil }
        try? await windows.setFrame(frame, on: id)
    }

    private func forget(_ window: DragWindow) async {
        guard let windows, case .window(let id) = target(of: window) else { return }
        await windows.forget(id)
    }

    private func showDragPreview(_ frame: CGRect?) {
        guard let frame else { previewOverlay?.hide(); return }
        guard environment.panels else { return }
        let overlay = previewOverlay ?? WindowPreviewOverlay()
        previewOverlay = overlay
        overlay.show(frame)
    }

    private func showZones(_ layout: SnapZoneLayout?) {
        guard let layout else { zoneOverlays?.hide(); return }
        guard environment.panels else { return }
        let overlays = zoneOverlays ?? SnapZoneOverlays()
        zoneOverlays = overlays
        overlays.show(layout)
    }
}

/// What the Windows page shows besides the settings.
@MainActor
@Observable
final class WindowsModel {
    /// Why a shortcut could not be registered, by action.
    var shortcutProblems: [ActionID: String] = [:]
    /// Why the last layout did not happen.
    var lastProblem: String?
    /// What the last "Suggested shortcuts" did.
    var suggestion: String?
    /// macOS's own window settings, read when the page opens.
    var macOS = MacWindowManagerSettings()
}

/// What the feature reads from the system, so tests run it without windows, a mouse or panels.
struct WindowsEnvironment {
    var macOS: @MainActor () -> MacWindowManagerSettings
    var displays: @MainActor () -> [DisplayInfo]
    var mouse: @MainActor () -> any MouseEventSource
    var probe: @MainActor (CGPoint) async -> (DragWindow, CGRect)?
    var frame: @MainActor (DragWindow) async -> CGRect?
    var modifiers: @MainActor () -> (shift: Bool, option: Bool)
    /// The name of the app in front, other than Frog.
    var frontAppName: @MainActor () -> String?
    /// Gives the app its focus back when Frog is in front.
    var refocus: @MainActor (pid_t?) -> Void
    /// Panels and overlays may be built and shown.
    var panels: Bool
    var areModifiersDown: @MainActor (KeyCombo.Modifiers) -> Bool = WindowsEnvironment.modifiersPhysicallyDown
    var heldWatchdogInterval: Duration = .milliseconds(150)
    var workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    var makePickerPanel: (@MainActor (LayoutPickerState) -> any WindowPanelPresenting)? = nil
    var makeCheatSheetPanel: (@MainActor (CheatSheetState) -> any CheatSheetPanelPresenting)? = nil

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

    static var live: WindowsEnvironment {
        WindowsEnvironment(
            macOS: { MacWindowManagerSettings.read() },
            displays: { DisplayReader.current() },
            mouse: { LiveMouseEventSource() },
            probe: { await WindowServerWindows.window(at: $0) },
            frame: { await WindowServerWindows.frame(of: $0) },
            modifiers: {
                let flags = NSEvent.modifierFlags
                return (flags.contains(.shift), flags.contains(.option))
            },
            frontAppName: {
                guard let app = NSWorkspace.shared.frontmostApplication,
                      app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
                return app.localizedName
            },
            refocus: { pid in
                let own = ProcessInfo.processInfo.processIdentifier
                guard let pid, pid != own, NSWorkspace.shared.frontmostApplication?.processIdentifier == own else { return }
                NSRunningApplication(processIdentifier: pid)?.activate()
            },
            panels: true)
    }
}
