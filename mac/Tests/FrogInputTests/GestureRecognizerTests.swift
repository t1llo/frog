import FrogCore
import Testing
@testable import FrogInput

/// Drives a `GestureRecognizer` with literal key events; times are in milliseconds.
private final class Harness {
    var recognizer = GestureRecognizer()
    var events: [(id: UInt64, event: GestureEvent)] = []

    init(_ gestures: [Gesture]) {
        recognizer.apply(GestureSnapshot(version: 1, gestures: gestures.enumerated().map {
            CompiledGesture(id: UInt64($0.offset + 1), gesture: $0.element)
        }))
    }

    func set(_ gestures: [(UInt64, Gesture)], version: UInt64, sessionEpoch: UInt64 = 0) {
        var collected: [(UInt64, GestureEvent)] = []
        recognizer.apply(GestureSnapshot(version: version, sessionEpoch: sessionEpoch,
                                         gestures: gestures.map { CompiledGesture(id: $0.0, gesture: $0.1) })) {
            collected.append(($0, $1))
        }
        events += collected.map { (id: $0.0, event: $0.1) }
    }

    @discardableResult
    func send(_ event: KeyEvent) -> Bool {
        var collected: [(UInt64, GestureEvent)] = []
        let swallowed = recognizer.handle(event) { collected.append(($0, $1)) }
        events += collected.map { (id: $0.0, event: $0.1) }
        return swallowed
    }

    /// A modifier key changing; `holding` is every modifier down after the change.
    @discardableResult
    func modifier(_ code: UInt16, holding: ModifierKeys, at ms: UInt64) -> Bool {
        send(KeyEvent(.flagsChanged, keyCode: code, flags: EventFlags(holding: holding), time: ms * 1_000_000))
    }

    @discardableResult
    func down(_ code: UInt16, holding: ModifierKeys = [], repeating: Bool = false, at ms: UInt64) -> Bool {
        send(KeyEvent(.keyDown, keyCode: code, flags: EventFlags(holding: holding), isRepeat: repeating, time: ms * 1_000_000))
    }

    @discardableResult
    func up(_ code: UInt16, holding: ModifierKeys = [], at ms: UInt64) -> Bool {
        send(KeyEvent(.keyUp, keyCode: code, flags: EventFlags(holding: holding), time: ms * 1_000_000))
    }

    func disable() {
        var collected: [(UInt64, GestureEvent)] = []
        recognizer.tapDisabled { collected.append(($0, $1)) }
        events += collected.map { (id: $0.0, event: $0.1) }
    }

    func take() -> [GestureEvent] {
        defer { events = [] }
        return events.map(\.event)
    }
}

private enum Code {
    static let rightOption: UInt16 = 61
    static let leftOption: UInt16 = 58
    static let leftCommand: UInt16 = 55
    static let rightCommand: UInt16 = 54
    static let leftShift: UInt16 = 56
    static let function: UInt16 = 63
    static let e: UInt16 = 14
    static let q: UInt16 = 12
    static let tab: UInt16 = 48
    static let escape: UInt16 = 53
    static let returnKey: UInt16 = 36
    static let left: UInt16 = 123
    static let down: UInt16 = 125
}

@Suite("Hold a modifier")
struct HoldTests {
    @Test func pressAndReleaseReportDuration() {
        let h = Harness([.hold(.rightOption)])
        #expect(!h.modifier(Code.rightOption, holding: .rightOption, at: 100))
        #expect(h.take() == [.holdBegan])
        #expect(!h.modifier(Code.rightOption, holding: [], at: 600))
        #expect(h.take() == [.holdEnded(.milliseconds(500))])
    }

    @Test func typingWithTheModifierCancelsAndPassesTheKeyThrough() {
        let h = Harness([.hold(.rightOption)])
        h.modifier(Code.rightOption, holding: .rightOption, at: 0)
        #expect(!h.down(Code.e, holding: .rightOption, at: 50))
        #expect(!h.up(Code.e, holding: .rightOption, at: 80))
        h.modifier(Code.rightOption, holding: [], at: 120)
        #expect(h.take() == [.holdBegan, .holdCancelled])
    }

    @Test func doesNotBeginInsideAChord() {
        let h = Harness([.hold(.rightOption)])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.modifier(Code.rightOption, holding: [.leftCommand, .rightOption], at: 10)
        h.modifier(Code.rightOption, holding: .leftCommand, at: 400)
        h.modifier(Code.leftCommand, holding: [], at: 410)
        #expect(h.take().isEmpty)
    }

    @Test func anotherModifierJoiningCancels() {
        let h = Harness([.hold(.function)])
        h.modifier(Code.function, holding: .function, at: 0)
        h.modifier(Code.leftShift, holding: [.function, .leftShift], at: 300)
        h.modifier(Code.leftShift, holding: .function, at: 350)
        h.modifier(Code.function, holding: [], at: 900)
        #expect(h.take() == [.holdBegan, .holdCancelled])
    }

    @Test func sidesAreDistinct() {
        let h = Harness([.hold(.rightOption)])
        h.modifier(Code.leftOption, holding: .leftOption, at: 0)
        h.modifier(Code.leftOption, holding: [], at: 400)
        #expect(h.take().isEmpty)
    }

    @Test func eitherSideWhenAskedFor() {
        let h = Harness([.hold(.option)])
        h.modifier(Code.leftOption, holding: .leftOption, at: 0)
        h.modifier(Code.leftOption, holding: [], at: 200)
        #expect(h.take() == [.holdBegan, .holdEnded(.milliseconds(200))])
    }

    @Test func genericFlagsWithoutSideBitsStillCount() {
        let h = Harness([.hold(.rightOption)])
        h.send(KeyEvent(.flagsChanged, keyCode: Code.rightOption, flags: .option, time: 0))
        h.send(KeyEvent(.flagsChanged, keyCode: Code.rightOption, flags: [], time: 300_000_000))
        #expect(h.take() == [.holdBegan, .holdEnded(.milliseconds(300))])
    }

    @Test func missedReleaseIsRecoveredFromTheNextEventsFlags() {
        let h = Harness([.hold(.rightOption)])
        h.modifier(Code.rightOption, holding: .rightOption, at: 0)
        // The release went unseen; the next key event carries no Option.
        h.down(Code.e, at: 700)
        #expect(h.take() == [.holdBegan, .holdEnded(.milliseconds(700))])
        // And the key works again afterwards.
        h.modifier(Code.rightOption, holding: .rightOption, at: 800)
        #expect(h.take() == [.holdBegan])
    }

    @Test func missedReleaseSeenOnAnotherModifiersChange() {
        let h = Harness([.hold(.function)])
        h.modifier(Code.function, holding: .function, at: 0)
        h.modifier(Code.leftShift, holding: .leftShift, at: 500)
        #expect(h.take() == [.holdBegan, .holdEnded(.milliseconds(500))])
    }

    @Test func tapDisabledCancelsAndForgets() {
        let h = Harness([.hold(.function)])
        h.modifier(Code.function, holding: .function, at: 0)
        h.disable()
        #expect(h.take() == [.holdBegan, .holdCancelled])
        // A release arriving after the reset is not a second end.
        h.modifier(Code.function, holding: [], at: 300)
        #expect(h.take().isEmpty)
    }

    @Test func keyRepeatDoesNotCancelAgain() {
        let h = Harness([.hold(.rightOption)])
        h.modifier(Code.rightOption, holding: .rightOption, at: 0)
        h.down(Code.e, holding: .rightOption, at: 10)
        h.down(Code.e, holding: .rightOption, repeating: true, at: 100)
        #expect(h.take() == [.holdBegan, .holdCancelled])
    }

    @Test func removedSubscriptionGetsNoEnd() {
        let h = Harness([.hold(.rightOption)])
        h.modifier(Code.rightOption, holding: .rightOption, at: 0)
        h.set([], version: 2)
        h.modifier(Code.rightOption, holding: [], at: 100)
        #expect(h.take() == [.holdBegan])
    }
}

@Suite("Double tap a modifier")
struct DoubleTapTests {
    @Test func twoQuickTaps() {
        let h = Harness([.doubleTap(.command, interval: .milliseconds(300))])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.modifier(Code.leftCommand, holding: [], at: 80)
        #expect(h.take().isEmpty)
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 250)
        h.modifier(Code.leftCommand, holding: [], at: 320)
        #expect(h.take() == [.doubleTapped])
    }

    @Test func tooSlowBetweenTaps() {
        let h = Harness([.doubleTap(.command, interval: .milliseconds(300))])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.modifier(Code.leftCommand, holding: [], at: 80)
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 500)
        h.modifier(Code.leftCommand, holding: [], at: 560)
        #expect(h.take().isEmpty)
        // That slow tap counts as a first tap of its own.
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 700)
        h.modifier(Code.leftCommand, holding: [], at: 760)
        #expect(h.take() == [.doubleTapped])
    }

    @Test func aLongPressIsNotATap() {
        let h = Harness([.doubleTap(.command, interval: .milliseconds(300))])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.modifier(Code.leftCommand, holding: [], at: 80)
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 200)
        h.modifier(Code.leftCommand, holding: [], at: 900)
        #expect(h.take().isEmpty)
    }

    @Test func aShortcutInBetweenBreaksIt() {
        let h = Harness([.doubleTap(.command, interval: .milliseconds(300))])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.down(8, holding: .leftCommand, at: 20)   // ⌘C
        h.up(8, holding: .leftCommand, at: 40)
        h.modifier(Code.leftCommand, holding: [], at: 60)
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 150)
        h.modifier(Code.leftCommand, holding: [], at: 200)
        #expect(h.take().isEmpty)
    }

    @Test func typingBetweenTapsBreaksIt() {
        let h = Harness([.doubleTap(.command)])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.modifier(Code.leftCommand, holding: [], at: 50)
        h.down(Code.e, at: 100)
        h.up(Code.e, at: 120)
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 150)
        h.modifier(Code.leftCommand, holding: [], at: 200)
        #expect(h.take().isEmpty)
    }

    @Test func tripleTapFiresOnce() {
        let h = Harness([.doubleTap(.function)])
        for index in 0..<3 {
            let start = UInt64(index) * 150
            h.modifier(Code.function, holding: .function, at: start)
            h.modifier(Code.function, holding: [], at: start + 50)
        }
        #expect(h.take() == [.doubleTapped])
    }

    @Test func otherSideDoesNotPair() {
        let h = Harness([.doubleTap(.command)])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.modifier(Code.leftCommand, holding: [], at: 50)
        h.modifier(Code.rightCommand, holding: .rightCommand, at: 100)
        h.modifier(Code.rightCommand, holding: [], at: 150)
        #expect(h.take().isEmpty)
    }

    @Test func modifierEventsAreNeverSwallowed() {
        let h = Harness([.doubleTap(.command), .hold(.command)])
        #expect(!h.modifier(Code.leftCommand, holding: .leftCommand, at: 0))
        #expect(!h.modifier(Code.leftCommand, holding: [], at: 50))
        #expect(!h.modifier(Code.leftCommand, holding: .leftCommand, at: 100))
        #expect(!h.modifier(Code.leftCommand, holding: [], at: 150))
        #expect(h.take() == [.holdBegan, .holdEnded(.milliseconds(50)), .holdBegan, .holdEnded(.milliseconds(50)),
                             .doubleTapped])
    }
}

@Suite("Switcher session")
struct SwitcherTests {
    private let switcher = Gesture.switcher(keyCode: Code.tab, modifiers: .command)

    @Test func holdTabStepRelease() {
        let h = Harness([switcher])
        #expect(!h.modifier(Code.leftCommand, holding: .leftCommand, at: 0))
        #expect(h.down(Code.tab, holding: .leftCommand, at: 10))
        #expect(h.up(Code.tab, holding: .leftCommand, at: 30))
        #expect(h.down(Code.tab, holding: .leftCommand, at: 100))
        #expect(h.down(Code.tab, holding: .leftCommand, repeating: true, at: 400))
        #expect(h.down(Code.tab, holding: [.leftCommand, .leftShift], at: 500))
        #expect(h.down(Code.left, holding: .leftCommand, at: 600))
        #expect(h.down(Code.down, holding: .leftCommand, at: 650))
        #expect(h.up(Code.tab, holding: .leftCommand, at: 700))
        #expect(!h.modifier(Code.leftCommand, holding: [], at: 800))
        #expect(h.take() == [
            .switcher(.began(backwards: false)), .switcher(.step(backwards: false)), .switcher(.step(backwards: false)),
            .switcher(.step(backwards: true)), .switcher(.move(.left)), .switcher(.move(.down)), .switcher(.commit),
        ])
        // After the session Tab is ordinary again.
        #expect(!h.down(Code.tab, at: 900))
    }

    @Test func beginsBackwardsWithShift() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: [.leftCommand, .leftShift], at: 0)
        #expect(h.take() == [.switcher(.began(backwards: true))])
    }

    @Test func escapeCancelsAndItsReleaseAndRepeatsAreSwallowed() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: .leftCommand, at: 0)
        #expect(h.down(Code.escape, holding: .leftCommand, at: 100))
        #expect(h.down(Code.escape, holding: .leftCommand, repeating: true, at: 500))
        #expect(h.up(Code.escape, holding: .leftCommand, at: 600))
        // Releasing Command after a cancel commits nothing.
        h.modifier(Code.leftCommand, holding: [], at: 700)
        #expect(h.take() == [.switcher(.began(backwards: false)), .switcher(.cancel)])
    }

    @Test func returnCommits() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: .leftCommand, at: 0)
        #expect(h.down(Code.returnKey, holding: .leftCommand, at: 100))
        h.modifier(Code.leftCommand, holding: [], at: 200)
        #expect(h.take() == [.switcher(.began(backwards: false)), .switcher(.commit)])
    }

    @Test func otherKeysAreReportedAndSwallowed() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: .leftCommand, at: 0)
        #expect(h.down(Code.q, holding: .leftCommand, at: 100))
        #expect(h.down(Code.q, holding: .leftCommand, repeating: true, at: 400))
        #expect(h.up(Code.q, holding: .leftCommand, at: 450))
        #expect(h.take() == [.switcher(.began(backwards: false)), .switcher(.key(Code.q))])
    }

    @Test func needsExactlyItsModifiers() {
        let h = Harness([switcher])
        #expect(!h.down(Code.tab, holding: [.leftCommand, .leftOption], at: 0))
        #expect(!h.down(Code.tab, at: 10))
        #expect(!h.down(Code.tab, holding: .leftControl, at: 20))
        #expect(h.take().isEmpty)
    }

    @Test func eitherCommandKeyWorks() {
        let h = Harness([switcher])
        #expect(h.down(Code.tab, holding: .rightCommand, at: 0))
        #expect(h.take() == [.switcher(.began(backwards: false))])
    }

    @Test func missedModifierReleaseCommitsAndLetsTheKeyThrough() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: .leftCommand, at: 0)
        h.up(Code.tab, holding: .leftCommand, at: 20)
        // Command came up out of sight; the next key has no Command.
        #expect(!h.down(Code.e, at: 500))
        #expect(h.take() == [.switcher(.began(backwards: false)), .switcher(.commit)])
    }

    @Test func tapDisabledCancelsAndForgetsSwallowedKeys() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: .leftCommand, at: 0)
        h.disable()
        // Tab's release must not be eaten forever after the reset.
        #expect(!h.up(Code.tab, holding: .leftCommand, at: 50))
        #expect(h.take() == [.switcher(.began(backwards: false)), .switcher(.cancel)])
    }

    @Test func removingSwitcherSubscriptionCancelsActiveSession() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: .leftCommand, at: 0)
        h.set([], version: 2)
        #expect(!h.recognizer.inSession)
        // Its key's release is still swallowed: the app never saw the press.
        #expect(h.up(Code.tab, holding: .leftCommand, at: 50))
        #expect(!h.down(Code.tab, holding: .leftCommand, at: 100))
        #expect(h.take() == [.switcher(.began(backwards: false)), .switcher(.cancel)])
    }

    @Test func endSwitcherSessionEndsWithoutCommitOrCancel() {
        let h = Harness([switcher])
        h.down(Code.tab, holding: .leftCommand, at: 0)
        #expect(h.recognizer.inSession)
        h.set([(1, switcher)], version: 2, sessionEpoch: 1)
        #expect(!h.recognizer.inSession)
        h.modifier(Code.leftCommand, holding: [], at: 100)
        #expect(h.take() == [.switcher(.began(backwards: false))])
    }

    @Test func aPressWhoseReleaseWentUnseenIsNotSwallowed() {
        let h = Harness([.nextEscape])
        #expect(h.down(Code.escape, at: 0))
        h.set([], version: 2)
        // No release arrived; a fresh press goes to the app.
        #expect(!h.down(Code.escape, at: 500))
    }

    @Test func holdOnTheSwitcherModifierIsCancelledByTheSession() {
        let h = Harness([switcher, .hold(.command)])
        h.modifier(Code.leftCommand, holding: .leftCommand, at: 0)
        h.down(Code.tab, holding: .leftCommand, at: 10)
        h.modifier(Code.leftCommand, holding: [], at: 300)
        #expect(h.take() == [.holdBegan, .holdCancelled, .switcher(.began(backwards: false)), .switcher(.commit)])
    }
}

@Suite("Next Escape")
struct EscapeTests {
    @Test func firesOnceAndIsSwallowed() {
        let h = Harness([.nextEscape])
        #expect(h.down(Code.escape, at: 0))
        #expect(h.down(Code.escape, repeating: true, at: 400))
        #expect(h.up(Code.escape, at: 500))
        // Fired already: the next one goes to the app until the service removes the subscription.
        #expect(!h.down(Code.escape, at: 600))
        #expect(h.take() == [.escape])
    }

    @Test func newestSubscriptionWins() {
        let h = Harness([.nextEscape, .nextEscape])
        h.down(Code.escape, at: 0)
        h.up(Code.escape, at: 10)
        h.down(Code.escape, at: 20)
        #expect(h.events.map(\.id) == [2, 1])
    }

    @Test func worksWithModifiersHeld() {
        let h = Harness([.nextEscape, .hold(.function)])
        h.modifier(Code.function, holding: .function, at: 0)
        #expect(h.down(Code.escape, holding: .function, at: 100))
        #expect(h.take() == [.holdBegan, .holdCancelled, .escape])
    }

    @Test func aHeldRepeatingEscapeDoesNotFire() {
        let h = Harness([.nextEscape])
        #expect(!h.down(Code.escape, repeating: true, at: 0))
        #expect(h.take().isEmpty)
    }

    @Test func nothingSubscribedPassesEverything() {
        let h = Harness([])
        #expect(!h.down(Code.escape, at: 0))
        #expect(!h.up(Code.escape, at: 10))
        #expect(!h.down(Code.tab, holding: .leftCommand, at: 20))
    }
}

@Suite("Flags and helpers")
struct FlagTests {
    @Test func flagsForHeldKeys() {
        let flags = EventFlags(holding: [.rightOption, .leftCommand])
        #expect(flags.isDown(.rightOption))
        #expect(!flags.isDown(.leftOption))
        #expect(flags.isDown(.leftCommand))
        #expect(!flags.isDown(.rightCommand))
        #expect(flags.comboModifiers == [.option, .command])
    }

    @Test func modifierKeyCodes() {
        #expect(ModifierKeys.key(forKeyCode: 63) == .function)
        #expect(ModifierKeys.key(forKeyCode: 61) == .rightOption)
        #expect(ModifierKeys.key(forKeyCode: 57) == nil) // Caps Lock
        #expect(ModifierKeys.key(forKeyCode: 0) == nil)
    }

    @Test func durationNanoseconds() {
        #expect(Duration.milliseconds(350).nanoseconds == 350_000_000)
        #expect(Duration.seconds(-1).nanoseconds == 0)
    }

    @Test func keyCodeSet() {
        var set = KeyCodeSet()
        set.insert(5); set.insert(70); set.insert(200)
        #expect(set.contains(5) && set.contains(70) && !set.contains(200))
        let first = set.remove(70)
        let second = set.remove(70)
        #expect(first && !second)
        set.removeAll()
        #expect(set.isEmpty)
    }
}
