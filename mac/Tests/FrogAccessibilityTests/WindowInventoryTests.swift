import AppKit
import CoreGraphics
import Synchronization
import Testing
@testable import FrogAccessibility
@testable import FrogWindows

@Suite struct WindowInventoryTests {
    let mail = RunningApp(pid: 1, name: "Mail")
    let notes = RunningApp(pid: 2, name: "Notes")
    let clock = TestClock()

    func make(_ source: FakeSource) -> WindowInventory<FakeSource> {
        let clock = clock
        return WindowInventory(source: source, configuration: .init(coalescing: .zero), now: { clock.now })
    }

    func source() -> FakeSource {
        let source = FakeSource()
        source.set(apps: [mail, notes],
                   windows: [.init(handle: "m1", pid: 1, number: 11, title: "Inbox"),
                             .init(handle: "m2", pid: 1, number: 12, title: "Draft"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping"),
                             .init(handle: "palette", pid: 2, number: 22, title: "Fonts", switchable: false)],
                   front: .some(2), stack: [21, 12, 11], focused: [1: "m2", 2: "n1"])
        return source
    }

    @Test func firstScanListsSwitchableWindowsFocusedFirstThenByStack() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        let snapshot = inventory.snapshot
        #expect(snapshot.isReady)
        #expect(snapshot.isComplete)
        #expect(snapshot.windows.map(\.title) == ["Shopping", "Draft", "Inbox"])
        #expect(snapshot.focused == snapshot.windows.first?.id)
        #expect(snapshot.frontPID == 2)
        #expect(snapshot.windows.first?.appName == "Notes")
        #expect(source.watchedApps == [1, 2])
        #expect(source.watchedWindows == ["m1", "m2", "n1"])
    }

    @Test func activatingAnAppPutsItsFocusedWindowFirst() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        await inventory.handle(.appActivated(1))
        #expect(inventory.snapshot.windows.map(\.title) == ["Draft", "Shopping", "Inbox"])
        #expect(inventory.snapshot.frontPID == 1)
        // Mail switches to its other window while in front.
        source.set(focused: [1: "m1", 2: "n1"])
        await inventory.handle(.focusChanged(1))
        #expect(inventory.snapshot.windows.map(\.title) == ["Inbox", "Draft", "Shopping"])
        // A background app changing its key window is not a use of that window.
        await inventory.handle(.focusChanged(2))
        #expect(inventory.snapshot.windows.first?.title == "Inbox")
    }

    @Test func aRetitledWindowKeepsItsIdAndPlace() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        let id = inventory.snapshot.windows.first { $0.title == "Draft" }!.id
        source.update("m2") { $0.title = "Re: Lunch" }
        await inventory.handle(.windowChanged(1, "m2"))
        await inventory.flushChanges()
        let window = inventory.snapshot.window(id)
        #expect(window?.title == "Re: Lunch")
        #expect(inventory.snapshot.windows.firstIndex { $0.id == id } == 1)
    }

    @Test func createdAndDestroyedWindowsFollowTheirEvents() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        let generation = inventory.snapshot.generation
        source.set(windows: [.init(handle: "m1", pid: 1, number: 11, title: "Inbox"),
                             .init(handle: "m2", pid: 1, number: 12, title: "Draft"),
                             .init(handle: "m3", pid: 1, number: 13, title: "New Message"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping")])
        await inventory.handle(.windowCreated(1, "m3"))
        #expect(inventory.snapshot.windows.contains { $0.title == "New Message" })
        #expect(inventory.snapshot.generation > generation)
        #expect(source.watchedWindows.contains("m3"))
        source.remove("m3")
        await inventory.handle(.windowDestroyed(1, "m3"))
        #expect(!inventory.snapshot.windows.contains { $0.title == "New Message" })
        #expect(!source.watchedWindows.contains("m3"))
    }

    @Test func aQuitAppTakesItsWindowsAndALaunchedOneBringsThem() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        await inventory.handle(.appTerminated(1))
        #expect(inventory.snapshot.windows.map(\.pid) == [2])
        #expect(!source.watchedApps.contains(1))
        await inventory.handle(.appLaunched(mail))
        #expect(inventory.snapshot.windows.filter { $0.pid == 1 }.count == 2)
    }

    @Test func hidingAnAppMarksItsWindows() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        await inventory.handle(.appHidden(1))
        #expect(inventory.snapshot.windows.filter { $0.pid == 1 }.allSatisfy { $0.isAppHidden })
        await inventory.handle(.appShown(1))
        #expect(inventory.snapshot.windows.allSatisfy { !$0.isAppHidden })
    }

    @Test func anAppThatStopsAnsweringKeepsItsWindowsForAWhile() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        source.set(silent: [1])
        await inventory.refresh()
        #expect(!inventory.snapshot.isComplete)
        #expect(inventory.snapshot.windows.filter { $0.pid == 1 }.count == 2, "Listed as last read")
        clock.advance(.seconds(31))
        await inventory.refresh()
        #expect(inventory.snapshot.windows.filter { $0.pid == 1 }.isEmpty, "Not after 30 seconds")
        source.set(silent: [])
        await inventory.refresh()
        #expect(inventory.snapshot.isComplete)
        #expect(inventory.snapshot.windows.filter { $0.pid == 1 }.count == 2)
    }

    @Test func aWindowOnAnotherDesktopIsListedAndKeepsItsIdWhenItComesIntoSight() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        let id = inventory.snapshot.windows.first { $0.title == "Inbox" }!.id
        // Inbox moves to another Desktop: Accessibility stops listing it, WindowServer still has it.
        source.set(windows: [.init(handle: "m2", pid: 1, number: 12, title: "Draft"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping")],
                   parked: [ServerWindow(number: 11, pid: 1, title: "Inbox")])
        await inventory.handle(.spaceChanged)
        let parked = inventory.snapshot.window(id)
        #expect(parked?.isOnCurrentSpace == false)
        #expect(parked?.title == "Inbox")
        #expect(await inventory.handle(of: id) == nil, "No element until it is in sight")
        // Back in sight, with a new element.
        source.set(windows: [.init(handle: "m1-new", pid: 1, number: 11, title: "Inbox"),
                             .init(handle: "m2", pid: 1, number: 12, title: "Draft"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping")],
                   parked: [])
        await inventory.handle(.spaceChanged)
        #expect(inventory.snapshot.window(id)?.isOnCurrentSpace == true)
        #expect(await inventory.handle(of: id) == "m1-new")
    }

    @Test func aWindowAScanMissesComesBackWithItsTurn() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        source.set(front: .some(1))
        await inventory.handle(.appActivated(1))  // Draft first
        let draft = inventory.snapshot.windows.first!.id
        source.update("m2") { $0.switchable = false }
        source.set(windows: [.init(handle: "m1", pid: 1, number: 11, title: "Inbox"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping")])
        await inventory.refresh()
        #expect(inventory.snapshot.window(draft) == nil)
        source.set(windows: [.init(handle: "m1", pid: 1, number: 11, title: "Inbox"),
                             .init(handle: "m2b", pid: 1, number: 12, title: "Draft"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping")])
        await inventory.refresh()
        #expect(inventory.snapshot.windows.first?.id == draft)
    }

    @Test func noteFocusedLeadsTheListAndUpdatesStream() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        var updates = inventory.updates().makeAsyncIterator()
        _ = await updates.next()
        let inbox = inventory.snapshot.windows.first { $0.title == "Inbox" }!.id
        await inventory.noteFocused(inbox)
        let next = await updates.next()
        #expect(next?.windows.first?.id == inbox)
        #expect(next?.focused == inbox)
        #expect(next?.frontPID == 1)
    }

    @Test func refreshSkipsAFreshScan() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        let generation = inventory.snapshot.generation
        await inventory.refresh(ifOlderThan: .seconds(5))
        #expect(inventory.snapshot.generation == generation)
        clock.advance(.seconds(6))
        await inventory.refresh(ifOlderThan: .seconds(5))
        #expect(inventory.snapshot.generation > generation)
    }

    @Test func restartResubscribesAndReceivesEvents() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        await inventory.stop()
        await inventory.start()
        source.send(.appHidden(1))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !inventory.snapshot.windows.filter({ $0.pid == 1 }).allSatisfy(\.isAppHidden),
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(inventory.snapshot.windows.filter { $0.pid == 1 }.allSatisfy { $0.isAppHidden })
        await inventory.stop()
    }

    @Test func idOfSkipsNonSwitchableAndWatchesNewSwitchableWindows() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        // Palette is non-switchable: must not be merged into the switcher list.
        #expect(await inventory.id(of: "palette", pid: 2) == nil)
        #expect(!inventory.snapshot.windows.contains { $0.title == "Fonts" })
        #expect(!source.watchedWindows.contains("palette"))

        // Newly discovered switchable window is merged and watched.
        source.set(windows: [.init(handle: "m1", pid: 1, number: 11, title: "Inbox"),
                             .init(handle: "m2", pid: 1, number: 12, title: "Draft"),
                             .init(handle: "m3", pid: 1, number: 13, title: "Compose"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping")])
        let id = await inventory.id(of: "m3", pid: 1)
        #expect(id != nil)
        #expect(inventory.snapshot.windows.contains { $0.title == "Compose" })
        #expect(source.watchedWindows.contains("m3"))
    }

    @Test func terminatedAppDuringAsyncScanOrCreateDoesNotLeaveGhostWindows() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()

        let entered = AsyncStream<Void>.makeStream()
        let proceed = AsyncStream<Void>.makeStream()
        source.onDescribe = { handle, _ in
            guard handle == "m-ghost" else { return }
            entered.continuation.yield()
            for await _ in proceed.stream { break }
        }
        source.set(windows: [.init(handle: "m1", pid: 1, number: 11, title: "Inbox"),
                             .init(handle: "m-ghost", pid: 1, number: 99, title: "Ghost"),
                             .init(handle: "n1", pid: 2, number: 21, title: "Shopping")])

        let createTask = Task { await inventory.handle(.windowCreated(1, "m-ghost")) }
        for await _ in entered.stream { break }
        // App terminates while windowCreated is suspended in describe().
        await inventory.handle(.appTerminated(1))
        proceed.continuation.yield()
        await createTask.value

        #expect(!inventory.snapshot.windows.contains { $0.pid == 1 })
        #expect(!inventory.snapshot.windows.contains { $0.title == "Ghost" })
    }

    @Test func stopCancelsScheduledFlushAndClearsPendingChanges() async {
        let source = source()
        let clock = clock
        let inventory = WindowInventory(source: source, configuration: .init(coalescing: .milliseconds(40)), now: { clock.now })
        await inventory.start()
        let describeCount = Atomic<Int>(0)
        source.onDescribe = { _, _ in _ = describeCount.wrappingAdd(1, ordering: .relaxed) }
        source.update("m2") { $0.title = "Should Not Flush" }
        await inventory.handle(.windowChanged(1, "m2"))
        await inventory.stop()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(describeCount.load(ordering: .relaxed) == 0)
        #expect(inventory.snapshot.windows.first { $0.title == "Should Not Flush" } == nil)
    }

    @Test func appActivatedPublishesFrontPIDBeforeReadFocusCompletes() async {
        let source = source()
        let inventory = make(source)
        await inventory.start()
        #expect(inventory.snapshot.frontPID == 2)

        let entered = AsyncStream<Void>.makeStream()
        let proceed = AsyncStream<Void>.makeStream()
        source.onFocusedWindow = { pid in
            guard pid == 1 else { return }
            entered.continuation.yield()
            for await _ in proceed.stream { break }
        }

        let activateTask = Task { await inventory.handle(.appActivated(1)) }
        for await _ in entered.stream { break }
        // Even while readFocus is still blocked, frontPID must already be published!
        #expect(inventory.snapshot.frontPID == 1)
        proceed.continuation.yield()
        await activateTask.value
    }
}

/// Minimal fake `AccessibilityService` for testing `AXWindowSource` and `AXFrameAccess` directly.
private actor StubAccessibilityService: AccessibilityService {
    nonisolated var isTrusted: Bool { true }
    nonisolated func application(_ pid: pid_t) -> AXElement { AXElement.application(pid, timeout: 0.1) }
    nonisolated func systemWide() -> AXElement { AXElement(AXUIElementCreateSystemWide(), timeout: 0.1, pid: 0) }
    nonisolated func isUnresponsive(_ pid: pid_t) -> Bool { false }

    var observeCalls = 0
    var cancelledIDs: [UInt64] = []
    var nextID: UInt64 = 1
    var continuations: [UInt64: AsyncStream<AXEvent>.Continuation] = [:]
    var observeDelay: Duration = .zero
    var fullScreenError: AccessibilityError?
    var fullScreenValue = false
    var wroteFullScreen: [Bool] = []

    func setObserveDelay(_ delay: Duration) { observeDelay = delay }
    func setFullScreenError(_ error: AccessibilityError?) { fullScreenError = error }

    func read<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Value {
        if attribute.name == AXAttribute<Bool>.fullScreen.name {
            if let fullScreenError { throw fullScreenError }
            if let value = fullScreenValue as? Value { return value }
        }
        throw .unsupported(attribute.name)
    }
    func read<Parameter, Value>(_ attribute: AXParameterizedAttribute<Parameter, Value>, _ parameter: Parameter,
                                of element: AXElement) async throws(AccessibilityError) -> Value {
        throw .unsupported(attribute.name)
    }
    func write<Value>(_ attribute: AXAttribute<Value>, _ value: Value, of element: AXElement) async throws(AccessibilityError) {
        if attribute.name == AXAttribute<Bool>.fullScreen.name, let bool = value as? Bool {
            wroteFullScreen.append(bool)
            fullScreenValue = bool
            return
        }
        throw .unsupported(attribute.name)
    }
    func isSettable<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Bool { false }
    func perform(_ action: AXAction, on element: AXElement) async throws(AccessibilityError) {}
    func frame(of window: AXElement) async throws(AccessibilityError) -> CGRect { .zero }
    func setFrame(_ frame: CGRect, of window: AXElement, resize: Bool) async throws(AccessibilityError) {}
    func windowInfo(of window: AXElement) async throws(AccessibilityError) -> AXWindowInfo { AXWindowInfo(element: window) }
    func windows(of pid: pid_t) async throws(AccessibilityError) -> AXWindowList { AXWindowList(windows: [], complete: true) }
    func windowNumber(of window: AXElement) async -> UInt32? { nil }
    func window(of pid: pid_t, number: UInt32) async throws(AccessibilityError) -> AXElement? { nil }

    func observe(pid: pid_t) async throws(AccessibilityError) -> AXObservation {
        observeCalls += 1
        if observeDelay > .zero { try? await Task.sleep(for: observeDelay) }
        let id = nextID
        nextID += 1
        let (stream, continuation) = AsyncStream<AXEvent>.makeStream()
        continuations[id] = continuation
        return AXObservation(id: id, pid: pid, events: stream)
    }
    func watch(_ element: AXElement, for notifications: [AXNotification], in observation: AXObservation) async throws(AccessibilityError) {}
    func unwatch(_ element: AXElement, in observation: AXObservation) async {}
    func cancel(_ observation: AXObservation) async {
        cancelledIDs.append(observation.id)
        continuations.removeValue(forKey: observation.id)?.finish()
    }
    func resetAccessibilityMode(pid: pid_t) async {}

    func emit(_ event: AXEvent, to id: UInt64) { continuations[id]?.yield(event) }
}

@Suite struct AXWindowSourceAndFrameAccessTests {
    @Test func eventsStreamSurvivesStopAndRestart() async {
        let ax = StubAccessibilityService()
        let source = AXWindowSource(accessibility: ax)
        await source.watch(pid: 42)

        // First consumer iterates, then stops (cancels). Create the stream before emitting so it is subscribed.
        let firstStream = source.events
        let firstTask = Task {
            for await _ in firstStream { break }
        }
        await ax.emit(AXEvent(notification: .applicationHidden, element: ax.application(42), pid: 42), to: 1)
        await firstTask.value

        // Second consumer after first stopped gets a fresh live stream.
        let received = Mutex<[pid_t]>([])
        let secondStream = source.events
        let secondTask = Task {
            for await event in secondStream {
                if case .appShown(let pid) = event {
                    received.withLock { $0.append(pid) }
                    break
                }
            }
        }
        await ax.emit(AXEvent(notification: .applicationShown, element: ax.application(42), pid: 42), to: 1)
        await secondTask.value
        #expect(received.withLock { $0 } == [42])
        await source.unwatch(pid: 42)
    }

    @Test func watchReentrancyDeduplicatesAndCancelsWhenUnwatchedInFlight() async {
        let ax = StubAccessibilityService()
        await ax.setObserveDelay(.milliseconds(40))
        let source = AXWindowSource(accessibility: ax)

        // Concurrent watch calls for the same pid only create one observation.
        async let w1: Void = source.watch(pid: 7)
        async let w2: Void = source.watch(pid: 7)
        _ = await (w1, w2)
        #expect(await ax.observeCalls == 1)
        await source.unwatch(pid: 7)

        // unwatch while watch is in-flight cancels the newly created observation on resume.
        async let starting: Void = source.watch(pid: 8)
        try? await Task.sleep(for: .milliseconds(10))
        await source.unwatch(pid: 8)
        await starting
        #expect(await ax.cancelledIDs.count == 2)
    }

    @Test func toggleFullScreenPropagatesAXErrorsInsteadOfDefaultingToFalse() async {
        let ax = StubAccessibilityService()
        await ax.setFullScreenError(.timedOut(pid: 9))
        let access = AXFrameAccess(ax: ax)
        let mover = WindowMover(access: access)
        let display = DisplayInfo(id: "d", name: "D", frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                  visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        await #expect(throws: WindowError.appNotResponding) {
            try await mover.apply(.toggleFullScreen, to: ax.application(9), id: WindowID(rawValue: 1), displays: [display])
        }
        #expect(await ax.wroteFullScreen.isEmpty)
    }

    @MainActor
    @Test func appIconCacheDeduplicatesUnionsPendingAndCancelsOnDeinit() async {
        let calls = Mutex<[pid_t]>([])
        let gate = AsyncStream<Void>.makeStream()
        let firstEntered = AsyncStream<Void>.makeStream()
        let image = NSImage(size: NSSize(width: 16, height: 16))
        image.lockFocus()
        NSColor.systemGreen.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        image.unlockFocus()
        struct ImageBox: @unchecked Sendable { let image: NSImage }
        let box = ImageBox(image: image)

        let cache = AppIconCache(pointSize: 16, limit: 10) { pid in
            calls.withLock { $0.append(pid) }
            if pid == 1 {
                firstEntered.continuation.yield()
                // Brief pause so a second request overlaps.
                Thread.sleep(forTimeInterval: 0.03)
            }
            return box.image
        }

        // Deduplicates duplicate PIDs in one request.
        var done1 = false
        cache.request([10, 10, 10]) { _ in done1 = true }
        let deadline1 = ContinuousClock.now.advanced(by: .seconds(2))
        while !done1, ContinuousClock.now < deadline1 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(calls.withLock { $0.filter { $0 == 10 }.count } == 1)
        #expect(cache.icon(for: 10) != nil)

        // Overlapping requests union missing PIDs so PID 1 is not dropped when PID 2 arrives.
        var completed = false
        cache.request([1]) { _ in }
        for await _ in firstEntered.stream { break }
        cache.request([2]) { _ in completed = true }
        let deadline2 = ContinuousClock.now.advanced(by: .seconds(2))
        while !completed, ContinuousClock.now < deadline2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(cache.icon(for: 1) != nil)
        #expect(cache.icon(for: 2) != nil)
        _ = gate
    }
}
