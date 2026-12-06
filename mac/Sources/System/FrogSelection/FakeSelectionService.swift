public import Foundation
import Synchronization

/// A selection service for features' tests: answers what it is told and records every replace. Never touches another
/// app, the pasteboard or Accessibility.
public final class FakeSelectionService: SelectionService, Sendable {
    private struct State {
        var capture: Result<Selection, SelectionError> = .failure(.noSelection)
        var read: SelectionRead = .unavailable
        var replace: Result<ReplaceMethod, SelectionError> = .success(.accessibility)
        var captures: [CaptureOptions] = []
        var replacements: [(selection: Selection, text: String)] = []
        var streams: [UUID: AsyncStream<SelectionChange>.Continuation] = [:]
        var watchOptions: [SelectionWatcher.Options] = []
    }
    private let state = Mutex(State())

    public init(selection: Selection? = nil) {
        if let selection { state.withLock { $0.capture = .success(selection) } }
    }

    /// What `capture` answers next.
    public func setCapture(_ result: Result<Selection, SelectionError>) { state.withLock { $0.capture = result } }
    public func setRead(_ read: SelectionRead) { state.withLock { $0.read = read } }
    /// What `replace` answers next.
    public func setReplace(_ result: Result<ReplaceMethod, SelectionError>) { state.withLock { $0.replace = result } }

    public var captures: [CaptureOptions] { state.withLock { $0.captures } }
    /// Every replace asked for, in order: the selection and the text.
    public var replacements: [(selection: Selection, text: String)] { state.withLock { $0.replacements } }
    /// Streams open now, from `changes`.
    public var watcherCount: Int { state.withLock { $0.streams.count } }
    public var watchOptions: [SelectionWatcher.Options] { state.withLock { $0.watchOptions } }

    /// Delivers a change to every open `changes` stream.
    public func send(_ change: SelectionChange) {
        for continuation in state.withLock({ Array($0.streams.values) }) { continuation.yield(change) }
    }

    public func capture(_ options: CaptureOptions) async throws(SelectionError) -> Selection {
        let result = state.withLock { state in
            state.captures.append(options)
            return state.capture
        }
        return try result.get()
    }

    public func read(maxCharacters: Int?) async -> SelectionRead { state.withLock { $0.read } }

    @discardableResult
    public func replace(_ selection: Selection, with text: String) async throws(SelectionError) -> ReplaceMethod {
        let result = state.withLock { state in
            state.replacements.append((selection, text))
            return state.replace
        }
        return try result.get()
    }

    public func changes(_ options: SelectionWatcher.Options) -> AsyncStream<SelectionChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: SelectionChange.self)
        let id = UUID()
        state.withLock {
            $0.streams[id] = continuation
            $0.watchOptions.append(options)
        }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.streams.removeValue(forKey: id) } }
        return stream
    }

    /// A selection for tests: `text` in a native text field of a made-up app.
    public static func sample(_ text: String = "The river bank is muddy.", editable: Editability = .editable,
                              bundleID: String = "com.example.editor", pid: pid_t = 4242) -> Selection {
        Selection(text: text, app: SelectionApp(pid: pid, bundleID: bundleID, name: "Editor"), method: .accessibility,
                  range: SelectionRange(location: 0, length: (text as NSString).length),
                  bounds: CGRect(x: 100, y: 600, width: 200, height: 18),
                  endBounds: CGRect(x: 292, y: 600, width: 8, height: 18), editable: editable)
    }
}
