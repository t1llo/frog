import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import Testing
import FrogCore
import FrogIntelligence
import FrogKit
@testable import FrogApp

/// A feature that counts how often its settings page is built, for checking the window shows a running feature's own
/// page.
@MainActor
final class PageCountingFeature: Feature {
    static let info = FeatureInfo(id: "test.counting", name: "Counting", symbol: "number", group: .tools,
                                  summary: "Counts its page")
    static var pagesBuilt = 0
    init(context: FeatureContext) {}
    func start() async {}
    func stop() async {}
    func settingsView() -> AnyView {
        Self.pagesBuilt += 1
        return AnyView(FrogPage { FrogSection { FrogRow("Count") { Text("1") } } })
    }
}

@MainActor
func makeModel(catalog: [any Feature.Type] = FeatureCatalog.all, enabled: Bool? = nil) -> (AppEnvironment, SettingsModel) {
    let environment = AppEnvironment(persistence: MemorySettingsPersistence(), catalog: catalog, registerServices: { services, settings in
        Intelligence.register(services, settings: settings)
    })
    if let enabled {
        for type in catalog { environment.settings.setEnabled(enabled, for: type.info.id) }
    }
    let manager = environment.services.resolveIfPresent(ModelManager.self)
    return (environment, SettingsModel(host: environment.features, settings: environment.settings, modelManager: manager))
}

/// Lays a view out in a hosting view of `size` without a window, and returns its fitting size.
@MainActor
@discardableResult
func layOut(_ view: some View, size: CGSize = SettingsRootView.defaultSize) -> NSHostingView<AnyView> {
    let host = NSHostingView(rootView: AnyView(view))
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    return host
}

@MainActor
struct FeatureCatalogTests {
    @Test func idsAreUnique() {
        let ids = FeatureCatalog.all.map { $0.info.id }
        #expect(Set(ids).count == ids.count)
        #expect(!ids.isEmpty)
    }

    @Test func namesAreUniqueAndEveryFeatureHasASymbolAndSummary() {
        let infos = FeatureCatalog.all.map { $0.info }
        #expect(Set(infos.map(\.name)).count == infos.count)
        for info in infos {
            #expect(!info.symbol.isEmpty && NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil) != nil,
                    "\(info.id) symbol \(info.symbol)")
            #expect(!info.summary.isEmpty)
            #expect(!info.summary.hasSuffix("."), "A summary is a tagline without a full stop: \(info.id)")
        }
    }

    @Test func everyFeatureHasItsOwnTint() {
        for info in FeatureCatalog.all.map({ $0.info }) {
            #expect(FeatureTints.tint(for: info.id) != .gray, "\(info.id) has no tint")
        }
    }

    @Test func appearanceIsNotAFeatureID() {
        #expect(!FeatureCatalog.all.contains { $0.info.id == Appearance.id })
    }
}

@MainActor
struct SettingsModelTests {
    @Test func sidebarListsEveryFeatureOnceInItsGroup() {
        let (_, model) = makeModel()
        let listed = model.groups(matching: "").flatMap { group in
            group.features.map { info in
                #expect(info.group == group.group)
                return info.id
            }
        }
        #expect(listed.count == FeatureCatalog.all.count)
        #expect(Set(listed) == Set(FeatureCatalog.all.map { $0.info.id }))
    }

    @Test func searchNarrowsAndReturnOpensTheFirstMatch() {
        let (_, model) = makeModel()
        let first = FeatureCatalog.all[0].info
        #expect(model.groups(matching: first.name).flatMap(\.features).contains { $0.id == first.id })
        #expect(model.groups(matching: "zzzz-no-such-thing").isEmpty)
        model.query = first.name
        model.openFirstMatch()
        #expect(model.route == .feature(first.id))
        #expect(model.query.isEmpty)
        model.query = "appear"
        model.openFirstMatch()
        #expect(model.route == .appearance)
        model.query = "model"
        model.openFirstMatch()
        #expect(model.route == .models)
    }

    @Test func switchingAFeatureStartsAndStopsIt() async throws {
        let (environment, model) = makeModel(catalog: [PageCountingFeature.self], enabled: false)
        let id = PageCountingFeature.info.id
        #expect(!model.isEnabled(id))
        await environment.features.setEnabled(true, id)
        #expect(model.isEnabled(id))
        #expect(model.isRunning(id))
        model.setEnabled(false, id)
        // Saved at once; stopped by the task right after.
        #expect(!model.isEnabled(id))
        for _ in 0..<100 where model.isRunning(id) { await Task.yield() }
        #expect(!model.isRunning(id))
    }

    @Test func rapidTogglesSettleOnFinalRequestedState() async {
        let (_, model) = makeModel(catalog: [PageCountingFeature.self], enabled: false)
        let id = PageCountingFeature.info.id
        model.setEnabled(true, id)
        model.setEnabled(false, id)
        model.setEnabled(true, id)
        for _ in 0..<100 where !model.isRunning(id) { await Task.yield() }
        #expect(model.isEnabled(id))
        #expect(model.isRunning(id))

        model.setEnabled(false, id)
        model.setEnabled(true, id)
        model.setEnabled(false, id)
        for _ in 0..<100 where model.isRunning(id) { await Task.yield() }
        #expect(!model.isEnabled(id))
        #expect(!model.isRunning(id))
    }

    @Test func backAndForwardNavigationTracksHistoryAndDeduplicates() {
        let (_, model) = makeModel()
        #expect(model.route == .general)
        #expect(!model.canGoBack)
        #expect(!model.canGoForward)

        // Navigating to the current route does not push a duplicate.
        model.navigate(to: .general)
        #expect(!model.canGoBack)

        model.navigate(to: .appearance)
        model.navigate(to: .models)
        #expect(model.route == .models)
        #expect(model.canGoBack)
        #expect(!model.canGoForward)

        model.goBack()
        #expect(model.route == .appearance)
        #expect(model.canGoBack)
        #expect(model.canGoForward)

        model.goBack()
        #expect(model.route == .general)
        #expect(!model.canGoBack)
        #expect(model.canGoForward)

        model.goForward()
        #expect(model.route == .appearance)
        #expect(model.canGoBack)
        #expect(model.canGoForward)

        // Navigating to a new page clears forward history.
        let firstFeature = SettingsRoute.feature(FeatureCatalog.all[0].info.id)
        model.navigate(to: firstFeature)
        #expect(model.route == firstFeature)
        #expect(!model.canGoForward)
        #expect(model.backStack == [.general, .appearance])
    }
}

@MainActor
@Suite(.serialized)
struct SettingsWindowTests {
    @Test func buildsAPageForEveryFeature() {
        let (_, model) = makeModel(enabled: false)
        for info in model.features {
            #expect(model.title(.feature(info.id)) == info.name)
            #expect(model.subtitle(.feature(info.id)) == info.summary)
            let host = layOut(SettingsPage(model: model, route: .feature(info.id)), size: CGSize(width: 780, height: 600))
            #expect(host.fittingSize.width > 0, "\(info.id)")
        }
        for route in [SettingsRoute.general, .appearance, .models] {
            let host = layOut(SettingsPage(model: model, route: route), size: CGSize(width: 780, height: 600))
            #expect(host.fittingSize.width > 0)
        }
    }

    @Test func aRunningFeatureShowsItsOwnPage() async {
        let (environment, model) = makeModel(catalog: [PageCountingFeature.self], enabled: true)
        await environment.features.startEnabled()
        PageCountingFeature.pagesBuilt = 0
        layOut(SettingsPage(model: model, route: .feature(PageCountingFeature.info.id)))
        #expect(PageCountingFeature.pagesBuilt > 0)
        await environment.features.setEnabled(false, PageCountingFeature.info.id)
        PageCountingFeature.pagesBuilt = 0
        layOut(SettingsPage(model: model, route: .feature(PageCountingFeature.info.id)))
        #expect(PageCountingFeature.pagesBuilt == 0, "A feature that is off is not asked for its page")
    }

    @Test func wholeWindowLaysOutOnEveryRoute() {
        let (_, model) = makeModel()
        for route in [SettingsRoute.general, .appearance, .models] + model.features.map({ .feature($0.id) }) {
            model.route = route
            let host = layOut(SettingsRootView(model: model))
            #expect(host.fittingSize.height >= SettingsRootView.minimumSize.height)
        }
    }

    @Test func windowIsBuiltHiddenAndRemembersItsFrame() {
        let (_, model) = makeModel()
        let controller = SettingsWindowController(model: model)
        #expect(!controller.window.isVisible)
        #expect(controller.window.frameAutosaveName == SettingsWindowController.frameName)
        #expect(controller.window.contentMinSize.width >= SettingsRootView.minimumSize.width)
        #expect(controller.window.styleMask.contains(.fullSizeContentView))
        #expect(!controller.window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(controller.window.collectionBehavior.contains(.fullScreenNone))
        #expect(controller.window.contentViewController != nil)
    }

    @Test func windowWillCloseReleasesContentAndPreservesRouteAcrossReopen() {
        let (environment, _) = makeModel(catalog: [PageCountingFeature.self], enabled: false)
        let delegate = AppDelegate(environment: environment)
        delegate.showSettings(.appearance)
        let firstController = delegate.settingsWindow
        #expect(firstController != nil)
        #expect(firstController?.model.route == .appearance)
        #expect(firstController?.window.contentViewController != nil)

        firstController?.model.route = .models
        firstController?.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: firstController?.window))

        #expect(firstController?.window.contentViewController == nil)
        #expect(delegate.settingsWindow == nil)
        #expect(delegate.lastSettingsRoute == .models)

        // Reopening without an explicit route restores the preserved route on a fresh window controller.
        delegate.showSettings(nil as SettingsRoute?)
        let secondController = delegate.settingsWindow
        #expect(secondController != nil)
        #expect(secondController !== firstController)
        #expect(secondController?.model.route == .models)
        #expect(secondController?.window.contentViewController != nil)
        secondController?.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: secondController?.window))
    }

    @Test func loginItemRefreshReflectsExternalStatusChanges() {
        var status: SMAppService.Status = .notRegistered
        let login = LoginItem(
            readStatus: { status },
            register: { status = .enabled },
            unregister: { status = .notRegistered }
        )
        #expect(!login.enabled)
        status = .enabled
        login.refresh()
        #expect(login.enabled)
        status = .notRegistered
        login.refresh()
        #expect(!login.enabled)
    }
}

@MainActor
struct StatusMenuTests {
    @Test func listsSettingsRunningFeaturesAndQuit() {
        let menu = StatusMenu()
        menu.rebuild()
        #expect(menu.menu.items.map(\.title).contains("No features are on"))
        let infos = FeatureCatalog.all.prefix(2).map { $0.info }
        menu.runningFeatures = { infos }
        menu.rebuild()
        let titles = menu.menu.items.map(\.title)
        #expect(titles.first == "Settings…")
        #expect(titles.last == "Quit Frog")
        for info in infos { #expect(titles.contains(info.name)) }
        #expect(!titles.contains("No features are on"))
    }

    @Test func aFeatureRowOpensItsPage() throws {
        let menu = StatusMenu()
        let info = FeatureCatalog.all[0].info
        menu.runningFeatures = { [info] }
        var opened: SettingsRoute?
        menu.openSettings = { opened = $0 }
        menu.rebuild()
        let row = try #require(menu.menu.items.first { $0.title == info.name })
        menu.openFeature(row)
        #expect(opened == .feature(info.id))
    }
}

/// Draws the settings window's pages to PNGs for looking at, when `FROG_PAGE_SHOTS` names a folder.
@MainActor
struct PageShotTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FROG_PAGE_SHOTS"] != nil))
    func drawPages() throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FROG_PAGE_SHOTS"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (_, model) = makeModel()
        let routes: [(String, SettingsRoute)] = [("general", .general), ("appearance", .appearance),
                                                 ("feature", .feature(FeatureCatalog.all[0].info.id))]
        // A sample floating panel, as the command bar will draw one.
        let panel = VStack(spacing: 0) {
            FrogSearchField("Search Frog", text: .constant("")).padding(FrogStyle.panelInset)
            VStack(spacing: 1) {
                ForEach(Array(FeatureCatalog.all.prefix(6).enumerated()), id: \.offset) { index, type in
                    HStack(spacing: FrogStyle.space10) {
                        FrogIconTile(symbol: type.info.symbol, tint: FeatureTints.tint(for: type.info.id), size: .sidebar)
                        Text(type.info.name).font(FrogType.body)
                        Spacer()
                        if index == 0 { KeyCaps("⌥Space") }
                    }
                    .padding(.horizontal, FrogStyle.rowPadding).frame(height: 36)
                    .frogRowHighlight(hovering: false, selected: index == 0)
                }
            }
            .padding(.horizontal, FrogStyle.panelInset)
            Spacer(minLength: 0)
            PanelFooter(symbol: "magnifyingglass", name: "Command bar", primaryTitle: "Open")
        }
        .frame(width: 640, height: 360).frogPanel().padding(30)
        for dark in [false, true] {
            let host = NSHostingView(rootView: panel)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(origin: .zero, size: CGSize(width: 700, height: 420))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("panel-\(dark ? "dark" : "light").png"))
        }
        for (name, route) in routes {
            for dark in [false, true] {
                model.route = route
                let host = NSHostingView(rootView: SettingsRootView(model: model))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = NSRect(origin: .zero, size: SettingsRootView.defaultSize)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
