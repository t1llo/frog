import Foundation

/// Keeps local models loaded for the unload delay after their last use, one timer per kind, so the speech model can
/// follow its own delay (up to 8 hours, or kept loaded). Work in progress holds its kind: no timer runs while it does.
/// The clock is injected so tests can move time.
actor ResidencyScheduler {
    typealias Unload = @Sendable ([ModelSpec.Kind]) async -> Void

    private let clock: any Clock<Duration>
    private let unload: Unload
    private var delays: [ModelSpec.Kind: Int]
    private var holds: [ModelSpec.Kind: Int] = [:]
    /// Kinds that may hold a loaded model: used since the last unload.
    private var resident: Set<ModelSpec.Kind> = []
    private var timers: [ModelSpec.Kind: Task<Void, Never>] = [:]

    init(clock: any Clock<Duration> = ContinuousClock(), languageDelay: Int = 120, speechDelay: Int = 120, unload: @escaping Unload) {
        self.clock = clock
        self.unload = unload
        delays = [.language: languageDelay, .speech: speechDelay]
    }

    /// Work on a model of `kind` starts: its timer stops until the work ends.
    func begin(_ kind: ModelSpec.Kind) {
        holds[kind, default: 0] += 1
        resident.insert(kind)
        timers.removeValue(forKey: kind)?.cancel()
    }

    /// The work ends: the unload delay starts once nothing else holds the kind.
    func end(_ kind: ModelSpec.Kind) {
        holds[kind] = max(0, (holds[kind] ?? 0) - 1)
        if holds[kind] == 0 { schedule(kind) }
    }

    /// Runs `work` holding `kind`.
    func holding<T: Sendable>(_ kind: ModelSpec.Kind, _ work: @Sendable () async throws -> T) async rethrows -> T {
        begin(kind)
        do {
            let result = try await work()
            end(kind)
            return result
        } catch {
            end(kind)
            throw error
        }
    }

    /// The delays changed in Models: idle kinds start over with the new delay.
    func setDelays(language: Int, speech: Int) {
        let new: [ModelSpec.Kind: Int] = [.language: language, .speech: speech]
        guard new != delays else { return }
        delays = new
        for kind in resident where (holds[kind] ?? 0) == 0 { schedule(kind) }
    }

    /// Unloads now (Unload in Models, a deleted model, memory pressure). Held kinds stay.
    func unloadNow(_ kinds: [ModelSpec.Kind] = ModelSpec.Kind.allCases) async {
        let idle = kinds.filter { (holds[$0] ?? 0) == 0 }
        guard !idle.isEmpty else { return }
        for kind in idle {
            timers.removeValue(forKey: kind)?.cancel()
            resident.remove(kind)
        }
        await unload(idle)
    }

    var pendingTimers: Set<ModelSpec.Kind> { Set(timers.keys) }
    var residentKinds: Set<ModelSpec.Kind> { resident }
    func isHeld(_ kind: ModelSpec.Kind) -> Bool { (holds[kind] ?? 0) > 0 }

    private func schedule(_ kind: ModelSpec.Kind) {
        timers.removeValue(forKey: kind)?.cancel()
        guard resident.contains(kind) else { return }
        let delay = delays[kind] ?? 120
        guard delay != ModelsSettings.keepLoaded else { return }
        let clock = clock
        timers[kind] = Task {
            do { try await clock.sleep(for: .seconds(max(0, delay))) } catch { return }
            self.expire(kind)
        }
    }

    private func expire(_ kind: ModelSpec.Kind) {
        guard !Task.isCancelled, (holds[kind] ?? 0) == 0, resident.contains(kind) else { return }
        timers[kind] = nil
        resident.remove(kind)
        let unload = unload
        Task { await unload([kind]) }
    }
}
