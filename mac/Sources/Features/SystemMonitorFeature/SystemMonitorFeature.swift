public import FrogCore
public import SwiftUI
import FrogKit
import FrogMenuBar
import FrogSensors
import Observation

/// CPU, GPU, memory, storage and battery: a meter in the menu bar with the overview beneath it, and the overview with
/// its settings on the page. Readings are taken only while the meter or an overview is on screen.
@MainActor
public final class SystemMonitorFeature: Feature {
    public static let info = FeatureInfo(id: "system-monitor", name: "System monitor", symbol: "gauge.medium", group: .status,
                                         summary: "CPU, GPU, memory, storage and battery")

    static let menuBarItemAction: ActionID = "system-monitor.menu-bar-item"
    static let openAction: ActionID = "system-monitor.open"

    private let context: FeatureContext
    private let settings: SettingsBox<SystemMonitorSettings>
    private(set) var model: SystemMonitorModel?
    private(set) var item: MenuBarItem?
    private var observing: Task<Void, Never>?
    private var applied: SystemMonitorSettings?
    /// Tests turn this off, so no status item reaches the screen; the meter's readings still flow.
    var placesStatusItem = true
    /// Whether the meter is on: its status item is in the menu bar and its readings flow.
    private(set) var meterShown = false

    public init(context: FeatureContext) {
        self.context = context
        settings = context.settings(SystemMonitorSettings.self)
    }

    public func start() async {
        guard model == nil else { return }
        let model = SystemMonitorModel(sensors: context.service((any SensorService).self), settings: settings)
        self.model = model
        context.actions.register(actions, owner: Self.info.id)
        apply(settings.value)
        let settings = settings
        observing = Task { [weak self] in
            for await value in Observations({ settings.value }) {
                guard !Task.isCancelled else { return }
                self?.apply(value)
            }
        }
    }

    public func stop() async {
        observing?.cancel()
        observing = nil
        hideItem()
        model?.stop()
        model = nil
        applied = nil
        context.actions.removeAll(owner: Self.info.id)
    }

    public func settingsView() -> AnyView {
        guard let model else { return AnyView(PlaceholderPage(info: Self.info)) }
        return AnyView(SystemMonitorPage(model: model, settings: settings))
    }

    /// Embedded telemetry cards for Frog's main menu bar `System` tab.
    public func menuTabContent(openPage: @escaping () -> Void, close: @escaping () -> Void) -> AnyView? {
        guard let model else { return nil }
        return AnyView(SystemMenuTabView(model: model, openPage: openPage, close: close))
    }

    /// Live status indicator for Frog's main menu bar footer while the `System` tab is active.
    public func menuTabStatus() -> AnyView? {
        guard let model else { return nil }
        return AnyView(LiveStatus(model: model))
    }

    private func apply(_ value: SystemMonitorSettings) {
        guard let model, value != applied else { return }
        applied = value
        if value.menuBarItem { showItem() } else { hideItem() }
        model.settingsChanged()
    }

    private func showItem() {
        guard !meterShown, let model else { return }
        meterShown = true
        model.setLiveReadout(true)
        guard placesStatusItem else { return }
        let item = MenuBarItem(id: Self.info.id.rawValue) {
            MeterLabel(model: model)
        } popup: { [weak self] in
            MonitorPopup(model: model, openPage: { self?.context.showOwnPage() }, close: { self?.item?.closePopup() })
        }
        item.isVisible = true
        item.button?.toolTip = MonitorFormat.description(model.menuReading)
        self.item = item
        model.onMenuReadingChange = { [weak item] reading in
            let description = MonitorFormat.description(reading)
            if item?.button?.toolTip != description { item?.button?.toolTip = description }
        }
    }

    private func hideItem() {
        guard meterShown else { return }
        meterShown = false
        item?.closePopup()
        item?.isVisible = false
        item = nil
        model?.onMenuReadingChange = nil
        model?.setLiveReadout(false)
    }

    private var actions: [Action] {
        [
            Action(id: Self.menuBarItemAction, title: "Show System monitor in the menu bar",
                   keywords: ["status item", "meter", "cpu", "gpu", "memory"], symbol: "menubar.rectangle") { [weak self] _ in
                guard let self else { return }
                self.settings.value.menuBarItem.toggle()
            },
            Action(id: Self.openAction, title: "Open System monitor",
                   keywords: ["cpu", "gpu", "memory", "ram", "storage", "disk", "free space", "battery", "load"],
                   symbol: Self.info.symbol) { [weak self] _ in
                guard let self else { return }
                if let item = self.item {
                    item.openPopup()
                } else {
                    self.context.showOwnPage()
                }
            },
        ]
    }
}
