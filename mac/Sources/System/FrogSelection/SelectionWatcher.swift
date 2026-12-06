public import Foundation

/// A selection the person made, or the end of one.
public enum SelectionChange: Sendable {
    /// A new selection settled in the app in front, read through Accessibility only.
    case selected(Selection)
    /// The selection offered last is gone: deselected, the app changed, or Frog stopped seeing it.
    case cleared

    public var selection: Selection? {
        if case .selected(let selection) = self { return selection }
        return nil
    }
}

/// Something that may have changed the selection.
public enum SelectionSignal: Sendable, Equatable {
    /// The app with this pid reported a selection or focus change.
    case selectionChanged(pid_t)
    /// Another app came to the front.
    case appChanged(pid_t?)
}

/// Where the watcher hears that the selection may have changed. The live one observes the app in front through
/// Accessibility (`AXSelectedTextChanged`, `AXFocusedUIElementChanged`) and follows app activations; it runs only while
/// a stream is iterated.
public protocol SelectionEventSource: Sendable {
    func signals() -> AsyncStream<SelectionSignal>
}

/// Turns selection signals into settled selections: waits for a quiet `settle` time after the last signal and until
/// the mouse button and Shift are up (a drag or a Shift-arrow selection in progress), then reads the selection through
/// Accessibility only and reports it once. It never copies and never sees typed characters. Everything runs on this
/// actor, never the main one, and only while the stream from `changes()` is iterated.
///
/// Apps that keep their text from Accessibility (Chromium, Electron) report nothing, so no selection is offered there.
public actor SelectionWatcher {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    public struct Options: Sendable, Equatable {
        /// Quiet time after the last change before reading.
        public var settle: Duration
        /// Longer selections are not offered (UTF-16 units); 4,000 by default.
        public var maxCharacters: Int
        /// Apps never read: password managers by default.
        public var excludedBundleIDs: Set<String>
        /// While a gesture is in progress, how often to look whether it ended, and for how long at most.
        public var gesturePoll: Duration
        public var gestureTimeout: Duration

        public init(settle: Duration = .milliseconds(300), maxCharacters: Int = 4_000,
                    excludedBundleIDs: Set<String> = Options.defaultExcludedApps,
                    gesturePoll: Duration = .milliseconds(50), gestureTimeout: Duration = .seconds(30)) {
            self.settle = settle; self.maxCharacters = maxCharacters; self.excludedBundleIDs = excludedBundleIDs
            self.gesturePoll = gesturePoll; self.gestureTimeout = gestureTimeout
        }

        public static let defaultExcludedApps: Set<String> = [
            "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
            "com.apple.keychainaccess", "com.apple.Passwords",
        ]
        /// The range a settings page offers for `maxCharacters`.
        public static let characterRange = 100...20_000
    }

    private let events: any SelectionEventSource
    private let reader: SelectionReader
    private let ax: any SelectionAccessibility
    private let system: any SelectionSystem
    private let options: Options
    private let sleep: Sleep

    private var continuation: AsyncStream<SelectionChange>.Continuation?
    private var pending: Task<Void, Never>?
    /// Bumped by every signal, so a read that finishes after a later signal reports nothing.
    private var generation = 0
    /// The selection reported last, until it is cleared.
    private var offered: SelectionFingerprint?
    /// Reads done, for tests.
    public private(set) var readCount = 0

    public init(events: any SelectionEventSource, reader: SelectionReader, ax: any SelectionAccessibility,
                system: any SelectionSystem, options: Options = Options(),
                sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.events = events
        self.reader = reader
        self.ax = ax
        self.system = system
        self.options = options
        self.sleep = sleep
    }

    /// The changes, once per watcher. Ending the stream (or cancelling the task that iterates it) stops the watching.
    public nonisolated func changes() -> AsyncStream<SelectionChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: SelectionChange.self, bufferingPolicy: .bufferingNewest(8))
        let task = Task { await self.run(continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func run(_ continuation: AsyncStream<SelectionChange>.Continuation) async {
        self.continuation = continuation
        for await signal in events.signals() {
            if Task.isCancelled { break }
            receive(signal)
        }
        pending?.cancel()
        pending = nil
        self.continuation = nil
        continuation.finish()
    }

    /// One signal. Internal so tests can drive the watcher without an event source.
    func receive(_ signal: SelectionSignal) {
        generation += 1
        pending?.cancel()
        pending = nil
        switch signal {
        case .appChanged:
            clear()
        case .selectionChanged(let pid):
            let generation = generation
            pending = Task { await self.settle(pid: pid, generation: generation) }
        }
    }

    /// The read in flight, if any. For tests.
    var pendingRead: Task<Void, Never>? { pending }

    private func settle(pid: pid_t, generation: Int) async {
        do { try await sleep(options.settle) } catch { return }
        var waited = Duration.zero
        while system.selectionGestureInProgress() {
            guard waited < options.gestureTimeout else { return }
            do { try await sleep(options.gesturePoll) } catch { return }
            waited += options.gesturePoll
        }
        guard !Task.isCancelled, generation == self.generation else { return }
        guard ax.isTrusted, !system.secureInputEnabled() else { return clear() }
        guard let app = await system.frontmostApp(), app.pid == pid, app.pid != system.ownPID else { return }
        guard generation == self.generation else { return }
        if let id = app.bundleID, options.excludedBundleIDs.contains(id) { return clear() }
        readCount += 1
        let read = await reader.read(app: app, screens: system.screens(),
                                     options: .init(maxCharacters: options.maxCharacters, includeContext: false,
                                                    strict: false))
        guard !Task.isCancelled, generation == self.generation else { return }
        let (change, offered) = WatchDecision.apply(read, offered: offered)
        self.offered = offered
        if let change { continuation?.yield(change) }
    }

    private func clear() {
        guard offered != nil else { return }
        offered = nil
        continuation?.yield(.cleared)
    }
}

/// What a settled read means for the stream.
public enum WatchDecision {
    /// A new selection with some text is reported once; anything else clears what was offered.
    public static func apply(_ read: SelectionRead, offered: SelectionFingerprint?) -> (SelectionChange?, SelectionFingerprint?) {
        if case .selection(let selection) = read,
           !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if selection.fingerprint == offered { return (nil, offered) }
            return (.selected(selection), selection.fingerprint)
        }
        return (offered == nil ? nil : .cleared, nil)
    }

    /// Fewer than two characters once trimmed, or no letter or digit in it: not worth a bubble.
    public static func isTooShort(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed as NSString).length < 2
            || !trimmed.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }
}
