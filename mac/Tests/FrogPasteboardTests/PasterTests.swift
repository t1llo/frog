import Foundation
import Testing
@testable import FrogPasteboard

@Suite struct PasterTests {
    let log = EventLog()
    let system: FakePasteSystem
    let poster: RecordingPoster
    let sleep: TestSleep
    let paster: Paster

    init() {
        system = FakePasteSystem(log: log, frontmost: .chrome)
        poster = RecordingPoster(log: log)
        sleep = TestSleep(log: log)
        paster = Paster(system: system, poster: poster, sleep: sleep.function)
    }

    /// The regression of 06f0510: Chrome, Helium and Electron hide their fields from Accessibility. A paste must not
    /// need to see the field; it activates the app, lets focus leave the closed panel, and pastes.
    @Test func chromiumWithAHiddenFieldIsPastedInto() async throws {
        system.update { $0.focusedSecure = nil; $0.traits = AppTraits(builtOnChromium: true) }
        let report = try await paster.send("v", to: .chrome)
        #expect(report.family == .chromium)
        #expect(report.delivery == .key(.process))
        #expect(log.all == ["activate 42", "sleep 60ms", "no menu v", "key 9 down process 42", "sleep 5ms", "key 9 up process 42"])
        #expect(poster.strokes.allSatisfy { $0.command })
    }

    @Test func anElectronAppWithAHiddenFieldIsPastedIntoThroughItsMenu() async throws {
        let slack = PasteTarget(pid: 42, bundleID: "com.tinyspeck.slackmacgap", windowID: 7)
        system.update { $0.focusedSecure = nil; $0.menuPaste = true }
        let report = try await paster.send("v", to: slack)
        #expect(report.family == .electron)
        #expect(report.delivery == .menu)
        #expect(report.restoreDelay == PasteStrategy.for(.electron).restoreAfterMenu)
        #expect(poster.strokes.isEmpty)
        #expect(log.all.last == "menu v 42")
    }

    @Test func aTargetBehindAFrogPanelIsBroughtForwardAndAwaited() async throws {
        system.update { $0.frontmost = PasteTarget(pid: 1, bundleID: "xyz.beffa.frog"); $0.activationLag = 3 }
        _ = try await paster.send("v", to: .textEdit)
        let entries = log.all
        let activation = try #require(entries.firstIndex(of: "activate 43"))
        let keyDown = try #require(entries.firstIndex(of: "key 9 down process 43"))
        #expect(activation < keyDown)
        // Three 10 ms polls until it is frontmost, then the native settle.
        #expect(Array(entries[(activation + 1)...(activation + 4)]) == ["sleep 10ms", "sleep 10ms", "sleep 10ms", "sleep 30ms"])
    }

    @Test func aTargetThatNeverComesForwardIsNotPastedInto() async {
        system.update { $0.frontmost = PasteTarget(pid: 99, bundleID: "other"); $0.activationLag = nil }
        await #expect(throws: PasteError.activationFailed) { try await paster.send("v", to: .textEdit) }
        #expect(poster.strokes.isEmpty)
    }

    @Test func secureInputRefuses() async {
        system.update { $0.secureInput = true }
        await #expect(throws: PasteError.secureInput) { try await paster.send("v", to: .chrome) }
        #expect(poster.strokes.isEmpty)
    }

    @Test func aPasswordFieldRefuses() async {
        system.update { $0.focusedSecure = true; $0.menuPaste = true }
        await #expect(throws: PasteError.passwordField) { try await paster.send("v", to: .textEdit) }
        #expect(!log.all.contains { $0.hasPrefix("menu") })
    }

    @Test func anotherWindowInFrontRefuses() async {
        system.update { $0.windowID = 8 }
        await #expect(throws: PasteError.targetChanged) { try await paster.send("v", to: .chrome) }
        #expect(poster.strokes.isEmpty)
    }

    @Test func pastingIntoFrogItselfIsRefused() async {
        await #expect(throws: PasteError.noTarget) { try await paster.send("v", to: PasteTarget(pid: 1, bundleID: "frog")) }
    }

    @Test func withoutAccessibilityNothingIsPosted() async {
        system.update { $0.trusted = false }
        await #expect(throws: PasteError.notTrusted) { try await paster.send("v", to: .chrome) }
        #expect(log.all.isEmpty)
    }

    @Test func heldModifiersAreWaitedForFirst() async throws {
        system.update { $0.modifierChecksHeld = 2 }
        _ = try await paster.send("v", to: .chrome)
        #expect(Array(log.all.prefix(3)) == ["sleep 10ms", "sleep 10ms", "activate 42"])
    }

    @Test func modifiersHeldTooLongRefuse() async {
        system.update { $0.modifierChecksHeld = 1_000 }
        await #expect(throws: PasteError.modifiersHeld) { try await paster.send("v", to: .chrome) }
        #expect(!log.all.contains("activate 42"))
    }

    @Test func javaGetsSessionKeysAfterALongerSettle() async throws {
        let ide = PasteTarget(pid: 44, bundleID: "com.jetbrains.intellij", windowID: 7)
        system.update { $0.frontmost = ide; $0.menuPaste = true }
        let report = try await paster.send("v", to: ide)
        #expect(report.delivery == .key(.session))
        #expect(!log.all.contains { $0.contains("menu") }, "Java apps never get a menu press")
        #expect(log.all.contains("sleep 150ms"))
        #expect(poster.routes == [.session, .session])
    }

    @Test func theLayoutsKeyIsPosted() async throws {
        system.update { $0.keyCode = 47 }
        _ = try await paster.send("v", to: .chrome)
        #expect(poster.strokes.map(\.keyCode) == [47, 47])
        #expect(poster.strokes.map(\.keyDown) == [true, false])
    }

    @Test func withoutATargetTheAppInFrontGetsIt() async throws {
        let report = try await paster.send("v", to: nil)
        #expect(report.target.pid == 42)
    }
}
