import SwiftUI
import Testing
@testable import FrogCore

@MainActor
final class Probe: Feature {
    static let info = FeatureInfo(id: "probe", name: "Probe", symbol: "circle", group: .tools, summary: "Test")
    static var started = 0
    static var stopped = 0
    let context: FeatureContext
    init(context: FeatureContext) { self.context = context }
    func start() async {
        Self.started += 1
        context.actions.register([Action(id: "probe.go", title: "Go", symbol: "circle") { _ in }], owner: Self.info.id)
    }
    func stop() async { Self.stopped += 1 }
    func settingsView() -> AnyView { AnyView(EmptyView()) }
}

@MainActor
@Suite(.serialized)
struct FeatureHostTests {
    func host() -> (FeatureHost, ActionRegistry) {
        Probe.started = 0
        Probe.stopped = 0
        let actions = ActionRegistry()
        let host = FeatureHost(catalog: [Probe.self], services: Services(), actions: actions,
                               settings: SettingsStore(persistence: MemorySettingsPersistence()))
        return (host, actions)
    }

    @Test func startsEnabledFeaturesAndRegistersTheirActions() async {
        let (host, actions) = host()
        await host.startEnabled()
        #expect(Probe.started == 1)
        #expect(actions.action("probe.go") != nil)
        #expect(actions.owner(of: "probe.go") == "probe")
    }

    @Test func switchingOffStopsAndRemovesActions() async {
        let (host, actions) = host()
        await host.startEnabled()
        await host.setEnabled(false, "probe")
        #expect(Probe.stopped == 1)
        #expect(host.running["probe"] == nil)
        #expect(actions.actions.isEmpty)
        #expect(!host.isEnabled("probe"))
    }

    @Test func runningAnUnknownActionThrows() async {
        let (_, actions) = host()
        await #expect(throws: ActionError.unknown("nope")) { try await actions.run("nope", ActionInput(source: .test)) }
    }

    @Test func overlappingStartStopStartSerializesCleanlyAndKeepsActions() async {
        SlowProbe.log = []
        let actions = ActionRegistry()
        let host = FeatureHost(catalog: [SlowProbe.self], services: Services(), actions: actions,
                               settings: SettingsStore(persistence: MemorySettingsPersistence()))

        async let firstStart: Void = host.setEnabled(true, "slow-probe")
        try? await Task.sleep(for: .milliseconds(5))
        async let middleStop: Void = host.setEnabled(false, "slow-probe")
        try? await Task.sleep(for: .milliseconds(5))
        async let finalStart: Void = host.setEnabled(true, "slow-probe")
        _ = await (firstStart, middleStop, finalStart)

        #expect(SlowProbe.log == ["start-begin", "start-end", "stop-begin", "stop-end", "start-begin", "start-end"])
        #expect(host.running["slow-probe"] != nil)
        #expect(actions.action("slow-probe.go") != nil)
    }

    @Test func perfRecordsStayBoundedPerKey() {
        let key = "test.perf.bound.\(UUID().uuidString)"
        for i in 0..<(Perf.maxSamplesPerKey + 100) {
            Perf.record(key, milliseconds: Double(i))
        }
        let samples = Perf.durations(key)
        #expect(samples.count == Perf.maxSamplesPerKey)
        #expect(samples.first == 100)
        #expect(samples.last == Double(Perf.maxSamplesPerKey + 99))
    }
}

@MainActor
private final class SlowProbe: Feature {
    static let info = FeatureInfo(id: "slow-probe", name: "Slow", symbol: "circle", group: .tools, summary: "Slow",
                                  enabledByDefault: false)
    static var log: [String] = []
    let context: FeatureContext
    init(context: FeatureContext) { self.context = context }
    func start() async {
        Self.log.append("start-begin")
        try? await Task.sleep(for: .milliseconds(25))
        context.actions.register([Action(id: "slow-probe.go", title: "Go", symbol: "circle") { _ in }], owner: Self.info.id)
        Self.log.append("start-end")
    }
    func stop() async {
        Self.log.append("stop-begin")
        try? await Task.sleep(for: .milliseconds(25))
        Self.log.append("stop-end")
    }
    func settingsView() -> AnyView { AnyView(EmptyView()) }
}
