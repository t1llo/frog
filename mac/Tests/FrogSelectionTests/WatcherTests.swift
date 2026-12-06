import ApplicationServices
import CoreGraphics
import Foundation
import FrogAccessibility
import Synchronization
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

    @Test func axSelectionEventSourceNeverUnwatchesApplicationElement() async throws {
        final class RecordingAXService: AccessibilityService, @unchecked Sendable {
            private struct State {
                var watched: [(AXElement, [AXNotification])] = []
                var unwatched: [AXElement] = []
                var initialFocused: AXElement?
            }
            private let state = Mutex(State())
            let eventStream: AsyncStream<AXEvent>
            let eventContinuation: AsyncStream<AXEvent>.Continuation

            init(initialFocused: AXElement?) {
                (eventStream, eventContinuation) = AsyncStream.makeStream(of: AXEvent.self)
                state.withLock { $0.initialFocused = initialFocused }
            }

            var isTrusted: Bool { true }
            var watchedElements: [AXElement] { state.withLock { $0.watched.map(\.0) } }
            var unwatchedElements: [AXElement] { state.withLock { $0.unwatched } }

            private let factory = LiveAccessibilityService()
            func application(_ pid: pid_t) -> AXElement { factory.application(pid) }
            func systemWide() -> AXElement { factory.systemWide() }
            func isUnresponsive(_ pid: pid_t) -> Bool { false }

            func read<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Value {
                if attribute.name == AXAttribute<AXElement>.focusedUIElement.name,
                   let focused = state.withLock({ $0.initialFocused }) as? Value {
                    return focused
                }
                throw .noValue(attribute.name)
            }
            func read<Parameter, Value>(_ attribute: AXParameterizedAttribute<Parameter, Value>, _ parameter: Parameter,
                                        of element: AXElement) async throws(AccessibilityError) -> Value { throw .unsupported(attribute.name) }
            func write<Value>(_ attribute: AXAttribute<Value>, _ value: Value, of element: AXElement) async throws(AccessibilityError) {}
            func isSettable<Value>(_ attribute: AXAttribute<Value>, of element: AXElement) async throws(AccessibilityError) -> Bool { false }
            func perform(_ action: AXAction, on element: AXElement) async throws(AccessibilityError) {}
            func frame(of window: AXElement) async throws(AccessibilityError) -> CGRect { .zero }
            func setFrame(_ frame: CGRect, of window: AXElement, resize: Bool) async throws(AccessibilityError) {}
            func windowInfo(of window: AXElement) async throws(AccessibilityError) -> AXWindowInfo { AXWindowInfo(element: window) }
            func windows(of pid: pid_t) async throws(AccessibilityError) -> AXWindowList { AXWindowList(windows: [], complete: true) }
            func windowNumber(of window: AXElement) async -> UInt32? { nil }
            func window(of pid: pid_t, number: UInt32) async throws(AccessibilityError) -> AXElement? { nil }

            func observe(pid: pid_t) async throws(AccessibilityError) -> AXObservation {
                AXObservation(id: 1, pid: pid, events: eventStream)
            }
            func watch(_ element: AXElement, for notifications: [AXNotification], in observation: AXObservation) async throws(AccessibilityError) {
                state.withLock { $0.watched.append((element, notifications)) }
            }
            func unwatch(_ element: AXElement, in observation: AXObservation) async {
                state.withLock { $0.unwatched.append(element) }
            }
            func cancel(_ observation: AXObservation) async { eventContinuation.finish() }
            func resetAccessibilityMode(pid: pid_t) async {}
        }

        let pid: pid_t = 4242
        let factory = LiveAccessibilityService()
        let appElement = factory.application(pid)
        let childElement = factory.systemWide() // distinct AXElement from appElement
        let axService = RecordingAXService(initialFocused: appElement)
        let (actStream, actContinuation) = AsyncStream.makeStream(of: pid_t?.self)
        let source = AXSelectionEventSource(accessibility: axService, initialFrontmostPID: { pid },
                                            activations: { (actStream, { actContinuation.finish() }) })
        let signals = source.signals()
        var iterator = signals.makeAsyncIterator()

        // Wait until appElement has been watched.
        for _ in 0..<2_000 where !axService.watchedElements.contains(appElement) {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(axService.watchedElements.contains(appElement))

        // Focus moves from app -> child -> app -> child: appElement must NEVER be unwatched.
        axService.eventContinuation.yield(AXEvent(notification: .focusedUIElementChanged, element: childElement, pid: pid))
        _ = await iterator.next()
        axService.eventContinuation.yield(AXEvent(notification: .focusedUIElementChanged, element: appElement, pid: pid))
        _ = await iterator.next()
        axService.eventContinuation.yield(AXEvent(notification: .focusedUIElementChanged, element: childElement, pid: pid))
        _ = await iterator.next()

        #expect(!axService.unwatchedElements.contains(appElement), "Application element must never be unwatched")
        #expect(axService.unwatchedElements.contains(childElement), "Previous focused child element is unwatched when focus moves")
        actContinuation.finish()
    }
}

extension FakeEvents {
    func waitForSubscriber() async {
        for _ in 0..<2_000 where subscribers == 0 { try? await Task.sleep(for: .milliseconds(1)) }
    }
}
