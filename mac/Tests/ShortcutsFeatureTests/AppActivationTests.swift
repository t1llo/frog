import CoreGraphics
import Foundation
import FrogApps
import FrogCore
import FrogInput
import FrogWindows
import Synchronization
import Testing
@testable import ShortcutsFeature

@Suite("Application activation")
struct AppActivationTests {
    @Test func alreadyFrontmostUnhidesWithoutActivatingOrAX() async throws {
        var steps: [String] = []
        let ok = try await AppActivation.bringForward(
            unhide: { steps.append("unhide") },
            activate: { steps.append("activate"); return true },
            axFrontmost: { steps.append("ax"); return true },
            isFrontmost: { true },
            pause: { steps.append("pause") })
        #expect(ok)
        #expect(steps == ["unhide"])
    }

    @Test func activateBringingAppForwardSkipsAXFallback() async throws {
        var steps: [String] = []
        var front = false
        let ok = try await AppActivation.bringForward(
            unhide: { steps.append("unhide") },
            activate: { steps.append("activate"); front = true; return true },
            axFrontmost: { steps.append("ax"); return true },
            isFrontmost: { front },
            pause: { steps.append("pause") })
        #expect(ok)
        #expect(steps == ["unhide", "activate"])
    }

    @Test func fallsBackToAXFrontmostAndPollsUntilFrontmost() async throws {
        var steps: [String] = []
        var polls = 0
        let ok = try await AppActivation.bringForward(
            unhide: { steps.append("unhide") },
            activate: { steps.append("activate"); return true },
            axFrontmost: { steps.append("ax"); return true },
            isFrontmost: { polls >= 3 },
            pause: { polls += 1; steps.append("pause") })
        #expect(ok)
        #expect(steps == ["unhide", "activate", "ax", "pause", "pause", "pause"])
    }

    @Test func axFrontmostCanSucceedWhenActivateReturnsFalse() async throws {
        var front = false
        var axCalled = false
        let ok = try await AppActivation.bringForward(
            unhide: {},
            activate: { false },
            axFrontmost: { axCalled = true; front = true; return true },
            isFrontmost: { front },
            pause: {})
        #expect(ok)
        #expect(axCalled)
    }

    @Test func returnsFalseWhenBothActivateAndAXFail() async throws {
        var paused = 0
        let ok = try await AppActivation.bringForward(
            unhide: {},
            activate: { false },
            axFrontmost: { false },
            isFrontmost: { false },
            pause: { paused += 1 })
        #expect(!ok)
        #expect(paused == 0)
    }

    @Test func returnsFalseWhenAppNeverBecomesFrontmostWithinMaxPolls() async throws {
        var paused = 0
        let ok = try await AppActivation.bringForward(
            unhide: {},
            activate: { true },
            axFrontmost: { true },
            isFrontmost: { false },
            pause: { paused += 1 },
            maxPolls: 4)
        #expect(!ok)
        #expect(paused == 4)
    }

    @Test func errorsFormatReadableMessages() {
        #expect(AppsError.notInstalled("com.example.App").errorDescription == "com.example.App isn't installed.")
        #expect(AppsError.didNotActivate("Safari").errorDescription?.contains("Safari") == true)
        #expect(AppsError.didNotActivate("Safari").errorDescription?.contains("Accessibility") == true)
    }
}

@MainActor
@Suite("Shortcut directory and window cycling integration")
struct WindowsIntegrationTests {
    @Test func inputShortcutDirectoryListsHotkeysSwitcherChordsAndLooksUpFeatureInfo() throws {
        let input = FakeInputService()
        let clipboard = FeatureInfo(id: "clipboard", name: "Clipboard history", symbol: "doc.on.clipboard",
                                    group: .keyboard, summary: "")
        let switcher = FeatureInfo(id: "window-switcher", name: "Window switcher", symbol: "macwindow.on.rectangle",
                                   group: .windows, summary: "")
        let directory = InputShortcutDirectory(input: input)
        #expect(directory.featureInfo("clipboard") == nil)

        let clipToken = try input.register(Keys.commandShiftV, for: "clipboard.open") {}
        let switcherToken = input.subscribe(.switcher(keyCode: 48, modifiers: .command),
                                            for: "window-switcher.switch") { _ in }
        let listed = directory.registeredShortcuts()
        #expect(listed.contains(RegisteredShortcut(combo: Keys.commandShiftV, action: "clipboard.open")))
        #expect(listed.contains(RegisteredShortcut(combo: KeyCombo(keyCode: 48, modifiers: .command),
                                                   action: "window-switcher.switch")))

        // Simulates AppDelegate wiring infoLookup after FeatureHost is built.
        let infos: [FeatureID: FeatureInfo] = ["clipboard": clipboard, "window-switcher": switcher]
        directory.infoLookup = { infos[$0] }
        #expect(directory.featureInfo("clipboard")?.id == clipboard.id)
        #expect(directory.featureInfo("clipboard")?.name == clipboard.name)
        #expect(directory.featureInfo("window-switcher")?.id == switcher.id)
        #expect(directory.featureInfo("window-switcher")?.name == switcher.name)
        #expect(directory.featureInfo("unknown") == nil)

        clipToken.cancel()
        switcherToken.cancel()
        #expect(directory.registeredShortcuts().isEmpty)
    }

    @Test func recorderInputForwardsRegisteredShortcutsAndSubscriptions() throws {
        let base = FakeInputService()
        let recorder = RecorderInput(base)
        let hotkey = try base.register(Keys.commandShiftV, for: "clipboard.open") {}
        let switcher = recorder.subscribe(.switcher(keyCode: 48, modifiers: .command),
                                          for: "window-switcher.switch") { _ in }
        let listed = recorder.registeredShortcuts()
        #expect(listed.count == 2)
        #expect(listed.contains { $0.combo == Keys.commandShiftV && $0.action == "clipboard.open" })
        #expect(listed.contains { $0.combo == KeyCombo(keyCode: 48, modifiers: .command) && $0.action == "window-switcher.switch" })
        #expect(recorder.owner(of: Keys.commandShiftV) == "clipboard.open")
        #expect(recorder.owner(of: KeyCombo(keyCode: 48, modifiers: [.command, .shift])) == "window-switcher.switch")
        hotkey.cancel()
        switcher.cancel()
    }

    @Test func lazyWindowCyclingAcquiresLeaseCyclesNonMinimizedWindowsAndReleasesIdle() async {
        let w1 = WindowInfo(id: WindowID(rawValue: 1), pid: 42, appName: "Safari", title: "One")
        let w2 = WindowInfo(id: WindowID(rawValue: 2), pid: 42, appName: "Safari", title: "Two")
        let minimized = WindowInfo(id: WindowID(rawValue: 3), pid: 42, appName: "Safari", title: "Min", isMinimized: true)
        let other = WindowInfo(id: WindowID(rawValue: 4), pid: 99, appName: "Notes", title: "Note")
        let service = ScriptedCyclingWindowService(windows: [w1, w2, minimized, other], focused: w1.id)
        let idle = IdleWindowLease(windows: service, idleTimeout: .milliseconds(60))

        // No lease acquired until first use.
        #expect(service.starts == 0)
        #expect(!(await idle.isLeased))

        let focusedFirst = await idle.withLease {
            let snap = service.snapshot
            let ids = snap.windows.filter { $0.pid == 42 && !$0.isMinimized }.map(\.id)
            guard let next = AppWindowCycle.next(in: ids, focused: snap.focused) else { return false }
            return await service.focus(next)
        }
        #expect(focusedFirst)
        #expect(service.focused == [w2.id])
        #expect(service.starts == 1)
        #expect(service.stops == 0)

        // Second cycle reuses the active lease and cycles back to w1 (skipping minimized w3).
        let focusedSecond = await idle.withLease {
            let snap = service.snapshot
            let ids = snap.windows.filter { $0.pid == 42 && !$0.isMinimized }.map(\.id)
            guard let next = AppWindowCycle.next(in: ids, focused: snap.focused) else { return false }
            return await service.focus(next)
        }
        #expect(focusedSecond)
        #expect(service.focused == [w2.id, w1.id])
        #expect(service.starts == 1)

        // After idle timeout, the lease is released automatically.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while service.stops == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(service.stops == 1)
        #expect(!(await idle.isLeased))
    }
}

/// Ref-counted window service double that updates MRU order on `focus(_:)`.
private final class ScriptedCyclingWindowService: WindowService, @unchecked Sendable {
    private struct State {
        var snapshot: WindowListSnapshot
        var starts = 0
        var stops = 0
        var focused: [WindowID] = []
    }

    private final class Box: Sendable {
        let state: Mutex<State>
        init(_ initial: State) { state = Mutex(initial) }
    }

    private let box: Box
    private let lifecycle: WindowServiceLifecycle

    init(windows: [WindowInfo], focused: WindowID?) {
        let box = Box(State(snapshot: WindowListSnapshot(windows: windows, focused: focused, frontPID: 42, isReady: true)))
        self.box = box
        lifecycle = WindowServiceLifecycle(
            onStart: { box.state.withLock { $0.starts += 1 } },
            onStop: { box.state.withLock { $0.stops += 1 } })
    }

    var snapshot: WindowListSnapshot { box.state.withLock { $0.snapshot } }
    var starts: Int { box.state.withLock { $0.starts } }
    var stops: Int { box.state.withLock { $0.stops } }
    var focused: [WindowID] { box.state.withLock { $0.focused } }

    func updates() -> AsyncStream<WindowListSnapshot> { AsyncStream { $0.finish() } }
    func start() async { await lifecycle.acquire() }
    func stop() async { await lifecycle.release() }
    func lease() async -> WindowLease {
        await lifecycle.acquire()
        return WindowLease { [lifecycle] in await lifecycle.release() }
    }
    func refresh(ifOlderThan maxAge: Duration) async {}
    func focus(_ id: WindowID, isCurrent: @escaping @Sendable () -> Bool) async -> Bool {
        box.state.withLock { state in
            state.focused.append(id)
            if let index = state.snapshot.windows.firstIndex(where: { $0.id == id }) {
                let win = state.snapshot.windows.remove(at: index)
                state.snapshot.windows.insert(win, at: 0)
                state.snapshot.focused = id
            }
        }
        return true
    }
    func targetWindow() async -> WindowInfo? { nil }
    func perform(_ action: WindowAction, on id: WindowID?, displays: [DisplayInfo]?, options: WindowLayoutOptions,
                 from start: CGRect?) async throws(WindowError) {}
    func place(_ id: WindowID?, frame change: @escaping @Sendable (CGRect) -> CGRect) async throws(WindowError) -> CGRect { .zero }
    func setFrame(_ frame: CGRect, on id: WindowID?) async throws(WindowError) {}
    func forget(_ id: WindowID) async {}
    func preview(_ action: WindowAction, on id: WindowID?, options: WindowLayoutOptions) async -> CGRect? { nil }
    func lastMove(of id: WindowID) async -> WindowFrameHistory.Entry? { nil }
    func displays() async -> [DisplayInfo] { [] }
}
