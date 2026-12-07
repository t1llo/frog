public import FrogCore
public import SwiftUI
import FrogKit
import FrogMenuBar
import FrogStorage
import Observation

/// Claude and Codex plan limits and token activity. It reads logs and limits only while something shows them: its
/// menu bar item, its popup or its page, and for a minute after, so a refresh that just began can finish.
@MainActor
public final class LLMUsageFeature: Feature {
    public static let info = FeatureInfo(id: "llm-usage", name: "LLM usage", symbol: "chart.bar.xaxis", group: .status,
                                         summary: "Claude and Codex limits at a glance")

    static let refreshAction: ActionID = "llm-usage.refresh"
    static let menuBarAction: ActionID = "llm-usage.menu-bar-item"
    /// How long reading goes on after the last surface closed.
    static let linger: Duration = .seconds(60)

    private let context: FeatureContext
    let settings: SettingsBox<LLMUsageSettings>
    /// Holds the model once the local state is read; the page shows a short wait until then.
    let host = LLMUsageHost()
    var model: LLMUsageModel? { host.model }
    private(set) var item: MenuBarItem?
    private let makeEnvironment: @MainActor (StorageProvider) -> LLMUsageEnvironment
    private let localPersistence: any UsageLocalPersistence
    /// Off in tests, which never put an item in the real menu bar.
    private let showsMenuBarItem: Bool
    private var startup: Task<Void, Never>?
    private var watchingSettings: Task<Void, Never>?
    private var lingering: Task<Void, Never>?
    private var running = false
    private var generation = 0
    /// Actions that are running and need readings meanwhile.
    private var holds = 0

    public convenience init(context: FeatureContext) {
        self.init(context: context, environment: { .live(storage: $0) }, local: UsageLocalFile.standard(), menuBarItem: true)
    }

    init(context: FeatureContext, environment: @escaping @MainActor (StorageProvider) -> LLMUsageEnvironment,
         local: any UsageLocalPersistence, menuBarItem: Bool) {
        self.context = context
        settings = context.settings(LLMUsageSettings.self)
        makeEnvironment = environment
        localPersistence = local
        showsMenuBarItem = menuBarItem
    }

    // MARK: Starting and stopping

    public func start() async {
        guard !running else { return }
        running = true
        generation += 1
        let generation = generation
        context.actions.register(actions(), owner: Self.info.id)
        let persistence = localPersistence
        let storage = context.service(StorageProvider.self)
        startup = Task { [weak self] in
            // A few kilobytes, read off the main actor; the stores are made once it is in.
            let state = await UsageLocalStore.load(persistence)
            guard let self, self.running, self.generation == generation, !Task.isCancelled else { return }
            self.attach(UsageLocalStore(persistence: persistence, state: state), storage: storage)
        }
    }

    private func attach(_ local: UsageLocalStore, storage: StorageProvider) {
        let model = LLMUsageModel(settings: settings, local: local, environment: makeEnvironment(storage))
        model.onPresentedChange = { [weak self] _ in self?.updateDemand() }
        host.model = model
        configureItem()
        updateDemand()
        watchingSettings = Task { [weak self, settings] in
            for await _ in Observations({ @MainActor in settings.value }) {
                guard !Task.isCancelled, let self else { return }
                self.model?.settingsChanged()
                self.configureItem()
                self.updateDemand()
            }
        }
    }

    /// Waits for initial local state loading and model attachment. Tests.
    func waitUntilReady() async { await startup?.value }

    public func stop() async {
        guard running else { return }
        running = false
        startup?.cancel(); startup = nil
        watchingSettings?.cancel(); watchingSettings = nil
        lingering?.cancel(); lingering = nil
        context.actions.removeAll(owner: Self.info.id)
        item?.isVisible = false
        item = nil
        holds = 0
        let stopped = host.model
        host.model = nil
        if let stopped {
            stopped.onPresentedChange = nil
            stopped.shutdown()
            await stopped.local.flush()
        }
    }

    public func settingsView() -> AnyView {
        AnyView(LLMUsageRoot(host: host))
    }

    /// Embedded Usage view for Frog's main menu bar `Usage` tab.
    public func menuTabContent(openPage: @escaping () -> Void, close: @escaping () -> Void) -> AnyView? {
        guard let model else { return nil }
        return AnyView(UsageMenuTabView(model: model, openPage: openPage, close: close))
    }

    /// Footer reading-age status for Frog's main menu bar `Usage` tab.
    public func menuTabStatus() -> AnyView? {
        guard let model else { return nil }
        return AnyView(UsagePopupStatus(model: model))
    }

    // MARK: Actions

    private func actions() -> [Action] {
        [
            Action(id: Self.refreshAction, title: "Refresh LLM usage", keywords: ["claude", "codex", "limits", "reload"],
                   symbol: "arrow.clockwise") { [weak self] _ in
                guard let self else { return }
                if self.model == nil { await self.startup?.value }
                guard let model = self.model else { return }
                // Reading starts now and lingers, so the refresh it asks for can finish.
                self.holds += 1
                self.updateDemand()
                model.refresh()
                self.holds -= 1
                self.updateDemand()
            },
            Action(id: Self.menuBarAction, title: "Show LLM usage in the menu bar", keywords: ["status item", "limits"],
                   symbol: "menubar.rectangle") { [weak self] _ in
                guard let self else { return }
                var next = self.settings.value
                next.menuBarItem.toggle()
                self.settings.value = next
                self.configureItem()
                self.updateDemand()
            },
        ]
    }

    // MARK: Reading only while shown

    private var needed: Bool { item != nil || model?.isPresented == true || holds > 0 }

    private func updateDemand() {
        guard running, let model else { return }
        if needed {
            lingering?.cancel(); lingering = nil
            model.setActive(true)
        } else if model.active, lingering == nil {
            lingering = Task { [weak self] in
                try? await Task.sleep(for: Self.linger)
                guard !Task.isCancelled, let self else { return }
                self.lingering = nil
                if !self.needed { self.model?.setActive(false) }
            }
        }
    }

    // MARK: The menu bar item

    private func configureItem() {
        guard running, showsMenuBarItem, settings.value.menuBarItem, let model else {
            item?.isVisible = false
            item = nil
            return
        }
        guard item == nil else { return }
        let item = MenuBarItem(id: Self.info.id.rawValue) {
            UsageMenuBarLabel(model: model)
        } popup: { [weak self] in
            UsagePopup(model: model, openPage: {
                self?.item?.closePopup()
                self?.context.showOwnPage()
            }, close: {
                self?.item?.closePopup()
            })
        }
        item.isVisible = true
        self.item = item
    }
}

/// Where the page finds the model, which is made once the feature's local state is read.
@MainActor
@Observable
final class LLMUsageHost {
    var model: LLMUsageModel?
}

private struct LLMUsageRoot: View {
    let host: LLMUsageHost
    var body: some View {
        if let model = host.model {
            UsagePage(model: model)
        } else {
            FrogPage {
                FrogPageHeader("LLM usage", subtitle: "Plan limits and token use of your coding tools")
                FrogLoadingNote("Reading LLM usage…")
            }
        }
    }
}
