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
}
