import Carbon
import FrogCore

/// Where registrations actually go: Carbon in the app, a fake in tests (tests must never grab real keys).
@MainActor
protocol HotkeyBackend: AnyObject {
    /// Called with the registration id and whether the key went down (true) or up (false).
    var onEvent: ((UInt32, Bool) -> Void)? { get set }
    /// Registers `combo` under `id`; nil on success.
    func register(_ combo: KeyCombo, id: UInt32) -> ShortcutError?
    func unregister(id: UInt32)
}

/// Frog's global shortcuts. Each registration is one action's combo; the table refuses a combo another Frog
/// action holds, the rules refuse reserved keys, and Carbon refuses what another app has.
@MainActor
final class HotkeyCenter {
    private struct Registration {
        let combo: KeyCombo
        let action: ActionID?
        let onPress: @MainActor () -> Void
        let onRelease: (@MainActor () -> Void)?
        var pressed = false
        var active = false
    }

    private let backend: any HotkeyBackend
    private let reserved: @MainActor () -> Set<KeyCombo>
    private let log = Log(category: "input")
    private var registrations: [UInt32: Registration] = [:]
    private var nextID: UInt32 = 1
    private var suspensions = 0

    init(backend: any HotkeyBackend, reserved: @escaping @MainActor () -> Set<KeyCombo> = SystemShortcuts.reserved) {
        self.backend = backend
        self.reserved = reserved
        backend.onEvent = { [weak self] id, down in self?.deliver(id, down: down) }
    }

    var isSuspended: Bool { suspensions > 0 }

    func owner(of combo: KeyCombo) -> ActionID? {
        registrations.values.first { $0.combo == combo && $0.action != nil }?.action
    }

    func registered() -> [(combo: KeyCombo, action: ActionID)] {
        registrations.sorted { $0.key < $1.key }.compactMap { _, registration in
            registration.action.map { (registration.combo, $0) }
        }
    }

    /// Why `combo` can't be `action`'s shortcut, or nil when it can. Doesn't ask Carbon (only registering does).
    func validate(_ combo: KeyCombo, for action: ActionID?) -> ShortcutError? {
        if let error = ShortcutRules.validate(combo, reserved: reserved()) { return error }
        if let holder = registrations.values.first(where: { $0.combo == combo }) {
            return .takenByFrog(holder.action ?? action ?? "another feature")
        }
        return nil
    }

    func register(_ combo: KeyCombo, for action: ActionID?, validate: Bool = true,
                  onPress: @escaping @MainActor () -> Void,
                  onRelease: (@MainActor () -> Void)?) throws(ShortcutError) -> UInt32 {
        if validate, let error = self.validate(combo, for: action) { throw error }
        if !validate, registrations.values.contains(where: { $0.combo == combo }) {
            throw .takenByFrog(owner(of: combo) ?? "another feature")
        }
        let id = nextID
        nextID &+= 1
        var registration = Registration(combo: combo, action: action, onPress: onPress, onRelease: onRelease)
        if !isSuspended {
            if let error = backend.register(combo, id: id) { throw error }
            registration.active = true
        }
        registrations[id] = registration
        return id
    }

    func unregister(_ id: UInt32) {
        guard let registration = registrations.removeValue(forKey: id) else { return }
        if registration.active { backend.unregister(id: id) }
    }

    /// Takes every key away (while a shortcut is being recorded, so the key reaches the recorder), nesting.
    func suspend() {
        suspensions += 1
        guard suspensions == 1 else { return }
        for (id, registration) in registrations where registration.active {
            backend.unregister(id: id)
            registrations[id]?.active = false
            registrations[id]?.pressed = false
        }
    }

    func resume() {
        guard suspensions > 0 else { return }
        suspensions -= 1
        guard suspensions == 0 else { return }
        for (id, registration) in registrations where !registration.active {
            if let error = backend.register(registration.combo, id: id) {
                log.error("Shortcut \(registration.combo.displayString) for \(registration.action?.rawValue ?? "-") came back with an error: \(error)")
            } else {
                registrations[id]?.active = true
            }
        }
    }

    private func deliver(_ id: UInt32, down: Bool) {
        guard var registration = registrations[id] else { return }
        if down {
            // Carbon never auto-repeats hotkeys, so a second press after a missed release is a new press.
            registration.pressed = true
        } else {
            // Carbon can send a release with no press after focus or registration changes: never a trigger.
            guard registration.pressed else { return }
            registration.pressed = false
        }
        registrations[id] = registration
        if down { registration.onPress() } else { registration.onRelease?() }
    }

    isolated deinit {
        for (id, registration) in registrations where registration.active { backend.unregister(id: id) }
    }
}

/// The real backend: `RegisterEventHotKey` on the application event target. Needs no permission, and the system
/// never disables it.
@MainActor
final class CarbonHotkeyBackend: HotkeyBackend {
    private static let signature: OSType = 0x4652_4F47 // FROG
    var onEvent: ((UInt32, Bool) -> Void)?
    private var handler: EventHandlerRef?
    private var references: [UInt32: EventHotKeyRef] = [:]

    init() {}

    func register(_ combo: KeyCombo, id: UInt32) -> ShortcutError? {
        guard installHandler() else { return .registrationFailed(-1) }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(combo.keyCode), ShortcutRules.carbonModifiers(combo.modifiers),
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else {
            removeHandlerIfIdle()
            return status == OSStatus(eventHotKeyExistsErr) ? .takenByAnotherApp : .registrationFailed(status)
        }
        references[id] = reference
        return nil
    }

    func unregister(id: UInt32) {
        if let reference = references.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
        removeHandlerIfIdle()
    }

    private func removeHandlerIfIdle() {
        if references.isEmpty, let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    private func installHandler() -> Bool {
        if handler != nil { return true }
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let callback: EventHandlerUPP = { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotkey = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotkey)
            guard status == noErr, hotkey.signature == 0x4652_4F47 else { return OSStatus(eventNotHandledErr) }
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let id = hotkey.id
            // Carbon calls on the main thread. The handler runs after this returns, never inside Carbon's dispatch.
            let backend = Unmanaged<CarbonHotkeyBackend>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [weak backend] in backend?.onEvent?(id, down) }
            return noErr
        }
        return InstallEventHandler(GetApplicationEventTarget(), callback, types.count, &types,
                                   Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }

    isolated deinit {
        for reference in references.values { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
