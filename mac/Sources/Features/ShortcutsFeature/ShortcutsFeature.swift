public import FrogCore
public import SwiftUI
import AppKit
import FrogApps
import FrogInput
import FrogKit
import Observation

/// Keys that open apps and run actions: any app, any action another feature offers on the `.shortcut` surface,
/// and the Mac commands this feature adds (folders, settings panes, lock screen, hide the current app). Its
/// reference panel lists every shortcut in Frog while its key is held.
@MainActor
public final class ShortcutsFeature: Feature {
    public static let info = FeatureInfo(id: "shortcuts", name: "Shortcuts", symbol: "command", group: .keyboard,
                                         summary: "Keys that open apps and run actions")
    /// The reference panel's own action: its key, and "Show shortcuts" in the command bar.
    public static let referenceActionID: ActionID = "shortcuts.reference"

    let context: FeatureContext
    let settings: SettingsBox<ShortcutsSettings>
    let model = ShortcutsModel()
    let icons = ShortcutIconCache()
    let referenceModel: ReferenceModel
    private let environment: ShortcutsEnvironment
    private let log: Log

    private struct Registration {
        let combo: KeyCombo
        let subscription: InputSubscription
    }

    private(set) var isRunning = false
    private var input: (any InputService)?
    private var registrations: [UUID: Registration] = [:]
    private var referenceRegistration: Registration?
    private var escape: InputSubscription?
    private var referenceWatchdog: Task<Void, Never>?
    private var referenceObservers: [any NSObjectProtocol] = []
    private var runs: [UUID: Task<Void, Never>] = [:]
    private var runTokens: [UUID: UUID] = [:]
    private var panel: (any ReferencePresenting)?
    /// Goes up on every start and stop, so an observation armed before a stop never acts after it.
    private var generation = 0

    var activeRunCount: Int { runs.count }

    public convenience init(context: FeatureContext) {
        self.init(context: context, environment: .live)
    }

    init(context: FeatureContext, environment: ShortcutsEnvironment) {
        self.context = context
        self.environment = environment
        referenceModel = ReferenceModel(icons: icons)
        settings = context.settings(ShortcutsSettings.self)
        log = context.log
    }

    // MARK: Lifecycle

    public func start() async {
        guard !isRunning else { return }
        isRunning = true
        generation &+= 1
        input = context.service((any InputService).self)
        panel = environment.makePanel(referenceModel)
        context.actions.register(ownActions(), owner: Self.info.id)
        sync()
        observe()
    }

    public func stop() async {
        guard isRunning else { return }
        isRunning = false
        generation &+= 1
        registrations.values.forEach { $0.subscription.cancel() }
        registrations = [:]
        referenceRegistration?.subscription.cancel()
        referenceRegistration = nil
        hideReference()
        runs.values.forEach { $0.cancel() }
        runs = [:]
        runTokens = [:]
        model.appsTask?.cancel()
        model.appsTask = nil
        panel?.tearDown()
        panel = nil
        icons.clear()
        referenceModel.groups = []
        context.actions.removeAll(owner: Self.info.id)
        model.problems = [:]
        model.referenceProblem = nil
        input = nil
    }

    public func settingsView() -> AnyView {
        AnyView(ShortcutsPage(feature: self))
    }

    // MARK: Keeping registrations in step

    /// Re-syncs whenever the actions in the registry or these settings change: a binding's action that appears
    /// gets its key, one that goes loses it, and the binding stays saved either way.
    private func observe() {
        let generation = generation
        withObservationTracking {
            _ = context.actions.actions
            _ = settings.value
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.generation == generation else { return }
                self.sync()
                self.observe()
            }
        }
    }

    /// Registers what should be registered and nothing else. Keys that didn't change stay registered, so a key
    /// held down right now keeps its release.
    func sync() {
        guard isRunning, let input else { return }
        let value = settings.value
        var desired: [UUID: KeyCombo] = [:]
        for binding in value.bindings {
            guard let key = binding.key, BindingResolver.state(of: binding, in: context.actions) == .ready else { continue }
            desired[binding.id] = key
        }
        // Let go first, so a key moved from one binding to another is free when the other asks for it.
        for (id, registration) in registrations where desired[id] != registration.combo {
            registration.subscription.cancel()
            registrations[id] = nil
        }
        if let current = referenceRegistration, current.combo != value.referenceShortcut {
            current.subscription.cancel()
            referenceRegistration = nil
            hideReference()
        }

        var problems: [UUID: String] = [:]
        for binding in value.bindings {
            guard let key = desired[binding.id], registrations[binding.id] == nil else { continue }
            let id = binding.id
            do {
                let subscription = try input.register(key, for: binding.inputID, onPress: { [weak self] in self?.trigger(id) })
                registrations[id] = Registration(combo: key, subscription: subscription)
            } catch {
                problems[id] = describe(error)
            }
        }
        var referenceProblem: String?
        if let key = value.referenceShortcut, referenceRegistration == nil {
            do {
                let subscription = try input.register(key, for: Self.referenceActionID,
                                                      onPress: { [weak self] in self?.showReference(held: true) },
                                                      onRelease: { [weak self] in self?.hideReference() })
                referenceRegistration = Registration(combo: key, subscription: subscription)
            } catch {
                referenceProblem = describe(error)
            }
        }
        if model.problems != problems { model.problems = problems }
        if model.referenceProblem != referenceProblem { model.referenceProblem = referenceProblem }
        // Failures of runs belong to bindings that still exist.
        let ids = Set(value.bindings.map(\.id))
        if model.runFailures.keys.contains(where: { !ids.contains($0) }) { model.runFailures = model.runFailures.filter { ids.contains($0.key) } }
    }

    /// Whether the binding's key is registered now.
    func isRegistered(_ id: UUID) -> Bool { registrations[id] != nil }

    /// FrogInput's sentence, naming a Frog action by its title rather than its id.
    func describe(_ error: ShortcutError) -> String {
        guard case .takenByFrog(let holder) = error else { return error.description }
        if holder.rawValue.hasPrefix(ShortcutBinding.inputPrefix) { return "Another shortcut here already uses these keys." }
        if holder == Self.referenceActionID { return "Frog already uses this shortcut for Show shortcuts." }
        if let title = context.actions.action(holder)?.title { return "Frog already uses this shortcut for \(title)." }
        return error.description
    }

    // MARK: Running a binding

    private func trigger(_ id: UUID) {
        guard isRunning, let binding = settings.value.binding(id) else { return }
        // Pressed again before the last run ended: the newer press wins.
        runs[id]?.cancel()
        let token = UUID()
        runTokens[id] = token
        runs[id] = Task { [weak self] in
            await self?.run(binding)
            if let self, self.runTokens[id] == token {
                self.runs[id] = nil
                self.runTokens[id] = nil
            }
        }
    }

    func run(_ binding: ShortcutBinding) async {
        switch binding.target {
        case .action(let actionID):
            do {
                try await context.actions.run(actionID, ActionInput(source: .shortcut))
                try Task.checkCancellation()
                model.runFailures[binding.id] = nil
            } catch is CancellationError {
            } catch {
                fail(binding.id, Self.message(error))
            }
        case .app(let app):
            await open(app, binding: binding.id)
        }
    }

    private func open(_ app: AppTarget, binding: UUID) async {
        let switcher = environment.switcher
        guard let url = switcher.resolve(app) else {
            fail(binding, "\(app.name) can't be found. Choose it again.")
            return
        }
        if let pid = switcher.frontmostProcess(of: app, at: url) {
            switch settings.value.whenAppIsFrontmost {
            case .hide:
                switcher.hide(pid)
                return
            case .nextWindow:
                if let cycler = context.services.resolveIfPresent((any AppWindowCycling).self),
                   await cycler.focusNextWindow(of: pid) { return }
                guard !Task.isCancelled else { return }
                switcher.hide(pid)
                return
            case .stay:
                break
            }
        }
        do {
            try await context.service((any AppsService).self).open(AppInfo(bundleID: app.bundleID, name: app.name, url: url))
            try Task.checkCancellation()
            switcher.bringForward(app, at: url)
            model.runFailures[binding] = nil
        } catch is CancellationError {
        } catch {
            fail(binding, "\(app.name) didn't open: \(Self.message(error))")
        }
    }

    private func fail(_ binding: UUID, _ message: String) {
        log.error("Shortcut \(binding) failed: \(message)")
        model.runFailures[binding] = message
    }

    static func message(_ error: any Error) -> String {
        if let error = error as? ActionError, case .unknown = error { return "Its action isn't available now." }
        if let error = error as? AppsError, case .notInstalled(let id) = error { return "\(id) isn't installed." }
        return (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Own actions

    private func ownActions() -> [Action] {
        let commands = MacCommand.allCases.map { command in
            Action(id: command.actionID, title: command.title, subtitle: command.scope, keywords: command.keywords,
                   symbol: command.symbol, surfaces: [.shortcut]) { [weak self] _ in
                guard let self else { throw ActionError.unknown(command.actionID) }
                try await self.perform(command)
            }
        }
        let reference = Action(id: Self.referenceActionID, title: "Show shortcuts", subtitle: "Every Frog shortcut",
                               keywords: ["keys", "shortcuts", "cheat sheet", "reference", "hotkeys"],
                               symbol: "command", surfaces: [.commandBar]) { [weak self] _ in
            self?.showReference(held: false)
        }
        return commands + [reference]
    }

    func perform(_ command: MacCommand) async throws {
        switch command {
        case .lockScreen:
            try await environment.lockScreen()
        case .hideApplication:
            guard environment.switcher.hideFrontmostApp() else { throw MacCommandError.nothingToHide }
        default:
            guard let url = command.destination else { return }
            try await context.service((any AppsService).self).open(url: url)
        }
    }

    // MARK: Reference panel

    func showReference(held: Bool) {
        guard isRunning, let panel else { return }
        if panel.isShown {
            // From the command bar a second time: put it away.
            if !held { hideReference() }
            return
        }
        if held, let combo = referenceRegistration?.combo, !combo.modifiers.isEmpty,
           !environment.areModifiersDown(combo.modifiers) {
            return
        }
        let groups = referenceGroups()
        for item in groups.flatMap(\.items) {
            if let path = item.appPath { icons.request(path) }
        }
        referenceModel.groups = groups
        panel.show(height: ReferenceLayout.height(for: groups, maximum: environment.maximumPanelHeight()))
        if let input {
            escape?.cancel()
            escape = input.subscribe(.nextEscape) { [weak self] _ in self?.hideReference() }
        }
        observeReferenceDismissal()
        if held, let combo = referenceRegistration?.combo, !combo.modifiers.isEmpty {
            startReferenceWatchdog(modifiers: combo.modifiers)
        }
    }

    func hideReference() {
        escape?.cancel()
        escape = nil
        referenceWatchdog?.cancel()
        referenceWatchdog = nil
        for observer in referenceObservers { environment.workspaceCenter.removeObserver(observer) }
        referenceObservers = []
        panel?.hide()
    }

    private func observeReferenceDismissal() {
        for observer in referenceObservers { environment.workspaceCenter.removeObserver(observer) }
        referenceObservers = []
        let names = [NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification]
        for name in names {
            let observer = environment.workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hideReference() }
            }
            referenceObservers.append(observer)
        }
    }

    private func startReferenceWatchdog(modifiers: KeyCombo.Modifiers) {
        referenceWatchdog?.cancel()
        let interval = environment.heldWatchdogInterval
        let areModifiersDown = environment.areModifiersDown
        referenceWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.panel?.isShown == true else {
                    self.referenceWatchdog = nil
                    return
                }
                if !areModifiersDown(modifiers) {
                    self.hideReference()
                    return
                }
            }
        }
    }

    /// Every shortcut Frog answers to now, grouped by feature.
    func referenceGroups() -> [ReferenceGroup] {
        let directory = context.services.resolveIfPresent((any ShortcutDirectory).self)
        let registered = directory?.registeredShortcuts()
            ?? ReferenceBuilder.defaults(registry: context.actions, owner: { [input] in input?.owner(of: $0) })
        let bindings = settings.value.bindings.filter { registrations[$0.id] != nil }.map { ($0, label(of: $0)) }
        return ReferenceBuilder.groups(registered: registered, registry: context.actions, own: Self.info,
                                       bindings: bindings, referenceShortcut: referenceRegistration?.combo,
                                       info: { directory?.featureInfo($0) })
    }

    // MARK: For the page

    func featureName(_ id: FeatureID) -> String {
        if id == Self.info.id { return Self.info.name }
        return context.services.resolveIfPresent((any ShortcutDirectory).self)?.featureInfo(id)?.name
            ?? BindingResolver.readable(id)
    }

    func featureInfo(_ id: FeatureID) -> FeatureInfo? {
        if id == Self.info.id { return Self.info }
        return context.services.resolveIfPresent((any ShortcutDirectory).self)?.featureInfo(id)
    }

    func label(of binding: ShortcutBinding) -> BindingLabel {
        BindingResolver.label(of: binding, in: context.actions, featureName: featureName)
    }

    func state(of binding: ShortcutBinding) -> BindingState {
        BindingResolver.state(of: binding, in: context.actions)
    }

    /// The caption under a binding: why it can't run, why its key isn't registered, why its last run failed.
    func caption(of binding: ShortcutBinding) -> (text: String, warning: Bool)? {
        let state = state(of: binding)
        if let text = BindingResolver.explanation(state, binding: binding, featureName: featureName) { return (text, true) }
        if let problem = model.problems[binding.id] { return (problem, true) }
        if let failure = model.runFailures[binding.id] { return (failure, true) }
        if binding.key == nil { return ("Record keys to use it.", false) }
        return label(of: binding).featureName.map { ($0, false) }
    }

    /// The input service as the recorders on the page see it (see `RecorderInput`).
    var recorderInput: (any InputService)? {
        (input ?? context.services.resolveIfPresent((any InputService).self)).map(RecorderInput.init)
    }

    func loadApps() {
        guard !model.appsLoaded, model.appsTask == nil else { return }
        let apps = context.service((any AppsService).self)
        model.appsTask = Task { [model] in
            let installed = await apps.installedApps()
            model.apps = installed
            model.appsLoaded = true
            model.appsTask = nil
        }
    }
}

enum MacCommandError: LocalizedError {
    case nothingToHide
    var errorDescription: String? {
        switch self {
        case .nothingToHide: "There's no app in front to hide."
        }
    }
}

/// What the page and the shortcuts show beside the settings: why a key isn't registered, why a run failed, and
/// the installed apps for the picker.
@MainActor
@Observable
final class ShortcutsModel {
    var problems: [UUID: String] = [:]
    var referenceProblem: String?
    var runFailures: [UUID: String] = [:]
    var apps: [AppInfo] = []
    var appsLoaded = false
    @ObservationIgnored var appsTask: Task<Void, Never>?
}

/// What the feature reaches the system through, so tests can stand in for all of it.
@MainActor
struct ShortcutsEnvironment {
    var switcher: any AppSwitching
    var lockScreen: @MainActor () async throws -> Void
    var makePanel: @MainActor (ReferenceModel) -> any ReferencePresenting
    var maximumPanelHeight: @MainActor () -> CGFloat
    var areModifiersDown: @MainActor (KeyCombo.Modifiers) -> Bool = ShortcutsEnvironment.modifiersPhysicallyDown
    var heldWatchdogInterval: Duration = .milliseconds(150)
    var workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter

    static var live: ShortcutsEnvironment {
        ShortcutsEnvironment(switcher: LiveAppSwitching(), lockScreen: { try await ScreenLock.lock() },
                             makePanel: { ReferencePanel(model: $0) }, maximumPanelHeight: { ReferencePanel.maximumHeight() })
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
}

/// The input service a recorder on this page validates against. A key another binding here holds may be taken:
/// it moves to the binding being recorded. Everything else is the real service's answer.
@MainActor
final class RecorderInput: InputService {
    private let base: any InputService

    init(_ base: any InputService) { self.base = base }

    var status: InputStatus { base.status }

    func register(_ combo: KeyCombo, for action: ActionID, onPress: @escaping @MainActor () -> Void,
                  onRelease: (@MainActor () -> Void)?) throws(ShortcutError) -> InputSubscription {
        try base.register(combo, for: action, onPress: onPress, onRelease: onRelease)
    }

    func validate(_ combo: KeyCombo, for action: ActionID?) -> ShortcutError? {
        let problem = base.validate(combo, for: action)
        if case .takenByFrog(let holder) = problem, Self.isMovable(holder) { return nil }
        return problem
    }

    static func isMovable(_ holder: ActionID) -> Bool {
        holder.rawValue.hasPrefix(ShortcutBinding.inputPrefix) || holder == ShortcutsFeature.referenceActionID
    }

    func owner(of combo: KeyCombo) -> ActionID? { base.owner(of: combo) }
    func registeredShortcuts() -> [(combo: KeyCombo, action: ActionID)] { base.registeredShortcuts() }
    func suspendShortcuts() -> InputSubscription { base.suspendShortcuts() }
    func subscribe(_ gesture: FrogInput.Gesture, for action: ActionID?,
                   handler: @escaping @MainActor (GestureEvent) -> Void) -> InputSubscription {
        base.subscribe(gesture, for: action, handler: handler)
    }
    func requestPermission() { base.requestPermission() }
}
