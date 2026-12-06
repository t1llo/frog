import CoreFoundation
import Foundation
import Synchronization

/// A serial executor backed by one dedicated thread that runs a Core Foundation run loop. Jobs run as run loop
/// blocks, and `AXObserver` run loop sources added on this thread fire on it too, so every Accessibility call and
/// every Accessibility notification happens on this one thread, never on the main thread.
public final class AXRunLoopExecutor: SerialExecutor, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        var runLoop: CFRunLoop?
        let stopped = Atomic<Bool>(false)
        let finished = Atomic<Bool>(false)
    }

    /// The thread's run loop. Only touched to schedule work and, on the thread itself, to add observer sources.
    let runLoop: CFRunLoop
    private let thread: Thread
    private let state: State

    public init(name: String = "xyz.beffa.frog.accessibility") {
        let state = State()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            let loop = CFRunLoopGetCurrent()!
            // A source that never fires keeps the run loop from returning at once when nothing else is added.
            var context = CFRunLoopSourceContext()
            let keepAlive = CFRunLoopSourceCreate(nil, 0, &context)
            CFRunLoopAddSource(loop, keepAlive, .defaultMode)
            state.runLoop = loop
            ready.signal()
            while !state.stopped.load(ordering: .acquiring) {
                CFRunLoopRunInMode(.defaultMode, 1e9, false)
            }
            if let keepAlive {
                CFRunLoopRemoveSource(loop, keepAlive, .defaultMode)
                CFRunLoopSourceInvalidate(keepAlive)
            }
            state.finished.store(true, ordering: .releasing)
        }
        thread.name = name
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
        self.state = state
        self.thread = thread
        self.runLoop = state.runLoop!
    }

    deinit { stop() }

    public var isStopped: Bool { state.stopped.load(ordering: .acquiring) }
    var isFinished: Bool { state.finished.load(ordering: .acquiring) }

    /// Signals the dedicated thread's run loop to exit cleanly. Safe to call more than once.
    public func stop() {
        let wasStopped = state.stopped.exchange(true, ordering: .acquiringAndReleasing)
        guard !wasStopped else { return }
        let loop = runLoop
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            CFRunLoopStop(loop)
        }
        CFRunLoopWakeUp(loop)
    }

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedSerialExecutor()
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
            job.runSynchronously(on: executor)
        }
        CFRunLoopWakeUp(runLoop)
    }

    public func asUnownedSerialExecutor() -> UnownedSerialExecutor {
        UnownedSerialExecutor(ordinary: self)
    }

    /// Whether the caller runs on this executor's thread.
    public var isCurrent: Bool { CFRunLoopGetCurrent() === runLoop }

    public func checkIsolated() {
        precondition(isCurrent, "Expected to run on the Accessibility thread.")
    }
}
