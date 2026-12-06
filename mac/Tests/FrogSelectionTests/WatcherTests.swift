import CoreGraphics
import Foundation
@testable import FrogSelection
import Testing

/// The watcher: debounced, only while subscribed, reported once, cleared when gone.
@Suite struct WatcherTests {
    let ax = FakeAX()
    let system = FakeSystem()
    let events = FakeEvents()
    let sleeper = ManualSleeper()

    func watcher(_ options: SelectionWatcher.Options = .init()) -> SelectionWatcher {
        let sleeper = sleeper
        return SelectionWatcher(events: events, reader: SelectionReader(ax: ax), ax: ax, system: system, options: options,
                                sleep: { try await sleeper.sleep($0) })
    }

    /// Lets the settle of the last signal run to its end.
    func settle(_ watcher: SelectionWatcher) async {
        await sleeper.waitFor(1)
        sleeper.advance()
        await watcher.pendingRead?.value
    }

    @Test func signalsInQuickSuccessionReadOnce() async throws {
        ax.focus(textField("Hello world", selected: "world"))
        let watcher = watcher()
        await watcher.receive(.selectionChanged(4242))
        await watcher.receive(.selectionChanged(4242))
        await watcher.receive(.selectionChanged(4242))
        await settle(watcher)
        #expect(await watcher.readCount == 1)
    }

    @Test func aGestureInProgressIsWaitedOut() async throws {
        ax.focus(textField("Hello world", selected: "world"))
        system.gestureAnswers = [true, true]
        let watcher = watcher()
        await watcher.receive(.selectionChanged(4242))
        await sleeper.waitFor(1); sleeper.advance()      // settle
        await sleeper.waitFor(1); sleeper.advance()      // mouse still down
        #expect(await watcher.readCount == 0)
        await sleeper.waitFor(1); sleeper.advance()      // mouse still down
        await watcher.pendingRead?.value
        #expect(await watcher.readCount == 1)
    }

    @Test func aSelectionIsReportedOnceAndClearedWhenGone() async throws {
        let field = ax.focus(textField("Hello world", selected: "world"))
        let watcher = watcher()
        let stream = watcher.changes()
        var iterator = stream.makeAsyncIterator()
        await events.waitForSubscriber()

        events.send(.selectionChanged(4242))
        await settle(watcher)
        let first = await iterator.next()
        #expect(first?.selection?.text == "world")

        // The same selection again (a focus change, say) is not reported twice.
        events.send(.selectionChanged(4242))
        await settle(watcher)
        // A caret: cleared.
        field.range = SelectionRange(location: 3, length: 0)
        events.send(.selectionChanged(4242))
        await settle(watcher)
        let second = await iterator.next()
        #expect(second?.selection == nil)
        #expect(await watcher.readCount == 3)

        // A new selection, then another app: cleared without reading.
        field.range = SelectionRange(location: 0, length: 5)
        events.send(.selectionChanged(4242))
        await settle(watcher)
        #expect(await iterator.next()?.selection?.text == "Hello")
        events.send(.appChanged(77))
        #expect(await iterator.next()?.selection == nil)
        #expect(await watcher.readCount == 4)
    }

    @Test func nothingIsReadForExcludedAppsSecureInputOrFrog() async throws {
        ax.focus(textField("Hello world", selected: "world"))
        system.front = SelectionApp(pid: 4242, bundleID: "com.1password.1password")
        let watcher = watcher()
        await watcher.receive(.selectionChanged(4242))
        await settle(watcher)
        system.front = SelectionApp(pid: 4242, bundleID: "com.example")
        system.secureInput = true
        await watcher.receive(.selectionChanged(4242))
        await settle(watcher)
        system.secureInput = false
        system.front = SelectionApp(pid: 1, bundleID: "xyz.beffa.frog")
        await watcher.receive(.selectionChanged(1))
        await settle(watcher)
        // A signal from an app that is no longer in front.
        system.front = SelectionApp(pid: 99, bundleID: "com.other")
        await watcher.receive(.selectionChanged(4242))
        await settle(watcher)
        #expect(await watcher.readCount == 0)
    }

    @Test func blankSelectionsAreNotOffered() {
        let app = SelectionApp(pid: 1, bundleID: nil)
        let blank = Selection(text: "  \n", app: app, method: .accessibility)
        #expect(WatchDecision.apply(.selection(blank), offered: nil).0 == nil)
        let word = Selection(text: "word", app: app, method: .accessibility)
        let (change, offered) = WatchDecision.apply(.selection(word), offered: nil)
        #expect(change?.selection?.text == "word")
        #expect(WatchDecision.apply(.selection(word), offered: offered).0 == nil)
        #expect(WatchDecision.apply(.secure, offered: offered).0 != nil)
        #expect(WatchDecision.apply(.secure, offered: nil).0 == nil)
        #expect(WatchDecision.isTooShort("a"))
        #expect(WatchDecision.isTooShort(" …! "))
        #expect(!WatchDecision.isTooShort("ok"))
    }

    @Test func watchingRunsOnlyWhileTheStreamIsIterated() async throws {
        let watcher = watcher()
        let task = Task {
            for await _ in watcher.changes() {}
        }
        await events.waitForSubscriber()
        #expect(events.subscribers == 1)
        task.cancel()
        for _ in 0..<1_000 where events.terminated == 0 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(events.terminated == 1)
    }
}

extension FakeEvents {
    func waitForSubscriber() async {
        for _ in 0..<2_000 where subscribers == 0 { try? await Task.sleep(for: .milliseconds(1)) }
    }
}
