import AppKit
import CoreGraphics
import FrogCore
import Testing
@testable import FrogInput

/// Records registrations instead of calling Carbon.
@MainActor
private final class FakeBackend: HotkeyBackend {
    var onEvent: ((UInt32, Bool) -> Void)?
    var registered: [UInt32: KeyCombo] = [:]
    var refused: Set<KeyCombo> = []

    func register(_ combo: KeyCombo, id: UInt32) -> ShortcutError? {
        if refused.contains(combo) { return .takenByAnotherApp }
        registered[id] = combo
        return nil
    }

    func unregister(id: UInt32) { registered[id] = nil }

    func fire(_ combo: KeyCombo, down: Bool) {
        guard let id = registered.first(where: { $0.value == combo })?.key else { return }
        onEvent?(id, down)
    }
}

/// Stands in for the event tap thread.
@MainActor
private final class FakeTap: TapHandle {
    var isEnabled = true
    var stopped = false
    func stop() {
        stopped = true
        isEnabled = false
    }
}

@MainActor
private final class Rig {
    let backend = FakeBackend()
    var trusted = true
    var taps: [FakeTap] = []
    var reserved: Set<KeyCombo> = []
    lazy var service = LiveInputService(
        backend: backend, reserved: { [unowned self] in self.reserved },
        makeTap: { [unowned self] _ in
            guard self.trusted else { return nil }
            let tap = FakeTap()
            self.taps.append(tap)
            return tap
        },
        isTrusted: { [unowned self] in self.trusted }, retryInterval: .milliseconds(10))

    /// Feeds an event as the tap callback would.
    @discardableResult
    func feed(_ event: KeyEvent) -> Bool {
        service.tapContext?.handle(event) ?? false
    }
}

/// Lets the main-actor consumer drain the stream.
@MainActor
private func settle(until condition: () -> Bool = { false }) async {
    for _ in 0..<200 {
        if condition() { return }
        await Task.yield()
    }
}

private let commandK = KeyCombo(keyCode: 40, modifiers: .command)
private let optionSpace = KeyCombo(keyCode: 49, modifiers: .option)

@MainActor
@Suite("Shortcuts")
struct ShortcutTests {
    @Test func registerPressReleaseAndCancel() throws {
        let rig = Rig()
        var log: [String] = []
        let token = try rig.service.register(commandK, for: "test.k", onPress: { log.append("down") },
                                             onRelease: { log.append("up") })
        #expect(rig.backend.registered.values.contains(commandK))
        #expect(rig.service.owner(of: commandK) == "test.k")
        rig.backend.fire(commandK, down: true)
        rig.backend.fire(commandK, down: false)
        #expect(log == ["down", "up"])
        // A missed release must not swallow the next press.
        rig.backend.fire(commandK, down: true)
        rig.backend.fire(commandK, down: true)
        rig.backend.fire(commandK, down: false)
        #expect(log == ["down", "up", "down", "down", "up"])
        token.cancel()
        #expect(rig.backend.registered.isEmpty)
        #expect(rig.service.owner(of: commandK) == nil)
    }

    @Test func aReleaseWithoutPressIsIgnored() throws {
        let rig = Rig()
        var released = false
        let token = try rig.service.register(commandK, for: "test.k", onPress: {}, onRelease: { released = true })
        rig.backend.fire(commandK, down: false)
        #expect(!released)
        _ = token
    }

    @Test func droppingTheTokenUnregisters() throws {
        let rig = Rig()
        do { _ = try rig.service.register(commandK, for: "test.k", onPress: {}) }
        #expect(rig.backend.registered.isEmpty)
        // And the combo is free again right away.
        let again = try rig.service.register(commandK, for: "test.other", onPress: {})
        #expect(rig.service.owner(of: commandK) == "test.other")
        _ = again
    }

    @Test func conflictWithAnotherFrogAction() throws {
        let rig = Rig()
        let first = try rig.service.register(commandK, for: "test.a", onPress: {})
        #expect(throws: ShortcutError.takenByFrog("test.a")) {
            _ = try rig.service.register(commandK, for: "test.b", onPress: {})
        }
        #expect(rig.service.validate(commandK, for: "test.b") == .takenByFrog("test.a"))
        _ = first
    }

    @Test func systemReservedAndOtherApps() {
        let rig = Rig()
        rig.reserved = [optionSpace]
        #expect(throws: ShortcutError.reservedBySystem) {
            _ = try rig.service.register(optionSpace, for: "test.a", onPress: {})
        }
        rig.backend.refused = [commandK]
        #expect(throws: ShortcutError.takenByAnotherApp) {
            _ = try rig.service.register(commandK, for: "test.a", onPress: {})
        }
        #expect(rig.service.owner(of: commandK) == nil)
    }

    @Test func suspendTakesKeysAwayAndGivesThemBack() throws {
        let rig = Rig()
        var presses = 0
        let token = try rig.service.register(commandK, for: "test.k", onPress: { presses += 1 })
        let outer = rig.service.suspendShortcuts()
        let inner = rig.service.suspendShortcuts()
        #expect(rig.backend.registered.isEmpty)
        // Registered while suspended: known, not yet active.
        let later = try rig.service.register(optionSpace, for: "test.space", onPress: {})
        #expect(rig.backend.registered.isEmpty)
        inner.cancel()
        #expect(rig.backend.registered.isEmpty)
        outer.cancel()
        #expect(Set(rig.backend.registered.values) == [commandK, optionSpace])
        rig.backend.fire(commandK, down: true)
        #expect(presses == 1)
        _ = (token, later)
    }
}

@Suite("Shortcut rules")
struct ShortcutRuleTests {
    @Test func rules() {
        #expect(ShortcutRules.validate(KeyCombo(keyCode: 40, modifiers: .shift), reserved: []) == .needsModifier)
        #expect(ShortcutRules.validate(KeyCombo(keyCode: 40, modifiers: []), reserved: []) == .needsModifier)
        #expect(ShortcutRules.validate(KeyCombo(keyCode: 122, modifiers: []), reserved: []) == nil) // F1 alone
        #expect(ShortcutRules.validate(KeyCombo(keyCode: 9, modifiers: .command), reserved: []) == .reservedForEditing)
        #expect(ShortcutRules.validate(KeyCombo(keyCode: 9, modifiers: [.command, .shift]), reserved: []) == nil)
        #expect(ShortcutRules.validate(KeyCombo(keyCode: 40, modifiers: [.command, .function]), reserved: [])
                == .functionModifier)
        #expect(ShortcutRules.validate(KeyCombo(keyCode: 61, modifiers: .command), reserved: []) == .unsupportedKey)
        #expect(ShortcutRules.validate(commandK, reserved: [commandK]) == .reservedBySystem)
        #expect(ShortcutRules.validate(commandK, reserved: []) == nil)
    }

    @Test func carbonModifiersRoundTrip() {
        let all: KeyCombo.Modifiers = [.command, .option, .control, .shift]
        #expect(ShortcutRules.modifiers(carbon: ShortcutRules.carbonModifiers(all)) == all)
        #expect(ShortcutRules.carbonModifiers(.command) == 0x100)
    }

    @Test func errorsReadAsSentences() {
        #expect(ShortcutError.takenByFrog("clipboard.open").description.contains("clipboard.open"))
        #expect(ShortcutError.reservedBySystem.description.hasPrefix("macOS"))
    }

    @MainActor @Test func display() {
        #expect(KeyCombo(keyCode: 49, modifiers: [.command, .shift, .option, .control]).displayString == "⌃⌥⇧⌘Space")
        #expect(KeyCombo(keyCode: 122, modifiers: []).displayString == "F1")
    }
}

@MainActor
@Suite("Gesture subscriptions")
struct GestureServiceTests {
    @Test func tapExistsOnlyWhileSubscribed() {
        let rig = Rig()
        #expect(rig.service.status.tap == .off)
        let first = rig.service.subscribe(.hold(.function)) { _ in }
        let second = rig.service.subscribe(.nextEscape) { _ in }
        #expect(rig.taps.count == 1)
        #expect(rig.service.status.tap == .running)
        #expect(rig.service.status.permission == .granted)
        first.cancel()
        #expect(!rig.taps[0].stopped)
        second.cancel()
        #expect(rig.taps[0].stopped)
        #expect(rig.service.status.tap == .off)
        #expect(rig.service.tapContext == nil)
    }

    @Test func eventsReachTheHandlerOnTheMainActor() async {
        let rig = Rig()
        var received: [GestureEvent] = []
        let token = rig.service.subscribe(.hold(.rightOption)) { received.append($0) }
        rig.feed(KeyEvent(.flagsChanged, keyCode: 61, flags: EventFlags(holding: .rightOption), time: 0))
        rig.feed(KeyEvent(.flagsChanged, keyCode: 61, flags: [], time: 250_000_000))
        await settle { received.count == 2 }
        #expect(received == [.holdBegan, .holdEnded(.milliseconds(250))])
        _ = token
    }

    @Test func nextEscapeEndsItselfAndTheTapGoes() async {
        let rig = Rig()
        var fired = 0
        let token = rig.service.subscribe(.nextEscape) { _ in fired += 1 }
        #expect(rig.feed(KeyEvent(.keyDown, keyCode: 53, time: 0)))
        await settle { fired == 1 }
        #expect(fired == 1)
        #expect(rig.taps.first?.stopped == true)
        #expect(rig.service.status.tap == .off)
        token.cancel() // already gone; harmless
    }

    @Test func eventsForACancelledSubscriptionAreDropped() async {
        let rig = Rig()
        var received: [GestureEvent] = []
        let keep = rig.service.subscribe(.hold(.function)) { _ in }
        let token = rig.service.subscribe(.hold(.rightOption)) { received.append($0) }
        rig.feed(KeyEvent(.flagsChanged, keyCode: 61, flags: EventFlags(holding: .rightOption), time: 0))
        token.cancel()
        await settle()
        #expect(received.isEmpty)
        _ = keep
    }

    @Test func withoutPermissionEscapeFallsBackToARegisteredKey() async {
        let rig = Rig()
        rig.trusted = false
        var fired = 0
        let token = rig.service.subscribe(.nextEscape) { _ in fired += 1 }
        #expect(rig.service.status.permission == .missing)
        #expect(rig.service.status.tap == .unavailable)
        let escape = KeyCombo(keyCode: 53, modifiers: [])
        #expect(rig.backend.registered.values.contains(escape))
        rig.backend.fire(escape, down: true)
        #expect(fired == 1)
        #expect(!rig.backend.registered.values.contains(escape))
        _ = token
    }

    @Test func permissionGrantedLaterInstallsTheTap() async throws {
        let rig = Rig()
        rig.trusted = false
        let token = rig.service.subscribe(.hold(.function)) { _ in }
        #expect(rig.taps.isEmpty)
        rig.trusted = true
        for _ in 0..<100 where rig.taps.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(rig.taps.count == 1)
        #expect(rig.service.status.tap == .running)
        #expect(rig.service.status.permission == .granted)
        _ = token
    }

    @Test func tapDisabledIsCountedAndCancelsHolds() async {
        let rig = Rig()
        var received: [GestureEvent] = []
        let token = rig.service.subscribe(.hold(.function)) { received.append($0) }
        rig.feed(KeyEvent(.flagsChanged, keyCode: 63, flags: .function, time: 0))
        rig.service.tapContext?.disabled(byTimeout: true)
        await settle { rig.service.status.tapDisabledCount == 1 }
        #expect(received == [.holdBegan, .holdCancelled])
        #expect(rig.service.status.tapDisabledCount == 1)
        _ = token
    }

    @Test func ownSyntheticEventsPassUntouched() throws {
        // Created, never posted. The event's source pid is this process and can't be changed.
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        let hub = GestureHub()
        hub.add(.nextEscape) { _ in }
        let (_, sink) = AsyncStream.makeStream(of: TapMessage.self)
        let own = TapContext(hub: hub, sink: sink)
        #expect(!own.receive(type: .keyDown, event: event))
        // Seen as another process's key: Escape is claimed...
        let foreign = TapContext(hub: hub, sink: sink, ownPID: -1)
        #expect(foreign.receive(type: .keyDown, event: event))
        // ...unless it carries Frog's marker (FrogPasteboard's ⌘V/⌘C).
        let marked = TapContext(hub: hub, sink: sink, ownPID: -1)
        event.setIntegerValueField(.eventSourceUserData, value: TapContext.frogEventMarker)
        #expect(!marked.receive(type: .keyDown, event: event))
    }

    @Test func switcherChordAndShiftCountAsTakenAndAppearInRegisteredShortcuts() throws {
        let rig = Rig()
        let cmdTab = KeyCombo(keyCode: KeyCode.tab, modifiers: .command)
        let shiftCmdTab = KeyCombo(keyCode: KeyCode.tab, modifiers: [.command, .shift])
        let token = rig.service.subscribe(.switcher(keyCode: KeyCode.tab, modifiers: .command),
                                          for: "window-switcher.switch") { _ in }
        #expect(rig.service.owner(of: cmdTab) == "window-switcher.switch")
        #expect(rig.service.owner(of: shiftCmdTab) == "window-switcher.switch")
        #expect(rig.service.validate(cmdTab, for: "other.action") == .takenByFrog("window-switcher.switch"))
        #expect(rig.service.validate(shiftCmdTab, for: "other.action") == .takenByFrog("window-switcher.switch"))
        #expect(throws: ShortcutError.takenByFrog("window-switcher.switch")) {
            _ = try rig.service.register(cmdTab, for: "other.action", onPress: {})
        }
        #expect(throws: ShortcutError.takenByFrog("window-switcher.switch")) {
            _ = try rig.service.register(shiftCmdTab, for: "other.action", onPress: {})
        }
        let listed = rig.service.registeredShortcuts()
        #expect(listed.contains { $0.combo == cmdTab && $0.action == "window-switcher.switch" })

        token.cancel()
        #expect(rig.service.owner(of: cmdTab) == nil)
        #expect(rig.service.owner(of: shiftCmdTab) == nil)
        #expect(rig.service.validate(cmdTab, for: "other.action") == nil)
        #expect(rig.service.validate(shiftCmdTab, for: "other.action") == nil)
        #expect(!rig.service.registeredShortcuts().contains { $0.action == "window-switcher.switch" })
    }

    @Test func suspendShortcutsPausesSwitcherGesturesWhileKeepingConflictOwnership() async {
        let rig = Rig()
        var events: [GestureEvent] = []
        let switcher = rig.service.subscribe(.switcher(keyCode: KeyCode.tab, modifiers: .command),
                                             for: "window-switcher.switch") { events.append($0) }
        let cmdTabDown = KeyEvent(.keyDown, keyCode: KeyCode.tab, flags: EventFlags(holding: .leftCommand), time: 1)
        let cmdTab = KeyCombo(keyCode: KeyCode.tab, modifiers: .command)

        // While suspended (recorder recording), ⌘Tab passes through untouched and does not trigger the switcher,
        // while validate/owner still recognize the switcher's chord for conflict checks.
        let outer = rig.service.suspendShortcuts()
        let inner = rig.service.suspendShortcuts()
        #expect(!rig.feed(cmdTabDown))
        #expect(rig.service.owner(of: cmdTab) == "window-switcher.switch")
        #expect(rig.service.validate(cmdTab, for: "other.action") == .takenByFrog("window-switcher.switch"))

        // Still paused until the outer suspension ends.
        inner.cancel()
        #expect(!rig.feed(cmdTabDown))

        // Resumed: ⌘Tab triggers the switcher again.
        outer.cancel()
        #expect(rig.feed(cmdTabDown))
        await settle { events == [.switcher(.began(backwards: false))] }
        #expect(events == [.switcher(.began(backwards: false))])
        switcher.cancel()
    }

    @Test func recorderContainerSuspendsSwitcherWhileFocusedAndResumesOnBlur() {
        let rig = Rig()
        let switcher = rig.service.subscribe(.switcher(keyCode: KeyCode.tab, modifiers: .command),
                                             for: "window-switcher.switch") { _ in }
        let field = NSView()
        let container = RecorderContainer(field: field, input: rig.service)
        let cmdTabDown = KeyEvent(.keyDown, keyCode: KeyCode.tab, flags: EventFlags(holding: .leftCommand), time: 1)

        container.focusChanged(field)
        #expect(container.isSuspended)
        #expect(!rig.feed(cmdTabDown), "Pressing ⌘Tab while recording must not trigger the switcher")

        container.focusChanged(NSView())
        #expect(!container.isSuspended)
        #expect(rig.feed(cmdTabDown), "Switcher works again once recording finishes")
        switcher.cancel()
    }

    @Test func tapDisabledWhenTapFailsToReenableTearsDownEnablesFallbackAndRetries() async throws {
        let rig = Rig()
        var escapeFired = 0
        let token = rig.service.subscribe(.nextEscape) { _ in escapeFired += 1 }
        #expect(rig.taps.count == 1)
        #expect(rig.service.status.tap == .running)

        // Simulate tap failing to re-enable (e.g. permission revoked or dead mach port).
        rig.taps[0].isEnabled = false
        rig.trusted = false
        rig.service.tapContext?.disabled(byTimeout: true)
        await settle { rig.service.status.tap == .unavailable }
        #expect(rig.taps[0].stopped)
        #expect(rig.service.status.tap == .unavailable)
        #expect(rig.service.status.permission == .missing)
        #expect(rig.service.tapContext == nil)
        // Escape fallback must be active while tap is down.
        let escape = KeyCombo(keyCode: KeyCode.escape, modifiers: [])
        #expect(rig.backend.registered.values.contains(escape))

        // Grant permission again: retry loop reinstalls a fresh tap.
        rig.trusted = true
        for _ in 0..<100 where rig.taps.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(rig.taps.count == 2)
        #expect(rig.service.status.tap == .running)
        #expect(rig.service.status.permission == .granted)
        _ = (token, escapeFired)
    }

    @Test func stopPortPreventsDisabledFromEmitting() async {
        let hub = GestureHub()
        hub.add(.hold(.function)) { _ in }
        let (stream, sink) = AsyncStream.makeStream(of: TapMessage.self)
        let context = TapContext(hub: hub, sink: sink)
        context.stopPort()
        context.disabled(byTimeout: true)
        sink.finish()
        var messages: [TapMessage] = []
        for await message in stream { messages.append(message) }
        #expect(messages.isEmpty)
    }

    @Test func suspendShortcutsCancelsActiveSwitcherSession() async {
        let rig = Rig()
        var events: [GestureEvent] = []
        let switcher = rig.service.subscribe(.switcher(keyCode: KeyCode.tab, modifiers: .command),
                                             for: "window-switcher.switch") { events.append($0) }
        let cmdTabDown = KeyEvent(.keyDown, keyCode: KeyCode.tab, flags: EventFlags(holding: .leftCommand), time: 1)
        let cmdUp = KeyEvent(.flagsChanged, keyCode: 55, flags: [], time: 2)
        #expect(rig.feed(cmdTabDown))
        let suspended = rig.service.suspendShortcuts()
        // Any subsequent tap event observes the snapshot change and emits .switcher(.cancel).
        _ = rig.feed(cmdUp)
        await settle { events.count == 2 }
        #expect(events == [.switcher(.began(backwards: false)), .switcher(.cancel)])
        suspended.cancel()
        switcher.cancel()
    }

    @Test func endSwitcherSessionSilentlyEndsHeldSession() async {
        let rig = Rig()
        var events: [GestureEvent] = []
        let switcher = rig.service.subscribe(.switcher(keyCode: KeyCode.tab, modifiers: .command),
                                             for: "window-switcher.switch") { events.append($0) }
        let cmdTabDown = KeyEvent(.keyDown, keyCode: KeyCode.tab, flags: EventFlags(holding: .leftCommand), time: 1)
        let cmdUp = KeyEvent(.flagsChanged, keyCode: 55, flags: [], time: 2)
        #expect(rig.feed(cmdTabDown))
        await settle { events == [.switcher(.began(backwards: false))] }

        // Panel dismissed by mouse click while Command is still held.
        rig.service.endSwitcherSession()
        // Releasing Command now must NOT emit .commit or .cancel.
        _ = rig.feed(cmdUp)
        await settle()
        #expect(events == [.switcher(.began(backwards: false))])

        // Starting another session still works.
        #expect(rig.feed(cmdTabDown))
        await settle { events.count == 2 }
        #expect(events == [.switcher(.began(backwards: false)), .switcher(.began(backwards: false))])
        switcher.cancel()
    }

    @Test func tapGestureClearsStaleSecureInputState() async {
        let rig = Rig()
        var count = 0
        let token = rig.service.subscribe(.hold(.rightOption)) { _ in count += 1 }
        rig.service.status.secureInput = SecureInputState(holderPID: 99, holderName: "1Password")
        #expect(!rig.service.status.gesturesWork)
        rig.feed(KeyEvent(.flagsChanged, keyCode: 61, flags: EventFlags(holding: .rightOption), time: 0))
        await settle { count == 1 }
        #expect(rig.service.status.secureInput == nil)
        #expect(rig.service.status.gesturesWork)
        token.cancel()
    }

    @Test func recorderContainerCleansUpObserversOnDeinit() {
        let rig = Rig()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        weak var weakContainer: RecorderContainer?
        autoreleasepool {
            let field = NSView()
            let container = RecorderContainer(field: field, input: rig.service)
            weakContainer = container
            window.contentView?.addSubview(container)
            container.removeFromSuperview()
        }
        #expect(weakContainer == nil)
        // Posting window notifications after deinit must not crash or touch deallocated observers.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }
}

@MainActor
@Suite("Fake input service")
struct FakeInputServiceTests {
    @Test func drivesFeatures() throws {
        let fake = FakeInputService()
        var presses = 0
        var escapes = 0
        let shortcut = try fake.register(commandK, for: "test.k", onPress: { presses += 1 })
        let escape = fake.subscribe(.nextEscape) { _ in escapes += 1 }
        #expect(fake.press(commandK))
        fake.send(.escape, to: .nextEscape)
        fake.send(.escape, to: .nextEscape)
        #expect(presses == 1)
        #expect(escapes == 1)
        #expect(!fake.isSubscribed(to: .nextEscape))
        shortcut.cancel()
        #expect(!fake.press(commandK))
        _ = escape
    }

    @Test func switcherChordsCountAsTakenAndPauseWhenSuspended() throws {
        let fake = FakeInputService()
        let cmdTab = KeyCombo(keyCode: KeyCode.tab, modifiers: .command)
        let shiftCmdTab = KeyCombo(keyCode: KeyCode.tab, modifiers: [.command, .shift])
        var received: [GestureEvent] = []
        let sub = fake.subscribe(.switcher(keyCode: KeyCode.tab, modifiers: .command),
                                 for: "window-switcher.switch") { received.append($0) }
        #expect(fake.owner(of: cmdTab) == "window-switcher.switch")
        #expect(fake.owner(of: shiftCmdTab) == "window-switcher.switch")
        #expect(fake.validate(cmdTab, for: "other") == .takenByFrog("window-switcher.switch"))
        #expect(fake.validate(shiftCmdTab, for: "other") == .takenByFrog("window-switcher.switch"))
        #expect(fake.registeredShortcuts().contains { $0.combo == cmdTab && $0.action == "window-switcher.switch" })

        let pause = fake.suspendShortcuts()
        fake.send(.switcher(.began(backwards: false)), to: .switcher(keyCode: KeyCode.tab, modifiers: .command))
        #expect(received.isEmpty)
        pause.cancel()
        fake.send(.switcher(.began(backwards: false)), to: .switcher(keyCode: KeyCode.tab, modifiers: .command))
        #expect(received == [.switcher(.began(backwards: false))])
        fake.endSwitcherSession()
        #expect(fake.endedSwitcherSessions == 1)
        sub.cancel()
    }
}
