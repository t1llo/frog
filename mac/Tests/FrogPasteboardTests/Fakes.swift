import Foundation
import Synchronization
@testable import FrogPasteboard

/// A log shared by the fakes, so a test can assert the order of activation, waits, checks and posted events.
final class EventLog: Sendable {
    private let entries = Mutex<[String]>([])
    func append(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

/// Sleeps that return at once and log their duration. `hook` runs inside the sleep, for "meanwhile" events.
final class TestSleep: Sendable {
    let log: EventLog
    private let hook = Mutex<(@Sendable (Duration) -> Void)?>(nil)
    private let durations = Mutex<[Duration]>([])

    init(log: EventLog = EventLog()) { self.log = log }

    func onSleep(_ hook: (@Sendable (Duration) -> Void)?) { self.hook.withLock { $0 = hook } }
    var slept: [Duration] { durations.withLock { $0 } }

    var function: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            durations.withLock { $0.append(duration) }
            log.append("sleep \(duration.milliseconds)ms")
            hook.withLock { $0 }?(duration)
            try Task.checkCancellation()
        }
    }
}

extension Duration {
    var milliseconds: Int { Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000) }
}

/// A Mac to paste into. Every question it is asked is logged.
final class FakePasteSystem: PasteSystem, @unchecked Sendable {
    struct State {
        var trusted = true
        var frontmost: PasteTarget?
        var windowID: UInt32? = 7
        var secureInput = false
        /// nil: the app shows no focused field, as Chromium and Electron do.
        var focusedSecure: Bool? = false
        var menuPaste = false
        var modifierChecksHeld = 0
        var traits = AppTraits()
        /// Activation makes the target frontmost after this many frontmost checks (0 = at once, nil = never).
        var activationLag: Int? = 0
        var pendingActivation: (pid: pid_t, checksLeft: Int)?
        var keyCode: UInt16 = 9
    }

    let log: EventLog
    let state: Mutex<State>
    let ownPID: pid_t = 1

    init(log: EventLog, frontmost: PasteTarget?) {
        self.log = log
        state = Mutex(State(frontmost: frontmost))
    }

    func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    func isTrusted() -> Bool { state.withLock { $0.trusted } }

    func frontmostApp() async -> PasteTarget? {
        _ = await frontmostPID()
        return state.withLock { $0.frontmost }
    }

    func frontmostPID() async -> pid_t? {
        state.withLock { state in
            if let pending = state.pendingActivation {
                if pending.checksLeft <= 0 {
                    state.frontmost = PasteTarget(pid: pending.pid, bundleID: "activated")
                    state.pendingActivation = nil
                } else {
                    state.pendingActivation?.checksLeft -= 1
                }
            }
            return state.frontmost?.pid
        }
    }

    func frontWindowID(pid: pid_t) -> UInt32? { state.withLock { $0.windowID } }

    func activate(pid: pid_t) async {
        log.append("activate \(pid)")
        state.withLock { state in
            guard state.frontmost?.pid != pid else { return }
            if let lag = state.activationLag { state.pendingActivation = (pid, lag) }
        }
    }

    func isSecureInputEnabled() -> Bool { state.withLock { $0.secureInput } }
    func focusedFieldIsSecure(pid: pid_t) -> Bool? { state.withLock { $0.focusedSecure } }

    func pressMenuCommand(_ character: Character, pid: pid_t) -> Bool {
        let pressed = state.withLock { $0.menuPaste }
        log.append(pressed ? "menu \(character) \(pid)" : "no menu \(character)")
        return pressed
    }

    func modifiersHeld() -> Bool {
        state.withLock { state in
            guard state.modifierChecksHeld > 0 else { return false }
            state.modifierChecksHeld -= 1
            return true
        }
    }

    func keyCode(for letter: Character, fallback: UInt16) async -> UInt16 { state.withLock { $0.keyCode } }
    func traits(of target: PasteTarget) -> AppTraits { state.withLock { $0.traits } }
}

/// Captures key events instead of posting them.
final class RecordingPoster: KeyEventPoster {
    let log: EventLog
    private let posted = Mutex<[(KeyStroke, KeyRoute, pid_t)]>([])
    init(log: EventLog) { self.log = log }

    func post(_ stroke: KeyStroke, route: KeyRoute, pid: pid_t) throws {
        posted.withLock { $0.append((stroke, route, pid)) }
        log.append("key \(stroke.keyCode) \(stroke.keyDown ? "down" : "up") \(route.rawValue) \(pid)")
    }

    var strokes: [KeyStroke] { posted.withLock { $0.map(\.0) } }
    var routes: [KeyRoute] { posted.withLock { $0.map(\.1) } }
}

extension PasteTarget {
    static let chrome = PasteTarget(pid: 42, bundleID: "com.google.Chrome", name: "Chrome", windowID: 7)
    static let textEdit = PasteTarget(pid: 43, bundleID: "com.apple.TextEdit", name: "TextEdit", windowID: 7)
}

func text(_ value: String, _ extra: (String, Data)...) -> PasteboardContents {
    PasteboardContents(items: [PasteboardItem([(PasteboardType.string, Data(value.utf8))] + extra)])
}
