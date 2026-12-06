import AppKit
import ApplicationServices
public import FrogCore

/// A running event tap, as the service holds it. `EventTapThread` in the app, a fake in tests.
@MainActor
protocol TapHandle: AnyObject {
    var isEnabled: Bool { get }
    func stop()
}

extension EventTapThread: TapHandle {}

/// The app's `InputService`: Carbon hotkeys plus the one event tap, installed only while a gesture subscription
/// exists. Register it once in the composition root: `services.register((any InputService).self, LiveInputService())`.
@MainActor
public final class LiveInputService: InputService {
    public let status = InputStatus()

    private let hub = GestureHub()
    private let hotkeys: HotkeyCenter
    private let log = Log(category: "input")
    private let messages: AsyncStream<TapMessage>
    private let sink: AsyncStream<TapMessage>.Continuation
    private let makeTap: @MainActor (TapContext) -> (any TapHandle)?
    private let isTrusted: @MainActor () -> Bool
    private let retryInterval: Duration

    private var consumer: Task<Void, Never>?
    private var tap: (any TapHandle)?
    /// The context of the running tap; exposed to tests, which feed it events in place of the tap.
    private(set) var tapContext: TapContext?
    private var retry: Task<Void, Never>?
    private var escapeFallback: UInt32?
    private var activationObserver: (any NSObjectProtocol)?

    public convenience init() {
        self.init(backend: CarbonHotkeyBackend(), reserved: SystemShortcuts.reserved,
                  makeTap: { EventTapThread(context: $0) }, isTrusted: { AXIsProcessTrusted() })
    }

    init(backend: any HotkeyBackend, reserved: @escaping @MainActor () -> Set<KeyCombo>,
         makeTap: @escaping @MainActor (TapContext) -> (any TapHandle)?, isTrusted: @escaping @MainActor () -> Bool,
         retryInterval: Duration = .seconds(2)) {
        hotkeys = HotkeyCenter(backend: backend, reserved: reserved)
        (messages, sink) = AsyncStream.makeStream(of: TapMessage.self)
        self.makeTap = makeTap
        self.isTrusted = isTrusted
        self.retryInterval = retryInterval
        let messages = messages
        consumer = Task { [weak self] in
            for await message in messages {
                guard let self else { return }
                self.receive(message)
            }
        }
    }

    isolated deinit {
        consumer?.cancel()
        retry?.cancel()
        tap?.stop()
        sink.finish()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    // MARK: Shortcuts

    public func register(_ combo: KeyCombo, for action: ActionID, onPress: @escaping @MainActor () -> Void,
                         onRelease: (@MainActor () -> Void)?) throws(ShortcutError) -> InputSubscription {
        if let error = validate(combo, for: action) { throw error }
        let id = try hotkeys.register(combo, for: action, validate: false, onPress: onPress, onRelease: onRelease)
        return InputSubscription { [weak hotkeys] in onMain { hotkeys?.unregister(id) } }
    }

    public func validate(_ combo: KeyCombo, for action: ActionID?) -> ShortcutError? {
        if let error = hotkeys.validate(combo, for: action) { return error }
        if let holder = hub.switcherOwner(of: combo) { return .takenByFrog(holder) }
        return nil
    }

    public func owner(of combo: KeyCombo) -> ActionID? {
        hotkeys.owner(of: combo) ?? hub.switcherOwner(of: combo)
    }

    public func registeredShortcuts() -> [(combo: KeyCombo, action: ActionID)] {
        hotkeys.registered() + hub.switcherShortcuts()
    }

    public func suspendShortcuts() -> InputSubscription {
        hotkeys.suspend()
        hub.suspendSwitcher()
        return InputSubscription { [weak hotkeys, hub] in
            onMain {
                hub.resumeSwitcher()
                hotkeys?.resume()
            }
        }
    }

    // MARK: Gestures

    public func subscribe(_ gesture: Gesture, for action: ActionID?,
                          handler: @escaping @MainActor (GestureEvent) -> Void) -> InputSubscription {
        let id = hub.add(gesture, action: action, handler: handler)
        updateTap()
        return InputSubscription { [weak self, hub] in
            guard hub.remove(id) else { return }
            onMain { self?.updateTap() }
        }
    }

    public func endSwitcherSession() {
        hub.endSwitcherSession()
    }

    public func requestPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        updateTap()
    }

    // MARK: The tap

    /// Installs the tap when the first gesture subscription arrives and removes it when the last one goes.
    func updateTap() {
        let wanted = !hub.isEmpty
        if wanted, tap == nil {
            let trusted = isTrusted()
            status.permission = trusted ? .granted : .missing
            let context = TapContext(hub: hub, sink: sink)
            if trusted, let created = makeTap(context) {
                tap = created
                tapContext = context
                status.tap = .running
                retry?.cancel()
                retry = nil
                observeActivations()
                refreshSecureInput()
                log.info("Event tap installed.")
            } else {
                status.tap = .unavailable
                if trusted { log.error("macOS refused the event tap although Accessibility is granted.") }
                scheduleRetry()
            }
        } else if !wanted {
            if let tap {
                tap.stop()
                self.tap = nil
                tapContext = nil
                log.info("Event tap removed: no gesture subscriptions left.")
            }
            retry?.cancel()
            retry = nil
            stopObservingActivations()
            status.tap = .off
        }
        updateEscapeFallback()
    }

    /// While Accessibility is missing, checks now and then whether it was granted, and only then.
    private func scheduleRetry() {
        guard retry == nil else { return }
        let interval = retryInterval
        retry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                if self.isTrusted() {
                    self.retry = nil
                    self.updateTap()
                    return
                }
            }
        }
    }

    /// Without the tap, Escape still cancels through a registered key (no permission needed), as long as
    /// someone waits for it.
    private func updateEscapeFallback() {
        let needed = tap == nil && hub.newestEscape != nil
        if needed, escapeFallback == nil {
            do {
                escapeFallback = try hotkeys.register(KeyCombo(keyCode: KeyCode.escape, modifiers: []), for: nil,
                                                      validate: false, onPress: { [weak self] in self?.fallbackEscape() },
                                                      onRelease: nil)
            } catch {
                log.error("Escape fallback could not be registered: \(error)")
            }
        } else if !needed, let id = escapeFallback {
            hotkeys.unregister(id)
            escapeFallback = nil
        }
    }

    private func fallbackEscape() {
        guard let id = hub.newestEscape else { return }
        receive(.gesture(id, .escape), fromTap: false)
    }

    func receive(_ message: TapMessage, fromTap: Bool = true) {
        switch message {
        case .gesture(let id, let event):
            if fromTap, status.secureInput != nil { status.secureInput = nil }
            guard let handler = hub.handler(for: id) else { return }
            if event == .escape, hub.gesture(for: id) == .nextEscape {
                hub.remove(id)
                updateTap()
            }
            handler(event)
        case .tapDisabled(let byTimeout):
            status.tapDisabledCount += 1
            refreshSecureInput()
            guard let tap else { return }
            if tap.isEnabled && isTrusted() {
                log.error("macOS disabled the event tap (\(byTimeout ? "timeout" : "user input")); re-enabled it.")
            } else {
                log.error("macOS disabled the event tap (\(byTimeout ? "timeout" : "user input")) and it could not be re-enabled; tearing it down.")
                tap.stop()
                self.tap = nil
                tapContext = nil
                stopObservingActivations()
                let trusted = isTrusted()
                status.permission = trusted ? .granted : .missing
                status.tap = .unavailable
                updateEscapeFallback()
                scheduleRetry()
            }
        }
    }

    // MARK: Secure Input

    private func refreshSecureInput() {
        let current = SecureInputState.current()
        if status.secureInput != current { status.secureInput = current }
    }

    /// Secure Input usually changes with the frontmost app, so that is when it's checked; nothing polls.
    private func observeActivations() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSecureInput() }
        }
    }

    private func stopObservingActivations() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }
}
