public import ApplicationServices
import Foundation
import FrogCore
import Synchronization

/// The Accessibility service the app uses. An actor whose executor is one dedicated thread with a run loop
/// (`AXRunLoopExecutor`): every call and every observer callback runs there, never on the main thread. Every element
/// it hands out has `configuration.timeout` set, and an app that times out is skipped by reads for a while
/// (`ResponsivenessBreaker`), so one hung app makes one answer late, never Frog.
public actor LiveAccessibilityService: AccessibilityService {
    public struct Configuration: Sendable {
        /// The longest wait for one answer from an app, in seconds.
        public var timeout: Float
        public var breaker: ResponsivenessBreaker.Policy
        public init(timeout: Float = 0.25, breaker: ResponsivenessBreaker.Policy = .init()) {
            self.timeout = timeout
            self.breaker = breaker
        }
    }

    public nonisolated let configuration: Configuration
    private nonisolated let executor: AXRunLoopExecutor
    private nonisolated let breaker: Mutex<ResponsivenessBreaker>
    private nonisolated let log = Log(category: "accessibility")
    private var observers: [UInt64: ObserverBox] = [:]
    private var nextObserverID: UInt64 = 1

    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    public init(configuration: Configuration = .init(), executor: AXRunLoopExecutor = AXRunLoopExecutor()) {
        self.configuration = configuration
        self.executor = executor
        self.breaker = Mutex(ResponsivenessBreaker(policy: configuration.breaker))
    }

    deinit {
        let remaining = Array(observers.values)
        guard !remaining.isEmpty else { return }
        let executor = executor
        let runLoop = executor.runLoop
        if executor.isCurrent {
            for box in remaining { box.invalidate(on: runLoop) }
        } else {
            let done = DispatchSemaphore(value: 0)
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                for box in remaining { box.invalidate(on: runLoop) }
                done.signal()
            }
            CFRunLoopWakeUp(runLoop)
            if !executor.isStopped {
                _ = done.wait(timeout: .now() + .seconds(2))
            }
        }
    }

    // MARK: Elements and state

    public nonisolated var isTrusted: Bool { AXIsProcessTrusted() }

    public nonisolated func application(_ pid: pid_t) -> AXElement {
        AXElement.application(pid, timeout: configuration.timeout)
    }

    public nonisolated func systemWide() -> AXElement {
        AXElement(AXUIElementCreateSystemWide(), timeout: configuration.timeout, pid: 0)
    }

    public nonisolated func isUnresponsive(_ pid: pid_t) -> Bool {
        breaker.withLock { $0.shouldSkip(pid, at: .now) }
    }

    /// Forgets what the breaker knows about an app, when it quits.
    public nonisolated func forget(pid: pid_t) {
        breaker.withLock { $0.forget(pid) }
    }

    // MARK: Calls

    /// Minimum elapsed wall time for a `.cannotComplete` error to count as an actual messaging timeout rather than
    /// an immediate failure from macOS (such as a missing permission, non-existent app, or unsupported call).
    nonisolated var timeoutThreshold: Duration {
        .seconds(Double(configuration.timeout) * 0.5)
    }

    /// Runs one AX call for `pid`: skips it when the breaker is open (unless `bypass`), feeds the result to the
    /// breaker (when `trackBreaker` is true), and turns a failure into an `AccessibilityError`.
    private func call(_ pid: pid_t, _ name: String, bypass: Bool = false, trackBreaker: Bool = true,
                      _ body: () -> AXError) throws(AccessibilityError) {
        if !bypass, pid > 0, breaker.withLock({ $0.shouldSkip(pid, at: .now) }) { throw .unresponsive(pid: pid) }
        let started = ContinuousClock.now
        let error = body()
        if trackBreaker { note(error, pid: pid, name: name, elapsed: started.duration(to: .now)) }
        guard error == .success else { throw AccessibilityError(error, name: name, pid: pid) }
    }

    func note(_ error: AXError, pid: pid_t, name: String, elapsed: Duration) {
        guard pid > 0 else { return }
        switch error {
        case .cannotComplete:
            guard elapsed >= timeoutThreshold else { return }
            breaker.withLock { $0.recordTimeout(pid, at: .now) }
            log.info("App \(pid) did not answer \(name) in time; skipping it for a while.")
        case .apiDisabled:
            break
        default:
            breaker.withLock { $0.recordAnswer(pid) }
        }
    }

    public func read<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) throws(AccessibilityError) -> Value {
        var raw: CFTypeRef?
        try call(element.pid, attribute.name) { AXUIElementCopyAttributeValue(element.raw, attribute.name as CFString, &raw) }
        guard let raw else { throw .noValue(attribute.name) }
        guard let value = attribute.decode(raw, configuration.timeout) else { throw .typeMismatch(attribute.name) }
        return value
    }

    public func read<Parameter, Value>(_ attribute: AXParameterizedAttribute<Parameter, Value>, _ parameter: Parameter,
                                       of element: AXElement) throws(AccessibilityError) -> Value {
        guard let input = attribute.parameter(parameter) else { throw .typeMismatch(attribute.name) }
        var raw: CFTypeRef?
        try call(element.pid, attribute.name) {
            AXUIElementCopyParameterizedAttributeValue(element.raw, attribute.name as CFString, input, &raw)
        }
        guard let raw else { throw .noValue(attribute.name) }
        guard let value = attribute.decode(raw, configuration.timeout) else { throw .typeMismatch(attribute.name) }
        return value
    }

    public func write<Value>(_ attribute: AXAttribute<Value>, _ value: Value, of element: AXElement) throws(AccessibilityError) {
        guard let encode = attribute.encode, let raw = encode(value) else { throw .unsupported(attribute.name) }
        try call(element.pid, attribute.name, bypass: true) {
            AXUIElementSetAttributeValue(element.raw, attribute.name as CFString, raw)
        }
    }

    public func isSettable<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) throws(AccessibilityError) -> Bool {
        var settable = DarwinBoolean(false)
        try call(element.pid, attribute.name) { AXUIElementIsAttributeSettable(element.raw, attribute.name as CFString, &settable) }
        return settable.boolValue
    }

    public func perform(_ action: AXAction, on element: AXElement) throws(AccessibilityError) {
        try call(element.pid, action.rawValue, bypass: true) {
            AXUIElementPerformAction(element.raw, action.rawValue as CFString)
        }
    }

    // MARK: Windows

    public func frame(of window: AXElement) throws(AccessibilityError) -> CGRect {
        let values = try readMany([kAXPositionAttribute, kAXSizeAttribute], of: window)
        guard let frame = Self.frame(position: values[0], size: values[1]) else { throw .noValue("AXFrame") }
        return frame
    }

    public func setFrame(_ frame: CGRect, of window: AXElement, resize: Bool) throws(AccessibilityError) {
        guard let position = AXConvert.make(frame.origin, .cgPoint), let size = AXConvert.make(frame.size, .cgSize) else {
            throw .typeMismatch(kAXPositionAttribute)
        }
        let app = application(window.pid)
        let enhanced = (try? read(.enhancedUserInterface, of: app)) == true
        if enhanced { try? write(.enhancedUserInterface, false, of: app) }
        defer { if enhanced { try? write(.enhancedUserInterface, true, of: app) } }
        try call(window.pid, kAXPositionAttribute, bypass: true) {
            AXUIElementSetAttributeValue(window.raw, kAXPositionAttribute as CFString, position)
        }
        if resize {
            try call(window.pid, kAXSizeAttribute, bypass: true) {
                AXUIElementSetAttributeValue(window.raw, kAXSizeAttribute as CFString, size)
            }
        }
        try call(window.pid, kAXPositionAttribute, bypass: true) {
            AXUIElementSetAttributeValue(window.raw, kAXPositionAttribute as CFString, position)
        }
    }

    private static let windowAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXTitleAttribute,
                                           kAXMinimizedAttribute, "AXFullScreen", kAXMainAttribute,
                                           kAXPositionAttribute, kAXSizeAttribute]

    public func windowInfo(of window: AXElement) throws(AccessibilityError) -> AXWindowInfo {
        let values = try readMany(Self.windowAttributes, of: window)
        return AXWindowInfo(element: window, number: Self.number(of: window),
                            role: values[0] as? String, subrole: values[1] as? String, identifier: values[2] as? String,
                            title: values[3] as? String, minimized: (values[4] as? NSNumber)?.boolValue ?? false,
                            fullScreen: (values[5] as? NSNumber)?.boolValue ?? false,
                            main: (values[6] as? NSNumber)?.boolValue ?? false,
                            frame: Self.frame(position: values[7], size: values[8]))
    }

    public func windows(of pid: pid_t) throws(AccessibilityError) -> AXWindowList {
        let elements = try read(.windows, of: application(pid))
        var infos: [AXWindowInfo] = []
        for element in elements {
            do throws(AccessibilityError) {
                infos.append(try windowInfo(of: element))
            } catch {
                // A stalled app's other windows share its connection: one timeout, not one per window.
                if error.isUnresponsive { return AXWindowList(windows: infos, complete: false) }
                if error == .notTrusted { throw error }
                // A window that closed while being read is simply not listed.
            }
        }
        return AXWindowList(windows: infos, complete: true)
    }

    public func windowNumber(of window: AXElement) -> UInt32? { Self.number(of: window) }

    public func window(of pid: pid_t, number: UInt32) throws(AccessibilityError) -> AXElement? {
        try read(.windows, of: application(pid)).first { Self.number(of: $0) == number }
    }

    /// Several attributes in one round trip. Values that could not be read are `nil`. Falls back to one read per
    /// attribute for apps that support attributes but not the batch call, never after a timeout.
    private func readMany(_ names: [String], of element: AXElement) throws(AccessibilityError) -> [CFTypeRef?] {
        var batch: CFArray?
        let pid = element.pid
        if pid > 0, breaker.withLock({ $0.shouldSkip(pid, at: .now) }) { throw .unresponsive(pid: pid) }
        let started = ContinuousClock.now
        let error = AXUIElementCopyMultipleAttributeValues(element.raw, names as CFArray, [], &batch)
        let batchElapsed = started.duration(to: .now)
        note(error, pid: pid, name: "attributes", elapsed: batchElapsed)
        switch error {
        case .success:
            if let values = batch as [AnyObject]?, values.count == names.count {
                var result: [CFTypeRef?] = []
                for value in values {
                    if let embedded = AXConvert.embeddedError(value) {
                        // A batch can succeed while single attributes time out.
                        if embedded == .cannotComplete {
                            note(embedded, pid: pid, name: "attributes", elapsed: batchElapsed)
                            throw .timedOut(pid: pid)
                        }
                        result.append(nil)
                    } else if CFGetTypeID(value) == CFNullGetTypeID() {
                        result.append(nil)
                    } else {
                        result.append(value)
                    }
                }
                if result.first.flatMap({ $0 }) == nil, error == .success, names.first == kAXRoleAttribute {
                    // No role: not a live element.
                    throw .invalidElement
                }
                return result
            }
        case .cannotComplete, .apiDisabled, .invalidUIElement:
            throw AccessibilityError(error, name: "attributes", pid: pid)
        default:
            break
        }
        var result: [CFTypeRef?] = []
        for name in names {
            var value: CFTypeRef?
            let singleStart = ContinuousClock.now
            let single = AXUIElementCopyAttributeValue(element.raw, name as CFString, &value)
            if single == .cannotComplete || single == .invalidUIElement || single == .apiDisabled {
                note(single, pid: pid, name: name, elapsed: singleStart.duration(to: .now))
                throw AccessibilityError(single, name: name, pid: pid)
            }
            result.append(single == .success ? value : nil)
        }
        return result
    }

    static func frame(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size,
              let point = AXConvert.axValue(position, .cgPoint, empty: CGPoint.zero),
              let extent = AXConvert.axValue(size, .cgSize, empty: CGSize.zero),
              extent.width > 0, extent.height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    /// `_AXUIElementGetWindow`, the private call every window manager uses to tie an AX window to WindowServer's.
    /// Its absence only costs identity by number, never correctness: identity falls back to element equality.
    private static let getWindow: GetWindow? = {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(address, to: GetWindow.self)
    }()

    static func number(of window: AXElement) -> UInt32? {
        var id: UInt32 = 0
        guard let getWindow = getWindow, getWindow(window.raw, &id) == .success, id != 0 else { return nil }
        return id
    }

    // MARK: Observers

    public func observe(pid: pid_t) throws(AccessibilityError) -> AXObservation {
        var created: AXObserver?
        let error = AXObserverCreate(pid, { _, element, notification, refcon in
            guard let refcon else { return }
            let box = Unmanaged<ObserverBox>.fromOpaque(refcon).takeUnretainedValue()
            let event = AXEvent(notification: AXNotification(rawValue: notification as String),
                                element: AXElement(element, timeout: box.timeout, pid: box.pid), pid: box.pid)
            box.continuation.yield(event)
        }, &created)
        guard error == .success, let observer = created else {
            throw AccessibilityError(error, name: "AXObserverCreate", pid: pid)
        }
        let id = nextObserverID
        nextObserverID += 1
        let (events, continuation) = AsyncStream<AXEvent>.makeStream(bufferingPolicy: .bufferingNewest(512))
        let box = ObserverBox(pid: pid, observer: observer, continuation: continuation, timeout: configuration.timeout)
        observers[id] = box
        CFRunLoopAddSource(executor.runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.cancel(id: id) }
        }
        return AXObservation(id: id, pid: pid, events: events)
    }

    public func watch(_ element: AXElement, for notifications: [AXNotification],
                      in observation: AXObservation) throws(AccessibilityError) {
        guard let box = observers[observation.id] else { return }
        let refcon = Unmanaged.passUnretained(box).toOpaque()
        for notification in notifications {
            var result = AXError.success
            try call(element.pid, notification.rawValue, trackBreaker: false) {
                result = AXObserverAddNotification(box.observer, element.raw, notification.rawValue as CFString, refcon)
                // Unsupported or already registered: nothing to watch, nothing wrong.
                return result == .notificationUnsupported || result == .notificationAlreadyRegistered ? .success : result
            }
            if result == .success { box.watched[element, default: []].insert(notification.rawValue) }
        }
    }

    public func unwatch(_ element: AXElement, in observation: AXObservation) {
        guard let box = observers[observation.id], let names = box.watched.removeValue(forKey: element) else { return }
        for name in names { AXObserverRemoveNotification(box.observer, element.raw, name as CFString) }
    }

    public func cancel(_ observation: AXObservation) { cancel(id: observation.id) }

    private func cancel(id: UInt64) {
        guard let box = observers.removeValue(forKey: id) else { return }
        box.invalidate(on: executor.runLoop)
    }

    // MARK: Chromium

    public func resetAccessibilityMode(pid: pid_t) {
        let app = application(pid)
        try? write(.manualAccessibility, false, of: app)
        try? write(.enhancedUserInterface, false, of: app)
    }
}

/// One `AXObserver` and the stream its callback feeds. The callback reads only the immutable parts; `watched` is
/// changed only on the Accessibility thread.
private final class ObserverBox: @unchecked Sendable {
    let pid: pid_t
    let observer: AXObserver
    let continuation: AsyncStream<AXEvent>.Continuation
    let timeout: Float
    var watched: [AXElement: Set<String>] = [:]

    init(pid: pid_t, observer: AXObserver, continuation: AsyncStream<AXEvent>.Continuation, timeout: Float) {
        self.pid = pid; self.observer = observer; self.continuation = continuation; self.timeout = timeout
    }

    /// Removes every registered notification, detaches and invalidates the run loop source, and finishes the stream.
    /// Must run on the Accessibility thread (`runLoop`) while `self` is retained so no callback can race teardown.
    func invalidate(on runLoop: CFRunLoop) {
        for (element, names) in watched {
            for name in names {
                AXObserverRemoveNotification(observer, element.raw, name as CFString)
            }
        }
        watched.removeAll()
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopRemoveSource(runLoop, source, .defaultMode)
        CFRunLoopSourceInvalidate(source)
        continuation.finish()
    }
}
