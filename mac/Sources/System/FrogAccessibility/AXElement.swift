public import ApplicationServices

/// One Accessibility element (an app, a window, a text field) of one app. Sendable: an `AXUIElement` is an immutable
/// reference, safe to pass between threads. Every element this module hands out already has the service's messaging
/// timeout set, so no call on it can block for the system's default of several seconds.
///
/// Make calls on it through an `AccessibilityService`; the raw reference stays inside this module.
public struct AXElement: @unchecked Sendable, Hashable, CustomStringConvertible {
    /// The app that owns the element.
    public let pid: pid_t
    let raw: AXUIElement

    /// Wraps a raw element and bounds every call later made on it by `timeout` seconds.
    init(_ raw: AXUIElement, timeout: Float, pid knownPID: pid_t? = nil) {
        var pid = knownPID ?? 0
        if knownPID == nil { _ = AXUIElementGetPid(raw, &pid) }
        AXUIElementSetMessagingTimeout(raw, timeout)
        self.raw = raw
        self.pid = pid
    }

    /// The app element of `pid`. Creating it sends nothing to the app.
    static func application(_ pid: pid_t, timeout: Float) -> AXElement {
        AXElement(AXUIElementCreateApplication(pid), timeout: timeout, pid: pid)
    }

    public static func == (left: AXElement, right: AXElement) -> Bool { CFEqual(left.raw, right.raw) }
    public func hash(into hasher: inout Hasher) { hasher.combine(CFHash(raw)) }
    public var description: String { "AXElement(pid: \(pid), hash: \(CFHash(raw)))" }
}

/// Any Accessibility value Frog has no Swift type for, such as a text marker or a text marker range, passed back
/// unchanged as a parameter of another call.
public struct AXOpaqueValue: @unchecked Sendable {
    let raw: CFTypeRef
    init(_ raw: CFTypeRef) { self.raw = raw }

    /// The value's Core Foundation type id, to tell markers from ranges.
    public var typeID: CFTypeID { CFGetTypeID(raw) }
}
