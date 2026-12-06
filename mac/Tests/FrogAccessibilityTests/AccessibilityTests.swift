import ApplicationServices
import Foundation
import Testing
@testable import FrogAccessibility

@Suite struct ResponsivenessBreakerTests {
    let start = ContinuousClock.now

    @Test func closedUntilATimeout() {
        var breaker = ResponsivenessBreaker()
        #expect(!breaker.shouldSkip(42, at: start))
        breaker.recordTimeout(42, at: start)
        #expect(breaker.shouldSkip(42, at: start.advanced(by: .seconds(1))))
        #expect(!breaker.shouldSkip(7, at: start), "Other apps are not affected")
        #expect(breaker.skipped(at: start) == [42])
    }

    @Test func letsAProbeThroughAfterTheCooldown() {
        var breaker = ResponsivenessBreaker(policy: .init(cooldown: .seconds(2), maxCooldown: .seconds(30)))
        breaker.recordTimeout(42, at: start)
        #expect(!breaker.shouldSkip(42, at: start.advanced(by: .seconds(2))))
        #expect(breaker.isSuspect(42), "Still suspect until it answers")
        breaker.recordAnswer(42)
        #expect(!breaker.isSuspect(42))
    }

    @Test func doublesTheCooldownForEachTimeoutInARowUpToTheMaximum() {
        var breaker = ResponsivenessBreaker(policy: .init(cooldown: .seconds(2), maxCooldown: .seconds(10)))
        breaker.recordTimeout(1, at: start)                                // 2 s
        breaker.recordTimeout(1, at: start)                                // 4 s
        #expect(breaker.shouldSkip(1, at: start.advanced(by: .seconds(3))))
        #expect(!breaker.shouldSkip(1, at: start.advanced(by: .seconds(4))))
        breaker.recordTimeout(1, at: start)                                // 8 s
        breaker.recordTimeout(1, at: start)                                // 16 s, capped at 10
        #expect(breaker.shouldSkip(1, at: start.advanced(by: .seconds(9))))
        #expect(!breaker.shouldSkip(1, at: start.advanced(by: .seconds(10))))
    }

    @Test func anAnswerOrQuitResetsIt() {
        var breaker = ResponsivenessBreaker()
        breaker.recordTimeout(1, at: start)
        breaker.recordAnswer(1)
        #expect(!breaker.shouldSkip(1, at: start))
        breaker.recordTimeout(2, at: start)
        breaker.forget(2)
        #expect(!breaker.shouldSkip(2, at: start))
    }
}

@Suite struct AccessibilityErrorTests {
    @Test func mapsAXErrors() {
        #expect(AccessibilityError(.apiDisabled, name: "a", pid: 1) == .notTrusted)
        #expect(AccessibilityError(.cannotComplete, name: "a", pid: 1) == .timedOut(pid: 1))
        #expect(AccessibilityError(.invalidUIElement, name: "a", pid: 1) == .invalidElement)
        #expect(AccessibilityError(.attributeUnsupported, name: "AXTitle", pid: 1) == .unsupported("AXTitle"))
        #expect(AccessibilityError(.noValue, name: "AXTitle", pid: 1) == .noValue("AXTitle"))
        #expect(AccessibilityError(.illegalArgument, name: "a", pid: 1) == .failed("a", code: AXError.illegalArgument.rawValue))
        #expect(AccessibilityError.timedOut(pid: 1).isUnresponsive)
        #expect(AccessibilityError.unresponsive(pid: 1).isUnresponsive)
        #expect(AccessibilityError.noValue("x").isAbsent)
        #expect(!AccessibilityError.invalidElement.isAbsent)
    }
}

/// An actor on the Accessibility executor, to see where its work runs.
private actor OnAXThread {
    let executor: AXRunLoopExecutor
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
    init(executor: AXRunLoopExecutor) { self.executor = executor }
    var log: [Int] = []
    func where_() -> (main: Bool, onExecutor: Bool) { (Thread.isMainThread, executor.isCurrent) }
    func append(_ value: Int) { log.append(value) }
}

@Suite struct AXRunLoopExecutorTests {
    @Test func runsJobsOnItsOwnThreadNotTheMainThread() async {
        let actor = OnAXThread(executor: AXRunLoopExecutor(name: "test.ax"))
        let place = await actor.where_()
        #expect(!place.main)
        #expect(place.onExecutor)
    }

    @Test func runsJobsOneAtATimeInOrder() async {
        let actor = OnAXThread(executor: AXRunLoopExecutor(name: "test.ax.order"))
        for value in 0..<200 { await actor.append(value) }
        #expect(await actor.log == Array(0..<200))
    }

    @Test func liveServiceAnswersQuicklyForAnAppThatIsNotThere() async {
        // No real app or window is touched: pid 999 999 does not exist. Without Accessibility permission the call
        // reports that; with it, the element is invalid. Either way it returns at once.
        let service = LiveAccessibilityService(configuration: .init(timeout: 0.1))
        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            await #expect(throws: AccessibilityError.self) { try await service.read(.title, of: service.application(999_999)) }
        }
        #expect(elapsed < .seconds(1))
        #expect(service.application(999_999).pid == 999_999)
        #expect(service.application(5) == service.application(5))
        #expect(service.application(5) != service.application(6))
    }

    @Test func executorStopsItsThreadOnStopAndDeinit() async {
        let executor = AXRunLoopExecutor(name: "test.ax.stop")
        let actor = OnAXThread(executor: executor)
        _ = await actor.where_()
        #expect(!executor.isStopped)
        executor.stop()
        #expect(executor.isStopped)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !executor.isFinished, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(executor.isFinished)
    }

    @Test func pidZeroAndFastCannotCompleteNeverTripCircuitBreaker() async {
        var breaker = ResponsivenessBreaker()
        let now = ContinuousClock.now
        breaker.recordTimeout(0, at: now)
        #expect(!breaker.shouldSkip(0, at: now))
        #expect(!breaker.isSuspect(0))

        let service = LiveAccessibilityService(configuration: .init(timeout: 0.2))
        // PID 0 must never trip the breaker even with a long elapsed time.
        await service.note(.cannotComplete, pid: 0, name: "AXFocusedApplication", elapsed: .seconds(1))
        #expect(!service.isUnresponsive(0))

        // Fast .cannotComplete (< timeout * 0.5) must NOT trip the breaker.
        await service.note(.cannotComplete, pid: 123, name: "AXTitle", elapsed: .milliseconds(20))
        #expect(!service.isUnresponsive(123))

        // Slow .cannotComplete (>= timeout * 0.5) DOES trip the breaker.
        await service.note(.cannotComplete, pid: 123, name: "AXTitle", elapsed: .milliseconds(150))
        #expect(service.isUnresponsive(123))
    }
}

@Suite struct AXAttributeTests {
    @Test func decodesAndEncodesValues() throws {
        let point = try #require(AXAttribute<CGPoint>.position.encode?(CGPoint(x: 3, y: 4)))
        #expect(AXAttribute<CGPoint>.position.decode(point, 0.1) == CGPoint(x: 3, y: 4))
        let size = try #require(AXAttribute<CGSize>.size.encode?(CGSize(width: 5, height: 6)))
        #expect(AXAttribute<CGSize>.size.decode(size, 0.1) == CGSize(width: 5, height: 6))
        #expect(AXAttribute<CGSize>.size.decode(point, 0.1) == nil, "A point is not a size")
        #expect(AXAttribute<Bool>.minimized.decode(kCFBooleanTrue, 0.1) == true)
        #expect(AXAttribute<String>.title.decode("Inbox" as CFString, 0.1) == "Inbox")
        #expect(AXAttribute<String>.title.decode(NSNumber(value: 1), 0.1) == nil)
    }

    @Test func readsAFrameOnlyWhenItHasASize() {
        let position = AXAttribute<CGPoint>.position.encode?(CGPoint(x: 10, y: 20))
        let size = AXAttribute<CGSize>.size.encode?(CGSize(width: 300, height: 200))
        let empty = AXAttribute<CGSize>.size.encode?(.zero)
        #expect(LiveAccessibilityService.frame(position: position, size: size) == CGRect(x: 10, y: 20, width: 300, height: 200))
        #expect(LiveAccessibilityService.frame(position: position, size: empty) == nil)
        #expect(LiveAccessibilityService.frame(position: nil, size: size) == nil)
    }

    @Test func windowInfoKnowsStandardWindows() {
        let element = AXElement.application(1, timeout: 0.1)
        #expect(AXWindowInfo(element: element, role: "AXWindow", subrole: "AXStandardWindow").isStandardWindow)
        #expect(!AXWindowInfo(element: element, role: "AXWindow", subrole: "AXFloatingWindow").isStandardWindow)
        #expect(!AXWindowInfo(element: element, role: "AXSheet").isStandardWindow)
    }
}

@Suite struct ChromiumAccessibilityTests {
    @Test func recognizesChromiumAndVSCodeBundles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let chrome = root.appendingPathComponent("Chrome.app")
        try FileManager.default.createDirectory(
            at: chrome.appendingPathComponent("Contents/Frameworks/Chromium Framework.framework/Versions/Current/Helpers"),
            withIntermediateDirectories: true)
        let code = root.appendingPathComponent("Code.app")
        try FileManager.default.createDirectory(
            at: code.appendingPathComponent("Contents/Frameworks/Electron Framework.framework/Versions/Current/Helpers"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: code.appendingPathComponent("Contents/Resources/app"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: code.appendingPathComponent("Contents/Resources/app/product.json").path, contents: Data())
        let plain = root.appendingPathComponent("Notes.app")
        try FileManager.default.createDirectory(at: plain.appendingPathComponent("Contents"), withIntermediateDirectories: true)

        #expect(ChromiumAccessibility.isBuiltOnChromium(bundleURL: chrome))
        #expect(!ChromiumAccessibility.isBuiltOnChromium(bundleURL: plain))
        #expect(ChromiumAccessibility.isBuiltOnVSCode(bundleURL: code))
        #expect(ChromiumAccessibility.needsReset(bundleURL: chrome, bundleID: "com.google.Chrome"))
        #expect(!ChromiumAccessibility.needsReset(bundleURL: code, bundleID: "com.example.code"))
        #expect(!ChromiumAccessibility.needsReset(bundleURL: chrome, bundleID: "com.microsoft.VSCode"))
    }
}
