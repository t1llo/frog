public import FrogCore

/// One subscription as the tap callback sees it: intervals already in nanoseconds, nothing to look up.
struct CompiledGesture: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case hold(ModifierKeys)
        case doubleTap(ModifierKeys, interval: UInt64)
        case switcher(keyCode: UInt16, modifiers: KeyCombo.Modifiers)
        case nextEscape
    }
    let id: UInt64
    let kind: Kind

    init(id: UInt64, gesture: Gesture) {
        self.id = id
        switch gesture {
        case .hold(let keys): kind = .hold(keys)
        case .doubleTap(let keys, let interval): kind = .doubleTap(keys, interval: interval.nanoseconds)
        case .switcher(let keyCode, let modifiers):
            // Shift is how a session steps backwards, so it is never part of the chord.
            kind = .switcher(keyCode: keyCode, modifiers: modifiers.subtracting(.shift))
        case .nextEscape: kind = .nextEscape
        }
    }
}

/// The subscriptions at one moment. Immutable: the service builds a new one on every change and the tap callback
/// picks it up by reference, so matching never waits for the main thread.
final class GestureSnapshot: Sendable {
    let version: UInt64
    let sessionEpoch: UInt64
    let gestures: [CompiledGesture]

    init(version: UInt64, sessionEpoch: UInt64 = 0, gestures: [CompiledGesture]) {
        self.version = version
        self.sessionEpoch = sessionEpoch
        self.gestures = gestures
    }

    static let empty = GestureSnapshot(version: 0, sessionEpoch: 0, gestures: [])

    func contains(_ id: UInt64) -> Bool { gestures.contains { $0.id == id } }
}

/// Up to 128 virtual key codes, as two words: no allocation on the hot path.
struct KeyCodeSet: Equatable {
    private var low: UInt64 = 0
    private var high: UInt64 = 0

    func contains(_ code: UInt16) -> Bool {
        code < 64 ? low & (1 << code) != 0 : code < 128 ? high & (1 << (code - 64)) != 0 : false
    }
    mutating func insert(_ code: UInt16) {
        if code < 64 { low |= 1 << code } else if code < 128 { high |= 1 << (code - 64) }
    }
    @discardableResult
    mutating func remove(_ code: UInt16) -> Bool {
        let had = contains(code)
        if code < 64 { low &= ~(1 << code) } else if code < 128 { high &= ~(1 << (code - 64)) }
        return had
    }
    mutating func removeAll() { low = 0; high = 0 }
    var isEmpty: Bool { low == 0 && high == 0 }
}

/// The pure matching logic of the event tap: a state machine fed plain `KeyEvent`s. It decides synchronously
/// whether an event is swallowed and reports gesture events through `emit`; it never blocks, sleeps or looks
/// anything up. Modifier (`flagsChanged`) events are never swallowed: holding one back leaves it stuck in other apps.
///
/// Missed events are expected (the tap can be disabled, another app can take the keyboard, Secure Input hides
/// keys): every event's flags are checked against the modifiers believed down, and a modifier that is no longer
/// in them counts as released.
struct GestureRecognizer {
    typealias Emit = (_ subscription: UInt64, _ event: GestureEvent) -> Void

    private struct KeyState {
        var pressAt: UInt64 = 0
        /// Another key joined while this one was down, so it is neither a clean hold nor a tap.
        var interrupted = false
        /// When this press began, the release time of the tap before it (for double taps).
        var previousTapAt: UInt64?
        /// The release time of the last clean tap, until something else happens.
        var lastTapAt: UInt64?
    }

    private struct Session {
        let id: UInt64
        let keyCode: UInt16
        let modifiers: KeyCombo.Modifiers
    }

    private(set) var snapshot: GestureSnapshot = .empty
    /// Modifier keys believed down.
    private(set) var down: ModifierKeys = []
    private var keys = [KeyState](repeating: KeyState(), count: ModifierKeys.all.count)
    /// Hold subscriptions that got `.holdBegan` and are waiting for the end, with the key they hold.
    private var holding: [(id: UInt64, key: ModifierKeys)] = []
    private var session: Session?
    private var sessionEpoch: UInt64 = 0
    /// Keys whose press was swallowed: their repeats and release are swallowed too.
    private var swallowed = KeyCodeSet()
    /// One-shot subscriptions that fired; the service removes them, this keeps them from firing twice meanwhile.
    private var fired: [UInt64] = []

    init() {
        holding.reserveCapacity(8)
        fired.reserveCapacity(8)
    }

    /// Whether a switcher session is open.
    var inSession: Bool { session != nil }

    // MARK: Subscriptions

    mutating func apply(_ new: GestureSnapshot, emit: Emit = { _, _ in }) {
        guard new !== snapshot else { return }
        snapshot = new
        if new.sessionEpoch != sessionEpoch {
            sessionEpoch = new.sessionEpoch
            session = nil
        } else if let session, !new.contains(session.id) {
            self.session = nil
            emit(session.id, .switcher(.cancel))
        }
        holding.removeAll { !new.contains($0.id) }
        fired.removeAll { !new.contains($0) }
    }

    /// Ends any active switcher session silently (when the UI dismissed or committed via pointer).
    mutating func endSwitcherSession() {
        session = nil
    }

    // MARK: Events

    /// Returns true when the event is swallowed.
    mutating func handle(_ event: KeyEvent, emit: Emit) -> Bool {
        switch event.kind {
        case .flagsChanged:
            flagsChanged(event, emit: emit)
            return false
        case .keyUp:
            reconcile(event.flags, time: event.time, except: [], emit: emit)
            return swallowed.remove(event.keyCode)
        case .keyDown:
            return keyDown(event, emit: emit)
        }
    }

    /// The tap was disabled (timeout or user input): anything could have happened meanwhile. Ends every hold
    /// and session as cancelled and forgets every key believed down.
    mutating func tapDisabled(emit: Emit) {
        for entry in holding { emit(entry.id, .holdCancelled) }
        holding.removeAll(keepingCapacity: true)
        if let session { emit(session.id, .switcher(.cancel)) }
        session = nil
        swallowed.removeAll()
        down = []
        for index in keys.indices { keys[index] = KeyState() }
    }

    /// Checks the believed state against the real modifier state (from `CGEventSource.flagsState`), for when
    /// the tap comes back.
    mutating func synchronize(flags: EventFlags, time: UInt64, emit: Emit) {
        reconcile(flags, time: time, except: [], emit: emit)
        if let session, !flags.comboModifiers.isSuperset(of: session.modifiers) {
            self.session = nil
            emit(session.id, .switcher(.commit))
        }
    }

    // MARK: Modifiers

    private mutating func flagsChanged(_ event: KeyEvent, emit: Emit) {
        let key = ModifierKeys.key(forKeyCode: event.keyCode)
        reconcile(event.flags, time: event.time, except: key ?? [], emit: emit)
        if let key {
            let isDown = event.flags.isDown(key)
            let wasDown = down.contains(key)
            if isDown && !wasDown { press(key, at: event.time, emit: emit) }
            if !isDown && wasDown { release(key, at: event.time, missed: false, emit: emit) }
        }
        if let session, !event.flags.comboModifiers.isSuperset(of: session.modifiers) {
            self.session = nil
            emit(session.id, .switcher(.commit))
        }
    }

    /// Any modifier believed down that the event's flags say is up was released out of sight.
    private mutating func reconcile(_ flags: EventFlags, time: UInt64, except: ModifierKeys, emit: Emit) {
        guard !down.isEmpty else { return }
        for key in ModifierKeys.all where down.contains(key) && !except.contains(key) && !flags.isDown(key) {
            release(key, at: time, missed: true, emit: emit)
        }
    }

    private mutating func press(_ key: ModifierKeys, at time: UInt64, emit: Emit) {
        let alone = down.isEmpty
        let index = key.index
        let lastTap = keys[index].lastTapAt
        interruptAll(emit: emit)
        down.insert(key)
        keys[index] = KeyState(pressAt: time, interrupted: !alone, previousTapAt: alone ? lastTap : nil, lastTapAt: nil)
        guard alone else { return }
        for gesture in snapshot.gestures {
            if case .hold(let wanted) = gesture.kind, wanted.contains(key) {
                holding.append((gesture.id, key))
                emit(gesture.id, .holdBegan)
            }
        }
    }

    private mutating func release(_ key: ModifierKeys, at time: UInt64, missed: Bool, emit: Emit) {
        down.remove(key)
        let index = key.index
        let state = keys[index]
        keys[index].lastTapAt = nil
        let duration = time >= state.pressAt ? time - state.pressAt : 0
        if !holding.isEmpty {
            for entry in holding where entry.key == key {
                emit(entry.id, .holdEnded(.nanoseconds(Int64(clamping: duration))))
            }
            holding.removeAll { $0.key == key }
        }
        // A release seen only through later flags has no reliable time, so it is not a tap.
        guard !missed, !state.interrupted else { return }
        var doubled = false
        var tapCounts = false
        for gesture in snapshot.gestures {
            guard case .doubleTap(let wanted, let interval) = gesture.kind, wanted.contains(key) else { continue }
            guard duration <= interval else { continue }
            tapCounts = true
            if let previous = state.previousTapAt, state.pressAt >= previous, state.pressAt - previous <= interval {
                doubled = true
                emit(gesture.id, .doubleTapped)
            }
        }
        if tapCounts && !doubled { keys[index].lastTapAt = time }
    }

    /// Another key went down: every modifier held now is part of a chord, not a hold or a tap.
    private mutating func interruptAll(emit: Emit) {
        for key in ModifierKeys.all {
            keys[key.index].lastTapAt = nil
            if down.contains(key) { keys[key.index].interrupted = true }
        }
        guard !holding.isEmpty else { return }
        for entry in holding { emit(entry.id, .holdCancelled) }
        holding.removeAll(keepingCapacity: true)
    }

    // MARK: Keys

    private mutating func keyDown(_ event: KeyEvent, emit: Emit) -> Bool {
        let code = event.keyCode
        reconcile(event.flags, time: event.time, except: [], emit: emit)
        if !event.isRepeat { interruptAll(emit: emit) }

        if swallowed.contains(code) {
            // The repeat of a key whose press was claimed must not leak into the app after the session closed.
            if event.isRepeat && session == nil { return true }
            // A new press: its release went unseen.
            if !event.isRepeat { swallowed.remove(code) }
        }

        if let current = session {
            if event.flags.comboModifiers.isSuperset(of: current.modifiers) {
                return sessionKey(current, event, emit: emit)
            }
            // The modifiers were released out of sight: the session ended there.
            session = nil
            emit(current.id, .switcher(.commit))
        }

        if code == KeyCode.escape, !event.isRepeat, let id = newestEscape() {
            fired.append(id)
            swallowed.insert(code)
            emit(id, .escape)
            return true
        }

        if !event.isRepeat {
            let held = event.flags.comboModifiers.subtracting(.shift)
            for gesture in snapshot.gestures {
                guard case .switcher(let keyCode, let modifiers) = gesture.kind, keyCode == code,
                      !modifiers.isEmpty, held == modifiers else { continue }
                session = Session(id: gesture.id, keyCode: keyCode, modifiers: modifiers)
                swallowed.insert(code)
                emit(gesture.id, .switcher(.began(backwards: event.flags.contains(.shift))))
                return true
            }
        }
        return false
    }

    private mutating func sessionKey(_ current: Session, _ event: KeyEvent, emit: Emit) -> Bool {
        let code = event.keyCode
        swallowed.insert(code)
        let backwards = event.flags.contains(.shift)
        let result: SwitcherEvent
        switch code {
        case current.keyCode: result = .step(backwards: backwards)
        case KeyCode.escape:
            session = nil
            result = .cancel
        case KeyCode.returnKey, KeyCode.enter:
            session = nil
            result = .commit
        case KeyCode.left: result = .move(.left)
        case KeyCode.right: result = .move(.right)
        case KeyCode.up: result = .move(.up)
        case KeyCode.down: result = .move(.down)
        default:
            // Repeats of other keys are swallowed without a report.
            if event.isRepeat { return true }
            result = .key(code)
        }
        emit(current.id, .switcher(result))
        return true
    }

    private func newestEscape() -> UInt64? {
        for gesture in snapshot.gestures.reversed() where gesture.kind == .nextEscape && !fired.contains(gesture.id) {
            return gesture.id
        }
        return nil
    }
}
