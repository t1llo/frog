import CoreGraphics
import Testing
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
}
