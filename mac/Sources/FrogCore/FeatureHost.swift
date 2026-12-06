public import Observation

/// Builds, starts and stops features as they are switched on and off. Only the composition root talks to it.
@MainActor
@Observable
public final class FeatureHost {
    public let catalog: [any Feature.Type]
    public private(set) var running: [FeatureID: any Feature] = [:]
    @ObservationIgnored private let services: Services
    @ObservationIgnored private let actions: ActionRegistry
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let log = Log(category: "features")
    @ObservationIgnored private var transitions: [FeatureID: Task<Void, Never>] = [:]

    public init(catalog: [any Feature.Type], services: Services, actions: ActionRegistry, settings: SettingsStore) {
        var seen = Set<FeatureID>()
        for type in catalog { precondition(seen.insert(type.info.id).inserted, "Feature \(type.info.id) is listed twice.") }
        self.catalog = catalog
        self.services = services
        self.actions = actions
        self.settings = settings
    }

    public func info(_ id: FeatureID) -> FeatureInfo? { catalog.first { $0.info.id == id }?.info }

    public func isEnabled(_ id: FeatureID) -> Bool {
        guard let info = info(id) else { return false }
        return settings.isEnabled(info)
    }

    /// Starts every feature that is switched on.
    public func startEnabled() async {
        for type in catalog where settings.isEnabled(type.info) {
            await start(type)
        }
    }

    public func setEnabled(_ on: Bool, _ id: FeatureID) async {
        settings.setEnabled(on, for: id)
        guard let type = catalog.first(where: { $0.info.id == id }) else { return }
        if on { await start(type) } else { await stop(id) }
    }

    public func stopAll() async {
        for id in Set(running.keys).union(transitions.keys) { await stop(id) }
    }

    private func enqueue(_ id: FeatureID, _ operation: @escaping @MainActor () async -> Void) async {
        let previous = transitions[id]
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        transitions[id] = task
        await task.value
        if transitions[id] == task { transitions[id] = nil }
    }

    private func start(_ type: any Feature.Type) async {
        let id = type.info.id
        await enqueue(id) {
            guard self.running[id] == nil else { return }
            let context = FeatureContext(id: id, services: self.services, actions: self.actions, settingsStore: self.settings)
            let feature = Perf.measureSync("construct \(id.rawValue)") { type.init(context: context) }
            self.running[id] = feature
            await Perf.measure("start \(id.rawValue)") { await feature.start() }
            self.log.info("Started \(id)")
        }
    }

    private func stop(_ id: FeatureID) async {
        await enqueue(id) {
            guard let feature = self.running.removeValue(forKey: id) else { return }
            await feature.stop()
            if self.running[id] == nil { self.actions.removeAll(owner: id) }
            self.log.info("Stopped \(id)")
        }
    }
}
