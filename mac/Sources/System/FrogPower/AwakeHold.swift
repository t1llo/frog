import Foundation
import IOKit.pwr_mgt

/// The power assertions a hold takes. `PreventUserIdleSystemSleep` is `caffeinate -i`; adding
/// `PreventUserIdleDisplaySleep` is `caffeinate -d -i`, which also keeps the screen from locking.
public enum AwakeAssertionKind: String, Sendable, Hashable, CaseIterable {
    case system, display

    var ioType: String {
        switch self {
        case .system: kIOPMAssertPreventUserIdleSystemSleep
        case .display: kIOPMAssertPreventUserIdleDisplaySleep
        }
    }
}

/// Creates and releases power assertions. The live one is IOKit; tests count with `FakeAssertionBackend`.
public protocol AssertionBackend: Sendable {
    /// An assertion's id, or nil when macOS refused it.
    func create(_ kind: AwakeAssertionKind, reason: String) -> UInt32?
    func release(_ id: UInt32)
    /// Counts as user activity now, so a display about to dim stays on.
    func declareUserActivity(reason: String)
}

public struct IOKitAssertionBackend: AssertionBackend {
    public init() {}

    public func create(_ kind: AwakeAssertionKind, reason: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(kind.ioType as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    public func release(_ id: UInt32) {
        IOPMAssertionRelease(id)
    }

    public func declareUserActivity(reason: String) {
        var activity = IOPMAssertionID(0)
        // A user-activity assertion times out by itself; releasing it at once would end it early.
        _ = IOPMAssertionDeclareUserActivity(reason as CFString, kIOPMUserActiveLocal, &activity)
    }
}

/// One hold on the Mac's sleep. It keeps its assertions until `release()` or until it is dropped, so a hold can never
/// be leaked by a code path that forgets to end it. Swapping holds (screen on to off) takes the new one before the
/// old one goes, so the Mac never has a moment without one.
@MainActor
public final class AwakeHold {
    public let screen: Bool
    private let backend: any AssertionBackend
    private var ids: [UInt32]

    init(screen: Bool, reason: String, backend: any AssertionBackend) {
        self.screen = screen
        self.backend = backend
        let kinds: [AwakeAssertionKind] = screen ? [.display, .system] : [.system]
        ids = kinds.compactMap { backend.create($0, reason: reason) }
        if screen { backend.declareUserActivity(reason: reason) }
    }

    /// Whether macOS granted every assertion the hold asked for.
    public var isHolding: Bool { ids.count == (screen ? 2 : 1) }
    public var isReleased: Bool { ids.isEmpty }

    public func release() {
        let held = ids
        ids = []
        for id in held { backend.release(id) }
    }

    isolated deinit { release() }
}
