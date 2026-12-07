import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ClipboardFeature
@testable import CommandBarFeature
@testable import FrogApp
import FrogApps
import FrogCore
import FrogInput
import FrogIntelligence
import FrogKit
import FrogMenuBar
import FrogPasteboard
import FrogPower
import FrogSensors
import FrogStorage
import FrogWindows
@testable import HiddenBarFeature
@testable import LLMUsageFeature
@testable import PhoneFeature
@testable import StayAwakeFeature
@testable import SystemMonitorFeature
@testable import WindowSwitcherFeature

// MARK: - Frozen fake services for deterministic UI captures

private final class FrozenSensors: SensorService, @unchecked Sendable {
    private let snapshots: [SensorSnapshot]
    init(_ snapshots: [SensorSnapshot]) { self.snapshots = snapshots }
    func readings(_ request: SensorRequest) -> AsyncStream<SensorSnapshot> {
        AsyncStream { continuation in
            for snap in self.snapshots { continuation.yield(snap) }
        }
    }
}

private final class FrozenSessionRecordStore: SessionRecordStore, @unchecked Sendable {
    func load() async -> SessionRecord? { nil }
    func save(_ record: SessionRecord?) {}
    func removeNow() {}
}

private final class FrozenPasteboard: PasteboardService, @unchecked Sendable {
    func changes() -> AsyncStream<PasteboardSnapshot> { AsyncStream { _ in } }
    func read() async -> PasteboardSnapshot? { nil }
    func readContents() async -> PasteboardContents { PasteboardContents() }
    func write(_ content: PasteboardContent, options: WriteOptions) async throws -> Int { 1 }
    func captureTarget() async -> PasteTarget? { nil }
    func paste(_ content: PasteboardContent, into target: PasteTarget?, options: PasteOptions) async throws -> PasteReport {
        throw PasteError.writeFailed
    }
    func sendCommand(_ letter: Character, to target: PasteTarget?) async throws -> PasteReport {
        throw PasteError.writeFailed
    }
}

private final class FrozenFileSearch: FileSearching, @unchecked Sendable {
    func search(_ text: String) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

private final class FrozenSystemCommands: SystemCommandPerforming, @unchecked Sendable {
    func perform(_ command: SystemCommand, frontApp: pid_t?) async throws {}
}

private final class FrozenUsageLocal: UsageLocalPersistence, @unchecked Sendable {
    func load() -> Data? { nil }
    func save(_ data: Data) {}
}

/// Captures every key Frog 2.0 UI surface in Light and Dark under frozen sample data when `FROG_UI_SHOTS` is set.
/// Plain `swift test` skips this suite completely and never opens windows.
@MainActor
struct UICaptureTests {
    nonisolated static let fixedNow: Date = {
        var comps = DateComponents(year: 2026, month: 12, day: 7, hour: 14, minute: 30, second: 0)
        comps.calendar = Calendar(identifier: .gregorian)
        return comps.date!
    }()

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FROG_UI_SHOTS"] != nil))
    func captureAllSurfaces() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FROG_UI_SHOTS"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Pin UsageClock so limits, reset labels and relative ages stay deterministic.
        let previousFixedNow = ProcessInfo.processInfo.environment["FROG_FIXED_NOW"]
        setenv("FROG_FIXED_NOW", "2026-12-07T14:30", 1)
        defer {
            if let previousFixedNow {
                setenv("FROG_FIXED_NOW", previousFixedNow, 1)
            } else {
                unsetenv("FROG_FIXED_NOW")
            }
        }

        // Pin FrogAppearance to minimal default so light & dark renders are clean and reproducible.
        FrogAppearance.shared.apply(Appearance())

        // Shared isolated stores & services for deterministic feature fixtures.
        let settingsStore = SettingsStore(persistence: MemorySettingsPersistence())
        let services = Services()
        let actions = ActionRegistry()
        let frozenStorage = StorageProvider.inMemory()
        services.register((any InputService).self, FakeInputService())
        services.register((any PasteboardService).self, FrozenPasteboard())
        services.register((any PowerService).self, FakePowerService())
        services.register(StorageProvider.self, frozenStorage)

        // Stay awake fixture
        let stayCtx = FeatureContext(id: StayAwakeFeature.info.id, services: services, actions: actions, settingsStore: settingsStore)
        let stayFeature = StayAwakeFeature(
            context: stayCtx,
            clock: StayAwakeClock(now: { Self.fixedNow }, sleep: { _ in try await Task.sleep(for: .seconds(999)) }),
            store: FrozenSessionRecordStore(),
            menuBarItem: { _ in NoopStayAwakePresence() }
        )
        stayFeature.update { $0.duration = .hour; $0.menuBarItem = true; $0.menuBarStyle = .ring }

        // System monitor fixture: 31 samples spaced 20s apart (<= HistoryBuffer.pause 30s) covering 10 full minutes.
        let cpuSeries: [Double] = [
            0.16, 0.18, 0.20, 0.19, 0.22, 0.21, 0.24, 0.27, 0.25, 0.23,
            0.28, 0.33, 0.38, 0.44, 0.41, 0.36, 0.31, 0.29, 0.34, 0.39,
            0.42, 0.37, 0.32, 0.28, 0.26, 0.29, 0.27, 0.25, 0.23, 0.22, 0.24,
        ]
        let gpuSeries: [Double] = [
            0.07, 0.08, 0.09, 0.08, 0.10, 0.09, 0.11, 0.13, 0.12, 0.10,
            0.14, 0.17, 0.21, 0.26, 0.23, 0.19, 0.15, 0.14, 0.18, 0.22,
            0.25, 0.20, 0.16, 0.13, 0.12, 0.14, 0.12, 0.11, 0.10, 0.10, 0.11,
        ]
        var snapshots: [SensorSnapshot] = []
        for (i, (c, g)) in zip(cpuSeries, gpuSeries).enumerated() {
            let t = Self.fixedNow.addingTimeInterval(Double(i - (cpuSeries.count - 1)) * 20)
            var snap = SensorSnapshot(
                kinds: SystemMonitorModel.overviewKinds, time: t,
                cpu: .value(c), gpu: .value(g),
                memory: MemoryReading(used: 10_620_000_000, total: 16_000_000_000)
            )
            snap.storage = StorageReading(available: 182_000_000_000, total: 494_000_000_000, availableDayAgo: 185_400_000_000)
            snap.network = NetworkReading(received: 120_000, sent: 18_000)
            snap.power = PowerReading(source: .battery, batteryPercent: 78, systemWatts: 11.2, batteryCelsius: 31)
            snapshots.append(snap)
        }
        let fakeSensors = FrozenSensors(snapshots)
        services.register((any SensorService).self, fakeSensors)
        let monitorSettings = settingsStore.box(for: SystemMonitorFeature.info.id, SystemMonitorSettings.self)
        var monitorTick = 0
        let monitorModel = SystemMonitorModel(sensors: fakeSensors, settings: monitorSettings, now: {
            let idx = min(monitorTick, cpuSeries.count - 1)
            monitorTick += 1
            return Self.fixedNow.addingTimeInterval(Double(idx - (cpuSeries.count - 1)) * 20)
        })
        monitorModel.setPresented(true, for: .popup)
        for _ in 0..<40 where monitorModel.history.count < cpuSeries.count {
            try await Task.sleep(for: .milliseconds(10))
        }
        defer { monitorModel.stop() }

        // LLM usage fixture: Max 20x plan, 66% Session, 42% Weekly, 7-day $14.42 / 2.78M tokens.
        let usageRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ui-capture-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: usageRoot) }
        try FileManager.default.createDirectory(at: usageRoot, withIntermediateDirectories: true)
        let usageLog = try await frozenStorage.usage()
        // Sums: costs = $14.42, total tokens = 2,780,000 (2.78M).
        let dailyFixtures: [(cost: Double, input: Int, output: Int, cacheWrite: Int, cacheRead: Int)] = [
            (1.18, 18_000, 6_000, 24_000, 182_000),
            (2.24, 34_000, 12_000, 44_000, 340_000),
            (0.96, 14_000, 5_000, 20_000, 146_000),
            (3.12, 48_000, 16_000, 62_000, 474_000),
            (2.68, 41_000, 14_000, 54_000, 408_000),
            (1.82, 28_000, 10_000, 36_000, 276_000),
            (2.42, 37_000, 13_000, 48_000, 370_000),
        ]
        let sampleRecords: [UsageRecord] = dailyFixtures.enumerated().map { idx, row in
            let day = Self.fixedNow.addingTimeInterval(Double(idx - (dailyFixtures.count - 1)) * 86_400 - 3_600)
            return UsageRecord(
                messageID: "sample-\(idx)",
                date: day,
                provider: Provider.claude.rawValue,
                source: Source.claudeCode.rawValue,
                model: "claude-sonnet-4-6",
                inputTokens: row.input,
                outputTokens: row.output,
                cacheWriteTokens: row.cacheWrite,
                cacheReadTokens: row.cacheRead,
                cost: row.cost
            )
        }
        try await usageLog.insert(sampleRecords)
        let usageSettings = settingsStore.box(for: LLMUsageFeature.info.id, LLMUsageSettings.self)
        usageSettings.value.provider = Provider.claude.rawValue
        usageSettings.value.range = "7d"
        var usageEnv = LLMUsageEnvironment.fixture(usageRoot, log: { try await frozenStorage.usage() })
        usageEnv.clock = { Self.fixedNow }
        var claudePolling = ClaudePollingState()
        claudePolling.selectIdentity(ClaudeAuth(
            token: "sample-token",
            source: .claudeCode,
            identity: "sample-identity",
            label: "Claude Code",
            plan: "Max 20\u{00D7}"
        ))
        claudePolling.succeeded(
            Usage(limits: [
                Limit(id: "five_hour", label: "Session", pct: 66, resetsAt: Self.fixedNow.addingTimeInterval(2 * 3600), window: 5 * 3600),
                Limit(id: "seven_day", label: "Weekly", pct: 42, resetsAt: Self.fixedNow.addingTimeInterval(3 * 86_400), window: 7 * 86_400),
            ]),
            at: Self.fixedNow.addingTimeInterval(-15 * 60)
        )
        var usageLocalState = UsageLocalState()
        usageLocalState.polling[ClaudePollingState.defaultsKey] = claudePolling
        let usageModel = LLMUsageModel(
            settings: usageSettings,
            local: UsageLocalStore(persistence: FrozenUsageLocal(), state: usageLocalState),
            environment: usageEnv
        )
        usageModel.tokens.start()
        usageModel.tokens.setShown(true)
        usageModel.tokens.refresh(forceLocal: true)
        for _ in 0..<80 where !usageModel.tokens.loaded {
            try await Task.sleep(for: .milliseconds(25))
        }
        defer { usageModel.shutdown() }

        // Phone fixture
        let phoneDir = FileManager.default.temporaryDirectory.appendingPathComponent("ui-capture-phone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: phoneDir) }
        let phoneStore = PhonePairingStore(fileURL: PhonePairingStore.defaultFile(in: phoneDir), secrets: InMemoryPhoneSecretStore())
        try phoneStore.save(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                            name: "OPPO Find X9 Pro",
                            secret: Data(repeating: 0x42, count: CompanionProtocol.secretLength),
                            at: Self.fixedNow.addingTimeInterval(-86_400))
        let phoneController = PhoneController(store: phoneStore, pasteboard: FrozenPasteboard(),
                                              downloads: phoneDir, macName: "MacBook Pro",
                                              startsTransports: false, postsNotifications: false)
        let phoneSettings = settingsStore.box(for: PhoneFeature.info.id, PhoneSettings.self)

        // 1. Main Frog tabbed menu bar hub across all 3 tabs (Frog, System, Usage)
        let menuContent = FrogStatusMenu.Content(
            stayAwakeRow: { AnyView(StayAwakeMenuRow(feature: stayFeature)) },
            commandBar: .init(shortcut: CommandBarSettings.defaultShortcut) {},
            clipboard: .init(shortcut: ClipboardSettings.defaultShortcut) {},
            phone: LiveFrogStatusMenu.phoneRowState(controller: phoneController) {},
            systemTab: .init(
                content: { AnyView(SystemMenuTabView(model: monitorModel, openPage: {}, close: {})) },
                status: { AnyView(LiveStatus(model: monitorModel)) }
            ),
            usageTab: .init(
                content: { AnyView(UsageMenuTabView(model: usageModel, openPage: {}, close: {})) },
                status: { AnyView(UsagePopupStatus(model: usageModel)) }
            )
        )
        let menuCaptures: [(String, FrogStatusMenu.Tab, CGSize)] = [
            ("menu-frog", .frog, CGSize(width: FrogStatusMenu.width + 48, height: 320)),
            ("menu-frog-system", .system, CGSize(width: FrogStatusMenu.width + 48, height: 590)),
            ("menu-frog-usage", .usage, CGSize(width: FrogStatusMenu.width + 48, height: 560)),
        ]
        for (name, tab, size) in menuCaptures {
            for dark in [false, true] {
                let view = FrogStatusMenu(content: menuContent, initialTab: tab)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(dark ? Color(white: 0.14) : Color(white: 0.90))
                try render(view, size: size, dark: dark,
                           to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }

        // 2. Menu bar items strip gallery (Frog, LLM usage, System monitor, Stay awake, Hidden bar)
        for dark in [false, true] {
            try render(
                MenuBarGalleryView(dark: dark, now: Self.fixedNow),
                size: CGSize(width: 780, height: 590),
                dark: dark,
                to: folder.appendingPathComponent("menubar-items-\(dark ? "dark" : "light").png")
            )
        }

        // 3. Individual standalone feature popups (all unified at 292 pt width)
        for dark in [false, true] {
            let popup = StayAwakePopup(feature: stayFeature, model: stayFeature.model, settings: stayFeature.settings)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(popup, size: CGSize(width: StayAwakePopup.width + 48, height: 380), dark: dark,
                       to: folder.appendingPathComponent("popup-stay-awake-\(dark ? "dark" : "light").png"))
        }

        for dark in [false, true] {
            let popup = MonitorPopup(model: monitorModel, openPage: {}, close: {})
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(popup, size: CGSize(width: MonitorPopup.width + 48, height: 610), dark: dark,
                       to: folder.appendingPathComponent("popup-system-monitor-\(dark ? "dark" : "light").png"))
        }

        for dark in [false, true] {
            let popup = UsagePopup(model: usageModel, openPage: {}, close: {})
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(popup, size: CGSize(width: UsagePopup.width + 48, height: 540), dark: dark,
                       to: folder.appendingPathComponent("popup-llm-usage-\(dark ? "dark" : "light").png"))
        }

        // 4. Settings window core & feature pages
        let (env, settingsModel) = makeModel(enabled: true)
        let windowRoutes: [(String, SettingsRoute, CGSize)] = [
            ("page-general", .general, SettingsRootView.defaultSize),
            ("page-general-min", .general, SettingsRootView.minimumSize),
            ("page-appearance", .appearance, SettingsRootView.defaultSize),
            ("page-models", .models, SettingsRootView.defaultSize),
        ]
        for (name, route, size) in windowRoutes {
            settingsModel.route = route
            for dark in [false, true] {
                try render(SettingsRootView(model: settingsModel), size: size, dark: dark,
                           to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }

        let featurePages: [(String, FeatureID, AnyView)] = [
            ("page-stay-awake", StayAwakeFeature.info.id, AnyView(StayAwakePage(feature: stayFeature, model: stayFeature.model, settings: stayFeature.settings, input: FakeInputService()))),
            ("page-phone", PhoneFeature.info.id, AnyView(PhonePage(phone: phoneController, settings: phoneSettings, setAutoSend: { _ in }))),
            ("page-system-monitor", SystemMonitorFeature.info.id, AnyView(SystemMonitorPage(model: monitorModel, settings: monitorSettings))),
            ("page-llm-usage", LLMUsageFeature.info.id, AnyView(UsagePage(model: usageModel))),
        ]
        for (name, id, pageView) in featurePages {
            settingsModel.route = .feature(id)
            for dark in [false, true] {
                let shell = FeaturePagePreviewShell(model: settingsModel, featureID: id, page: pageView)
                try render(shell, size: SettingsRootView.defaultSize, dark: dark,
                           to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }

        // 5. Floating panels: Command bar, Clipboard history, Window switcher
        let cbRegistry = ActionRegistry()
        cbRegistry.register([
            Action(id: "phone.send", title: "Send clipboard to phone", keywords: ["phone"], symbol: "iphone") { _ in },
        ], owner: PhoneFeature.info.id)
        cbRegistry.register([
            Action(id: "stay-awake.toggle", title: "Turn Stay awake on", keywords: ["awake"], symbol: "cup.and.saucer") { _ in },
        ], owner: StayAwakeFeature.info.id)
        cbRegistry.register([
            Action(id: "clipboard.open", title: "Clipboard", subtitle: "Search and paste what you copied",
                   keywords: ["clipboard", "history"], symbol: "doc.on.clipboard",
                   defaultShortcut: ClipboardSettings.defaultShortcut) { _ in },
        ], owner: ClipboardFeature.info.id)
        let sampleApps = [
            CatalogApp(path: Self.resolvedAppPath(bundleID: "net.imput.helium", fallback: "/Applications/Helium.app"),
                       bundleID: "net.imput.helium", name: "Helium"),
            CatalogApp(path: Self.resolvedAppPath(bundleID: "md.obsidian", fallback: "/Applications/Obsidian.app"),
                       bundleID: "md.obsidian", name: "Obsidian"),
            CatalogApp(path: Self.resolvedAppPath(bundleID: "com.apple.dt.Xcode", fallback: "/Applications/Xcode.app"),
                       bundleID: "com.apple.dt.Xcode", name: "Xcode"),
            CatalogApp(path: Self.resolvedAppPath(bundleID: "com.spotify.client", fallback: "/Applications/Spotify.app"),
                       bundleID: "com.spotify.client", name: "Spotify"),
        ]
        let cbSettings = settingsStore.box(for: CommandBarFeature.info.id, CommandBarSettings.self)
        let cbDeps = CommandBarDependencies(
            registry: cbRegistry,
            apps: AppCatalog(scan: { sampleApps }),
            settingsIndex: MacSettingsIndex(discover: { [] }),
            files: FrozenFileSearch(),
            system: FrozenSystemCommands(),
            openApp: { _ in },
            openURL: { _ in },
            openSetting: { _ in false },
            reveal: { _ in },
            copy: { _ in },
            existingFile: { _ in nil },
            now: { Self.fixedNow },
            waitForRelease: {},
            frontmostApp: { nil },
            legacyChoices: { nil },
            report: { _ in }
        )
        let cbModel = CommandBarModel(settings: cbSettings, dependencies: cbDeps)
        cbModel.warm()
        await cbModel.settled()
        cbModel.open()
        let cbIcons = CommandIconCache()
        await cbIcons.preload(cbModel.openingIconKeys)
        let cbField = CommandFieldHandle()
        for dark in [false, true] {
            let view = CommandBarView(model: cbModel, icons: cbIcons, field: cbField)
                .padding(24)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(view, size: CGSize(width: CommandBarView.size.width + 48, height: CommandBarView.size.height + 48),
                       dark: dark, to: folder.appendingPathComponent("panel-command-bar-\(dark ? "dark" : "light").png"))
        }

        // Clipboard history panel with 5 varied items (pinned link, code snippet, meeting note, email, sample image)
        let clipNow = Self.fixedNow
        let clipStore = try await frozenStorage.clipboard()
        let samplePNG = Self.makeSampleImagePNG()
        let pinnedResult = try await clipStore.record(ClipboardItem(
            kind: .link,
            text: "https://github.com/t1llo/frog/releases/tag/v2.0.1",
            source: ClipboardSource(bundleID: "net.imput.helium", name: "Helium"),
            date: clipNow.addingTimeInterval(-3600)
        ))
        if let id = pinnedResult.id {
            try await clipStore.setPinned(true, id: id)
        }
        _ = try await clipStore.record(ClipboardItem(
            kind: .text,
            text: "swift test -c release --disable-keychain",
            source: ClipboardSource(bundleID: "com.mitchellh.ghostty", name: "Ghostty"),
            date: clipNow.addingTimeInterval(-1200)
        ))
        _ = try await clipStore.record(ClipboardItem(
            kind: .text,
            text: "tillo@beffa.xyz",
            source: ClipboardSource(bundleID: "com.apple.mail", name: "Mail"),
            date: clipNow.addingTimeInterval(-600)
        ))
        if let samplePNG {
            _ = try await clipStore.record(ClipboardItem(
                kind: .image,
                text: "",
                payloads: [
                    ClipboardPayload(type: ClipboardPayload.png, data: samplePNG),
                    ClipboardPayload(type: ClipboardPayload.thumbnail, data: samplePNG),
                ],
                source: ClipboardSource(bundleID: "com.apple.screenshot.launcher", name: "Screenshot"),
                date: clipNow.addingTimeInterval(-300)
            ))
        }
        _ = try await clipStore.record(ClipboardItem(
            kind: .text,
            text: "Meeting notes: polish menu bar popup tabs and Stay awake controls before shipping.",
            source: ClipboardSource(bundleID: "md.obsidian", name: "Obsidian"),
            date: clipNow.addingTimeInterval(-120)
        ))
        let clipModel = ClipboardModel(pasteboard: FrozenPasteboard(), now: { Self.fixedNow })
        clipModel.attach(clipStore)
        try await Task.sleep(for: .milliseconds(100))
        await clipModel.prepareToOpen()
        clipModel.panelDidShow()
        try await Task.sleep(for: .milliseconds(80))
        let clipIcons = AppIconCache()
        await clipIcons.preload([
            "net.imput.helium",
            "com.mitchellh.ghostty",
            "com.apple.mail",
            "com.apple.screenshot.launcher",
            "md.obsidian",
        ])
        let clipField = ClipboardFieldHandle()
        for dark in [false, true] {
            let view = ClipboardPanelView(model: clipModel, icons: clipIcons, pointer: PointerGate(), field: clipField, close: {})
                .padding(24)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(view, size: CGSize(width: ClipboardPanelLayout.width + 48, height: ClipboardPanelLayout.height + 48),
                       dark: dark, to: folder.appendingPathComponent("panel-clipboard-\(dark ? "dark" : "light").png"))
        }
        clipModel.detach()

        // Window switcher panel with 5 sample windows
        let switcherModel = SwitcherModel()
        switcherModel.mode = .list
        switcherModel.rows = [
            SwitcherRow(id: WindowID(rawValue: 1), pid: 101, title: "Frog 2.0 Roadmap — GitHub", appName: "Helium"),
            SwitcherRow(id: WindowID(rawValue: 2), pid: 102, title: "Frog.xcodeproj — FrogStatusMenu.swift", appName: "Xcode"),
            SwitcherRow(id: WindowID(rawValue: 3), pid: 103, title: "Release Notes — Personal Vault", appName: "Obsidian"),
            SwitcherRow(id: WindowID(rawValue: 4), pid: 104, title: "zsh — ~/Documents/Personal/Repositories/frog", appName: "Ghostty", isOnOtherSpace: true),
            SwitcherRow(id: WindowID(rawValue: 5), pid: 105, title: "Downloads", appName: "Finder", isMinimized: true),
        ]
        switcherModel.selected = WindowID(rawValue: 2)
        let switcherBundles: [(pid_t, String)] = [
            (101, "net.imput.helium"),
            (102, "com.apple.dt.Xcode"),
            (103, "md.obsidian"),
            (104, "com.mitchellh.ghostty"),
            (105, "com.apple.finder"),
        ]
        var switcherIcons: [pid_t: NSImage] = [:]
        for (pid, bundleID) in switcherBundles {
            if let icon = Self.rasterizedAppIcon(bundleID: bundleID, pixels: 56, points: 28) {
                switcherIcons[pid] = icon
            }
        }
        switcherModel.icons = switcherIcons
        let switcherSize = SwitcherLayout.size(rowCount: switcherModel.rows.count)
        for dark in [false, true] {
            let view = SwitcherPanelView(model: switcherModel, interactive: false)
                .frame(width: switcherSize.width, height: switcherSize.height)
                .padding(24)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(view, size: CGSize(width: switcherSize.width + 48, height: switcherSize.height + 48),
                       dark: dark, to: folder.appendingPathComponent("panel-window-switcher-\(dark ? "dark" : "light").png"))
        }

        _ = env
    }

    private static func resolvedAppPath(bundleID: String, fallback: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path ?? fallback
    }

    private static func rasterizedAppIcon(bundleID: String, pixels: Int, points: CGFloat) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let source = NSWorkspace.shared.icon(forFile: url.path)
        guard source.isValid,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return source }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = NSSize(width: points, height: points)
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return image
    }

    private static func makeSampleImagePNG() -> Data? {
        let size = NSSize(width: 240, height: 140)
        let image = NSImage(size: size, flipped: false) { rect in
            let gradient = NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.68, blue: 0.44, alpha: 1),
                                      ending: NSColor(srgbRed: 0.16, green: 0.46, blue: 0.78, alpha: 1))
            gradient?.draw(in: rect, angle: 35)
            NSColor.white.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 22, dy: 24), xRadius: 12, yRadius: 12).fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private func render(_ view: some View, size: CGSize, dark: Bool, to url: URL) throws {
        let host = NSHostingView(rootView: AnyView(view.environment(\.controlActiveState, .key)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        // Host in a never-shown offscreen window so SwiftUI ScrollViews apply initial scroll positions and onAppear.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = host.appearance
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
        let scale = 2
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}

@MainActor
private final class NoopStayAwakePresence: StayAwakeMenuBarPresence {
    var isVisible = false
}

/// Renders a single feature's page inside the real `SettingsRootView` sidebar & toolbar chrome, including
/// `FrogPageActionsKey` so page header actions (such as `Pair a phone` and `Refresh`) match the live window.
private struct FeaturePagePreviewShell: View {
    let model: SettingsModel
    let featureID: FeatureID
    let page: AnyView
    @State private var pageTitle: String?
    @State private var pageSubtitle: String?
    @State private var pageWidth: CGFloat = FrogStyle.pageWidth

    var body: some View {
        let info = model.info(featureID)
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
                .frame(width: FrogStyle.sidebarWidth)
                .padding([.top, .leading, .bottom], FrogStyle.sidebarInset)
            VStack(spacing: 0) {
                Color.clear.frame(height: FrogStyle.toolbarHeight)
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.frogToolbarTitle, true)
                    .onPreferenceChange(FrogPageTitleKey.self) { pageTitle = $0 }
                    .onPreferenceChange(FrogPageSubtitleKey.self) { pageSubtitle = $0 }
                    .onPreferenceChange(FrogPageWidthKey.self) { pageWidth = $0 ?? FrogStyle.pageWidth }
            }
            .overlayPreferenceValue(FrogPageActionsKey.self, alignment: .top) { actions in
                HStack(alignment: .top, spacing: FrogStyle.space16) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pageTitle ?? info?.name ?? "").font(FrogType.pageTitle).tracking(-0.3).foregroundStyle(FrogStyle.ink).lineLimit(1)
                        if let subtitle = pageSubtitle ?? info?.summary {
                            Text(subtitle).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: FrogStyle.space12) {
                        if let view = actions?.view { view }
                        if let info { FeatureSwitch(model: model, info: info) }
                    }
                    .fixedSize()
                    .frame(height: SettingsRootView.titleLineHeight)
                }
                .frame(maxWidth: pageWidth, alignment: .leading)
                .padding(.top, SettingsRootView.windowButtonsMidline - SettingsRootView.titleLineHeight / 2)
                .padding(.horizontal, FrogStyle.pagePadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .frame(height: FrogStyle.toolbarHeight)
            }
            .clipped()
        }
        .font(FrogType.lead).foregroundStyle(FrogStyle.ink).tint(FrogStyle.accent)
        .buttonStyle(.frog()).toggleStyle(.frogSwitch)
        .background(FrogStyle.canvas)
    }
}

/// Menu bar items gallery matching `menubar-items-{light,dark}.png`.
private struct MenuBarGalleryView: View {
    let dark: Bool
    let now: Date

    var body: some View {
        let bg = dark ? Color(white: 0.14) : Color(white: 0.92)
        let strip = dark ? Color(white: 0.10) : Color(white: 0.97)
        VStack(alignment: .leading, spacing: 18) {
            group("Frog") {
                tile("Frog", strip: strip) {
                    Image(nsImage: FrogMenuIcon.image).renderingMode(.template).foregroundStyle(.primary)
                }
            }
            group("LLM usage") {
                let rows = [UsageMenuBarMeterRow(label: "5h", fraction: 0.66), UsageMenuBarMeterRow(label: "7d", fraction: 0.42)]
                tile("Numbers", strip: strip) { meter(UsageMenuBarMeter.image(.init(rows: rows, style: .numbers, palette: .clean, dark: dark))) }
                tile("Steps", strip: strip) { meter(UsageMenuBarMeter.image(.init(rows: rows, style: .segments, palette: .clean, dark: dark))) }
                tile("Bars", strip: strip) { meter(UsageMenuBarMeter.image(.init(rows: rows, style: .bars, palette: .clean, dark: dark))) }
                tile("Columns", strip: strip) { meter(UsageMenuBarMeter.image(.init(rows: rows, style: .columns, palette: .clean, dark: dark))) }
                tile("Traffic light", strip: strip) { meter(UsageMenuBarMeter.image(.init(rows: rows, style: .segments, palette: .level, dark: dark))) }
                tile("Spectrum", strip: strip) { meter(UsageMenuBarMeter.image(.init(rows: rows, style: .segments, palette: .spectrum, dark: dark))) }
            }
            group("System monitor") {
                let rows = [MenuBarMeterRow(label: "CPU", fraction: 0.24), MenuBarMeterRow(label: "GPU", fraction: 0.11)]
                tile("Numbers", strip: strip) { meter(MenuBarMeter.image(.init(rows: rows, style: .numbers, palette: .level, dark: dark))) }
                tile("Steps", strip: strip) { meter(MenuBarMeter.image(.init(rows: rows, style: .segments, palette: .level, dark: dark))) }
                tile("Bars", strip: strip) { meter(MenuBarMeter.image(.init(rows: rows, style: .bars, palette: .level, dark: dark))) }
                tile("Columns", strip: strip) { meter(MenuBarMeter.image(.init(rows: rows, style: .columns, palette: .level, dark: dark))) }
                tile("Clean", strip: strip) { meter(MenuBarMeter.image(.init(rows: rows, style: .segments, palette: .clean, dark: dark))) }
            }
            group("Stay awake") {
                let start = now.addingTimeInterval(-39 * 60)
                let end = now.addingTimeInterval(141 * 60)
                tile("Off", strip: strip) { StayAwakeIcon(face: StayAwakeFace(style: .icon, on: false, startedAt: nil, deadline: nil, now: now)) }
                tile("Cup", strip: strip) { StayAwakeIcon(face: StayAwakeFace(style: .icon, on: true, startedAt: start, deadline: end, now: now)) }
                tile("Ring", strip: strip) { StayAwakeIcon(face: StayAwakeFace(style: .ring, on: true, startedAt: start, deadline: end, now: now)) }
                tile("Time left", strip: strip) { StayAwakeIcon(face: StayAwakeFace(style: .time, on: true, startedAt: start, deadline: end, now: now)) }
            }
            group("Hidden bar") {
                tile("Shown", strip: strip) { mark(HelperMarks.arrowImage(expanded: true)) }
                tile("Hidden", strip: strip) { mark(HelperMarks.arrowImage(expanded: false)) }
                tile("Divider", strip: strip) { mark(HelperMarks.dividerImage(double: false)) }
                tile("Always hidden", strip: strip) { mark(HelperMarks.dividerImage(double: true)) }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(bg)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 12) { content() }
        }
    }

    private func tile<Content: View>(_ label: String, strip: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 5) {
            content()
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(strip, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func meter(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .renderingMode(image.isTemplate ? .template : .original)
            .foregroundStyle(.primary)
            .frame(width: image.size.width, height: 22)
    }

    private func mark(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .renderingMode(.template)
            .foregroundStyle(.primary)
            .frame(width: max(image.size.width, 12), height: 18)
    }
}
