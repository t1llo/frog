public import FrogAccessibility
import AppKit
import Synchronization

/// The live selection signals: an Accessibility observation of the app in front, moved to each app that comes to the
/// front. The app element is watched for focus changes (and selection changes, which most apps send there too) and
/// the focused element for selection changes. Nothing is observed while no stream is iterated, and Frog itself is
/// never observed.
public struct AXSelectionEventSource: SelectionEventSource {
    private let accessibility: any AccessibilityService
    private let initialFrontmostPID: @Sendable () async -> pid_t?
    private let activationsStream: (@Sendable () -> (stream: AsyncStream<pid_t?>, stop: @Sendable () -> Void))?

    public init(accessibility: any AccessibilityService) {
        self.accessibility = accessibility
        self.initialFrontmostPID = { await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier } }
        self.activationsStream = nil
    }

    init(accessibility: any AccessibilityService,
         initialFrontmostPID: @escaping @Sendable () async -> pid_t?,
         activations: @escaping @Sendable () -> (stream: AsyncStream<pid_t?>, stop: @Sendable () -> Void)) {
        self.accessibility = accessibility
        self.initialFrontmostPID = initialFrontmostPID
        self.activationsStream = activations
    }

    public func signals() -> AsyncStream<SelectionSignal> {
        let (stream, continuation) = AsyncStream.makeStream(of: SelectionSignal.self, bufferingPolicy: .bufferingNewest(32))
        let ax = accessibility
        let initialFrontmostPID = initialFrontmostPID
        let activationsStream = activationsStream
        let task = Task.detached(priority: .utility) {
            await Follower(ax: ax, output: continuation, initialFrontmostPID: initialFrontmostPID,
                           activationsStream: activationsStream).run()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// Follows the app in front until cancelled.
private actor Follower {
    let ax: any AccessibilityService
    let output: AsyncStream<SelectionSignal>.Continuation
    let initialFrontmostPID: @Sendable () async -> pid_t?
    let activationsStream: (@Sendable () -> (stream: AsyncStream<pid_t?>, stop: @Sendable () -> Void))?
    private var observation: AXObservation?
    private var forward: Task<Void, Never>?
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init(ax: any AccessibilityService, output: AsyncStream<SelectionSignal>.Continuation,
         initialFrontmostPID: @escaping @Sendable () async -> pid_t?,
         activationsStream: (@Sendable () -> (stream: AsyncStream<pid_t?>, stop: @Sendable () -> Void))?) {
        self.ax = ax
        self.output = output
        self.initialFrontmostPID = initialFrontmostPID
        self.activationsStream = activationsStream
    }

    func run() async {
        let stream: AsyncStream<pid_t?>
        let stop: @Sendable () -> Void
        if let activationsStream {
            (stream, stop) = activationsStream()
        } else {
            let activations = Activations()
            stream = activations.stream
            stop = { activations.stop() }
        }
        let front = await initialFrontmostPID()
        await follow(front)
        for await pid in stream {
            if Task.isCancelled { break }
            output.yield(.appChanged(pid))
            await follow(pid)
        }
        stop()
        await follow(nil)
        output.finish()
    }

    private func follow(_ pid: pid_t?) async {
        forward?.cancel()
        forward = nil
        if let observation { await ax.cancel(observation) }
        observation = nil
        guard let pid, pid != ownPID, !Task.isCancelled, ax.isTrusted else { return }
        let app = ax.application(pid)
        guard let observation = try? await ax.observe(pid: pid) else { return }
        self.observation = observation
        try? await ax.watch(app, for: [.focusedUIElementChanged, .selectedTextChanged], in: observation)
        let focused = try? await ax.read(.focusedUIElement, of: app)
        var initialWatched: AXElement?
        if let focused, focused != app {
            try? await ax.watch(focused, for: [.selectedTextChanged], in: observation)
            initialWatched = focused
        }
        let ax = ax, output = output
        forward = Task {
            var watched = initialWatched
            for await event in observation.events {
                if Task.isCancelled { return }
                if event.notification == .focusedUIElementChanged, event.element != watched {
                    // Apps that send selection changes only from the element itself: move the watch with the focus.
                    // Never watch or unwatch `app` via `watched` (it owns `focusedUIElementChanged`).
                    if let watched, watched != app { await ax.unwatch(watched, in: observation) }
                    if event.element != app {
                        try? await ax.watch(event.element, for: [.selectedTextChanged], in: observation)
                        watched = event.element
                    } else {
                        watched = nil
                    }
                }
                output.yield(.selectionChanged(pid))
            }
        }
    }
}

/// App activations as a stream, from NSWorkspace's notification (posted on the main thread, handled without it).
private final class Activations: Sendable {
    private struct Token: @unchecked Sendable { let object: any NSObjectProtocol }
    private let token = Mutex<Token?>(nil)
    let stream: AsyncStream<pid_t?>

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: pid_t?.self, bufferingPolicy: .bufferingNewest(4))
        self.stream = stream
        let object = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            continuation.yield(app?.processIdentifier)
        }
        token.withLock { $0 = Token(object: object) }
    }

    func stop() {
        if let object = token.withLock({ $0?.object }) { NSWorkspace.shared.notificationCenter.removeObserver(object) }
        token.withLock { $0 = nil }
    }

    deinit { stop() }
}
