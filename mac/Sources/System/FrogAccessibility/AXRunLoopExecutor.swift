import CoreFoundation
import Foundation

/// A serial executor backed by one dedicated thread that runs a Core Foundation run loop. Jobs run as run loop
/// blocks, and `AXObserver` run loop sources added on this thread fire on it too, so every Accessibility call and
/// every Accessibility notification happens on this one thread, never on the main thread.
public final class AXRunLoopExecutor: SerialExecutor, @unchecked Sendable {
    /// The thread's run loop. Only touched to schedule work and, on the thread itself, to add observer sources.
    let runLoop: CFRunLoop
    private let thread: Thread

    public init(name: String = "xyz.beffa.frog.accessibility") {
        final class Handoff: @unchecked Sendable { var runLoop: CFRunLoop? }
        let handoff = Handoff()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            let loop = CFRunLoopGetCurrent()!
            // A source that never fires keeps the run loop from returning at once when nothing else is added.
            var context = CFRunLoopSourceContext()
            let keepAlive = CFRunLoopSourceCreate(nil, 0, &context)
            CFRunLoopAddSource(loop, keepAlive, .defaultMode)
            handoff.runLoop = loop
            ready.signal()
            while true { CFRunLoopRunInMode(.defaultMode, 1e9, false) }
        }
        thread.name = name
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
        self.thread = thread
        self.runLoop = handoff.runLoop!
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
