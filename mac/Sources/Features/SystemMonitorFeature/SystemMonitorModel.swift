import Foundation
import FrogCore
import FrogSensors
import Observation

/// The places that show the overview. Each says for itself whether it is on screen, so one closing leaves the
/// others live.
enum MonitorPresenter: Hashable { case popup, page }

/// What System monitor shows, and the one subscription that feeds it. It samples only while something shows the
/// readings: the menu bar meter (CPU, GPU and memory) or an overview on screen (everything), at the chosen interval.
/// With nothing shown, nothing is read.
@MainActor
@Observable
final class SystemMonitorModel {
    /// The meter's reading, rounded to what its style can show. Nil while the meter is not sampling.
    private(set) var menuReading: MenuReading?
    /// The overview's newest full reading. Updated only while an overview is on screen.
    private(set) var snapshot = SensorSnapshot()
    /// The graph's samples, oldest first. Published only while an overview is on screen, so a meter sampling on its
    /// own never redraws a hidden overview.
    private(set) var history: [HistorySample] = []

    @ObservationIgnored let settings: SettingsBox<SystemMonitorSettings>
    @ObservationIgnored private let sensors: any SensorService
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var recorded = HistoryBuffer()
    @ObservationIgnored private var presenters: Set<MonitorPresenter> = []
    @ObservationIgnored private var liveReadout = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private(set) var request: SensorRequest?
    /// Told when the meter's reading changes, for the status item's tooltip.
    @ObservationIgnored var onMenuReadingChange: ((MenuReading?) -> Void)?

    /// What an overview reads; the network figure is cheap and storage is read at most every 30 s.
    static let overviewKinds: SensorKinds = [.cpu, .gpu, .memory, .storage, .network, .power]

    init(sensors: any SensorService, settings: SettingsBox<SystemMonitorSettings>,
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.sensors = sensors
        self.settings = settings
        self.now = now
    }

    var isPresented: Bool { !presenters.isEmpty }
    var isSampling: Bool { task != nil }

    func setPresented(_ shown: Bool, for presenter: MonitorPresenter) {
        let was = isPresented
        if shown { presenters.insert(presenter) } else { presenters.remove(presenter) }
        guard isPresented != was else { return }
        // Hiding publishes nothing: a view reports it while it is taken down.
        if isPresented { publishHistory() }
        resubscribe()
    }

    /// While the menu bar meter is on screen, its readings are taken with every overview closed too.
    func setLiveReadout(_ live: Bool) {
        guard liveReadout != live else { return }
        liveReadout = live
        if !live, menuReading != nil { setMenuReading(nil) }
        resubscribe()
    }

    /// The interval or the meter's style changed.
    func settingsChanged() {
        resubscribe()
        if let reading = menuReading {
            let style = settings.value.menuBarStyle
            let next = MenuReading(cpu: MenuReading.quantised(reading.cpu, style: style),
                                   gpu: MenuReading.quantised(reading.gpu, style: style),
                                   memory: MenuReading.quantised(reading.memory, style: style))
            if next != reading { setMenuReading(next) }
        }
    }

    /// Ends sampling and forgets everything shown.
    func stop() {
        presenters = []
        liveReadout = false
        cancel()
        recorded.removeAll()
        if !history.isEmpty { history = [] }
        if snapshot != SensorSnapshot() { snapshot = SensorSnapshot() }
        if menuReading != nil { setMenuReading(nil) }
    }

    /// What should be read now, or nil for nothing.
    var wantedRequest: SensorRequest? {
        let interval = settings.value.duration
        if isPresented { return SensorRequest(kinds: Self.overviewKinds, interval: interval) }
        if liveReadout { return SensorRequest(kinds: .load, interval: interval) }
        return nil
    }

    private func resubscribe() {
        let wanted = wantedRequest
        guard wanted != request else { return }
        let old = task
        request = wanted
        task = nil
        if let wanted {
            // The new subscription starts before the old one ends, so the shared sampler keeps its baselines.
            let stream = sensors.readings(wanted)
            task = Task { [weak self] in
                for await reading in stream {
                    guard !Task.isCancelled else { return }
                    self?.receive(reading)
                }
            }
        }
        old?.cancel()
    }

    private func cancel() {
        task?.cancel()
        task = nil
        request = nil
    }

    func receive(_ reading: SensorSnapshot) {
        if reading.kinds.contains(.cpu) {
            recorded.append(HistorySample(time: now(), cpu: reading.cpu.value, gpu: reading.gpu.value,
                                          memory: reading.memory?.fraction))
        }
        if liveReadout {
            let next = MenuReading(reading, style: settings.value.menuBarStyle)
            if next != menuReading { setMenuReading(next) }
        }
        guard isPresented else { return }
        publishHistory()
        // A reading taken only for the meter, still on its way as an overview opened, lacks the overview's parts.
        if reading.kinds.isSuperset(of: Self.overviewKinds), reading != snapshot { snapshot = reading }
    }

    private func publishHistory() {
        let samples = recorded.samples
        if samples != history { history = samples }
    }

    private func setMenuReading(_ reading: MenuReading?) {
        menuReading = reading
        onMenuReadingChange?(reading)
    }
}
