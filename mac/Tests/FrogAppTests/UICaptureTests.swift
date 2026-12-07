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
@testable import HiddenBarFeature
@testable import LLMUsageFeature
@testable import PhoneFeature
@testable import StayAwakeFeature
@testable import SystemMonitorFeature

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

        // Pin FrogAppearance to minimal default so light & dark renders are clean and reproducible.
        FrogAppearance.shared.apply(Appearance())

        // 1. Main Frog menu bar surface (Round 0: renders the actual StatusMenu NSMenu items)
        let statusMenu = StatusMenu()
        statusMenu.runningFeatures = { FeatureCatalog.all.map { $0.info } }
        statusMenu.rebuild()
        for dark in [false, true] {
            try render(
                NSMenuSnapshotView(menu: statusMenu.menu)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(dark ? Color(white: 0.14) : Color(white: 0.90)),
                size: CGSize(width: 340, height: 520),
                dark: dark,
                to: folder.appendingPathComponent("menu-frog-\(dark ? "dark" : "light").png")
            )
        }

        // 2. Menu bar items strip gallery (Frog, Stay awake, System monitor, LLM usage, Hidden bar)
        for dark in [false, true] {
            try render(
                MenuBarGalleryView(dark: dark, now: Self.fixedNow),
                size: CGSize(width: 780, height: 500),
                dark: dark,
                to: folder.appendingPathComponent("menubar-items-\(dark ? "dark" : "light").png")
            )
        }

        // 3. Individual feature models & popups with frozen deterministic data
        let settingsStore = SettingsStore(persistence: MemorySettingsPersistence())
        let services = Services()
        let actions = ActionRegistry()
        let frozenStorage = StorageProvider.inMemory()
        services.register((any InputService).self, FakeInputService())
        services.register((any PasteboardService).self, FrozenPasteboard())
        services.register((any PowerService).self, FakePowerService())
        services.register(StorageProvider.self, frozenStorage)

        // 3a. Stay awake popup
        let stayCtx = FeatureContext(id: StayAwakeFeature.info.id, services: services, actions: actions, settingsStore: settingsStore)
        let stayFeature = StayAwakeFeature(
            context: stayCtx,
            clock: StayAwakeClock(now: { Self.fixedNow }, sleep: { _ in try await Task.sleep(for: .seconds(999)) }),
            store: FrozenSessionRecordStore(),
            menuBarItem: { _ in NoopStayAwakePresence() }
        )
        stayFeature.update { $0.duration = .hour; $0.menuBarItem = true; $0.menuBarStyle = .ring }
        for dark in [false, true] {
            let popup = StayAwakePopup(feature: stayFeature, model: stayFeature.model, settings: stayFeature.settings)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(popup, size: CGSize(width: 388, height: 320), dark: dark,
                       to: folder.appendingPathComponent("popup-stay-awake-\(dark ? "dark" : "light").png"))
        }

        // 3b. System monitor popup (fixed 12-point deterministic history)
        let cpuSeries: [Double] = [0.18, 0.21, 0.19, 0.23, 0.20, 0.26, 0.34, 0.42, 0.31, 0.25, 0.22, 0.24]
        let gpuSeries: [Double] = [0.08, 0.10, 0.09, 0.12, 0.11, 0.14, 0.19, 0.28, 0.16, 0.12, 0.10, 0.11]
        var snapshots: [SensorSnapshot] = []
        for (i, (c, g)) in zip(cpuSeries, gpuSeries).enumerated() {
            let t = Self.fixedNow.addingTimeInterval(Double(i - (cpuSeries.count - 1)) * 50)
            var snap = SensorSnapshot(
                kinds: SystemMonitorModel.overviewKinds, time: t,
                cpu: .value(c), gpu: .value(g),
                memory: MemoryReading(used: 10_620_000_000, total: 16_000_000_000)
            )
            snap.storage = StorageReading(available: 182_000_000_000, total: 494_000_000_000)
            snap.network = NetworkReading(received: 120_000, sent: 18_000)
            snap.power = PowerReading(source: .battery, batteryPercent: 78, systemWatts: 11.2)
            snapshots.append(snap)
        }
        let fakeSensors = FrozenSensors(snapshots)
        services.register((any SensorService).self, fakeSensors)
        let monitorSettings = settingsStore.box(for: SystemMonitorFeature.info.id, SystemMonitorSettings.self)
        var monitorTick = 0
        let monitorModel = SystemMonitorModel(sensors: fakeSensors, settings: monitorSettings, now: {
            let idx = min(monitorTick, cpuSeries.count - 1)
            monitorTick += 1
            return Self.fixedNow.addingTimeInterval(Double(idx - (cpuSeries.count - 1)) * 50)
        })
        monitorModel.setPresented(true, for: .popup)
        try await Task.sleep(for: .milliseconds(100))
        for dark in [false, true] {
            let popup = MonitorPopup(model: monitorModel, openPage: {}, close: {})
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(popup, size: CGSize(width: 340, height: 610), dark: dark,
                       to: folder.appendingPathComponent("popup-system-monitor-\(dark ? "dark" : "light").png"))
        }

        // 3c. LLM usage popup (fixed sample readings + 7-day token activity)
        let usageRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ui-capture-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: usageRoot) }
        try FileManager.default.createDirectory(at: usageRoot, withIntermediateDirectories: true)
        let usageLog = try await frozenStorage.usage()
        let dailyCosts: [Double] = [4.2, 7.8, 3.1, 11.4, 9.6, 6.2, 8.9]
        let sampleRecords: [UsageRecord] = dailyCosts.enumerated().map { idx, cost in
            let day = Self.fixedNow.addingTimeInterval(Double(idx - (dailyCosts.count - 1)) * 86400 - 3600)
            return UsageRecord(
                messageID: "sample-\(idx)",
                date: day,
                provider: Provider.claude.rawValue,
                source: Source.claudeCode.rawValue,
                model: "claude-sonnet-4-6",
                inputTokens: Int(cost * 12_000),
                outputTokens: Int(cost * 4_500),
                cacheWriteTokens: Int(cost * 18_000),
                cacheReadTokens: Int(cost * 140_000),
                cost: cost
            )
        }
        try await usageLog.insert(sampleRecords)
        let usageSettings = settingsStore.box(for: LLMUsageFeature.info.id, LLMUsageSettings.self)
        usageSettings.value.provider = Provider.claude.rawValue
        usageSettings.value.range = "7d"
        let usageEnv = LLMUsageEnvironment.fixture(usageRoot, log: { try await frozenStorage.usage() })
        var claudePolling = ClaudePollingState()
        claudePolling.usage = Usage(limits: [
            Limit(id: "five_hour", label: "Session", pct: 66, resetsAt: Self.fixedNow.addingTimeInterval(2 * 3600), window: 5 * 3600),
            Limit(id: "seven_day", label: "Weekly", pct: 42, resetsAt: Self.fixedNow.addingTimeInterval(3 * 86400), window: 7 * 86400),
        ])
        claudePolling.lastGoodAt = Self.fixedNow.addingTimeInterval(-15 * 60)
        var usageLocalState = UsageLocalState()
        usageLocalState.polling[ClaudePollingState.defaultsKey] = claudePolling
        let usageModel = LLMUsageModel(settings: usageSettings, local: UsageLocalStore(persistence: FrozenUsageLocal(), state: usageLocalState), environment: usageEnv)
        usageModel.tokens.refresh()
        for _ in 0..<40 where !usageModel.tokens.loaded {
            try await Task.sleep(for: .milliseconds(25))
        }
        for dark in [false, true] {
            let popup = UsagePopup(model: usageModel, openPage: {}, close: {})
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(popup, size: CGSize(width: 340, height: 540), dark: dark,
                       to: folder.appendingPathComponent("popup-llm-usage-\(dark ? "dark" : "light").png"))
        }

        // 4. Settings window pages (General default & min, Appearance, Models, Stay awake, Hidden bar, System monitor, Phone)
        let (env, settingsModel) = makeModel(enabled: true)
        // Start features needed for rich page previews with isolated data
        let phoneDir = FileManager.default.temporaryDirectory.appendingPathComponent("ui-capture-phone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: phoneDir) }
        let phoneStore = PhonePairingStore(fileURL: PhonePairingStore.defaultFile(in: phoneDir), secrets: InMemoryPhoneSecretStore())
        try phoneStore.save(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                            name: "OPPO Find X9 Pro",
                            secret: Data(repeating: 0x42, count: CompanionProtocol.secretLength),
                            at: Self.fixedNow.addingTimeInterval(-86400))
        let phoneController = PhoneController(store: phoneStore, pasteboard: FrozenPasteboard(),
                                              downloads: phoneDir, macName: "MacBook Pro",
                                              startsTransports: false, postsNotifications: false)
        let phoneSettings = settingsStore.box(for: PhoneFeature.info.id, PhoneSettings.self)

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

        // Render feature pages inside the real Settings window shell
        let featurePages: [(String, FeatureID, AnyView)] = [
            ("page-stay-awake", StayAwakeFeature.info.id, AnyView(StayAwakePage(feature: stayFeature, model: stayFeature.model, settings: stayFeature.settings, input: FakeInputService()))),
            ("page-phone", PhoneFeature.info.id, AnyView(PhonePage(phone: phoneController, settings: phoneSettings, setAutoSend: { _ in }))),
            ("page-system-monitor", SystemMonitorFeature.info.id, AnyView(SystemMonitorPage(model: monitorModel, settings: monitorSettings))),
            ("page-llm-usage", LLMUsageFeature.info.id, AnyView(UsagePage(model: usageModel))),
        ]
        for (name, id, pageView) in featurePages {
            for dark in [false, true] {
                let shell = FeaturePagePreviewShell(model: settingsModel, featureID: id, page: pageView)
                try render(shell, size: SettingsRootView.defaultSize, dark: dark,
                           to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }

        // 5. Floating panels: Command bar & Clipboard history
        let cbRegistry = ActionRegistry()
        cbRegistry.register([
            Action(id: "phone.send", title: "Send clipboard to phone", keywords: ["phone"], symbol: "iphone") { _ in },
            Action(id: "stay-awake.toggle", title: "Turn Stay awake on", keywords: ["awake"], symbol: "cup.and.saucer") { _ in },
            Action(id: "clipboard.open", title: "Clipboard history", keywords: ["clipboard"], symbol: "doc.on.clipboard") { _ in },
        ], owner: "frog")
        let sampleApps = [
            CatalogApp(path: "/Applications/Helium.app", bundleID: "net.imput.helium", name: "Helium"),
            CatalogApp(path: "/Applications/Obsidian.app", bundleID: "md.obsidian", name: "Obsidian"),
            CatalogApp(path: "/Applications/Xcode.app", bundleID: "com.apple.dt.Xcode", name: "Xcode"),
            CatalogApp(path: "/Applications/Spotify.app", bundleID: "com.spotify.client", name: "Spotify"),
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
        cbModel.open()
        let cbIcons = CommandIconCache()
        let cbField = CommandFieldHandle()
        for dark in [false, true] {
            let view = CommandBarView(model: cbModel, icons: cbIcons, field: cbField)
                .padding(24)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(view, size: CGSize(width: CommandBarView.size.width + 48, height: CommandBarView.size.height + 48),
                       dark: dark, to: folder.appendingPathComponent("panel-command-bar-\(dark ? "dark" : "light").png"))
        }

        // Clipboard history panel with 3 frozen items (relative to open time so labels stay stable)
        let clipNow = Date()
        let clipStore = try await frozenStorage.clipboard()
        _ = try await clipStore.record(ClipboardItem(kind: .text, text: "https://github.com/t1llo/frog/releases/tag/v2.0.1",
                                                     source: ClipboardSource(bundleID: "net.imput.helium", name: "Helium"),
                                                     date: clipNow.addingTimeInterval(-3600)))
        _ = try await clipStore.record(ClipboardItem(kind: .text, text: "swift test -c release --disable-keychain",
                                                     source: ClipboardSource(bundleID: "com.mitchellh.ghostty", name: "Ghostty"),
                                                     date: clipNow.addingTimeInterval(-900)))
        _ = try await clipStore.record(ClipboardItem(kind: .text, text: "Meeting notes: polish menu bar popup tabs and Stay awake controls before shipping.",
                                                     source: ClipboardSource(bundleID: "md.obsidian", name: "Obsidian"),
                                                     date: clipNow.addingTimeInterval(-180)))
        let clipModel = ClipboardModel(pasteboard: FrozenPasteboard())
        clipModel.attach(clipStore)
        try await Task.sleep(for: .milliseconds(100))
        await clipModel.prepareToOpen()
        clipModel.panelDidShow()
        try await Task.sleep(for: .milliseconds(80))
        let clipIcons = AppIconCache()
        let clipField = ClipboardFieldHandle()
        for dark in [false, true] {
            let view = ClipboardPanelView(model: clipModel, icons: clipIcons, pointer: PointerGate(), field: clipField, close: {})
                .padding(24)
                .background(dark ? Color(white: 0.14) : Color(white: 0.90))
            try render(view, size: CGSize(width: ClipboardPanelLayout.width + 48, height: ClipboardPanelLayout.height + 48),
                       dark: dark, to: folder.appendingPathComponent("panel-clipboard-\(dark ? "dark" : "light").png"))
        }
        clipModel.detach()
        monitorModel.stop()
        _ = env
    }

    private func render(_ view: some View, size: CGSize, dark: Bool, to url: URL) throws {
        let host = NSHostingView(rootView: AnyView(view))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}

@MainActor
private final class NoopStayAwakePresence: StayAwakeMenuBarPresence {
    var isVisible = false
}

/// Visual rendering of the actual `NSMenu` that `StatusItemController` opens in Round 0.
private struct NSMenuSnapshotView: View {
    let menu: NSMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(menu.items.enumerated()), id: \.offset) { _, item in
                if item.isSeparatorItem {
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 10)
                } else if item.isSectionHeader {
                    Text(item.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 2)
                } else {
                    HStack(spacing: 8) {
                        if let img = item.image {
                            Image(nsImage: img).renderingMode(.template).frame(width: 16)
                                .foregroundStyle(item.isEnabled ? .primary : .secondary)
                        }
                        Text(item.title).font(.system(size: 13))
                            .foregroundStyle(item.isEnabled ? .primary : .secondary)
                        Spacer()
                        if !item.keyEquivalent.isEmpty {
                            Text("⌘\(item.keyEquivalent.uppercased())")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12).frame(height: 22)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: 240)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
    }
}

/// Renders a single feature's page inside the real `SettingsRootView` sidebar & toolbar chrome.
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
            .overlay(alignment: .top) {
                HStack(alignment: .top, spacing: FrogStyle.space16) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pageTitle ?? info?.name ?? "").font(FrogType.pageTitle).tracking(-0.3).foregroundStyle(FrogStyle.ink).lineLimit(1)
                        if let subtitle = pageSubtitle ?? info?.summary {
                            Text(subtitle).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if let info { FeatureSwitch(model: model, info: info).fixedSize().frame(height: 24) }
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
}
