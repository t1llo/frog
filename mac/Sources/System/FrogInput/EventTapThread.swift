import CoreGraphics
import Darwin
import Foundation
import FrogCore
import Synchronization

/// What the tap thread sends to the main actor. Nothing else crosses over.
enum TapMessage: Sendable, Equatable {
    case gesture(UInt64, GestureEvent)
    case tapDisabled(byTimeout: Bool)
}

/// Everything the tap callback touches. The recognizer is only ever used on the tap thread (tests call `handle`
/// directly on theirs, with no tap); the hub's snapshot is read under its own short lock.
final class TapContext: @unchecked Sendable {
    private struct PortState: @unchecked Sendable {
        var port: CFMachPort?
        var stopped = false
    }

    let hub: GestureHub
    let sink: AsyncStream<TapMessage>.Continuation
    private var recognizer = GestureRecognizer()
    /// Synchronizes `EventTapThread.stop()` with `disabled(byTimeout:)` so teardown never races tap re-enabling.
    private let portState = Mutex(PortState())
    private let ownPID: Int64

    /// The `eventSourceUserData` Frog puts on the keys it posts itself ("FROG"; FrogPasteboard's
    /// `KeyStroke.frogMarker`). Such events pass the tap untouched.
    static let frogEventMarker: Int64 = 0x4652_4F47

    /// `ownPID` is this process; tests pass another to see the tap treat an event as foreign.
    init(hub: GestureHub, sink: AsyncStream<TapMessage>.Continuation, ownPID: Int64 = Int64(getpid())) {
        self.hub = hub
        self.sink = sink
        self.ownPID = ownPID
    }

    func setPort(_ port: CFMachPort) {
        portState.withLock { $0.port = port }
    }

    func stopPort() {
        portState.withLock { state in
            state.stopped = true
            if let port = state.port {
                state.port = nil
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
        }
    }

    /// Matches one key event against the current subscriptions; true means swallow it.
    func handle(_ event: KeyEvent) -> Bool {
        let sink = sink
        recognizer.apply(hub.snapshot) { id, gesture in sink.yield(.gesture(id, gesture)) }
        return recognizer.handle(event) { id, gesture in sink.yield(.gesture(id, gesture)) }
    }

    /// The system disabled the tap: turn it back on first, then drop what was in flight.
    func disabled(byTimeout: Bool) {
        let shouldProceed = portState.withLock { state -> Bool in
            guard !state.stopped else { return false }
            if let port = state.port, CFMachPortIsValid(port) { CGEvent.tapEnable(tap: port, enable: true) }
            return true
        }
        guard shouldProceed else { return }
        let sink = sink
        recognizer.tapDisabled { id, gesture in sink.yield(.gesture(id, gesture)) }
        sink.yield(.tapDisabled(byTimeout: byTimeout))
    }

    /// The callback body: convert, match, decide. No allocation beyond what a matched gesture yields.
    func receive(type: CGEventType, event: CGEvent) -> Bool {
        let kind: KeyEvent.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        default: return false
        }
        // Frog's own synthetic keys (a paste, a typed result) are never gestures and never swallowed: marked
        // with `frogEventMarker` by FrogPasteboard, or posted from this process.
        if event.getIntegerValueField(.eventSourceUserData) == Self.frogEventMarker { return false }
        if event.getIntegerValueField(.eventSourceUnixProcessID) == ownPID { return false }
        let keyEvent = KeyEvent(kind,
                                keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                                flags: EventFlags(rawValue: event.flags.rawValue),
                                isRepeat: kind == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                                time: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        return handle(keyEvent)
    }
}

/// The one `CGEventTap`, on a dedicated thread with its own run loop, so nothing the main thread does can stall
/// typing in other apps or make macOS time the tap out.
final class EventTapThread: @unchecked Sendable {
    private final class LoopState: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var loop: CFRunLoop?
        var stopped = false
    }

    private struct SourceBox: @unchecked Sendable { let source: CFRunLoopSource }

    private let port: CFMachPort
    private let context: TapContext
    private let loopState = LoopState()

    private static let mask: CGEventMask = [CGEventType.keyDown, .keyUp, .flagsChanged]
        .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

    private static let callback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let context = Unmanaged<TapContext>.fromOpaque(refcon).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout:
            context.disabled(byTimeout: true)
            return Unmanaged.passUnretained(event)
        case .tapDisabledByUserInput:
            context.disabled(byTimeout: false)
            return Unmanaged.passUnretained(event)
        default:
            return context.receive(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
    }

    /// Creates and enables the tap, or returns nil when macOS refuses (no Accessibility permission).
    init?(context: TapContext) {
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: Self.mask, callback: Self.callback,
                                           userInfo: Unmanaged.passUnretained(context).toOpaque()) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return nil
        }
        self.port = port
        self.context = context
        context.setPort(port)

        let state = loopState
        let box = SourceBox(source: source)
        let thread = Thread {
            // The thread keeps the context alive for as long as the tap can call into it.
            withExtendedLifetime(context) {
                let loop = CFRunLoopGetCurrent()!
                CFRunLoopAddSource(loop, box.source, .commonModes)
                state.lock.withLock { state.loop = loop }
                state.ready.signal()
                CFRunLoopRun()
                CFRunLoopRemoveSource(loop, box.source, .commonModes)
                CFRunLoopSourceInvalidate(box.source)
            }
        }
        thread.name = "Frog keyboard input"
        thread.qualityOfService = .userInteractive
        thread.start()
        state.ready.wait()
        CGEvent.tapEnable(tap: port, enable: true)
    }

    var isEnabled: Bool { CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port) }

    /// Disables and removes the tap and ends the thread. Safe to call twice.
    func stop() {
        let loop: CFRunLoop? = loopState.lock.withLock {
            guard !loopState.stopped else { return nil }
            loopState.stopped = true
            return loopState.loop
        }
        guard let loop else { return }
        context.stopPort()
        // A queued stop also covers a stop that lands between `ready.signal()` and `CFRunLoopRun()`.
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
        CFRunLoopWakeUp(loop)
    }

    deinit { stop() }
}
