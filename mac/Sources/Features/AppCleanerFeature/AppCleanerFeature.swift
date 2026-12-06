public import FrogCore
public import SwiftUI
import AppKit
import FrogApps
import FrogKit

/// The App cleaner's settings.
struct AppCleanerSettings: FeatureSettings {
    /// Also list files whose names only resemble the app; they are never ticked.
    var possibleMatches = false

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        possibleMatches = (try? values.decodeIfPresent(Bool.self, forKey: .possibleMatches)) ?? false
    }
}

extension Notification.Name {
    /// Asks the app to open the settings window on a feature's page; `userInfo["feature"]` is the feature's id.
    /// Posted on the main thread by a feature's action that continues on its page.
    public static let frogOpenFeaturePage = Notification.Name("xyz.beffa.frog.openFeaturePage")
}

/// Remove apps with what they leave behind, always into the Trash. Nothing is read until the page opens or the
/// command bar asks, and turning the feature off drops everything it read.
@MainActor
public final class AppCleanerFeature: Feature {
    public static let info = FeatureInfo(id: "app-cleaner", name: "App cleaner", symbol: "trash", group: .tools,
                                         summary: "Remove apps with what they leave behind")
    static let removeAction: ActionID = "app-cleaner.remove"

    private let context: FeatureContext
    private let settings: SettingsBox<AppCleanerSettings>
    private var model: CleanerModel?
    /// Tests hand in fakes; the app builds the real Trash, Finder and launchd access.
    var makeDependencies: (@MainActor () -> CleanerDependencies)?

    public init(context: FeatureContext) {
        self.context = context
        settings = context.settings(AppCleanerSettings.self)
    }

    /// Made on first use: the page or the command bar.
    var cleaner: CleanerModel {
        if let model { return model }
        let made = CleanerModel(dependencies: makeDependencies?() ?? liveDependencies())
        made.showPossibleMatches = settings.value.possibleMatches
        model = made
        return made
    }

    public func start() async {
        context.actions.register([
            Action(id: Self.removeAction, title: "Remove app…", subtitle: "Move an app and its leftovers to the Trash",
                   keywords: ["uninstall", "remove", "delete", "app cleaner", "leftovers", "trash"], symbol: "trash") { [weak self] input in
                await self?.removeApp(input)
            },
        ], owner: Self.info.id)
    }

    public func stop() async {
        context.actions.removeAll(owner: Self.info.id)
        model?.stop()
        model = nil
    }

    public func settingsView() -> AnyView {
        let icons = context.services.resolveIfPresent((any AppsService).self)
        return AnyView(CleanerPage(cleaner: cleaner, icon: { identity, size in
            let info = AppInfo(bundleID: identity.bundleID, name: identity.name, url: identity.url)
            if let icons { return icons.icon(for: info, size: size) }
            let image = NSWorkspace.shared.icon(forFile: identity.path)
            image.size = NSSize(width: size, height: size)
            return image
        }, setPossibleMatches: { [weak self] on in self?.setPossibleMatches(on) }))
    }

    /// "Remove app…" from the command bar or a shortcut: opens the page, on the review of the named app when the
    /// text names exactly one, else with the list searched for it. Nothing moves until the user confirms there.
    func removeApp(_ input: ActionInput) async {
        let cleaner = self.cleaner
        let text = input.text.map { CleanerCommand.appQuery($0) ?? $0 }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        NotificationCenter.default.post(name: .frogOpenFeaturePage, object: nil, userInfo: ["feature": Self.info.id.rawValue])
        guard !cleaner.isRemoving else { return }
        if text.isEmpty {
            cleaner.dismissOutcome()
            cleaner.closeReview()
            cleaner.issue = nil
            cleaner.search = ""
        } else {
            cleaner.dismissOutcome()
            await cleaner.open(query: text)
        }
    }

    func setPossibleMatches(_ on: Bool) {
        settings.value.possibleMatches = on
        model?.showPossibleMatches = on
    }

    private func liveDependencies() -> CleanerDependencies {
        let roots = CleanerRoots()
        let home = roots.home
        let protected = [Bundle.main.bundleURL, AppDirectories.support,
                         home.appendingPathComponent("Library/Application Support/Frog", isDirectory: true),
                         home.appendingPathComponent(".config/frog", isDirectory: true)]
        let apps = context.services.resolveIfPresent((any AppsService).self)
        let folders = roots.applicationFolders
        return CleanerDependencies(
            roots: roots, safety: CleanerSafety(roots: roots, protectedPaths: protected),
            inspector: AppBundleInspector(signatures: SecurityCodeSignatureReader()),
            trash: SystemCleanerTrash(), system: SystemCleanerControl(),
            store: CleanerStore(directory: AppDirectories.support.appendingPathComponent("Cleaner", isDirectory: true)),
            applications: {
                let listed = await apps?.installedApps().map(\.url) ?? []
                let nested = await Task.detached(priority: .utility) { SuiteApps.find(in: folders) }.value
                return listed + nested
            },
            displayName: { FileManager.default.displayName(atPath: $0.path) },
            ownBundleID: Bundle.main.bundleIdentifier ?? "xyz.beffa.frog")
    }
}
