import Synchronization

/// The gesture subscriptions, safe to touch from any thread: features add and remove them on the main actor,
/// tokens may be released anywhere, and the tap callback reads the current immutable snapshot under a short lock
/// (one reference copy, no allocation).
final class GestureHub: Sendable {
    typealias Handler = @MainActor @Sendable (GestureEvent) -> Void

    private struct Entry {
        let id: UInt64
        let gesture: Gesture
        let handler: Handler
    }

    private struct State {
        var nextID: UInt64 = 1
        var version: UInt64 = 0
        var entries: [Entry] = []
        var snapshot = GestureSnapshot.empty
    }

    private let state = Mutex(State())

    init() {}

    @discardableResult
    func add(_ gesture: Gesture, handler: @escaping Handler) -> UInt64 {
        state.withLock { state in
            let id = state.nextID
            state.nextID += 1
            state.entries.append(Entry(id: id, gesture: gesture, handler: handler))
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
        state.snapshot = GestureSnapshot(version: state.version,
                                         gestures: state.entries.map { CompiledGesture(id: $0.id, gesture: $0.gesture) })
    }
}
