import AppKit
import Foundation
import FrogCore
import FrogInput
import FrogPasteboard
import FrogStorage
import Synchronization
import Testing
@testable import ClipboardFeature

/// A Mac to paste into, for the real `Paster`: the app in front is whatever the test says, activation is instant, and
/// every menu press and key event is recorded.
final class FakePasteSystem: PasteSystem, Sendable {
    struct State {
        var trusted = true
        var frontmost: PasteTarget?
        var menuPaste = true
        var menuPresses: [(Character, pid_t)] = []
        var activations: [pid_t] = []
        var frontmostQueries = 0
        var frontmostHook: (@Sendable () async -> Void)?
    }

    let state: Mutex<State>
    let ownPID: pid_t = 1

    init(frontmost: PasteTarget?) { state = Mutex(State(frontmost: frontmost)) }

    func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    func isTrusted() -> Bool { state.withLock { $0.trusted } }
    func frontmostApp() async -> PasteTarget? {
        let hook = state.withLock { state -> (@Sendable () async -> Void)? in
            state.frontmostQueries += 1
            return state.frontmostHook
        }
        if let hook { await hook() }
        return state.withLock { $0.frontmost }
    }
    func frontmostPID() async -> pid_t? { state.withLock { $0.frontmost?.pid } }
    func frontWindowID(pid: pid_t) -> UInt32? { state.withLock { $0.frontmost?.windowID } }
    func activate(pid: pid_t) async {
        state.withLock { state in
            state.activations.append(pid)
            if state.frontmost?.pid != pid { state.frontmost = PasteTarget(pid: pid, bundleID: "activated", windowID: nil) }
        }
    }
    func isSecureInputEnabled() -> Bool { false }
    func focusedFieldIsSecure(pid: pid_t) -> Bool? { nil }
    func pressMenuCommand(_ character: Character, pid: pid_t) -> Bool {
        state.withLock { state in
            guard state.menuPaste else { return false }
            state.menuPresses.append((character, pid))
            return true
        }
    }
    func modifiersHeld() -> Bool { false }
    func keyCode(for letter: Character, fallback: UInt16) async -> UInt16 { fallback }
    func traits(of target: PasteTarget) -> AppTraits { AppTraits() }

    var menuPastes: [pid_t] { state.withLock { $0.menuPresses.filter { $0.0 == "v" }.map(\.1) } }
}

final class RecordingPoster: KeyEventPoster {
    private let posted = Mutex<[KeyStroke]>([])
    func post(_ stroke: KeyStroke, route: KeyRoute, pid: pid_t) throws { posted.withLock { $0.append(stroke) } }
    var strokes: [KeyStroke] { posted.withLock { $0 } }
}

extension PasteTarget {
    static let chrome = PasteTarget(pid: 42, bundleID: "com.google.Chrome", name: "Chrome", windowID: 7)
    static let textEdit = PasteTarget(pid: 43, bundleID: "com.apple.TextEdit", name: "TextEdit", windowID: 8)
}

/// The real pasteboard service on an in-memory pasteboard: a watcher that ticks only when the test says, and a
/// paster that talks to `FakePasteSystem`.
final class TestPasteboard: Sendable {
    let access = InMemoryPasteboard()
    let watcher: PasteboardWatcher
    let system: FakePasteSystem
    let poster = RecordingPoster()
    let service: LivePasteboardService

    init(frontmost: PasteTarget? = .textEdit) {
        watcher = PasteboardWatcher(access: access, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        system = FakePasteSystem(frontmost: frontmost)
        let paster = Paster(system: system, poster: poster, sleep: { _ in try Task.checkCancellation() })
        service = LivePasteboardService(access: access, watcher: watcher,
                                        restorer: ClipboardRestorer(access: access, watcher: watcher, sleep: { _ in }),
                                        paster: paster)
    }

    /// Another app copying `text`, seen by the watcher.
    func copy(_ text: String, source: String? = nil, extra: [(String, Data)] = []) async {
        var pairs = extra
        if let source { pairs.append((PasteboardType.source, Data(source.utf8))) }
        access.copy(text: text, extra: pairs)
        await watcher.tick()
    }

    func copy(_ contents: PasteboardContents) async {
        access.copy(contents)
        await watcher.tick()
    }

    /// Waits until the feature's stream reached the watcher, so a tick is delivered.
    func waitForSubscriber(count: Int = 1) async throws {
        try await eventually { await self.watcher.subscriberCount == count }
    }
}

/// A feature wired to fakes: the real pasteboard service on memory, a fake keyboard, an in-memory database and a
/// panel that never reaches the screen.
@MainActor
final class Harness {
    let pasteboard: TestPasteboard
    let input = FakeInputService()
    let provider = StorageProvider.inMemory()
    let settingsStore = SettingsStore(persistence: MemorySettingsPersistence(), debounce: .milliseconds(1))
    let actions = ActionRegistry()
    let services = Services()
    var panels: [FakePanel] = []
    private(set) var feature: ClipboardFeature!

    init(frontmost: PasteTarget? = .textEdit) {
        pasteboard = TestPasteboard(frontmost: frontmost)
        services.register((any InputService).self, input)
        services.register((any PasteboardService).self, pasteboard.service)
        services.register(StorageProvider.self, provider)
        feature = makeFeature()
    }

    func makeFeature() -> ClipboardFeature {
        let context = FeatureContext(id: ClipboardFeature.info.id, services: services, actions: actions, settingsStore: settingsStore)
        return ClipboardFeature(context: context) { [unowned self] model, _ in
            let panel = FakePanel(system: pasteboard.system, model: model)
            panels.append(panel)
            return panel
        }
    }

    var model: ClipboardModel { feature.model }
    var panel: FakePanel? { panels.last }

    /// Starts the feature and waits until its history is open and watching.
    func start() async throws {
        await feature.start()
        try await eventually { self.feature.model.store != nil && self.feature.model.isLoaded }
        try await pasteboard.waitForSubscriber()
    }

    func store() async throws -> ClipboardStore { try #require(model.store) }

    func latestTexts() async throws -> [String] {
        try await store().latest().map(\.preview)
    }
}

/// Records what the feature does with its panel, and when: `targetCapturedBeforeShow` is whether the app in front
/// had been asked for before each show.
@MainActor
final class FakePanel: ClipboardPanelHosting {
    let system: FakePasteSystem
    private(set) var isShown = false
    private(set) var shows = 0
    private(set) var hides = 0
    private(set) var prewarms = 0
    private(set) var tornDown = false
    private(set) var queriesAtShow: [Int] = []

    weak var model: ClipboardModel?

    init(system: FakePasteSystem, model: ClipboardModel) { self.system = system; self.model = model }

    /// As the live panel does: the model hears of every show and hide.
    func show() {
        queriesAtShow.append(system.state.withLock { $0.frontmostQueries })
        isShown = true
        shows += 1
        model?.panelDidShow()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        hides += 1
        model?.panelDidHide()
    }

    func prewarm() { prewarms += 1 }
    func tearDown() { isShown = false; tornDown = true }
}

struct TimeoutError: Error, CustomStringConvertible {
    let description = "The condition did not become true in time"
}

/// Polls `condition` until it holds, failing after `seconds`.
@MainActor
func eventually(_ seconds: Double = 5, _ condition: @MainActor () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw TimeoutError()
}

/// A small real PNG, `width` by `height`.
func makePNG(width: Int, height: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    if let pixels = bitmap.bitmapData {
        for index in 0..<(bitmap.bytesPerRow * height) { pixels[index] = UInt8(truncatingIfNeeded: index &* 31) }
    }
    return bitmap.representation(using: .png, properties: [:])!
}
