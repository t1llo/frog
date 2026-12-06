public import FrogCore

/// An `InputService` for feature tests: nothing reaches Carbon or the event tap. Press a registered combo with
/// `press(_:)`, send a gesture event with `send(_:to:)`, and inspect what is registered.
@MainActor
public final class FakeInputService: InputService {
    public struct Registration {
        public let combo: KeyCombo
        public let action: ActionID
        let onPress: @MainActor () -> Void
        let onRelease: (@MainActor () -> Void)?
    }

    public let status = InputStatus()
    public private(set) var registrations: [Registration] = []
    public private(set) var gestures: [(id: Int, gesture: Gesture)] = []
    public private(set) var suspensions = 0
    /// Combos `register` refuses, with the error it throws.
    public var refusals: [KeyCombo: ShortcutError] = [:]
    public private(set) var permissionRequests = 0
    public private(set) var endedSwitcherSessions = 0

    private var handlers: [Int: @MainActor (GestureEvent) -> Void] = [:]
    private var gestureActions: [Int: ActionID] = [:]
    private var nextID = 0

    public init(permission: InputStatus.Permission = .granted) {
        status.permission = permission
    }

    public func register(_ combo: KeyCombo, for action: ActionID, onPress: @escaping @MainActor () -> Void,
                         onRelease: (@MainActor () -> Void)?) throws(ShortcutError) -> InputSubscription {
        if let error = validate(combo, for: action) { throw error }
        registrations.append(Registration(combo: combo, action: action, onPress: onPress, onRelease: onRelease))
        return InputSubscription { [weak self] in
            onMain { self?.registrations.removeAll { $0.combo == combo && $0.action == action } }
        }
    }

    public func validate(_ combo: KeyCombo, for action: ActionID?) -> ShortcutError? {
        if let refusal = refusals[combo] { return refusal }
        if let holder = owner(of: combo) { return .takenByFrog(holder) }
        return ShortcutRules.validate(combo, reserved: [])
    }

    public func owner(of combo: KeyCombo) -> ActionID? {
        if let action = registrations.first(where: { $0.combo == combo })?.action { return action }
        for entry in gestures {
            guard case .switcher(let keyCode, let modifiers) = entry.gesture else { continue }
            let base = modifiers.subtracting(.shift)
            guard !base.isEmpty, keyCode == combo.keyCode else { continue }
            if combo.modifiers == base || combo.modifiers == base.union(.shift) {
                return gestureActions[entry.id] ?? GestureHub.defaultSwitcherAction
            }
        }
        return nil
    }

    public func registeredShortcuts() -> [(combo: KeyCombo, action: ActionID)] {
        let switchers: [(combo: KeyCombo, action: ActionID)] = gestures.compactMap { entry in
            guard case .switcher(let keyCode, let modifiers) = entry.gesture else { return nil }
            let base = modifiers.subtracting(.shift)
            guard !base.isEmpty else { return nil }
            return (KeyCombo(keyCode: keyCode, modifiers: base), gestureActions[entry.id] ?? GestureHub.defaultSwitcherAction)
        }
        return registrations.map { ($0.combo, $0.action) } + switchers
    }

    public func suspendShortcuts() -> InputSubscription {
        suspensions += 1
        return InputSubscription { [weak self] in onMain { self?.suspensions -= 1 } }
    }

    public func subscribe(_ gesture: Gesture, for action: ActionID?,
                          handler: @escaping @MainActor (GestureEvent) -> Void) -> InputSubscription {
        nextID += 1
        let id = nextID
        gestures.append((id, gesture))
        if let action { gestureActions[id] = action }
        handlers[id] = handler
        status.tap = status.permission == .granted ? .running : .unavailable
        return InputSubscription { [weak self] in onMain { self?.unsubscribe(id) } }
    }

    public func endSwitcherSession() { endedSwitcherSessions += 1 }

    public func requestPermission() { permissionRequests += 1 }

    // MARK: Driving it

    /// Presses (and releases) a registered combo. Returns false when nothing has it.
    @discardableResult
    public func press(_ combo: KeyCombo, release: Bool = true) -> Bool {
        guard let registration = registrations.first(where: { $0.combo == combo }) else { return false }
        registration.onPress()
        if release { registration.onRelease?() }
        return true
    }

    /// Sends `event` to every live subscription of `gesture`. A `.escape` ends a `.nextEscape` subscription,
    /// newest first, as the real service does. Switcher gestures are ignored while shortcuts are suspended.
    public func send(_ event: GestureEvent, to gesture: Gesture) {
        if suspensions > 0, case .switcher = gesture { return }
        let matching = gestures.filter { $0.gesture == gesture }
        if gesture == .nextEscape, let newest = matching.last {
            let handler = handlers[newest.id]
            unsubscribe(newest.id)
            handler?(event)
            return
        }
        for entry in matching { handlers[entry.id]?(event) }
    }

    public func isSubscribed(to gesture: Gesture) -> Bool { gestures.contains { $0.gesture == gesture } }

    private func unsubscribe(_ id: Int) {
        gestures.removeAll { $0.id == id }
        gestureActions[id] = nil
        handlers[id] = nil
        if gestures.isEmpty { status.tap = .off }
    }
}
