import FrogCore
import Synchronization

/// The gesture subscriptions, safe to touch from any thread: features add and remove them on the main actor,
/// tokens may be released anywhere, and the tap callback reads the current immutable snapshot under a short lock
/// (one reference copy, no allocation).
final class GestureHub: Sendable {
    typealias Handler = @MainActor @Sendable (GestureEvent) -> Void

    static let defaultSwitcherAction: ActionID = "window-switcher.switch"

    private struct Entry {
        let id: UInt64
        let gesture: Gesture
        let action: ActionID?
        let handler: Handler
    }

    private struct State {
        var nextID: UInt64 = 1
        var version: UInt64 = 0
        var sessionEpoch: UInt64 = 0
        var switcherSuspensions = 0
        var entries: [Entry] = []
        var snapshot = GestureSnapshot.empty
    }

    private let state = Mutex(State())

    init() {}

    @discardableResult
    func add(_ gesture: Gesture, action: ActionID? = nil, handler: @escaping Handler) -> UInt64 {
        state.withLock { state in
            let id = state.nextID
            state.nextID += 1
            state.entries.append(Entry(id: id, gesture: gesture, action: action, handler: handler))
            Self.rebuild(&state)
            return id
        }
    }

    /// Returns false when it was already gone.
    @discardableResult
    func remove(_ id: UInt64) -> Bool {
        state.withLock { state in
            guard let index = state.entries.firstIndex(where: { $0.id == id }) else { return false }
            state.entries.remove(at: index)
            Self.rebuild(&state)
            return true
        }
    }

    /// Pauses `.switcher` gestures in the tap snapshot (while a shortcut recorder is recording), nesting.
    /// Subscriptions remain in `entries` so conflict checks still see their chords.
    func suspendSwitcher() {
        state.withLock { state in
            state.switcherSuspensions += 1
            if state.switcherSuspensions == 1 { Self.rebuild(&state) }
        }
    }

    func resumeSwitcher() {
        state.withLock { state in
            guard state.switcherSuspensions > 0 else { return }
            state.switcherSuspensions -= 1
            if state.switcherSuspensions == 0 { Self.rebuild(&state) }
        }
    }

    var isSwitcherSuspended: Bool { state.withLock { $0.switcherSuspensions > 0 } }

    /// Ends any active switcher session on the tap thread without emitting `.commit` or `.cancel`.
    func endSwitcherSession() {
        state.withLock { state in
            state.sessionEpoch &+= 1
            Self.rebuild(&state)
        }
    }

    /// The owning action when `combo` matches a subscribed `.switcher` chord or its +Shift reverse chord.
    func switcherOwner(of combo: KeyCombo) -> ActionID? {
        state.withLock { state in
            for entry in state.entries {
                guard case .switcher(let keyCode, let modifiers) = entry.gesture else { continue }
                let base = modifiers.subtracting(.shift)
                guard !base.isEmpty, keyCode == combo.keyCode else { continue }
                if combo.modifiers == base || combo.modifiers == base.union(.shift) {
                    return entry.action ?? Self.defaultSwitcherAction
                }
            }
            return nil
        }
    }

    /// Every subscribed `.switcher` chord (base chord without Shift) with its owning action.
    func switcherShortcuts() -> [(combo: KeyCombo, action: ActionID)] {
        state.withLock { state in
            state.entries.compactMap { entry in
                guard case .switcher(let keyCode, let modifiers) = entry.gesture else { return nil }
                let base = modifiers.subtracting(.shift)
                guard !base.isEmpty else { return nil }
                return (KeyCombo(keyCode: keyCode, modifiers: base), entry.action ?? Self.defaultSwitcherAction)
            }
        }
    }

    func handler(for id: UInt64) -> Handler? {
        state.withLock { state in state.entries.first { $0.id == id }?.handler }
    }

    func gesture(for id: UInt64) -> Gesture? {
        state.withLock { state in state.entries.first { $0.id == id }?.gesture }
    }

    /// What the tap callback matches against.
    var snapshot: GestureSnapshot { state.withLock { $0.snapshot } }

    var isEmpty: Bool { state.withLock { $0.entries.isEmpty } }

    /// The newest `.nextEscape` subscription, for the Carbon fallback when the tap can't run.
    var newestEscape: UInt64? {
        state.withLock { state in state.entries.last { $0.gesture == .nextEscape }?.id }
    }

    private static func rebuild(_ state: inout State) {
        state.version += 1
        let paused = state.switcherSuspensions > 0
        let compiled = state.entries.compactMap { entry -> CompiledGesture? in
            if paused, case .switcher = entry.gesture { return nil }
            return CompiledGesture(id: entry.id, gesture: entry.gesture)
        }
        state.snapshot = GestureSnapshot(version: state.version, sessionEpoch: state.sessionEpoch, gestures: compiled)
    }
}
