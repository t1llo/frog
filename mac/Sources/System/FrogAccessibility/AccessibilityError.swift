public import ApplicationServices

/// Why an Accessibility call did not give an answer. Every call in this module throws only this.
public enum AccessibilityError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Frog is not allowed to use Accessibility (System Settings → Privacy & Security → Accessibility).
    case notTrusted
    /// The app did not answer within the messaging timeout. Its circuit breaker is now open for a while.
    case timedOut(pid: pid_t)
    /// The call was not made: the app timed out recently and its circuit breaker is open.
    case unresponsive(pid: pid_t)
    /// The element is gone (window closed, app quit).
    case invalidElement
    /// The element does not have this attribute, action or notification.
    case unsupported(String)
    /// The attribute exists but has no value now.
    case noValue(String)
    /// The app answered with a value of another type than the attribute's.
    case typeMismatch(String)
    /// Any other `AXError`, by raw value.
    case failed(String, code: Int32)

    /// The Swift error for an `AXError` that is not `.success`, for a call about `name` to the app `pid`.
    public init(_ error: AXError, name: String, pid: pid_t) {
        switch error {
        case .apiDisabled: self = .notTrusted
        case .cannotComplete: self = .timedOut(pid: pid)
        case .invalidUIElement, .invalidUIElementObserver: self = .invalidElement
        case .attributeUnsupported, .actionUnsupported, .notificationUnsupported,
             .parameterizedAttributeUnsupported, .notImplemented:
            self = .unsupported(name)
        case .noValue: self = .noValue(name)
        default: self = .failed(name, code: error.rawValue)
        }
    }

    /// The app did not answer, now or recently: worth skipping rather than retrying.
    public var isUnresponsive: Bool {
        switch self {
        case .timedOut, .unresponsive: true
        default: false
        }
    }

    /// The thing asked for is simply not there: no value, not supported. Readers usually treat this as nil.
    public var isAbsent: Bool {
        switch self {
        case .noValue, .unsupported: true
        default: false
        }
    }

    public var description: String {
        switch self {
        case .notTrusted: "Frog is not allowed to use Accessibility."
        case .timedOut(let pid): "App \(pid) did not answer in time."
        case .unresponsive(let pid): "App \(pid) is skipped: it did not answer recently."
        case .invalidElement: "The element is gone."
        case .unsupported(let name): "\(name) is not supported."
        case .noValue(let name): "\(name) has no value."
        case .typeMismatch(let name): "\(name) has an unexpected type."
        case .failed(let name, let code): "\(name) failed (AXError \(code))."
        }
    }
}
